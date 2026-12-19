"""Query/Script execution engine, streaming ResultSet cursors, 29 bind types & formatters."""

from __future__ import annotations

import csv
import datetime
import decimal
import io
import json
import time
import uuid
from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional, Sequence

try:
    import oracledb
except ImportError:  # pragma: no cover
    oracledb = None  # type: ignore

from .errors import format_oracle_error
from .prepare import apply_substitutions, classify_statement, compute_oracle_sql_id, extract_magic_format_hint, split_statements


def _serialize_cell(value: Any) -> Any:
    if value is None:
        return None
    if isinstance(value, (int, float, bool, str)):
        return value
    if isinstance(value, decimal.Decimal):
        return float(value) if value != int(value) else int(value)
    if isinstance(value, (datetime.datetime, datetime.date)):
        return value.isoformat(sep=" ")
    if isinstance(value, datetime.timedelta):
        return str(value)
    if isinstance(value, bytes):
        if len(value) > 256:
            return f"[RAW/BLOB {len(value)} bytes] 0x{value[:32].hex()}..."
        return f"0x{value.hex()}"
    if oracledb is not None and isinstance(value, oracledb.LOB):
        size = value.size()
        data = value.read(1, min(size, 65536)) if size else ""
        if isinstance(data, bytes):
            return f"[BLOB {size} bytes] 0x{data[:32].hex()}"
        return data
    if isinstance(value, (dict, list)):
        return json.dumps(value, ensure_ascii=False)
    return str(value)


_PG_TYPE_OIDS = {
    16: "BOOLEAN",
    20: "BIGINT",
    21: "SMALLINT",
    23: "INTEGER",
    25: "TEXT",
    114: "JSON",
    700: "REAL",
    701: "DOUBLE",
    1042: "CHAR",
    1043: "VARCHAR",
    1082: "DATE",
    1083: "TIME",
    1114: "TIMESTAMP",
    1184: "TIMESTAMPTZ",
    1700: "NUMERIC",
    2950: "UUID",
    3802: "JSONB",
}


def _describe_metadata(description: Optional[Sequence[Any]]) -> List[Dict[str, Any]]:
    if not description:
        return []
    seen_names: Dict[str, int] = {}
    meta: List[Dict[str, Any]] = []
    for col in description:
        col_name = col.name if hasattr(col, "name") else col[0]
        count = seen_names.get(col_name, 0)
        seen_names[col_name] = count + 1
        json_name = col_name if count == 0 else f"{col_name}_{count}"

        raw_type = col.type if hasattr(col, "type") else (col.type_code if hasattr(col, "type_code") else col[1])
        if raw_type is None:
            type_name = "TEXT"
        elif isinstance(raw_type, int):
            type_name = _PG_TYPE_OIDS.get(raw_type, f"TYPE_{raw_type}")
        else:
            type_name = getattr(raw_type, "name", str(raw_type)).replace("DB_TYPE_", "")
        precision = col.precision if hasattr(col, "precision") else (col[4] if len(col) > 4 else None)
        scale = col.scale if hasattr(col, "scale") else (col[5] if len(col) > 5 else None)
        null_ok = col.null_ok if hasattr(col, "null_ok") else (col[6] if len(col) > 6 else True)

        meta.append({
            "columnName": col_name,
            "jsonColumnName": json_name,
            "columnTypeName": type_name,
            "precision": precision,
            "scale": scale,
            "isNullable": True if null_ok is None else bool(null_ok),
        })
    return meta


def _rows_to_dicts(rows: Sequence[Sequence[Any]], metadata: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    keys = [m["jsonColumnName"] for m in metadata]
    return [{k: _serialize_cell(v) for k, v in zip(keys, row)} for row in rows]


def format_result_magic(
    fmt: str,
    metadata: List[Dict[str, Any]],
    rows: List[Dict[str, Any]],
    table_name: str = "EXPORT_TABLE",
) -> str:
    """Format rows using SQL Developer magic comment hints (/*csv*/, /*json*/, /*insert*/, etc.)."""
    cols = [m["jsonColumnName"] for m in metadata]
    fmt = fmt.lower()
    if fmt == "json":
        return json.dumps(rows, indent=2, ensure_ascii=False)
    if fmt in ("csv", "delimited"):
        buf = io.StringIO()
        writer = csv.DictWriter(buf, fieldnames=cols)
        writer.writeheader()
        for r in rows:
            writer.writerow({k: "" if r.get(k) is None else r.get(k) for k in cols})
        return buf.getvalue().rstrip("\r\n")
    if fmt == "markdown":
        if not cols:
            return ""
        header = "| " + " | ".join(cols) + " |"
        sep = "| " + " | ".join("---" for _ in cols) + " |"
        body = [
            "| " + " | ".join(str(r.get(c, "") if r.get(c) is not None else "NULL").replace("|", "\\|") for c in cols) + " |"
            for r in rows
        ]
        return "\n".join([header, sep] + body)
    if fmt == "insert":
        lines = []
        col_list = ", ".join(cols)
        for r in rows:
            vals = []
            for c in cols:
                v = r.get(c)
                if v is None:
                    vals.append("NULL")
                elif isinstance(v, (int, float)) and not isinstance(v, bool):
                    vals.append(str(v))
                else:
                    escaped = str(v).replace("'", "''")
                    vals.append(f"'{escaped}'")
            lines.append(f"INSERT INTO {table_name} ({col_list}) VALUES ({', '.join(vals)});")
        return "\n".join(lines)
    if fmt == "html":
        ths = "".join(f"<th>{c}</th>" for c in cols)
        trs = []
        for r in rows:
            tds = "".join(f"<td>{'' if r.get(c) is None else r.get(c)}</td>" for c in cols)
            trs.append(f"<tr>{tds}</tr>")
        return f"<table><thead><tr>{ths}</tr></thead><tbody>{''.join(trs)}</tbody></table>"
    if fmt == "xml":
        out = ["<RESULTS>"]
        for r in rows:
            out.append("  <ROW>")
            for c in cols:
                v = "" if r.get(c) is None else str(r.get(c)).replace("&", "&amp;").replace("<", "&lt;")
                out.append(f"    <COLUMN NAME=\"{c}\">{v}</COLUMN>")
            out.append("  </ROW>")
        out.append("</RESULTS>")
        return "\n".join(out)
    return json.dumps(rows, ensure_ascii=False)


def _bind_oracledb_type(dtype: str):
    if oracledb is None:
        return None
    mapping = {
        "VARCHAR2": oracledb.DB_TYPE_VARCHAR,
        "NVARCHAR2": oracledb.DB_TYPE_NVARCHAR,
        "CHAR": oracledb.DB_TYPE_CHAR,
        "NCHAR": oracledb.DB_TYPE_NCHAR,
        "NUMBER": oracledb.DB_TYPE_NUMBER,
        "FLOAT": oracledb.DB_TYPE_NUMBER,
        "BINARY_FLOAT": oracledb.DB_TYPE_BINARY_FLOAT,
        "BINARY_DOUBLE": oracledb.DB_TYPE_BINARY_DOUBLE,
        "DATE": oracledb.DB_TYPE_DATE,
        "TIMESTAMP": oracledb.DB_TYPE_TIMESTAMP,
        "TIMESTAMP_WITH_TIME_ZONE": oracledb.DB_TYPE_TIMESTAMP_TZ,
        "TIMESTAMP_WITH_LOCAL_TIME_ZONE": oracledb.DB_TYPE_TIMESTAMP_LTZ,
        "INTERVAL_DAY_TO_SECOND": oracledb.DB_TYPE_INTERVAL_DS,
        "INTERVALDS": oracledb.DB_TYPE_INTERVAL_DS,
        "INTERVAL_YEAR_TO_MONTH": oracledb.DB_TYPE_INTERVAL_YM,
        "INTERVALYM": oracledb.DB_TYPE_INTERVAL_YM,
        "RAW": oracledb.DB_TYPE_RAW,
        "LONG": oracledb.DB_TYPE_LONG,
        "LONG_RAW": oracledb.DB_TYPE_LONG_RAW,
        "ROWID": oracledb.DB_TYPE_ROWID,
        "UROWID": oracledb.DB_TYPE_UROWID,
        "CLOB": oracledb.DB_TYPE_CLOB,
        "NCLOB": oracledb.DB_TYPE_NCLOB,
        "BLOB": oracledb.DB_TYPE_BLOB,
        "BFILE": oracledb.DB_TYPE_BFILE,
        "JSON": oracledb.DB_TYPE_JSON,
        "XML": oracledb.DB_TYPE_CLOB,
        "REFCURSOR": oracledb.DB_TYPE_CURSOR,
        "SYS_REFCURSOR": oracledb.DB_TYPE_CURSOR,
    }
    return mapping.get((dtype or "VARCHAR2").upper(), oracledb.DB_TYPE_VARCHAR)


def _coerce_bind_value(val: Any, dtype: str) -> Any:
    if val is None or val == "":
        return None
    dt = (dtype or "VARCHAR2").upper()
    if dt in ("NUMBER", "FLOAT", "BINARY_FLOAT", "BINARY_DOUBLE"):
        s = str(val).strip()
        return float(s) if "." in s else int(s)
    if dt == "DATE" and isinstance(val, str):
        for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d"):
            try:
                return datetime.datetime.strptime(val.strip(), fmt)
            except ValueError:
                pass
    if dt.startswith("TIMESTAMP") and isinstance(val, str):
        try:
            return datetime.datetime.fromisoformat(val.strip())
        except ValueError:
            pass
    if dt == "JSON" and isinstance(val, str):
        return json.loads(val)
    if dt in ("RAW", "BLOB") and isinstance(val, str):
        return bytes.fromhex(val.removeprefix("0x"))
    return val


@dataclass
class OpenCursor:
    cursor_id: str
    session_id: str
    sql: str
    cursor: Any
    metadata: List[Dict[str, Any]]
    page_size: int
    offset: int = 0
    exhausted: bool = False
    format_hint: Optional[str] = None

    def fetch_page(self, page_size: Optional[int] = None) -> Dict[str, Any]:
        limit = int(page_size or self.page_size or 100)
        if self.exhausted:
            return {
                "cursorId": self.cursor_id,
                "metadata": self.metadata,
                "items": [],
                "hasMore": False,
                "offset": self.offset,
                "limit": limit,
                "count": 0,
            }
        raw_rows = self.cursor.fetchmany(limit + 1)
        has_more = len(raw_rows) > limit
        page_rows = raw_rows[:limit]
        if not has_more:
            self.exhausted = True
        else:
            # Keep the peeked row buffered in Python by storing it
            self._peek = raw_rows[limit]  # type: ignore[attr-defined]

        items = _rows_to_dicts(page_rows, self.metadata)
        start_offset = self.offset
        self.offset += len(items)
        return {
            "cursorId": self.cursor_id,
            "metadata": self.metadata,
            "items": items,
            "hasMore": has_more,
            "offset": start_offset,
            "limit": limit,
            "count": len(items),
        }

    def fetch_next(self, page_size: Optional[int] = None) -> Dict[str, Any]:
        limit = int(page_size or self.page_size or 100)
        if self.exhausted:
            return {
                "cursorId": self.cursor_id,
                "metadata": self.metadata,
                "items": [],
                "hasMore": False,
                "offset": self.offset,
                "limit": limit,
                "count": 0,
            }
        buffered: List[Any] = []
        peek = getattr(self, "_peek", None)
        if peek is not None:
            buffered.append(peek)
            delattr(self, "_peek")
        needed = limit + 1 - len(buffered)
        if needed > 0:
            buffered.extend(self.cursor.fetchmany(needed))
        has_more = len(buffered) > limit
        page_rows = buffered[:limit]
        if has_more:
            self._peek = buffered[limit]  # type: ignore[attr-defined]
        else:
            self.exhausted = True
        items = _rows_to_dicts(page_rows, self.metadata)
        start_offset = self.offset
        self.offset += len(items)
        return {
            "cursorId": self.cursor_id,
            "metadata": self.metadata,
            "items": items,
            "hasMore": has_more,
            "offset": start_offset,
            "limit": limit,
            "count": len(items),
        }

    def close(self) -> None:
        self.exhausted = True
        try:
            self.cursor.close()
        except Exception:
            pass


def enable_dbms_output(conn: Any, buffer_size: int = 1_000_000) -> None:
    try:
        with conn.cursor() as cur:
            cur.callproc("DBMS_OUTPUT.ENABLE", [buffer_size])
    except Exception:
        pass


def fetch_dbms_output(conn: Any, max_lines: int = 1000) -> List[str]:
    if oracledb is None:
        return []
    lines: List[str] = []
    try:
        with conn.cursor() as cur:
            lines_var = cur.arrayvar(str, max_lines)
            num_var = cur.var(int)
            num_var.setvalue(0, max_lines)
            cur.callproc("DBMS_OUTPUT.GET_LINES", [lines_var, num_var])
            count = int(num_var.getvalue() or 0)
            raw = lines_var.getvalue() or []
            lines = [str(x) if x is not None else "" for x in raw[:count]]
    except Exception:
        pass
    return lines


def execute_single_statement(
    conn: Any,
    session_id: str,
    sql: str,
    binds: Optional[List[Dict[str, Any]]] = None,
    substitutions: Optional[Dict[str, str]] = None,
    page_size: int = 100,
    dbms_output: bool = True,
    cursors_registry: Optional[Dict[str, OpenCursor]] = None,
    dialect: Optional[Any] = None,
) -> Dict[str, Any]:
    """Execute one SQL/PLSQL statement on any dialect and return `SqlStatementResponse`."""
    dialect_name = getattr(dialect, "name", "oracle")
    effective_sql = apply_substitutions(sql, substitutions or {})
    stmt_type = classify_statement(effective_sql)
    format_hint = extract_magic_format_hint(effective_sql)
    t0 = time.perf_counter()

    resp: Dict[str, Any] = {
        "statementId": 1,
        "statementType": stmt_type,
        "statementText": effective_sql,
        "dialect": dialect_name,
        "response": [],
    }
    if stmt_type == "query" and dialect_name == "oracle":
        resp["statementSqlId"] = compute_oracle_sql_id(effective_sql)
    if format_hint:
        resp["formatHint"] = format_hint

    cur = conn.cursor()
    try:
        cur.arraysize = max(50, min(int(page_size), 1000))
    except Exception:
        pass
    bind_params: Any = {}
    out_vars: List[tuple[Dict[str, Any], Any]] = []

    try:
        exec_sql = effective_sql
        if dialect_name == "oracle":
            for b in binds or []:
                name = b["name"]
                dtype = (b.get("dataType") or "VARCHAR2").upper()
                mode = (b.get("mode") or "IN").upper()
                ora_type = _bind_oracledb_type(dtype)
                if mode in ("OUT", "INOUT", "RETURNING") or dtype in ("REFCURSOR", "SYS_REFCURSOR"):
                    var = cur.var(ora_type)
                    if mode == "INOUT" and b.get("value") not in (None, ""):
                        var.setvalue(0, _coerce_bind_value(b.get("value"), dtype))
                    bind_params[name] = var
                    out_vars.append((b, var))
                else:
                    bind_params[name] = _coerce_bind_value(b.get("value"), dtype)
        elif binds:
            coerced_binds = [
                {**b, "value": _coerce_bind_value(b.get("value"), b.get("dataType") or "VARCHAR2")}
                for b in binds
            ]
            exec_sql, bind_params = dialect.prepare_exec(effective_sql, coerced_binds)

        if bind_params:
            cur.execute(exec_sql, bind_params)
        else:
            cur.execute(exec_sql)

        elapsed_ms = int((time.perf_counter() - t0) * 1000)
        resp["elapsedMs"] = elapsed_ms

        if cur.description:
            meta = _describe_metadata(cur.description)
            cursor_id = uuid.uuid4().hex[:12]
            oc = OpenCursor(
                cursor_id=cursor_id,
                session_id=session_id,
                sql=effective_sql,
                cursor=cur,
                metadata=meta,
                page_size=page_size,
                format_hint=format_hint,
            )
            page = oc.fetch_page(page_size)
            if not page["hasMore"]:
                oc.close()
            elif cursors_registry is not None:
                cursors_registry[cursor_id] = oc
            resp["resultSet"] = page
            if format_hint:
                resp["formattedOutput"] = format_result_magic(format_hint, meta, page["items"])
        else:
            rowcount = cur.rowcount if cur.rowcount is not None and cur.rowcount >= 0 else 0
            resp["result"] = rowcount
            if stmt_type == "dml":
                resp["response"].append(f"{rowcount} row(s) affected ({elapsed_ms} ms)")
            elif stmt_type == "plsql":
                resp["response"].append(f"PL/SQL procedure successfully completed ({elapsed_ms} ms)")
            elif stmt_type == "ddl":
                resp["response"].append(f"DDL statement executed ({elapsed_ms} ms)")
            elif stmt_type == "transaction-control":
                resp["response"].append(f"Transaction command completed ({elapsed_ms} ms)")
            else:
                resp["response"].append(f"Statement executed ({elapsed_ms} ms)")

            # Collect OUT / INOUT / SYS_REFCURSOR binds
            if out_vars:
                out_binds: List[Dict[str, Any]] = []
                ref_cursors: List[Dict[str, Any]] = []
                for b_def, var in out_vars:
                    val = var.getvalue()
                    dtype = (b_def.get("dataType") or "VARCHAR2").upper()
                    if dtype in ("REFCURSOR", "SYS_REFCURSOR") and val is not None:
                        rc_meta = _describe_metadata(val.description)
                        rc_id = uuid.uuid4().hex[:12]
                        rc_oc = OpenCursor(
                            cursor_id=rc_id,
                            session_id=session_id,
                            sql=effective_sql,
                            cursor=val,
                            metadata=rc_meta,
                            page_size=page_size,
                        )
                        rc_page = rc_oc.fetch_page(page_size)
                        if not rc_page["hasMore"]:
                            rc_oc.close()
                        elif cursors_registry is not None:
                            cursors_registry[rc_id] = rc_oc
                        ref_cursors.append({"bindName": b_def["name"], "resultSet": rc_page})
                        out_binds.append({**b_def, "value": f"<REF CURSOR: {rc_page['count']} rows>"})
                    else:
                        out_binds.append({**b_def, "value": _serialize_cell(val)})
                resp["binds"] = out_binds
                if ref_cursors:
                    resp["refCursors"] = ref_cursors
                    if "resultSet" not in resp:
                        resp["resultSet"] = ref_cursors[0]["resultSet"]
            cur.close()

        if dbms_output:
            out_lines = dialect.fetch_output(conn) if dialect is not None else fetch_dbms_output(conn)
            if out_lines:
                resp["response"].extend(out_lines)
        return resp
    except Exception as exc:
        try:
            cur.close()
        except Exception:
            pass
        resp["elapsedMs"] = int((time.perf_counter() - t0) * 1000)
        resp["error"] = (
            dialect.format_error(exc, effective_sql)
            if dialect is not None
            else format_oracle_error(exc, effective_sql)
        )
        return resp


def execute_script(
    conn: Any,
    session_id: str,
    script: str,
    binds: Optional[List[Dict[str, Any]]] = None,
    substitutions: Optional[Dict[str, str]] = None,
    page_size: int = 100,
    dbms_output: bool = True,
    cursors_registry: Optional[Dict[str, OpenCursor]] = None,
    dialect: Optional[Any] = None,
) -> Dict[str, Any]:
    """Execute a multi-statement SQL script, returning `SqlScriptResponse`."""
    spans = split_statements(script)
    items: List[Dict[str, Any]] = []
    for idx, sp in enumerate(spans, start=1):
        res = execute_single_statement(
            conn=conn,
            session_id=session_id,
            sql=sp.text,
            binds=binds,
            substitutions=substitutions,
            page_size=page_size,
            dbms_output=dbms_output,
            cursors_registry=cursors_registry,
            dialect=dialect,
        )
        res["statementId"] = idx
        res["statementPos"] = {"startLine": sp.start_line + 1, "endLine": sp.end_line + 1}
        items.append(res)
    return {"items": items, "hasMore": False}


def explain_plan(conn: Any, sql: str, format_opts: str = "ALLSTATS LAST +OUTLINE +PREDICATE +ALIAS") -> Dict[str, Any]:
    """Run EXPLAIN PLAN FOR <sql> and fetch DBMS_XPLAN.DISPLAY output."""
    stmt_id = f"SSQL_{uuid.uuid4().hex[:8].upper()}"
    with conn.cursor() as cur:
        cur.execute(f"EXPLAIN PLAN SET STATEMENT_ID = '{stmt_id}' FOR {sql}")
        cur.execute(
            "SELECT PLAN_TABLE_OUTPUT FROM TABLE(DBMS_XPLAN.DISPLAY(statement_id => :sid, format => :fmt))",
            {"sid": stmt_id, "fmt": format_opts},
        )
        lines = [row[0] for row in cur.fetchall()]
    return {
        "statementId": stmt_id,
        "sqlId": compute_oracle_sql_id(sql),
        "lines": lines,
    }
