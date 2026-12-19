--- Interactive Live Demo Sandbox (`:SuperSql demo`) seeded with the exact 01_seed_schema.sql dataset.
--- Lets you test Snacks pickers, Virtual Grid, Record Card (K), Row Diff (m/=), Aggregates (A),
--- Explain Plan Diff, Diagnostics, and Async Explorer immediately even before starting Oracle Docker.

local rpc = require("super_sql.rpc.client")
local cache = require("super_sql.core.cache")
local state = require("super_sql.core.state")
local conn_api = require("super_sql.api.connections")
local ws_api = require("super_sql.api.worksheets")
local grid = require("super_sql.ui.grid")
local tree = require("super_sql.ui.tree")
local gutter = require("super_sql.ui.gutter")
local intellisense = require("super_sql.lsp.intellisense")

local M = {}

local DEMO_TABLES = {
  { schema = "DEV_USER", name = "DEPARTMENTS", type = "TABLE", numRows = 4, comments = "Company departments (FK parent)" },
  { schema = "DEV_USER", name = "EMPLOYEES", type = "TABLE", numRows = 5, comments = "Employee roster with self-FK, CLOB, 23ai JSON & BOOLEAN" },
  { schema = "DEV_USER", name = "CUSTOMERS", type = "TABLE", numRows = 3, comments = "Enterprise & Gold customers" },
  { schema = "DEV_USER", name = "ORDERS", type = "TABLE", numRows = 3, comments = "Customer orders with status & totals" },
  { schema = "DEV_USER", name = "ORDER_ITEMS", type = "TABLE", numRows = 3, comments = "Line items per order" },
  { schema = "DEV_USER", name = "V_ORDER_SUMMARY", type = "VIEW", numRows = nil, comments = "Aggregated order & rep summary view" },
}

local DEMO_COLUMNS = {
  EMPLOYEES = {
    { columnId = 1, name = "EMPLOYEE_ID", dataType = "NUMBER", displayType = "NUMBER(8)", nullable = false, isPk = true, table = "EMPLOYEES", schema = "DEV_USER", comments = "Primary key" },
    { columnId = 2, name = "DEPARTMENT_ID", dataType = "NUMBER", displayType = "NUMBER(6)", nullable = true, isPk = false, fkTable = "DEPARTMENTS", fkColumn = "DEPARTMENT_ID", table = "EMPLOYEES", schema = "DEV_USER", comments = "FK -> DEPARTMENTS" },
    { columnId = 3, name = "FIRST_NAME", dataType = "VARCHAR2", displayType = "VARCHAR2(50)", nullable = false, isPk = false, table = "EMPLOYEES", schema = "DEV_USER", comments = "" },
    { columnId = 4, name = "LAST_NAME", dataType = "VARCHAR2", displayType = "VARCHAR2(50)", nullable = false, isPk = false, table = "EMPLOYEES", schema = "DEV_USER", comments = "" },
    { columnId = 5, name = "JOB_TITLE", dataType = "VARCHAR2", displayType = "VARCHAR2(80)", nullable = false, isPk = false, table = "EMPLOYEES", schema = "DEV_USER", comments = "" },
    { columnId = 6, name = "SALARY", dataType = "NUMBER", displayType = "NUMBER(10,2)", nullable = false, isPk = false, table = "EMPLOYEES", schema = "DEV_USER", comments = "Annual salary USD" },
    { columnId = 7, name = "METADATA", dataType = "JSON", displayType = "JSON", nullable = true, isPk = false, table = "EMPLOYEES", schema = "DEV_USER", comments = "23ai native JSON skills payload" },
  },
  DEPARTMENTS = {
    { columnId = 1, name = "DEPARTMENT_ID", dataType = "NUMBER", displayType = "NUMBER(6)", nullable = false, isPk = true, table = "DEPARTMENTS", schema = "DEV_USER", comments = "Primary key" },
    { columnId = 2, name = "DEPARTMENT_NAME", dataType = "VARCHAR2", displayType = "VARCHAR2(80)", nullable = false, isPk = false, table = "DEPARTMENTS", schema = "DEV_USER", comments = "Department name" },
    { columnId = 3, name = "LOCATION", dataType = "VARCHAR2", displayType = "VARCHAR2(80)", nullable = true, isPk = false, table = "DEPARTMENTS", schema = "DEV_USER", comments = "Office city" },
    { columnId = 4, name = "BUDGET", dataType = "NUMBER", displayType = "NUMBER(14,2)", nullable = true, isPk = false, table = "DEPARTMENTS", schema = "DEV_USER", comments = "Annual budget USD" },
  },
  ORDERS = {
    { columnId = 1, name = "ORDER_ID", dataType = "NUMBER", displayType = "NUMBER(12)", nullable = false, isPk = true, table = "ORDERS", schema = "DEV_USER", comments = "Primary key" },
    { columnId = 2, name = "CUSTOMER_ID", dataType = "NUMBER", displayType = "NUMBER(10)", nullable = false, isPk = false, fkTable = "CUSTOMERS", fkColumn = "CUSTOMER_ID", table = "ORDERS", schema = "DEV_USER", comments = "FK -> CUSTOMERS" },
    { columnId = 3, name = "ORDER_STATUS", dataType = "VARCHAR2", displayType = "VARCHAR2(20)", nullable = true, isPk = false, table = "ORDERS", schema = "DEV_USER", comments = "PENDING/PAID/SHIPPED" },
    { columnId = 4, name = "ORDER_TOTAL", dataType = "NUMBER", displayType = "NUMBER(12,2)", nullable = false, isPk = false, table = "ORDERS", schema = "DEV_USER", comments = "Total USD" },
  },
  CUSTOMERS = {
    { columnId = 1, name = "CUSTOMER_ID", dataType = "NUMBER", displayType = "NUMBER(10)", nullable = false, isPk = true, table = "CUSTOMERS", schema = "DEV_USER", comments = "" },
    { columnId = 2, name = "COMPANY_NAME", dataType = "VARCHAR2", displayType = "VARCHAR2(120)", nullable = false, isPk = false, table = "CUSTOMERS", schema = "DEV_USER", comments = "" },
    { columnId = 3, name = "TIER", dataType = "VARCHAR2", displayType = "VARCHAR2(20)", nullable = true, isPk = false, table = "CUSTOMERS", schema = "DEV_USER", comments = "STANDARD/GOLD/ENTERPRISE" },
  },
}

local DEMO_ROWS = {
  { EMPLOYEE_ID = 100, FULL_NAME = "Ada Lovelace", DEPARTMENT_NAME = "Engineering", JOB_TITLE = "VP Engineering", SALARY = 240000, METADATA = '{"skills":["Oracle","PLSQL","Lua","Rust"],"level":"L8","remote":false}' },
  { EMPLOYEE_ID = 101, FULL_NAME = "Linus Torvalds", DEPARTMENT_NAME = "Engineering", JOB_TITLE = "Principal Engineer", SALARY = 215000, METADATA = '{"skills":["C","Linux","SQL Tuning"],"level":"L7","remote":true}' },
  { EMPLOYEE_ID = 102, FULL_NAME = "Grace Hopper", DEPARTMENT_NAME = "Data Platform", JOB_TITLE = "Staff Data Architect", SALARY = 205000, METADATA = '{"skills":["Oracle 23ai","DuckDB","SQL","Python"],"level":"L7","remote":true}' },
  { EMPLOYEE_ID = 104, FULL_NAME = "Katherine Johnson", DEPARTMENT_NAME = "Finance", JOB_TITLE = "Principal Financial Analyst", SALARY = 175000, METADATA = '{"skills":["Modeling","SQL","Risk"],"level":"L6","remote":false}' },
  { EMPLOYEE_ID = 103, FULL_NAME = "Alan Turing", DEPARTMENT_NAME = "Sales", JOB_TITLE = "Enterprise Account Lead", SALARY = 165000, METADATA = '{"skills":["Negotiation","Analytics"],"level":"L6","remote":false}' },
}

local DEMO_META = {
  { columnName = "EMPLOYEE_ID", jsonColumnName = "EMPLOYEE_ID", columnTypeName = "NUMBER" },
  { columnName = "FULL_NAME", jsonColumnName = "FULL_NAME", columnTypeName = "VARCHAR2" },
  { columnName = "DEPARTMENT_NAME", jsonColumnName = "DEPARTMENT_NAME", columnTypeName = "VARCHAR2" },
  { columnName = "JOB_TITLE", jsonColumnName = "JOB_TITLE", columnTypeName = "VARCHAR2" },
  { columnName = "SALARY", jsonColumnName = "SALARY", columnTypeName = "NUMBER" },
  { columnName = "METADATA", jsonColumnName = "METADATA", columnTypeName = "JSON" },
}

local function plugin_root()
  local src = debug.getinfo(1, "S").source
  if src:sub(1, 1) == "@" then src = src:sub(2) end
  return vim.fn.fnamemodify(src, ":h:h:h:h")
end

--- Open `examples/demo.sql` in a dedicated Snappy IDE tab with live mock session + Result Grid.
function M.open()
  cache.invalidate()

  local sess = conn_api.ConnectionSession.new({
    sessionId = "demo-session",
    connectionId = "demo-oracle23",
    connectionName = "DEMO Oracle 23ai",
    schema = "DEV_USER",
    env = "dev",
    readOnly = false,
    status = "connected",
    serverVersion = "23.6.0.24.10 (Sandbox Demo)",
    thinMode = true,
  })
  state.sessions["demo-session"] = sess

  rpc.set_mock_handler(function(method, params)
    if method == "connections/list" then
      return {
        { id = "demo-oracle23", name = "DEMO Oracle 23ai (In-Memory Sandbox)", user = "dev_user", host = "sandbox", port = 1521, service_name = "FREEPDB1", env = "dev", folder = "Demo", isConnected = true, sessionId = "demo-session" },
        { id = "local-oracle23", name = "Local Oracle 23ai Docker (Encrypted Vault)", user = "dev_user", host = "localhost", port = 1521, service_name = "FREEPDB1", env = "dev", folder = "Docker", isConnected = false },
      }
    elseif method == "catalog/tables" then
      return DEMO_TABLES
    elseif method == "catalog/objects" then
      local objs = vim.deepcopy(DEMO_TABLES)
      table.insert(objs, { schema = "DEV_USER", name = "ORDER_PKG", type = "PACKAGE", status = "VALID" })
      table.insert(objs, { schema = "DEV_USER", name = "ORDER_PKG", type = "PACKAGE BODY", status = "VALID" })
      table.insert(objs, { schema = "DEV_USER", name = "TRG_ORDERS_AUDIT", type = "TRIGGER", status = "VALID" })
      table.insert(objs, { schema = "DEV_USER", name = "BROKEN_SAMPLE_PROC", type = "PROCEDURE", status = "INVALID" })
      return objs
    elseif method == "catalog/columns" then
      return DEMO_COLUMNS[(params.table or "EMPLOYEES"):upper()] or DEMO_COLUMNS.EMPLOYEES
    elseif method == "catalog/foreign_keys" then
      return {
        { table = "EMPLOYEES", column = "DEPARTMENT_ID", refTable = "DEPARTMENTS", refColumn = "DEPARTMENT_ID", constraint = "FK_EMP_DEPT" },
        { table = "ORDERS", column = "CUSTOMER_ID", refTable = "CUSTOMERS", refColumn = "CUSTOMER_ID", constraint = "FK_ORD_CUST" },
      }
    elseif method == "catalog/constraints" then
      local tbl = (params.table or "EMPLOYEES"):upper()
      local by_tbl = {
        EMPLOYEES = {
          { name = "PK_EMPLOYEES", type = "PRIMARY KEY", typeCode = "P", columns = "EMPLOYEE_ID", status = "ENABLED" },
          { name = "FK_EMP_DEPT", type = "FOREIGN KEY", typeCode = "R", columns = "DEPARTMENT_ID", refTable = "DEPARTMENTS", refColumns = "DEPARTMENT_ID", deleteRule = "NO ACTION", status = "ENABLED" },
          { name = "FK_EMP_MGR", type = "FOREIGN KEY", typeCode = "R", columns = "MANAGER_ID", refTable = "EMPLOYEES", refColumns = "EMPLOYEE_ID", deleteRule = "NO ACTION", status = "ENABLED" },
          { name = "UK_EMP_EMAIL", type = "UNIQUE", typeCode = "U", columns = "EMAIL", status = "ENABLED" },
          { name = "CHK_EMP_SALARY", type = "CHECK", typeCode = "C", columns = "SALARY", condition = "SALARY > 0", status = "ENABLED" },
        },
        DEPARTMENTS = {
          { name = "PK_DEPARTMENTS", type = "PRIMARY KEY", typeCode = "P", columns = "DEPARTMENT_ID", status = "ENABLED" },
          { name = "UK_DEPT_NAME", type = "UNIQUE", typeCode = "U", columns = "DEPARTMENT_NAME", status = "ENABLED" },
        },
        ORDERS = {
          { name = "PK_ORDERS", type = "PRIMARY KEY", typeCode = "P", columns = "ORDER_ID", status = "ENABLED" },
          { name = "FK_ORD_CUST", type = "FOREIGN KEY", typeCode = "R", columns = "CUSTOMER_ID", refTable = "CUSTOMERS", refColumns = "CUSTOMER_ID", deleteRule = "NO ACTION", status = "ENABLED" },
          { name = "CHK_ORD_STATUS", type = "CHECK", typeCode = "C", columns = "ORDER_STATUS", condition = "ORDER_STATUS IN ('PENDING','PAID','SHIPPED','CANCELLED')", status = "ENABLED" },
        },
        CUSTOMERS = {
          { name = "PK_CUSTOMERS", type = "PRIMARY KEY", typeCode = "P", columns = "CUSTOMER_ID", status = "ENABLED" },
          { name = "CHK_CUST_TIER", type = "CHECK", typeCode = "C", columns = "TIER", condition = "TIER IN ('STANDARD','GOLD','ENTERPRISE')", status = "ENABLED" },
        },
      }
      return by_tbl[tbl] or by_tbl.EMPLOYEES
    elseif method == "catalog/indexes" then
      local tbl = (params.table or "EMPLOYEES"):upper()
      local by_tbl = {
        EMPLOYEES = {
          { name = "PK_EMPLOYEES", type = "NORMAL", uniqueness = "UNIQUE", columns = "EMPLOYEE_ID", status = "VALID" },
          { name = "UK_EMP_EMAIL", type = "NORMAL", uniqueness = "UNIQUE", columns = "EMAIL", status = "VALID" },
          { name = "IDX_EMPLOYEES_DEPT", type = "NORMAL", uniqueness = "NONUNIQUE", columns = "DEPARTMENT_ID", status = "VALID" },
          { name = "IDX_EMPLOYEES_MGR", type = "NORMAL", uniqueness = "NONUNIQUE", columns = "MANAGER_ID", status = "VALID" },
        },
        ORDERS = {
          { name = "PK_ORDERS", type = "NORMAL", uniqueness = "UNIQUE", columns = "ORDER_ID", status = "VALID" },
          { name = "IDX_ORDERS_CUSTOMER", type = "NORMAL", uniqueness = "NONUNIQUE", columns = "CUSTOMER_ID", status = "VALID" },
          { name = "IDX_ORDERS_STATUS", type = "NORMAL", uniqueness = "NONUNIQUE", columns = "ORDER_STATUS", status = "VALID" },
        },
      }
      return by_tbl[tbl] or { { name = "PK_" .. tbl, type = "NORMAL", uniqueness = "UNIQUE", columns = tbl .. "_ID", status = "VALID" } }
    elseif method == "catalog/ddl" then
      return { ddl = "" } -- lets inspector synthesize full reverse-engineered CREATE TABLE + constraints + comments!
    elseif method == "catalog/invalid_objects" then
      return { { schema = "DEV_USER", name = "BROKEN_SAMPLE_PROC", type = "PROCEDURE", status = "INVALID" } }
    elseif method == "catalog/source" then
      return {
        source = "CREATE OR REPLACE PROCEDURE broken_sample_proc IS\n    v_val NUMBER;\nBEGIN\n    SELECT nonexistent_column INTO v_val FROM departments WHERE ROWNUM = 1;\n    DBMS_OUTPUT.PUT_LINE(v_val);\nEND broken_sample_proc;",
        diagnostics = { { line = 4, column = 12, severity = "ERROR", message = "PL/SQL: ORA-00904: \"NONEXISTENT_COLUMN\": invalid identifier" } },
      }
    elseif method == "catalog/erd" then
      return {
        schema = "DEV_USER",
        mermaid = table.concat({
          "erDiagram",
          "    DEPARTMENTS ||--o{ EMPLOYEES : \"DEPARTMENT_ID\"",
          "    CUSTOMERS ||--o{ ORDERS : \"CUSTOMER_ID\"",
          "    ORDERS ||--o{ ORDER_ITEMS : \"ORDER_ID\"",
        }, "\n"),
      }
    elseif method == "sql/prepare" then
      local sql = params.sql or ""
      local binds = {}
      if sql:find(":min_total") then
        table.insert(binds, { name = "min_total", value = "5000", dataType = "NUMBER", mode = "IN" })
      end
      local tables = {}
      if sql:lower():find("employees") then table.insert(tables, { schema = "DEV_USER", table = "EMPLOYEES", alias = "e" }) end
      if sql:lower():find("departments") then table.insert(tables, { schema = "DEV_USER", table = "DEPARTMENTS", alias = "d" }) end
      if sql:lower():find("orders") then table.insert(tables, { schema = "DEV_USER", table = "ORDERS", alias = "o" }) end
      if sql:lower():find("customers") then table.insert(tables, { schema = "DEV_USER", table = "CUSTOMERS", alias = "c" }) end
      return {
        statementType = "query",
        statementText = sql,
        statementSqlId = "d28vksja0hafz",
        statementRange = { start = { line = 17, character = 0 }, ["end"] = { line = 27, character = 23 } },
        binds = binds,
        substitutions = {},
        tables = tables,
      }
    elseif method == "query/execute" then
      local sql_low = (params.sql or ""):lower()
      -- Return distinct realistic results depending on which `;`-terminated statement was executed!
      if sql_low:find("order_pkg") or sql_low:find("dbms_output") then
        return {
          statementId = 1,
          statementType = "plsql",
          elapsedMs = 3,
          response = {
            "PL/SQL procedure successfully completed (3 ms)",
            "Customer #1 total = $12,500.00",
          },
        }
      elseif sql_low:find("json_value") then
        return {
          statementId = 1,
          statementType = "query",
          statementSqlId = "7json23ai9k1m",
          elapsedMs = 2,
          resultSet = {
            metadata = {
              { columnName = "EMPLOYEE_ID", jsonColumnName = "EMPLOYEE_ID", columnTypeName = "NUMBER" },
              { columnName = "FIRST_NAME", jsonColumnName = "FIRST_NAME", columnTypeName = "VARCHAR2" },
              { columnName = "ENG_LEVEL", jsonColumnName = "ENG_LEVEL", columnTypeName = "VARCHAR2" },
              { columnName = "IS_REMOTE", jsonColumnName = "IS_REMOTE", columnTypeName = "VARCHAR2" },
            },
            items = {
              { EMPLOYEE_ID = 100, FIRST_NAME = "Ada", ENG_LEVEL = "L8", IS_REMOTE = "false" },
              { EMPLOYEE_ID = 101, FIRST_NAME = "Linus", ENG_LEVEL = "L7", IS_REMOTE = "true" },
              { EMPLOYEE_ID = 102, FIRST_NAME = "Grace", ENG_LEVEL = "L7", IS_REMOTE = "true" },
            },
            hasMore = false, offset = 0, limit = 100, count = 3,
          },
        }
      elseif sql_low:find("group by") then
        return {
          statementId = 1,
          statementType = "query",
          statementSqlId = "5deptagg8x2p4",
          elapsedMs = 3,
          resultSet = {
            metadata = {
              { columnName = "DEPARTMENT_NAME", jsonColumnName = "DEPARTMENT_NAME", columnTypeName = "VARCHAR2" },
              { columnName = "HEADCOUNT", jsonColumnName = "HEADCOUNT", columnTypeName = "NUMBER" },
              { columnName = "AVG_SALARY", jsonColumnName = "AVG_SALARY", columnTypeName = "NUMBER" },
            },
            items = {
              { DEPARTMENT_NAME = "Engineering", HEADCOUNT = 2, AVG_SALARY = 227500 },
              { DEPARTMENT_NAME = "Data Platform", HEADCOUNT = 1, AVG_SALARY = 205000 },
              { DEPARTMENT_NAME = "Finance", HEADCOUNT = 1, AVG_SALARY = 175000 },
              { DEPARTMENT_NAME = "Sales", HEADCOUNT = 1, AVG_SALARY = 165000 },
            },
            hasMore = false, offset = 0, limit = 100, count = 4,
          },
        }
      elseif sql_low:find("from%s+[%w_%.]*departments") and not sql_low:find("join") then
        return {
          statementId = 1,
          statementType = "query",
          statementSqlId = "3dept4table9a",
          elapsedMs = 2,
          resultSet = {
            metadata = {
              { columnName = "DEPARTMENT_ID", jsonColumnName = "DEPARTMENT_ID", columnTypeName = "NUMBER" },
              { columnName = "DEPARTMENT_NAME", jsonColumnName = "DEPARTMENT_NAME", columnTypeName = "VARCHAR2" },
              { columnName = "LOCATION", jsonColumnName = "LOCATION", columnTypeName = "VARCHAR2" },
              { columnName = "BUDGET", jsonColumnName = "BUDGET", columnTypeName = "NUMBER" },
            },
            items = {
              { DEPARTMENT_ID = 10, DEPARTMENT_NAME = "Engineering", LOCATION = "San Francisco", BUDGET = 2500000 },
              { DEPARTMENT_ID = 20, DEPARTMENT_NAME = "Data Platform", LOCATION = "New York", BUDGET = 1800000 },
              { DEPARTMENT_ID = 30, DEPARTMENT_NAME = "Sales", LOCATION = "Austin", BUDGET = 1200000 },
              { DEPARTMENT_ID = 40, DEPARTMENT_NAME = "Finance", LOCATION = "Chicago", BUDGET = 950000 },
            },
            hasMore = false, offset = 0, limit = 100, count = 4,
          },
        }
      elseif sql_low:find("from%s+[%w_%.]*customers") and not sql_low:find("join") then
        return {
          statementId = 1,
          statementType = "query",
          statementSqlId = "4cust7table2b",
          elapsedMs = 2,
          resultSet = {
            metadata = {
              { columnName = "CUSTOMER_ID", jsonColumnName = "CUSTOMER_ID", columnTypeName = "NUMBER" },
              { columnName = "COMPANY_NAME", jsonColumnName = "COMPANY_NAME", columnTypeName = "VARCHAR2" },
              { columnName = "TIER", jsonColumnName = "TIER", columnTypeName = "VARCHAR2" },
              { columnName = "COUNTRY", jsonColumnName = "COUNTRY", columnTypeName = "VARCHAR2" },
            },
            items = {
              { CUSTOMER_ID = 1, COMPANY_NAME = "Orbital Dynamics", TIER = "ENTERPRISE", COUNTRY = "US" },
              { CUSTOMER_ID = 2, COMPANY_NAME = "Nordic Analytics AB", TIER = "GOLD", COUNTRY = "SE" },
              { CUSTOMER_ID = 3, COMPANY_NAME = "Himalaya Cloud Labs", TIER = "ENTERPRISE", COUNTRY = "NP" },
            },
            hasMore = false, offset = 0, limit = 100, count = 3,
          },
        }
      elseif sql_low:find("orders") then
        local min_t = 0
        for _, b in ipairs(params.binds or {}) do
          if b.name == "min_total" then min_t = tonumber(b.value) or 0 end
        end
        local all_orders = {
          { ORDER_ID = 1003, COMPANY_NAME = "Himalaya Cloud Labs", TIER = "ENTERPRISE", ORDER_STATUS = "PENDING", ORDER_TOTAL = 29999.99 },
          { ORDER_ID = 1001, COMPANY_NAME = "Orbital Dynamics", TIER = "ENTERPRISE", ORDER_STATUS = "PAID", ORDER_TOTAL = 12500.00 },
          { ORDER_ID = 1002, COMPANY_NAME = "Nordic Analytics AB", TIER = "GOLD", ORDER_STATUS = "SHIPPED", ORDER_TOTAL = 4800.50 },
        }
        local filtered = vim.tbl_filter(function(r) return r.ORDER_TOTAL >= min_t end, all_orders)
        return {
          statementId = 1,
          statementType = "query",
          statementSqlId = "9ord5bind3m7q",
          elapsedMs = 3,
          resultSet = {
            metadata = {
              { columnName = "ORDER_ID", jsonColumnName = "ORDER_ID", columnTypeName = "NUMBER" },
              { columnName = "COMPANY_NAME", jsonColumnName = "COMPANY_NAME", columnTypeName = "VARCHAR2" },
              { columnName = "TIER", jsonColumnName = "TIER", columnTypeName = "VARCHAR2" },
              { columnName = "ORDER_STATUS", jsonColumnName = "ORDER_STATUS", columnTypeName = "VARCHAR2" },
              { columnName = "ORDER_TOTAL", jsonColumnName = "ORDER_TOTAL", columnTypeName = "NUMBER" },
            },
            items = filtered,
            hasMore = false, offset = 0, limit = 100, count = #filtered,
          },
        }
      end
      return {
        statementId = 1,
        statementType = "query",
        statementSqlId = "d28vksja0hafz",
        elapsedMs = 4,
        response = { "DEMO sandbox query executed (4 ms) — run `:SuperSqlReload` for live Oracle daemon" },
        resultSet = {
          metadata = DEMO_META,
          items = DEMO_ROWS,
          hasMore = false,
          offset = 0,
          limit = 100,
          count = #DEMO_ROWS,
        },
      }
    elseif method == "tuning/explain" then
      return {
        sqlId = "d28vksja0hafz",
        lines = {
          "Plan hash value: 3829104412",
          "",
          "------------------------------------------------------------------------------------",
          "| Id  | Operation                    | Name               | Rows  | Bytes | Cost   |",
          "------------------------------------------------------------------------------------",
          "|   0 | SELECT STATEMENT             |                    |     5 |   640 |      6 |",
          "|   1 |  SORT ORDER BY               |                    |     5 |   640 |      6 |",
          "|*  2 |   HASH JOIN                  |                    |     5 |   640 |      5 |",
          "|   3 |    TABLE ACCESS FULL         | DEPARTMENTS        |     4 |    88 |      2 |",
          "|   4 |    TABLE ACCESS FULL         | EMPLOYEES          |     5 |   530 |      3 |",
          "------------------------------------------------------------------------------------",
        },
      }
    end
    return {}
  end)

  -- Reset active grid/tree references so the new demo tab gets all 3 panes cleanly
  state.active_grid = nil
  vim.cmd("tabnew " .. vim.fn.fnameescape(plugin_root() .. "/examples/demo.sql"))
  local ws_buf = vim.api.nvim_get_current_buf()
  local ws_win = vim.api.nvim_get_current_win()
  vim.bo[ws_buf].filetype = "sql"

  local ws = ws_api.Worksheet.new(ws_buf)
  ws:attach(sess)
  intellisense.attach_buffer(ws_buf)
  gutter.attach(ws_buf)
  vim.wo[ws_win].winbar = " %#Title#󰆼 [DEMO] Oracle 23ai@DEV_USER%* │ ▶ Click/<C-CR>/<leader>or Run │ <leader>ot Tables │ <leader>ok Cols │ <leader>om Menu"

  -- Open async left Explorer + bottom Virtual Data Grid immediately!
  tree.open_sidebar(ws_win)
  vim.api.nvim_set_current_win(ws_win)
  vim.api.nvim_win_set_cursor(ws_win, { 19, 0 })

  local rs = conn_api.ResultSet.new({ sql = "demo" }, {
    metadata = DEMO_META,
    items = DEMO_ROWS,
    hasMore = false,
    offset = 0,
    limit = 100,
    count = #DEMO_ROWS,
  })
  grid.show(rs, {
    title = "EMPLOYEES",
    elapsed_ms = 4,
    sql_id = "d28vksja0hafz",
    messages = { "Click ▶ on any query (or <C-CR>/<leader>or) to open more closable result tabs below! Press x or click × to close a tab." },
  })
  vim.api.nvim_set_current_win(ws_win)
end

--- Open `examples/demo.sqlnb` with the demo Oracle session attached & run all cells inline!
function M.open_notebook(nb_path)
  if not state.sessions["demo-session"] then
    M.open()
  end
  local sess = state.sessions["demo-session"]
  vim.cmd("tabnew " .. vim.fn.fnameescape(nb_path))
  local nb_buf = vim.api.nvim_get_current_buf()
  local ws = ws_api.Worksheet.new(nb_buf)
  ws:attach(sess)
  require("super_sql.core.notebook").attach_buffer(nb_buf)
  vim.wo[vim.api.nvim_get_current_win()].winbar =
    " %#Title#󰠮 [SQL Notebook .sqlnb] DEMO Oracle 23ai@DEV_USER%* │ ▶ Click/<C-CR>/<leader>or Run Cell │ <leader>oz Fold Result │ <leader>oa Telescope DB"
end

return M
