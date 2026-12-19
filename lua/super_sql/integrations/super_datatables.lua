--- Bridge to `super-datatables.nvim` for Rainbow Columns, Heatmaps, AutoFilter, SUMMARIZE & DuckDB analytics.

local M = {}

local function has_datatables()
  return pcall(require, "super_datatables")
end

---@param rs table ResultSet instance
---@param meta_info? table
function M.open_result_set(rs, meta_info)
  if not has_datatables() then
    vim.notify("super-datatables.nvim is not installed — using built-in SuperSql Result Grid", vim.log.levels.WARN)
    return false
  end

  local rows = rs and rs:rows() or {}
  if #rows == 0 then
    vim.notify("No rows to open in super-datatables.nvim", vim.log.levels.INFO)
    return false
  end

  -- Serialize current ResultSet to a private temporary JSONL file and open in super-datatables.nvim
  local tmp_dir = vim.fn.stdpath("cache") .. "/super-sql/datatables"
  vim.fn.mkdir(tmp_dir, "p")
  local tag = (meta_info and meta_info.sql_id) or tostring(os.time())
  local path = string.format("%s/result_%s.jsonl", tmp_dir, tag)

  local f = io.open(path, "w")
  if not f then
    vim.notify("super-sql: failed to create snapshot for super-datatables.nvim", vim.log.levels.ERROR)
    return false
  end
  for _, row in ipairs(rows) do
    f:write(vim.json.encode(row) .. "\n")
  end
  f:close()

  local dt = require("super_datatables")
  if type(dt.open) == "function" then
    dt.open(path)
  else
    vim.cmd("SuperData open " .. vim.fn.fnameescape(path))
  end
  return true
end

return M
