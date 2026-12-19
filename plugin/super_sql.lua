if vim.g.loaded_super_sql == 1 then
  return
end
vim.g.loaded_super_sql = 1

local SUBCOMMANDS = {
  "attach", "bootstrap", "cancel", "commit", "connect", "connection",
  "daemon-restart", "datasource", "datatables", "demo", "erd", "explain", "explain-diff",
  "history", "hub", "ide", "inline", "inspect", "invalid-objects", "notebook", "pick", "reload", "rollback",
  "run", "run-script", "run-sqlcl", "search-source", "send-agent",
  "tree", "vault", "worksheet",
}

vim.api.nvim_create_user_command("SuperSql", function(opts)
  require("super_sql").command(opts.fargs)
end, {
  nargs = "*",
  desc = "super-sql.nvim — Oracle SQL Developer & PL/SQL IDE",
  complete = function(arg_lead, cmdline)
    local parts = vim.split(cmdline, "%s+")
    if #parts <= 2 then
      return vim.tbl_filter(function(c) return vim.startswith(c, arg_lead) end, SUBCOMMANDS)
    end
    local sub = parts[2]
    if sub == "pick" then
      return vim.tbl_filter(function(c) return vim.startswith(c, arg_lead) end, { "connections", "tables", "columns", "objects", "history" })
    elseif sub == "vault" then
      return vim.tbl_filter(function(c) return vim.startswith(c, arg_lead) end, { "status", "unlock", "lock", "rotate-key" })
    elseif sub == "connection" then
      return vim.tbl_filter(function(c) return vim.startswith(c, arg_lead) end, { "add", "import-dbtools" })
    elseif sub == "inline" then
      return vim.tbl_filter(function(c) return vim.startswith(c, arg_lead) end, { "toggle", "collapse", "collapse-all", "expand-all", "clear" })
    elseif sub == "notebook" then
      return vim.tbl_filter(function(c) return vim.startswith(c, arg_lead) end, { "run-all", "add-sql", "add-md", "demo", "new" })
    end
    return {}
  end,
})

vim.api.nvim_create_user_command("SuperSqlReload", function()
  require("super_sql").reload()
end, { desc = "Hot-reload super-sql.nvim" })
