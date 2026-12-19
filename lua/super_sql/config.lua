local M = {}

local data_dir = vim.fn.stdpath("data") .. "/super-sql"

M.defaults = {
  engine = {
    default = "auto", -- "auto" | "oracledb" | "sqlcl"
    python = {
      auto_bootstrap = true,
      thin_mode = true,
      instant_client_dir = nil,
    },
    sqlcl = {
      enabled = true,
      bin = "sql",
      persistent = true,
    },
  },
  connections = {
    store_path = data_dir .. "/connections.json",
    import_dbtools = true,
    tns_admin = vim.env.TNS_ADMIN,
    secrets_backend = "vault", -- "vault" | "keyring" | "pass" | "op" | "env" | "prompt"
    vault = {
      path = data_dir .. "/secrets.vault.enc",
      unlock_mode = "keyring_auto", -- "keyring_auto" | "passphrase"
      auto_lock_minutes = 30,
    },
    session_mode = "per_worksheet", -- "per_worksheet" | "shared"
    auto_commit = false,
    scratchpad_autosave = true,
  },
  safety = {
    prod_confirm_dml_ddl = true,
    warn_unbounded_dml = true,
    default_prod_readonly = false,
  },
  execution = {
    page_size = 100,
    max_column_width = 60,
    null_display = "<NULL>",
    dbms_output = true,
    flash_statement_ms = 220,
    date_format = "YYYY-MM-DD HH24:MI:SS",
    inline_results = true,  -- render collapsible virtual result right below each executed query
    inline_max_rows = 10,   -- max rows shown inline before truncating (full set always in bottom grid)
  },
  licensing = {
    diagnostics_pack = false,
    tuning_pack = false,
  },
  integrations = {
    prefer_datatables = true,
    prefer_super_json = true,
    super_harness = true,
  },
  ui = {
    explorer = "auto", -- "auto" (neo-tree if installed, else async built-in) | "neo-tree" | "builtin"
    picker = "auto",   -- "auto" (snacks.picker -> telescope -> vim.ui.select) | "snacks" | "telescope" | "select"
    tree = { position = "left", width = 36 },
    results = { position = "bottom", height = 0.35 },
    grid = {
      border_style = "unicode", -- "unicode" | "rounded" | "heavy" | "ascii"
      rainbow_columns = true,   -- 10-color Rainbow Columns (toggle with `gr`)
      zebra_rows = true,        -- Zebra Row Banding (toggle with `gz`)
      heatmap = false,          -- Numeric Quantile Heatmap (toggle with `gm`)
    },
    border = "rounded",
  },
  lsp = {
    enabled = true,
    intellisense_mode = "hybrid", -- "hybrid" | "on_demand" | "auto"
    completion_source = "auto",
    fk_join_suggestions = true,
    catalog_cache_ttl_sec = 300,
    formatter = "sqlcl",
  },
  keymaps = {
    enabled = true,
    prefix = "<leader>o",
    open_ide = "<leader>oi",
    open_hub = "<leader>om",
    toggle_tree = "<leader>oo",
    worksheet_new = "<leader>on",
    pick_connection = "<leader>oa",
    pick_table = "<leader>ot",
    pick_columns = "<leader>ok",
    find_object = "<leader>of",
    run_statement = "<leader>or",
    run_script = "<leader>os",
    cancel = "<leader>ox",
    explain_plan = "<leader>oe",
    autotrace = "<leader>oA",
    commit = "<leader>oc",
    rollback = "<leader>ob",
    history = "<leader>oh",
    open_datatables = "<leader>od",
    send_to_agent = "<leader>op",
    toggle_inline_fold = "<leader>oz",
    toggle_inline_mode = "<leader>ov",
    trigger_intellisense = "<C-Space>",
  },
}

M.options = vim.deepcopy(M.defaults)

---@param user_opts? table
---@return table
function M.setup(user_opts)
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), user_opts or {})
  return M.options
end

---@return table
function M.get()
  return M.options
end

return M
