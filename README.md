# super-sql.nvim

**Multi-Database SQL Developer & PL/SQL IDE for Neovim (Oracle, PostgreSQL, MySQL/MariaDB & SQLite)** — built on top of Oracle's official [`oracle/sql-developer-vscode`](https://github.com/oracle/sql-developer-vscode) domain model (`@oracle/sql-developer-api` v25.2.0), powered by a fast **Pluggable Multi-Database Python Daemon** (`python-oracledb` Thin Mode, `psycopg` 3, `pymysql`, stdlib `sqlite3`, plus optional `sqlcl`), and designed around **Snacks UI (`snacks.nvim`)**, **Telescope**, **zero-blocking async performance**, and zero-Shift **`<leader>o*`** ergonomics.

See [`SPEC.md`](./SPEC.md) for the complete architectural specification.

---

## Screenshots

### 1. Snappy 3-Pane SQL IDE Workspace (`:SuperSql ide` / `<leader>oi`)
Vivid **Oracle Explorer** (with `PK`/`FK` icons, data types, and left/double/right-click mouse menus), clickable **`▶` Play Button** gutter on every `;`-terminated query (`<C-CR>` / `<leader>or`), and **Multi-Tab Rainbow/Zebra DataTable Results** (`1:EMPLOYEES × │ 2:DEPARTMENTS ×`) at the bottom.

![SuperSql 3-Pane IDE Workspace](./docs/screenshots/01-ide-workspace.png)

### 2. SQL Developer-Style 5-Tab Table Browser (`b` or Double-Click Table)
Switch seamlessly between **`[1] Columns`**, **`[2] Data`**, **`[3] Constraints`**, **`[4] SQL (DDL)`**, and **`[5] ERD`** using `1`–`5`, `<Tab>`, or mouse clicks.

**Columns & Types (`[1] Columns`)**
![Table Browser Columns](./docs/screenshots/02-table-browser-columns.png)

**Inline Table Data (`[2] Data` — `SELECT * FROM schema.table`)**
![Table Browser Inline Data](./docs/screenshots/03-table-browser-data.png)

**Reverse-Engineered Constraints & Indexes (`[3] Constraints`)**
![Table Browser Constraints and Indexes](./docs/screenshots/04-table-browser-constraints.png)

**Reverse-Engineered Oracle SQL DDL (`[4] SQL (DDL)`)**
![Table Browser Reverse-Engineered SQL DDL](./docs/screenshots/05-table-browser-ddl.png)

### 3. Snappy `Snacks.picker` Table & Column Pickers (`<leader>ot` / `<leader>ok`)
Zero-lag async fuzzy table picker backed by Lua L1 stale-while-revalidate caching with live column previews, `<C-c>` drill-to-columns, `<C-g>` open grid, `<C-s>` insert `SELECT`, and `<C-l>` open DDL.

![Snacks Table Picker with Live Preview](./docs/screenshots/06-snacks-table-picker.png)

### 4. Multi-Tab DataTable Viewer & Interactive `?` Cheatsheet
10-color Rainbow Columns (`gr`), Zebra Row Banding (`gz`), Numeric Quantile Heatmaps (`gm`), ASCII ↔ UI borders (`gA`/`gB`), filters (`f`/`fv`/`fx`/`/`), sorting (`s`/`S` or click header), closable result tabs (`1`–`9`, `x`, click `×`), Vertical Record Card (`K`), Two-Row Diff (`m`/`=`), Aggregates (`A`), and Multi-Style Export (`gt`).

![DataTable Interactive Cheatsheet](./docs/screenshots/07-datatable-cheatsheet.png)

---

## Key Capabilities

- **Pluggable Multi-Database Backend (Oracle, PostgreSQL, MySQL/MariaDB, SQLite)**:
  - **Oracle (`python-oracledb` Thin Mode + optional `sqlcl`)**: Sub-50ms persistent sessions, zero Instant Client / JVM required, server-side cursor pagination, all 29 Oracle bind types (`OUT`, `SYS_REFCURSOR`, `CLOB`/`BLOB`, `JSON`, `XML`), `DBMS_OUTPUT`, OOB query cancellation, explicit `COMMIT`/`ROLLBACK`, fast `USER_*` dictionary paths, canonical Oracle 13-char `SQL_ID` computation, and `~/.DBTools/connections.json` import.
  - **PostgreSQL (`psycopg` 3)**: Full `pg_catalog` / `information_schema` browsing (tables, views, functions/procedures, PK/FK constraints, indexes, reverse-engineered DDL, ERD), `:bind` -> `%(bind)s` safe translation (preserving `::type` casts), `RAISE NOTICE` output capture, `EXPLAIN (VERBOSE, COSTS)`, and `SQLSTATE` error hints.
  - **MySQL / MariaDB (`pymysql`)**: Full `information_schema` browsing, `SHOW CREATE TABLE/VIEW/PROCEDURE/FUNCTION` DDL, `EXPLAIN FORMAT=TREE`, `:bind` translation, and MySQL error hints.
  - **SQLite (stdlib `sqlite3`)**: Zero-dependency local file & `:memory:` databases with `PRAGMA` introspection, `sqlite_master` DDL, `EXPLAIN QUERY PLAN`, and `PRAGMA query_only = ON` read-only protection.
  - **Dialect-Aware UI**: `[ORA:DEV]` / `[PG:DEV]` / `[MYSQL:DEV]` / `[SQLITE:DEV]` badges across the Explorer, Telescope/Snacks datasource pickers, winbar/statusline, interactive `:SuperSql connection add` wizard, and dialect-aware sample queries (`FETCH FIRST N ROWS ONLY` vs `LIMIT N`).
- **AES-256-GCM Encrypted Password Vault (`secrets.vault.enc`)**:
  - Authenticated encryption (`AES-256-GCM` + `scrypt`, `0600` perms) supporting transparent OS keyring master-key unlock (`keyring_auto` via `secret-tool`/Keychain) or session passphrase with idle auto-lock (`passphrase`), plus `keyring`, `pass`, `op`, and `$ENV_VAR`.
- **Zero-Compromise Performance**:
  - `0ms` Neovim startup overhead (lazy-loaded on `ft`/`cmd`/`<leader>o*`).
  - Lua L1 stale-while-revalidate cache (`< 1µs` hits) + background pre-warm on `session/connect` + ephemeral viewport-only `nvim_set_decoration_provider` grid highlighting.
- **Clickable `▶` Play Button Gutter, Collapsible Inline Outcomes & `;`-Statement Execution**:
  - Pure-Lua statement scanner (`< 0.2ms`) places `▶` signs on every SQL statement & PL/SQL block; click `▶`, press `<C-CR>`, or press `<leader>or` to run only the statement under cursor.
  - **Collapsible Inline Query Outcomes (`<leader>oz` / `<leader>ov`)**: Keeps Rainbow-formatted results right below each executed query via `virt_lines` (zero file modifications on disk!) and collapses them to a single summary pill on demand.
- **Per-File Datasource Selection (Telescope) & Oracle `.sqlnb` Notebooks**:
  - Choose an independent Oracle datasource per `.sql` / `.sqlnb` file via **Telescope** (`<leader>oa` — `<CR>` attach & remember per file, `<C-r>` attach + run, `<C-w>` pin `-- @connection:`), persisted automatically per file path.
  - **Oracle SQL Developer `.sqlnb` Notebooks** (`25.2+` compatible): Open `*.sqlnb` files as editable Markdown + fenced ```` ```sql ```` cells with clickable `▶` Play Buttons, inline collapsible outputs, `:SuperSql notebook run-all`, and clean `:w` JSON round-trip (try `:SuperSql notebook demo`).
- **Ecosystem Bridges**:
  - **`snacks.nvim`** primary async pickers + **`telescope.nvim`** extension + **`neo-tree.nvim`** source.
  - **`blink.cmp`** native async Oracle SQL completion provider (`hybrid` / `on_demand` / `auto`, alias columns & FK-aware `JOIN ... ON`).
  - **`super-datatables.nvim`** (`<leader>od` / `gD`) and **`super-harness.nvim`** (`<leader>op`) integration.
- **Live `supersql://` Virtual PL/SQL Buffers**: Edit live DB packages/procedures/functions/views and compile on `:w` with `USER_ERRORS` mapped straight to `vim.diagnostic`.
- **Local Multi-Database Docker Test Stack & Built-In `:SuperSql demo`**: Try the full UI immediately with `:SuperSql demo`, or boot pre-seeded **Oracle 23ai Free**, **PostgreSQL 17**, and **MySQL 8.4** containers via [`docker/README.md`](./docker/README.md).

---

## Installation (`lazy.nvim`)

```lua
{
  "pradhyu/super-sql.nvim",
  dir = vim.fn.expand("~/git/super-sql.nvim"),
  main = "super_sql",
  cmd = { "SuperSql", "SuperSqlReload" },
  ft = { "sql", "plsql" },
  event = { "BufReadPre *.sqlnb", "BufNewFile *.sqlnb" },
  keys = {
    { "<leader>oi", "<cmd>SuperSql ide<cr>", desc = "Oracle: Toggle Snappy SQL IDE" },
    { "<leader>om", "<cmd>SuperSql hub<cr>", desc = "Oracle: Action Menu (Snacks)" },
    { "<leader>oo", "<cmd>SuperSql tree<cr>", desc = "Oracle: Toggle Schema Explorer" },
    { "<leader>oa", "<cmd>SuperSql datasource<cr>", desc = "Oracle: Pick Datasource for File (Telescope)" },
    { "<leader>ot", "<cmd>SuperSql pick tables<cr>", desc = "Oracle: Pick Table / View" },
    { "<leader>ok", "<cmd>SuperSql pick columns<cr>", desc = "Oracle: Multi-Select Columns" },
    { "<leader>or", "<cmd>SuperSql run<cr>", desc = "Oracle: Run Statement / Cell" },
    { "<leader>os", "<cmd>SuperSql run-script<cr>", desc = "Oracle: Run Full Script" },
    { "<leader>oz", "<cmd>SuperSql inline collapse<cr>", desc = "Oracle: Collapse/Expand Inline Result" },
    { "<leader>ov", "<cmd>SuperSql inline toggle<cr>", desc = "Oracle: Toggle Inline Results ON/OFF" },
    { "<leader>oe", "<cmd>SuperSql explain<cr>", desc = "Oracle: Explain Plan" },
    { "<leader>oh", "<cmd>SuperSql history<cr>", desc = "Oracle: SQL History" },
    { "<leader>oc", "<cmd>SuperSql commit<cr>", desc = "Oracle: COMMIT" },
    { "<leader>ob", "<cmd>SuperSql rollback<cr>", desc = "Oracle: ROLLBACK" },
    { "<leader>od", "<cmd>SuperSql datatables<cr>", desc = "Oracle: Open in super-datatables" },
    { "<leader>op", "<cmd>SuperSql send-agent<cr>", desc = "Oracle: Push Context to Agent" },
  },
  opts = {
    ui = {
      picker = "snacks", -- "auto" | "snacks" | "telescope" | "select"
      grid = {
        border_style = "unicode", -- "unicode" | "rounded" | "heavy" | "ascii"
        rainbow_columns = true,
        zebra_rows = true,
        heatmap = false,
      },
    },
    lsp = {
      intellisense_mode = "hybrid", -- "hybrid" | "on_demand" | "auto"
      fk_join_suggestions = true,
    },
    connections = {
      secrets_backend = "vault",
      vault = {
        unlock_mode = "keyring_auto", -- "keyring_auto" | "passphrase"
      },
    },
  },
}
```

First-time setup inside Neovim:

```vim
:SuperSql bootstrap
:checkhealth super_sql
:SuperSql demo            " Try the full IDE immediately in sandbox mode
:SuperSql connection add  " Add a real Oracle connection (password encrypted in vault)
```

---

## Local Oracle 23ai Free Test Container

```bash
cd docker
sudo docker compose up -d
```

Connect using `dev_user / DevPass123! @ localhost:1521/FREEPDB1`.

---

## Running Tests

```bash
bash tests/run_tests.sh
```
