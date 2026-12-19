"""Oracle Database dialect adapter (delegates to full Thin/Thick oracledb engine)."""

from __future__ import annotations

from typing import Any, Dict, List, Optional

try:
    import oracledb
except ImportError:  # pragma: no cover
    oracledb = None  # type: ignore

from ..auth import build_connect_kwargs
from ..catalog import (
    build_erd,
    current_schema,
    get_ddl,
    get_object_errors,
    get_object_source,
    list_columns,
    list_constraints,
    list_dependencies,
    list_foreign_keys,
    list_indexes,
    list_invalid_objects,
    list_objects,
    list_package_members,
    list_schemas,
    list_tables,
    search_source,
)
from ..errors import format_oracle_error
from ..executor import enable_dbms_output, explain_plan, fetch_dbms_output
from .base import BaseDialect


class OracleDialect(BaseDialect):
    name = "oracle"
    default_port = 1521

    def connect(
        self,
        conn_def: Dict[str, Any],
        password: Optional[str],
        wallet_password: Optional[str] = None,
        tns_admin: Optional[str] = None,
    ) -> Any:
        if oracledb is None:
            raise RuntimeError("python-oracledb is not installed. Run :SuperSql bootstrap.")
        kwargs = build_connect_kwargs(conn_def, password=password, wallet_password=wallet_password, tns_admin=tns_admin)
        return oracledb.connect(**kwargs)

    def server_version(self, conn: Any) -> str:
        return str(getattr(conn, "version", ""))

    def enable_output(self, conn: Any) -> None:
        enable_dbms_output(conn)

    def fetch_output(self, conn: Any) -> List[str]:
        return fetch_dbms_output(conn)

    def set_read_only(self, conn: Any) -> None:
        try:
            with conn.cursor() as cur:
                cur.execute("SET TRANSACTION READ ONLY")
        except Exception:
            pass

    def current_schema(self, conn: Any) -> str:
        return current_schema(conn)

    def list_schemas(self, conn: Any) -> List[str]:
        return list_schemas(conn)

    def list_tables(self, conn: Any, schema: Optional[str] = None, include_views: bool = True) -> List[Dict[str, Any]]:
        return list_tables(conn, schema, include_views)

    def list_objects(self, conn: Any, schema: Optional[str] = None, object_type: Optional[str] = None) -> List[Dict[str, Any]]:
        return list_objects(conn, schema, object_type)

    def list_columns(self, conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        return list_columns(conn, table_name, schema)

    def list_constraints(self, conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        return list_constraints(conn, table_name, schema)

    def list_indexes(self, conn: Any, table_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        return list_indexes(conn, table_name, schema)

    def list_foreign_keys(self, conn: Any, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        return list_foreign_keys(conn, schema)

    def get_ddl(self, conn: Any, object_type: str, object_name: str, schema: Optional[str] = None) -> str:
        return get_ddl(conn, object_type, object_name, schema)

    def get_source(self, conn: Any, object_type: str, object_name: str, schema: Optional[str] = None) -> str:
        return get_object_source(conn, object_type, object_name, schema)

    def get_errors(self, conn: Any, object_name: Optional[str] = None, object_type: Optional[str] = None, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        return get_object_errors(conn, object_name, object_type, schema)

    def list_invalid_objects(self, conn: Any, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        return list_invalid_objects(conn, schema)

    def search_source(self, conn: Any, pattern: str, schema: Optional[str] = None, limit: int = 200) -> List[Dict[str, Any]]:
        return search_source(conn, pattern, schema, limit)

    def list_dependencies(self, conn: Any, object_name: str, schema: Optional[str] = None) -> Dict[str, Any]:
        return list_dependencies(conn, object_name, schema)

    def list_package_members(self, conn: Any, package_name: str, schema: Optional[str] = None) -> List[Dict[str, Any]]:
        return list_package_members(conn, package_name, schema)

    def build_erd(self, conn: Any, table_name: Optional[str] = None, schema: Optional[str] = None) -> Dict[str, Any]:
        return build_erd(conn, table_name, schema)

    def explain_plan(self, conn: Any, sql: str, fmt: Optional[str] = None) -> Dict[str, Any]:
        return explain_plan(conn, sql, format_opts=fmt or "ALLSTATS LAST +OUTLINE +PREDICATE +ALIAS")

    def format_error(self, exc: Exception, sql: str = "") -> Dict[str, Any]:
        return format_oracle_error(exc, sql)
