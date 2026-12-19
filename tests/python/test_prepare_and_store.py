"""Tests for SQL/PLSQL preparation, SQL_ID, binds, substitutions, TNS, DBTools store & RPC."""

from __future__ import annotations

import io
import json
from pathlib import Path

from supersql_daemon.auth import build_connect_kwargs, parse_tnsnames, resolve_auth_mode
from supersql_daemon.dbtools_store import ConnectionStore
from supersql_daemon.errors import format_oracle_error
from supersql_daemon.executor import format_result_magic
from supersql_daemon.prepare import (
    ORACLE_SQL_ID_ALPHABET,
    apply_substitutions,
    compute_oracle_sql_id,
    prepare_sql,
    split_statements,
)
from supersql_daemon.rpc import RpcServer, _read_message, _write_message
from supersql_daemon.sessions import SessionManager


def test_split_sql_plsql_q_quotes_and_directives() -> None:
    script = """
    SET SERVEROUTPUT ON
    -- Comment with ; semicolon
    SELECT /*csv*/ q'[hello; world]' AS msg, e.first_name
      FROM hr.employees e
      JOIN hr.departments d ON d.department_id = e.department_id
     WHERE e.salary > :min_sal;

    CREATE OR REPLACE PROCEDURE p_demo IS
        v_x NUMBER := 10;
    BEGIN
        DBMS_OUTPUT.PUT_LINE('value=' || v_x);
    END;
    /
    """
    spans = split_statements(script)
    assert len(spans) == 3
    assert spans[0].statement_type == "sqlplus"
    assert spans[1].statement_type == "query"
    assert spans[1].format_hint == "csv"
    assert spans[2].statement_type == "plsql"


def test_prepare_sql_cursor_binds_substs_and_tables() -> None:
    sql = """DEFINE dept_name = 'Engineering'
ACCEPT secret_pin CHAR PROMPT 'Enter PIN' HIDE
SELECT e.employee_id, d.department_name
  FROM hr.employees e
  JOIN hr.departments d ON d.department_id = e.department_id
 WHERE e.salary >= :min_salary
   AND d.department_name = '&dept_name'
   AND e.email != ':not_a_bind'
   AND e.location = '&&region';
"""
    prep = prepare_sql(sql, {"line": 4, "character": 5})
    assert prep["statementType"] == "query"
    assert len(prep["statementSqlId"]) == 13
    assert all(ch in ORACLE_SQL_ID_ALPHABET for ch in prep["statementSqlId"])

    bind_names = [b["name"] for b in prep["binds"]]
    assert bind_names == ["min_salary"]

    tables = {(t["schema"], t["table"], t["alias"]) for t in prep["tables"]}
    assert ("HR", "EMPLOYEES", "e") in tables
    assert ("HR", "DEPARTMENTS", "d") in tables

    applied = apply_substitutions("SELECT * FROM &tbl WHERE region = '&&reg'", {"tbl": "orders", "reg": "US"})
    assert applied == "SELECT * FROM orders WHERE region = 'US'"


def test_oracle_sql_id_known_vector() -> None:
    # Well-known Oracle SQL_ID for `select * from dual` is `a5ks9fhw2v9s1`
    assert compute_oracle_sql_id("select * from dual") == "a5ks9fhw2v9s1"


def test_safety_warning_on_unbounded_dml() -> None:
    assert "DELETE" in (prepare_sql("DELETE FROM employees;")["safetyWarning"])
    assert "UPDATE" in (prepare_sql("UPDATE employees SET salary = 0;")["safetyWarning"])
    assert "safetyWarning" not in prepare_sql("DELETE FROM employees WHERE employee_id = 1;")


def test_magic_formatters() -> None:
    meta = [
        {"columnName": "ID", "jsonColumnName": "ID", "columnTypeName": "NUMBER"},
        {"columnName": "NAME", "jsonColumnName": "NAME", "columnTypeName": "VARCHAR2"},
    ]
    rows = [{"ID": 1, "NAME": "Ada"}, {"ID": 2, "NAME": "O'Neil"}]
    assert "ID,NAME" in format_result_magic("csv", meta, rows)
    assert "INSERT INTO EXPORT_TABLE (ID, NAME) VALUES (2, 'O''Neil');" in format_result_magic("insert", meta, rows)
    assert "| ID | NAME |" in format_result_magic("markdown", meta, rows)
    assert json.loads(format_result_magic("json", meta, rows))[0]["NAME"] == "Ada"


def test_tnsnames_parser_and_dbtools_store(tmp_path: Path) -> None:
    tns_file = tmp_path / "tnsnames.ora"
    tns_file.write_text(
        """
# Comment line
ORCL_DEV, ORCL_LOCAL =
  (DESCRIPTION =
    (ADDRESS = (PROTOCOL = TCP)(HOST = localhost)(PORT = 1521))
    (CONNECT_DATA = (SERVICE_NAME = FREEPDB1))
  )
""",
        encoding="utf-8",
    )
    aliases = parse_tnsnames(tns_file)
    assert "ORCL_DEV" in aliases and "ORCL_LOCAL" in aliases
    assert "FREEPDB1" in aliases["ORCL_DEV"]

    store = ConnectionStore(tmp_path / "connections.json")
    saved = store.upsert({"name": "Local Docker", "host": "localhost", "port": 1521, "service_name": "FREEPDB1", "user": "dev_user", "password": "MUST_NOT_PERSIST"})
    assert "password" not in saved
    assert "MUST_NOT_PERSIST" not in (tmp_path / "connections.json").read_text(encoding="utf-8")

    dbtools = tmp_path / "dbtools_conns.json"
    dbtools.write_text(
        json.dumps({"connections": [{"name": "VSCodeHR", "info": {"user": "hr", "hostname": "db.local", "port": 1521, "serviceName": "ORCLPDB1"}}]}),
        encoding="utf-8",
    )
    imported = store.import_dbtools(dbtools)
    assert len(imported) == 1
    assert imported[0]["name"] == "VSCodeHR"

    kw = build_connect_kwargs({"type": "basic", "host": "localhost", "port": 1521, "service_name": "FREEPDB1", "user": "dev_user", "role": "DEFAULT"}, "secret")
    assert kw["user"] == "dev_user" and kw["password"] == "secret" and "FREEPDB1" in kw["dsn"]
    assert resolve_auth_mode("SYSBACKUP") is not None
    assert resolve_auth_mode("SYSDBA") is not None


def test_error_enrichment() -> None:
    err = format_oracle_error(RuntimeError("ORA-00942: table or view does not exist"), "SELECT * FROM missing")
    assert err["errorCode"] == "ORA-00942"
    assert "cause" in err and "action" in err


def test_rpc_server_framed_roundtrip(tmp_path: Path) -> None:
    cfg = {
        "connections": {
            "store_path": str(tmp_path / "conns.json"),
            "secrets_backend": "vault",
            "vault": {"path": str(tmp_path / "v.enc"), "unlock_mode": "passphrase"},
        }
    }
    srv = RpcServer(SessionManager(cfg))
    inp = io.BytesIO()
    out = io.BytesIO()
    lock = srv._write_lock

    reqs = [
        {"jsonrpc": "2.0", "id": 1, "method": "ping", "params": {}},
        {"jsonrpc": "2.0", "id": 2, "method": "sql/prepare", "params": {"sql": "select * from dual"}},
        {"jsonrpc": "2.0", "id": 3, "method": "vault/unlock", "params": {"passphrase": "test-pass"}},
        {
            "jsonrpc": "2.0",
            "id": 4,
            "method": "connections/upsert",
            "params": {
                "connection": {"name": "Docker23", "host": "localhost", "port": 1521, "service_name": "FREEPDB1", "user": "dev_user"},
                "password": "DevPass123!",
            },
        },
        {"jsonrpc": "2.0", "id": 5, "method": "shutdown", "params": {}},
    ]
    for r in reqs:
        _write_message(inp, r, lock)
    inp.seek(0)
    srv.serve_forever(inp, out)

    out.seek(0)
    responses = {}
    while True:
        msg = _read_message(out)
        if msg is None:
            break
        responses[msg["id"]] = msg

    assert responses[1]["result"]["ok"] is True
    assert responses[2]["result"]["statementSqlId"] == "a5ks9fhw2v9s1"
    assert responses[3]["result"]["unlocked"] is True
    assert responses[4]["result"]["name"] == "Docker23"
    assert responses[5]["result"]["ok"] is True
