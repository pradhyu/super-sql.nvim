"""PostgreSQL dialect adapter powered by psycopg 3."""

from __future__ import annotations

from typing import Any, Dict, List, Optional

try:
    import psycopg
except ImportError:  # pragma: no cover
    psycopg = None  # type: ignore

from .base import BaseDialect

PG_HINTS = {
    "42P01": ("Undefined table or relation.", "Check schema qualification (e.g. public.table) and table spelling."),
    "42703": ("Undefined column.", "Verify column spelling or double-quoted case-sensitive identifier."),
    "23505": ("Unique constraint violation.", "Resolve duplicate key or use INSERT ... ON CONFLICT DO UPDATE."),
    "23503": ("Foreign key constraint violation.", "Ensure referenced parent row exists or delete dependent child rows first."),
    "28P01": ("Invalid password / authentication failed.", "Update credentials in :SuperSql connection add / vault."),
    "42601": ("SQL syntax error.", "Check syntax near the reported line/column."),
}


class PostgresDialect(BaseDialect):
    name = "postgres"
    default_port = 5432

    def connect(
        self,
        conn_def: Dict[str, Any],
        password: Optional[str],
        wallet_password: Optional[str] = None,
        tns_admin: Optional[str] = None,
    ) -> Any:
        if psycopg is None:
            raise RuntimeError("psycopg is not installed. Run :SuperSql bootstrap or pip install 'psycopg[binary]'.")
        if conn_def.get("dsn"):
            conn = psycopg.connect(conn_def["dsn"], autocommit=False)
        else:
            kwargs: Dict[str, Any] = {
                "host": conn_def.get("host") or "localhost",
                "port": int(conn_def.get("port") or 5432),
                "dbname": conn_def.get("database") or conn_def.get("service_name") or "postgres",
                "user": conn_def.get("user") or "postgres",
                "autocommit": False,
            }
            if password is not None:
                kwargs["password"] = password
            if conn_def.get("sslmode"):
                kwargs["sslmode"] = conn_def["sslmode"]
            conn = psycopg.connect(**kwargs)

        # Attach notice collector (PostgreSQL equivalent of DBMS_OUTPUT)
        notices: List[str] = []
        conn._supersql_notices = notices  # type: ignore[attr-defined]
        conn.add_notice_handler(lambda diag: notices.append(diag.message_primary or str(diag)))
        return conn

    def server_version(self, conn: Any) -> str:
        ver = getattr(conn.info, "server_version", None) if hasattr(conn, "info") else None
        if isinstance(ver, int):
            return f"PostgreSQL {ver // 10000}.{(ver // 100) % 100}.{ver % 100}"
        return "PostgreSQL"

    def fetch_output(self, conn: Any) -> List[str]:
        notices = getattr(conn, "_supersql_notices", None)
        if not notices:
            return []
        out = list(notices)
        notices.clear()
        return out

    def set_read_only(self, conn: Any) -> None:
        try:
            with conn.cursor() as cur:
                cur.execute("SET SESSION CHARACTERISTICS AS TRANSACTION READ ONLY")
            conn.commit()
        except Exception:
            pass

    def current_schema(self, conn: Any) -> str:
        with conn.cursor() as cur:
            cur.execute("SELECT current_schema()")
            row = cur.fetchone()
            return str(row[0]) if row and row[0] else "public"

    def list_schemas(self, conn: Any) -> List[str]:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT schema_name
                  FROM information_schema.schemata
                 WHERE schema_name NOT IN ('pg_catalog', 'information_schema')
                   AND schema_name NOT LIKE 'pg_toast%'
                   AND schema_name NOT LIKE 'pg_temp%'
                 ORDER BY schema_name
                """
            )
            return [str(r[0]) for r in cur.fetchall()]

    def list_tables(self, conn: Any, schema: Optional[str] = None, include_views: bool = True) -> List[Dict[str, Any]]:
        sch = schema or self.current_schema(conn)
        kinds = "('r','p','f','v','m')" if include_views else "('r','p','f')"
        with conn.cursor() as cur:
            cur.execute(
                f"""
                SELECT n.nspname,
                       c.relname,
                       CASE c.relkind WHEN 'v' THEN 'VIEW' WHEN 'm' THEN 'MATERIALIZED VIEW' ELSE 'TABLE' END AS otype,
                       CASE WHEN c.reltuples >= 0 THEN c.reltuples::bigint ELSE NULL END AS est_rows,
                       COALESCE(obj_description(c.oid, 'pg_class'), '') AS comments
                  FROM pg_class c
                  JOIN pg_namespace n ON n.oid = c.relnamespace
                 WHERE n.nspname = %s
                   AND c.relkind IN {kinds}
                 ORDER BY otype, c.relname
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
        if not object_type or object_type.upper() in ("FUNCTION", "PROCEDURE"):
            with conn.cursor() as cur:
                cur.execute(
                    """
                    SELECT n.nspname, p.proname,
                           CASE p.prokind WHEN 'p' THEN 'PROCEDURE' ELSE 'FUNCTION' END
                      FROM pg_proc p
                      JOIN pg_namespace n ON n.oid = p.pronamespace
                     WHERE n.nspname = %s
                     ORDER BY p.proname
                    """,
                    (sch,),
                )
                for r in cur.fetchall():
                    if not object_type or r[2] == object_type.upper():
                        out.append({"schema": r[0], "name": r[1], "type": r[2], "status": "VALID"})
        return out

    def list_columns(self, conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        sch = schema or self.current_schema(conn)
        with conn.cursor() as cur:
            cur.execute(
                """
                WITH pk_cols AS (
                    SELECT kcu.column_name
                      FROM information_schema.table_constraints tc
                      JOIN information_schema.key_column_usage kcu
                        ON tc.constraint_name = kcu.constraint_name AND tc.table_schema = kcu.table_schema
                     WHERE tc.table_schema = %s AND tc.table_name = %s AND tc.constraint_type = 'PRIMARY KEY'
                ),
                fk_cols AS (
                    SELECT kcu.column_name, ccu.table_name AS ref_table, ccu.column_name AS ref_column
                      FROM information_schema.table_constraints tc
                      JOIN information_schema.key_column_usage kcu
                        ON tc.constraint_name = kcu.constraint_name AND tc.table_schema = kcu.table_schema
                      JOIN information_schema.constraint_column_usage ccu
                        ON ccu.constraint_name = tc.constraint_name AND ccu.table_schema = tc.table_schema
                     WHERE tc.table_schema = %s AND tc.table_name = %s AND tc.constraint_type = 'FOREIGN KEY'
                )
                SELECT c.ordinal_position,
                       c.column_name,
                       c.data_type,
                       c.udt_name,
                       c.character_maximum_length,
                       c.numeric_precision,
                       c.numeric_scale,
                       c.is_nullable,
                       CASE WHEN pk.column_name IS NOT NULL THEN 1 ELSE 0 END AS is_pk,
                       fk.ref_table,
                       fk.ref_column,
                       COALESCE(pgd.description, '') AS comments
                  FROM information_schema.columns c
                  LEFT JOIN pk_cols pk ON pk.column_name = c.column_name
                  LEFT JOIN fk_cols fk ON fk.column_name = c.column_name
                  LEFT JOIN pg_catalog.pg_statio_all_tables st
                    ON st.schemaname = c.table_schema AND st.relname = c.table_name
                  LEFT JOIN pg_catalog.pg_description pgd
                    ON pgd.objoid = st.relid AND pgd.objsubid = c.ordinal_position
                 WHERE c.table_schema = %s AND c.table_name = %s
                 ORDER BY c.ordinal_position
                """,
                (sch, table_name, sch, table_name, sch, table_name),
            )
            cols = []
            for r in cur.fetchall():
                dtype = str(r[2]).upper()
                if r[4]:
                    disp = f"{r[3]}({r[4]})"
                elif r[5] and dtype in ("NUMERIC", "DECIMAL"):
                    disp = f"numeric({r[5]},{r[6] or 0})"
                else:
                    disp = str(r[3] or r[2])
                cols.append({
                    "columnId": r[0],
                    "name": r[1],
                    "dataType": dtype,
                    "displayType": disp,
                    "nullable": r[7] == "YES",
                    "isPk": bool(r[8]),
                    "fkTable": r[9],
                    "fkColumn": r[10],
                    "comments": r[11] or "",
                    "table": table_name,
                    "schema": sch,
                })
            return cols

    def list_constraints(self, conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        sch = schema or self.current_schema(conn)
        type_map = {"p": ("PRIMARY KEY", "P"), "f": ("FOREIGN KEY", "R"), "u": ("UNIQUE", "U"), "c": ("CHECK", "C")}
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT con.conname,
                       con.contype,
                       pg_get_constraintdef(con.oid) AS def,
                       COALESCE(ref.relname, '') AS ref_table,
                       COALESCE(
                         (SELECT string_agg(a.attname, ', ' ORDER BY u.ord)
                            FROM unnest(con.conkey) WITH ORDINALITY AS u(attnum, ord)
                            JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = u.attnum),
                         ''
                       ) AS cols
                  FROM pg_constraint con
                  JOIN pg_class rel ON rel.oid = con.conrelid
                  JOIN pg_namespace n ON n.oid = rel.relnamespace
                  LEFT JOIN pg_class ref ON ref.oid = con.confrelid
                 WHERE n.nspname = %s AND rel.relname = %s
                 ORDER BY con.contype, con.conname
                """,
                (sch, table_name),
            )
            out = []
            for r in cur.fetchall():
                label, code = type_map.get(str(r[1]), (str(r[1]), str(r[1])))
                out.append({
                    "name": r[0],
                    "type": label,
                    "typeCode": code,
                    "status": "ENABLED",
                    "columns": r[4] or "",
                    "refTable": r[3] or None,
                    "refColumns": "",
                    "condition": r[2] or "",
                })
            return out

    def list_indexes(self, conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        sch = schema or self.current_schema(conn)
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT i.relname AS index_name,
                       am.amname AS index_type,
                       CASE WHEN ix.indisunique THEN 'UNIQUE' ELSE 'NONUNIQUE' END AS uniqueness,
                       pg_get_indexdef(ix.indexrelid) AS def
                  FROM pg_index ix
                  JOIN pg_class t ON t.oid = ix.indrelid
                  JOIN pg_class i ON i.oid = ix.indexrelid
                  JOIN pg_namespace n ON n.oid = t.relnamespace
                  JOIN pg_am am ON am.oid = i.relam
                 WHERE n.nspname = %s AND t.relname = %s
                 ORDER BY ix.indisunique DESC, i.relname
                """,
                (sch, table_name),
            )
            return [
                {"name": r[0], "type": r[1], "uniqueness": r[2], "status": "VALID", "columns": r[3]}
                for r in cur.fetchall()
            ]

    def list_foreign_keys(self, conn: Any, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        sch = schema or self.current_schema(conn)
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT tc.table_name, kcu.column_name, ccu.table_name, ccu.column_name, tc.constraint_name
                  FROM information_schema.table_constraints tc
                  JOIN information_schema.key_column_usage kcu
                    ON tc.constraint_name = kcu.constraint_name AND tc.table_schema = kcu.table_schema
                  JOIN information_schema.constraint_column_usage ccu
                    ON ccu.constraint_name = tc.constraint_name AND ccu.table_schema = tc.table_schema
                 WHERE tc.table_schema = %s AND tc.constraint_type = 'FOREIGN KEY'
                 ORDER BY tc.table_name, kcu.ordinal_position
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
        with conn.cursor() as cur:
            if otype == "VIEW":
                cur.execute("SELECT pg_get_viewdef(%s::regclass, true)", (f"{sch}.{object_name}",))
                r = cur.fetchone()
                return f"CREATE OR REPLACE VIEW {sch}.{object_name} AS\n{r[0]};" if r else ""
            if otype in ("FUNCTION", "PROCEDURE"):
                cur.execute(
                    """
                    SELECT pg_get_functiondef(p.oid)
                      FROM pg_proc p
                      JOIN pg_namespace n ON n.oid = p.pronamespace
                     WHERE n.nspname = %s AND p.proname = %s
                     LIMIT 1
                    """,
                    (sch, object_name),
                )
                r = cur.fetchone()
                return str(r[0]) if r and r[0] else ""

        cols = self.list_columns(conn, object_name, sch)
        cons = self.list_constraints(conn, object_name, sch)
        idxs = self.list_indexes(conn, object_name, sch)
        lines = [f"-- Reverse-engineered PostgreSQL DDL for {sch}.{object_name}", f"CREATE TABLE {sch}.{object_name} ("]
        defs = []
        for c in cols:
            nn = "" if c["nullable"] else " NOT NULL"
            defs.append(f"    {c['name']:<22} {c['displayType']}{nn}")
        for cn in cons:
            if cn.get("condition"):
                defs.append(f"    CONSTRAINT {cn['name']} {cn['condition']}")
        for idx_i, d in enumerate(defs):
            lines.append(d + ("," if idx_i < len(defs) - 1 else ""))
        lines.append(");")
        for ix in idxs:
            if ix.get("columns") and ix["columns"].upper().startswith("CREATE "):
                lines.append(ix["columns"] + ";")
        return "\n".join(lines)

    def search_source(self, conn: Any, pattern: str, schema: Optional[str] = None, limit: int = 200) -> List[Dict[str, Any]]:
        sch = schema or self.current_schema(conn)
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT n.nspname, p.proname, CASE p.prokind WHEN 'p' THEN 'PROCEDURE' ELSE 'FUNCTION' END, p.prosrc
                  FROM pg_proc p
                  JOIN pg_namespace n ON n.oid = p.pronamespace
                 WHERE n.nspname = %s AND p.prosrc ~* %s
                 LIMIT %s
                """,
                (sch, pattern, int(limit)),
            )
            hits = []
            for r in cur.fetchall():
                for lno, text_line in enumerate(str(r[3] or "").splitlines(), start=1):
                    if pattern.lower() in text_line.lower():
                        hits.append({"schema": r[0], "name": r[1], "type": r[2], "line": lno, "text": text_line})
            return hits

    def explain_plan(self, conn: Any, sql: str, fmt: Optional[str] = None) -> Dict[str, Any]:
        with conn.cursor() as cur:
            cur.execute(f"EXPLAIN (VERBOSE, COSTS, FORMAT TEXT) {sql}")
            lines = [str(r[0]) for r in cur.fetchall()]
        return {"lines": lines}

    def format_error(self, exc: Exception, sql: str = "") -> Dict[str, Any]:
        sqlstate = getattr(exc, "sqlstate", None) or "PG-ERROR"
        diag = getattr(exc, "diag", None)
        msg = (getattr(diag, "message_primary", None) if diag else None) or str(exc).strip()
        cause, action = PG_HINTS.get(str(sqlstate), (None, None))
        res: Dict[str, Any] = {"errorCode": f"PG-{sqlstate}", "message": msg}
        if cause:
            res["cause"] = cause
        if action:
            res["action"] = action
        return res
