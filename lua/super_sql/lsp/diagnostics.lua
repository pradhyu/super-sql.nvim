--- Inline ORA-xxxxx & PL/SQL ALL_ERRORS diagnostics mapped to `vim.diagnostic`.

local M = {}

M.ns = vim.api.nvim_create_namespace("super_sql_diagnostics")

---@param bufnr integer
function M.clear(bufnr)
  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.diagnostic.reset(M.ns, bufnr)
  end
end

---@param bufnr integer
---@param err SuperSqlScriptError
---@param stmt_start_line? integer 0-based start line of statement in buffer
function M.set_execution_error(bufnr, err, stmt_start_line)
  if not vim.api.nvim_buf_is_valid(bufnr) or not err then
    return
  end
  local base_line = stmt_start_line or 0
  local lnum = base_line + math.max(0, (err.line or 1) - 1)
  local col = math.max(0, (err.column or 1) - 1)
  local parts = { (err.errorCode or "ORA-ERROR") .. ": " .. (err.message or "") }
  if err.cause then
    table.insert(parts, "Cause: " .. err.cause)
  end
  if err.action then
    table.insert(parts, "Action: " .. err.action)
  end
  vim.diagnostic.set(M.ns, bufnr, {
    {
      lnum = lnum,
      col = col,
      severity = vim.diagnostic.severity.ERROR,
      source = "super-sql",
      code = err.errorCode,
      message = table.concat(parts, "\n"),
    },
  })
end

---@param bufnr integer
---@param errors table[] items from ALL_ERRORS / USER_ERRORS
function M.set_compiler_errors(bufnr, errors)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local diags = {}
  for _, e in ipairs(errors or {}) do
    table.insert(diags, {
      lnum = math.max(0, (e.line or 1) - 1),
      col = math.max(0, (e.column or 1) - 1),
      severity = (e.severity == "WARNING") and vim.diagnostic.severity.WARN or vim.diagnostic.severity.ERROR,
      source = "oracle-plsql",
      message = e.message or "Compilation error",
    })
  end
  vim.diagnostic.set(M.ns, bufnr, diags)
end

return M
