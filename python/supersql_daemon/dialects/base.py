"""Base dialect contract & shared SQL bind translation helpers."""

from __future__ import annotations

import re
from typing import Any, Dict, List, Optional, Tuple

from ..prepare import _iter_code_segments


def normalize_dialect_name(name: Optional[str]) -> str:
    d = (name or "oracle").strip().lower()
    if d in ("pg", "postgres", "postgresql"):
        return "postgres"
    if d in ("mysql", "mariadb"):
        return "mysql"
    if d in ("sqlite", "sqlite3"):
        return "sqlite"
    return "oracle"


def translate_colon_binds_to_pyformat(sql: str) -> str:
    """Convert Oracle-style `:bind_name` to DB-API pyformat `%(bind_name)s`.

    Safely skips string literals, comments, PostgreSQL `::type` casts, and `:=` assignments.
    """
    bind_re = re.compile(r"(?<![:\w]):([A-Za-z_][A-Za-z0-9_$#]*)")
    out: List[str] = []
    last = 0
    for start, seg in _iter_code_segments(sql):
        if start > last:
            out.append(sql[last:start])
        def _repl(m: re.Match[str]) -> str:
            abs_end = start + m.end()
            # Skip := or ::
            if abs_end < len(sql) and sql[abs_end] in ("=", ":"):
                return m.group(0)
            name = m.group(1)
            if name.upper() in ("NEW", "OLD"):
                return m.group(0)
            return f"%({name})s"
        out.append(bind_re.sub(_repl, seg))
        last = start + len(seg)
    if last < len(sql):
        out.append(sql[last:])
    return "".join(out)


def build_mermaid_erd(
    schema: str,
    fks: List[Dict[str, Any]],
    columns_fn,
    table_name: Optional[str] = None,
) -> Dict[str, Any]:
    if table_name:
        target = table_name.lower()
        fks = [f for f in fks if f["table"].lower() == target or f["refTable"].lower() == target]
    involved = sorted(
        {t for f in fks for t in (f["table"], f["refTable"])}
        | ({table_name} if table_name else set())
    )
    lines = ["erDiagram"]
    for tbl in involved:
        cols = columns_fn(tbl)
        lines.append(f"    {tbl} {{")
        for c in cols[:20]:
            badge = " PK" if c.get("isPk") else (" FK" if c.get("fkTable") else "")
            dtype = str(c.get("dataType") or "TEXT").replace(" ", "_")
            lines.append(f"        {dtype} {c['name']}{badge}")
        lines.append("    }")
    for f in fks:
        lines.append(f"    {f['refTable']} ||--o{{ {f['table']} : \"{f['column']}\"")
    return {
        "schema": schema,
        "tables": involved,
        "relationships": fks,
        "mermaid": "\n".join(lines),
    }


class BaseDialect:
    name: str = "base"
    default_port: Optional[int] = None

    def connect(
        self,
        conn_def: Dict[str, Any],
        password: Optional[str],
        wallet_password: Optional[str] = None,
        tns_admin: Optional[str] = None,
    ) -> Any:
        raise NotImplementedError

    def server_version(self, conn: Any) -> str:
        return ""

    def enable_output(self, conn: Any) -> None:
        pass

    def fetch_output(self, conn: Any) -> List[str]:
        return []

    def set_read_only(self, conn: Any) -> None:
        pass

    def cancel(self, conn: Any) -> None:
        if hasattr(conn, "cancel"):
            conn.cancel()

    def current_schema(self, conn: Any) -> str:
        return ""

    def list_schemas(self, conn: Any) -> List[str]:
        return []

    def list_tables(self, conn: Any, schema: Optional[str] = None, include_views: bool = True) -> List[Dict[str, Any]]:
        return []

    def list_objects(self, conn: Any, schema: Optional[str] = None, object_type: Optional[str] = None) -> List[Dict[str, Any]]:
        return []

    def list_columns(self, conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        return []

    def list_constraints(self, conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        return []

    def list_indexes(self, conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        return []

    def list_foreign_keys(self, conn: Any, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        return []

    def get_ddl(self, conn: Any, object_type: str, object_name: str, schema: Optional[str] = None) -> str:
        return ""

    def get_source(self, conn: Any, object_type: str, object_name: str, schema: Optional[str] = None) -> str:
        return self.get_ddl(conn, object_type, object_name, schema)

    def get_errors(self, conn: Any, object_name: Optional[str] = None, object_type: Optional[str] = None, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        return []

    def list_invalid_objects(self, conn: Any, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        return []

    def search_source(self, conn: Any, pattern: str, schema: Optional[str] = None, limit: int = 200) -> List[Dict[str, Any]]:
        return []

    def list_dependencies(self, conn: Any, object_name: str, schema: Optional[str] = None) -> Dict[str, Any]:
        return {"object": object_name, "usedBy": [], "dependsOn": []}

    def list_package_members(self, conn: Any, package_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        return []

    def build_erd(self, conn: Any, table_name: Optional[str] = None, schema: Optional[str] = None) -> Dict[str, Any]:
        sch = schema or self.current_schema(conn)
        fks = self.list_foreign_keys(conn, sch)
        return build_mermaid_erd(sch, fks, lambda t: self.list_columns(conn, t, sch), table_name)

    def explain_plan(self, conn: Any, sql: str, fmt: Optional[str] = None) -> Dict[str, Any]:
        raise NotImplementedError

    def prepare_exec(self, sql: str, binds: Optional[List[Dict[str, Any]]]) -> Tuple[str, Any]:
        if not binds:
            return sql, None
        translated = translate_colon_binds_to_pyformat(sql)
        params = {b["name"]: (None if b.get("value") == "" else b.get("value")) for b in binds}
        return translated, params

    def format_error(self, exc: Exception, sql: str = "") -> Dict[str, Any]:
        return {"errorCode": type(exc).__name__, "message": str(exc).strip()}
