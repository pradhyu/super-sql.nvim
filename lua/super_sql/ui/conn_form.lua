--- Interactive connection wizard & encrypted vault password save flow.

local rpc = require("super_sql.rpc.client")
local state = require("super_sql.core.state")

local M = {}

function M.add_connection_wizard(cb)
  local name = vim.fn.input("Connection name (e.g. local-oracle23): ")
  if name == "" then return end
  local host = vim.fn.input("Host [localhost]: ", "localhost")
  local port = tonumber(vim.fn.input("Port [1521]: ", "1521")) or 1521
  local service = vim.fn.input("Service Name [FREEPDB1]: ", "FREEPDB1")
  local user = vim.fn.input("Username [dev_user]: ", "dev_user")
  local env = vim.fn.input("Environment (dev/staging/prod) [dev]: ", "dev")
  local folder = vim.fn.input("Folder (optional): ", "")
  local password = vim.fn.inputsecret("Password (saved encrypted in vault; empty to prompt on connect): ")

  local conn_def = {
    name = name,
    type = "basic",
    host = host,
    port = port,
    service_name = service,
    user = user,
    env = env ~= "" and env or "dev",
    folder = folder,
    read_only = (env == "prod"),
  }

  local saved, err = rpc.request_sync("connections/upsert", {
    connection = conn_def,
    password = password ~= "" and password or nil,
  })
  if err then
    vim.notify("Failed to save connection: " .. (err.message or ""), vim.log.levels.ERROR)
    return
  end
  state.emit("SuperSqlConnectionStatus", { connection = saved, status = "added" })
  vim.notify("Saved Oracle connection '" .. saved.name .. "'" .. (password ~= "" and " (password encrypted in vault)" or ""), vim.log.levels.INFO)
  if cb then cb(saved) end
end

return M
