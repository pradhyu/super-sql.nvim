"""Connection definition store & Oracle ~/.DBTools/connections.json importer."""

from __future__ import annotations

import json
import os
import re
import tempfile
from pathlib import Path
from typing import Any, Dict, List, Optional

from .dialects.base import normalize_dialect_name


def _default_store_path() -> Path:
    xdg = os.environ.get("XDG_DATA_HOME")
    base = Path(xdg) if xdg else Path.home() / ".local" / "share"
    return base / "nvim" / "super-sql" / "connections.json"


def _slugify(name: str) -> str:
    slug = re.sub(r"[^a-zA-Z0-9_-]+", "-", name.strip().lower()).strip("-")
    return slug or "connection"


class ConnectionStore:
    """Manages saved Oracle connection definitions (strictly without plaintext passwords)."""

    def __init__(self, store_path: Optional[str | Path] = None) -> None:
        self.path = Path(store_path).expanduser() if store_path else _default_store_path()
        self._connections: Dict[str, Dict[str, Any]] = {}
        self.load()

    def load(self) -> List[Dict[str, Any]]:
        if not self.path.exists():
            self._connections = {}
            return []
        try:
            raw = json.loads(self.path.read_text(encoding="utf-8"))
        except Exception:
            self._connections = {}
            return []
        items = raw.get("connections", []) if isinstance(raw, dict) else raw
        self._connections = {}
        for item in items:
            if isinstance(item, dict) and item.get("id"):
                clean = self._sanitize(item)
                self._connections[clean["id"]] = clean
        return self.list()

    def _sanitize(self, conn: Dict[str, Any]) -> Dict[str, Any]:
        """Strip any accidental plaintext password fields before persisting."""
        clean = {k: v for k, v in conn.items() if k not in ("password", "wallet_password")}
        dialect = normalize_dialect_name(clean.get("dialect"))
        clean["dialect"] = dialect
        clean.setdefault("id", _slugify(clean.get("name", dialect)))
        clean.setdefault("name", clean["id"])
        clean.setdefault("type", "file" if dialect == "sqlite" else "basic")
        clean.setdefault("env", "dev")
        clean.setdefault("read_only", False)
        clean.setdefault("folder", "")
        if dialect == "oracle":
            clean.setdefault("role", "DEFAULT")
        return clean

    def save(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        payload = json.dumps({"version": 1, "connections": self.list()}, indent=2).encode("utf-8")
        fd, tmp = tempfile.mkstemp(prefix=".conns-", suffix=".tmp", dir=str(self.path.parent))
        try:
            os.chmod(tmp, 0o600)
            with os.fdopen(fd, "wb") as f:
                f.write(payload)
                f.flush()
                os.fsync(f.fileno())
            os.replace(tmp, self.path)
            os.chmod(self.path, 0o600)
        except Exception:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise

    def list(self) -> List[Dict[str, Any]]:
        return sorted(
            self._connections.values(),
            key=lambda c: (c.get("folder") or "", (c.get("name") or "").lower()),
        )

    def get(self, conn_id: str) -> Optional[Dict[str, Any]]:
        if conn_id in self._connections:
            return dict(self._connections[conn_id])
        for c in self._connections.values():
            if (c.get("name") or "").lower() == conn_id.lower():
                return dict(c)
        return None

    def upsert(self, conn: Dict[str, Any]) -> Dict[str, Any]:
        clean = self._sanitize(conn)
        self._connections[clean["id"]] = clean
        self.save()
        return dict(clean)

    def delete(self, conn_id: str) -> bool:
        target = self.get(conn_id)
        if not target:
            return False
        self._connections.pop(target["id"], None)
        self.save()
        return True

    def import_dbtools(self, dbtools_path: Optional[str | Path] = None) -> List[Dict[str, Any]]:
        """Import connections from Oracle SQL Developer VS Code / SQLcl ~/.DBTools/connections.json."""
        candidates = []
        if dbtools_path:
            candidates.append(Path(dbtools_path).expanduser())
        else:
            candidates.extend([
                Path.home() / ".DBTools" / "connections.json",
                Path.home() / ".dbtools" / "connections.json",
                Path.home() / ".config" / "DBTools" / "connections.json",
            ])

        imported: List[Dict[str, Any]] = []
        for path in candidates:
            if not path.is_file():
                continue
            try:
                data = json.loads(path.read_text(encoding="utf-8"))
            except Exception:
                continue
            raw_list = data.get("connections", data if isinstance(data, list) else [])
            if isinstance(raw_list, dict):
                raw_list = list(raw_list.values())
            for item in raw_list:
                if not isinstance(item, dict):
                    continue
                name = item.get("name") or item.get("connName") or "dbtools-conn"
                info = item.get("info", item)
                conn_def: Dict[str, Any] = {
                    "id": _slugify(f"dbtools-{name}"),
                    "name": name,
                    "user": info.get("user") or info.get("username") or "",
                    "host": info.get("hostname") or info.get("host") or "localhost",
                    "port": int(info.get("port") or 1521),
                    "service_name": info.get("serviceName") or info.get("service_name"),
                    "sid": info.get("sid"),
                    "tns_alias": info.get("customUrl") or info.get("tnsAlias"),
                    "wallet_path": info.get("wallet") or info.get("walletPath"),
                    "folder": item.get("folder") or "DBTools",
                    "role": info.get("role") or "DEFAULT",
                    "env": "dev",
                    "source": "dbtools",
                }
                if conn_def.get("wallet_path"):
                    conn_def["type"] = "wallet"
                elif conn_def.get("tns_alias") and not conn_def.get("service_name") and not conn_def.get("sid"):
                    conn_def["type"] = "tns"
                else:
                    conn_def["type"] = "basic"
                saved = self.upsert(conn_def)
                imported.append(saved)
        return imported
