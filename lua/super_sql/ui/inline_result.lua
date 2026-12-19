--- Inline Collapsible Query Outcomes rendered right below each query via extmark `virt_lines`.
--- Keeps multiple query outcomes visible & collapsible inside the SQL buffer itself with ZERO file edits!

local config = require("super_sql.config")
local grid = require("super_sql.ui.grid")
local highlights = require("super_sql.ui.highlights")

local M = {}

local ns = vim.api.nvim_create_namespace("super_sql_inline_results")
-- bufnr -> list of entries: { id, mark_id, anchor_line, start_line, collapsed, rs, meta_info, err }
local store = {}

local function get_buf_entries(bufnr)
  store[bufnr] = store[bufnr] or {}
  return store[bufnr]
end

local function build_virt_lines(entry)
  highlights.setup()
  local max_rows = (config.get().execution and config.get().execution.inline_max_rows) or 10
  local elapsed = entry.meta_info and entry.meta_info.elapsed_ms or 0
  local sql_id = entry.meta_info and entry.meta_info.sql_id
  local sql_tag = sql_id and (" │ SQL_ID:" .. sql_id) or ""

  if entry.err then
    local arrow = entry.collapsed and "▸ " or "▾ "
    local header = {
      { "  " .. arrow .. "✗ " .. (entry.err.errorCode or "ORA-ERROR") .. ": " .. (entry.err.message or ""), "SuperSqlNavInvalid" },
      { "  (<leader>oz toggle · <leader>ov clear)", "SuperSqlNavHint" },
    }
    if entry.collapsed then
      return { header }
    end
    local vl = { header }
    if entry.err.cause then
      table.insert(vl, { { "    Cause:  " .. entry.err.cause, "SuperSqlNavHint" } })
    end
    if entry.err.action then
      table.insert(vl, { { "    Action: " .. entry.err.action, "SuperSqlNavType" } })
    end
    return vl
  end

  local rs = entry.rs
  local rows = (rs and rs:rows()) or {}
  local meta = (rs and rs:metadata()) or {}
  local msgs = (entry.meta_info and entry.meta_info.messages) or {}
  local summary = #meta > 0
    and string.format("%d row(s), %d col(s)", #rows, #meta)
    or (msgs[1] or "Completed")

  local arrow = entry.collapsed and "▸ " or "▾ "
  local status_line = {
    { "  " .. arrow .. "󰓫 Result: ", "SuperSqlNavTitle" },
    { " " .. summary .. " │ " .. tostring(elapsed) .. "ms" .. sql_tag .. " ", "SuperSqlNavConn" },
    { entry.collapsed and " (<leader>oz expand)" or " (<leader>oz collapse)", "SuperSqlNavHint" },
  }

  if entry.collapsed then
    return { status_line }
  end

  local vl = { status_line }
  if #meta > 0 then
    local slice = {}
    for i = 1, math.min(#rows, max_rows) do
      slice[i] = rows[i]
    end
    local tbl_lines, _, _, layout = grid.format_table(rs, {}, {
      border_style = (config.get().ui and config.get().ui.grid and config.get().ui.grid.border_style) or "unicode",
      rows_override = slice,
    })
    -- Drop format_table's trailing `-- N row(s)` footer since we have our own header
    if #tbl_lines > 0 and tbl_lines[#tbl_lines]:match("^%-%-") then
      table.remove(tbl_lines, #tbl_lines)
    end
    local lspans = (layout and layout.line_spans) or {}
    for i, line in ipairs(tbl_lines) do
      local spans = lspans[i]
      if spans and #spans > 0 and (i == 2 or i >= 4) then
        -- Color each cell with its Rainbow column color!
        local chunks = { { "  ", nil } }
        local pos = 0
        for _, sp in ipairs(spans) do
          if sp.b_start > pos then
            table.insert(chunks, { line:sub(pos + 1, sp.b_start), "SuperSqlGridBorder" })
          end
          local ridx = ((sp.orig_idx - 1) % highlights.num_rainbow) + 1
          local hlg = (i == 2) and ("SuperSqlRainbowHeader" .. ridx) or ("SuperSqlRainbow" .. ridx)
          table.insert(chunks, { line:sub(sp.b_start + 1, sp.b_end), hlg })
          pos = sp.b_end
        end
        if pos < #line then
          table.insert(chunks, { line:sub(pos + 1), "SuperSqlGridBorder" })
        end
        table.insert(vl, chunks)
      else
        table.insert(vl, { { "  " .. line, "SuperSqlGridBorder" } })
      end
    end
    if #rows > max_rows then
      table.insert(vl, {
        { string.format("  … +%d more row(s) in bottom DataTable Grid", #rows - max_rows), "SuperSqlNavHint" },
      })
    end
  end

  if #msgs > 0 then
    for _, m in ipairs(msgs) do
      table.insert(vl, { { "  │ " .. m, "SuperSqlNavPlsql" } })
    end
  end

  return vl
end

local function render_entry(bufnr, entry)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  local row = math.max(0, math.min(line_count - 1, entry.anchor_line))
  if entry.mark_id then
    pcall(vim.api.nvim_buf_del_extmark, bufnr, ns, entry.mark_id)
  end
  entry.mark_id = vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, {
    virt_lines = build_virt_lines(entry),
    virt_lines_above = false,
  })
end

--- Attach or replace an inline collapsible result right below a query's `end_line` (0-based).
---@param bufnr integer
---@param start_line integer 0-based
---@param end_line integer 0-based
---@param rs? table ResultSet
---@param meta_info? table
---@param err? table
function M.set(bufnr, start_line, end_line, rs, meta_info, err)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  local entries = get_buf_entries(bufnr)
  local existing
  for _, e in ipairs(entries) do
    -- Match same statement range if re-running a query
    if e.start_line == start_line or e.anchor_line == end_line then
      existing = e
      break
    end
  end
  if existing then
    existing.start_line = start_line
    existing.anchor_line = end_line
    existing.rs = rs
    existing.meta_info = meta_info
    existing.err = err
    existing.collapsed = false
    render_entry(bufnr, existing)
    return existing
  end
  local entry = {
    start_line = start_line,
    anchor_line = end_line,
    collapsed = false,
    rs = rs,
    meta_info = meta_info,
    err = err,
    mark_id = nil,
  }
  table.insert(entries, entry)
  render_entry(bufnr, entry)
  return entry
end

--- Toggle collapse/expand for the inline result on the query under cursor (0-based `row`).
---@param bufnr integer
---@param row_0based? integer
---@return boolean toggled
function M.toggle_collapse_at(bufnr, row_0based)
  local entries = store[bufnr]
  if not entries or #entries == 0 then
    vim.notify("No inline query results in this buffer", vim.log.levels.INFO)
    return false
  end
  row_0based = row_0based or (vim.api.nvim_win_get_cursor(0)[1] - 1)
  local target
  for _, e in ipairs(entries) do
    -- Refresh actual extmark position in case lines were inserted above
    if e.mark_id then
      local pos = vim.api.nvim_buf_get_extmark_by_id(bufnr, ns, e.mark_id, {})
      if pos and pos[1] then e.anchor_line = pos[1] end
    end
    if row_0based >= e.start_line and row_0based <= e.anchor_line + 1 then
      target = e
      break
    end
  end
  if not target then
    -- Nearest preceding inline result
    for _, e in ipairs(entries) do
      if e.anchor_line <= row_0based then target = e end
    end
    target = target or entries[1]
  end
  target.collapsed = not target.collapsed
  render_entry(bufnr, target)
  return true
end

--- Collapse or expand ALL inline results in `bufnr`.
---@param bufnr integer
---@param collapse? boolean nil = toggle all
function M.set_all_collapsed(bufnr, collapse)
  local entries = store[bufnr]
  if not entries or #entries == 0 then return end
  if collapse == nil then
    local any_expanded = false
    for _, e in ipairs(entries) do
      if not e.collapsed then any_expanded = true break end
    end
    collapse = any_expanded
  end
  for _, e in ipairs(entries) do
    e.collapsed = collapse
    render_entry(bufnr, e)
  end
end

--- Clear all inline results in `bufnr`.
function M.clear(bufnr)
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  end
  store[bufnr] = {}
end

function M.list(bufnr)
  return store[bufnr] or {}
end

return M
