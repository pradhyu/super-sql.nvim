"""MySQL / MariaDB dialect adapter powered by pure-Python PyMySQL."""

from __future__ import annotations

from typing import Any, Dict, List, Optional

try:
    import pymysql
except ImportError:  # pragma: no cover
    pymysql = None  # type: ignore

from .base import BaseDialect

MYSQL_HINTS = {
    1045: ("Access denied for user.", "Verify username/password in :SuperSql connection add / vault."),
    1054: ("Unknown column in field list.", "Verify column name and table alias."),
    1062: ("Duplicate entry for unique/primary key.", "Check duplicate keys or use INSERT ... ON DUPLICATE KEY UPDATE."),
    1064: ("MySQL SQL syntax error.", "Check syntax near the reported token."),
    1146: ("Table does not exist.", "Verify database/schema name and table spelling."),
    1451: ("Cannot delete/update parent row (FK constraint).", "Delete or update dependent child rows first."),
    1452: ("Cannot add/update child row (FK parent missing).", "Insert the referenced parent row first."),
}


class MySqlDialect(BaseDialect):
    name = "mysql"
    default_port = 3306

    def connect(
        self,
        conn_def: Dict[str, Any],
        password: Optional[str],
        wallet_password: Optional[str] = None,
        tns_admin: Optional[str] = None,
    ) -> Any:
        if pymysql is None:
            raise RuntimeError("pymysql is not installed. Run :SuperSql bootstrap or pip install pymysql.")
        kwargs: Dict[str, Any] = {
            "host": conn_def.get("host") or "localhost",
            "port": int(conn_def.get("port") or 3306),
            "user": conn_def.get("user") or "root",
            "password": password or "",
            "database": conn_def.get("database") or conn_def.get("service_name") or None,
            "charset": "utf8mb4",
            "autocommit": False,
        }
        if conn_def.get("ssl"):
            kwargs["ssl"] = {"ssl": {}}
        return pymysql.connect(**kwargs)

    def server_version(self, conn: Any) -> str:
        try:
            return f"MySQL {conn.get_server_info()}"
        except Exception:
            return "MySQL"

    def set_read_only(self, conn: Any) -> None:
        try:
            with conn.cursor() as cur:
                cur.execute("SET SESSION TRANSACTION READ ONLY")
        except Exception:
            pass

    def cancel(self, conn: Any) -> None:
        # MySQL cancels running queries via KILL QUERY <thread_id> on a sibling connection if needed
        try:
            tid = conn.thread_id()
            if tid:
                with conn.cursor() as cur:
                    cur.execute(f"KILL QUERY {int(tid)}")
        except Exception:
            pass

    def current_schema(self, conn: Any) -> str:
        with conn.cursor() as cur:
            cur.execute("SELECT DATABASE()")
            row = cur.fetchone()
            return str(row[0]) if row and row[0] else ""

    def list_schemas(self, conn: Any) -> List[str]:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT schema_name
                  FROM information_schema.schemata
                 WHERE schema_name NOT IN ('information_schema', 'mysql', 'performance_schema', 'sys')
                 ORDER BY schema_name
                """
            )
            return [str(r[0]) for r in cur.fetchall()]

    def list_tables(self, conn: Any, schema: Optional[str] = None, include_views: bool = True) -> List[Dict[str, Any]]:
        sch = schema or self.current_schema(conn)
        type_clause = "" if include_views else "AND table_type = 'BASE TABLE'"
        with conn.cursor() as cur:
            cur.execute(
                f"""
                SELECT table_schema,
                       table_name,
                       CASE table_type WHEN 'VIEW' THEN 'VIEW' ELSE 'TABLE' END AS otype,
                       table_rows,
                       COALESCE(table_comment, '')
                  FROM information_schema.tables
                 WHERE table_schema = %s
                   {type_clause}
                 ORDER BY otype, table_name
                """,
                (sch,),
            )
            return [
                {"schema": r[0], "name": r[1], "type": r[2], "numRows": r[3], "comments": r[4] or ""}
                for r in cur.fetchall()
            ]

    def list_objects(self, conn: Any, schema: Optional[str] = None, object_type: Optional[str] = None) -> List[Dict[str, Any]]:
        sch = schema or self.current_schema(conn)
        out: List[Dict[str, Any]] = []
        for t in self.list_tables(conn, sch, include_views=True):
            if not object_type or t["type"] == object_type.upper():
                out.append({"schema": t["schema"], "name": t["name"], "type": t["type"], "status": "VALID"})
        if not object_type or object_type.upper() in ("PROCEDURE", "FUNCTION"):
            with conn.cursor() as cur:
                cur.execute(
                    """
                    SELECT routine_schema, routine_name, routine_type
                      FROM information_schema.routines
                     WHERE routine_schema = %s
                     ORDER BY routine_type, routine_name
                    """,
                    (sch,),
                )
                for r in cur.fetchall():
                    if not object_type or str(r[2]).upper() == object_type.upper():
                        out.append({"schema": r[0], "name": r[1], "type": str(r[2]).upper(), "status": "VALID"})
        return out

    def list_columns(self, conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        sch = schema or self.current_schema(conn)
        fk_map: Dict[str, tuple[str, str]] = {}
        for fk in self.list_foreign_keys(conn, sch):
            if fk["table"].lower() == table_name.lower():
                fk_map[fk["column"].lower()] = (fk["refTable"], fk["refColumn"])

        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT ordinal_position,
                       column_name,
                       data_type,
                       column_type,
                       is_nullable,
                       column_key,
                       COALESCE(column_comment, '')
                  FROM information_schema.columns
                 WHERE table_schema = %s AND table_name = %s
                 ORDER BY ordinal_position
                """,
                (sch, table_name),
            )
            cols = []
            for r in cur.fetchall():
                fk = fk_map.get(str(r[1]).lower())
                cols.append({
                    "columnId": r[0],
                    "name": r[1],
                    "dataType": str(r[2]).upper(),
                    "displayType": str(r[3]),
                    "nullable": r[4] == "YES",
                    "isPk": r[5] == "PRI",
                    "fkTable": fk[0] if fk else None,
                    "fkColumn": fk[1] if fk else None,
                    "comments": r[6] or "",
                    "table": table_name,
                    "schema": sch,
                })
            return cols

    def list_constraints(self, conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        sch = schema or self.current_schema(conn)
        code_map = {"PRIMARY KEY": "P", "FOREIGN KEY": "R", "UNIQUE": "U", "CHECK": "C"}
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT tc.constraint_name,
                       tc.constraint_type,
                       GROUP_CONCAT(kcu.column_name ORDER BY kcu.ordinal_position SEPARATOR ', ') AS cols,
                       MAX(kcu.referenced_table_name) AS ref_table,
                       GROUP_CONCAT(kcu.referenced_column_name ORDER BY kcu.ordinal_position SEPARATOR ', ') AS ref_cols
                  FROM information_schema.table_constraints tc
                  LEFT JOIN information_schema.key_column_usage kcu
                    ON tc.constraint_schema = kcu.constraint_schema
                   AND tc.table_name = kcu.table_name
                   AND tc.constraint_name = kcu.constraint_name
                 WHERE tc.table_schema = %s AND tc.table_name = %s
                 GROUP BY tc.constraint_name, tc.constraint_type
                 ORDER BY tc.constraint_type, tc.constraint_name
                """,
                (sch, table_name),
            )
            out = []
            for r in cur.fetchall():
                ctype = str(r[1]).upper()
                out.append({
                    "name": r[0],
                    "type": ctype,
                    "typeCode": code_map.get(ctype, ctype[:1]),
                    "status": "ENABLED",
                    "columns": r[2] or "",
                    "refTable": r[3],
                    "refColumns": r[4] or "",
                    "condition": "",
                })
            return out

    def list_indexes(self, conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        sch = schema or self.current_schema(conn)
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT index_name,
                       index_type,
                       CASE WHEN non_unique = 0 THEN 'UNIQUE' ELSE 'NONUNIQUE' END AS uniqueness,
                       GROUP_CONCAT(column_name ORDER BY seq_in_index SEPARATOR ', ') AS cols
                  FROM information_schema.statistics
                 WHERE table_schema = %s AND table_name = %s
                 GROUP BY index_name, index_type, non_unique
                 ORDER BY non_unique, index_name
                """,
                (sch, table_name),
            )
            return [
                {"name": r[0], "type": r[1], "uniqueness": r[2], "status": "VALID", "columns": r[3] or ""}
                for r in cur.fetchall()
            ]

    def list_foreign_keys(self, conn: Any, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        sch = schema or self.current_schema(conn)
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT table_name, column_name, referenced_table_name, referenced_column_name, constraint_name
                  FROM information_schema.key_column_usage
                 WHERE table_schema = %s AND referenced_table_name IS NOT NULL
                 ORDER BY table_name, ordinal_position
                """,
                (sch,),
            )
            return [
                {"table": r[0], "column": r[1], "refTable": r[2], "refColumn": r[3], "constraint": r[4]}
                for r in cur.fetchall()
            ]

    def get_ddl(self, conn: Any, object_type: str, object_name: str, schema: Optional[str] = None) -> str:
        sch = schema or self.current_schema(conn)
        otype = object_type.upper()
        ident = f"`{sch}`.`{object_name}`" if sch else f"`{object_name}`"
        stmt_map = {
            "TABLE": f"SHOW CREATE TABLE {ident}",
            "VIEW": f"SHOW CREATE VIEW {ident}",
            "PROCEDURE": f"SHOW CREATE PROCEDURE {ident}",
            "FUNCTION": f"SHOW CREATE FUNCTION {ident}",
            "TRIGGER": f"SHOW CREATE TRIGGER {ident}",
        }
        sql = stmt_map.get(otype, f"SHOW CREATE TABLE {ident}")
        with conn.cursor() as cur:
            cur.execute(sql)
            row = cur.fetchone()
            if not row:
                return ""
            # SHOW CREATE TABLE returns (name, ddl); SHOW CREATE PROCEDURE returns (name, mode, ddl, ...)
            ddl = row[2] if otype in ("PROCEDURE", "FUNCTION", "TRIGGER") and len(row) > 2 else row[1]
            return str(ddl) + ";"

    def explain_plan(self, conn: Any, sql: str, fmt: Optional[str] = None) -> Dict[str, Any]:
        with conn.cursor() as cur:
            try:
                cur.execute(f"EXPLAIN FORMAT=TREE {sql}")
                lines = [str(r[0]) for r in cur.fetchall()]
            except Exception:
                cur.execute(f"EXPLAIN {sql}")
                cols = [d[0] for d in (cur.description or [])]
                lines = [" | ".join(cols)]
                for r in cur.fetchall():
                    lines.append(" | ".join("" if v is None else str(v) for v in r))
        return {"lines": lines}

    def format_error(self, exc: Exception, sql: str = "") -> Dict[str, Any]:
        code = exc.args[0] if getattr(exc, "args", None) and isinstance(exc.args[0], int) else 0
        msg = exc.args[1] if getattr(exc, "args", None) and len(exc.args) > 1 else str(exc)
        cause, action = MYSQL_HINTS.get(code, (None, None))
        res: Dict[str, Any] = {"errorCode": f"MYSQL-{code}", "message": str(msg).strip()}
        if cause:
            res["cause"] = cause
        if action:
            res["action"] = action
        return res
