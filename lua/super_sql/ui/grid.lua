--- Standalone Virtual Data Grid with pagination, vertical record card, 2-row diff, aggregates & export.

local config = require("super_sql.config")
local state = require("super_sql.core.state")

local M = {}

local hl_ns = vim.api.nvim_create_namespace("super_sql_grid_hl")
local hl_initialized = false

local function ensure_viewport_hl()
  if hl_initialized then
    return
  end
  hl_initialized = true
  vim.api.nvim_set_hl(0, "SuperSqlGridHeader", { link = "Title", default = true })
  vim.api.nvim_set_hl(0, "SuperSqlGridBorder", { link = "FloatBorder", default = true })
  vim.api.nvim_set_hl(0, "SuperSqlGridZebra", { link = "CursorLine", default = true })
  vim.api.nvim_set_hl(0, "SuperSqlGridNull", { link = "Comment", default = true })

  -- Ephemeral viewport-only decoration provider (0ms lag regardless of row count)
  vim.api.nvim_set_decoration_provider(hl_ns, {
    on_win = function(_, _, buf)
      return vim.bo[buf].filetype == "supersql_grid"
    end,
    on_line = function(_, _, buf, row)
      local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
      if not line or line == "" then
        return
      end
      if row == 1 then
        vim.api.nvim_buf_set_extmark(buf, hl_ns, row, 0, { end_col = #line, hl_group = "SuperSqlGridHeader", ephemeral = true })
        return
      end
      if row == 0 or row == 2 or line:sub(1, 3) == "└" then
        vim.api.nvim_buf_set_extmark(buf, hl_ns, row, 0, { end_col = #line, hl_group = "SuperSqlGridBorder", ephemeral = true })
        return
      end
      if row >= 3 and line:sub(1, 3) == "│" then
        if (row % 2) == 0 then
          vim.api.nvim_buf_set_extmark(buf, hl_ns, row, 0, { line_hl_group = "SuperSqlGridZebra", ephemeral = true })
        end
        local s = 1
        while true do
          local ns, ne = line:find("<NULL>", s, true)
          if not ns then break end
          vim.api.nvim_buf_set_extmark(buf, hl_ns, row, ns - 1, { end_col = ne, hl_group = "SuperSqlGridNull", ephemeral = true })
          s = ne + 1
        end
      end
    end,
  })
end

local function str_display(val, max_w, null_str)
  if val == nil or val == vim.NIL then
    return null_str
  end
  local s = tostring(val):gsub("\r?\n", "↵")
  if max_w and #s > max_w then
    return s:sub(1, max_w - 1) .. "…"
  end
  return s
end

local function pad_right(s, width)
  local diff = width - vim.fn.strdisplaywidth(s)
  if diff > 0 then
    return s .. string.rep(" ", diff)
  end
  return s
end

local function pad_left(s, width)
  local diff = width - vim.fn.strdisplaywidth(s)
  if diff > 0 then
    return string.rep(" ", diff) .. s
  end
  return s
end

local function is_numeric_type(tname)
  tname = (tname or ""):upper()
  return tname == "NUMBER" or tname == "FLOAT" or tname == "BINARY_FLOAT" or tname == "BINARY_DOUBLE" or tname == "INTEGER"
end

---@param rs table ResultSet instance
---@param meta_info? table { title?, elapsed_ms?, sql_id?, formatted_output?, messages? }
---@return string[] lines, integer[] col_widths, string[] col_keys
function M.format_table(rs, meta_info)
  local cfg = config.get().execution
  local max_w = cfg.max_column_width or 60
  local null_str = cfg.null_display or "<NULL>"

  local metadata = rs and rs:metadata() or {}
  local rows = rs and rs:rows() or {}

  if #metadata == 0 then
    local out = {}
    if meta_info and meta_info.formatted_output then
      return vim.split(meta_info.formatted_output, "\n", { plain = true }), {}, {}
    end
    for _, line in ipairs((meta_info and meta_info.messages) or { "(no rows)" }) do
      table.insert(out, line)
    end
    return out, {}, {}
  end

  local col_keys = {}
  local col_widths = {}
  for i, m in ipairs(metadata) do
    local key = m.jsonColumnName or m.columnName or ("COL_" .. i)
    col_keys[i] = key
    col_widths[i] = math.min(max_w, math.max(3, vim.fn.strdisplaywidth(key)))
  end

  -- Sample first 200 rows for O(1) column width computation on large result sets
  local sample_limit = math.min(#rows, 200)
  for idx = 1, sample_limit do
    local r = rows[idx]
    for i, key in ipairs(col_keys) do
      local disp = str_display(r[key], max_w, null_str)
      local w = vim.fn.strdisplaywidth(disp)
      if w > col_widths[i] then
        col_widths[i] = math.min(max_w, w)
      end
    end
  end

  local function rule(left, mid, right, fill)
    local segs = {}
    for _, w in ipairs(col_widths) do
      table.insert(segs, string.rep(fill, w + 2))
    end
    return left .. table.concat(segs, mid) .. right
  end

  local lines = {}
  table.insert(lines, rule("┌", "┬", "┐", "─"))
  local hdr_cells = {}
  for i, key in ipairs(col_keys) do
    table.insert(hdr_cells, " " .. pad_right(key, col_widths[i]) .. " ")
  end
  table.insert(lines, "│" .. table.concat(hdr_cells, "│") .. "│")
  table.insert(lines, rule("├", "┼", "┤", "─"))

  for _, r in ipairs(rows) do
    local row_cells = {}
    for i, key in ipairs(col_keys) do
      local disp = str_display(r[key], max_w, null_str)
      local m = metadata[i]
      local padded = (is_numeric_type(m and m.columnTypeName) and disp ~= null_str)
        and pad_left(disp, col_widths[i])
        or pad_right(disp, col_widths[i])
      table.insert(row_cells, " " .. padded .. " ")
    end
    table.insert(lines, "│" .. table.concat(row_cells, "│") .. "│")
  end
  table.insert(lines, rule("└", "┴", "┘", "─"))

  if rs:has_next() then
    table.insert(lines, string.format("-- Showing %d rows (more available — press ]p to fetch next page)", #rows))
  else
    table.insert(lines, string.format("-- %d row(s) total", #rows))
  end

  if meta_info and meta_info.messages and #meta_info.messages > 0 then
    table.insert(lines, "")
    table.insert(lines, "-- DBMS_OUTPUT / Feedback:")
    for _, msg in ipairs(meta_info.messages) do
      table.insert(lines, "  " .. msg)
    end
  end

  return lines, col_widths, col_keys
end

local function open_float(title, lines, ft)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = ft or "markdown"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local width = math.min(math.floor(vim.o.columns * 0.8), 100)
  local height = math.min(math.floor(vim.o.lines * 0.7), math.max(8, #lines + 2))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor((vim.o.lines - height) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    border = config.get().ui.border or "rounded",
    title = " " .. title .. " ",
    title_pos = "center",
  })
  vim.keymap.set("n", "q", function()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end, { buffer = buf, silent = true })
  vim.keymap.set("n", "<Esc>", function()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end, { buffer = buf, silent = true })
  return buf, win
end

--- Compute quick aggregates for a column across loaded rows.
function M.column_aggregates(rows, col_key)
  local count, nulls, sum, min_v, max_v, num_count = #rows, 0, 0, nil, nil, 0
  local distinct = {}
  for _, r in ipairs(rows) do
    local v = r[col_key]
    if v == nil or v == vim.NIL then
      nulls = nulls + 1
    else
      distinct[tostring(v)] = true
      local n = tonumber(v)
      if n then
        num_count = num_count + 1
        sum = sum + n
        if not min_v or n < min_v then min_v = n end
        if not max_v or n > max_v then max_v = n end
      end
    end
  end
  local distinct_count = vim.tbl_count(distinct)
  local avg = num_count > 0 and (sum / num_count) or nil
  return {
    column = col_key,
    count = count,
    distinct = distinct_count,
    nulls = nulls,
    sum = num_count > 0 and sum or nil,
    avg = avg,
    min = min_v,
    max = max_v,
  }
end

--- Open or refresh the docked Virtual Data Grid window for a ResultSet / StatementResponse.
---@param rs? table ResultSet
---@param meta_info? table
function M.show(rs, meta_info)
  ensure_viewport_hl()
  meta_info = meta_info or {}
  local grid = state.active_grid
  local buf, win

  if grid and grid.buf and vim.api.nvim_buf_is_valid(grid.buf) then
    buf = grid.buf
    win = grid.win
  else
    buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "supersql_grid"
  end

  if not win or not vim.api.nvim_win_is_valid(win) then
    local height = math.max(8, math.floor(vim.o.lines * (config.get().ui.results.height or 0.35)))
    vim.cmd("botright " .. height .. "split")
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
    vim.wo[win].wrap = false
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].cursorline = true
  end

  local grid_state = {
    buf = buf,
    win = win,
    rs = rs,
    meta_info = meta_info,
    marked_row = nil,
    col_keys = {},
  }
  state.active_grid = grid_state

  local function render()
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    local lines, _, col_keys = M.format_table(grid_state.rs, grid_state.meta_info)
    grid_state.col_keys = col_keys
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false

    if vim.api.nvim_win_is_valid(win) then
      local count = grid_state.rs and #grid_state.rs:rows() or 0
      local more = (grid_state.rs and grid_state.rs:has_next()) and "+" or ""
      local elapsed = meta_info.elapsed_ms and (tostring(meta_info.elapsed_ms) .. "ms") or ""
      local sql_id = meta_info.sql_id and (" SQL_ID:" .. meta_info.sql_id) or ""
      vim.wo[win].winbar = string.format(
        " %%#Title#SuperSql Results%%* │ %d%s rows │ %s%s │ [K]Card [m/=]RowDiff [A]Agg []p]Next [Y]Yank [gD]DataTables [q]Close",
        count,
        more,
        elapsed,
        sql_id
      )
    end
  end

  local function current_row_index()
    local line = vim.api.nvim_win_get_cursor(win)[1]
    local idx = line - 3 -- lines 1..3 are top border, header, separator
    local rows = grid_state.rs and grid_state.rs:rows() or {}
    if idx >= 1 and idx <= #rows then
      return idx, rows[idx]
    end
    return nil, nil
  end

  render()

  local map = function(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, desc = "SuperSql Grid: " .. desc })
  end

  map("q", function()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end, "Close results")

  map("]p", function()
    if not grid_state.rs or not grid_state.rs:has_next() then
      vim.notify("No more rows to fetch", vim.log.levels.INFO)
      return
    end
    grid_state.rs:next(function(err)
      if err then
        vim.notify("Fetch next page failed: " .. (err.message or ""), vim.log.levels.ERROR)
        return
      end
      render()
    end)
  end, "Fetch next page")

  map("K", function()
    local idx, row = current_row_index()
    if not row then return end
    local lines = { string.format("# Row #%d", idx), "" }
    for _, m in ipairs(grid_state.rs:metadata()) do
      local k = m.jsonColumnName or m.columnName
      local v = row[k]
      table.insert(lines, string.format("- **%s** (`%s`): %s", k, m.columnTypeName or "", v == nil and "<NULL>" or tostring(v)))
    end
    open_float("Record Card #" .. idx, lines, "markdown")
  end, "Vertical Record Card")

  map("m", function()
    local idx = current_row_index()
    if idx then
      grid_state.marked_row = idx
      vim.notify("Marked row #" .. idx .. " for vertical diff (press = on another row)", vim.log.levels.INFO)
    end
  end, "Mark row for diff")

  map("=", function()
    local idx, row_b = current_row_index()
    if not idx or not grid_state.marked_row then
      vim.notify("Mark Row A first with `m`, then press `=` on Row B", vim.log.levels.WARN)
      return
    end
    local rows = grid_state.rs:rows()
    local row_a = rows[grid_state.marked_row]
    if not row_a then return end
    local lines = {
      string.format("# Vertical Row Diff: Row #%d vs Row #%d", grid_state.marked_row, idx),
      "",
      "| Column | Row #" .. grid_state.marked_row .. " | Row #" .. idx .. " |",
      "| :--- | :--- | :--- |",
    }
    local diffs = 0
    for _, m in ipairs(grid_state.rs:metadata()) do
      local k = m.jsonColumnName or m.columnName
      local va = row_a[k] == nil and "<NULL>" or tostring(row_a[k])
      local vb = row_b[k] == nil and "<NULL>" or tostring(row_b[k])
      if va ~= vb then
        diffs = diffs + 1
        table.insert(lines, string.format("| **%s** | %s | %s |", k, va:gsub("|", "\\|"), vb:gsub("|", "\\|")))
      end
    end
    if diffs == 0 then
      table.insert(lines, "| *(identical)* | — | — |")
    end
    open_float("Row Diff", lines, "markdown")
  end, "Two-Row Vertical Diff")

  map("A", function()
    if not grid_state.rs or #grid_state.col_keys == 0 then return end
    vim.ui.select(grid_state.col_keys, { prompt = "Column Aggregates:" }, function(col_key)
      if not col_key then return end
      local agg = M.column_aggregates(grid_state.rs:rows(), col_key)
      local lines = {
        "# Column Aggregates: " .. col_key,
        "",
        string.format("- **Count**: %d", agg.count),
        string.format("- **Distinct**: %d", agg.distinct),
        string.format("- **Nulls**: %d", agg.nulls),
      }
      if agg.sum then
        table.insert(lines, string.format("- **Sum**: %s", tostring(agg.sum)))
        table.insert(lines, string.format("- **Avg**: %.4f", agg.avg))
        table.insert(lines, string.format("- **Min**: %s", tostring(agg.min)))
        table.insert(lines, string.format("- **Max**: %s", tostring(agg.max)))
      end
      open_float("Aggregates: " .. col_key, lines, "markdown")
    end)
  end, "Column Aggregates")

  map("Y", function()
    if not grid_state.rs then return end
    local cols = grid_state.col_keys
    local out = { table.concat(cols, "\t") }
    for _, r in ipairs(grid_state.rs:rows()) do
      local vals = {}
      for _, c in ipairs(cols) do
        table.insert(vals, r[c] == nil and "" or tostring(r[c]))
      end
      table.insert(out, table.concat(vals, "\t"))
    end
    vim.fn.setreg("+", table.concat(out, "\n"))
    vim.notify(string.format("Yanked %d row(s) with headers to clipboard (+)", #grid_state.rs:rows()), vim.log.levels.INFO)
  end, "Yank grid with headers")

  map("gD", function()
    if grid_state.rs then
      require("super_sql.integrations.super_datatables").open_result_set(grid_state.rs, grid_state.meta_info)
    end
  end, "Open in super-datatables.nvim")

  return grid_state
end

return M
