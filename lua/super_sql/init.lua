--- Main entry point for `super-sql.nvim` — Oracle SQL Developer & PL/SQL IDE for Neovim.

local config = require("super_sql.config")
local rpc = require("super_sql.rpc.client")
local bootstrap = require("super_sql.rpc.bootstrap")
local state = require("super_sql.core.state")
local safety = require("super_sql.core.safety")
local statement = require("super_sql.core.statement")
local file_bindings = require("super_sql.core.file_bindings")
local notebook = require("super_sql.core.notebook")
local history = require("super_sql.core.history")
local virtual_fs = require("super_sql.core.virtual_fs")
local diagnostics = require("super_sql.lsp.diagnostics")
local intellisense = require("super_sql.lsp.intellisense")
local conn_api = require("super_sql.api.connections")
local ws_api = require("super_sql.api.worksheets")
local grid = require("super_sql.ui.grid")
local gutter = require("super_sql.ui.gutter")
local inline_result = require("super_sql.ui.inline_result")
local binds_ui = require("super_sql.ui.binds")
local plan_ui = require("super_sql.ui.plan")
local statusline = require("super_sql.ui.statusline")
local picker = require("super_sql.ui.picker")
local tree_ui = require("super_sql.ui.tree")
local conn_form = require("super_sql.ui.conn_form")

local M = {}

--- Public `@oracle/sql-developer-api` v25.2.0 mirror.
M.api = {
  connections = function()
    return conn_api.instance()
  end,
  worksheets = function()
    return ws_api.instance()
  end,
}

M.statusline = statusline.statusline

local function flash_range(bufnr, range)
  if not range or not range.start or not range["end"] or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  local ns = vim.api.nvim_create_namespace("super_sql_flash")
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  local s_line = range.start.line or 0
  local e_line = range["end"].line or s_line
  for l = s_line, e_line do
    pcall(vim.api.nvim_buf_add_highlight, bufnr, ns, "Visual", l, 0, -1)
  end
  local ms = config.get().execution.flash_statement_ms or 220
  vim.defer_fn(function()
    if vim.api.nvim_buf_is_valid(bufnr) then
      vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
    end
  end, ms)
end

local function update_worksheet_winbar(bufnr)
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == bufnr then
      local sl = statusline.statusline(bufnr)
      if sl ~= "" then
        vim.wo[win].winbar = " " .. sl
      end
    end
  end
end

local function resolve_active_session(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local ws = state.get_worksheet(bufnr)
  if ws and ws.session_id and state.sessions[ws.session_id] then
    return state.sessions[ws.session_id], ws
  end
  return nil, ws
end

--- Connect to a saved connection (handles encrypted vault unlock or interactive password prompt).
---@param conn_id string
---@param opts? table
---@return table|nil session
function M.connect(conn_id, opts)
  opts = opts or {}
  local conns = M.api.connections():list()
  local target
  for _, c in ipairs(conns) do
    if c.id == conn_id or c.name:lower() == conn_id:lower() then
      target = c
      break
    end
  end
  if not target then
    vim.notify("super-sql: unknown connection '" .. tostring(conn_id) .. "'", vim.log.levels.ERROR)
    return nil
  end

  local sess, err = target:connect(opts)
  if err and err.data and err.data.vaultLocked then
    local master = vim.fn.inputsecret("Unlock SuperSql Encrypted Vault passphrase: ")
    if master == "" then return nil end
    local _, uerr = rpc.request_sync("vault/unlock", { passphrase = master })
    if uerr then
      vim.notify("Vault unlock failed: " .. (uerr.message or ""), vim.log.levels.ERROR)
      return nil
    end
    sess, err = target:connect(opts)
  end

  local err_msg = tostring(err and err.message or ""):lower()
  local needs_pw = err and (
    err_msg:find("ora%-01017")
    or err_msg:find("28p01")
    or err_msg:find("access denied")
    or (not opts.password and err_msg:find("password"))
  )
  if needs_pw and (target.def.dialect or "oracle") ~= "sqlite" then
    local pw = vim.fn.inputsecret(string.format("Password for %s (%s): ", target.name, target.def.user or ""))
    if pw == "" then return nil end
    local save = vim.fn.confirm("Save password encrypted in SuperSql Vault?", "&Yes\n&No", 1) == 1
    sess, err = target:connect(vim.tbl_extend("force", opts, { password = pw, savePassword = save }))
  end

  if err or not sess then
    vim.notify("super-sql connect failed: " .. (err and err.message or "unknown"), vim.log.levels.ERROR)
    return nil
  end

  local d_badge = statement.dialect_badge(sess.dialect)
  vim.notify(string.format("Connected [%s] %s (%s)", d_badge, sess.connection_name, sess.schema ~= "" and sess.schema or sess.server_version), vim.log.levels.INFO)
  return sess
end

--- Attach a buffer to a connection (connecting if needed).
function M.attach_connection(conn_id, bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local sess
  local mode = config.get().connections.session_mode
  if mode == "shared" then
    for _, s in pairs(state.sessions) do
      if s.connection_id == conn_id or s.connection_name == conn_id then
        sess = s
        break
      end
    end
  end
  sess = sess or M.connect(conn_id)
  if not sess then return nil end

  local ws = ws_api.Worksheet.new(bufnr)
  ws:attach(sess)
  file_bindings.bind_file(bufnr, sess.connection_id, sess.connection_name)
  intellisense.attach_buffer(bufnr)
  if notebook.is_notebook_buf(bufnr) then
    notebook.attach_buffer(bufnr)
  else
    gutter.attach(bufnr)
  end
  update_worksheet_winbar(bufnr)
  return sess
end

--- Open a new SQL Worksheet (optionally auto-saved scratchpad) attached to `conn_id`.
function M.new_worksheet(conn_id)
  local cfg = config.get().connections
  if cfg.scratchpad_autosave then
    local path = history.scratchpad_path(conn_id or "scratch")
    vim.cmd("edit " .. vim.fn.fnameescape(path))
  else
    vim.cmd("enew")
    vim.bo.filetype = "sql"
  end
  local bufnr = vim.api.nvim_get_current_buf()
  vim.bo[bufnr].filetype = "sql"
  if conn_id then
    M.attach_connection(conn_id, bufnr)
  end
  return bufnr
end

--- Execute arbitrary SQL string against active session.
---@param sql string
---@param bufnr? integer
---@param stmt_start_line? integer 0-based start line for gutter status feedback
---@param stmt_end_line? integer 0-based end line for inline collapsible result anchor
function M.run_sql(sql, bufnr, stmt_start_line, stmt_end_line)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local sess, ws = resolve_active_session(bufnr)
  if not sess then
    -- Auto-check per-file remembered datasource or `-- @connection:` directive
    local remembered = file_bindings.get_for_buffer(bufnr)
    if remembered then
      sess = M.attach_connection(remembered, bufnr)
      ws = state.get_worksheet(bufnr)
    end
  end
  if not sess then
    vim.notify("No Oracle datasource attached to this file. Press <leader>oa to pick via Telescope.", vim.log.levels.WARN)
    return
  end

  local prep, perr = sess:prepare_sql(sql)
  if perr or not prep or prep.statementType == "ignore" then
    vim.notify("Nothing to execute", vim.log.levels.INFO)
    return
  end

  local allowed, reason = safety.check_execution({
    env = sess.env,
    readOnly = sess.read_only,
    connectionId = sess.connection_id,
    connectionName = sess.connection_name,
  }, prep)
  if not allowed then
    vim.notify(reason or "Execution blocked", vim.log.levels.WARN)
    return
  end

  local function dispatch(binds, substs)
    diagnostics.clear(bufnr)
    if stmt_start_line ~= nil then
      gutter.set_status(bufnr, stmt_start_line, "running")
    end
    state.emit("SuperSqlWillExecuteCommand", { worksheet = ws, commandId = "runStatement" })
    sess:execute_query(
      { sql = prep.statementText or sql, binds = binds, substitutions = substs },
      { pageSize = config.get().execution.page_size, dbmsOutput = config.get().execution.dbms_output },
      function(err, rs, raw_stmt)
        if ws then
          ws.dirty_txn_count = sess.dirty_txn_count
          ws.last_error = err
        end
        update_worksheet_winbar(bufnr)
        history.record({
          sql = prep.statementText or sql,
          connection = sess.connection_name,
          sql_id = prep.statementSqlId,
          elapsed_ms = raw_stmt and raw_stmt.elapsedMs or 0,
          rows = rs and #rs:rows() or 0,
          ok = err == nil,
          error = err and err.message or nil,
        })
        state.emit("SuperSqlDidExecuteCommand", {
          worksheet = ws,
          commandId = "runStatement",
          result = err and { data = nil, error = err } or { data = raw_stmt, error = nil },
        })
        local anchor_start = stmt_start_line or (prep.statementRange and prep.statementRange.start and prep.statementRange.start.line) or 0
        local anchor_end = stmt_end_line or (prep.statementRange and prep.statementRange["end"] and prep.statementRange["end"].line) or anchor_start
        local meta_info = {
          sql = prep.statementText or sql,
          elapsed_ms = raw_stmt and raw_stmt.elapsedMs,
          sql_id = raw_stmt and raw_stmt.statementSqlId,
          formatted_output = raw_stmt and raw_stmt.formattedOutput,
          messages = raw_stmt and raw_stmt.response,
        }
        if err then
          if stmt_start_line ~= nil then
            gutter.set_status(bufnr, stmt_start_line, "error")
          end
          diagnostics.set_execution_error(bufnr, err, anchor_start)
          if config.get().execution.inline_results then
            inline_result.set(bufnr, anchor_start, anchor_end, nil, meta_info, err)
          end
          vim.notify((err.errorCode or "ORA") .. ": " .. (err.message or ""), vim.log.levels.ERROR)
          return
        end
        if stmt_start_line ~= nil then
          gutter.set_status(bufnr, stmt_start_line, "ok")
        end
        if config.get().execution.inline_results then
          inline_result.set(bufnr, anchor_start, anchor_end, rs, meta_info, nil)
        end
        grid.show(rs, meta_info)
      end
    )
  end

  if (prep.binds and #prep.binds > 0) or (prep.substitutions and #prep.substitutions > 0) then
    binds_ui.prompt(prep, dispatch)
  else
    dispatch({}, {})
  end
end

--- Run single `;`-terminated SQL statement (or `.sqlnb` notebook cell) under cursor.
function M.run_statement()
  local bufnr = vim.api.nvim_get_current_buf()
  local sess = resolve_active_session(bufnr)
  if not sess then
    local remembered = file_bindings.get_for_buffer(bufnr)
    if remembered then
      sess = M.attach_connection(remembered, bufnr)
    end
  end
  if not sess then
    picker.pick_connection({
      force_picker = "telescope",
      on_select = function(conn)
        if M.attach_connection(conn.id, bufnr) then
          M.run_statement()
        end
      end,
    })
    return
  end

  local pos = vim.api.nvim_win_get_cursor(0)
  if notebook.is_notebook_buf(bufnr) then
    local cell = notebook.cell_at_line(bufnr, pos[1] - 1)
    if not cell then
      vim.notify("Place cursor inside a ```sql cell to run", vim.log.levels.WARN)
      return
    end
    flash_range(bufnr, {
      start = { line = cell.start_line, character = 0 },
      ["end"] = { line = cell.end_line, character = 0 },
    })
    notebook.run_cell(bufnr, cell)
    return
  end

  local span = statement.at_line(bufnr, pos[1] - 1)
  if not span or not span.text or span.text == "" then
    vim.notify("No SQL statement found under cursor", vim.log.levels.WARN)
    return
  end
  flash_range(bufnr, {
    start = { line = span.start_line, character = span.start_col },
    ["end"] = { line = span.end_line, character = span.end_col },
  })
  M.run_sql(span.text, bufnr, span.start_line, span.end_line)
end

--- Run entire buffer as multi-statement script (auto-routes SQLcl directives when needed).
function M.run_script(force_sqlcl)
  local bufnr = vim.api.nvim_get_current_buf()
  local sess, ws = resolve_active_session(bufnr)
  if not sess then
    vim.notify("Attach a connection first (<leader>Qa)", vim.log.levels.WARN)
    return
  end
  local sql = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
  local engine = force_sqlcl and "sqlcl" or config.get().engine.default
  state.emit("SuperSqlWillExecuteCommand", { worksheet = ws, commandId = "runScript" })
  sess:execute({ sql = sql }, { responseFormat = "text", engine = engine, pageSize = config.get().execution.page_size }, function(err, output)
    if ws then ws.dirty_txn_count = sess.dirty_txn_count end
    update_worksheet_winbar(bufnr)
    state.emit("SuperSqlDidExecuteCommand", {
      worksheet = ws,
      commandId = "runScript",
      result = err and { data = nil, error = err } or { data = output, error = nil },
    })
    if err then
      vim.notify("Script failed: " .. (err.message or ""), vim.log.levels.ERROR)
      return
    end
    local out_lines = type(output) == "string" and vim.split(output, "\n", { plain = true }) or (output and output.stdout or { "(completed)" })
    grid.show(nil, { messages = out_lines })
  end)
end

function M.explain_plan()
  local bufnr = vim.api.nvim_get_current_buf()
  local sess = resolve_active_session(bufnr)
  if not sess then
    vim.notify("Attach a connection first (<leader>Qa)", vim.log.levels.WARN)
    return
  end
  local full_sql = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
  local pos = vim.api.nvim_win_get_cursor(0)
  local prep = sess:prepare_sql(full_sql, { line = pos[1] - 1, character = pos[2] })
  if not prep or not prep.statementText then return end
  rpc.request("tuning/explain", { sessionId = sess.id, sql = prep.statementText }, function(err, res)
    if err or not res then
      vim.notify("Explain Plan failed: " .. (err and err.message or ""), vim.log.levels.ERROR)
      return
    end
    plan_ui.show(res, prep.statementText)
  end)
end

function M.search_source(pattern)
  local sess = resolve_active_session()
  if not sess then
    vim.notify("Attach a connection first (<leader>Qa)", vim.log.levels.WARN)
    return
  end
  if not pattern or pattern == "" then
    pattern = vim.fn.input("Search Oracle PL/SQL source (regex): ")
    if pattern == "" then return end
  end
  rpc.request("catalog/search_source", { sessionId = sess.id, pattern = pattern }, function(err, hits)
    if err or not hits or #hits == 0 then
      vim.notify("No matches found for '" .. pattern .. "'", vim.log.levels.INFO)
      return
    end
    local qf = {}
    for _, h in ipairs(hits) do
      table.insert(qf, {
        filename = virtual_fs.build_uri(sess.id, h.schema, h.type, h.name),
        lnum = h.line,
        col = 1,
        text = h.text,
      })
    end
    vim.fn.setqflist(qf, "r")
    vim.cmd("copen")
  end)
end

function M.show_erd(table_name)
  local sess = resolve_active_session()
  if not sess then
    vim.notify("Attach a connection first (<leader>Qa)", vim.log.levels.WARN)
    return
  end
  rpc.request("catalog/erd", { sessionId = sess.id, table = table_name }, function(err, res)
    if err or not res then
      vim.notify("ERD failed: " .. (err and err.message or ""), vim.log.levels.ERROR)
      return
    end
    vim.cmd("vnew")
    local buf = vim.api.nvim_get_current_buf()
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].filetype = "markdown"
    local lines = { "# ERD: " .. (table_name or res.schema), "", "```mermaid" }
    for _, l in ipairs(vim.split(res.mermaid or "", "\n", { plain = true })) do
      table.insert(lines, l)
    end
    table.insert(lines, "```")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  end)
end

function M.invalid_objects()
  local sess = resolve_active_session()
  if not sess then
    vim.notify("Attach a connection first (<leader>Qa)", vim.log.levels.WARN)
    return
  end
  local items = rpc.request_sync("catalog/invalid_objects", { sessionId = sess.id }, 8000) or {}
  if #items == 0 then
    vim.notify("All objects in schema " .. sess.schema .. " are VALID", vim.log.levels.INFO)
    return
  end
  vim.ui.select(items, {
    prompt = "Invalid Objects (" .. #items .. ") — select to open & fix:",
    format_item = function(o) return string.format("[%s] %s.%s", o.type, o.schema, o.name) end,
  }, function(choice)
    if choice then
      virtual_fs.open(sess.id, choice.schema, choice.type, choice.name)
    end
  end)
end

--- Command dispatcher for `:SuperSql ...`
function M.command(args)
  local sub = args[1] or "tree"
  local rest = vim.list_slice(args, 2)

  if sub == "ide" then
    require("super_sql.ui.ide").toggle(rest[1])
  elseif sub == "demo" then
    require("super_sql.ui.demo").open()
  elseif sub == "hub" then
    picker.hub()
  elseif sub == "tree" then
    tree_ui.toggle()
  elseif sub == "bootstrap" then
    bootstrap.bootstrap()
  elseif sub == "connect" then
    if rest[1] then M.connect(rest[1]) else picker.pick_connection({ force_picker = "telescope" }) end
  elseif sub == "attach" or sub == "datasource" then
    if rest[1] then M.attach_connection(rest[1]) else picker.pick_connection({ force_picker = "telescope" }) end
  elseif sub == "inline" then
    local act = rest[1] or "toggle"
    local b = vim.api.nvim_get_current_buf()
    if act == "toggle" then
      local cur = config.get().execution.inline_results
      config.get().execution.inline_results = not cur
      vim.notify("SuperSql inline query results: " .. (config.get().execution.inline_results and "ON" or "OFF"), vim.log.levels.INFO)
    elseif act == "fold" or act == "collapse" then
      inline_result.toggle_collapse_at(b)
    elseif act == "collapse-all" then
      inline_result.set_all_collapsed(b, true)
    elseif act == "expand-all" then
      inline_result.set_all_collapsed(b, false)
    elseif act == "clear" then
      inline_result.clear(b)
      vim.notify("Cleared inline results in buffer", vim.log.levels.INFO)
    end
  elseif sub == "notebook" then
    local act = rest[1] or "run-all"
    if act == "run-all" then
      notebook.run_all()
    elseif act == "add-sql" then
      notebook.add_cell("sql")
    elseif act == "add-md" then
      notebook.add_cell("md")
    elseif act == "demo" then
      local src = debug.getinfo(1, "S").source
      if src:sub(1, 1) == "@" then src = src:sub(2) end
      local root = vim.fn.fnamemodify(src, ":h:h:h")
      require("super_sql.ui.demo").open_notebook(root .. "/examples/demo.sqlnb")
    elseif act == "new" then
      local target = rest[2] or vim.fn.input("New .sqlnb notebook path: ", "query_notebook.sqlnb")
      if target ~= "" then
        if not target:match("%.sqlnb$") then target = target .. ".sqlnb" end
        vim.cmd("edit " .. vim.fn.fnameescape(target))
      end
    end
  elseif sub == "worksheet" then
    M.new_worksheet(rest[1])
  elseif sub == "run" then
    M.run_statement()
  elseif sub == "run-script" then
    M.run_script(false)
  elseif sub == "run-sqlcl" then
    M.run_script(true)
  elseif sub == "cancel" then
    local sess = resolve_active_session()
    if sess then sess:cancel() vim.notify("Sent OOB cancel to Oracle", vim.log.levels.WARN) end
  elseif sub == "commit" then
    local sess, ws = resolve_active_session()
    if sess then
      sess:commit(function(err)
        if ws then ws.dirty_txn_count = 0 end
        update_worksheet_winbar(vim.api.nvim_get_current_buf())
        vim.notify(err and ("COMMIT failed: " .. err.message) or "COMMIT complete", err and vim.log.levels.ERROR or vim.log.levels.INFO)
      end)
    end
  elseif sub == "rollback" then
    local sess, ws = resolve_active_session()
    if sess then
      sess:rollback(function(err)
        if ws then ws.dirty_txn_count = 0 end
        update_worksheet_winbar(vim.api.nvim_get_current_buf())
        vim.notify(err and ("ROLLBACK failed: " .. err.message) or "ROLLBACK complete", err and vim.log.levels.ERROR or vim.log.levels.INFO)
      end)
    end
  elseif sub == "explain" then
    M.explain_plan()
  elseif sub == "explain-diff" then
    plan_ui.diff_plans()
  elseif sub == "pick" then
    local what = rest[1] or "tables"
    if what == "connections" then picker.pick_connection()
    elseif what == "tables" then picker.pick_table()
    elseif what == "columns" then picker.pick_columns()
    elseif what == "objects" then picker.pick_objects()
    elseif what == "history" then picker.pick_history()
    else vim.notify("Unknown picker: " .. what, vim.log.levels.WARN) end
  elseif sub == "history" then
    picker.pick_history()
  elseif sub == "connection" then
    local act = rest[1] or "add"
    if act == "add" then
      conn_form.add_connection_wizard()
    elseif act == "import-dbtools" then
      local imported, err = rpc.request_sync("connections/import_dbtools", { path = rest[2] })
      if err then
        vim.notify("Import failed: " .. (err.message or ""), vim.log.levels.ERROR)
      else
        vim.notify("Imported " .. tostring(imported and #imported or 0) .. " connection(s) from ~/.DBTools", vim.log.levels.INFO)
      end
    end
  elseif sub == "vault" then
    local act = rest[1] or "status"
    if act == "status" then
      local st = rpc.request_sync("vault/status", {})
      vim.notify(vim.inspect(st), vim.log.levels.INFO)
    elseif act == "lock" then
      rpc.request_sync("vault/lock", {})
      vim.notify("SuperSql Vault locked", vim.log.levels.INFO)
    elseif act == "unlock" then
      local pass = vim.fn.inputsecret("Vault passphrase: ")
      local _, err = rpc.request_sync("vault/unlock", { passphrase = pass ~= "" and pass or nil })
      vim.notify(err and ("Unlock failed: " .. err.message) or "SuperSql Vault unlocked", err and vim.log.levels.ERROR or vim.log.levels.INFO)
    elseif act == "rotate-key" then
      local pass = vim.fn.inputsecret("New vault passphrase (leave empty to regenerate keyring key): ")
      local _, err = rpc.request_sync("vault/rotate_key", { newPassphrase = pass ~= "" and pass or nil })
      vim.notify(err and ("Rotate failed: " .. err.message) or "Vault encryption key rotated", err and vim.log.levels.ERROR or vim.log.levels.INFO)
    end
  elseif sub == "search-source" then
    M.search_source(table.concat(rest, " "))
  elseif sub == "invalid-objects" then
    M.invalid_objects()
  elseif sub == "erd" then
    M.show_erd(rest[1])
  elseif sub == "inspect" then
    local sess = resolve_active_session()
    if not sess then
      vim.notify("Attach a connection first (<leader>oa)", vim.log.levels.WARN)
    elseif rest[1] then
      require("super_sql.ui.inspector").open_table(sess, sess.schema, rest[1]:upper(), "TABLE", "columns")
    else
      picker.pick_table({
        on_select = function(t)
          require("super_sql.ui.inspector").open_table(sess, t.schema, t.name, t.type, "columns")
        end,
      })
    end
  elseif sub == "datatables" then
    if state.active_grid and state.active_grid.rs then
      require("super_sql.integrations.super_datatables").open_result_set(state.active_grid.rs, state.active_grid.meta_info)
    else
      vim.notify("Run a query first before opening in super-datatables.nvim", vim.log.levels.WARN)
    end
  elseif sub == "send-agent" then
    require("super_sql.integrations.super_harness").send_context_to_agent()
  elseif sub == "daemon-restart" then
    rpc.restart()
    vim.notify("supersql-daemon restarted", vim.log.levels.INFO)
  elseif sub == "reload" then
    M.reload()
  else
    vim.notify("super-sql: unknown subcommand '" .. tostring(sub) .. "'", vim.log.levels.WARN)
  end
end

local function apply_keymaps()
  local km = config.get().keymaps
  if not km or km.enabled == false then
    return
  end
  local function map(lhs, rhs, desc)
    if lhs and lhs ~= false then
      vim.keymap.set("n", lhs, rhs, { silent = true, desc = "SuperSql: " .. desc })
    end
  end
  map(km.open_ide, function() require("super_sql.ui.ide").toggle() end, "Toggle Snappy SQL IDE workspace")
  map(km.open_hub, function() picker.hub() end, "Open SuperSql Action Hub (Snacks)")
  map(km.toggle_tree, function() tree_ui.toggle() end, "Toggle Schema Explorer sidebar")
  map(km.worksheet_new, function() M.new_worksheet() end, "New SQL Worksheet")
  map(km.pick_connection, function() picker.pick_connection({ force_picker = "telescope" }) end, "Pick Oracle datasource for file (Telescope)")
  map(km.pick_table, function() picker.pick_table() end, "Pick table / view (Snacks)")
  map(km.pick_columns, function() picker.pick_columns() end, "Pick columns for active query")
  map(km.find_object, function() picker.pick_objects() end, "Find schema object")
  map(km.run_statement, function() M.run_statement() end, "Run SQL statement / notebook cell")
  map(km.run_script, function() M.run_script(false) end, "Run buffer as SQL script")
  map(km.cancel, function() M.command({ "cancel" }) end, "Cancel running query")
  map(km.explain_plan, function() M.explain_plan() end, "Explain Plan")
  map(km.commit, function() M.command({ "commit" }) end, "COMMIT transaction")
  map(km.rollback, function() M.command({ "rollback" }) end, "ROLLBACK transaction")
  map(km.history, function() picker.pick_history() end, "Search SQL history")
  map(km.open_datatables, function() M.command({ "datatables" }) end, "Open results in super-datatables.nvim")
  map(km.send_to_agent, function() M.command({ "send-agent" }) end, "Send SQL context to super-harness.nvim")
  map(km.toggle_inline_fold, function() inline_result.toggle_collapse_at(vim.api.nvim_get_current_buf()) end, "Collapse / expand inline result under cursor")
  map(km.toggle_inline_mode, function() M.command({ "inline", "toggle" }) end, "Toggle inline query results ON/OFF")
end

--- Hot-reload `super-sql.nvim` cleanly without restarting Neovim.
function M.reload()
  local saved_opts = vim.deepcopy(config.get())
  rpc.stop()
  for name, _ in pairs(package.loaded) do
    if name:match("^super_sql") or name:match("^neo%-tree%.sources%.super_sql") or name == "telescope._extensions.super_sql" then
      package.loaded[name] = nil
    end
  end
  require("super_sql").setup(saved_opts)
  vim.notify("super-sql.nvim reloaded", vim.log.levels.INFO)
end

---@param user_opts? table
function M.setup(user_opts)
  config.setup(user_opts)
  virtual_fs.setup()
  notebook.setup()
  apply_keymaps()

  -- Register Telescope extension automatically if Telescope is loaded
  pcall(function()
    require("telescope").load_extension("super_sql")
  end)

  vim.api.nvim_create_autocmd("FileType", {
    group = vim.api.nvim_create_augroup("SuperSqlGutterAuto", { clear = true }),
    pattern = { "sql", "plsql", "supersql" },
    callback = function(ev)
      gutter.attach(ev.buf)
    end,
  })

  -- Attach play gutter to any already-open SQL buffer right away
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) then
      local ft = vim.bo[b].filetype
      if ft == "sql" or ft == "plsql" or ft == "supersql" then
        gutter.attach(b)
      end
    end
  end

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("SuperSqlShutdown", { clear = true }),
    callback = function()
      rpc.stop()
    end,
  })

  return M
end

return M
