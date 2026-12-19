"""Structured Oracle error enrichment matching `SqlScriptError` in @oracle/sql-developer-api."""

from __future__ import annotations

import re
from typing import Any, Dict, Optional

ORA_CATALOG: Dict[str, tuple[str, str]] = {
    "ORA-00001": (
        "A unique constraint or primary key violation occurred on INSERT or UPDATE.",
        "Check duplicate key values or use MERGE / handle DUP_VAL_ON_INDEX.",
    ),
    "ORA-00904": (
        "An invalid column name or identifier was referenced in the SQL statement.",
        "Verify column spelling, table alias, or double-quoted case-sensitive identifier.",
    ),
    "ORA-00918": (
        "A column name is present in multiple joined tables without a table/alias qualifier.",
        "Prefix the ambiguous column with its table alias (e.g. e.department_id).",
    ),
    "ORA-00933": (
        "SQL command did not end properly (syntax error or unexpected clause/token).",
        "Check JOIN syntax, missing commas, or remove trailing characters.",
    ),
    "ORA-00942": (
        "The referenced table or view does not exist in the current schema or lacks SELECT privilege.",
        "Check table name spelling, qualify with schema (SCHEMA.TABLE), or request GRANT.",
    ),
    "ORA-01013": (
        "Execution was cancelled by user interrupt (OOB break).",
        "Re-run when ready or review Explain Plan if the query was slow.",
    ),
    "ORA-01017": (
        "Invalid username or password; logon denied.",
        "Verify credentials in :SuperSql connection edit or update the encrypted vault password.",
    ),
    "ORA-01400": (
        "Attempted to insert NULL into a column defined as NOT NULL.",
        "Provide a non-null value or define a DEFAULT value on the column.",
    ),
    "ORA-01722": (
        "Attempted to convert a non-numeric character string to a NUMBER.",
        "Inspect filter predicates or implicit conversions; use TO_NUMBER(... DEFAULT NULL ON CONVERSION ERROR).",
    ),
    "ORA-01843": (
        "A date literal contained an invalid month value for the active NLS_DATE_FORMAT.",
        "Use explicit TO_DATE(val, 'YYYY-MM-DD') or ANSI DATE 'YYYY-MM-DD' literals.",
    ),
    "ORA-02291": (
        "Integrity constraint violated — parent key not found for foreign key.",
        "Insert the parent record first or verify the referenced foreign key value.",
    ),
    "ORA-02292": (
        "Integrity constraint violated — child records exist referencing this parent row.",
        "Delete or update dependent child rows first (use :SuperSql deps to inspect references).",
    ),
    "ORA-06550": (
        "PL/SQL compilation error in anonymous block or subprogram call.",
        "Inspect the reported line/column and check identifier names, types, and parameter modes.",
    ),
    "ORA-12154": (
        "TNS could not resolve the connect identifier specified.",
        "Verify tnsnames.ora under $TNS_ADMIN or check host:port/service_name.",
    ),
    "ORA-12514": (
        "TNS listener does not currently know of the service requested in connect descriptor.",
        "Verify the PDB service_name (e.g. FREEPDB1) and confirm the database instance is open.",
    ),
    "ORA-12541": (
        "TNS no listener — connection refused on the target host and port.",
        "Ensure Oracle Database / Docker container is running and port 1521 is reachable.",
    ),
    "DPY-4001": (
        "python-oracledb Thin Mode connection failure (network/socket or auth handshake error).",
        "Check host, port, firewall/SSH tunnel, or wallet mTLS configuration.",
    ),
    "DPY-6005": (
        "Cannot connect to Oracle listener — TCP connection refused or host unreachable.",
        "Ensure Oracle Database is running (e.g. `sudo docker compose -f docker/docker-compose.yml up -d`) and port 1521 is reachable.",
    ),
}

ORA_CODE_RE = re.compile(r"\b((?:ORA|PLS|DPY|TNS)-\d{4,5})\b")
PLS_LINE_COL_RE = re.compile(r"line\s+(\d+),\s*column\s+(\d+)", re.IGNORECASE)


def _offset_to_line_col(sql: str, offset: int) -> tuple[int, int]:
    if offset < 0 or not sql:
        return (1, 1)
    prefix = sql[: min(offset, len(sql))]
    line = prefix.count("\n") + 1
    last_nl = prefix.rfind("\n")
    col = (len(prefix) - last_nl) if last_nl >= 0 else len(prefix) + 1
    return (line, max(1, col))


def format_oracle_error(exc: Exception, sql: str = "") -> Dict[str, Any]:
    """Convert any Oracle/oracledb exception into `SqlScriptError` dict."""
    raw = str(exc).strip()
    code_match = ORA_CODE_RE.search(raw)
    error_code = code_match.group(1) if code_match else "ORA-00000"

    line: Optional[int] = None
    column: Optional[int] = None

    err_obj = exc.args[0] if getattr(exc, "args", None) else None
    offset = getattr(err_obj, "offset", None)
    if isinstance(offset, int) and offset >= 0 and sql:
        line, column = _offset_to_line_col(sql, offset)

    if line is None:
        m = PLS_LINE_COL_RE.search(raw)
        if m:
            line = int(m.group(1))
            column = int(m.group(2))

    cause, action = ORA_CATALOG.get(error_code, (None, None))
    result: Dict[str, Any] = {
        "errorCode": error_code,
        "message": raw,
    }
    if cause:
        result["cause"] = cause
    if action:
        result["action"] = action
    if line is not None:
        result["line"] = line
    if column is not None:
        result["column"] = column
    return result
