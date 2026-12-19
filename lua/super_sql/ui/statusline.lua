--- Lualine & worksheet winbar statusline component.

local state = require("super_sql.core.state")
local statement = require("super_sql.core.statement")

local M = {}

---@param bufnr? integer
---@return string
function M.statusline(bufnr)
  local ws = state.get_worksheet(bufnr or vim.api.nvim_get_current_buf())
  if not ws or not ws.connection_name then
    return ""
  end
  local dialect = statement.dialect_badge(ws.dialect)
  local env = (ws.env or "dev"):upper()
  local ro = ws.read_only and "-RO" or ""
  local txn = (ws.dirty_txn_count and ws.dirty_txn_count > 0)
    and string.format(" │ TXN:%d*", ws.dirty_txn_count)
    or ""
  local schema = (ws.schema and ws.schema ~= "") and ("@" .. ws.schema) or ""
  return string.format("󰆼 [%s:%s%s] %s%s%s", dialect, env, ro, ws.connection_name, schema, txn)
end

return M
