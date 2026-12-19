"""Oracle data dictionary catalog, FK graph, ERD builder, source grep & DBA quick views."""

from __future__ import annotations

import time
from typing import Any, Dict, List, Optional


class CatalogCache:
    """TTL-cached Oracle data dictionary queries powering Neo-tree, Telescope & LSP."""

    def __init__(self, ttl_seconds: int = 300) -> None:
        self.ttl = max(10, int(ttl_seconds))
        self._store: Dict[str, tuple[float, Any]] = {}

    def get(self, key: str) -> Any:
        entry = self._store.get(key)
        if not entry:
            return None
        ts, val = entry
        if time.monotonic() - ts > self.ttl:
            self._store.pop(key, None)
            return None
        return val

    def set(self, key: str, value: Any) -> Any:
        self._store[key] = (time.monotonic(), value)
        return value

    def clear(self, prefix: Optional[str] = None) -> None:
        if prefix is None:
            self._store.clear()
            return
        for k in [k for k in self._store if k.startswith(prefix)]:
            self._store.pop(k, None)


def current_user(conn: Any) -> str:
    with conn.cursor() as cur:
        cur.execute("SELECT USER FROM DUAL")
        row = cur.fetchone()
        return str(row[0]).upper() if row and row[0] else ""


def current_schema(conn: Any) -> str:
    with conn.cursor() as cur:
        cur.execute("SELECT SYS_CONTEXT('USERENV', 'CURRENT_SCHEMA') FROM DUAL")
        row = cur.fetchone()
        return str(row[0]).upper() if row and row[0] else ""


def _is_self_owner(conn: Any, owner: str) -> bool:
    u = getattr(conn, "username", None)
    if u:
        return str(u).upper() == owner.upper()
    return current_user(conn) == owner.upper()


def list_schemas(conn: Any) -> List[str]:
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT DISTINCT owner
              FROM all_objects
             WHERE owner NOT IN ('SYS','SYSTEM','OUTLN','XDB','CTXSYS','MDSYS','WMSYS','ORDSYS','DBSNMP','APPQOSSYS','GSMADMIN_INTERNAL','AUDSYS','DVSYS','LBACSYS')
             ORDER BY owner
            """
        )
        return [str(r[0]) for r in cur.fetchall()]


def list_objects(conn: Any, schema: Optional[str] = None, object_type: Optional[str] = None) -> List[Dict[str, Any]]:
    owner = (schema or current_schema(conn)).upper()
    use_user_view = _is_self_owner(conn, owner)
    params: Dict[str, Any] = {}
    type_filter = ""
    if object_type:
        type_filter = "AND object_type = :otype"
        params["otype"] = object_type.upper()

    with conn.cursor() as cur:
        if use_user_view:
            # USER_OBJECTS avoids Oracle ALL_OBJECTS row-level privilege checks (10-50x faster on large DBs)
            cur.execute(
                f"""
                SELECT object_name, object_type, status
                  FROM user_objects
                 WHERE object_name NOT LIKE 'BIN$%'
                   {type_filter}
                 ORDER BY object_type, object_name
                """,
                params,
            )
            return [
                {"schema": owner, "name": r[0], "type": r[1], "status": r[2]}
                for r in cur.fetchall()
            ]
        params["owner"] = owner
        cur.execute(
            f"""
            SELECT owner, object_name, object_type, status
              FROM all_objects
             WHERE owner = :owner
               AND object_name NOT LIKE 'BIN$%'
               {type_filter}
             ORDER BY object_type, object_name
            """,
            params,
        )
        return [
            {"schema": r[0], "name": r[1], "type": r[2], "status": r[3]}
            for r in cur.fetchall()
        ]


def list_tables(conn: Any, schema: Optional[str] = None, include_views: bool = True) -> List[Dict[str, Any]]:
    owner = (schema or current_schema(conn)).upper()
    use_user_view = _is_self_owner(conn, owner)
    rows: List[Dict[str, Any]] = []
    with conn.cursor() as cur:
        if use_user_view:
            cur.execute(
                """
                SELECT t.table_name, t.num_rows, c.comments
                  FROM user_tables t
                  LEFT JOIN user_tab_comments c
                    ON c.table_name = t.table_name AND c.table_type = 'TABLE'
                 ORDER BY t.table_name
                """
            )
            for r in cur.fetchall():
                rows.append({"schema": owner, "name": r[0], "type": "TABLE", "numRows": r[1], "comments": r[2] or ""})
            if include_views:
                cur.execute(
                    """
                    SELECT v.view_name, c.comments
                      FROM user_views v
                      LEFT JOIN user_tab_comments c
                        ON c.table_name = v.view_name AND c.table_type = 'VIEW'
                     ORDER BY v.view_name
                    """
                )
                for r in cur.fetchall():
                    rows.append({"schema": owner, "name": r[0], "type": "VIEW", "numRows": None, "comments": r[1] or ""})
            return rows

        cur.execute(
            """
            SELECT t.owner, t.table_name, t.num_rows, c.comments
              FROM all_tables t
              LEFT JOIN all_tab_comments c
                ON c.owner = t.owner AND c.table_name = t.table_name AND c.table_type = 'TABLE'
             WHERE t.owner = :owner
             ORDER BY t.table_name
            """,
            {"owner": owner},
        )
        for r in cur.fetchall():
            rows.append({
                "schema": r[0],
                "name": r[1],
                "type": "TABLE",
                "numRows": r[2],
                "comments": r[3] or "",
            })
        if include_views:
            cur.execute(
                """
                SELECT v.owner, v.view_name, c.comments
                  FROM all_views v
                  LEFT JOIN all_tab_comments c
                    ON c.owner = v.owner AND c.table_name = v.view_name AND c.table_type = 'VIEW'
                 WHERE v.owner = :owner
                 ORDER BY v.view_name
                """,
                {"owner": owner},
            )
            for r in cur.fetchall():
                rows.append({
                    "schema": r[0],
                    "name": r[1],
                    "type": "VIEW",
                    "numRows": None,
                    "comments": r[2] or "",
                })
    return rows


def list_columns(conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
    owner = (schema or current_schema(conn)).upper()
    tbl = table_name.upper()
    use_user_view = _is_self_owner(conn, owner)
    prefix = "user" if use_user_view else "all"
    owner_clause = "" if use_user_view else "c.owner = :owner AND "
    tc_owner_clause = "" if use_user_view else "tc.owner = :owner AND "
    params: Dict[str, Any] = {"tbl": tbl} if use_user_view else {"owner": owner, "tbl": tbl}
    with conn.cursor() as cur:
        cur.execute(
            f"""
            WITH pk_cols AS (
                SELECT cc.column_name
                  FROM {prefix}_constraints c
                  JOIN {prefix}_cons_columns cc
                    ON c.constraint_name = cc.constraint_name
                   {"" if use_user_view else "AND c.owner = cc.owner"}
                 WHERE {owner_clause}c.table_name = :tbl AND c.constraint_type = 'P'
            ),
            fk_cols AS (
                SELECT cc.column_name,
                       rc.table_name AS ref_table,
                       rcc.column_name AS ref_column
                  FROM {prefix}_constraints c
                  JOIN {prefix}_cons_columns cc
                    ON c.constraint_name = cc.constraint_name
                   {"" if use_user_view else "AND c.owner = cc.owner"}
                  JOIN all_constraints rc
                    ON c.r_owner = rc.owner AND c.r_constraint_name = rc.constraint_name
                  JOIN all_cons_columns rcc
                    ON rc.owner = rcc.owner AND rc.constraint_name = rcc.constraint_name
                   AND cc.position = rcc.position
                 WHERE {owner_clause}c.table_name = :tbl AND c.constraint_type = 'R'
            )
            SELECT tc.column_id,
                   tc.column_name,
                   tc.data_type,
                   tc.data_length,
                   tc.data_precision,
                   tc.data_scale,
                   tc.nullable,
                   CASE WHEN pk.column_name IS NOT NULL THEN 1 ELSE 0 END AS is_pk,
                   fk.ref_table,
                   fk.ref_column,
                   cm.comments
              FROM {prefix}_tab_columns tc
              LEFT JOIN pk_cols pk ON pk.column_name = tc.column_name
              LEFT JOIN fk_cols fk ON fk.column_name = tc.column_name
              LEFT JOIN {prefix}_col_comments cm
                ON cm.table_name = tc.table_name AND cm.column_name = tc.column_name
               {"" if use_user_view else "AND cm.owner = tc.owner"}
             WHERE {tc_owner_clause}tc.table_name = :tbl
             ORDER BY tc.column_id
            """,
            params,
        )
        cols: List[Dict[str, Any]] = []
        for r in cur.fetchall():
            dtype = r[2]
            if dtype in ("VARCHAR2", "CHAR", "NVARCHAR2", "NCHAR", "RAW") and r[3]:
                display_type = f"{dtype}({r[3]})"
            elif dtype == "NUMBER" and r[4] is not None:
                display_type = f"NUMBER({r[4]},{r[5]})" if r[5] else f"NUMBER({r[4]})"
            else:
                display_type = dtype
            cols.append({
                "columnId": r[0],
                "name": r[1],
                "dataType": dtype,
                "displayType": display_type,
                "nullable": r[6] == "Y",
                "isPk": bool(r[7]),
                "fkTable": r[8],
                "fkColumn": r[9],
                "comments": r[10] or "",
                "table": tbl,
                "schema": owner,
            })
        return cols


def list_foreign_keys(conn: Any, schema: Optional[str] = None) -> List[Dict[str, Any]]:
    owner = (schema or current_schema(conn)).upper()
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT c.table_name,
                   cc.column_name,
                   rc.table_name AS ref_table,
                   rcc.column_name AS ref_column,
                   c.constraint_name
              FROM all_constraints c
              JOIN all_cons_columns cc
                ON c.owner = cc.owner AND c.constraint_name = cc.constraint_name
              JOIN all_constraints rc
                ON c.r_owner = rc.owner AND c.r_constraint_name = rc.constraint_name
              JOIN all_cons_columns rcc
                ON rc.owner = rcc.owner AND rc.constraint_name = rcc.constraint_name
               AND cc.position = rcc.position
             WHERE c.owner = :owner AND c.constraint_type = 'R'
             ORDER BY c.table_name, cc.position
            """,
            {"owner": owner},
        )
        return [
            {
                "table": r[0],
                "column": r[1],
                "refTable": r[2],
                "refColumn": r[3],
                "constraint": r[4],
            }
            for r in cur.fetchall()
        ]


def list_constraints(conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
    """Reverse-engineer all constraints (PK, FK, UNIQUE, CHECK) for a table."""
    owner = (schema or current_schema(conn)).upper()
    tbl = table_name.upper()
    use_user = _is_self_owner(conn, owner)
    prefix = "user" if use_user else "all"
    owner_clause = "" if use_user else "c.owner = :owner AND "
    params: Dict[str, Any] = {"tbl": tbl} if use_user else {"owner": owner, "tbl": tbl}
    type_labels = {
        "P": "PRIMARY KEY",
        "R": "FOREIGN KEY",
        "U": "UNIQUE",
        "C": "CHECK",
        "V": "CHECK VIEW",
        "O": "READ ONLY",
    }
    with conn.cursor() as cur:
        cur.execute(
            f"""
            SELECT c.constraint_name,
                   c.constraint_type,
                   c.status,
                   c.validated,
                   c.delete_rule,
                   c.search_condition_vc,
                   rc.table_name AS ref_table,
                   (SELECT LISTAGG(cc.column_name, ', ') WITHIN GROUP (ORDER BY cc.position)
                      FROM {prefix}_cons_columns cc
                     WHERE cc.constraint_name = c.constraint_name
                       {"" if use_user else "AND cc.owner = c.owner"}) AS cols,
                   (SELECT LISTAGG(rcc.column_name, ', ') WITHIN GROUP (ORDER BY rcc.position)
                      FROM all_cons_columns rcc
                     WHERE rcc.owner = c.r_owner
                       AND rcc.constraint_name = c.r_constraint_name) AS ref_cols
              FROM {prefix}_constraints c
              LEFT JOIN all_constraints rc
                ON c.r_owner = rc.owner AND c.r_constraint_name = rc.constraint_name
             WHERE {owner_clause}c.table_name = :tbl
             ORDER BY CASE c.constraint_type WHEN 'P' THEN 1 WHEN 'R' THEN 2 WHEN 'U' THEN 3 ELSE 4 END,
                      c.constraint_name
            """,
            params,
        )
        out: List[Dict[str, Any]] = []
        for r in cur.fetchall():
            ctype = str(r[1] or "")
            out.append({
                "name": r[0],
                "type": type_labels.get(ctype, ctype),
                "typeCode": ctype,
                "status": r[2],
                "validated": r[3],
                "deleteRule": r[4],
                "condition": r[5] or "",
                "refTable": r[6],
                "columns": r[7] or "",
                "refColumns": r[8] or "",
            })
        return out


def list_indexes(conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
    """Reverse-engineer indexes for a table."""
    owner = (schema or current_schema(conn)).upper()
    tbl = table_name.upper()
    use_user = _is_self_owner(conn, owner)
    prefix = "user" if use_user else "all"
    owner_clause = "" if use_user else "i.table_owner = :owner AND "
    params: Dict[str, Any] = {"tbl": tbl} if use_user else {"owner": owner, "tbl": tbl}
    with conn.cursor() as cur:
        cur.execute(
            f"""
            SELECT i.index_name,
                   i.index_type,
                   i.uniqueness,
                   i.status,
                   (SELECT LISTAGG(ic.column_name, ', ') WITHIN GROUP (ORDER BY ic.column_position)
                      FROM {prefix}_ind_columns ic
                     WHERE ic.index_name = i.index_name
                       {"" if use_user else "AND ic.index_owner = i.owner"}) AS cols
              FROM {prefix}_indexes i
             WHERE {owner_clause}i.table_name = :tbl
             ORDER BY i.uniqueness DESC, i.index_name
            """,
            params,
        )
        return [
            {
                "name": r[0],
                "type": r[1],
                "uniqueness": r[2],
                "status": r[3],
                "columns": r[4] or "",
            }
            for r in cur.fetchall()
        ]


def get_ddl(conn: Any, object_type: str, object_name: str, schema: Optional[str] = None) -> str:
    """Reverse-engineer clean SQL DDL via DBMS_METADATA (matches Oracle SQL Developer SQL tab)."""
    owner = (schema or current_schema(conn)).upper()
    otype = object_type.upper().replace(" ", "_")
    if otype == "PACKAGE_BODY":
        meta_type = "PACKAGE_BODY"
    elif otype == "PACKAGE":
        meta_type = "PACKAGE_SPEC"
    else:
        meta_type = otype

    def _read_clob(val: Any) -> str:
        if val is None:
            return ""
        return (val.read() if hasattr(val, "read") else str(val)).strip()

    with conn.cursor() as cur:
        # Clean SQL Developer-style metadata formatting (no verbose STORAGE/TABLESPACE clutter)
        try:
            cur.execute(
                """
                BEGIN
                    DBMS_METADATA.SET_TRANSFORM_PARAM(DBMS_METADATA.SESSION_TRANSFORM, 'PRETTY', TRUE);
                    DBMS_METADATA.SET_TRANSFORM_PARAM(DBMS_METADATA.SESSION_TRANSFORM, 'SQLTERMINATOR', TRUE);
                    DBMS_METADATA.SET_TRANSFORM_PARAM(DBMS_METADATA.SESSION_TRANSFORM, 'SEGMENT_ATTRIBUTES', FALSE);
                    DBMS_METADATA.SET_TRANSFORM_PARAM(DBMS_METADATA.SESSION_TRANSFORM, 'STORAGE', FALSE);
                    DBMS_METADATA.SET_TRANSFORM_PARAM(DBMS_METADATA.SESSION_TRANSFORM, 'TABLESPACE', FALSE);
                END;
                """
            )
        except Exception:
            pass

        cur.execute(
            "SELECT DBMS_METADATA.GET_DDL(:otype, :oname, :owner) FROM DUAL",
            {"otype": meta_type, "oname": object_name.upper(), "owner": owner},
        )
        row = cur.fetchone()
        parts = [_read_clob(row[0])] if row and row[0] is not None else []

        # For TABLEs, also append dependent indexes, ref constraints, comments & triggers!
        if meta_type == "TABLE":
            for dep in ("INDEX", "REF_CONSTRAINT", "COMMENT", "TRIGGER"):
                try:
                    cur.execute(
                        "SELECT DBMS_METADATA.GET_DEPENDENT_DDL(:dep, :oname, :owner) FROM DUAL",
                        {"dep": dep, "oname": object_name.upper(), "owner": owner},
                    )
                    drow = cur.fetchone()
                    dtext = _read_clob(drow[0]) if drow and drow[0] is not None else ""
                    if dtext:
                        parts.append(f"-- {dep}S\n{dtext}")
                except Exception:
                    pass

        return "\n\n".join(p for p in parts if p)


def get_object_source(conn: Any, object_type: str, object_name: str, schema: Optional[str] = None) -> str:
    owner = (schema or current_schema(conn)).upper()
    otype = object_type.upper().replace("_", " ")
    if otype in ("PACKAGE", "PACKAGE BODY", "PROCEDURE", "FUNCTION", "TRIGGER", "TYPE", "TYPE BODY"):
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT text
                  FROM all_source
                 WHERE owner = :owner AND type = :otype AND name = :oname
                 ORDER BY line
                """,
                {"owner": owner, "otype": otype, "oname": object_name.upper()},
            )
            lines = [str(r[0]) for r in cur.fetchall()]
            if lines:
                return "CREATE OR REPLACE " + "".join(lines)
    return get_ddl(conn, object_type, object_name, owner)


def get_object_errors(conn: Any, object_name: Optional[str] = None, object_type: Optional[str] = None, schema: Optional[str] = None) -> List[Dict[str, Any]]:
    owner = (schema or current_schema(conn)).upper()
    clauses = ["owner = :owner"]
    params: Dict[str, Any] = {"owner": owner}
    if object_name:
        clauses.append("name = :oname")
        params["oname"] = object_name.upper()
    if object_type:
        clauses.append("type = :otype")
        params["otype"] = object_type.upper().replace("_", " ")
    where = " AND ".join(clauses)
    with conn.cursor() as cur:
        cur.execute(
            f"""
            SELECT name, type, line, position, text, attribute
              FROM all_errors
             WHERE {where}
             ORDER BY name, type, sequence
            """,
            params,
        )
        return [
            {
                "name": r[0],
                "type": r[1],
                "line": int(r[2] or 1),
                "column": int(r[3] or 1),
                "message": str(r[4] or ""),
                "severity": "WARNING" if str(r[5]).upper() == "WARNING" else "ERROR",
            }
            for r in cur.fetchall()
        ]


def list_invalid_objects(conn: Any, schema: Optional[str] = None) -> List[Dict[str, Any]]:
    owner = (schema or current_schema(conn)).upper()
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT owner, object_name, object_type, status
              FROM all_objects
             WHERE owner = :owner AND status = 'INVALID'
             ORDER BY object_type, object_name
            """,
            {"owner": owner},
        )
        return [
            {"schema": r[0], "name": r[1], "type": r[2], "status": r[3]}
            for r in cur.fetchall()
        ]


def search_source(conn: Any, pattern: str, schema: Optional[str] = None, limit: int = 200) -> List[Dict[str, Any]]:
    """Database-wide grep across ALL_SOURCE (packages, procs, functions, triggers, types)."""
    owner = (schema or current_schema(conn)).upper()
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT owner, name, type, line, text
              FROM all_source
             WHERE owner = :owner
               AND REGEXP_LIKE(text, :pat, 'i')
               AND ROWNUM <= :lim
             ORDER BY name, type, line
            """,
            {"owner": owner, "pat": pattern, "lim": int(limit)},
        )
        return [
            {
                "schema": r[0],
                "name": r[1],
                "type": r[2],
                "line": int(r[3]),
                "text": str(r[4]).rstrip("\r\n"),
            }
            for r in cur.fetchall()
        ]


def list_dependencies(conn: Any, object_name: str, schema: Optional[str] = None) -> Dict[str, List[Dict[str, Any]]]:
    owner = (schema or current_schema(conn)).upper()
    oname = object_name.upper()
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT owner, name, type
              FROM all_dependencies
             WHERE referenced_owner = :owner AND referenced_name = :oname
             ORDER BY type, name
            """,
            {"owner": owner, "oname": oname},
        )
        used_by = [{"schema": r[0], "name": r[1], "type": r[2]} for r in cur.fetchall()]
        cur.execute(
            """
            SELECT referenced_owner, referenced_name, referenced_type
              FROM all_dependencies
             WHERE owner = :owner AND name = :oname
             ORDER BY referenced_type, referenced_name
            """,
            {"owner": owner, "oname": oname},
        )
        depends_on = [{"schema": r[0], "name": r[1], "type": r[2]} for r in cur.fetchall()]
    return {"object": f"{owner}.{oname}", "usedBy": used_by, "dependsOn": depends_on}


def build_erd(conn: Any, table_name: Optional[str] = None, schema: Optional[str] = None) -> Dict[str, Any]:
    """Generate a Mermaid erDiagram and ASCII summary from ALL_CONSTRAINTS FKs."""
    owner = (schema or current_schema(conn)).upper()
    fks = list_foreign_keys(conn, owner)
    if table_name:
        target = table_name.upper()
        fks = [f for f in fks if f["table"] == target or f["refTable"] == target]

    involved = sorted({t for f in fks for t in (f["table"], f["refTable"])} | ({table_name.upper()} if table_name else set()))
    mermaid_lines = ["erDiagram"]
    for tbl in involved:
        cols = list_columns(conn, tbl, owner)
        mermaid_lines.append(f"    {tbl} {{")
        for c in cols[:20]:
            badge = " PK" if c["isPk"] else (" FK" if c["fkTable"] else "")
            dtype = c["dataType"].replace(" ", "_")
            mermaid_lines.append(f"        {dtype} {c['name']}{badge}")
        mermaid_lines.append("    }")
    for f in fks:
        mermaid_lines.append(f"    {f['refTable']} ||--o{{ {f['table']} : \"{f['column']}\"")
    return {
        "schema": owner,
        "tables": involved,
        "relationships": fks,
        "mermaid": "\n".join(mermaid_lines),
    }


def list_package_members(conn: Any, package_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
    owner = (schema or current_schema(conn)).upper()
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT object_name,
                   overload,
                   LISTAGG(
                       CASE WHEN argument_name IS NOT NULL THEN
                           argument_name || ' ' || in_out || ' ' || data_type
                       ELSE
                           'RETURN ' || data_type
                       END,
                       ', '
                   ) WITHIN GROUP (ORDER BY position) AS signature
              FROM all_arguments
             WHERE owner = :owner AND package_name = :pkg AND data_level = 0
             GROUP BY object_name, overload
             ORDER BY object_name, overload
            """,
            {"owner": owner, "pkg": package_name.upper()},
        )
        return [
            {"name": r[0], "overload": r[1], "signature": r[2] or ""}
            for r in cur.fetchall()
        ]
