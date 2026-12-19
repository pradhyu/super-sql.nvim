--- Bridge to `super-harness.nvim`: packages active SQL, ORA error, table DDLs & Explain Plan.

local rpc = require("super_sql.rpc.client")
local state = require("super_sql.core.state")

local M = {}

function M.send_context_to_agent()
  local ok, harness = pcall(require, "super_harness")
  if not ok then
    vim.notify("super-harness.nvim is not installed", vim.log.levels.WARN)
    return false
  end

  local bufnr = vim.api.nvim_get_current_buf()
  local sql = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
  local ws = state.get_worksheet(bufnr)
  local parts = {
    "# Oracle SQL Context (from super-sql.nvim)",
    "",
    "```sql",
    sql,
    "```",
  }

  if ws and ws.last_error then
    table.insert(parts, "")
    table.insert(parts, "## Oracle Error")
    table.insert(parts, string.format("- **Code**: `%s`", ws.last_error.errorCode or ""))
    table.insert(parts, "- **Message**: " .. (ws.last_error.message or ""))
    if ws.last_error.cause then table.insert(parts, "- **Cause**: " .. ws.last_error.cause) end
    if ws.last_error.action then table.insert(parts, "- **Action**: " .. ws.last_error.action) end
  end

  if state.last_explain and state.last_explain.lines and #state.last_explain.lines > 0 then
    table.insert(parts, "")
    table.insert(parts, "## Latest Explain Plan")
    table.insert(parts, "```text")
    for _, l in ipairs(state.last_explain.lines) do
      table.insert(parts, l)
    end
    table.insert(parts, "```")
  end

  if ws and ws.session_id and state.sessions[ws.session_id] then
    local prep = rpc.request_sync("sql/prepare", { sql = sql }, 3000)
    if prep and prep.tables and #prep.tables > 0 then
      table.insert(parts, "")
      table.insert(parts, "## Referenced Table Columns")
      for _, ref in ipairs(prep.tables) do
        local cols = rpc.request_sync("catalog/columns", {
          sessionId = ws.session_id,
          schema = ref.schema,
          table = ref.table,
        }, 4000) or {}
        if #cols > 0 then
          local desc = vim.tbl_map(function(c) return c.name .. " " .. (c.displayType or "") end, cols)
          table.insert(parts, string.format("- **%s**: %s", ref.table, table.concat(desc, ", ")))
        end
      end
    end
  end

  local payload = table.concat(parts, "\n")
  if type(harness.send) == "function" then
    harness.send(payload)
  else
    vim.cmd("SuperHarness send " .. payload)
  end
  vim.notify("Sent Oracle SQL context to super-harness.nvim", vim.log.levels.INFO)
  return true
end

return M
