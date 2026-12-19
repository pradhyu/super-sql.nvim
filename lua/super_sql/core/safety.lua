--- PROD Safety Shield: read-only lock, unbounded DML warnings, and confirmation dialogs.

local config = require("super_sql.config")

local M = {}

local WRITE_TYPES = {
  dml = true,
  ddl = true,
  plsql = true,
  ["system-control"] = true,
}

---@param session table { env, readOnly, connectionName }
---@param prep SuperSqlPrepareResponse
---@return boolean allowed, string|nil reason
function M.check_execution(session, prep)
  local safety = config.get().safety
  local stype = prep.statementType or "other"
  local is_write = WRITE_TYPES[stype] == true

  if session.readOnly and is_write then
    return false, string.format(
      "Blocked %s on READ-ONLY connection '%s'. Toggle read-only mode to allow writes.",
      stype:upper(),
      session.connectionName or session.connectionId or "unknown"
    )
  end

  local warnings = {}
  if safety.warn_unbounded_dml and prep.safetyWarning then
    table.insert(warnings, prep.safetyWarning)
  end
  if safety.prod_confirm_dml_ddl and (session.env or ""):lower() == "prod" and is_write then
    table.insert(warnings, string.format("Executing %s on PROD connection '%s'", stype:upper(), session.connectionName or ""))
  end

  if #warnings == 0 then
    return true, nil
  end

  local msg = "SUPER-SQL SAFETY SHIELD:\n- " .. table.concat(warnings, "\n- ") .. "\n\nProceed?"
  local choice = vim.fn.confirm(msg, "&No\n&Yes, execute", 1, "Warning")
  if choice ~= 2 then
    return false, "Cancelled by user (Safety Shield)"
  end
  return true, nil
end

return M
