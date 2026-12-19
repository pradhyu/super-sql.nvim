--- Interactive multi-database connection wizard (Oracle, PostgreSQL, MySQL, SQLite) & encrypted vault password save.

local rpc = require("super_sql.rpc.client")
local state = require("super_sql.core.state")

local M = {}

local DIALECT_DEFAULTS = {
  oracle = { label = "Oracle Database", port = "1521", user = "dev_user", db_prompt = "Service Name [FREEPDB1]: ", db_default = "FREEPDB1" },
  postgres = { label = "PostgreSQL", port = "5432", user = "dev_user", db_prompt = "Database [devdb]: ", db_default = "devdb" },
  mysql = { label = "MySQL / MariaDB", port = "3306", user = "dev_user", db_prompt = "Database [devdb]: ", db_default = "devdb" },
  sqlite = { label = "SQLite (Local File / :memory:)", port = nil, user = nil, db_prompt = "SQLite file path (or :memory:) [:memory:]: ", db_default = ":memory:" },
}

local function run_wizard_for_dialect(dialect, cb)
  local spec = DIALECT_DEFAULTS[dialect] or DIALECT_DEFAULTS.oracle
  local example = dialect == "oracle" and "local-oracle23"
    or (dialect == "postgres" and "local-postgres"
      or (dialect == "mysql" and "local-mysql" or "local-sqlite"))
  local name = vim.fn.input(string.format("[%s] Connection name (e.g. %s): ", spec.label, example))
  if name == "" then return end

  local conn_def = {
    name = name,
    dialect = dialect,
    env = "dev",
    folder = "",
    read_only = false,
  }

  local password = ""
  if dialect == "sqlite" then
    local db_file = vim.fn.input(spec.db_prompt, spec.db_default)
    conn_def.type = "file"
    conn_def.database = db_file ~= "" and db_file or ":memory:"
    local env = vim.fn.input("Environment (dev/staging/prod) [dev]: ", "dev")
    conn_def.env = env ~= "" and env or "dev"
    conn_def.folder = vim.fn.input("Folder (optional): ", "")
    conn_def.read_only = (conn_def.env == "prod")
  else
    local host = vim.fn.input("Host [localhost]: ", "localhost")
    local port = tonumber(vim.fn.input("Port [" .. spec.port .. "]: ", spec.port)) or tonumber(spec.port)
    local db_val = vim.fn.input(spec.db_prompt, spec.db_default)
    local user = vim.fn.input("Username [" .. spec.user .. "]: ", spec.user)
    local env = vim.fn.input("Environment (dev/staging/prod) [dev]: ", "dev")
    local folder = vim.fn.input("Folder (optional): ", "")
    password = vim.fn.inputsecret("Password (saved encrypted in vault; empty to prompt on connect): ")

    conn_def.type = "basic"
    conn_def.host = host ~= "" and host or "localhost"
    conn_def.port = port
    conn_def.user = user
    conn_def.env = env ~= "" and env or "dev"
    conn_def.folder = folder
    conn_def.read_only = (conn_def.env == "prod")
    if dialect == "oracle" then
      conn_def.service_name = db_val ~= "" and db_val or spec.db_default
    else
      conn_def.database = db_val ~= "" and db_val or spec.db_default
    end
  end

  local saved, err = rpc.request_sync("connections/upsert", {
    connection = conn_def,
    password = password ~= "" and password or nil,
  })
  if err then
    vim.notify("Failed to save connection: " .. (err.message or ""), vim.log.levels.ERROR)
    return
  end
  state.emit("SuperSqlConnectionStatus", { connection = saved, status = "added" })
  vim.notify(
    string.format(
      "Saved %s connection '%s'%s",
      spec.label,
      saved.name,
      password ~= "" and " (password encrypted in vault)" or ""
    ),
    vim.log.levels.INFO
  )
  if cb then cb(saved) end
end

function M.add_connection_wizard(cb)
  local choices = {
    { id = "oracle",   label = "󰆼  Oracle Database (Thin / Thick / Wallet / TNS)" },
    { id = "postgres", label = "🐘  PostgreSQL (psycopg 3)" },
    { id = "mysql",    label = "🐬  MySQL / MariaDB (PyMySQL)" },
    { id = "sqlite",   label = "🪶  SQLite (Local file or :memory:)" },
  }
  vim.ui.select(choices, {
    prompt = "Select Database Engine:",
    format_item = function(item) return item.label end,
  }, function(choice)
    if not choice then return end
    run_wizard_for_dialect(choice.id, cb)
  end)
end

return M
