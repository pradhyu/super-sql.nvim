# super-sql.nvim

**Oracle SQL Developer & PL/SQL IDE for Neovim** — built on top of Oracle's official [`oracle/sql-developer-vscode`](https://github.com/oracle/sql-developer-vscode) domain model (`@oracle/sql-developer-api` v25.2.0), powered by a fast **Dual-Engine Daemon** (`python-oracledb` Thin Mode + optional `sqlcl`), and designed around idiomatic Neovim primitives (**`neo-tree.nvim`**, **`telescope.nvim`**, **on-demand IntelliSense**, **`super-datatables.nvim`**, and **`super-harness.nvim`**).

See [`SPEC.md`](./SPEC.md) for the complete architectural specification.

---

## Key Capabilities

- **Dual-Engine Oracle Backend**:
  - **Primary (`python-oracledb` Thin Mode)**: Sub-50ms persistent sessions, zero Oracle Instant Client / JVM required, server-side cursor pagination, all 29 Oracle bind types (`OUT`, `SYS_REFCURSOR`, `CLOB`/`BLOB`, `JSON`, `XML`), `DBMS_OUTPUT`, OOB query cancellation, explicit `COMMIT`/`ROLLBACK`, and Oracle 13-char `SQL_ID` computation.
  - **Secondary (`sqlcl`)**: Optional fallback for full SQL*Plus/SQLcl scripting (`@`, `@@`, `SET`, `SPOOL`, `LOAD`, `LIQUIBASE`, `FORMAT`) plus `~/.DBTools/connections.json` import.
- **AES-256-GCM Encrypted Password Vault (`secrets.vault.enc`)**:
  - Authenticated encryption (`AES-256-GCM` + `scrypt`, `0600` perms) supporting transparent OS keyring master-key unlock (`keyring_auto`) or session passphrase with idle auto-lock (`passphrase`), plus `keyring`, `pass`, `op`, and `$ENV_VAR`.
- **Purpose-Built Neovim Navigation**:
  - **Native `neo-tree.nvim` Source (`:Neotree super_sql` / `<leader>Qo`)**: Lazy-loaded Connections (`DEV`/`STAGING`/`PROD` badges), Schemas, Tables, Views, inline-typed **Columns (`PK`/`FK`/`TYPE`)**, and PL/SQL objects.
  - **First-Class `telescope.nvim` Pickers**: Database picker (`<leader>Qa`), Table/View picker with live column preview (`<leader>Qt`), **Context-Aware Multi-Select Column Picker (`<leader>Qk`, `<Tab>` multi-select, `<C-w>` `WHERE :bind`)**, Schema Objects (`<leader>Qf`), and SQL History (`<leader>Qh`).
  - **On-Demand / Hybrid Schema IntelliSense**: Stays quiet during normal typing; triggers on `.` (alias columns & package members), `JOIN ` (FK-aware join suggestions), or explicit `<C-Space>`.
- **Live `supersql://` Virtual PL/SQL Buffers**: Edit live DB packages/procedures/functions/views and compile on `:w` with `USER_ERRORS` mapped straight to `vim.diagnostic`.
- **Virtual Result Grid & Ecosystem Bridges**:
  - Standalone paginated grid with Vertical Record Card (`K`), Two-Row Vertical Diff (`m` / `=`), Column Aggregates (`A`), Header-aware Yank (`Y`), and magic SQL Developer hints (`/*csv*/`, `/*json*/`, `/*insert*/`, `/*markdown*/`).
  - **`super-datatables.nvim`** bridge (`<leader>Qd` / `gD`) for Rainbow Columns, Heatmaps, AutoFilter, `SUMMARIZE`, and DuckDB analytics.
  - **`super-harness.nvim`** bridge (`<leader>QI`) to push active SQL + `ORA-xxxxx` cause/action + table columns + Explain Plan straight to your AI agent.
- **Local Oracle 23ai Free Docker Test Harness**: See [`docker/README.md`](./docker/README.md).

---

## Installation (`lazy.nvim`)

```lua
{
  "pradhyu/super-sql.nvim",
  dir = vim.fn.expand("~/git/super-sql.nvim"),
  main = "super_sql",
  cmd = { "SuperSql", "SuperSqlReload" },
  ft = { "sql", "plsql" },
  opts = {
    lsp = {
      intellisense_mode = "hybrid", -- "hybrid" | "on_demand" | "auto"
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
:SuperSql connection add
```

---

## Local Oracle 23ai Free Test Container

```bash
cd docker
docker compose up -d
```

Connect using `dev_user / DevPass123! @ localhost:1521/FREEPDB1`.

---

## Running Tests

```bash
bash tests/run_tests.sh
```
