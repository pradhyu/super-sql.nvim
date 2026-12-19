# super-sql.nvim
### Multi-Database SQL Developer & PL/SQL IDE for Neovim (Oracle, PostgreSQL, MySQL/MariaDB & SQLite)

> **Vision**: Bring the complete power of **Oracle SQL Developer Extension for VS Code** ([`oracle/sql-developer-vscode`](https://github.com/oracle/sql-developer-vscode), v25.x–26.x) natively into Neovim—built directly on top of Oracle's official extension API & domain model (`@oracle/sql-developer-api` v25.2.0), powered by a fast **Pluggable Multi-Database Python Daemon** (`python-oracledb` Thin Mode, `psycopg` 3, `pymysql`, stdlib `sqlite3`, plus optional `sqlcl` Script Runner), designed from day one around purpose-built Neovim workflows (**Snacks.picker / Telescope fuzzy pickers**, **vivid async SQL Explorer + `neo-tree.nvim` source**, **clickable `▶` Play Button gutter**, **Multi-Tab Rainbow DataTable Viewer**, **5-Tab Table Browser**, **collapsible inline query outcomes**, **Oracle `.sqlnb` Notebooks**, and **on-demand / hybrid schema IntelliSense**), and seamlessly integrated with `super-datatables.nvim`, `super-json.nvim`, and `super-harness.nvim`.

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
| - Pluggable Dialects:                      |  | - Persistent `sql /nolog` PTY/worker           |
|   • Oracle (python-oracledb Thin/Thick)    |  | - Full SQL*Plus / SQLcl scripting:             |
|   • PostgreSQL (psycopg 3 + RAISE NOTICE)  |  |   @, @@, SET, SPOOL, LOAD, DDL, INFO,          |
|   • MySQL/MariaDB (pymysql)                |  |   LIQUIBASE, FORMAT, APEX, CTAS                |
|   • SQLite (stdlib sqlite3)                |  | - Shared `~/.DBTools/connections.json`         |
| - Persistent Session Pool & Txn Tracking   |  | - Native SQLcl MCP Server (`sql -mcp`)         |
| - Server-Side Paginated Cursors            |  +-----------------------+------------------------+
| - SQL Lexer/Parser (`prepareSql` + SQL_ID) |                          |
| - Cached Data Dictionary & Catalog Graph   |                          |
| - AES-256-GCM Encrypted Credential Vault   |                          |
| - Dialect Error Enrichment & Explain Plan  |                          |
+----------------------+---------------------+                          |
                       |                                                |
                       +------------------------+-----------------------+
                                                v
                    +-------------------------------------------------------+
                    |  Oracle (12c-23ai) | PostgreSQL | MySQL/MariaDB | SQLite  |
                    |  Basic / TNS / Cloud Wallet / SSL / Local SQLite File     |
                    +-------------------------------------------------------+
```

### 4.1 Why Pluggable Multi-Database + Dual-Engine?
- **Primary Engine (`supersql-daemon` in Python 3)** handles **95% of interactive work** with sub-50ms warm latency and zero Instant Client / JVM dependencies across **Oracle** (`python-oracledb` Thin Mode), **PostgreSQL** (`psycopg` 3), **MySQL / MariaDB** (`pymysql`), and **SQLite** (stdlib `sqlite3`): DQL queries, server-side paginated cursors, all 29 Oracle bind types (`OUT`, `REFCURSOR`, `CLOB`/`BLOB`, `JSON`, `XML`) + safe `:bind` → `%(bind)s` translation for PG/MySQL, `DBMS_OUTPUT` & PG `RAISE NOTICE`, transactional DML, schema tree browsing, LSP completion metadata, Explain Plan, and PL/SQL compile/error fetching.
- **Secondary Engine (`sqlcl`)** activates transparently for Oracle when `engine = "auto"` detects SQL*Plus/SQLcl directives (`@`, `@@`, `SPOOL`, `SET`, `LOAD`, `LIQUIBASE`, `INFO`, `DDL`, `APEX`, `CTAS`) or when explicitly invoked via `:SuperSql run-sqlcl`.
- **Zero-Config Bootstrap**: On first run (or `:SuperSql bootstrap`), `super-sql.nvim` creates an isolated Python virtualenv at `vim.fn.stdpath("data") .. "/super-sql/venv"` (using `uv` if available, else `python3 -m venv`) and installs `oracledb`, `cryptography`, `psycopg[binary]`, and `pymysql`, with full driver diagnostics in `:checkhealth super_sql`.

### 4.2 Query Execution & Cancellation Lifecycle

```mermaid
sequenceDiagram
    participant User as Neovim Worksheet
    participant Lua as super-sql.nvim (Lua)
    participant Daemon as supersql-daemon (Python)
    participant DB as Database (Oracle/PG/MySQL/SQLite)

    User->>Lua: Run Statement (<leader>or / <C-CR> / Click ▶)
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
    alt User Presses <leader>ox (Cancel)
        User->>Lua: Cancel Request
        Lua->>Daemon: rpc: query/cancel { session_id, req_id }
        Daemon->>DB: dialect.cancel(conn) (OOB Break / Interrupt)
        DB-->>Daemon: Query cancelled
    end
    DB-->>Daemon: Rows + Metadata + DBMS_OUTPUT/NOTICE + Txn Status
    Daemon-->>Lua: ResultSetHandle (cursor_id, rows, metadata, has_more, elapsed_ms)
    Lua->>User: Render Multi-Tab Result Grid + Collapsible Inline Result (<leader>oz)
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

### Pillar II: SQL Worksheets, Play Gutter, Per-File Datasources, Collapsible Inline Outcomes & Script Execution

1. **Worksheet Lifecycle & Per-File Datasource Binding**:
   - Any `.sql`, `.plsql`, or `.sqlnb` buffer attaches to an independent datasource (Oracle, PostgreSQL, MySQL, or SQLite) via **Telescope** (`:SuperSql datasource` / `<leader>oa`) or opens fresh via `:SuperSql worksheet [conn]` (`<leader>on`).
   - **Per-File Binding Persistence (`core/file_bindings.lua`)**: Automatically remembers the selected datasource per file path across sessions (`file_bindings.json`) and honors explicit `-- @connection: <conn_id>` header directives (`<C-w>` inside Telescope).
   - **Session Modes**: `per_worksheet` (isolated `ConnectionSession` per worksheet so long queries never block browsing) or `shared` (connection's primary session).
   - **Live Worksheet Winbar**: `󰆼 [ORA:DEV] Local Oracle 23ai Docker@DEV_USER` / `󰆼 [PG:DEV] Local Postgres@public │ TXN:2*`.

2. **Pure-Lua Statement Splitter (`core/statement.lua`) & Clickable `▶` Play Button Gutter (`ui/gutter.lua`)**:
   - Sub-0.2ms pure-Lua scanner locates every `;`-terminated SQL statement and `/`-terminated PL/SQL block (respecting `--`, `/*...*/`, `'...'`, `"..."`, and Oracle `q'[...]'` quotes).
   - Places a clickable **`▶` Play Button sign** in the gutter on the start line of every statement/cell — left-click `▶`, press `<C-CR>`, or press `<leader>or` to execute only that query, with live status icons (`⏳` running, `✓` ok, `✗` error).
   - Daemon `prepareSql` classifies statement (`SuperSqlStatementType`), computes Oracle's canonical 13-char **`SQL_ID`**, extracts `:bind_vars` & `&`/`&&`/`ACCEPT` substitutions, and opens a Vim-editable Bind/Substitution modal pre-filled from session memory.

3. **Execution Modes & Collapsible Inline Query Outcomes (`ui/inline_result.lua`)**:
   - **Run Statement (`<leader>or` / `<C-CR>` / Click `▶`)**: Executes statement at cursor or visual selection -> appends a closable tab in the bottom Multi-Tab Result Grid AND optionally renders a **collapsible inline virtual-lines outcome** right beneath the query (zero edits to the file on disk!).
   - **Collapsible Inline Outcomes (`<leader>oz` collapse/expand, `<leader>ov` toggle ON/OFF)**: Inspect multiple query outputs right inside the buffer; fold any result down to a compact `▸ ✓ 5 rows · 12ms` summary pill.
   - **Run Script (`<leader>os`)**: Runs full buffer/selection sequentially. Auto-routes Oracle SQL*Plus/SQLcl directives (`@`, `@@`, `SET`, `SPOOL`, `LOAD`, `LIQUIBASE`, `INFO`, `DDL`, `APEX`) to the **SQLcl Engine**, or runs pure SQL/PLSQL blocks natively with per-statement timing and exact error line mapping.
   - **Cancel In-Flight Query (`<leader>ox`)**: Issues out-of-band cancel (`connection.cancel()` / `conn.interrupt()`) without killing the session.
   - **Transaction & Session Controls**: `:SuperSql commit` (`<leader>oc`), `:SuperSql rollback` (`<leader>ob`), `DBMS_OUTPUT` / PostgreSQL `RAISE NOTICE` viewer, and `ALTER SESSION SET CURRENT_SCHEMA`.

---

### Pillar III: Result Data Grid, `super-datatables.nvim` Bridge & Safe Transactional Editing

`super-sql.nvim` provides a two-tier result presentation layer designed specifically for the `super-*.nvim` suite:

1. **Built-in Multi-Tab Standalone Virtual Data Grid (`lua/super_sql/ui/grid.lua`)**:
   - Zero external plugin dependencies; streams pages lazily from live daemon cursors (`pageSize = 100` default) via `ResultSet.has_next()` / `next()`.
   - **Multi-Tab Closable Bottom Results**: Each query run appends a tab (`1:EMPLOYEES × │ 2:DEPARTMENTS ×`); switch with `1`–`9` / `]t` / `[t` or mouse click, close active tab with `x` or click `×`, close all with `q`.
   - **Rich Visual Modes (viewport-only `nvim_set_decoration_provider`)**: 10-color **Rainbow Columns (`gr`)**, **Zebra Row Banding (`gz`)**, **Numeric Quantile Heatmaps (`gm`)**, **ASCII ↔ UI border toggle (`gA`)**, and 4 border themes (`gB`: `unicode` / `rounded` / `heavy` / `ascii`), plus an interactive **`?` Cheatsheet** overlay.
   - Cell/column navigation (`<Tab>`/`<S-Tab>`/`H`/`L`), **Single-Record Vertical Card (`K` / `v`)**, **Two-Row Vertical Diff (`m`/`=`)**, **Live Column Aggregates (`A`)**, **Pin/Hide Columns (`gp`/`gh`)**, **Column Filters (`f` / `fv` / `fx` / `/`)**, and **Column Sort (`s`/`S` or click column header)**.
   - **Staged Transactional Cell Editing (Roadmap / Table `ROWID` Queries)**:
     - Edit cells (`e`), stage new `INSERT` row (`o`), or stage `DELETE` row (`dd`) with dirty extmark highlights (`SuperSqlCellDirty`), preview SQL (`p`), apply (`w`), then explicit `<leader>oc` (`COMMIT`) or `<leader>ob` (`ROLLBACK`).
   - **Rich Copy & Export**: `y` (yank cell), `Y` (yank row/selection with headers), `gt` (Multi-Style Export: Markdown / CSV / JSON / SQL `INSERT` / ASCII).

2. **First-Class `super-datatables.nvim` Integration (`integrations/super_datatables.lua`)**:
   - When `super-datatables.nvim` is installed (`ui.grid.prefer_datatables = true` or press `gD` in any result grid), `super-sql.nvim` exposes an **`OracleResultBackend`** conforming to `super-datatables.nvim`'s backend contract (`query_page`, `column_stats`, `value_frequencies`, `summarize`, `export`, `update_cell`, `save_edits`, `close`)—or hands off a result snapshot into DuckDB—instantly unlocking:
     - 10-color Rainbow Columns (`gr`), Zebra Rows (`gz`), Numeric Quantile Heatmaps (`gm`), and 4 border themes (`gB`).
     - Pin/hide columns (`gp`/`gh`), AutoFilter checklist (`f`), Value Frequency histograms (`gv`), `SUMMARIZE` dataset profiles (`gs`), local DuckDB SQL slicing (`gq`/`gQ`), and Multi-Style Text Table export (`gt`, `ym`, `ya`, `yu`).
   - **First-Class `super-json.nvim` Integration**: Pressing `<CR>` on a `JSON` / `CLOB` (JSON) / `JSON-Relational Duality View` cell opens a syntax-highlighted inspector float—or delegates to `super-json.nvim` (AST Tree Explorer / `jq` Playground / Schema Validation) when installed.

---

### Pillar IV: Purpose-Built Neovim Navigation (`neo-tree` Source, `telescope` Pickers) & Live `supersql://` Workspace

Instead of bolting on an unfamiliar GUI sidebar, `super-sql.nvim` leans into Neovim's idiomatic navigation primitives—**`neo-tree.nvim`** for hierarchical exploration and **`telescope.nvim`** (with `snacks.picker` / `vim.ui.select` fallback) for fast fuzzy database, table, and column selection:

1. **Vivid Async SQL Explorer (`ui/tree.lua`) & Native `neo-tree.nvim` Source (`lua/neo-tree/sources/super_sql/`)**:
   - Toggle via `<leader>oo` (`:SuperSql tree`) or full 3-pane IDE via `<leader>oi` (`:SuperSql ide`); registers `super_sql` as a native `neo-tree` source (`:Neotree super_sql`) when `neo-tree.nvim` is installed, and uses the high-contrast async built-in Explorer (`ui/tree.lua`) with **full mouse support** (Left-Click expand, Double-Click browse table, Right-Click context menu `m`, `?` cheatsheet) otherwise.
   - **Multi-DB Hierarchy** (lazy-loaded per node expansion with `[ORA:DEV]` / `[PG:DEV]` / `[MYSQL:DEV]` / `[SQLITE:DEV]` dialect & env badges):
     - **Connections & Folders** -> **Schemas** -> `Tables & Views` -> **`Columns` (`PK` / `FK` / data type badges)**, and `PL/SQL & Objects` (Packages, Procedures, Functions, Triggers, Views).
   - **Quick Explorer Keys**: `b` / Double-Click open 5-Tab Table Browser, `g` open Data Grid (dialect-aware `FETCH FIRST 100 ROWS ONLY` or `LIMIT 100`), `i` insert `SELECT`, `m` / Right-Click context menu, `a` add connection, `?` cheatsheet, `q` close.

2. **Unified Async Pickers (`snacks.picker` primary + `telescope.nvim` extension `telescope.load_extension("super_sql")`)**:
   - Purpose-built fuzzy pickers with **live syntax-highlighted previewers** and **multi-select (`<Tab>`)** support (auto-routes `snacks.picker` → `telescope` → `vim.ui.select`, with Telescope explicitly used for per-file datasource selection on `<leader>oa`):
     - **Per-File Datasource / Connection Picker (`:SuperSql datasource` / `<leader>oa`)**: Fuzzy-search saved Oracle, PostgreSQL, MySQL, and SQLite connections (`[ORA:DEV]`, `[PG:DEV]`, `[MYSQL:DEV]`, `[SQLITE:DEV]`); actions: `<CR>` attach & remember per file, `<C-r>` attach + immediately run statement, `<C-w>` pin `-- @connection:` header directive, `<C-n>` open new worksheet.
     - **Table & Schema Object Picker (`:SuperSql pick tables` / `<leader>ot`, `:SuperSql pick objects` / `<leader>of`)**: Fuzzy-find tables, views, packages, procedures, and functions; **live previewer** renders columns (`NAME | TYPE | PK/FK | NULLABLE`), row count, and comments. Actions: `<CR>` insert name, `<C-g>` open Data Grid (dialect-aware), `<C-c>` drill straight into Column Picker, `<C-s>` insert `SELECT`, `<C-l>` open `supersql://` DDL.
     - **Context-Aware Column Picker (`:SuperSql pick columns` / `<leader>ok`)**: Automatically detects referenced tables & aliases in the SQL statement under cursor and scopes fuzzy search to their columns; supports `<Tab>` multi-select (`<CR>` insert comma-separated list, `<C-w>` insert `WHERE`, `<C-j>` auto-generate FK `JOIN ... ON`).
     - **SQL History Picker (`:SuperSql history` / `<leader>oh`)** & **Snappy Action Hub (`:SuperSql hub` / `<leader>om`)**: Syntax-highlighted SQL preview with connection, `SQL_ID`, elapsed ms, and row count.

3. **SQL Developer-Style 5-Tab Table Browser (`ui/inspector.lua`)**:
   - Interactive floating tabbed inspector (`1`–`5`, `<Tab>`/`<S-Tab>`, or mouse-click tab headers):
     - **`[1] Columns`**: Column names, data types, `PK`/`FK` badges, nullability, comments.
     - **`[2] Data`**: Inline dialect-aware `SELECT *` sample (`gA` ASCII/UI toggle, `G` pop-out into full Rainbow/Filter/Sort DataTable Grid).
     - **`[3] Constraints`**: Reverse-engineered Primary Keys, Foreign Keys, Unique, Check constraints & Indexes.
     - **`[4] SQL (DDL)`**: Reverse-engineered `CREATE TABLE` / `SHOW CREATE TABLE` / `DBMS_METADATA.GET_DDL` (`y` yank, `e` open in worksheet).
     - **`[5] ERD`**: Live Mermaid `erDiagram` generated from foreign keys.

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
     - **`"hybrid"` (Default)**: Stays completely quiet during normal prose/keyword typing; activates schema-aware completion automatically on explicit semantic triggers (`.` after schema/table/alias/package, `:` for binds, or `JOIN ` for FK joins) and on manual request (`<C-Space>` / `<C-x><C-o>`). Pairs naturally with `<leader>ot` / `<leader>ok` pickers for rapid multi-column authoring.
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

1. **Explain Plan (`<leader>oe`)**:
   - Executes dialect-native plan (`EXPLAIN PLAN` + `DBMS_XPLAN.DISPLAY` on Oracle, `EXPLAIN (VERBOSE, COSTS)` on PostgreSQL, `EXPLAIN FORMAT=TREE` on MySQL, `EXPLAIN QUERY PLAN` on SQLite).
   - **Plan Snapshot & `:diffsplit` Plan Diff (`P` pin / `D` diff)**: Pin Plan A, adjust query/index/hint, run Plan B, and compare both plans side-by-side in Neovim!

2. **AutoTrace (`<leader>oA`)** *(Roadmap)*:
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
   - Persistent execution log (`stdpath("data") .. "/super-sql/history.jsonl"`) capturing SQL, connection, timestamp, elapsed ms, row count, `SQL_ID`, and error status.
   - Fuzzy history search (`<leader>oh`).

3. **AI / MCP & `super-harness.nvim` Integration**:
   - **One-Key Send to `super-harness.nvim` (`<leader>op`)**: Packages the active SQL statement, exact error (`cause`/`action`), referenced tables' DDL, and latest Explain Plan into a structured Markdown payload and sends it straight to your active `super-harness.nvim` session.
   - **SQLcl MCP / `supersql-mcp` Bridge** *(Roadmap)*: Read-only-by-default stdio MCP server for CLI agents.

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
├── README.md                           <-- Feature guide + 7 live screenshots
├── SPEC.md                             <-- You are here
├── docs/
│   └── screenshots/                    <-- Live IDE, 5-tab Browser, Snacks Picker & Grid PNGs
├── examples/
│   ├── demo.sql                        <-- Interactive demo worksheet
│   └── demo.sqlnb                      <-- Oracle SQL Developer .sqlnb notebook example
├── docker/                             <-- Local multi-DB test stack (Oracle 23ai, Postgres 17, MySQL 8.4)
│   ├── docker-compose.yml              <-- oracle-free + postgres + mysql services
│   ├── init/01_seed_schema.sql         <-- Oracle 23ai seed schema (tables, FKs, JSON, PL/SQL, invalid proc)
│   ├── init-postgres/01_seed.sql       <-- PostgreSQL 17 seed schema (JSONB, FKs, PL/pgSQL RAISE NOTICE)
│   ├── init-mysql/01_seed.sql          <-- MySQL 8.4 seed schema (InnoDB, JSON, FKs, views)
│   └── README.md                       <-- Quick start, credentials, reset & verify guide
├── plugin/
│   └── super_sql.lua                   <-- :SuperSql, :SuperSqlReload, supersql:// & *.sqlnb autocmds
├── bin/
│   └── supersql-daemon                 <-- Launcher resolving managed venv / system python3
├── python/
│   └── supersql_daemon/                <-- Pluggable Multi-DB Daemon (Python 3)
│       ├── pyproject.toml              <-- oracledb, cryptography, psycopg[binary], pymysql
│       ├── __main__.py                 <-- Framed JSON-RPC 2.0 stdio server
│       ├── rpc.py                      <-- Async dispatcher, cancel tokens, framing
│       ├── sessions.py                 <-- Persistent multi-DB session pool, dialect router & txn tracker
│       ├── dialects/                   <-- Pluggable DB dialect adapters
│       │   ├── __init__.py             <-- Registry & driver version probing
│       │   ├── base.py                 <-- BaseDialect, :bind -> %(bind)s translator, Mermaid ERD builder
│       │   ├── oracle_dialect.py       <-- Oracle Thin/Thick adapter (python-oracledb)
│       │   ├── postgres_dialect.py     <-- PostgreSQL adapter (psycopg 3 + RAISE NOTICE)
│       │   ├── mysql_dialect.py        <-- MySQL/MariaDB adapter (pymysql + SHOW CREATE)
│       │   └── sqlite_dialect.py       <-- SQLite adapter (stdlib sqlite3 + PRAGMA)
│       ├── auth.py                     <-- Basic, TNS, Wallet.zip, proxy, SYSDBA/SYSOPER
│       ├── vault.py                    <-- AES-256-GCM + scrypt encrypted password vault
│       ├── dbtools_store.py            <-- Multi-DB connection store + ~/.DBTools/connections.json import
│       ├── prepare.py                  <-- SQL/PLSQL splitter, SQL_ID hash, :bind & &subst parser
│       ├── executor.py                 <-- Streaming cursors, 29 Oracle bind types, /*csv*/ hints
│       ├── sqlcl_bridge.py             <-- Secondary Engine: SQLcl script runner
│       ├── catalog.py                  <-- Cached Oracle USER_*/ALL_* dictionary, FK graph, deps, ERD
│       └── errors.py                   <-- ORA-xxxxx line/col + cause/action enrichment
├── tests/
│   ├── run_tests.sh                    <-- Headless Neovim Lua + pytest runner
│   ├── lua/test_super_sql_spec.lua     <-- 11 headless Neovim specs (API, grid, gutter, notebook, live RPC)
│   └── python/                         <-- 15 pytest specs (vault, prepare, store, dialects + live SQLite)
└── lua/
    ├── neo-tree/
    │   └── sources/super_sql/          <-- Native neo-tree.nvim Database/Schema/Column source
    │       ├── init.lua
    │       ├── commands.lua
    │       ├── components.lua
    │       └── defaults.lua
    ├── telescope/
    │   └── _extensions/super_sql.lua   <-- :Telescope super_sql {connections,tables,columns,objects,history}
    └── super_sql/
        ├── init.lua                    <-- setup(), reload(), command router & execution flows
        ├── config.lua                  <-- Options normalization & zero-Shift <leader>o* defaults
        ├── health.lua                  <-- :checkhealth super_sql (all 4 DB drivers + vault)
        ├── api/                        <-- 1:1 mirror of @oracle/sql-developer-api v25.2.0
        │   ├── types.lua
        │   ├── connections.lua         <-- Connections, Connection, ConnectionSession, ResultSet
        │   └── worksheets.lua          <-- Worksheets, Worksheet, registerCommand, events
        ├── rpc/
        │   ├── client.lua              <-- vim.uv stdio JSON-RPC client & crash recovery
        │   └── bootstrap.lua           <-- Managed venv auto-installer (oracledb, psycopg, pymysql, cryptography)
        ├── core/
        │   ├── state.lua               <-- Active connections, worksheet bindings, txn state
        │   ├── cache.lua               <-- Lua L1 stale-while-revalidate cache + coalescing
        │   ├── statement.lua           <-- Pure-Lua statement splitter + dialect-aware SQL helpers
        │   ├── file_bindings.lua       <-- Per-file remembered datasource + `-- @connection:` directive
        │   ├── safety.lua              <-- PROD guardrails, read-only lock, confirm dialogs
        │   ├── virtual_fs.lua          <-- supersql:// BufReadCmd / BufWriteCmd + USER_ERRORS
        │   ├── history.lua             <-- Persistent JSONL query history & auto-saved scratchpads
        │   └── notebook.lua            <-- Oracle .sqlnb JSON round-trip & executable cell engine
        ├── lsp/
        │   ├── intellisense.lua        <-- Hybrid / on-demand / auto alias & FK-join completion
        │   ├── blink_source.lua        <-- Native async blink.cmp completion provider
        │   └── diagnostics.lua         <-- Inline ORA/PG/MySQL & PL/SQL compiler diagnostics
        ├── integrations/
        │   ├── super_datatables.lua    <-- Bridge to super-datatables.nvim
        │   └── super_harness.lua       <-- Send query/error/DDL/plan to super-harness.nvim (<leader>op)
        └── ui/
            ├── highlights.lua          <-- Vivid explorer, gutter, rainbow grid & inline highlight groups
            ├── ide.lua                 <-- 3-pane Snappy SQL IDE workspace (:SuperSql ide / <leader>oi)
            ├── demo.lua                <-- Zero-setup interactive UI demo (:SuperSql demo)
            ├── tree.lua                <-- Vivid async SQL Explorer with mouse & ? cheatsheet
            ├── gutter.lua              <-- Clickable ▶ Play Button gutter & live run status signs
            ├── inline_result.lua       <-- Collapsible virt_lines inline query outcomes (<leader>oz/<leader>ov)
            ├── grid.lua                <-- Multi-Tab Rainbow/Zebra/Heatmap/ASCII-UI DataTable Viewer
            ├── inspector.lua           <-- 5-Tab Table Browser (Columns/Data/Constraints/DDL/ERD)
            ├── binds.lua               <-- Interactive Bind & Substitution prompt modal
            ├── plan.lua                <-- Explain Plan & :diffsplit Plan Diff
            ├── conn_form.lua           <-- Multi-DB Connection Wizard (Oracle/PG/MySQL/SQLite) + Vault
            ├── picker.lua              <-- Unified async picker (snacks.picker -> telescope -> vim.ui.select)
            └── statusline.lua          <-- Lualine / winbar component ([ORA:DEV], [PG:DEV], [MYSQL:DEV], [SQLITE:DEV])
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
    inline_results = true,          -- render collapsible virtual result right below each executed query
    inline_max_rows = 10,           -- max rows shown inline before truncating (full set in bottom grid)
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
    super_harness = true,           -- enable <leader>op context push to super-harness.nvim
  },

  -- UI layout & navigation providers
  ui = {
    explorer = "auto",              -- "auto" (neo-tree if installed, else async built-in) | "neo-tree" | "builtin"
    picker = "auto",                -- "auto" (snacks.picker -> telescope -> vim.ui.select) | "snacks" | "telescope" | "select"
    tree = { position = "left", width = 36 },
    results = { position = "bottom", height = 0.35 },
    grid = {
      border_style = "unicode",     -- "unicode" | "rounded" | "heavy" | "ascii"
      rainbow_columns = true,       -- 10-color Rainbow Columns (toggle with `gr`)
      zebra_rows = true,            -- Zebra Row Banding (toggle with `gz`)
      heatmap = false,              -- Numeric Quantile Heatmap (toggle with `gm`)
    },
    border = "rounded",
  },

  -- Schema LSP & On-Demand IntelliSense
  lsp = {
    enabled = true,
    intellisense_mode = "hybrid",   -- "hybrid" (trigger chars + on-demand) | "on_demand" (manual only) | "auto"
    completion_source = "auto",     -- "auto" | "blink" | "cmp" | "omnifunc"
    fk_join_suggestions = true,     -- suggest JOIN ... ON clauses from foreign keys
    catalog_cache_ttl_sec = 300,
    formatter = "sqlcl",            -- "sqlcl" | "sqlfluff" | "none"
  },

  -- Default keymaps (zero-Shift lowercase <leader>o* prefix; conflict-free with LazyVim,
  -- <leader>a* harness, <leader>d* debug, <leader>s* search; set prefix or keys to customize)
  keymaps = {
    enabled = true,
    prefix = "<leader>o",
    open_ide = "<leader>oi",          -- Toggle 3-pane Snappy SQL IDE workspace
    open_hub = "<leader>om",          -- Open Snappy SQL IDE Action Hub (Snacks)
    toggle_tree = "<leader>oo",       -- Toggle SQL Explorer sidebar (or Neo-tree source)
    worksheet_new = "<leader>on",     -- Open new SQL Worksheet
    pick_connection = "<leader>oa",   -- Telescope: Pick / attach datasource for current file
    pick_table = "<leader>ot",        -- Pick table/view (live cols preview, <C-c> -> columns)
    pick_columns = "<leader>ok",      -- Multi-select columns for active query/table
    find_object = "<leader>of",       -- Fuzzy search all schema objects
    run_statement = "<leader>or",     -- Run statement / notebook cell under cursor (also <C-CR> / click ▶)
    run_script = "<leader>os",        -- Run entire buffer / selection as script
    cancel = "<leader>ox",            -- Cancel running query (OOB break)
    explain_plan = "<leader>oe",      -- Explain Plan (+ P pin / D diffsplit)
    autotrace = "<leader>oA",         -- AutoTrace (roadmap)
    commit = "<leader>oc",            -- COMMIT active session
    rollback = "<leader>ob",          -- ROLLBACK active session
    history = "<leader>oh",           -- Fuzzy search SQL history
    open_datatables = "<leader>od",   -- Open active ResultSet in super-datatables.nvim
    send_to_agent = "<leader>op",     -- Send query/error/DDL/plan to super-harness.nvim
    toggle_inline_fold = "<leader>oz",-- Collapse/expand inline virtual result under cursor
    toggle_inline_mode = "<leader>ov",-- Toggle inline virtual results ON/OFF
    trigger_intellisense = "<C-Space>", -- Explicitly invoke schema IntelliSense in Insert mode
  },
})
```

### 7.2 User Commands (`:SuperSql ...`)

| Command | Action |
| :--- | :--- |
| `:SuperSql ide` / `hub` / `demo` | Toggle 3-pane SQL IDE (`<leader>oi`), open Action Hub (`<leader>om`), or launch zero-DB interactive demo |
| `:SuperSql connect [name]` / `attach [conn]` | Connect or attach a saved Oracle/PostgreSQL/MySQL/SQLite datasource to the current buffer |
| `:SuperSql datasource` (`<leader>oa`) | Open Telescope per-file datasource picker (`<CR>` attach, `<C-r>` attach+run, `<C-w>` pin `-- @connection:`) |
| `:SuperSql connection [add\|import-dbtools]` | Launch multi-DB connection wizard (with encrypted vault) or import `~/.DBTools/connections.json` |
| `:SuperSql vault [status\|unlock\|lock\|rotate-key]` | Manage encrypted password vault (`AES-256-GCM`) |
| `:SuperSql worksheet [conn]` | Create a new SQL worksheet attached to a datasource |
| `:SuperSql run` / `run-script` / `run-sqlcl` / `cancel` | Execute statement/cell, full script, SQLcl command, or cancel in-flight query |
| `:SuperSql inline [toggle\|collapse\|collapse-all\|expand-all\|clear]` | Control collapsible inline virtual-lines query outcomes |
| `:SuperSql notebook [run-all\|add-sql\|add-md\|demo\|new]` | Execute and author Oracle SQL Developer `.sqlnb` notebooks |
| `:SuperSql commit` / `rollback` | Explicit session `COMMIT` (`<leader>oc`) / `ROLLBACK` (`<leader>ob`) |
| `:SuperSql tree` / `pick [connections\|tables\|columns\|objects\|history]` | Toggle SQL Explorer (`<leader>oo`) or launch async fuzzy pickers |
| `:SuperSql inspect <table>` / `erd [table]` | Open 5-Tab Table Browser or Mermaid ERD viewer |
| `:SuperSql search-source <pat>` / `invalid-objects` | Grep PL/SQL & function source or list invalid objects |
| `:SuperSql datatables` / `send-agent` | Open ResultSet in `super-datatables.nvim` (`<leader>od`) or send context to `super-harness.nvim` (`<leader>op`) |
| `:SuperSql explain` / `explain-diff` | Run dialect-native Explain Plan (`<leader>oe`) or `:diffsplit` against pinned plan |
| `:SuperSql history` / `bootstrap` / `daemon-restart` | Search SQL history (`<leader>oh`), bootstrap Python venv, or restart daemon |
| `:SuperSqlReload` / `:SuperSql reload` | Hot-reload plugin Lua modules and restart daemon cleanly |

---

## 8. Implementation Milestones & Roadmap

### Phase 1: Core Engine, Multi-DB Dialects & `@oracle/sql-developer-api` Foundation
- [x] Bootstrap `supersql-daemon` (Python 3 + `python-oracledb` Thin Mode + `psycopg` 3 + `pymysql` + stdlib `sqlite3`) with framed JSON-RPC 2.0 over `vim.uv` stdio and managed venv auto-setup (`:checkhealth super_sql`).
- [x] Implement multi-DB connection store, **AES-256-GCM encrypted password vault (`vault.py`)** + OS keyring auto-unlock/passphrase lock, `tnsnames.ora` parser, Cloud `Wallet.zip` loader, and `~/.DBTools/connections.json` importer.
- [x] Ship local **Multi-Database Docker test stack (`docker/docker-compose.yml`: Oracle 23ai Free, PostgreSQL 17, MySQL 8.4 + seeded schemas)** for instant local dev & verification.
- [x] Implement `prepareSql()` lexer/splitter + pure-Lua statement scanner (`statement.lua`) with clickable `▶` Play Button gutter, 13-char `SQL_ID`, 29 Oracle `BindDataType`s + `:bind` → `%(bind)s` translation, and `&`/`&&`/`ACCEPT` substitutions.
- [x] Implement Lua public API (`api/connections.lua`, `api/worksheets.lua`) mirroring `@oracle/sql-developer-api` v25.2.0 + `User` autocmds.
- [x] Implement Worksheet attachment, per-file Telescope datasource binding (`file_bindings.lua`), collapsible inline query outcomes (`inline_result.lua`), Run Statement/Script, OOB cancel, `DBMS_OUTPUT` / `RAISE NOTICE`, explicit `COMMIT`/`ROLLBACK`, PROD Safety Shield, and Bind/Substitution modal.

### Phase 2: Multi-Tab DataTable Viewer, 5-Tab Table Browser, Explorer & Async Pickers
- [x] Build vivid high-contrast async **SQL Explorer (`ui/tree.lua`)** with full mouse support (Left/Double/Right-click menus, `?` cheatsheet) + native **`neo-tree.nvim` source (`lua/neo-tree/sources/super_sql/`)**.
- [x] Build unified async **`snacks.picker`** + **`telescope.nvim` extension** for per-file **datasource/connection**, **table/object** (live column preview), **context-aware multi-select column**, and **history** selection.
- [x] Build **5-Tab Table Browser (`ui/inspector.lua`)** (`[1] Columns | [2] Data | [3] Constraints | [4] SQL (DDL) | [5] ERD`) with keyboard + mouse tab switching.
- [x] Build **Multi-Tab Virtual DataTable Viewer (`ui/grid.lua`)**: closable bottom result tabs, 10-color Rainbow Columns, Zebra Banding, Quantile Heatmaps, ASCII/UI borders, interactive `?` cheatsheet, column filters & sorting, pin/hide, vertical record card, two-row diff, live aggregates, and multi-style export.
- [x] Implement `integrations/super_datatables.lua` and `sqlcl_bridge.py` secondary Oracle engine.
- [ ] Implement staged transactional cell editing (`UPDATE`/`INSERT`/`DELETE` via `ROWID`/PK with SQL diff preview before apply/commit).

### Phase 3: Live `supersql://` PL/SQL IDE, On-Demand Schema IntelliSense & Utilities
- [x] Implement `supersql://` virtual filesystem (`BufReadCmd`/`BufWriteCmd`) with `:w` -> `CREATE OR REPLACE` + `USER_ERRORS` mapped to `vim.diagnostic`.
- [x] Build two-tier L1 + daemon catalog cache (`core/cache.lua`, `catalog.py`, `dialects/*.py`) and native async `blink.cmp` + hybrid/on-demand IntelliSense (`intellisense.lua`, `blink_source.lua`) with alias column & FK-join completion and inline error diagnostics.
- [x] Add persistent SQL history (`<leader>oh`), auto-saved worksheet scratchpads, magic format hints (`/*csv*/`, `/*json*/`, `/*insert*/`, `/*markdown*/`), `:SuperSql search-source`, `:SuperSql invalid-objects`, `:SuperSql erd`, and two-row diff.
- [ ] Add cross-connection `:SuperSql schema-diff`, `:SuperSql diff-db`, batch data importer, and DBA operational quick views (`locks`, `longops`, `recyclebin`).

### Phase 4: Performance Tuning, Notebooks, PL/SQL Debugging & AI / MCP
- [x] Implement Explain Plan & **Side-by-Side Plan Diff (`:diffsplit`)** (`<leader>oe`), Oracle **`.sqlnb` Notebook** round-trip (`notebook.lua`), and native **`super-harness.nvim` context bridge (`<leader>op`)**.
- [ ] Implement AutoTrace (E-Rows vs A-Rows + `V$MYSTAT`) and Real-Time SQL Monitor (license-gated).
- [ ] Build `jdwp_dap.py` + `dap/plsql.lua` for `nvim-dap` PL/SQL debugging (`Compile for Debug`, breakpoints, stepping, watches, `:SuperSql debug-doctor`).
- [ ] Ship standalone `supersql-mcp` & SQLcl MCP helper.

---

## 9. Quality Standards, Performance Budget, Security & Testing Strategy

1. **Zero-Compromise Performance Invariants (Snappy Snacks UI)**:
   - **0ms Startup Tax**: Lazy-loaded on `ft`/`cmd`/`*.sqlnb`/`<leader>o*`; `supersql-daemon` spawns lazily on first SQL command.
   - **Zero UI-Thread Blocking**: All Snacks.picker / Telescope / Schema Explorer / `blink.cmp` / execution flows run 100% asynchronously via `rpc.request` (no `vim.wait` stalls on the UI loop).
   - **Two-Tier Cache + Pre-Warm (`core/cache.lua` + `catalog.py`)**: Lua L1 stale-while-revalidate cache with in-flight request coalescing + background daemon pre-warm on `session/connect` (`tables` + `foreign_keys`) so pickers & IntelliSense open in **< 1ms**.
   - **Fast Oracle Dictionary Paths**: Uses `USER_TABLES`/`USER_TAB_COLUMNS`/`USER_OBJECTS` whenever browsing the active user's schema (10–50× faster than `ALL_*` privilege-checked views on large enterprise Oracle DBs).
   - **Viewport-Only Grid Rendering**: Ephemeral `nvim_set_decoration_provider` highlights only visible lines + O(1) sampled column widths, keeping 10k+ row result buffers buttery smooth.
2. **Security by Design**:
   - Never persist plaintext passwords to disk or write credentials / `EchoMode.HIDDEN` substitutions to logs.
   - Isolated `0700` runtime directory for extracted Cloud Wallet files, wiped cleanly on daemon exit.
   - All dictionary queries use strict bind variables (zero SQL injection).
3. **Reliability & Hot-Reload**:
   - Automatic daemon crash recovery without blocking Neovim's UI loop.
   - Clean `:SuperSqlReload` unloading Lua modules and shutting down child workers cleanly.
4. **Automated Test Suite (`tests/run_tests.sh`)**:
   - **Python unit & integration tests (`pytest`, 15 specs)**: Encrypted vault round-trip & tamper detection, SQL/PLSQL statement splitting (`q'[...]'`, nested `BEGIN/END`, comments), Oracle `SQL_ID` verification, bind/substitution extraction, `tnsnames.ora` & `~/.DBTools` parsing, `:bind` → `%(bind)s` translation, PG/MySQL error hints, and **live end-to-end SQLite execution** (binds, cursor pagination, catalog/PK/FK/DDL/ERD, explain, rollback, read-only enforcement).
   - **Neovim headless specs (11 specs)**: `@oracle/sql-developer-api` parity, multi-tab grid & filters/sorting/aggregates, L1 cache & `blink.cmp` provider, pure-Lua statement splitter & `▶` play gutter, per-file bindings, inline collapsible results, `.sqlnb` notebook round-trip, multi-DB SQL helpers, and live stdio JSON-RPC daemon ping across all 4 drivers (`oracle`, `postgres`, `mysql`, `sqlite`).
   - **Local Multi-DB Docker Stack (`docker/`)**: Ready-to-run `docker/docker-compose.yml` for **Oracle 23ai Free**, **PostgreSQL 17**, and **MySQL 8.4** with matching seeded relational schemas.
