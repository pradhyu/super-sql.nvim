--- Headless Neovim test suite for super-sql.nvim.

local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(string.format("ASSERT FAIL (%s): expected=%s actual=%s", msg or "", vim.inspect(expected), vim.inspect(actual)))
  end
end

local function assert_true(cond, msg)
  if not cond then
    error("ASSERT FAIL: " .. (msg or "expected truthy"))
  end
end

local passed = 0
local function test(name, fn)
  local ok, err = pcall(fn)
  if not ok then
    io.stderr:write("✗ " .. name .. "\n  " .. tostring(err) .. "\n")
    vim.cmd("cq 1")
  end
  passed = passed + 1
  io.stdout:write("✓ " .. name .. "\n")
end

local supersql = require("super_sql")
local rpc = require("super_sql.rpc.client")
local state = require("super_sql.core.state")
local safety = require("super_sql.core.safety")
local virtual_fs = require("super_sql.core.virtual_fs")
local diagnostics = require("super_sql.lsp.diagnostics")
local intellisense = require("super_sql.lsp.intellisense")
local grid = require("super_sql.ui.grid")

supersql.setup({
  keymaps = { enabled = false },
  lsp = { intellisense_mode = "hybrid", fk_join_suggestions = true },
})

test("1. @oracle/sql-developer-api Connections, Session, ResultSet pagination & autocmds", function()
  local events = {}
  vim.api.nvim_create_autocmd("User", {
    pattern = "SuperSqlConnectionStatus",
    callback = function(ev) table.insert(events, ev.data.status) end,
  })

  local next_calls = 0
  rpc.set_mock_handler(function(method, params)
    if method == "connections/list" then
      return { { id = "local-23", name = "Local Oracle 23ai", user = "dev_user", host = "localhost", port = 1521, service_name = "FREEPDB1", env = "dev" } }
    elseif method == "session/connect" then
      return { sessionId = "sess-1", connectionId = params.connectionId, connectionName = "Local Oracle 23ai", schema = "DEV_USER", env = "dev", readOnly = false, status = "connected", thinMode = true }
    elseif method == "query/execute" then
      return {
        statementId = 1,
        statementType = "query",
        statementSqlId = "a5ks9fhw2v9s1",
        elapsedMs = 7,
        resultSet = {
          cursorId = "cur-1",
          metadata = { { columnName = "ID", jsonColumnName = "ID", columnTypeName = "NUMBER" }, { columnName = "NAME", jsonColumnName = "NAME", columnTypeName = "VARCHAR2" } },
          items = { { ID = 1, NAME = "Ada" } },
          hasMore = true,
          offset = 0,
          limit = 1,
          count = 1,
        },
      }
    elseif method == "cursor/next" then
      next_calls = next_calls + 1
      return { cursorId = "cur-1", items = { { ID = 2, NAME = "Grace" } }, hasMore = false, offset = 1, limit = 1, count = 1 }
    elseif method == "session/disconnect" then
      return { disconnected = true }
    end
    return {}
  end)

  local conns = supersql.api.connections():list()
  assert_eq(#conns, 1, "one connection")
  local sess, err = conns[1]:connect()
  assert_eq(err, nil, "connect err nil")
  assert_eq(sess.schema, "DEV_USER", "schema")

  local rs, qerr = sess:execute_query({ sql = "SELECT id, name FROM employees" }, { pageSize = 1 })
  assert_eq(qerr, nil, "query err nil")
  assert_true(rs:has_next(), "has_next true")
  assert_eq(#rs:rows(), 1, "first page row count")

  local page2 = rs:next()
  assert_eq(next_calls, 1, "next rpc called")
  assert_eq(#page2, 1, "page 2 count")
  assert_eq(#rs:rows(), 2, "accumulated rows")
  assert_true(not rs:has_next(), "exhausted")

  local ok_disc = conns[1]:disconnect()
  assert_true(ok_disc, "disconnected")
  assert_eq(events[1], "opened", "opened event")
  assert_eq(events[2], "closed", "closed event")
end)

test("2. Worksheets API & custom register_command lifecycle events", function()
  local fired = {}
  vim.api.nvim_create_autocmd("User", {
    pattern = { "SuperSqlWillExecuteCommand", "SuperSqlDidExecuteCommand" },
    callback = function(ev) table.insert(fired, ev.match .. ":" .. ev.data.commandId) end,
  })
  local dispose = supersql.api.worksheets():register_command("myCustomCmd", function(ws)
    return "ran-on-" .. tostring(ws.bufnr)
  end)
  local res, err = supersql.api.worksheets():invoke_command("myCustomCmd")
  assert_eq(err, nil, "custom cmd err")
  assert_true(vim.startswith(res, "ran-on-"), "custom cmd result")
  assert_eq(fired[1], "SuperSqlWillExecuteCommand:myCustomCmd", "will event")
  assert_eq(fired[2], "SuperSqlDidExecuteCommand:myCustomCmd", "did event")
  dispose()
end)

test("3. PROD Safety Shield blocks writes on read-only connections", function()
  local allowed, reason = safety.check_execution(
    { env = "prod", readOnly = true, connectionName = "PROD_FIN" },
    { statementType = "dml", statementText = "DELETE FROM orders WHERE id = 1" }
  )
  assert_true(not allowed, "dml blocked on read-only")
  assert_true(reason:find("READ%-ONLY") ~= nil, "reason mentions read-only")

  local q_allowed = safety.check_execution(
    { env = "prod", readOnly = true, connectionName = "PROD_FIN" },
    { statementType = "query", statementText = "SELECT 1 FROM dual" }
  )
  assert_true(q_allowed, "select allowed on read-only")
end)

test("4. supersql:// virtual URI builder/parser & diagnostics mapping", function()
  local uri = virtual_fs.build_uri("sess-9", "dev_user", "PACKAGE BODY", "order_pkg")
  assert_eq(uri, "supersql://sess-9/DEV_USER/PACKAGE_BODY/ORDER_PKG.pkb", "uri format")
  local parsed = virtual_fs.parse_uri(uri)
  assert_eq(parsed.session_id, "sess-9", "parsed session")
  assert_eq(parsed.object_type, "PACKAGE_BODY", "parsed type")
  assert_eq(parsed.object_name, "ORDER_PKG", "parsed name")

  local buf = vim.api.nvim_create_buf(false, true)
  diagnostics.set_execution_error(buf, {
    errorCode = "ORA-00942",
    message = "table or view does not exist",
    cause = "Missing table",
    action = "Check name",
    line = 2,
    column = 15,
  }, 5)
  local diags = vim.diagnostic.get(buf, { namespace = diagnostics.ns })
  assert_eq(#diags, 1, "one diagnostic")
  assert_eq(diags[1].lnum, 6, "offset line")
  assert_true(diags[1].message:find("Cause: Missing table") ~= nil, "cause included")
end)

test("5. Hybrid & On-Demand Schema IntelliSense (alias columns + FK joins)", function()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_current_buf(buf)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "SELECT e. FROM hr.employees e" })
  state.sessions["sess-lsp"] = { id = "sess-lsp", schema = "HR", connection_name = "DEV" }
  state.set_worksheet(buf, { bufnr = buf, session_id = "sess-lsp", connection_name = "DEV" })

  rpc.set_mock_handler(function(method)
    if method == "sql/prepare" then
      return { tables = { { schema = "HR", table = "EMPLOYEES", alias = "e" } } }
    elseif method == "catalog/columns" then
      return {
        { name = "EMPLOYEE_ID", dataType = "NUMBER", displayType = "NUMBER(8)", isPk = true, nullable = false },
        { name = "SALARY", dataType = "NUMBER", displayType = "NUMBER(10,2)", isPk = false, nullable = false },
      }
    elseif method == "catalog/foreign_keys" then
      return {
        { table = "EMPLOYEES", column = "DEPARTMENT_ID", refTable = "DEPARTMENTS", refColumn = "DEPARTMENT_ID" },
      }
    end
    return {}
  end)

  -- Alias trigger `e.` works in hybrid mode
  local col_items = intellisense.complete(buf, "SELECT e.", 9, false)
  assert_eq(#col_items, 2, "alias columns returned")
  assert_eq(col_items[1].word, "employee_id", "first column")

  -- FK-aware JOIN suggestion works automatically
  local join_items = intellisense.complete(buf, "SELECT * FROM hr.employees e JOIN ", 34, false)
  assert_eq(#join_items, 1, "fk join suggested")
  assert_true(join_items[1].word:find("departments d ON d.department_id = e.department_id") ~= nil, "fk join clause")

  -- Quiet on normal typing in hybrid mode
  local quiet = intellisense.complete(buf, "SELECT ", 7, false)
  assert_eq(#quiet, 0, "quiet during normal typing in hybrid mode")
end)

test("6. Virtual DataTable Viewer: ASCII/UI borders, filters, sorting, pin/hide, export & aggregates", function()
  local fake_rs = {
    metadata = function()
      return {
        { columnName = "NAME", jsonColumnName = "NAME", columnTypeName = "VARCHAR2" },
        { columnName = "SAL", jsonColumnName = "SAL", columnTypeName = "NUMBER" },
      }
    end,
    rows = function()
      return { { NAME = "Ada", SAL = 100 }, { NAME = "Grace", SAL = 200 }, { NAME = "Alan", SAL = nil } }
    end,
    has_next = function() return false end,
  }
  local ui_lines, _, _, ui_layout = grid.format_table(fake_rs, {}, { border_style = "unicode" })
  assert_true(ui_lines[1]:sub(1, 3) == "┌", "unicode top border")
  assert_true(ui_layout.col_spans and #ui_layout.col_spans == 2, "byte spans computed")

  local ascii_lines = grid.format_table(fake_rs, {}, { border_style = "ascii", sort = { key = "SAL", dir = "desc" } })
  assert_true(ascii_lines[1]:sub(1, 1) == "+", "ascii top border")
  assert_true(ascii_lines[2]:find("SAL ▼") ~= nil, "sort indicator in header")

  local filtered = grid.apply_view(fake_rs:rows(), { filters = { { key = "SAL", op = ">", value = "150" } } })
  assert_eq(#filtered, 1, "numeric > filter")
  assert_eq(filtered[1].NAME, "Grace", "filtered row")

  local sorted_desc = grid.apply_view(fake_rs:rows(), { sort = { key = "SAL", dir = "desc" } })
  assert_eq(sorted_desc[1].NAME, "Grace", "desc max first")
  assert_eq(sorted_desc[3].NAME, "Alan", "nulls sort last")

  local md = grid.export_text("markdown", { "NAME", "SAL" }, filtered)
  assert_true(md:find("| Grace | 200 |", 1, true) ~= nil, "markdown export")

  local agg = grid.column_aggregates(fake_rs:rows(), "SAL")
  assert_eq(agg.count, 3, "count")
  assert_eq(agg.nulls, 1, "nulls")
  assert_eq(agg.sum, 300, "sum")
  assert_eq(agg.avg, 150, "avg")

  -- Multi-tab bottom DataTable: append 2 tabs, switch, close tab 1
  local mgr = grid.show(fake_rs, { title = "EMPLOYEES" })
  assert_eq(#mgr.tabs, 1, "tab 1 added")
  mgr = grid.show(fake_rs, { title = "ORDERS" })
  assert_eq(#mgr.tabs, 2, "tab 2 appended")
  assert_eq(mgr.active_idx, 2, "active tab is newest")
  mgr.switch_tab(1)
  assert_eq(mgr.active_idx, 1, "switched to tab 1")
  mgr.close_tab(1)
  assert_eq(#mgr.tabs, 1, "tab 1 closed cleanly")
  assert_eq(mgr.tabs[1].title, "ORDERS", "remaining tab is ORDERS")
  mgr.close_tab(1)
  assert_eq(#mgr.tabs, 0, "all tabs closed")
end)

test("7. Lua L1 cache coalescing & async blink.cmp provider", function()
  local cache = require("super_sql.core.cache")
  local blink_src = require("super_sql.lsp.blink_source").new()
  cache.invalidate()

  local calls = 0
  rpc.set_mock_handler(function(method)
    if method == "catalog/tables" then
      calls = calls + 1
      return { { schema = "DEV", name = "ORDERS", type = "TABLE", numRows = 42, comments = "Orders" } }
    elseif method == "sql/prepare" then
      return { tables = { { schema = "DEV", table = "ORDERS", alias = "o" } } }
    elseif method == "catalog/columns" then
      return { { name = "ORDER_ID", dataType = "NUMBER", displayType = "NUMBER(12)", isPk = true } }
    end
    return {}
  end)

  local got = 0
  cache.fetch("k1", "catalog/tables", {}, function(_, d) got = got + #d end)
  cache.fetch("k1", "catalog/tables", {}, function(_, d) got = got + #d end)
  assert_eq(calls, 1, "L1 cache hit avoids duplicate RPC")
  assert_eq(got, 2, "both callers received cached data")

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_current_buf(buf)
  vim.bo[buf].filetype = "sql"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "SELECT o. FROM orders o" })
  state.sessions["sess-blink"] = { id = "sess-blink", connection_id = "c1", schema = "DEV" }
  state.set_worksheet(buf, { bufnr = buf, session_id = "sess-blink", connection_name = "DEV" })
  assert_true(blink_src:enabled(), "blink source enabled on attached SQL buffer")

  local completed = nil
  blink_src:get_completions({ bufnr = buf, line = "SELECT o.", cursor = { 1, 9 }, trigger = { kind = "trigger_character" } }, function(res)
    completed = res.items
  end)
  assert_true(completed ~= nil and #completed == 1 and completed[1].label == "order_id", "blink source returned alias column")
end)

test("8. Pure-Lua statement splitter (;-terminated SQL & /-terminated PL/SQL) & ▶ Play Gutter", function()
  local statement = require("super_sql.core.statement")
  local gutter = require("super_sql.ui.gutter")
  local sample = table.concat({
    "-- Comment with ; inside",
    "SELECT q'[a;b]' FROM dual;",
    "",
    "SELECT * FROM orders",
    "WHERE total > 10;",
    "",
    "BEGIN",
    "  DBMS_OUTPUT.PUT_LINE('hi;');",
    "END;",
    "/",
  }, "\n")

  local spans = statement.split_statements(sample)
  assert_eq(#spans, 3, "three statements split cleanly")
  assert_eq(spans[1].start_line, 1, "stmt 1 start")
  assert_eq(spans[2].start_line, 3, "stmt 2 start")
  assert_eq(spans[3].statement_type, "plsql", "stmt 3 is plsql")

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(sample, "\n", { plain = true }))
  local at_mid = statement.at_line(buf, 4)
  assert_true(at_mid ~= nil and at_mid.text:find("orders") ~= nil, "cursor on line 5 picks query #2")

  gutter.attach(buf)
  local ns = vim.api.nvim_get_namespaces()["super_sql_play_gutter"]
  local marks = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
  assert_eq(#marks, 3, "3 ▶ play gutter signs placed")
  assert_eq(vim.trim(marks[1][4].sign_text), "▶", "play sign text")
end)

test("9. Per-file datasource bindings, Inline collapsible results & .sqlnb Notebook round-trip", function()
  local file_bindings = require("super_sql.core.file_bindings")
  local inline_result = require("super_sql.ui.inline_result")
  local notebook = require("super_sql.core.notebook")

  -- Per-file `-- @connection:` header directive
  local b1 = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(b1, 0, -1, false, { "SELECT 1 FROM dual;" })
  file_bindings.write_header_directive(b1, "prod-analytics")
  assert_eq(file_bindings.parse_header_directive(b1), "prod-analytics", "header directive parsed")

  -- Inline collapsible virtual results
  local fake_rs = {
    metadata = function() return { { columnName = "X", jsonColumnName = "X", columnTypeName = "NUMBER" } } end,
    rows = function() return { { X = 42 } } end,
    has_next = function() return false end,
  }
  local entry = inline_result.set(b1, 1, 1, fake_rs, { elapsed_ms = 5, sql_id = "a5ks9fhw2v9s1" }, nil)
  assert_true(entry ~= nil and entry.collapsed == false, "inline result expanded initially")
  assert_true(inline_result.toggle_collapse_at(b1, 1), "toggled collapse")
  assert_true(entry.collapsed == true, "inline result now collapsed")
  inline_result.clear(b1)
  assert_eq(#inline_result.list(b1), 0, "inline results cleared")

  -- Oracle .sqlnb JSON parse -> extract cells -> serialize round-trip
  local raw_nb = vim.json.encode({
    cells = {
      { kind = 1, languageId = "markdown", value = "# Report" },
      { kind = 2, languageId = "oracle-sql", value = "SELECT 1 FROM dual;" },
      { kind = 2, languageId = "plsql", value = "BEGIN NULL; END;\n/" },
    },
    metadata = { connectionName = "HR_DEV" },
  })
  local nb_lines, nb_meta = notebook.parse_sqlnb(raw_nb)
  assert_eq(nb_meta.connectionName, "HR_DEV", "notebook metadata preserved")
  local cells = notebook.extract_code_cells(nb_lines)
  assert_eq(#cells, 2, "two executable SQL/PLSQL cells extracted")
  assert_eq(cells[1].sql, "SELECT 1 FROM dual;", "cell 1 sql")

  local serialized = notebook.serialize_sqlnb(nb_lines, nb_meta)
  local decoded = vim.json.decode(serialized)
  assert_eq(#decoded.cells, 3, "round-trip cell count")
  assert_eq(decoded.cells[1].kind, 1, "markdown cell kind=1")
  assert_eq(decoded.cells[2].kind, 2, "sql cell kind=2")
  assert_eq(decoded.metadata.connectionName, "HR_DEV", "round-trip connectionName")
end)

test("10. Live stdio JSON-RPC roundtrip with real bin/supersql-daemon process", function()
  rpc.set_mock_handler(nil)
  local ping, err = rpc.request_sync("ping", {}, 8000)
  assert_eq(err, nil, "live daemon ping err")
  assert_true(ping and ping.ok == true, "live daemon ping ok")
  assert_true(ping.oracledb ~= nil, "oracledb loaded in daemon")
  assert_true(ping.drivers and ping.drivers.postgres ~= nil, "psycopg loaded in daemon")
  assert_true(ping.drivers and ping.drivers.mysql ~= nil, "pymysql loaded in daemon")
  assert_true(ping.drivers and ping.drivers.sqlite ~= nil, "sqlite3 loaded in daemon")

  local prep, perr = rpc.request_sync("sql/prepare", { sql = "select * from dual" }, 5000)
  assert_eq(perr, nil, "live prepare err")
  assert_eq(prep.statementSqlId, "a5ks9fhw2v9s1", "live daemon Oracle SQL_ID matches")
  rpc.stop()
end)

test("11. Multi-database dialect badges & dialect-aware sample SQL generation", function()
  local statement = require("super_sql.core.statement")
  assert_eq(statement.dialect_badge("oracle"), "ORA", "oracle badge")
  assert_eq(statement.dialect_badge("postgres"), "PG", "postgres badge")
  assert_eq(statement.dialect_badge("mysql"), "MYSQL", "mysql badge")
  assert_eq(statement.dialect_badge("sqlite"), "SQLITE", "sqlite badge")

  assert_eq(
    statement.select_sample_sql("oracle", "HR", "EMPLOYEES", 100),
    "SELECT * FROM HR.EMPLOYEES FETCH FIRST 100 ROWS ONLY",
    "oracle sample sql"
  )
  assert_eq(
    statement.select_sample_sql("postgres", "public", "employees", 50),
    "SELECT * FROM public.employees LIMIT 50",
    "postgres sample sql"
  )
  assert_eq(
    statement.select_sample_sql("mysql", "devdb", "employees", 25),
    "SELECT * FROM `devdb`.`employees` LIMIT 25",
    "mysql sample sql"
  )
  assert_eq(
    statement.select_sample_sql("sqlite", "main", "employees", 10),
    'SELECT * FROM "employees" LIMIT 10',
    "sqlite sample sql"
  )
end)

io.stdout:write(string.format("\nAll %d headless Neovim specs passed!\n", passed))
