"""SQLite dialect adapter using Python stdlib sqlite3 (zero extra dependencies)."""

from __future__ import annotations

import sqlite3
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from .base import BaseDialect


class SqliteDialect(BaseDialect):
    name = "sqlite"
    default_port = None

    def connect(
        self,
        conn_def: Dict[str, Any],
        password: Optional[str],
        wallet_password: Optional[str] = None,
        tns_admin: Optional[str] = None,
    ) -> Any:
        raw_path = conn_def.get("database") or conn_def.get("file") or conn_def.get("dsn") or ":memory:"
        db_path = ":memory:" if raw_path == ":memory:" else str(Path(raw_path).expanduser())
        conn = sqlite3.connect(db_path, check_same_thread=False)
        conn.execute("PRAGMA foreign_keys = ON")
        return conn

    def server_version(self, conn: Any) -> str:
        return f"SQLite {sqlite3.sqlite_version}"

    def set_read_only(self, conn: Any) -> None:
        conn.execute("PRAGMA query_only = ON")

    def cancel(self, conn: Any) -> None:
        conn.interrupt()

    def current_schema(self, conn: Any) -> str:
        return "main"

    def list_schemas(self, conn: Any) -> List[str]:
        return ["main"]

    def list_tables(self, conn: Any, schema: Optional[str] = None, include_views: bool = True) -> List[Dict[str, Any]]:
        kinds = "('table', 'view')" if include_views else "('table')"
        cur = conn.execute(
            f"SELECT name, UPPER(type) FROM sqlite_master WHERE type IN {kinds} AND name NOT LIKE 'sqlite_%' ORDER BY type, name"
        )
        return [{"schema": "main", "name": r[0], "type": r[1], "numRows": None, "comments": ""} for r in cur.fetchall()]

    def list_objects(self, conn: Any, schema: Optional[str] = None, object_type: Optional[str] = None) -> List[Dict[str, Any]]:
        cur = conn.execute(
            "SELECT name, UPPER(type) FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name"
        )
        out = []
        for r in cur.fetchall():
            if not object_type or r[1] == object_type.upper():
                out.append({"schema": "main", "name": r[0], "type": r[1], "status": "VALID"})
        return out

    def list_columns(self, conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        safe_tbl = table_name.replace('"', '""')
        fk_map: Dict[str, tuple[str, str]] = {}
        for r in conn.execute(f'PRAGMA foreign_key_list("{safe_tbl}")').fetchall():
            fk_map[str(r[3]).lower()] = (str(r[2]), str(r[4]))
        cols = []
        for r in conn.execute(f'PRAGMA table_info("{safe_tbl}")').fetchall():
            fk = fk_map.get(str(r[1]).lower())
            dtype = str(r[2] or "TEXT")
            cols.append({
                "columnId": int(r[0]) + 1,
                "name": str(r[1]),
                "dataType": dtype.upper().split("(")[0],
                "displayType": dtype,
                "nullable": not bool(r[3]),
                "isPk": bool(r[5]),
                "fkTable": fk[0] if fk else None,
                "fkColumn": fk[1] if fk else None,
                "comments": "",
                "table": table_name,
                "schema": "main",
            })
        return cols

    def list_constraints(self, conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        safe_tbl = table_name.replace('"', '""')
        out: List[Dict[str, Any]] = []
        pks = [str(r[1]) for r in conn.execute(f'PRAGMA table_info("{safe_tbl}")').fetchall() if r[5]]
        if pks:
            out.append({"name": f"PK_{table_name}", "type": "PRIMARY KEY", "typeCode": "P", "status": "ENABLED", "columns": ", ".join(pks)})
        for r in conn.execute(f'PRAGMA foreign_key_list("{safe_tbl}")').fetchall():
            out.append({
                "name": f"FK_{table_name}_{r[3]}",
                "type": "FOREIGN KEY",
                "typeCode": "R",
                "status": "ENABLED",
                "columns": str(r[3]),
                "refTable": str(r[2]),
                "refColumns": str(r[4]),
                "deleteRule": str(r[6]),
            })
        return out

    def list_indexes(self, conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        safe_tbl = table_name.replace('"', '""')
        out = []
        for r in conn.execute(f'PRAGMA index_list("{safe_tbl}")').fetchall():
            iname = str(r[1])
            safe_idx = iname.replace('"', '""')
            icols = [str(ic[2]) for ic in conn.execute(f'PRAGMA index_info("{safe_idx}")').fetchall()]
            out.append({
                "name": iname,
                "type": "BTREE",
                "uniqueness": "UNIQUE" if r[2] else "NONUNIQUE",
                "status": "VALID",
                "columns": ", ".join(icols),
            })
        return out

    def list_foreign_keys(self, conn: Any, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        fks = []
        for t in self.list_tables(conn, "main", include_views=False):
            safe_tbl = t["name"].replace('"', '""')
            for r in conn.execute(f'PRAGMA foreign_key_list("{safe_tbl}")').fetchall():
                fks.append({
                    "table": t["name"],
                    "column": str(r[3]),
                    "refTable": str(r[2]),
                    "refColumn": str(r[4]),
                    "constraint": f"FK_{t['name']}_{r[3]}",
                })
        return fks

    def get_ddl(self, conn: Any, object_type: str, object_name: str, schema: Optional[str] = None) -> str:
        row = conn.execute(
            "SELECT sql FROM sqlite_master WHERE LOWER(name) = LOWER(?) AND sql IS NOT NULL LIMIT 1",
            (object_name,),
        ).fetchone()
        return (str(row[0]) + ";") if row and row[0] else ""

    def explain_plan(self, conn: Any, sql: str, fmt: Optional[str] = None) -> Dict[str, Any]:
        cur = conn.execute(f"EXPLAIN QUERY PLAN {sql}")
        lines = [f"[{r[0]}] (parent={r[1]}) {r[3]}" for r in cur.fetchall()]
        return {"lines": lines}

    def prepare_exec(self, sql: str, binds: Optional[List[Dict[str, Any]]]) -> Tuple[str, Any]:
        if not binds:
            return sql, None
        return sql, {b["name"]: (None if b.get("value") == "" else b.get("value")) for b in binds}

    def format_error(self, exc: Exception, sql: str = "") -> Dict[str, Any]:
        return {"errorCode": "SQLITE-ERROR", "message": str(exc).strip()}
