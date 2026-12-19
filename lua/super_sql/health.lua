--- `:checkhealth super_sql` diagnostics for Python daemon, oracledb, vault, SQLcl & sibling plugins.

local bootstrap = require("super_sql.rpc.bootstrap")
local config = require("super_sql.config")
local rpc = require("super_sql.rpc.client")

local M = {}

function M.check()
  local health = vim.health
  health.start("super-sql.nvim")

  if vim.fn.has("nvim-0.10") == 1 then
    health.ok("Neovim >= 0.10 detected")
  else
    health.error("Neovim >= 0.10 is required")
  end

  if vim.fn.executable("python3") == 1 then
    health.ok("python3 found: " .. vim.fn.exepath("python3"))
  else
    health.error("python3 not found on $PATH")
  end

  if bootstrap.is_ready() then
    health.ok("Managed daemon venv ready: " .. bootstrap.venv_dir())
  else
    health.warn("Managed daemon venv not bootstrapped yet — run :SuperSql bootstrap")
  end

  local ping, err = rpc.request_sync("ping", {}, 5000)
  if ping and ping.ok then
    local drv = ping.drivers or {}
    health.ok(string.format(
      "supersql-daemon responsive (oracle=%s, postgres=%s, mysql=%s, sqlite=%s)",
      tostring(drv.oracle or ping.oracledb or "missing"),
      tostring(drv.postgres or "missing"),
      tostring(drv.mysql or "missing"),
      tostring(drv.sqlite or "builtin")
    ))
    for _, item in ipairs({
      { key = "oracle", name = "Oracle (python-oracledb)", install = "oracledb" },
      { key = "postgres", name = "PostgreSQL (psycopg 3)", install = "'psycopg[binary]'" },
      { key = "mysql", name = "MySQL/MariaDB (pymysql)", install = "pymysql" },
      { key = "sqlite", name = "SQLite (stdlib sqlite3)", install = "stdlib" },
    }) do
      if drv[item.key] then
        health.ok(string.format("Driver ready: %s v%s", item.name, tostring(drv[item.key])))
      else
        health.info(string.format("Optional driver not installed: %s (pip install %s)", item.name, item.install))
      end
    end
    if ping.vault then
      health.ok(string.format(
        "Encrypted Vault: %s (%s, unlock=%s, keyring=%s)",
        ping.vault.cipher,
        ping.vault.kdf,
        ping.vault.unlock_mode,
        tostring(ping.vault.keyring_available)
      ))
    end
    if ping.sqlcl then
      health.ok("Secondary Engine (SQLcl) found: " .. tostring(ping.sqlcl))
    else
      health.info("SQLcl (`sql`) not found — optional secondary Oracle engine disabled; Python drivers active")
    end
  else
    health.warn("supersql-daemon ping failed: " .. (err and err.message or "unknown"))
  end

  -- Optional Neovim ecosystem integrations
  local checks = {
    { "neo-tree", "neo-tree.nvim native database/schema source" },
    { "telescope", "telescope.nvim fuzzy pickers (databases, tables, columns, history)" },
    { "super_datatables", "super-datatables.nvim 2D virtual table & DuckDB analytics bridge" },
    { "super_json", "super-json.nvim JSON/CLOB cell inspector bridge" },
    { "super_harness", "super-harness.nvim AI agent context bridge (<leader>QI)" },
  }
  for _, c in ipairs(checks) do
    local ok = pcall(require, c[1])
    if ok then
      health.ok("Integration detected: " .. c[2])
    else
      health.info("Optional integration not loaded: " .. c[2])
    end
  end

  local cfg = config.get()
  health.info("IntelliSense mode: " .. tostring(cfg.lsp.intellisense_mode))
end

return M
