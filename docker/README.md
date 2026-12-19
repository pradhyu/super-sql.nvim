# Local Oracle 23ai Free Test Container

Fast-booting Oracle Database 23ai Free container (`gvenzl/oracle-free:23-slim-faststart`, ~15s startup) pre-seeded with realistic relational, JSON, CLOB, FK, PL/SQL, trigger, and invalid-object fixtures for testing `super-sql.nvim`.

## Quick Start

```bash
cd docker
docker compose up -d
docker compose logs -f oracle-free
```

Wait until health status is `(healthy)` (check with `docker compose ps`).

## Connection Details

| Field | Value |
| :--- | :--- |
| **Host** | `localhost` |
| **Port** | `1521` |
| **Service Name** | `FREEPDB1` |
| **App User** | `dev_user` |
| **App Password** | `DevPass123!` |
| **SYSTEM / SYS Password** | `OracleTest123!` |
| **EZCONNECT** | `dev_user/DevPass123!@localhost:1521/FREEPDB1` |

## What's Seeded (`init/01_seed_schema.sql`)

- **Tables & FKs**: `DEPARTMENTS`, `EMPLOYEES` (with self-FK, `CLOB`, 23ai `BOOLEAN`, and native `JSON`), `CUSTOMERS`, `ORDERS`, `ORDER_ITEMS`, `AUDIT_LOG`.
- **View & Trigger**: `V_ORDER_SUMMARY`, `TRG_ORDERS_AUDIT`.
- **PL/SQL Package**: `ORDER_PKG` (`get_customer_total`, `list_orders_by_status` with `OUT NUMBER` + `OUT SYS_REFCURSOR` + `DBMS_OUTPUT`, `give_department_raise`).
- **Invalid Object Fixture**: `BROKEN_SAMPLE_PROC` (intentionally fails compilation so you can test `USER_ERRORS` diagnostics and `:SuperSql invalid-objects`).

## Reset / Teardown

```bash
# Stop container (keeps data volume)
docker compose down

# Full wipe & re-seed from init/01_seed_schema.sql
docker compose down -v
docker compose up -d
```
