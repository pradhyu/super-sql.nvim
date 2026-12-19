"""Unit & live end-to-end multi-database dialect tests (Oracle, PostgreSQL, MySQL, SQLite)."""

from __future__ import annotations

from pathlib import Path

from supersql_daemon.dialects import available_drivers, get_dialect
from supersql_daemon.dialects.base import normalize_dialect_name, translate_colon_binds_to_pyformat
from supersql_daemon.dialects.mysql_dialect import MySqlDialect
from supersql_daemon.dialects.postgres_dialect import PostgresDialect
from supersql_daemon.sessions import SessionManager


def test_normalize_dialect_names() -> None:
    assert normalize_dialect_name(None) == "oracle"
    assert normalize_dialect_name("oracle") == "oracle"
    assert normalize_dialect_name("pg") == "postgres"
    assert normalize_dialect_name("PostgreSQL") == "postgres"
    assert normalize_dialect_name("mysql") == "mysql"
    assert normalize_dialect_name("MariaDB") == "mysql"
    assert normalize_dialect_name("sqlite3") == "sqlite"


def test_translate_colon_binds_preserves_pg_casts_and_literals() -> None:
    sql = (
        "SELECT id::int, ':not_a_bind', -- :comment_bind\n"
        "       amount\n"
        "  FROM orders\n"
        " WHERE customer_id = :cust_id\n"
        "   AND status = :status\n"
        "   AND v := 1"
    )
    translated = translate_colon_binds_to_pyformat(sql)
    assert "id::int" in translated
    assert "':not_a_bind'" in translated
    assert "-- :comment_bind" in translated
    assert "%(cust_id)s" in translated
    assert "%(status)s" in translated
    assert "v := 1" in translated


def test_available_drivers_reports_all_four() -> None:
    drivers = available_drivers()
    assert set(drivers.keys()) == {"oracle", "postgres", "mysql", "sqlite"}
    assert drivers["sqlite"] is not None
    assert drivers["oracle"] is not None
    assert drivers["postgres"] is not None
    assert drivers["mysql"] is not None


def test_postgres_and_mysql_error_formatting() -> None:
    class FakePgErr(Exception):
        sqlstate = "42P01"

    pg_err = PostgresDialect().format_error(FakePgErr('relation "missing_tbl" does not exist'))
    assert pg_err["errorCode"] == "PG-42P01"
    assert "Undefined table" in pg_err["cause"]

    class FakeMysqlErr(Exception):
        pass

    my_err = MySqlDialect().format_error(FakeMysqlErr(1146, "Table 'devdb.missing_tbl' doesn't exist"))
    assert my_err["errorCode"] == "MYSQL-1146"
    assert "Table does not exist" in my_err["cause"]


def test_live_sqlite_end_to_end_via_session_manager(tmp_path: Path) -> None:
    db_file = tmp_path / "app.db"
    mgr = SessionManager({
        "connections": {
            "store_path": str(tmp_path / "connections.json"),
            "vault": {"path": str(tmp_path / "vault.enc"), "unlock_mode": "passphrase"},
        }
    })

    # Upsert SQLite connection
    saved = mgr.dispatch("connections/upsert", {
        "connection": {
            "id": "local-sqlite",
            "name": "Local SQLite",
            "dialect": "sqlite",
            "database": str(db_file),
            "env": "dev",
        }
    })
    assert saved["dialect"] == "sqlite"
    assert saved["type"] == "file"

    # Test connection
    t_res = mgr.dispatch("connections/test", {"connection": saved})
    assert t_res["ok"] is True
    assert t_res["dialect"] == "sqlite"

    # Connect & verify metadata
    conn_res = mgr.dispatch("session/connect", {"connectionId": "local-sqlite"})
    sid = conn_res["sessionId"]
    assert conn_res["dialect"] == "sqlite"
    assert conn_res["schema"] == "main"
    assert "SQLite" in conn_res["serverVersion"]

    # Create schema via script/execute
    script = """
    CREATE TABLE departments (
        dept_id INTEGER PRIMARY KEY,
        name TEXT NOT NULL
    );
    CREATE TABLE employees (
        emp_id INTEGER PRIMARY KEY,
        dept_id INTEGER NOT NULL REFERENCES departments(dept_id),
        full_name TEXT NOT NULL,
        salary REAL NOT NULL
    );
    CREATE INDEX idx_emp_dept ON employees(dept_id);
    INSERT INTO departments VALUES (10, 'Engineering');
    INSERT INTO employees VALUES (1, 10, 'Ada Lovelace', 240000);
    INSERT INTO employees VALUES (2, 10, 'Linus Torvalds', 215000);
    INSERT INTO employees VALUES (3, 10, 'Grace Hopper', 205000);
    """
    s_res = mgr.dispatch("script/execute", {"sessionId": sid, "sql": script})
    assert len(s_res["items"]) == 7
    assert all(not it.get("error") for it in s_res["items"])
    mgr.dispatch("session/commit", {"sessionId": sid})

    # Query with bind variable + pagination (pageSize=2)
    q_res = mgr.dispatch("query/execute", {
        "sessionId": sid,
        "sql": "SELECT emp_id, full_name, salary FROM employees WHERE dept_id = :dept ORDER BY emp_id",
        "binds": [{"name": "dept", "value": "10", "dataType": "NUMBER"}],
        "pageSize": 2,
    })
    assert not q_res.get("error")
    assert q_res["dialect"] == "sqlite"
    rs = q_res["resultSet"]
    assert rs["count"] == 2
    assert rs["hasMore"] is True
    assert rs["items"][0]["full_name"] == "Ada Lovelace"

    page2 = mgr.dispatch("cursor/next", {"cursorId": rs["cursorId"], "pageSize": 2})
    assert page2["count"] == 1
    assert page2["hasMore"] is False
    assert page2["items"][0]["full_name"] == "Grace Hopper"

    # Catalog introspection: tables, columns (PK + FK), constraints, indexes, DDL, ERD
    tables = mgr.dispatch("catalog/tables", {"sessionId": sid, "refresh": True})
    assert sorted(t["name"] for t in tables) == ["departments", "employees"]

    cols = mgr.dispatch("catalog/columns", {"sessionId": sid, "table": "employees", "refresh": True})
    by_name = {c["name"]: c for c in cols}
    assert by_name["emp_id"]["isPk"] is True
    assert by_name["dept_id"]["fkTable"] == "departments"
    assert by_name["dept_id"]["fkColumn"] == "dept_id"

    cons = mgr.dispatch("catalog/constraints", {"sessionId": sid, "table": "employees", "refresh": True})
    assert {c["type"] for c in cons} == {"PRIMARY KEY", "FOREIGN KEY"}

    idxs = mgr.dispatch("catalog/indexes", {"sessionId": sid, "table": "employees", "refresh": True})
    assert any(ix["name"] == "idx_emp_dept" for ix in idxs)

    ddl = mgr.dispatch("catalog/ddl", {"sessionId": sid, "objectType": "TABLE", "objectName": "employees"})
    assert "CREATE TABLE employees" in ddl["ddl"]

    erd = mgr.dispatch("catalog/erd", {"sessionId": sid, "table": "employees"})
    assert "erDiagram" in erd["mermaid"]
    assert "departments ||--o{ employees" in erd["mermaid"]

    # EXPLAIN QUERY PLAN
    plan = mgr.dispatch("tuning/explain", {"sessionId": sid, "sql": "SELECT * FROM employees WHERE dept_id = 10"})
    assert len(plan["lines"]) >= 1

    # Rollback test
    mgr.dispatch("query/execute", {"sessionId": sid, "sql": "INSERT INTO departments VALUES (99, 'Temp')"})
    mgr.dispatch("session/rollback", {"sessionId": sid})
    check = mgr.dispatch("query/execute", {"sessionId": sid, "sql": "SELECT COUNT(*) AS cnt FROM departments"})
    assert check["resultSet"]["items"][0]["cnt"] == 1

    mgr.dispatch("session/disconnect", {"sessionId": sid})

    # Read-only mode blocks writes at SQLite engine level (PRAGMA query_only = ON)
    ro_conn = mgr.dispatch("session/connect", {"connectionId": "local-sqlite", "readOnly": True})
    ro_sid = ro_conn["sessionId"]
    ro_write = mgr.dispatch("query/execute", {"sessionId": ro_sid, "sql": "INSERT INTO departments VALUES (88, 'Blocked')"})
    assert ro_write.get("error") is not None
    assert ro_write["error"]["errorCode"] == "SQLITE-ERROR"
    mgr.dispatch("session/disconnect", {"sessionId": ro_sid})
