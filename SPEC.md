# super-sql.nvim
### The Oracle SQL Developer & PL/SQL IDE for Neovim

> **Vision**: Bring the complete power of **Oracle SQL Developer Extension for VS Code** ([`oracle/sql-developer-vscode`](https://github.com/oracle/sql-developer-vscode), v25.x–26.x) natively into Neovim—built directly on top of Oracle's official extension API & domain model (`@oracle/sql-developer-api` v25.2.0), powered by a fast **Dual-Engine Daemon** (`python-oracledb` Thin Mode + optional `sqlcl` Script Runner), designed from day one around purpose-built Neovim workflows (**`neo-tree.nvim` native source**, **`telescope.nvim` / `snacks.picker` fuzzy pickers** for databases, tables, and columns, and **on-demand / hybrid schema IntelliSense**), and seamlessly integrated with the `super-*.nvim` ecosystem (`super-datatables.nvim`, `super-json.nvim`, `super-harness.nvim`).

---

## 1. Executive Summary & Problem Space

### 1.1 Why Oracle Development in Neovim Needs `super-sql.nvim`
Generic multi-database Neovim plugins (`vim-dadbod`, `vim-dadbod-ui`, `dbee.nvim`) work well for lightweight Postgres/SQLite queries, but real-world Oracle Database engineering breaks down under generic CLI wrappers:

1. **JVM Startup Tax & Stateless CLIs**: Spawning `sqlcl` or `sqlplus` per query adds 1.5–4 seconds of JVM boot overhead on every run and **destroys session state**—losing uncommitted transactions, Global Temporary Tables (`GTT`), `DBMS_OUTPUT`, session NLS settings, package variables, `SYS_CONTEXT`, and `ALTER SESSION` state.
2. **Missing Oracle SQL & PL/SQL Semantics**:
   - Distinction between **Run Statement** (single DQL/DML/DDL/PLSQL block at cursor) vs. **Run Script** (multi-statement with `/`, `@script.sql`, `@@`, `DEFINE`, `ACCEPT`, `SET`, `SPOOL`, `PROMPT`).
   - All **29 Oracle bind data types** (`REFCURSOR`, `SYS_REFCURSOR`, `CLOB`, `BLOB`, `TIMESTAMP_WITH_TIME_ZONE`, `INTERVAL_DAY_TO_SECOND`, `ROWID`, `JSON`, `XML`, etc.) and `IN` / `OUT` / `INOUT` / `RETURNING` modes.
   - Substitution variables (`&var`, `&&var`, `DEFINE`, `ACCEPT` with hidden echo).
   - Structured `ORA-xxxxx` errors with **line/column offsets**, **`cause`**, and **`action`**, plus `ALL_ERRORS`/`USER_ERRORS` compiler diagnostics for PL/SQL packages, views, and triggers.
3. **Enterprise Connectivity Complexity**: `tnsnames.ora` (`$TNS_ADMIN`), Oracle Cloud Autonomous Database mTLS Wallets (`Wallet.zip`), Kerberos, Microsoft Entra ID / OCI IAM, proxy authentication (`app_user[target_schema]`), and `SYSDBA`/`SYSOPER` privileges.
4. **Heavy IDE Context Switching**: Engineers keep Oracle SQL Developer Desktop (JavaFX) or VS Code (`Oracle.sql-developer`, backed by a closed-source `dbtools-server`) open solely for schema browsing, Explain Plans, PL/SQL editing, and transactional data edits.

### 1.2 Built Directly On Top of `oracle/sql-developer-vscode`
Oracle's public repository [`oracle/sql-developer-vscode`](https://github.com/oracle/sql-developer-vscode) publishes `@oracle/sql-developer-api` (`v25.2.0`, `extension-api/dist/index.d.ts`), defining the canonical contract of Oracle SQL Developer for VS Code (`Oracle.sql-developer`, v25.x–26.x).

`super-sql.nvim` adopts this exact domain model as its **foundation**, and then builds Neovim-native capabilities on top:
- **1:1 Domain & API Parity**: Every core interface (`Connections`, `Connection`, `ConnectionSession`, `Worksheets`, `Worksheet`, `ResultSet`, `SqlPrepareResponse`, `SqlScriptResponse`, `SqlStatementResponse`, `SqlScriptError`, `BindVariable`, `Substitution`, `WorksheetCommand`) maps cleanly to Lua APIs (`require("super_sql").api`) and Neovim `User` autocmds.
- **Shared `~/.DBTools/connections.json` Interop**: Connections created in Oracle SQL Developer for VS Code or Oracle SQLcl are discovered and usable immediately in Neovim.
- **Neovim-Native Superpowers**: Sub-50ms persistent `python-oracledb` Thin Mode sessions (zero Oracle Instant Client required), a native **`neo-tree.nvim` database/schema/column source**, purpose-built **`telescope.nvim` fuzzy pickers** (for databases, tables, multi-select columns, FK joins, and history with live DDL/schema previews), **on-demand / hybrid IntelliSense** that stays quiet until requested, `supersql://` virtual PL/SQL buffers with `:w` compile-to-DB diagnostics, `:diffsplit` Explain Plan & DB-vs-Git DDL diffs, `nvim-dap` JDWP PL/SQL debugging, PROD safety guardrails, and native bridges to **`super-datatables.nvim`**, **`super-json.nvim`**, and **`super-harness.nvim`**.

---

## 2. Comparative Feature Matrix

| Capability | `vim-dadbod` + `sqlcl` | `Oracle.sql-developer` (VS Code) | **`super-sql.nvim` (This Spec)** |
| :--- | :--- | :--- | :--- |
| **Session Persistence** | Stateless CLI per query (loses txns, GTTs, package state) | Persistent via bundled Java `dbtools-server` | **Persistent per-worksheet or shared sessions** via lightweight `python-oracledb` daemon + optional persistent `sqlcl` |
| **Startup & Query Latency** | ~2–4s per query (JVM boot) | Heavy extension host + JVM (~1 GB RAM) | **< 50ms warm latency**, ~30–50 MB RAM, **zero Instant Client required** (Thin Mode) |
| **Connection Types** | Basic URL string | Basic, TNS, Cloud Wallet, Kerberos, Entra ID, OS/Proxy, Folders | **Full parity** + SSH tunnels + `~/.DBTools/connections.json` interop + **PROD Safety Shield** |
| **SQL Prepare / Binds / Substitutions** | None | `prepareSql()` (range, `SQL_ID`, 29 bind types, `&`/`&&`/`ACCEPT`) | **Full parity** + interactive Vim bind/substitution modal with session value memory |
| **Script Runner (`@`, `SPOOL`, `SET`)** | Raw text dump | Bundled SQLcl Script Runner | **Dual-Engine**: Fast Python runner + **SQLcl Engine** for 100% SQL*Plus/SQLcl/Liquibase fidelity |
| **Result Data Grid** | Plain text buffer | Webview Data Grid (pagination, `WHERE` filter, export, edit) | **Standalone Virtual Grid + `super-datatables.nvim` bridge** (Rainbow cols, Heatmaps, AutoFilter, `SUMMARIZE`) + **staged transactional cell editing with SQL diff preview** |
| **PL/SQL Dev & Debugging** | Manual scripts | Virtual object editor, Compile for Debug, JDWP Debugger | **`supersql://` virtual buffers** (`:w` compiles + `vim.diagnostic`), `:diffsplit` local vs DB, **`nvim-dap` JDWP debugger** |
| **Performance Tuning** | Manual `EXPLAIN PLAN` | Explain Plan, AutoTrace, Real-Time SQL Monitor | **Collapsible Explain Plan Tree, AutoTrace (A-Rows vs E-Rows), Real-Time SQL Monitor, & `:diffsplit` Plan Diff** |
| **Navigation & Selection** | Basic drawer (`vim-dadbod-ui`) | Mouse-heavy VS Code Tree View | **Native `neo-tree.nvim` source (`:Neotree super_sql`) + `telescope.nvim` fuzzy pickers** (Database, Table, Multi-Select Column, FK Join, History with live DDL/column preview) |
| **IntelliSense / LSP** | Basic table/col completion | Bundled `dbtools` LSP (always-on) | **Configurable `hybrid` / `on_demand` / `auto` Schema LSP + `blink.cmp`/`nvim-cmp`** (zero noise until requested, alias & FK-join aware, `gd` to DDL, hover types/comments, inline `ORA-xxxxx` cause/action) |
| **AI / MCP Integration** | None | SQLcl MCP Server | **SQLcl MCP bridge + `supersql-mcp` + one-key `super-harness.nvim` context injection** |
| **Extensibility API** | Vimscript globals | `@oracle/sql-developer-api` (`Connections`, `Worksheets`) | **1:1 Lua API mirror** (`require("super_sql").api`) + Neovim `User` autocmds |

---

## 3. Baseline Domain Model (Derived from `oracle/sql-developer-vscode`)

Derived directly from `@oracle/sql-developer-api` (`v25.2.0`, `extension-api/dist/index.d.ts`), `super-sql.nvim` implements the following canonical types in `lua/super_sql/api/types.lua`:

### 3.1 Core Types & Enums

```lua
---@alias SuperSqlBindDataType
---| "CHAR" | "NCHAR" | "NVARCHAR2" | "DATE" | "VARCHAR2" | "NUMBER" | "FLOAT"
---| "LONG" | "BINARY_FLOAT" | "BINARY_DOUBLE" | "TIMESTAMP"
---| "TIMESTAMP_WITH_TIME_ZONE" | "TIMESTAMP_WITH_LOCAL_TIME_ZONE"
---| "INTERVAL_YEAR_TO_MONTH" | "INTERVALYM" | "INTERVAL_DAY_TO_SECOND" | "INTERVALDS"
---| "RAW" | "REFCURSOR" | "SYS_REFCURSOR" | "LONG_RAW" | "ROWID" | "UROWID"
---| "CLOB" | "NCLOB" | "BLOB" | "BFILE" | "JSON" | "XML"

---@alias SuperSqlBindMode "IN" | "OUT" | "INOUT" | "UNKNOWN" | "RETURNING"

---@class SuperSqlBindVariable
---@field name string
---@field value string|number|boolean|nil
---@field dataType SuperSqlBindDataType
---@field mode? SuperSqlBindMode

---@alias SuperSqlStatementType
---| "query" | "other" | "ignore" | "plsql" | "sqlplus" | "dml"
---| "transaction-control" | "session-control" | "system-control" | "ddl" | "jdbc"

---@alias SuperSqlSubstitutionKind "PROMPT_ALWAYS" | "PROMPT_FIRST" | "ACCEPT" | "DEFINED"
---@alias SuperSqlEchoMode "NORMAL" | "HIDDEN"

---@class SuperSqlSubstitution
---@field name string
---@field kind SuperSqlSubstitutionKind
---@field range? { start: { line: integer, character: integer }, ["end"]: { line: integer, character: integer } }
---@field dataType? string
---@field format? string
---@field defaultValue? string
---@field prompt? string
---@field echoMode? SuperSqlEchoMode
---@field value? string -- populated when kind == "DEFINED"

---@class SuperSqlPrepareResponse
---@field statementType? SuperSqlStatementType
---@field statementText? string
---@field statementSqlId? string -- Oracle 13-char SQL_ID (MD5-based hash of normalized SQL)
---@field statementRange? { start: { line: integer, character: integer }, ["end"]: { line: integer, character: integer } }
---@field substitutions? SuperSqlSubstitution[]
---@field binds? SuperSqlBindVariable[]

---@class SuperSqlResultSetMetadata
---@field columnName string
---@field jsonColumnName string -- disambiguated name for duplicate columns
---@field columnTypeName string
---@field precision? integer
---@field scale? integer
---@field isNullable? boolean

---@class SuperSqlResultSet
---@field metadata SuperSqlResultSetMetadata[]
---@field items table<string, any>[]
---@field hasMore boolean
---@field offset integer
---@field limit integer
---@field count integer

---@class SuperSqlScriptError
---@field errorCode string -- e.g. "ORA-00942"
---@field message string
---@field cause? string    -- root cause (oerr / Oracle catalog enrichment)
---@field action? string   -- remediation guidance
---@field line? integer    -- 1-based line inside statement
---@field column? integer  -- 1-based column inside statement

---@class SuperSqlStatementResponse
---@field statementId integer
---@field statementType SuperSqlStatementType
---@field statementPos? { startLine: integer, endLine: integer }
---@field statementText string
---@field statementSqlId? string
---@field resultSet? SuperSqlResultSet
---@field response? string[]            -- DBMS_OUTPUT + script feedback lines
---@field binds? SuperSqlBindVariable[] -- includes OUT / RETURNING bind values
---@field error? SuperSqlScriptError
---@field result? integer               -- rows affected for DML
---@field elapsedMs? integer            -- execution duration (super-sql extension)

---@class SuperSqlScriptResponse
---@field env? { defaultTimeZone?: string }
---@field items SuperSqlStatementResponse[]
---@field hasMore? boolean
```

### 3.2 Public Extensibility API (`require("super_sql").api`)

Mirrors `Api`, `Connections`, `Connection`, `ConnectionSession`, `ResultSet`, `Worksheets`, `Worksheet`, and `WorksheetCommand` from `@oracle/sql-developer-api`:

| Oracle VS Code Interface | `super-sql.nvim` Lua Equivalent | Events (`User` Autocmds) |
| :--- | :--- | :--- |
| `api.connections().list()` | `api.connections():list()` | — |
| `connections.onDidChangeConnectionStatus` | `SuperSqlConnectionStatus` (`added`, `removed`, `updated`, `opened`, `closed`, `renamed`, `reconnected`, `cloned`) | `vim.api.nvim_exec_autocmds("User", { pattern = "SuperSqlConnectionStatus", data = ... })` |
| `Connection.{connect,disconnect,reconnect}()` | Async coroutine/callback methods returning `ConnectionSession` | Fires `opened` / `closed` / `reconnected` |
| `ConnectionSession.executeQuery(query, opts)` | Returns streaming `ResultSet` (`query()`, `rows()`, `metadata()`, `has_next()`, `next()`, `close()`) | — |
| `ConnectionSession.execute(script, opts)` | Supports `responseFormat = "json" \| "text" \| "binary"` + `pageSize` + `engine = "auto" \| "oracledb" \| "sqlcl"` | — |
| `ConnectionSession.prepareSql(sql, pos?)` | Extracts enclosing statement, `statementType`, `statementSqlId`, `statementRange`, `binds`, `substitutions` | — |
| `api.worksheets().{activeWorksheet, visibleWorksheets}` | Tracks attached Neovim buffers (`bufnr`, `winid`, `session`, `attach(conn_id?)`, `detach()`) | `SuperSqlActiveWorksheetChanged`, `SuperSqlWorksheetOpened`, `SuperSqlWorksheetClosed` |
| `worksheets.{onWillExecuteCommand, onDidExecuteCommand}` | Wraps `"runStatement" \| "runScript" \| "attach" \| "detach" \| "explainPlan" \| "autotrace" \| "compile"` | `SuperSqlWillExecuteCommand`, `SuperSqlDidExecuteCommand` |
| `worksheets.registerCommand(id, cb)` | Registers custom worksheet command into `:SuperSql`, command palette, and winbar | — |

---

## 4. High-Level Architecture (Dual-Engine Daemon)

```text
+--------------------------------------------------------------------------------------------------+
|                                         NEOVIM (LuaJIT)                                          |
|                                                                                                  |
|  +-----------------------+   +-------------------------+   +----------------------------------+  |
|  | Command & Key Router  |   | UI & Ecosystem Bridges  |   | Editor Intelligence              |  |
|  | :SuperSql ...         |   | - Neo-tree Native Source|   | - On-Demand / Hybrid Schema LSP  |  |
|  | Worksheet Manager     |   | - Telescope DB/Tbl/Col  |   |   (blink.cmp / nvim-cmp / FK)    |  |
|  | Public API & Autocmds |   | - Virtual Data Grid     |   | - ORA-xxxxx / USER_ERRORS Diags  |  |
|  +-----------+-----------+   |   (+ super-datatables)  |   | - supersql:// Virtual DDL Bufs   |  |
|              |               | - Script Output / DBMS  |   | - SQL Notebooks (.sqlnb / .md)   |  |
|              |               | - LOB/JSON (+super-json)|   | - nvim-dap PL/SQL JDWP Adapter   |  |
|              |               | - Explain/Monitor View  |   | - super-harness.nvim Bridge      |  |
|              |               +------------+------------+   +----------------+-----------------+  |
|              +----------------------------+---------------------------------+                    |
|                                           v                                                      |
|  +--------------------------------------------------------------------------------------------+  |
|  |                     RPC Client & Session Multiplexer (vim.uv stdio)                        |  |
|  |   JSON-RPC 2.0 over Content-Length framed pipes  |  Cancel tokens  |  Cursor streaming     |  |
|  +----------------------------------------+---------------------------------------------------+  |
+-------------------------------------------|------------------------------------------------------+
                                            |
                        +-------------------+-------------------+
                        |                                       |
                        v                                       v
+--------------------------------------------+  +------------------------------------------------+
| PRIMARY ENGINE: supersql-daemon (Python 3) |  | SECONDARY ENGINE: SQLcl Bridge (Optional)      |
| - python-oracledb (Thin Mode default;      |  | - Persistent `sql /nolog` PTY/worker           |
|   optional Thick Mode w/ Instant Client)   |  | - Full SQL*Plus / SQLcl scripting:             |
| - Persistent Session Pool & Txn Tracking   |  |   @, @@, SET, SPOOL, LOAD, DDL, INFO,          |
| - Server-Side Paginated Cursors            |  |   LIQUIBASE, FORMAT, APEX, CTAS                |
| - SQL Lexer/Parser (`prepareSql` + SQL_ID) |  | - Shared `~/.DBTools/connections.json`         |
| - Oracle Data Dictionary & Catalog Cache   |  | - Native SQLcl MCP Server (`sql -mcp`)         |
| - ORA-xxxxx Cause/Action Enrichment        |  +-----------------------+------------------------+
| - EXPLAIN PLAN / DBMS_XPLAN / AutoTrace    |                          |
| - Optional `supersql-mcp` Server           |                          |
+----------------------+---------------------+                          |
                       |                                                |
                       +------------------------+-----------------------+
                                                v
                    +-------------------------------------------------------+
                    |       Oracle Database (12c / 19c / 21c / 23ai)        |
                    |  Basic / TNS / Cloud Wallet / Kerberos / Entra / SSL  |
                    +-------------------------------------------------------+
```

### 4.1 Why Dual-Engine?
- **Primary Engine (`python-oracledb` Thin Mode)** handles **95% of interactive work** with sub-50ms warm latency and zero Oracle Instant Client / JVM dependencies: DQL queries, server-side paginated cursors, all 29 bind variable types (`OUT`, `REFCURSOR`, `CLOB`/`BLOB`, `JSON`, `XML`), transactional DML, schema tree browsing, LSP completion metadata, Explain Plan / AutoTrace, PL/SQL compile & error fetching, and safe cell editing.
- **Secondary Engine (`sqlcl`)** activates transparently when `engine = "auto"` detects SQL*Plus/SQLcl directives (`@`, `@@`, `SPOOL`, `SET`, `LOAD`, `LIQUIBASE`, `INFO`, `DDL`, `APEX`, `CTAS`) or when explicitly invoked via `:SuperSql run-sqlcl`—guaranteeing **100% SQLcl / SQL Developer script parity**.
- **Zero-Config Bootstrap**: On first run (or `:SuperSql bootstrap`), `super-sql.nvim` creates an isolated Python virtualenv at `vim.fn.stdpath("data") .. "/super-sql/venv"` (using `uv` if available, else `python3 -m venv`) and installs `oracledb`, with full diagnostics in `:checkhealth super_sql`.

### 4.2 Query Execution & Cancellation Lifecycle

```mermaid
sequenceDiagram
    participant User as Neovim Worksheet
    participant Lua as super-sql.nvim (Lua)
    participant Daemon as supersql-daemon (Python)
    participant DB as Oracle Database

    User->>Lua: Run Statement (<leader>Qr)
    Lua->>Daemon: rpc: sql/prepare { sql, position }
    Daemon-->>Lua: SuperSqlPrepareResponse (type, range, sql_id, binds, substs)
    opt Binds or Substitutions Present
        Lua->>User: Open Bind/Substitution Float Modal
        User-->>Lua: Confirm Values (type-checked)
    end
    opt PROD Guard Active & Statement is DML/DDL
        Lua->>User: PROD Safety Confirmation Modal
        User-->>Lua: Confirm Execution
    end
    Lua->>User: Fire User:SuperSqlWillExecuteCommand + flash statement range
    Lua->>Daemon: rpc: query/execute { session_id, sql, binds, page_size, req_id }
    Daemon->>DB: cursor.execute() + fetchmany(page_size)
    alt User Presses <leader>Qx (Cancel)
        User->>Lua: Cancel Request
        Lua->>Daemon: rpc: query/cancel { session_id, req_id }
        Daemon->>DB: connection.cancel() (OOB Break)
        DB-->>Daemon: ORA-01013: user requested cancel
    end
    DB-->>Daemon: Rows + Metadata + DBMS_OUTPUT + Txn Status
    Daemon-->>Lua: ResultSetHandle (cursor_id, rows, metadata, has_more, elapsed_ms)
    Lua->>User: Render Result Grid (+ optional super-datatables) & fire SuperSqlDidExecuteCommand
    opt User Scrolls / Pages Forward
        User->>Lua: Load Next Page (]p / auto-fetch)
        Lua->>Daemon: rpc: cursor/next { cursor_id, page_size }
        Daemon-->>Lua: Next Page Rows + has_more
    end
```

---

## 5. Core Architectural Pillars

### Pillar I: Connection Management, Security & `~/.DBTools` Interop

1. **Supported Connection & Authentication Methods**:
   - **Basic / EZCONNECT**: `host`, `port` (default `1521`), `service_name` or `sid`.
   - **TNS (`tnsnames.ora`)**: Auto-discovers `$TNS_ADMIN/tnsnames.ora`, `~/.tnsnames.ora`, or custom directories; parses aliases into a fuzzy picker.
   - **Oracle Cloud Autonomous Database Wallet**: Direct `Wallet.zip` path (extracts `tnsnames.ora`, `sqlnet.ora`, `ewallet.pem` into an isolated `0700` runtime dir for `python-oracledb` Thin Mode mTLS, cleaned up on exit).
   - **Custom Connection String**: Raw Easy Connect Plus or TNS descriptor.
   - **Authentication Modes**:
     - Username / Password
     - Privileges: `DEFAULT`, `SYSDBA`, `SYSOPER`, `SYSBACKUP`, `SYSDG`, `SYSKM`, `SYSRAC`
     - Proxy authentication (`proxy_user[target_schema]`)
     - OS / External authentication (`/`)
     - Kerberos (ticket cache)
     - Microsoft Entra ID / OCI IAM token callbacks
   - **SSH Tunneling (Neovim Extension)**: Managed `ssh -L` port-forward per connection for bastion-gated Oracle databases.

2. **Connection Folders & Environment Safety Shield**:
   - Nested **Connection Folders** (SQL Developer 25.1+), clone, rename, test, and favorites.
   - **Environment Profiles (`env = "dev" | "staging" | "prod"`)**:
     - Color-coded winbar & statusline badges (`DEV` green, `STAGING` amber, `PROD` red).
     - **PROD Safety Shield**:
       - Optional `read_only = true` lock (blocks DML/DDL client-side and issues `SET TRANSACTION READ ONLY`).
       - Explicit confirmation dialog before `UPDATE`/`DELETE` without `WHERE`, `TRUNCATE`, `DROP`, or any DML/DDL against `prod`.
       - Default `auto_commit = false` with live uncommitted counter (`[TXN: 3 uncommitted]`).

3. **Encrypted Credential Vault & `~/.DBTools` Interop**:
   - Connection definitions (host, port, service, TNS alias, wallet path, role, folder, `env` tag, color) live in `vim.fn.stdpath("data") .. "/super-sql/connections.json"` (plus optional secret-free repo-local `.supersql.json`)—**never storing plaintext passwords**.
   - **Built-in Encrypted Local Vault (`secrets.vault.enc`, `0600` perms, works everywhere including headless Linux/SSH)**:
     - Authenticated encryption via **`AES-256-GCM`** (Python `cryptography`) with **Argon2id / scrypt** key derivation, unique random 16-byte salt and 12-byte nonce per write, and integrity verification tag (tamper-evident).
     - **Flexible Unlock Modes**:
       - `keyring_auto` *(default when OS keyring is available)*: Stores the vault's random 256-bit master key in GNOME Keyring (`secret-tool`) / macOS Keychain (`security`) so saved passwords remain encrypted at rest in `secrets.vault.enc` while unlocking transparently on launch.
       - `passphrase`: Prompts once per Neovim session via `vim.fn.inputsecret()`, caches derived key strictly in daemon RAM with configurable idle auto-lock (`vault.auto_lock_minutes`, default `30`), and wipes memory on `:SuperSql vault lock` or daemon exit.
       - External secret backends also supported natively: `keyring` (direct per-connection OS keyring entries), `pass` (GPG password-store), `op` (1Password CLI), `$ENV_VAR`, or `prompt` (never save).
     - Full management commands: `:SuperSql vault [status|unlock|lock|rotate-key|export-backup|delete-secret]`.
     - **Zero-Leak Guarantee**: Decrypted passwords never appear in RPC debug logs, `:messages`, `vim.inspect`, swapfiles, or `shada`.
   - **SQL Developer / SQLcl Interop**: `:SuperSql import-dbtools` imports `~/.DBTools/connections.json` (and legacy SQL Developer XML exports) and migrates saved credentials cleanly into the encrypted vault.

---

### Pillar II: SQL Worksheets, `prepareSql` & Script Execution

1. **Worksheet Lifecycle & Session Binding**:
   - Any SQL/PLSQL buffer (`sql`, `plsql`, `supersql`) attaches to a connection via `:SuperSql attach` (`<leader>Qa`) or opens fresh via `:SuperSql worksheet [conn]`.
   - **Session Modes**: `per_worksheet` (isolated `ConnectionSession` per worksheet so long queries never block browsing) or `shared` (connection's primary session).
   - **Live Worksheet Winbar**: `[● PROD-RO | HR@ORCLPDB1 | TXN: clean | 14ms | 100 rows]`.

2. **Smart `prepareSql` Statement Analyzer**:
   - Accurately resolves the statement under cursor—handling semicolons inside quotes/comments, `q'[...]'` alternative quotes, `WITH` CTEs, PL/SQL `BEGIN ... END;` / `DECLARE ... END;` blocks terminated by `/`, and `CREATE OR REPLACE ... /`.
   - Briefly flashes the detected statement range (`SuperSqlExecFlash`).
   - Classifies statement (`SuperSqlStatementType`) and computes Oracle's canonical 13-char **`SQL_ID`** (for direct correlation with `V$SQL`, `DBMS_XPLAN.DISPLAY_CURSOR`, and `V$SQL_MONITOR`).
   - Extracts all **`:bind_vars`** (29 Oracle `BindDataType`s, `IN`/`OUT`/`INOUT`/`RETURNING`) and **`&`/`&&`/`DEFINE`/`ACCEPT` substitutions** (honoring `EchoMode.HIDDEN`).
   - Opens a Vim-editable floating Bind/Substitution prompt pre-filled from session memory.

3. **Execution Modes**:
   - **Run Statement (`<leader>Qr` / `<C-CR>`)**: Executes statement at cursor or visual selection via `oracledb` -> renders Result Grid (DQL / `OUT SYS_REFCURSOR`) or Script Output + `DBMS_OUTPUT` (DML/DDL/PLSQL).
   - **Run Script (`<leader>QR` / `<F5>`)**: Runs full buffer/selection sequentially. Auto-routes SQL*Plus/SQLcl directives (`@`, `@@`, `SET`, `SPOOL`, `LOAD`, `LIQUIBASE`, `INFO`, `DDL`, `APEX`) to the **SQLcl Engine**, or runs pure SQL/PLSQL blocks natively with per-statement timing and exact error line mapping.
   - **Cancel In-Flight Query (`<leader>Qx`)**: Issues out-of-band `connection.cancel()` without killing the session.
   - **Transaction & Session Controls**: `:SuperSql commit` (`<leader>Qc`), `:SuperSql rollback` (`<leader>QX`), `DBMS_OUTPUT` viewer, and `ALTER SESSION SET CURRENT_SCHEMA` quick switcher.

---

### Pillar III: Result Data Grid, `super-datatables.nvim` Bridge & Safe Transactional Editing

`super-sql.nvim` provides a two-tier result presentation layer designed specifically for the `super-*.nvim` suite:

1. **Built-in Standalone Virtual Data Grid (`lua/super_sql/ui/grid.lua`)**:
   - Zero external plugin dependencies; streams pages lazily from live daemon cursors (`pageSize = 100` default) via `ResultSet.has_next()` / `next()`.
   - Sticky header winbar, right-aligned numbers, distinct highlight groups for `<NULL>`, timestamps, 23ai booleans, and truncated LOBs (`[CLOB 14.2 KB]`, `[BLOB 84 KB]`, `[JSON {...}]`).
   - Cell/column navigation (`<Tab>`/`<S-Tab>`/`H`/`L`), **Single-Record Vertical Card (`K` / `v`)** (transposes wide Oracle tables into `COLUMN | TYPE | VALUE`), multi-result tabs (`gt`/`gT` for multi-`SELECT` scripts or `OUT SYS_REFCURSOR` binds), custom **`WHERE` Filter (`F`)**, and column sort (`s`/`S`).
   - **Staged Transactional Cell Editing (Table / `ROWID` Queries)**:
     - Edit cells (`e`), stage new `INSERT` row (`o`), or stage `DELETE` row (`dd`) with dirty extmark highlights (`SuperSqlCellDirty`).
     - Press `p` (**Preview SQL**) to inspect exact bind-parameterized `UPDATE`/`INSERT`/`DELETE` statements in a split buffer.
     - Press `w` (**Apply to Session**) to execute inside the current transaction, then explicit `<leader>Qc` (`COMMIT`) or `<leader>QX` (`ROLLBACK`).
   - **Rich Copy & Streaming Export**: `y` (yank cell), `Y` (yank selection **with column headers**, matching SQL Developer 26.3), `:SuperSql export [csv|json|jsonl|sql-insert|markdown|xlsx] [path]` (streams entire cursor asynchronously), and `:SuperSql import [csv|json] <table>` (batch `executemany()` or SQLcl `LOAD`).

2. **First-Class `super-datatables.nvim` Integration (`integrations/super_datatables.lua`)**:
   - When `super-datatables.nvim` is installed (`ui.grid.prefer_datatables = true` or press `gD` in any result grid), `super-sql.nvim` exposes an **`OracleResultBackend`** conforming to `super-datatables.nvim`'s backend contract (`query_page`, `column_stats`, `value_frequencies`, `summarize`, `export`, `update_cell`, `save_edits`, `close`)—or hands off a result snapshot into DuckDB—instantly unlocking:
     - 10-color Rainbow Columns (`gr`), Zebra Rows (`gz`), Numeric Quantile Heatmaps (`gm`), and 4 border themes (`gB`).
     - Pin/hide columns (`gp`/`gh`), AutoFilter checklist (`f`), Value Frequency histograms (`gv`), `SUMMARIZE` dataset profiles (`gs`), local DuckDB SQL slicing (`gq`/`gQ`), and Multi-Style Text Table export (`gt`, `ym`, `ya`, `yu`).
   - **First-Class `super-json.nvim` Integration**: Pressing `<CR>` on a `JSON` / `CLOB` (JSON) / `JSON-Relational Duality View` cell opens a syntax-highlighted inspector float—or delegates to `super-json.nvim` (AST Tree Explorer / `jq` Playground / Schema Validation) when installed.

---

### Pillar IV: Purpose-Built Neovim Navigation (`neo-tree` Source, `telescope` Pickers) & Live `supersql://` Workspace

Instead of bolting on an unfamiliar GUI sidebar, `super-sql.nvim` leans into Neovim's idiomatic navigation primitives—**`neo-tree.nvim`** for hierarchical exploration and **`telescope.nvim`** (with `snacks.picker` / `vim.ui.select` fallback) for fast fuzzy database, table, and column selection:

1. **First-Class `neo-tree.nvim` Source (`lua/neo-tree/sources/super_sql/`)**:
   - Registers `super_sql` as a native `neo-tree` source (`:Neotree super_sql` / `<leader>Qo`), inheriting Neo-tree's built-in fuzzy filter (`/`), live preview window (`P`), window picker, multi-select, source selector tab, and keybinding conventions.
   - **Full Oracle Hierarchy** (lazy-loaded per node expansion):
     - **Connections & Folders** (with `DEV`/`STAGING`/`PROD` color badge, connected dot, active txn count) -> **Schemas (`Current User`, `Other Users`)** ->
       - `Tables` (Regular, Partitioned, External, Temporary) -> **`Columns` (inline `TYPE`, `PK`, `FK`, `NN` virtual badges)**, `Indexes`, `Constraints`, `Triggers`
       - `Views`, `Materialized Views`, `JSON-Relational Duality Views` (23ai)
       - `Sequences`, `Packages` (Spec + Body, sorted, valid/invalid status icon), `Procedures`, `Functions`, `Types`
       - `Synonyms`, `Database Links`, `Directories`, `MLE / JavaScript Modules` (23ai), `Scheduler Jobs`, `Recycle Bin`
     - **DBA Panel** (privilege-gated): Sessions (`V$SESSION` + kill/trace), Locks & Blocking Tree, Tablespaces, Parameters (`V$PARAMETER`).
   - **Context-Aware Neo-tree Node Actions**:
     - **Connection Node**: `<CR>` connect/toggle, `n` new worksheet, `a` attach active buffer, `t` test, `R` toggle read-only, `d` disconnect.
     - **Table / View Node**: `<CR>` open Data Grid, `D` open in `super-datatables.nvim`, `P` live preview (column metadata + sample rows), `i` insert `SELECT` skeleton into active worksheet, `I` insert `INSERT`/`UPDATE`/`MERGE` template, `c` open Telescope **Column Picker** for this table, `l` open DDL.
     - **Column Node**: `i` insert `column_name`, `I` insert `alias.column_name`, `w` append `WHERE col = :bind`, `s` append `ORDER BY col`, `y` yank column name(s).
     - **PL/SQL Node**: `<CR>` open live `supersql://` buffer, `c` compile, `b` compile for debug, `i` insert `BEGIN pkg.proc(...); END;` call stub, `=` `:diffsplit` against local git file.
   - **Zero-Dependency Fallback**: Ships a lightweight built-in tree drawer (`ui/tree.lua`) used automatically if `neo-tree.nvim` is not installed.

2. **First-Class `telescope.nvim` Extension (`telescope.load_extension("super_sql")`)**:
   - Purpose-built fuzzy pickers with **live syntax-highlighted previewers** and **multi-select (`<Tab>`)** support (automatically degrades cleanly to `snacks.picker` or `vim.ui.select` when Telescope is absent):
     - **Database / Connection Picker (`:Telescope super_sql connections` / `<leader>Qa`)**: Fuzzy-search saved connections, `~/.DBTools` entries, and `tnsnames.ora` aliases; live preview shows host/service/wallet/role/env/status. Actions: `<CR>` attach/connect, `<C-n>` open new worksheet, `<C-d>` disconnect, `<C-r>` toggle read-only.
     - **Table & Schema Object Picker (`:Telescope super_sql tables` / `<leader>Qt`, `:Telescope super_sql objects` / `<leader>Qf`)**: Fuzzy-find tables, views, packages, procedures, and functions across current or accessible schemas; **live previewer** renders columns (`NAME | TYPE | PK/FK | NULLABLE`), row count, comments, or PL/SQL DDL.
       - Actions: `<CR>` insert table name at cursor (when editing SQL) or open Data Grid (when browsing), `<C-g>` open Data Grid, `<C-D>` open in `super-datatables.nvim`, `<C-c>` **drill straight into the Column Picker** for the highlighted table, `<C-s>` insert `SELECT <cols> FROM <table>`, `<C-l>` open `supersql://` DDL.
     - **Context-Aware Column Picker (`:Telescope super_sql columns` / `<leader>Qk`)**:
       - Automatically inspects the SQL statement under cursor to detect referenced tables & aliases (e.g., `FROM hr.employees e JOIN hr.departments d`) and scopes fuzzy search to their columns first (or lets you switch table on the fly with `<C-t>`).
       - Live preview displays column data type, precision/scale, default value, `PK`/`FK` target table, index membership, and `ALL_COL_COMMENTS`.
       - **Multi-Select Power (`<Tab>` to mark multiple columns)**: `<CR>` inserts a cleanly formatted comma-separated list (`e.employee_id, e.first_name, e.salary`), `<C-w>` inserts `WHERE` filter predicates with `:binds`, `<C-j>` auto-generates FK `JOIN ... ON` clauses from `ALL_CONSTRAINTS`.
     - **SQL History & Snippets Pickers (`:Telescope super_sql history` / `<leader>Qh`, `:Telescope super_sql snippets`)**: Syntax-highlighted SQL preview with connection, `SQL_ID`, elapsed ms, and row count; `<CR>` insert, `<C-x>` re-run directly.
     - **Active Sessions & Worksheets Picker (`:Telescope super_sql sessions`)**: Switch open worksheets and inspect dirty transactions.

3. **Object Inspector Views**:
   - Tabbed inspection for Tables/Views: **Columns**, **Data** (opens interactive grid), **Constraints**, **Indexes**, **Grants**, **Triggers**, **Statistics**, **Dependencies**, and **DDL** (`DBMS_METADATA.GET_DDL`).

4. **Live `supersql://` Virtual PL/SQL Buffers (`BufReadCmd` / `BufWriteCmd`)**:
   - Opens live DB objects as real Neovim buffers:
     `supersql://<conn_id>/<SCHEMA>/<OBJECT_TYPE>/<OBJECT_NAME>.pkb`
   - Full Treesitter syntax highlighting, undo history, and `:diffsplit` against local files.
   - Saving (`:w`) executes `CREATE OR REPLACE ...`, immediately queries `ALL_ERRORS` / `USER_ERRORS`, and maps every compiler warning/error to **native Neovim `vim.diagnostic`** markers on the exact line/column.
   - `:SuperSql diff-db` compares a local git `.sql`/`.pkb`/`.pks` file side-by-side against the live database object in any connected environment (`local git` vs `DEV` vs `PROD`).

---

### Pillar V: On-Demand & Context-Aware IntelliSense, FK Joins & Diagnostic Intelligence

1. **In-Process / Daemon-Backed Schema LSP (`lua/super_sql/lsp/`)**:
   - Automatically attaches to every worksheet and `supersql://` buffer with zero JVM overhead.
   - **Three Configurable IntelliSense Trigger Modes (`lsp.intellisense_mode`)** so completion never gets in your way:
     - **`"hybrid"` (Default)**: Stays completely quiet during normal prose/keyword typing; activates schema-aware completion automatically on explicit semantic triggers (`.` after schema/table/alias/package, `:` for binds, or `JOIN ` for FK joins) and on manual request (`<C-Space>` / `<C-x><C-o>`). Pairs naturally with Telescope `<leader>Qt` / `<leader>Qk` pickers for rapid multi-column authoring.
     - **`"on_demand"`**: Zero automatic popups—schema IntelliSense triggers **only when explicitly requested** (`<C-Space>` / `<C-x><C-o>` or via Telescope pickers), guaranteeing distraction-free typing on huge schemas.
     - **`"auto"`**: Continuous completion-as-you-type via `blink.cmp`, `nvim-cmp`, or Neovim's native LSP completion.
   - **Context-Aware Completion Intelligence**:
     - Schemas, Tables, Views, Synonyms after `FROM`, `JOIN`, `INTO`, `UPDATE`.
     - **Alias-resolved columns**: typing `SELECT e.` in `FROM hr.employees e` suggests `e`'s columns with types, nullability, PK/FK badges, and comments.
     - **FK-Aware `JOIN` Suggestions**: after `JOIN `, queries cached `ALL_CONSTRAINTS` / `ALL_CONS_COLUMNS` to rank related foreign-key tables first and expand full `JOIN departments d ON d.department_id = e.department_id` snippets.
     - **PL/SQL Package members**: typing `DBMS_OUTPUT.` or `MY_PKG.` suggests overloaded procedures/functions with `ALL_ARGUMENTS` signatures.
     - Oracle keywords, analytic functions, `V$`/`DBA_`/`ALL_` views, and active session `:binds`.
   - **Hover (`K`)**: Column type/precision/nullable/comments, table row counts & `LAST_ANALYZED`, or PL/SQL signature docs.
   - **Go-to-Definition (`gd`)**: Opens table inspector or jumps to `supersql://` source for views/packages/procedures/functions.
   - **Inline `ORA-xxxxx` Diagnostics**: Maps execution errors directly to `vim.diagnostic` at `(line, column)` with enriched **`cause`** and **`action`** (matching `SqlScriptError`).
   - **Formatting**: Format SQL/PLSQL via `sqlcl format` (Arbori rules—exact SQL Developer formatting) or pluggable formatters (`sqlfluff`, `sleek`).

---

### Pillar VI: Performance Tuning Suite (Explain Plan, AutoTrace & SQL Monitor)

1. **Explain Plan (`<leader>Qe` / `F10`)**:
   - Executes `EXPLAIN PLAN FOR <stmt>` + `DBMS_XPLAN.DISPLAY(FORMAT => 'ALLSTATS LAST +OUTLINE +PREDICATE +ALIAS')`.
   - Renders a **collapsible Tree View** highlighting cost/cardinality hotspots (e.g., high-cost `TABLE ACCESS FULL`), with expandable filter/access predicates on `<CR>`.
   - **Plan Snapshot & `:diffsplit` Plan Diff (`D`)**: Pin Plan A, adjust query/index/hint, run Plan B, and compare both plans side-by-side in Neovim!

2. **AutoTrace (`<leader>QA`)**:
   - Runs with `/*+ GATHER_PLAN_STATISTICS */`, captures `V$MYSTAT` deltas (consistent gets, physical reads, sorts, redo, recursive calls), and displays `DBMS_XPLAN.DISPLAY_CURSOR` highlighting **E-Rows vs. A-Rows** cardinality skew.

3. **Real-Time SQL Monitor (`:SuperSql monitor`)**:
   - Queries `V$SQL_MONITOR` / `DBMS_SQLTUNE.REPORT_SQL_MONITOR` (gated behind `licensing.tuning_pack = true`, matching SQL Developer 26.2's pack licensing controls) with live auto-refresh, wait events, and execution progress.

---

### Pillar VII: PL/SQL Debugger (`nvim-dap` over `DBMS_DEBUG_JDWP`)

1. **Compile for Debug**: `:SuperSql compile-debug` runs `ALTER <TYPE> <NAME> COMPILE DEBUG`.
2. **JDWP DAP Adapter (`jdwp_dap.py` + `lua/super_sql/dap/plsql.lua`)**:
   - Bridges `nvim-dap` to Oracle's `DBMS_DEBUG_JDWP.CONNECT_TCP(host, port)`.
   - Auto-generates an anonymous PL/SQL harness from `ALL_ARGUMENTS` prompting for `IN` parameters.
   - Supports breakpoints, Step Into / Over / Out, Continue, call stack frames, and local variable watches.
   - Includes `:SuperSql debug-doctor` to verify `DEBUG CONNECT SESSION`, `DBMS_DEBUG_JDWP` grants, and DB-to-host network ACL reachability.

---

### Pillar VIII: SQL Notebooks, History, Snippets & AI / MCP Integration

1. **Executable SQL Notebooks (`.sqlnb` & Markdown)**:
   - Supports both **SQL Developer `.sqlnb` JSON notebooks** (interoperable with VS Code) and Markdown files with ```` ```sql ```` / ```` ```plsql ```` fenced cells.
   - Inline extmark cell actions (`[Run Cell] [Run All] [Conn: DEV]`), per-cell output preview or docked grid, and terminal ASCII bar/sparkline charts for numeric aggregates.

2. **Persistent SQL History & Snippets**:
   - SQLite-backed execution log (`stdpath("data") .. "/super-sql/history.db"`) capturing SQL, connection, timestamp, elapsed ms, row count, `SQL_ID`, and error status.
   - Fuzzy history search (`<leader>Qh`) and reusable parameterized DBA/developer snippets.

3. **AI / MCP & `super-harness.nvim` Integration**:
   - **SQLcl MCP Bridge**: Launches Oracle's `sql -mcp` server backed by `~/.DBTools`.
   - **Bundled `supersql-mcp`**: Read-only-by-default stdio MCP server backed by `supersql-daemon` for CLI agents (Antigravity `agy`, Claude Code, Codex) to inspect schemas, fetch DDLs, run `EXPLAIN PLAN`, and query safely.
   - **One-Key Send to `super-harness.nvim` (`<leader>QI`)**: Packages the active SQL statement, exact `ORA-xxxxx` error (`cause`/`action`), referenced tables' DDL, and latest Explain Plan into a structured Markdown payload and sends it straight to your active `super-harness.nvim` session.

---

### Pillar IX: Everyday SQL Developer Power-User Gems

All the beloved, high-leverage day-to-day utilities from Oracle SQL Developer (Desktop & VS Code) reimagined for keyboard-first Neovim workflows:

1. **Magic SQL Comment Format Hints** *(classic SQL Developer / SQLcl productivity gem)*:
   - Putting `/*csv*/`, `/*json*/`, `/*insert*/`, `/*html*/`, `/*xml*/`, `/*markdown*/`, or `/*ansiconsole*/` right after `SELECT` automatically formats the output into that exact target format (ready to yank or spool)—works natively in `supersql-daemon` even without `sqlcl`!
2. **Database-Wide Grep (`:SuperSql search-source` & `:SuperSql search-data`)**:
   - **`search-source <pattern>`**: Regex/text search across all `ALL_SOURCE` (packages, procedures, functions, triggers, types) and `ALL_VIEWS` definitions, piped straight into a **Telescope picker** or Neovim **Quickfix list** so you can jump directly to the matching line in `supersql://`!
   - **`search-data <value> [tables...]`**: Find where a mystery ID/code lives across schema tables (with automatic type-safe filtering and row caps).
3. **Schema & Object Diff (`:SuperSql schema-diff <connA> <connB>`)**:
   - Compares a single object or an entire schema between two connections (e.g., `DEV` vs `STAGING` vs `PROD`), classifying objects as **Only in A**, **Only in B**, or **Modified**, opening side-by-side `:diffsplit` DDL on `<CR>`, and generating draft migration `ALTER`/`CREATE OR REPLACE` scripts.
4. **Invalid Objects Manager & One-Key Recompile (`:SuperSql invalid-objects`)**:
   - Lists every `STATUS = 'INVALID'` object in the schema with error summaries; press `c` to recompile one, `C` to run `DBMS_UTILITY.COMPILE_SCHEMA`, or `<CR>` to open its `supersql://` buffer with `USER_ERRORS` diagnostics pre-loaded.
5. **Dependency Lineage & ASCII/Mermaid ERD (`:SuperSql deps <obj>` & `:SuperSql erd <table>`)**:
   - **Impact Lineage (`ALL_DEPENDENCIES`)**: Interactive tree of upstream/downstream objects (views, packages, triggers, materialized views) affected before you alter a table or column.
   - **Instant ERD (`:SuperSql erd <table> [depth=2]`)**: Traverses `ALL_CONSTRAINTS` / `ALL_CONS_COLUMNS` foreign keys and renders a clean **ASCII / Mermaid `erDiagram`** in a Neovim split/float (copyable into docs or rendered with `super-markdown.nvim`).
6. **Result Grid Power Gems**:
   - **Live Selection Aggregates**: Highlighting a numeric column or visual block in the grid displays live `Count | Distinct | Nulls | Sum | Avg | Min | Max` in the grid footer.
   - **Two-Row Vertical Diff (`:SuperSql diff-rows` / `=`)**: Mark any two rows in a wide table result and diff them vertically (`COLUMN | ROW A | ROW B` highlighting only differing columns!).
   - **One-Key Quick Count & Quick Sample**: Press `#` on any table in Neo-tree/Telescope for instant `SELECT COUNT(*)` or `S` for `FETCH FIRST 50 ROWS ONLY`.
   - **Pin Columns & Pin Result Tabs**: Pin a result tab (`gp`) so running a new query opens a second tab instead of overwriting your baseline comparison result!
7. **DBA Operational Quick Views**:
   - **Blocking Locks Tree (`:SuperSql locks`)**: Hierarchical tree of `V$SESSION` + `V$LOCK` blockers & waiters, showing current SQL text (`V$SQL`), wait time, and safe `ALTER SYSTEM KILL SESSION` (with confirmation).
   - **Long Operations Progress (`:SuperSql longops`)**: Live progress bars from `V$SESSION_LONGOPS` (estimated time remaining for big table scans, index builds, RMAN/Data Pump ops).
   - **Recycle Bin & Flashback Tools**: Browse `USER_RECYCLEBIN` with one-key `FLASHBACK TABLE ... TO BEFORE DROP`, plus a quick `AS OF TIMESTAMP (SYSTIMESTAMP - INTERVAL ...)` helper to query historical row states!
8. **Auto-Saved Worksheet Scratchpads & Color-Coded Connection Borders**:
   - Unsaved worksheets auto-persist to `stdpath("data") .. "/super-sql/scratchpads/"` per connection (restored on restart so ad-hoc queries are never lost).
   - Optional per-connection highlight border/winbar tint (e.g., red border on `PROD`, amber on `STAGING`, green on `DEV`, blue on `LOCAL`) so you can tell which database you're touching in your peripheral vision.

---

## 6. Technical Architecture & Module Structure

```text
super-sql.nvim/
├── .gitignore
├── LICENSE
├── README.md
├── SPEC.md                             <-- You are here
├── doc/
│   └── super-sql.txt                   <-- Vimdoc help documentation
├── docker/                             <-- Ready-to-run Oracle 23ai Free local test container
│   ├── docker-compose.yml              <-- gvenzl/oracle-free:23-slim-faststart (~15s boot)
│   ├── init/
│   │   └── 01_seed_schema.sql          <-- HR/Orders tables, FKs, JSON/CLOB, PL/SQL pkg, invalid proc
│   └── README.md                       <-- Quick start, credentials, reset & verify guide
├── plugin/
│   └── super_sql.lua                   <-- :SuperSql, :SuperSqlReload, supersql:// autocmds
├── bin/
│   ├── supersql-daemon                 <-- Launcher resolving managed venv / system python3
│   └── supersql-mcp                    <-- Standalone stdio MCP server for AI agents
├── python/
│   └── supersql_daemon/                <-- Primary Engine (Python 3 + python-oracledb)
│       ├── pyproject.toml
│       ├── __main__.py                 <-- Framed JSON-RPC 2.0 stdio server
│       ├── rpc.py                      <-- Async dispatcher, cancel tokens, framing
│       ├── sessions.py                 <-- Persistent connection/session pool & txn tracker
│       ├── auth.py                     <-- Basic, TNS, Wallet.zip, Kerberos, Entra, SSH tunnel
│       ├── vault.py                    <-- AES-256-GCM + Argon2id/scrypt encrypted password vault
│       ├── dbtools_store.py            <-- ~/.DBTools/connections.json interop & migration
│       ├── prepare.py                  <-- SQL/PLSQL splitter, SQL_ID hash, :bind & &subst parser
│       ├── executor.py                 <-- Streaming cursors, DBMS_OUTPUT, 29 bind types, /*csv*/ hints
│       ├── sqlcl_bridge.py             <-- Secondary Engine: persistent `sql /nolog` runner
│       ├── catalog.py                  <-- Cached data dictionary, FK graph, deps, ERD, search-source
│       ├── schema_diff.py              <-- Cross-connection object/schema DDL diff engine
│       ├── dba.py                      <-- Locks/blocking tree, sessions, longops, recyclebin, invalid objs
│       ├── tuning.py                   <-- EXPLAIN PLAN, AutoTrace, Real-Time SQL Monitor
│       ├── errors.py                   <-- ORA-xxxxx line/col + cause/action enrichment
│       ├── export_import.py            <-- Streaming CSV/JSON/SQL/XLSX export & batch import
│       ├── jdwp_dap.py                 <-- nvim-dap adapter for Oracle DBMS_DEBUG_JDWP
│       └── mcp_server.py               <-- Optional `supersql-mcp` stdio MCP server
├── tests/
│   ├── run_tests.sh                    <-- Headless Neovim Lua + pytest runner
│   ├── lua/                            <-- Unit & integration specs (mock RPC daemon)
│   └── python/                         <-- Parser, SQL_ID, bind, TNS, Wallet & Oracle Free tests
└── lua/
    ├── neo-tree/
    │   └── sources/
    │       └── super_sql/              <-- Native neo-tree.nvim Database/Schema/Column source
    │           ├── init.lua            <-- Source lifecycle, lazy node expansion, refresh
    │           ├── commands.lua        <-- Connect, open grid, insert SQL/col, compile, diff
    │           ├── components.lua      <-- Env badges, PK/FK/type virtual text, valid icons
    │           └── defaults.lua        <-- Default neo-tree mappings & preview config
    ├── telescope/
    │   └── _extensions/
    │       └── super_sql.lua           <-- :Telescope super_sql {connections,tables,columns,objects,history,sessions}
    └── super_sql/
        ├── init.lua                    <-- setup(), reload(), public entry point
        ├── config.lua                  <-- Options normalization & safety defaults
        ├── health.lua                  <-- :checkhealth super_sql
        ├── api/                        <-- 1:1 mirror of @oracle/sql-developer-api v25.2.0
        │   ├── types.lua               <-- LuaLS annotations for all Oracle types
        │   ├── connections.lua         <-- Connections, Connection, ConnectionSession, ResultSet
        │   └── worksheets.lua          <-- Worksheets, Worksheet, registerCommand, events
        ├── rpc/
        │   ├── client.lua              <-- vim.uv stdio JSON-RPC client & crash recovery
        │   └── bootstrap.lua           <-- Managed venv auto-installer (uv / venv)
        ├── core/
        │   ├── state.lua               <-- Active connections, worksheet bindings, txn state
        │   ├── safety.lua              <-- PROD guardrails, read-only lock, confirm dialogs
        │   ├── virtual_fs.lua          <-- supersql:// BufReadCmd / BufWriteCmd + USER_ERRORS
        │   ├── history.lua             <-- SQLite query history & snippet manager
        │   └── notebook.lua            <-- .sqlnb & Markdown executable SQL cell engine
        ├── lsp/
        │   ├── server.lua              <-- In-process Neovim LSP handler for Oracle SQL
        │   ├── completion.lua          <-- blink.cmp / nvim-cmp adapter
        │   └── diagnostics.lua         <-- Inline ORA-xxxxx & PL/SQL compiler diagnostics
        ├── dap/
        │   └── plsql.lua               <-- nvim-dap registration & Compile-for-Debug
        ├── integrations/
        │   ├── super_datatables.lua    <-- OracleResultBackend bridge for super-datatables.nvim
        │   ├── super_json.lua          <-- JSON/CLOB cell inspector handoff to super-json.nvim
        │   ├── super_harness.lua       <-- Send query/error/DDL/plan to super-harness.nvim
        │   └── mcp.lua                 <-- SQLcl MCP & supersql-mcp helpers
        └── ui/
            ├── tree.lua                <-- Lightweight fallback tree drawer (when neo-tree absent)
            ├── grid.lua                <-- Standalone Virtual Data Grid + staged cell edits
            ├── output.lua              <-- Script output, DBMS_OUTPUT & multi-result tabs
            ├── inspector.lua           <-- Table tabs, LOB/JSON/XML float, vertical row card
            ├── binds.lua               <-- Interactive Bind & Substitution prompt modal
            ├── plan.lua                <-- Collapsible Explain Plan / AutoTrace / Plan Diff
            ├── monitor.lua             <-- Real-Time SQL Monitor live dashboard
            ├── conn_form.lua           <-- Connection wizard / TNS / Wallet creator
            ├── picker.lua              <-- Unified picker router (telescope -> snacks.picker -> vim.ui.select)
            └── statusline.lua          <-- Lualine / winbar component
```

---

## 7. User Configuration, Commands & Keybinding Ergonomics

### 7.1 Lua Configuration (`setup`)

```lua
require("super_sql").setup({
  -- Backend engine configuration
  engine = {
    default = "auto",               -- "auto" | "oracledb" | "sqlcl"
    python = {
      auto_bootstrap = true,        -- auto-create managed venv & install `oracledb`
      thin_mode = true,             -- true = zero Instant Client; false = Thick Mode
      instant_client_dir = nil,     -- optional path when thin_mode = false
    },
    sqlcl = {
      enabled = true,
      bin = "sql",                  -- path to Oracle SQLcl executable
      persistent = true,            -- keep warm SQLcl worker per connection when used
    },
  },

  -- Connection storage, encrypted vault & interoperability
  connections = {
    store_path = vim.fn.stdpath("data") .. "/super-sql/connections.json",
    import_dbtools = true,          -- auto-discover ~/.DBTools/connections.json
    tns_admin = vim.env.TNS_ADMIN,  -- auto-reads tnsnames.ora
    secrets_backend = "vault",      -- "vault" (AES-256-GCM) | "keyring" | "pass" | "op" | "env" | "prompt"
    vault = {
      path = vim.fn.stdpath("data") .. "/super-sql/secrets.vault.enc",
      unlock_mode = "keyring_auto", -- "keyring_auto" (OS keyring holds master key) | "passphrase"
      auto_lock_minutes = 30,       -- lock in-memory vault key after idle timeout (0 = never)
    },
    session_mode = "per_worksheet", -- "per_worksheet" | "shared"
    auto_commit = false,
    scratchpad_autosave = true,     -- persist unsaved worksheets across Neovim restarts
  },

  -- Environment safety guardrails
  safety = {
    prod_confirm_dml_ddl = true,    -- prompt before DML/DDL on env="prod"
    warn_unbounded_dml = true,      -- warn on UPDATE/DELETE without WHERE clause
    default_prod_readonly = false,  -- enforce read-only mode on prod unless unlocked
  },

  -- Execution & result grid behavior
  execution = {
    page_size = 100,
    max_column_width = 60,
    null_display = "<NULL>",
    dbms_output = true,
    flash_statement_ms = 220,
    date_format = "YYYY-MM-DD HH24:MI:SS",
  },

  -- Oracle Pack Licensing Controls (honors SQL Developer 26.2+)
  licensing = {
    diagnostics_pack = false,       -- enables AWR/ASH reports
    tuning_pack = false,            -- enables Real-Time SQL Monitor (V$SQL_MONITOR)
  },

  -- Ecosystem integrations (auto-enabled when sibling super-*.nvim plugins are installed)
  integrations = {
    prefer_datatables = true,       -- render/slice results with super-datatables.nvim when available
    prefer_super_json = true,       -- inspect JSON/CLOB cells via super-json.nvim when available
    super_harness = true,           -- enable <leader>QI context push to super-harness.nvim
  },

  -- UI layout & navigation providers
  ui = {
    explorer = "auto",              -- "auto" (neo-tree if installed, else built-in) | "neo-tree" | "builtin"
    picker = "auto",                -- "auto" (telescope -> snacks -> vim.ui.select) | "telescope" | "snacks" | "select"
    tree = { position = "left", width = 36 },
    results = { position = "bottom", height = 0.35 },
    border = "rounded",
  },

  -- Schema LSP & On-Demand IntelliSense
  lsp = {
    enabled = true,
    intellisense_mode = "hybrid",   -- "hybrid" (trigger chars + on-demand) | "on_demand" (manual only) | "auto"
    completion_source = "auto",     -- "auto" | "blink" | "cmp" | "omnifunc"
    fk_join_suggestions = true,     -- suggest JOIN ... ON clauses from ALL_CONSTRAINTS
    catalog_cache_ttl_sec = 300,
    formatter = "sqlcl",            -- "sqlcl" | "sqlfluff" | "none"
  },

  -- Default keymaps (uses <leader>Q* to stay conflict-free with <leader>a* harness,
  -- <leader>D* datatables, <leader>j* json, and <leader>s* search; set prefix or keys to customize)
  keymaps = {
    enabled = true,
    prefix = "<leader>Q",
    toggle_tree = "<leader>Qo",     -- Toggle Neo-tree super_sql source (or fallback drawer)
    worksheet_new = "<leader>Qn",   -- Open new SQL Worksheet
    pick_connection = "<leader>Qa", -- Telescope: Pick / attach database connection
    pick_table = "<leader>Qt",      -- Telescope: Pick table/view (live cols/DDL preview, <C-c> -> columns)
    pick_columns = "<leader>Qk",    -- Telescope: Multi-select columns for active query/table
    find_object = "<leader>Qf",     -- Telescope: Fuzzy search all schema objects
    run_statement = "<leader>Qr",   -- Run statement under cursor / selection
    run_script = "<leader>QR",      -- Run entire buffer / selection as script
    cancel = "<leader>Qx",          -- Cancel running query (OOB break)
    explain_plan = "<leader>Qe",    -- Explain Plan tree view
    autotrace = "<leader>QA",       -- AutoTrace (actual vs estimated rows)
    commit = "<leader>Qc",          -- COMMIT active session
    rollback = "<leader>QX",        -- ROLLBACK active session
    history = "<leader>Qh",         -- Telescope: Fuzzy search SQL history
    open_datatables = "<leader>Qd", -- Open active ResultSet in super-datatables.nvim
    send_to_agent = "<leader>QI",   -- Send query/error/DDL/plan to super-harness.nvim
    trigger_intellisense = "<C-Space>", -- Explicitly invoke schema IntelliSense in Insert mode
  },
})
```

### 7.2 User Commands (`:SuperSql ...`)

| Command | Action |
| :--- | :--- |
| `:SuperSql connect [name]` / `disconnect` / `reconnect` | Manage connection lifecycle |
| `:SuperSql connection [add\|edit\|clone\|delete\|test\|import-dbtools]` | Manage saved connections, TNS, Wallets, and `~/.DBTools` import |
| `:SuperSql vault [status\|unlock\|lock\|rotate-key]` | Manage encrypted password vault (`AES-256-GCM`) |
| `:SuperSql worksheet [conn]` / `attach [conn]` / `detach` | Create or bind worksheets to sessions |
| `:SuperSql run` / `run-script` / `run-sqlcl` / `cancel` | Execute statements, scripts, SQLcl commands, or cancel |
| `:SuperSql commit` / `rollback` / `txn` | Manage explicit session transaction state |
| `:SuperSql tree` / `pick [connections\|tables\|columns\|objects\|history\|sessions]` | Toggle Neo-tree `super_sql` source or launch Telescope fuzzy pickers |
| `:SuperSql ddl <obj>` / `diff-db` / `schema-diff <c1> <c2>` | Inspect DDL, diff local file vs. DB, or diff two schemas/connections |
| `:SuperSql search-source <pat>` / `search-data <val>` | Grep all PL/SQL & view source (to Telescope/Quickfix) or search table data |
| `:SuperSql invalid-objects` / `deps <obj>` / `erd <table>` | Manage/recompile invalid objects, dependency lineage, and ASCII/Mermaid ERDs |
| `:SuperSql locks` / `sessions` / `longops` / `recyclebin` | DBA blocking locks tree, active sessions, long ops progress, Flashback restore |
| `:SuperSql datatables` / `diff-rows` | Open ResultSet in `super-datatables.nvim` or vertically diff 2 rows |
| `:SuperSql explain` / `explain-diff` / `autotrace` / `monitor` | Performance analysis & side-by-side plan diffing |
| `:SuperSql compile` / `compile-debug` / `debug` / `debug-doctor` | PL/SQL compilation & `nvim-dap` JDWP debugging |
| `:SuperSql export <fmt> [path]` / `import <fmt> <table>` | Streaming data export & batch data import |
| `:SuperSql history` / `snippets` / `notebook` | Query history, snippet library, `.sqlnb` / Markdown notebooks |
| `:SuperSql format` / `cache-refresh` | Format SQL/PLSQL or refresh schema catalog cache |
| `:SuperSql mcp [start\|status]` / `send-agent` | MCP server control & `super-harness.nvim` context bridge |
| `:SuperSqlReload` / `:SuperSql reload` / `daemon-restart` / `log` | Hot-reload plugin, restart daemon, or inspect RPC debug log |

---

## 8. Implementation Milestones & Roadmap

### Phase 1: Core Engine, Connections & `@oracle/sql-developer-api` Foundation (MVP)
- [ ] Bootstrap `supersql-daemon` (Python 3 + `python-oracledb` Thin Mode) with framed JSON-RPC 2.0 over `vim.uv` stdio and managed venv auto-setup (`:checkhealth super_sql`).
- [ ] Implement connection store, **AES-256-GCM encrypted password vault (`vault.py`)** + OS keyring auto-unlock/passphrase lock, `tnsnames.ora` parser, Cloud `Wallet.zip` loader, and `~/.DBTools/connections.json` importer.
- [ ] Ship local **Oracle 23ai Free Docker test harness (`docker/docker-compose.yml` + seeded schema)** for instant local dev & CI verification.
- [ ] Implement `prepareSql()` lexer/splitter (statement bounds, `SuperSqlStatementType`, 13-char `SQL_ID`, 29 `BindDataType`s, `&`/`&&`/`ACCEPT` substitutions).
- [ ] Implement Lua public API (`api/connections.lua`, `api/worksheets.lua`) mirroring `@oracle/sql-developer-api` v25.2.0 + `User` autocmds.
- [ ] Implement Worksheet attachment, Run Statement, Run Script, OOB query cancel, `DBMS_OUTPUT`, explicit `COMMIT`/`ROLLBACK`, PROD Safety Shield, and interactive Bind/Substitution modal.

### Phase 2: Virtual Data Grid, `super-datatables.nvim` Bridge, Neo-tree Source & Telescope Pickers
- [ ] Build native **`neo-tree.nvim` source (`lua/neo-tree/sources/super_sql/`)** with lazy connection/schema/table/column/PLSQL expansion, live preview (`P`), and SQL/column insertion actions (+ lightweight fallback `ui/tree.lua`).
- [ ] Build **`telescope.nvim` extension (`lua/telescope/_extensions/super_sql.lua`)** for fuzzy **database/connection**, **table/object** (with live column/DDL preview), **context-aware multi-select column** (`<Tab>` + FK join generator), and **session** selection (+ `snacks.picker` / `vim.ui.select` fallback).
- [ ] Build standalone `ui/grid.lua`: server-side paginated grid, sticky headers, vertical record card, LOB/JSON/XML float inspector (+ `super-json.nvim` handoff), custom `WHERE` filter & sort, and header-aware yank/export (`CSV`, `JSON`, `SQL INSERT`, `Markdown`).
- [ ] Implement `integrations/super_datatables.lua` (`OracleResultBackend`) to unlock `super-datatables.nvim` Rainbow Columns, Heatmaps, AutoFilter, `SUMMARIZE`, and Multi-Style Table Export directly on Oracle query results.
- [ ] Implement staged transactional cell editing (`UPDATE`/`INSERT`/`DELETE` via `ROWID`/PK with SQL diff preview before apply/commit).
- [ ] Add Secondary Engine `sqlcl_bridge.py` for full SQL*Plus/SQLcl directives (`@`, `@@`, `SET`, `SPOOL`, `LOAD`, `LIQUIBASE`, `FORMAT`).

### Phase 3: Live `supersql://` PL/SQL IDE, On-Demand Schema IntelliSense & Diagnostics
- [ ] Implement `supersql://` virtual filesystem (`BufReadCmd`/`BufWriteCmd`) with `:w` -> `CREATE OR REPLACE` + `USER_ERRORS` mapped to `vim.diagnostic`, plus `:SuperSql diff-db`.
- [ ] Build cached data dictionary & FK constraint indexer (`catalog.py`) and in-process Schema LSP (`lsp/server.lua`) supporting **`hybrid` / `on_demand` / `auto`** IntelliSense (`blink.cmp`/`nvim-cmp`/`<C-Space>`), alias-resolved column & FK-join completion, `K` hover, `gd` to DDL, and inline `ORA-xxxxx` diagnostics with `cause`/`action`.
- [ ] Add SQLite query history (`<leader>Qh` via Telescope), auto-saved worksheet scratchpads, magic format hints (`/*csv*/`, `/*json*/`, `/*insert*/`), snippet library, and batch data importer.
- [ ] Add power-user DB utilities: `:SuperSql search-source` (PL/SQL/view grep), `:SuperSql invalid-objects`, `:SuperSql deps`, `:SuperSql erd`, `:SuperSql schema-diff`, `:SuperSql diff-rows`, and DBA quick views (`locks`, `longops`, `recyclebin`).

### Phase 4: Performance Tuning, PL/SQL Debugging & AI / Notebooks
- [ ] Implement collapsible Explain Plan tree, **Side-by-Side Plan Diff (`:diffsplit`)**, AutoTrace (E-Rows vs A-Rows + `V$MYSTAT`), and Real-Time SQL Monitor (license-gated).
- [ ] Build `jdwp_dap.py` + `dap/plsql.lua` for `nvim-dap` PL/SQL debugging (`Compile for Debug`, breakpoints, stepping, watches, `:SuperSql debug-doctor`).
- [ ] Implement executable SQL Notebooks (`.sqlnb` + Markdown cells with ASCII charting).
- [ ] Ship `supersql-mcp`, SQLcl MCP helper, and native `super-harness.nvim` context bridge (`<leader>QI`).

---

## 9. Quality Standards, Performance Budget, Security & Testing Strategy

1. **Zero-Compromise Performance Invariants (Snappy Snacks UI)**:
   - **0ms Startup Tax**: Lazy-loaded on `ft`/`cmd`/`<leader>Q*`; `supersql-daemon` spawns lazily on first SQL command.
   - **Zero UI-Thread Blocking**: All Snacks.picker / Telescope / Schema Explorer / `blink.cmp` / execution flows run 100% asynchronously via `rpc.request` (no `vim.wait` stalls on the UI loop).
   - **Two-Tier Cache + Pre-Warm (`core/cache.lua` + `catalog.py`)**: Lua L1 stale-while-revalidate cache with in-flight request coalescing + background daemon pre-warm on `session/connect` (`tables` + `foreign_keys`) so pickers & IntelliSense open in **< 1ms**.
   - **Fast Oracle Dictionary Paths**: Uses `USER_TABLES`/`USER_TAB_COLUMNS`/`USER_OBJECTS` whenever browsing the active user's schema (10–50× faster than `ALL_*` privilege-checked views on large enterprise Oracle DBs).
   - **Viewport-Only Grid Rendering**: Ephemeral `nvim_set_decoration_provider` highlights only visible lines + O(1) sampled column widths, keeping 10k+ row result buffers buttery smooth.
2. **Security by Design**:
   - Never persist plaintext passwords to disk or write credentials / `EchoMode.HIDDEN` substitutions to logs.
   - Isolated `0700` runtime directory for extracted Cloud Wallet files, wiped cleanly on daemon exit.
   - All cell edits and dictionary queries use strict bind variables (zero SQL injection).
   - `supersql-mcp` defaults to **read-only mode** with explicit opt-in before exposing write tools to AI agents.
2. **Reliability & Hot-Reload**:
   - Automatic daemon crash recovery without blocking Neovim's UI loop.
   - Clean `:SuperSqlReload` unloading Lua modules and shutting down child workers cleanly.
3. **Automated Test Suite**:
   - **Python unit tests (`pytest`)**: SQL/PLSQL statement splitting (`q'[...]'`, nested `BEGIN/END`, triggers, comments), Oracle `SQL_ID` verification, bind/substitution extraction, `tnsnames.ora` parser, and `~/.DBTools` schema parsing.
   - **Neovim headless specs (`tests/run_tests.sh`)**: Mock JSON-RPC daemon verifying `@oracle/sql-developer-api` parity, grid pagination & staged edits, `super-datatables.nvim` adapter contract, PROD guardrails, `supersql://` virtual buffer diagnostics, and autocmd payloads.
   - **Live Integration Tests (`docker/`)**: Ready-to-run `docker/docker-compose.yml` powered by `gvenzl/oracle-free:23-slim-faststart` (~15s boot) pre-seeded with `docker/init/01_seed_schema.sql` (HR/Orders relational tables, FKs, native 23ai `JSON` + `CLOB`, views, triggers, `ORDER_PKG` with `SYS_REFCURSOR` + `DBMS_OUTPUT`, and an intentionally invalid procedure for `USER_ERRORS` diagnostics testing).
