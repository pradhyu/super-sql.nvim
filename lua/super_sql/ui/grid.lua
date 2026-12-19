--- Flagship Snappy Virtual DataTable Viewer for super-sql.nvim.
--- Features:
---   * ASCII & UI border themes (`gA` toggle ASCII/UI, `gB` cycle unicode/rounded/heavy/ascii)
---   * 10-Color Rainbow Columns (`gr`), Zebra Row Banding (`gz`), Numeric Heatmap (`gm`)
---   * Viewport-only ephemeral `nvim_set_decoration_provider` (0ms lag on 10k+ rows)
---   * Interactive Filtering (`f`, `fv` ==, `fx` !=, `/` global search, `F`/`<C-f>` clear)
---   * Type-Aware Sorting (`s` ASC ▲, `S` DESC ▼, or click column header with mouse!)
---   * Column Management (`gp` pin, `gh`/`gH` hide/unhide, `gc` fuzzy jump, `<Tab>`/`<S-Tab>`/`H`/`L`)
---   * Full Mouse Support (click header to sort, click cell to focus, double-click for Card/JSON)
---   * Record Card (`K`), Two-Row Vertical Diff (`m`/`=`), Aggregates (`A`), Multi-Style Export (`gt`), `?` Cheatsheet

local config = require("super_sql.config")
local state = require("super_sql.core.state")
local highlights = require("super_sql.ui.highlights")

local M = {}

local BORDERS = {
  unicode = { tl = "┌", tm = "┬", tr = "┐", ml = "├", mm = "┼", mr = "┤", bl = "└", bm = "┴", br = "┘", h = "─", v = "│" },
  rounded = { tl = "╭", tm = "┬", tr = "╮", ml = "├", mm = "┼", mr = "┤", bl = "╰", bm = "┴", br = "╯", h = "─", v = "│" },
  heavy   = { tl = "┏", tm = "┳", tr = "┓", ml = "┣", mm = "╋", mr = "┫", bl = "┗", bm = "┻", br = "┛", h = "━", v = "┃" },
  ascii   = { tl = "+", tm = "+", tr = "+", ml = "+", mm = "+", mr = "+", bl = "+", bm = "+", br = "+", h = "-", v = "|" },
}
local BORDER_ORDER = { "unicode", "rounded", "heavy", "ascii" }

local hl_ns = vim.api.nvim_create_namespace("super_sql_grid_hl")
local buf_views = {} -- bufnr -> grid_mgr (multi-tab container for zero-overhead viewport decorator)
local decorator_ready = false
local TAB_OFFSET = 1 -- line 1 (row 0) is the clickable Result Tab Bar

local function derive_tab_title(meta_info, rs, seq)
  if meta_info and meta_info.title and meta_info.title ~= "" then
    return meta_info.title
  end
  local sql = meta_info and meta_info.sql or ""
  if sql ~= "" then
    local tbl = sql:match("[Ff][Rr][Oo][Mm]%s+[A-Za-z0-9_$#]+%.([A-Za-z0-9_$#]+)")
      or sql:match("[Ff][Rr][Oo][Mm]%s+([A-Za-z0-9_$#]+)")
    if tbl then
      return tbl:upper():sub(1, 18)
    end
    if sql:upper():find("DBMS_OUTPUT") or sql:upper():match("^%s*DECLARE") or sql:upper():match("^%s*BEGIN") then
      return "PL/SQL"
    end
  end
  if rs and rs:metadata() and rs:metadata()[1] then
    return "Result " .. tostring(seq)
  end
  return "Output " .. tostring(seq)
end

local function str_display(val, max_w, null_str)
  if val == nil or val == vim.NIL then
    return null_str
  end
  local s = tostring(val):gsub("\r?\n", "↵")
  if max_w and vim.fn.strdisplaywidth(s) > max_w then
    -- Trim safely
    local out = s:sub(1, math.max(1, max_w - 1))
    while vim.fn.strdisplaywidth(out) >= max_w and #out > 1 do
      out = out:sub(1, -2)
    end
    return out .. "…"
  end
  return s
end

local function pad_right(s, width)
  local diff = width - vim.fn.strdisplaywidth(s)
  return diff > 0 and (s .. string.rep(" ", diff)) or s
end

local function pad_left(s, width)
  local diff = width - vim.fn.strdisplaywidth(s)
  return diff > 0 and (string.rep(" ", diff) .. s) or s
end

local function is_numeric_type(tname)
  tname = (tname or ""):upper()
  return tname == "NUMBER" or tname == "FLOAT" or tname == "BINARY_FLOAT" or tname == "BINARY_DOUBLE" or tname == "INTEGER"
end

local function ensure_decorator()
  highlights.setup()
  if decorator_ready then
    return
  end
  decorator_ready = true

  vim.api.nvim_set_decoration_provider(hl_ns, {
    on_win = function(_, _, buf)
      return buf_views[buf] ~= nil
    end,
    on_line = function(_, _, buf, row)
      local mgr = buf_views[buf]
      local gs = mgr and mgr.tabs and mgr.tabs[mgr.active_idx]
      if not gs then
        return
      end
      local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
      if not line or line == "" then
        return
      end

      -- Row 0: Clickable Multi-Tab Bar
      if row == 0 then
        vim.api.nvim_buf_set_extmark(buf, hl_ns, 0, 0, {
          end_col = #line,
          hl_group = "SuperSqlNavRule",
          ephemeral = true,
        })
        for _, tsp in ipairs(mgr.tab_spans or {}) do
          vim.api.nvim_buf_set_extmark(buf, hl_ns, 0, tsp.b_start, {
            end_col = math.min(#line, tsp.b_end),
            hl_group = tsp.active and "SuperSqlNavTitle" or "SuperSqlNavHint",
            priority = 160,
            ephemeral = true,
          })
          if tsp.x_start and tsp.x_end then
            vim.api.nvim_buf_set_extmark(buf, hl_ns, 0, tsp.x_start, {
              end_col = math.min(#line, tsp.x_end),
              hl_group = tsp.active and "SuperSqlNavInvalid" or "SuperSqlNavHint",
              priority = 180,
              ephemeral = true,
            })
          end
        end
        return
      end

      if not gs.col_spans or #gs.col_spans == 0 then
        return
      end

      local tbl_row = row - TAB_OFFSET -- 0=top border, 1=header, 2=sep, 3..=data
      local data_end_row = 2 + #(gs.view_rows or {})
      -- Top, header-sep, and bottom border rules
      if tbl_row == 0 or tbl_row == 2 or tbl_row == data_end_row + 1 then
        vim.api.nvim_buf_set_extmark(buf, hl_ns, row, 0, {
          end_col = #line,
          hl_group = "SuperSqlGridBorder",
          ephemeral = true,
        })
        return
      end

      -- Footer lines below bottom border
      if tbl_row > data_end_row + 1 then
        vim.api.nvim_buf_set_extmark(buf, hl_ns, row, 0, {
          end_col = #line,
          hl_group = "SuperSqlGridFooter",
          ephemeral = true,
        })
        return
      end

      local spans = gs.line_spans and gs.line_spans[tbl_row + 1]
      if not spans then
        return
      end

      -- Header row (tbl_row == 1)
      if tbl_row == 1 then
        vim.api.nvim_buf_set_extmark(buf, hl_ns, row, 0, {
          end_col = #line,
          hl_group = "SuperSqlGridBorder",
          ephemeral = true,
        })
        for _, sp in ipairs(spans) do
          local ridx = ((sp.orig_idx - 1) % highlights.num_rainbow) + 1
          local hlg = gs.rainbow and ("SuperSqlRainbowHeader" .. ridx) or "SuperSqlGridHeader"
          vim.api.nvim_buf_set_extmark(buf, hl_ns, row, sp.b_start, {
            end_col = math.min(#line, sp.b_end),
            hl_group = hlg,
            ephemeral = true,
          })
        end
        return
      end

      -- Data rows (tbl_row >= 3 and tbl_row <= data_end_row)
      local data_idx = tbl_row - 2
      local is_zebra = gs.zebra and ((data_idx % 2) == 0)
      if is_zebra then
        vim.api.nvim_buf_set_extmark(buf, hl_ns, row, 0, {
          line_hl_group = "SuperSqlGridZebra",
          ephemeral = true,
        })
      end
      vim.api.nvim_buf_set_extmark(buf, hl_ns, row, 0, {
        end_col = #line,
        hl_group = "SuperSqlGridBorder",
        priority = 50,
        ephemeral = true,
      })

      local row_obj = gs.view_rows[data_idx]
      for _, sp in ipairs(spans) do
        local val = row_obj and row_obj[sp.key]
        local hlg
        if val == nil or val == vim.NIL then
          hlg = is_zebra and "SuperSqlGridNullZebra" or "SuperSqlGridNull"
        elseif gs.heatmap and sp.is_numeric and gs.num_ranges and gs.num_ranges[sp.key] then
          local num = tonumber(val)
          local nr = gs.num_ranges[sp.key]
          if num and nr.max > nr.min then
            local ratio = (num - nr.min) / (nr.max - nr.min)
            local bucket = math.max(1, math.min(5, math.floor(ratio * 4.999) + 1))
            hlg = "SuperSqlHeat" .. bucket
          end
        end
        if not hlg and gs.rainbow then
          local ridx = ((sp.orig_idx - 1) % highlights.num_rainbow) + 1
          hlg = is_zebra and ("SuperSqlRainbowZebra" .. ridx) or ("SuperSqlRainbow" .. ridx)
        end
        if hlg then
          vim.api.nvim_buf_set_extmark(buf, hl_ns, row, sp.b_start, {
            end_col = math.min(#line, sp.b_end),
            hl_group = hlg,
            priority = 120,
            ephemeral = true,
          })
        end
      end
    end,
  })
end

--- Apply active filters, global search, and sorting to raw rows (pure & testable).
---@param rows table[]
---@param opts { filters?: table[], search?: string, sort?: { key: string, dir: "asc"|"desc", is_numeric?: boolean } }
---@return table[]
function M.apply_view(rows, opts)
  opts = opts or {}
  local filters = opts.filters or {}
  local search = (opts.search and opts.search ~= "") and opts.search:lower() or nil
  local sort = opts.sort

  local out = {}
  for _, r in ipairs(rows or {}) do
    local keep = true
    for _, f in ipairs(filters) do
      local raw = r[f.key]
      local is_null = (raw == nil or raw == vim.NIL)
      local s_val = is_null and "" or tostring(raw)
      local op = f.op or "contains"
      if op == "==" then
        if is_null and f.value == "<NULL>" then
          keep = true
        else
          keep = (not is_null) and (s_val:lower() == tostring(f.value):lower())
        end
      elseif op == "!=" then
        if f.value == "<NULL>" then
          keep = not is_null
        else
          keep = is_null or (s_val:lower() ~= tostring(f.value):lower())
        end
      elseif op == ">" or op == ">=" or op == "<" or op == "<=" then
        local a, b = tonumber(raw), tonumber(f.value)
        if a and b then
          if op == ">" then keep = a > b
          elseif op == ">=" then keep = a >= b
          elseif op == "<" then keep = a < b
          else keep = a <= b end
        else
          if op == ">" then keep = s_val > tostring(f.value)
          elseif op == ">=" then keep = s_val >= tostring(f.value)
          elseif op == "<" then keep = s_val < tostring(f.value)
          else keep = s_val <= tostring(f.value) end
        end
      elseif op == "~" then
        local ok_m, m = pcall(string.match, s_val:lower(), tostring(f.value):lower())
        keep = ok_m and m ~= nil
      else
        keep = s_val:lower():find(tostring(f.value):lower(), 1, true) ~= nil
      end
      if not keep then break end
    end

    if keep and search then
      local matched = false
      for _, v in pairs(r) do
        if v ~= nil and v ~= vim.NIL and tostring(v):lower():find(search, 1, true) then
          matched = true
          break
        end
      end
      keep = matched
    end

    if keep then
      table.insert(out, r)
    end
  end

  if sort and sort.key then
    local k = sort.key
    local asc = sort.dir ~= "desc"
    table.sort(out, function(a, b)
      local va, vb = a[k], b[k]
      local na, nb = (va == nil or va == vim.NIL), (vb == nil or vb == vim.NIL)
      if na and nb then return false end
      if na then return false end -- nulls always sort last
      if nb then return true end
      local num_a, num_b = tonumber(va), tonumber(vb)
      if num_a and num_b then
        if asc then return num_a < num_b else return num_a > num_b end
      end
      local sa, sb = tostring(va):lower(), tostring(vb):lower()
      if asc then return sa < sb else return sa > sb end
    end)
  end

  return out
end

--- Compute quick aggregates for a column across visible rows.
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
  return {
    column = col_key,
    count = count,
    distinct = vim.tbl_count(distinct),
    nulls = nulls,
    sum = num_count > 0 and sum or nil,
    avg = num_count > 0 and (sum / num_count) or nil,
    min = min_v,
    max = max_v,
  }
end

--- Format a ResultSet (with optional border_style, sort, pinned/hidden cols) into lines + byte spans.
---@param rs table ResultSet instance
---@param meta_info? table
---@param view_opts? table { border_style?, sort?, pinned?, hidden?, rows_override? }
function M.format_table(rs, meta_info, view_opts)
  view_opts = view_opts or {}
  local cfg = config.get().execution
  local max_w = cfg.max_column_width or 60
  local null_str = cfg.null_display or "<NULL>"
  local style_name = view_opts.border_style or (config.get().ui and config.get().ui.grid and config.get().ui.grid.border_style) or "unicode"
  local b = BORDERS[style_name] or BORDERS.unicode

  local raw_meta = rs and rs:metadata() or {}
  local rows = view_opts.rows_override or (rs and rs:rows() or {})

  if #raw_meta == 0 then
    if meta_info and meta_info.formatted_output then
      return vim.split(meta_info.formatted_output, "\n", { plain = true }), {}, {}, {}
    end
    local out = {}
    for _, line in ipairs((meta_info and meta_info.messages) or { "(no rows)" }) do
      table.insert(out, line)
    end
    return out, {}, {}, {}
  end

  -- Build ordered visible column descriptors (pinned first, excluding hidden)
  local hidden = view_opts.hidden or {}
  local pinned = view_opts.pinned or {}
  local pinned_cols, normal_cols = {}, {}
  for i, m in ipairs(raw_meta) do
    local key = m.jsonColumnName or m.columnName or ("COL_" .. i)
    if not hidden[key] then
      local entry = {
        orig_idx = i,
        key = key,
        meta = m,
        is_numeric = is_numeric_type(m.columnTypeName),
        is_pinned = pinned[key] == true,
      }
      if entry.is_pinned then
        table.insert(pinned_cols, entry)
      else
        table.insert(normal_cols, entry)
      end
    end
  end
  local visible_cols = vim.list_extend(pinned_cols, normal_cols)
  if #visible_cols == 0 then
    return { "(All columns hidden — press `gH` to unhide all)" }, {}, {}, {}
  end

  local sort = view_opts.sort
  local col_keys = {}
  local col_widths = {}
  local header_labels = {}
  for i, c in ipairs(visible_cols) do
    col_keys[i] = c.key
    local label = (c.is_pinned and "📌" or "") .. c.key
    if sort and sort.key == c.key then
      label = label .. (sort.dir == "desc" and " ▼" or " ▲")
    end
    header_labels[i] = label
    col_widths[i] = math.min(max_w, math.max(3, vim.fn.strdisplaywidth(label)))
  end

  -- Sample first 200 rows for O(1) column width calculation + compute numeric min/max for heatmap
  local num_ranges = {}
  local sample_limit = math.min(#rows, 200)
  for idx = 1, sample_limit do
    local r = rows[idx]
    for i, c in ipairs(visible_cols) do
      local raw_v = r[c.key]
      local disp = str_display(raw_v, max_w, null_str)
      local w = vim.fn.strdisplaywidth(disp)
      if w > col_widths[i] then
        col_widths[i] = math.min(max_w, w)
      end
      if c.is_numeric and raw_v ~= nil and raw_v ~= vim.NIL then
        local n = tonumber(raw_v)
        if n then
          local nr = num_ranges[c.key]
          if not nr then
            num_ranges[c.key] = { min = n, max = n }
          else
            if n < nr.min then nr.min = n end
            if n > nr.max then nr.max = n end
          end
        end
      end
    end
  end

  local function rule(left, mid, right)
    local segs = {}
    for _, w in ipairs(col_widths) do
      table.insert(segs, string.rep(b.h, w + 2))
    end
    return left .. table.concat(segs, mid) .. right
  end

  local v_sep = b.v
  local v_len = #v_sep
  local lines = {}
  local line_spans = {} -- 1-based line_num -> { { key, orig_idx, is_numeric, b_start, b_end }... }

  local function build_row(cells_text)
    local parts = { v_sep }
    local spans = {}
    local byte_pos = v_len
    for i, text in ipairs(cells_text) do
      local cell = " " .. text .. " "
      local b_start = byte_pos
      local b_end = byte_pos + #cell
      table.insert(spans, {
        key = visible_cols[i].key,
        orig_idx = visible_cols[i].orig_idx,
        vis_idx = i,
        is_numeric = visible_cols[i].is_numeric,
        b_start = b_start,
        b_end = b_end,
      })
      table.insert(parts, cell)
      table.insert(parts, v_sep)
      byte_pos = b_end + v_len
    end
    return table.concat(parts), spans
  end

  table.insert(lines, rule(b.tl, b.tm, b.tr))

  local hdr_texts = {}
  for i, label in ipairs(header_labels) do
    hdr_texts[i] = pad_right(label, col_widths[i])
  end
  local hdr_line, hdr_spans = build_row(hdr_texts)
  table.insert(lines, hdr_line)
  line_spans[#lines] = hdr_spans

  table.insert(lines, rule(b.ml, b.mm, b.mr))

  for _, r in ipairs(rows) do
    local row_texts = {}
    for i, c in ipairs(visible_cols) do
      local disp = str_display(r[c.key], max_w, null_str)
      row_texts[i] = (c.is_numeric and disp ~= null_str)
        and pad_left(disp, col_widths[i])
        or pad_right(disp, col_widths[i])
    end
    local r_line, r_spans = build_row(row_texts)
    table.insert(lines, r_line)
    line_spans[#lines] = r_spans
  end

  table.insert(lines, rule(b.bl, b.bm, b.br))

  local total_raw = rs and #rs:rows() or #rows
  local more_hint = (rs and rs:has_next()) and " (more available — press ]p)" or ""
  if #rows ~= total_raw then
    table.insert(lines, string.format("-- Showing %d of %d filtered row(s)%s │ Press `?` for shortcuts", #rows, total_raw, more_hint))
  else
    table.insert(lines, string.format("-- %d row(s)%s │ Press `?` for shortcuts", #rows, more_hint))
  end

  if meta_info and meta_info.messages and #meta_info.messages > 0 then
    table.insert(lines, "")
    table.insert(lines, "-- DBMS_OUTPUT / Feedback:")
    for _, msg in ipairs(meta_info.messages) do
      table.insert(lines, "  " .. msg)
    end
  end

  return lines, col_widths, col_keys, {
    line_spans = line_spans,
    col_spans = hdr_spans,
    num_ranges = num_ranges,
    visible_cols = visible_cols,
  }
end

local function open_float(title, lines, ft, extra_keys)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = ft or "markdown"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local width = math.min(math.floor(vim.o.columns * 0.82), 104)
  local height = math.min(math.floor(vim.o.lines * 0.78), math.max(8, #lines + 2))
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
  local close = function()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  vim.keymap.set("n", "q", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "?", close, { buffer = buf, silent = true })
  for lhs, fn in pairs(extra_keys or {}) do
    vim.keymap.set("n", lhs, function() fn(buf, win, close) end, { buffer = buf, silent = true })
  end
  return buf, win
end

--- Build multi-style text table export (markdown, ascii, unicode, csv, json, insert).
function M.export_text(fmt, col_keys, rows)
  fmt = (fmt or "markdown"):lower()
  if fmt == "json" then
    return vim.json.encode(rows)
  elseif fmt == "csv" then
    local out = { table.concat(col_keys, ",") }
    for _, r in ipairs(rows) do
      local cells = {}
      for _, k in ipairs(col_keys) do
        local v = r[k] == nil and "" or tostring(r[k])
        if v:find('[,"\n]') then v = '"' .. v:gsub('"', '""') .. '"' end
        table.insert(cells, v)
      end
      table.insert(out, table.concat(cells, ","))
    end
    return table.concat(out, "\n")
  elseif fmt == "insert" then
    local cols_s = table.concat(col_keys, ", ")
    local out = {}
    for _, r in ipairs(rows) do
      local vals = {}
      for _, k in ipairs(col_keys) do
        local v = r[k]
        if v == nil or v == vim.NIL then table.insert(vals, "NULL")
        elseif type(v) == "number" then table.insert(vals, tostring(v))
        else table.insert(vals, "'" .. tostring(v):gsub("'", "''") .. "'") end
      end
      table.insert(out, string.format("INSERT INTO EXPORT_TABLE (%s) VALUES (%s);", cols_s, table.concat(vals, ", ")))
    end
    return table.concat(out, "\n")
  elseif fmt == "markdown" then
    local out = {
      "| " .. table.concat(col_keys, " | ") .. " |",
      "| " .. table.concat(vim.tbl_map(function() return "---" end, col_keys), " | ") .. " |",
    }
    for _, r in ipairs(rows) do
      local vals = {}
      for _, k in ipairs(col_keys) do
        local v = r[k] == nil and "NULL" or tostring(r[k]):gsub("|", "\\|")
        table.insert(vals, v)
      end
      table.insert(out, "| " .. table.concat(vals, " | ") .. " |")
    end
    return table.concat(out, "\n")
  end
  -- ascii or unicode box table
  local fake_meta = vim.tbl_map(function(k) return { jsonColumnName = k, columnName = k } end, col_keys)
  local fake_rs = { metadata = function() return fake_meta end, rows = function() return rows end, has_next = function() return false end }
  local lines = M.format_table(fake_rs, {}, { border_style = fmt == "ascii" and "ascii" or "unicode" })
  -- Strip trailing summary line
  table.remove(lines, #lines)
  return table.concat(lines, "\n")
end

--- Open or append a new closable tab in the bottom Virtual DataTable Viewer.
---@param rs? table ResultSet
---@param meta_info? table
function M.show(rs, meta_info)
  ensure_decorator()
  meta_info = meta_info or {}
  local mgr = state.active_grid
  local buf, win

  if mgr and mgr.buf and vim.api.nvim_buf_is_valid(mgr.buf) then
    buf = mgr.buf
    win = mgr.win
  else
    buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "supersql_grid"
    mgr = {
      buf = buf,
      win = nil,
      tabs = {},
      active_idx = 0,
      next_seq = 1,
      tab_spans = {},
      keymaps_bound = false,
    }
  end

  if not win or not vim.api.nvim_win_is_valid(win) then
    local height = math.max(10, math.floor(vim.o.lines * (config.get().ui.results.height or 0.35)))
    vim.cmd("botright " .. height .. "split")
    win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
    vim.wo[win].wrap = false
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].cursorline = true
    vim.wo[win].signcolumn = "no"
    vim.wo[win].winhighlight = "Normal:Normal,NormalNC:Normal"
  end

  mgr.win = win
  local prev_tab = mgr.tabs[mgr.active_idx]
  local grid_cfg = (config.get().ui and config.get().ui.grid) or {}
  local seq = mgr.next_seq
  mgr.next_seq = seq + 1

  local new_tab = {
    seq = seq,
    title = derive_tab_title(meta_info, rs, seq),
    pinned_tab = false,
    rs = rs,
    meta_info = meta_info,
    border_style = (prev_tab and prev_tab.border_style) or grid_cfg.border_style or "unicode",
    rainbow = prev_tab and prev_tab.rainbow ~= nil and prev_tab.rainbow or (grid_cfg.rainbow_columns ~= false),
    zebra = prev_tab and prev_tab.zebra ~= nil and prev_tab.zebra or (grid_cfg.zebra_rows ~= false),
    heatmap = prev_tab and prev_tab.heatmap or (grid_cfg.heatmap == true),
    filters = {},
    search = nil,
    sort = nil,
    pinned = {},
    hidden = {},
    marked_row = nil,
    view_rows = {},
    col_keys = {},
    col_spans = {},
    line_spans = {},
    num_ranges = {},
  }

  table.insert(mgr.tabs, new_tab)
  mgr.active_idx = #mgr.tabs
  -- Keep compatibility fields pointing at active tab (e.g. for `<leader>od` datatables bridge)
  mgr.rs = new_tab.rs
  mgr.meta_info = new_tab.meta_info
  mgr.view_rows = new_tab.view_rows
  mgr.col_keys = new_tab.col_keys
  mgr.border_style = new_tab.border_style
  mgr.rainbow = new_tab.rainbow
  mgr.zebra = new_tab.zebra
  state.active_grid = mgr
  buf_views[buf] = mgr

  local function active_tab()
    return mgr.tabs[mgr.active_idx]
  end

  local function build_tab_bar()
    local parts = {}
    local spans = {}
    local byte_pos = 0
    for i, t in ipairs(mgr.tabs) do
      if i > 1 then
        table.insert(parts, " │ ")
        byte_pos = byte_pos + #" │ "
      end
      local pin = t.pinned_tab and "📌" or ""
      local prefix = string.format(" %s%d:%s ", pin, i, t.title)
      local close_btn = "× "
      local b_start = byte_pos
      local x_start = b_start + #prefix
      local x_end = x_start + #close_btn
      local b_end = x_end
      table.insert(spans, {
        idx = i,
        b_start = b_start,
        b_end = b_end,
        x_start = x_start,
        x_end = x_end,
        active = (i == mgr.active_idx),
      })
      table.insert(parts, prefix .. close_btn)
      byte_pos = b_end
    end
    mgr.tab_spans = spans
    return table.concat(parts)
  end

  local function render()
    if not vim.api.nvim_buf_is_valid(buf) then return end
    local gs = active_tab()
    if not gs then
      if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
      return
    end
    local raw_rows = gs.rs and gs.rs:rows() or {}
    gs.view_rows = M.apply_view(raw_rows, { filters = gs.filters, search = gs.search, sort = gs.sort })
    local tbl_lines, _, col_keys, layout = M.format_table(gs.rs, gs.meta_info, {
      border_style = gs.border_style,
      sort = gs.sort,
      pinned = gs.pinned,
      hidden = gs.hidden,
      rows_override = gs.view_rows,
    })
    gs.col_keys = col_keys
    gs.line_spans = layout and layout.line_spans or {}
    gs.col_spans = layout and layout.col_spans or {}
    gs.num_ranges = layout and layout.num_ranges or {}

    -- Sync convenience mirrors on mgr
    mgr.rs = gs.rs
    mgr.meta_info = gs.meta_info
    mgr.view_rows = gs.view_rows
    mgr.col_keys = gs.col_keys
    mgr.border_style = gs.border_style
    mgr.rainbow = gs.rainbow
    mgr.zebra = gs.zebra

    local tab_bar = build_tab_bar()
    local all_lines = { tab_bar }
    for _, l in ipairs(tbl_lines) do
      table.insert(all_lines, l)
    end

    local cursor = vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_cursor(win) or { 5, 2 }
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, all_lines)
    vim.bo[buf].modifiable = false
    if vim.api.nvim_win_is_valid(win) then
      local clamped_row = math.max(1, math.min(#all_lines, cursor[1]))
      pcall(vim.api.nvim_win_set_cursor, win, { clamped_row, cursor[2] })

      local pills = {}
      if #gs.filters > 0 then
        table.insert(pills, string.format("%%#SuperSqlGridFilter#Filters:%d%%*", #gs.filters))
      end
      if gs.search and gs.search ~= "" then
        table.insert(pills, string.format("%%#SuperSqlGridFilter#/%s%%*", gs.search))
      end
      if gs.sort then
        table.insert(pills, string.format("Sort:%s%s", gs.sort.key, gs.sort.dir == "desc" and "▼" or "▲"))
      end
      local mode_badge = gs.border_style == "ascii" and "ASCII" or gs.border_style:upper()
      local flags = (gs.rainbow and "🌈" or "") .. (gs.zebra and "🦓" or "") .. (gs.heatmap and "🔥" or "")
      local more = (gs.rs and gs.rs:has_next()) and "+" or ""
      local elapsed = gs.meta_info.elapsed_ms and (tostring(gs.meta_info.elapsed_ms) .. "ms") or ""
      local pill_str = #pills > 0 and (" │ " .. table.concat(pills, " ")) or ""
      vim.wo[win].winbar = string.format(
        " %%#Title#󰓫 Results (%d/%d)%%* [%s %s] │ %d/%d%s rows %s%s │ [1-9/Click]Tab [x]CloseTab [?]Help",
        mgr.active_idx,
        #mgr.tabs,
        mode_badge,
        flags,
        #gs.view_rows,
        #raw_rows,
        more,
        elapsed,
        pill_str
      )
    end
  end

  local function close_tab(idx)
    idx = idx or mgr.active_idx
    if idx < 1 or idx > #mgr.tabs then return end
    local removed = table.remove(mgr.tabs, idx)
    if removed and removed.rs and type(removed.rs.close) == "function" then
      pcall(function() removed.rs:close() end)
    end
    if #mgr.tabs == 0 then
      mgr.active_idx = 0
      if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_close(win, true)
      end
      return
    end
    mgr.active_idx = math.min(idx, #mgr.tabs)
    render()
  end

  local function switch_tab(idx)
    if idx >= 1 and idx <= #mgr.tabs then
      mgr.active_idx = idx
      render()
    end
  end

  mgr.render = render
  mgr.close_tab = close_tab
  mgr.switch_tab = switch_tab

  if mgr.keymaps_bound then
    render()
    return mgr
  end
  mgr.keymaps_bound = true

  local function current_cell()
    local gs = active_tab()
    if not gs or not vim.api.nvim_win_is_valid(win) then return nil, nil, nil end
    local row, col = unpack(vim.api.nvim_win_get_cursor(win))
    local tbl_line = row - TAB_OFFSET
    local spans = gs.line_spans[tbl_line] or gs.col_spans or {}
    local active_span = spans[1]
    for _, sp in ipairs(spans) do
      if col >= sp.b_start and col <= sp.b_end then
        active_span = sp
        break
      end
    end
    local data_idx = tbl_line - 3
    local row_obj = (data_idx >= 1 and data_idx <= #gs.view_rows) and gs.view_rows[data_idx] or nil
    return data_idx, row_obj, active_span
  end

  local function jump_col(delta)
    local gs = active_tab()
    if not gs or not vim.api.nvim_win_is_valid(win) then return end
    local row, col = unpack(vim.api.nvim_win_get_cursor(win))
    local spans = gs.line_spans[row - TAB_OFFSET] or gs.col_spans
    if not spans or #spans == 0 then return end
    local cur_i = 1
    for i, sp in ipairs(spans) do
      if col >= sp.b_start and col <= sp.b_end then cur_i = i break end
    end
    local next_i = ((cur_i - 1 + delta) % #spans) + 1
    vim.api.nvim_win_set_cursor(win, { row, spans[next_i].b_start + 1 })
  end

  local function toggle_sort_col(col_key, forced_dir)
    local gs = active_tab()
    if not gs or not col_key then return end
    if forced_dir then
      gs.sort = { key = col_key, dir = forced_dir }
    elseif gs.sort and gs.sort.key == col_key then
      gs.sort.dir = gs.sort.dir == "asc" and "desc" or "asc"
    else
      gs.sort = { key = col_key, dir = "asc" }
    end
    render()
  end

  local function show_record_card()
    local gs = active_tab()
    local idx, row_obj, sp = current_cell()
    if not gs or not row_obj then return end
    if sp and row_obj[sp.key] and type(row_obj[sp.key]) == "string" and row_obj[sp.key]:match("^%s*[%{%[]") then
      local ok_j, decoded = pcall(vim.json.decode, row_obj[sp.key])
      if ok_j then
        local pretty = vim.inspect(decoded)
        local ok_py, res = pcall(function()
          return vim.system({ "python3", "-m", "json.tool" }, { stdin = row_obj[sp.key], text = true }):wait()
        end)
        if ok_py and res and res.code == 0 and res.stdout then pretty = res.stdout end
        open_float(string.format("JSON Cell: %s (Row #%d)", sp.key, idx), vim.split(pretty, "\n", { plain = true }), "json")
        return
      end
    end
    local lines = { string.format("# Record Card — Row #%d (%s)", idx, gs.title), "" }
    for _, m in ipairs(gs.rs:metadata()) do
      local k = m.jsonColumnName or m.columnName
      local v = row_obj[k]
      table.insert(lines, string.format("- **%s** (`%s`): %s", k, m.columnTypeName or "", v == nil and "<NULL>" or tostring(v)))
    end
    open_float("Record Card #" .. idx, lines, "markdown")
  end

  local function show_cheatsheet()
    local gs = active_tab()
    if not gs then return end
    local lines = {
      "# 󰓫 SuperSql Multi-Tab DataTable Viewer — Shortcuts & Modes",
      "",
      string.format(
        "> Active Tab: **%d/%d (%s)** │ **Border:** `%s` │ **Rainbow:** `%s` │ **Zebra:** `%s` │ **Heatmap:** `%s`",
        mgr.active_idx, #mgr.tabs, gs.title, gs.border_style,
        gs.rainbow and "ON" or "OFF", gs.zebra and "ON" or "OFF", gs.heatmap and "ON" or "OFF"
      ),
      "",
      "## Result Tabs (Bottom Multi-Tab Bar)",
      "| Key / Mouse | Action |",
      "| :--- | :--- |",
      "| **Click Tab** or `1`–`9` or `]` / `[` | Switch between open query result tabs |",
      "| **Click `×`** or `x` | Close active (or clicked) result tab |",
      "| `X` | Close all other result tabs (keep current) |",
      "| `P` | Pin / Unpin current result tab |",
      "| `q` | Hide bottom Results pane (keeps tabs open) |",
      "",
      "## Navigation & Mouse",
      "| Key / Mouse | Action |",
      "| :--- | :--- |",
      "| `<Tab>` / `<S-Tab>` or `L` / `H` / `gc` | Hop / fuzzy-jump between columns |",
      "| `]p` | Stream next page from live Oracle cursor |",
      "| **Left-Click Column Header** | Sort Ascending ▲ / Descending ▼ |",
      "| **Double-Click Data Cell** | Vertical Record Card (or pretty JSON viewer) |",
      "",
      "## Visual Modes (ASCII / UI / Colors)",
      "| Key | Action |",
      "| :--- | :--- |",
      "| `gA` / `gB` | Toggle **ASCII ↔ UI** / Cycle (`unicode` → `rounded` → `heavy` → `ascii`) |",
      "| `gr` / `gz` / `gm` | Toggle **Rainbow Columns** / **Zebra Banding** / **Numeric Heatmap** |",
      "",
      "## Filtering, Sorting, Columns & Export",
      "| Key | Action |",
      "| :--- | :--- |",
      "| `s` / `S` | Sort column under cursor ASC ▲ / DESC ▼ |",
      "| `f` / `fv` / `fx` / `/` | Filter expression / `==` cell / `!=` cell / Global search |",
      "| `F` / `<C-f>` | Pop last filter / Clear all filters & sort |",
      "| `gp` / `gh` / `gH` | Pin column / Hide column / Unhide all columns |",
      "| `K` / `m`+`=` / `A` | Record Card / Two-Row Vertical Diff / Column Aggregates |",
      "| `y` / `Y` / `gt` / `gD` | Yank cell / Yank table+headers / Export preview / super-datatables |",
    }
    open_float("SuperSql DataTable Cheatsheet (? / q / Esc)", lines, "markdown")
  end

  render()

  local map = function(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, desc = "SuperSql Grid: " .. desc })
  end

  -- Result Tab management
  for i = 1, 9 do
    map(tostring(i), function() switch_tab(i) end, "Switch to result tab " .. i)
  end
  map("]", function() if #mgr.tabs > 0 then switch_tab((mgr.active_idx % #mgr.tabs) + 1) end end, "Next result tab")
  map("[", function() if #mgr.tabs > 0 then switch_tab(((mgr.active_idx - 2) % #mgr.tabs) + 1) end end, "Previous result tab")
  map("x", function() close_tab(mgr.active_idx) end, "Close active result tab")
  map("X", function()
    local cur = active_tab()
    if not cur then return end
    for _, t in ipairs(mgr.tabs) do
      if t ~= cur and t.rs and type(t.rs.close) == "function" then pcall(function() t.rs:close() end) end
    end
    mgr.tabs = { cur }
    mgr.active_idx = 1
    render()
  end, "Close all other result tabs")
  map("P", function()
    local gs = active_tab()
    if gs then gs.pinned_tab = not gs.pinned_tab; render() end
  end, "Pin / unpin result tab")

  -- Hide pane & Cheatsheet
  map("q", function() if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end end, "Hide results pane")
  map("?", show_cheatsheet, "Show Cheatsheet")

  -- Column Navigation
  map("<Tab>", function() jump_col(1) end, "Next column")
  map("<S-Tab>", function() jump_col(-1) end, "Previous column")
  map("L", function() jump_col(1) end, "Next column")
  map("H", function() jump_col(-1) end, "Previous column")
  map("gc", function()
    local gs = active_tab()
    if not gs or #gs.col_keys == 0 then return end
    vim.ui.select(gs.col_keys, { prompt = "Jump to Column:" }, function(choice)
      if not choice then return end
      local row = vim.api.nvim_win_get_cursor(win)[1]
      local spans = gs.line_spans[row - TAB_OFFSET] or gs.col_spans or {}
      for _, sp in ipairs(spans) do
        if sp.key == choice then vim.api.nvim_win_set_cursor(win, { row, sp.b_start + 1 }) break end
      end
    end)
  end, "Jump to column")

  -- Mouse Support: Click Tab Bar (switch / close ×), Click Header (sort), Click Cell, Double-Click (Card/JSON)
  map("<LeftMouse>", function()
    local m = vim.fn.getmousepos()
    if m.winid ~= win or m.line < 1 then
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<LeftMouse>", true, false, true), "n", false)
      return
    end
    vim.api.nvim_set_current_win(win)
    local col0 = math.max(0, m.column - 1)
    if m.line == 1 then
      for _, tsp in ipairs(mgr.tab_spans or {}) do
        if col0 >= tsp.b_start and col0 <= tsp.b_end then
          if col0 >= tsp.x_start and col0 <= tsp.x_end then
            close_tab(tsp.idx)
          else
            switch_tab(tsp.idx)
          end
          return
        end
      end
      return
    end
    pcall(vim.api.nvim_win_set_cursor, win, { m.line, col0 })
    if m.line == (2 + TAB_OFFSET) then
      local _, _, sp = current_cell()
      if sp then toggle_sort_col(sp.key) end
    end
  end, "Mouse click tab / close × / sort header / focus cell")

  map("<2-LeftMouse>", function()
    local m = vim.fn.getmousepos()
    if m.winid == win and m.line >= (4 + TAB_OFFSET) then
      vim.api.nvim_set_current_win(win)
      pcall(vim.api.nvim_win_set_cursor, win, { m.line, math.max(0, m.column - 1) })
      show_record_card()
    end
  end, "Mouse double-click inspect cell")

  -- Visual Modes: ASCII / UI / Rainbow / Zebra / Heatmap
  map("gA", function()
    local gs = active_tab()
    if not gs then return end
    if gs.border_style == "ascii" then
      gs.border_style = gs._prev_ui_border or "unicode"
    else
      gs._prev_ui_border = gs.border_style
      gs.border_style = "ascii"
    end
    render()
  end, "Toggle ASCII / UI mode")

  map("gB", function()
    local gs = active_tab()
    if not gs then return end
    local idx = 1
    for i, name in ipairs(BORDER_ORDER) do
      if name == gs.border_style then idx = i break end
    end
    gs.border_style = BORDER_ORDER[(idx % #BORDER_ORDER) + 1]
    render()
  end, "Cycle border theme")

  map("gr", function() local gs = active_tab(); if gs then gs.rainbow = not gs.rainbow; render() end end, "Toggle Rainbow Columns")
  map("gz", function() local gs = active_tab(); if gs then gs.zebra = not gs.zebra; render() end end, "Toggle Zebra Banding")
  map("gm", function() local gs = active_tab(); if gs then gs.heatmap = not gs.heatmap; render() end end, "Toggle Numeric Heatmap")

  -- Sorting
  map("s", function() local _, _, sp = current_cell(); if sp then toggle_sort_col(sp.key, "asc") end end, "Sort Ascending ▲")
  map("S", function() local _, _, sp = current_cell(); if sp then toggle_sort_col(sp.key, "desc") end end, "Sort Descending ▼")

  -- Filtering & Global Search
  map("f", function()
    local gs = active_tab()
    local _, _, sp = current_cell()
    if not gs or not sp then return end
    local expr = vim.fn.input(string.format("Filter %s (e.g. ==val, !=val, >100, ~regex, or text): ", sp.key))
    if expr == "" then return end
    local op, val = expr:match("^([=!<>~]+)%s*(.+)$")
    if not op then op, val = "contains", expr end
    table.insert(gs.filters, { key = sp.key, op = op, value = val })
    render()
  end, "Filter column")

  map("fv", function()
    local gs = active_tab()
    local _, row_obj, sp = current_cell()
    if not gs or not row_obj or not sp then return end
    local v = row_obj[sp.key]
    table.insert(gs.filters, { key = sp.key, op = "==", value = (v == nil or v == vim.NIL) and "<NULL>" or tostring(v) })
    render()
  end, "Quick filter == cell")

  map("fx", function()
    local gs = active_tab()
    local _, row_obj, sp = current_cell()
    if not gs or not row_obj or not sp then return end
    local v = row_obj[sp.key]
    table.insert(gs.filters, { key = sp.key, op = "!=", value = (v == nil or v == vim.NIL) and "<NULL>" or tostring(v) })
    render()
  end, "Quick exclude != cell")

  map("/", function()
    local gs = active_tab()
    if not gs then return end
    local q = vim.fn.input("Global filter across all columns: ", gs.search or "")
    gs.search = q ~= "" and q or nil
    render()
  end, "Global filter search")

  map("F", function()
    local gs = active_tab()
    if not gs then return end
    if #gs.filters > 0 then table.remove(gs.filters) elseif gs.search then gs.search = nil end
    render()
  end, "Pop last filter")

  map("<C-f>", function()
    local gs = active_tab()
    if not gs then return end
    gs.filters = {}; gs.search = nil; gs.sort = nil; render()
  end, "Clear all filters & sort")

  -- Column Management
  map("gp", function() local gs = active_tab(); local _, _, sp = current_cell(); if gs and sp then gs.pinned[sp.key] = not gs.pinned[sp.key] or nil; render() end end, "Pin column")
  map("gh", function() local gs = active_tab(); local _, _, sp = current_cell(); if gs and sp then gs.hidden[sp.key] = true; render() end end, "Hide column")
  map("gH", function() local gs = active_tab(); if gs then gs.hidden = {}; render() end end, "Unhide all columns")

  -- Pagination
  map("]p", function()
    local gs = active_tab()
    if not gs or not gs.rs or not gs.rs:has_next() then vim.notify("No more rows to fetch", vim.log.levels.INFO) return end
    gs.rs:next(function(err)
      if err then vim.notify("Fetch next page failed: " .. (err.message or ""), vim.log.levels.ERROR) return end
      render()
    end)
  end, "Fetch next page")

  -- Inspect, Vertical Row Diff, Aggregates
  map("K", show_record_card, "Vertical Record Card / JSON")
  map("<CR>", show_record_card, "Inspect cell / Record Card")
  map("m", function()
    local gs = active_tab()
    local idx = current_cell()
    if gs and idx and idx >= 1 and idx <= #gs.view_rows then
      gs.marked_row = idx
      vim.notify("Marked row #" .. idx .. " for vertical diff (press `=` on another row)", vim.log.levels.INFO)
    end
  end, "Mark row for diff")

  map("=", function()
    local gs = active_tab()
    local idx, row_b = current_cell()
    if not gs or not row_b or not gs.marked_row or not gs.view_rows[gs.marked_row] then
      vim.notify("Mark Row A first with `m`, then press `=` on Row B", vim.log.levels.WARN)
      return
    end
    local row_a = gs.view_rows[gs.marked_row]
    local lines = {
      string.format("# Vertical Row Diff: Row #%d vs Row #%d", gs.marked_row, idx),
      "", "| Column | Row #" .. gs.marked_row .. " | Row #" .. idx .. " |", "| :--- | :--- | :--- |",
    }
    local diffs = 0
    for _, m in ipairs(gs.rs:metadata()) do
      local k = m.jsonColumnName or m.columnName
      local va = row_a[k] == nil and "<NULL>" or tostring(row_a[k])
      local vb = row_b[k] == nil and "<NULL>" or tostring(row_b[k])
      if va ~= vb then
        diffs = diffs + 1
        table.insert(lines, string.format("| **%s** | %s | %s |", k, va:gsub("|", "\\|"), vb:gsub("|", "\\|")))
      end
    end
    if diffs == 0 then table.insert(lines, "| *(identical)* | — | — |") end
    open_float("Row Diff", lines, "markdown")
  end, "Two-Row Vertical Diff")

  map("A", function()
    local gs = active_tab()
    local _, _, sp = current_cell()
    local col_key = (sp and sp.key) or (gs and gs.col_keys[1])
    if not gs or not col_key then return end
    local agg = M.column_aggregates(gs.view_rows, col_key)
    local lines = {
      "# Column Aggregates: `" .. col_key .. "`", "",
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
  end, "Column Aggregates")

  -- Yank & Multi-Style Export Preview
  map("y", function()
    local _, row_obj, sp = current_cell()
    if not row_obj or not sp then return end
    local val = row_obj[sp.key]
    vim.fn.setreg("+", val == nil and "" or tostring(val))
    vim.notify("Yanked " .. sp.key .. " = " .. (val == nil and "<NULL>" or tostring(val):sub(1, 50)), vim.log.levels.INFO)
  end, "Yank cell")

  map("Y", function()
    local gs = active_tab()
    if not gs or #gs.col_keys == 0 then return end
    local out = { table.concat(gs.col_keys, "\t") }
    for _, r in ipairs(gs.view_rows) do
      local vals = {}
      for _, c in ipairs(gs.col_keys) do table.insert(vals, r[c] == nil and "" or tostring(r[c])) end
      table.insert(out, table.concat(vals, "\t"))
    end
    vim.fn.setreg("+", table.concat(out, "\n"))
    vim.notify(string.format("Yanked %d row(s) with headers to clipboard (+)", #gs.view_rows), vim.log.levels.INFO)
  end, "Yank filtered table with headers")

  map("gt", function()
    local gs = active_tab()
    if not gs then return end
    local styles = { "markdown", "ascii", "unicode", "csv", "json", "insert" }
    local cur_fmt = "markdown"
    local text = M.export_text(cur_fmt, gs.col_keys, gs.view_rows)
    local function redraw(fbuf, fwin)
      text = M.export_text(cur_fmt, gs.col_keys, gs.view_rows)
      vim.bo[fbuf].modifiable = true
      vim.api.nvim_buf_set_lines(fbuf, 0, -1, false, vim.split(text, "\n", { plain = true }))
      vim.bo[fbuf].modifiable = false
      vim.bo[fbuf].filetype = cur_fmt == "insert" and "sql" or (cur_fmt == "json" and "json" or "markdown")
      vim.api.nvim_win_set_config(fwin, { title = " Export [" .. cur_fmt:upper() .. "] ([1-6]Style  [y]Yank  [q]Close) " })
    end
    local extra = {
      y = function() vim.fn.setreg("+", text); vim.notify("Yanked " .. cur_fmt:upper() .. " export to clipboard (+)", vim.log.levels.INFO) end,
    }
    for i, st_name in ipairs(styles) do
      extra[tostring(i)] = function(fb, fw) cur_fmt = st_name; redraw(fb, fw) end
    end
    open_float("Export [MARKDOWN] ([1]md [2]ascii [3]unicode [4]csv [5]json [6]sql [y]Yank)", vim.split(text, "\n", { plain = true }), "markdown", extra)
  end, "Multi-style export preview")

  map("gD", function()
    local gs = active_tab()
    if gs and gs.rs then require("super_sql.integrations.super_datatables").open_result_set(gs.rs, gs.meta_info) end
  end, "Open in super-datatables.nvim")

  return mgr
end

return M
