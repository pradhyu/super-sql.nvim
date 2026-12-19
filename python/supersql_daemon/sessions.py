"""Persistent Oracle ConnectionSession manager & unified RPC service layer."""

from __future__ import annotations

import threading
import time
import uuid
from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional

try:
    import oracledb
except ImportError:  # pragma: no cover
    oracledb = None  # type: ignore

from .auth import discover_tnsnames
from .catalog import CatalogCache
from .dbtools_store import ConnectionStore
from .dialects import BaseDialect, available_drivers, get_dialect
from .executor import (
    OpenCursor,
    execute_script,
    execute_single_statement,
)
from .prepare import prepare_sql
from .sqlcl_bridge import find_sqlcl, run_sqlcl_script
from .vault import EncryptedVault


@dataclass
class LiveSession:
    session_id: str
    conn_id: str
    conn_def: Dict[str, Any]
    connection: Any
    dialect_name: str = "oracle"
    dialect: BaseDialect = field(default_factory=lambda: get_dialect("oracle"))
    schema: str = ""
    read_only: bool = False
    dirty_txn_count: int = 0
    created_at: float = field(default_factory=time.time)
    lock: threading.Lock = field(default_factory=threading.Lock)


class SessionManager:
    """Owns ConnectionStore, EncryptedVault, live Oracle sessions, cursors & catalog cache."""

    def __init__(self, config: Optional[Dict[str, Any]] = None) -> None:
        cfg = config or {}
        conn_cfg = cfg.get("connections", {})
        vault_cfg = conn_cfg.get("vault", {})
        lsp_cfg = cfg.get("lsp", {})
        py_cfg = cfg.get("engine", {}).get("python", {})

        self.config = cfg
        self.tns_admin = conn_cfg.get("tns_admin")
        self.store = ConnectionStore(conn_cfg.get("store_path"))
        self.vault = EncryptedVault(
            vault_path=vault_cfg.get("path"),
            unlock_mode=vault_cfg.get("unlock_mode", "keyring_auto"),
            auto_lock_minutes=int(vault_cfg.get("auto_lock_minutes", 30)),
            backend=conn_cfg.get("secrets_backend", "vault"),
        )
        self.cache = CatalogCache(ttl_seconds=int(lsp_cfg.get("catalog_cache_ttl_sec", 300)))
        self.sessions: Dict[str, LiveSession] = {}
        self.cursors: Dict[str, OpenCursor] = {}

        if oracledb is not None and py_cfg.get("thin_mode") is False:
            lib_dir = py_cfg.get("instant_client_dir")
            try:
                oracledb.init_oracle_client(lib_dir=lib_dir)
            except Exception:
                pass

    def _get_session(self, session_id: str) -> LiveSession:
        sess = self.sessions.get(session_id)
        if not sess:
            raise KeyError(f"Unknown or closed session_id: {session_id}")
        return sess

    def _resolve_password(self, conn_def: Dict[str, Any], explicit_password: Optional[str] = None) -> Optional[str]:
        if explicit_password is not None:
            return explicit_password
        return self.vault.get_secret(
            conn_def["id"],
            env_var=conn_def.get("password_env"),
            pass_entry=conn_def.get("pass_entry"),
            op_ref=conn_def.get("op_ref"),
        )

    def connect(
        self,
        conn_id: str,
        password: Optional[str] = None,
        wallet_password: Optional[str] = None,
        save_password: bool = False,
        read_only: Optional[bool] = None,
        dbms_output: bool = True,
    ) -> Dict[str, Any]:
        conn_def = self.store.get(conn_id)
        if not conn_def:
            raise KeyError(f"Connection not found: {conn_id}")

        dialect = get_dialect(conn_def.get("dialect"))
        resolved_pw = None if dialect.name == "sqlite" else self._resolve_password(conn_def, password)
        db_conn = dialect.connect(
            conn_def,
            password=resolved_pw,
            wallet_password=wallet_password,
            tns_admin=self.tns_admin,
        )
        if save_password and password and dialect.name != "sqlite":
            self.vault.set_secret(conn_def["id"], password)

        if dbms_output:
            dialect.enable_output(db_conn)

        effective_ro = bool(conn_def.get("read_only")) if read_only is None else bool(read_only)
        if effective_ro:
            dialect.set_read_only(db_conn)

        schema = dialect.current_schema(db_conn)
        session_id = uuid.uuid4().hex[:12]
        sess = LiveSession(
            session_id=session_id,
            conn_id=conn_def["id"],
            conn_def=conn_def,
            connection=db_conn,
            dialect_name=dialect.name,
            dialect=dialect,
            schema=schema,
            read_only=effective_ro,
        )
        self.sessions[session_id] = sess

        # Background warm-up of tables + foreign keys so first picker/IntelliSense open is 0ms
        def _prewarm() -> None:
            try:
                self.catalog_call("tables", {"sessionId": session_id, "schema": schema})
                self.catalog_call("foreign_keys", {"sessionId": session_id, "schema": schema})
            except Exception:
                pass

        threading.Thread(target=_prewarm, name=f"supersql-warm-{session_id}", daemon=True).start()
        return {
            "sessionId": session_id,
            "connectionId": conn_def["id"],
            "connectionName": conn_def["name"],
            "dialect": dialect.name,
            "status": "connected",
            "schema": schema,
            "env": conn_def.get("env", "dev"),
            "readOnly": effective_ro,
            "serverVersion": dialect.server_version(db_conn),
            "thinMode": bool(getattr(db_conn, "thin", True)) if dialect.name == "oracle" else False,
        }

    def disconnect(self, session_id: str) -> Dict[str, Any]:
        sess = self.sessions.pop(session_id, None)
        if not sess:
            return {"disconnected": False}
        for cid, oc in list(self.cursors.items()):
            if oc.session_id == session_id:
                oc.close()
                self.cursors.pop(cid, None)
        try:
            sess.connection.close()
        except Exception:
            pass
        return {"disconnected": True, "sessionId": session_id, "connectionId": sess.conn_id}

    def reconnect(self, session_id: str, password: Optional[str] = None) -> Dict[str, Any]:
        old = self.sessions.get(session_id)
        if not old:
            raise KeyError(f"Unknown session_id: {session_id}")
        conn_id = old.conn_id
        read_only = old.read_only
        self.disconnect(session_id)
        return self.connect(conn_id, password=password, read_only=read_only)

    def test_connection(self, conn_def: Dict[str, Any], password: Optional[str] = None) -> Dict[str, Any]:
        dialect = get_dialect(conn_def.get("dialect"))
        t0 = time.perf_counter()
        conn = None
        try:
            pw = None if dialect.name == "sqlite" else (password if password is not None else self._resolve_password(conn_def))
            conn = dialect.connect(conn_def, password=pw, tns_admin=self.tns_admin)
            cur = conn.cursor()
            try:
                cur.execute("SELECT 1 FROM DUAL" if dialect.name == "oracle" else "SELECT 1")
                cur.fetchone()
            finally:
                cur.close()
            return {
                "ok": True,
                "dialect": dialect.name,
                "elapsedMs": int((time.perf_counter() - t0) * 1000),
                "serverVersion": dialect.server_version(conn),
                "thinMode": bool(getattr(conn, "thin", True)) if dialect.name == "oracle" else False,
            }
        except Exception as exc:
            return {"ok": False, "dialect": dialect.name, "error": dialect.format_error(exc)}
        finally:
            if conn is not None:
                try:
                    conn.close()
                except Exception:
                    pass

    def execute_query(self, params: Dict[str, Any]) -> Dict[str, Any]:
        sess = self._get_session(params["sessionId"])
        with sess.lock:
            res = execute_single_statement(
                conn=sess.connection,
                session_id=sess.session_id,
                sql=params["sql"],
                binds=params.get("binds"),
                substitutions=params.get("substitutions"),
                page_size=int(params.get("pageSize") or 100),
                dbms_output=bool(params.get("dbmsOutput", True)),
                cursors_registry=self.cursors,
                dialect=sess.dialect,
            )
            if res.get("error"):
                if sess.dialect_name == "postgres" and sess.dirty_txn_count == 0:
                    try:
                        sess.connection.rollback()
                    except Exception:
                        pass
            else:
                st = res.get("statementType")
                if st == "dml":
                    sess.dirty_txn_count += 1
                elif st == "transaction-control":
                    upper = params["sql"].strip().upper()
                    if upper.startswith("COMMIT") or upper.startswith("ROLLBACK"):
                        sess.dirty_txn_count = 0
                elif st == "session-control":
                    sess.schema = sess.dialect.current_schema(sess.connection)
            res["dirtyTxnCount"] = sess.dirty_txn_count
            return res

    def execute_script(self, params: Dict[str, Any]) -> Dict[str, Any]:
        sess = self._get_session(params["sessionId"])
        with sess.lock:
            res = execute_script(
                conn=sess.connection,
                session_id=sess.session_id,
                script=params["sql"],
                binds=params.get("binds"),
                substitutions=params.get("substitutions"),
                page_size=int(params.get("pageSize") or 100),
                dbms_output=bool(params.get("dbmsOutput", True)),
                cursors_registry=self.cursors,
                dialect=sess.dialect,
            )
            for item in res.get("items", []):
                if item.get("error"):
                    if sess.dialect_name == "postgres" and sess.dirty_txn_count == 0:
                        try:
                            sess.connection.rollback()
                        except Exception:
                            pass
                else:
                    if item.get("statementType") == "dml":
                        sess.dirty_txn_count += 1
                    elif item.get("statementType") == "transaction-control":
                        sess.dirty_txn_count = 0
            res["dirtyTxnCount"] = sess.dirty_txn_count
            return res

    def cancel(self, session_id: str) -> Dict[str, Any]:
        sess = self._get_session(session_id)
        try:
            sess.dialect.cancel(sess.connection)
            return {"cancelled": True}
        except Exception as exc:
            return {"cancelled": False, "error": str(exc)}

    def commit(self, session_id: str) -> Dict[str, Any]:
        sess = self._get_session(session_id)
        with sess.lock:
            sess.connection.commit()
            sess.dirty_txn_count = 0
        return {"ok": True, "dirtyTxnCount": 0}

    def rollback(self, session_id: str) -> Dict[str, Any]:
        sess = self._get_session(session_id)
        with sess.lock:
            sess.connection.rollback()
            sess.dirty_txn_count = 0
        return {"ok": True, "dirtyTxnCount": 0}

    def cursor_next(self, cursor_id: str, page_size: Optional[int] = None) -> Dict[str, Any]:
        oc = self.cursors.get(cursor_id)
        if not oc:
            return {"cursorId": cursor_id, "items": [], "hasMore": False, "count": 0}
        page = oc.fetch_next(page_size)
        if not page["hasMore"]:
            oc.close()
            self.cursors.pop(cursor_id, None)
        return page

    def cursor_close(self, cursor_id: str) -> Dict[str, Any]:
        oc = self.cursors.pop(cursor_id, None)
        if oc:
            oc.close()
            return {"closed": True}
        return {"closed": False}

    def explain(self, session_id: str, sql: str, fmt: Optional[str] = None) -> Dict[str, Any]:
        sess = self._get_session(session_id)
        with sess.lock:
            return sess.dialect.explain_plan(sess.connection, sql, fmt)

    def compile_object(
        self,
        session_id: str,
        source: str,
        object_name: Optional[str] = None,
        object_type: Optional[str] = None,
        schema: Optional[str] = None,
    ) -> Dict[str, Any]:
        sess = self._get_session(session_id)
        with sess.lock:
            res = execute_single_statement(
                conn=sess.connection,
                session_id=sess.session_id,
                sql=source,
                dbms_output=True,
                dialect=sess.dialect,
            )
            errors = sess.dialect.get_errors(sess.connection, object_name, object_type, schema or sess.schema)
            self.cache.clear(f"{sess.conn_id}:")
            return {"execution": res, "diagnostics": errors}

    # --- Catalog helpers (cached) ---

    def catalog_call(self, method: str, params: Dict[str, Any]) -> Any:
        sess = self._get_session(params["sessionId"])
        schema = params.get("schema") or sess.schema
        bypass_cache = bool(params.get("refresh", False))
        cache_key = f"{sess.conn_id}:{method}:{schema}:{params.get('table') or ''}:{params.get('objectType') or ''}"

        cacheable = method in ("schemas", "tables", "objects", "columns", "constraints", "indexes", "foreign_keys", "package_members")
        if cacheable and not bypass_cache:
            hit = self.cache.get(cache_key)
            if hit is not None:
                return hit

        d = sess.dialect
        with sess.lock:
            if method == "schemas":
                val = d.list_schemas(sess.connection)
            elif method == "tables":
                val = d.list_tables(sess.connection, schema, bool(params.get("includeViews", True)))
            elif method == "objects":
                val = d.list_objects(sess.connection, schema, params.get("objectType"))
            elif method == "columns":
                val = d.list_columns(sess.connection, params["table"], schema)
            elif method == "constraints":
                val = d.list_constraints(sess.connection, params["table"], schema)
            elif method == "indexes":
                val = d.list_indexes(sess.connection, params["table"], schema)
            elif method == "foreign_keys":
                val = d.list_foreign_keys(sess.connection, schema)
            elif method == "ddl":
                val = {"ddl": d.get_ddl(sess.connection, params["objectType"], params["objectName"], schema)}
            elif method == "source":
                val = {
                    "source": d.get_source(sess.connection, params["objectType"], params["objectName"], schema),
                    "diagnostics": d.get_errors(sess.connection, params["objectName"], params["objectType"], schema),
                }
            elif method == "errors":
                val = d.get_errors(sess.connection, params.get("objectName"), params.get("objectType"), schema)
            elif method == "invalid_objects":
                val = d.list_invalid_objects(sess.connection, schema)
            elif method == "search_source":
                val = d.search_source(sess.connection, params["pattern"], schema, int(params.get("limit", 200)))
            elif method == "dependencies":
                val = d.list_dependencies(sess.connection, params["objectName"], schema)
            elif method == "erd":
                val = d.build_erd(sess.connection, params.get("table"), schema)
            elif method == "package_members":
                val = d.list_package_members(sess.connection, params["packageName"], schema)
            else:
                raise ValueError(f"Unknown catalog method: {method}")

        if cacheable:
            self.cache.set(cache_key, val)
        return val

    def dispatch(self, method: str, params: Optional[Dict[str, Any]] = None) -> Any:
        p = params or {}
        if method == "ping":
            drivers = available_drivers()
            return {
                "ok": True,
                "oracledb": drivers.get("oracle"),
                "drivers": drivers,
                "sqlcl": find_sqlcl(self.config.get("engine", {}).get("sqlcl", {}).get("bin", "sql")),
                "vault": self.vault.status(),
            }
        if method == "configure":
            self.__init__(p)
            return {"ok": True}

        # Connections store
        if method == "connections/list":
            active_by_conn = {s.conn_id: s.session_id for s in self.sessions.values()}
            out = []
            for c in self.store.list():
                c_copy = dict(c)
                c_copy["isConnected"] = c["id"] in active_by_conn
                c_copy["sessionId"] = active_by_conn.get(c["id"])
                out.append(c_copy)
            return out
        if method == "connections/upsert":
            password = p.get("password")
            saved = self.store.upsert(p["connection"])
            if password:
                self.vault.set_secret(saved["id"], password)
            return saved
        if method == "connections/delete":
            cid = p["id"]
            deleted = self.store.delete(cid)
            if p.get("deleteSecret", True):
                try:
                    self.vault.delete_secret(cid)
                except Exception:
                    pass
            return {"deleted": deleted}
        if method == "connections/import_dbtools":
            return self.store.import_dbtools(p.get("path"))
        if method == "connections/discover_tns":
            return discover_tnsnames(p.get("tnsAdmin") or self.tns_admin)
        if method == "connections/test":
            return self.test_connection(p["connection"], p.get("password"))

        # Vault
        if method == "vault/status":
            return self.vault.status()
        if method == "vault/unlock":
            return self.vault.unlock(p.get("passphrase"))
        if method == "vault/lock":
            self.vault.lock()
            return self.vault.status()
        if method == "vault/set_secret":
            self.vault.set_secret(p["id"], p["secret"])
            return {"ok": True}
        if method == "vault/delete_secret":
            return {"deleted": self.vault.delete_secret(p["id"])}
        if method == "vault/rotate_key":
            return self.vault.rotate_key(p.get("newPassphrase"))

        # Session lifecycle
        if method == "session/connect":
            return self.connect(
                conn_id=p["connectionId"],
                password=p.get("password"),
                wallet_password=p.get("walletPassword"),
                save_password=bool(p.get("savePassword", False)),
                read_only=p.get("readOnly"),
                dbms_output=bool(p.get("dbmsOutput", True)),
            )
        if method == "session/disconnect":
            return self.disconnect(p["sessionId"])
        if method == "session/reconnect":
            return self.reconnect(p["sessionId"], p.get("password"))
        if method == "session/list":
            return [
                {
                    "sessionId": s.session_id,
                    "connectionId": s.conn_id,
                    "connectionName": s.conn_def.get("name"),
                    "dialect": s.dialect_name,
                    "schema": s.schema,
                    "env": s.conn_def.get("env", "dev"),
                    "readOnly": s.read_only,
                    "dirtyTxnCount": s.dirty_txn_count,
                }
                for s in self.sessions.values()
            ]
        if method == "session/commit":
            return self.commit(p["sessionId"])
        if method == "session/rollback":
            return self.rollback(p["sessionId"])

        # SQL prepare & execution
        if method == "sql/prepare":
            return prepare_sql(p.get("sql", ""), p.get("position"))
        if method == "query/execute":
            return self.execute_query(p)
        if method == "script/execute":
            return self.execute_script(p)
        if method == "query/cancel":
            return self.cancel(p["sessionId"])
        if method == "cursor/next":
            return self.cursor_next(p["cursorId"], p.get("pageSize"))
        if method == "cursor/close":
            return self.cursor_close(p["cursorId"])
        if method == "tuning/explain":
            return self.explain(p["sessionId"], p["sql"], p.get("format"))
        if method == "object/compile":
            return self.compile_object(
                p["sessionId"],
                p["source"],
                p.get("objectName"),
                p.get("objectType"),
                p.get("schema"),
            )

        # SQLcl fallback
        if method == "sqlcl/execute":
            conn_def = self.store.get(p["connectionId"])
            if not conn_def:
                raise KeyError(f"Connection not found: {p['connectionId']}")
            pw = self._resolve_password(conn_def, p.get("password")) or ""
            host = conn_def.get("host", "localhost")
            port = conn_def.get("port", 1521)
            svc = conn_def.get("service_name") or conn_def.get("sid") or "FREEPDB1"
            dsn_url = f"{conn_def.get('user', '')}/{pw}@{host}:{port}/{svc}"
            return run_sqlcl_script(
                dsn_url,
                p["sql"],
                bin_path=self.config.get("engine", {}).get("sqlcl", {}).get("bin", "sql"),
            )

        # Catalog
        if method.startswith("catalog/"):
            sub = method.split("/", 1)[1]
            if sub == "cache_clear":
                self.cache.clear()
                return {"cleared": True}
            return self.catalog_call(sub, p)

        raise ValueError(f"Unknown RPC method: {method}")
