# Local Multi-Database Docker Test Stack (Oracle 23ai, PostgreSQL 17, MySQL 8.4)

Pre-seeded Docker containers with matching relational schemas (`departments`, `employees`, `customers`, `orders`, `order_items`, FKs, views, indexes, JSON columns) for testing **`super-sql.nvim`** across Oracle, PostgreSQL, and MySQL.

## Quick Start

```bash
cd docker

# Start any individual database:
docker compose up -d postgres
docker compose up -d mysql
docker compose up -d oracle-free

# Or start all three together:
docker compose up -d
docker compose ps
```

## Connection Details

| Engine | Dialect | Host | Port | Database / Service | User | Password |
| :--- | :--- | :--- | :---: | :--- | :--- | :--- |
| **Oracle 23ai Free** | `oracle` | `localhost` | `1521` | `FREEPDB1` | `dev_user` | `DevPass123!` |
| **PostgreSQL 17** | `postgres` | `localhost` | `5432` | `devdb` | `dev_user` | `DevPass123!` |
| **MySQL 8.4** | `mysql` | `localhost` | `3306` | `devdb` | `dev_user` | `DevPass123!` |
| **SQLite** | `sqlite` | *(local)* | — | `:memory:` or `/path/to/app.db` | *(none)* | *(none)* |

## What's Seeded

- **Oracle (`init/01_seed_schema.sql`)**: `DEPARTMENTS`, `EMPLOYEES` (self-FK, CLOB, 23ai BOOLEAN, native JSON), `CUSTOMERS`, `ORDERS`, `ORDER_ITEMS`, `AUDIT_LOG`, `V_ORDER_SUMMARY`, `TRG_ORDERS_AUDIT`, `ORDER_PKG` (with `OUT SYS_REFCURSOR` + `DBMS_OUTPUT`), and `BROKEN_SAMPLE_PROC` (invalid object fixture).
- **PostgreSQL (`init-postgres/01_seed.sql`)**: Matching tables with `JSONB`, `TIMESTAMPTZ`, FKs, `v_order_summary`, and PL/pgSQL `get_customer_total()` (emits `RAISE NOTICE`).
- **MySQL (`init-mysql/01_seed.sql`)**: Matching InnoDB tables with `JSON`, FKs, comments, and `v_order_summary`.

## Reset / Teardown

```bash
# Stop containers (keeps data volumes)
docker compose down

# Full wipe & re-seed from init scripts
docker compose down -v
docker compose up -d
```
