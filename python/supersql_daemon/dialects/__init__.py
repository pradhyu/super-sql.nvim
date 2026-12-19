"""Pluggable database dialect registry (Oracle, PostgreSQL, MySQL/MariaDB, SQLite)."""

from __future__ import annotations

import sqlite3
from typing import Dict, Optional

from .base import BaseDialect, normalize_dialect_name
from .mysql_dialect import MySqlDialect
from .oracle_dialect import OracleDialect
from .postgres_dialect import PostgresDialect
from .sqlite_dialect import SqliteDialect

_DIALECTS: Dict[str, BaseDialect] = {
    "oracle": OracleDialect(),
    "postgres": PostgresDialect(),
    "mysql": MySqlDialect(),
    "sqlite": SqliteDialect(),
}


def get_dialect(name: Optional[str] = None) -> BaseDialect:
    return _DIALECTS[normalize_dialect_name(name)]


def available_drivers() -> Dict[str, Optional[str]]:
    versions: Dict[str, Optional[str]] = {"sqlite": sqlite3.sqlite_version}
    for key, mod_name in (("oracle", "oracledb"), ("postgres", "psycopg"), ("mysql", "pymysql")):
        try:
            mod = __import__(mod_name)
            versions[key] = getattr(mod, "__version__", "installed")
        except ImportError:
            versions[key] = None
    return versions
