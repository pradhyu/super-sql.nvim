"""Oracle connection authentication, DSN builder, tnsnames.ora parser & Cloud Wallet loader."""

from __future__ import annotations

import atexit
import os
import re
import shutil
import tempfile
import zipfile
from pathlib import Path
from typing import Any, Dict, List, Optional

try:
    import oracledb
except ImportError:  # pragma: no cover
    oracledb = None  # type: ignore


_TEMP_WALLET_DIRS: List[Path] = []


def _cleanup_wallets() -> None:
    for d in _TEMP_WALLET_DIRS:
        try:
            shutil.rmtree(d, ignore_errors=True)
        except OSError:
            pass


atexit.register(_cleanup_wallets)


def parse_tnsnames(path: str | Path) -> Dict[str, str]:
    """Parse an Oracle tnsnames.ora file into {ALIAS: descriptor}."""
    file_path = Path(path).expanduser()
    if not file_path.is_file():
        return {}
    lines = []
    for raw in file_path.read_text(encoding="utf-8", errors="replace").splitlines():
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        lines.append(stripped)
    text = " ".join(lines)

    entries: Dict[str, str] = {}
    i = 0
    n = len(text)
    alias_re = re.compile(r"([A-Za-z0-9_.,-]+(?:\s*,\s*[A-Za-z0-9_.,-]+)*)\s*=\s*\(")
    while i < n:
        m = alias_re.search(text, i)
        if not m:
            break
        aliases = [a.strip() for a in m.group(1).split(",") if a.strip()]
        start_paren = m.end() - 1
        depth = 0
        j = start_paren
        while j < n:
            if text[j] == "(":
                depth += 1
            elif text[j] == ")":
                depth -= 1
                if depth == 0:
                    j += 1
                    break
            j += 1
        descriptor = text[start_paren:j].strip()
        for alias in aliases:
            entries[alias] = descriptor
        i = j
    return entries


def discover_tnsnames(tns_admin: Optional[str] = None) -> Dict[str, str]:
    """Discover and merge tnsnames.ora aliases from configured & standard paths."""
    candidates: List[Path] = []
    if tns_admin:
        candidates.append(Path(tns_admin).expanduser() / "tnsnames.ora")
    env_tns = os.environ.get("TNS_ADMIN")
    if env_tns:
        candidates.append(Path(env_tns).expanduser() / "tnsnames.ora")
    candidates.append(Path.home() / ".tnsnames.ora")
    candidates.append(Path.home() / "tnsnames.ora")

    merged: Dict[str, str] = {}
    for cand in candidates:
        if cand.is_file():
            for alias, desc in parse_tnsnames(cand).items():
                merged.setdefault(alias, desc)
    return merged


def extract_wallet_zip(wallet_zip: str | Path) -> Path:
    """Safely extract an Oracle Cloud Wallet.zip into a private 0700 directory."""
    src = Path(wallet_zip).expanduser()
    if src.is_dir():
        return src
    if not src.is_file():
        raise FileNotFoundError(f"Oracle Wallet not found: {src}")

    target = Path(tempfile.mkdtemp(prefix="supersql-wallet-"))
    os.chmod(target, 0o700)
    _TEMP_WALLET_DIRS.append(target)

    with zipfile.ZipFile(src, "r") as zf:
        for member in zf.infolist():
            name = Path(member.filename).name
            if not name or member.is_dir():
                continue
            dest = target / name
            with zf.open(member, "r") as src_f, open(dest, "wb") as dst_f:
                shutil.copyfileobj(src_f, dst_f)
            os.chmod(dest, 0o600)
    return target


def resolve_auth_mode(role: Optional[str]) -> Optional[int]:
    if oracledb is None or not role:
        return None
    mapping = {
        "DEFAULT": None,
        "SYSDBA": getattr(oracledb, "AUTH_MODE_SYSDBA", None),
        "SYSOPER": getattr(oracledb, "AUTH_MODE_SYSOPER", None),
        "SYSASM": getattr(oracledb, "AUTH_MODE_SYSASM", None),
        "SYSBACKUP": getattr(oracledb, "AUTH_MODE_SYSBKP", getattr(oracledb, "AUTH_MODE_SYSBACKUP", None)),
        "SYSBKP": getattr(oracledb, "AUTH_MODE_SYSBKP", None),
        "SYSDG": getattr(oracledb, "AUTH_MODE_SYSDGD", getattr(oracledb, "AUTH_MODE_SYSDG", None)),
        "SYSDGD": getattr(oracledb, "AUTH_MODE_SYSDGD", None),
        "SYSKM": getattr(oracledb, "AUTH_MODE_SYSKMT", getattr(oracledb, "AUTH_MODE_SYSKM", None)),
        "SYSKMT": getattr(oracledb, "AUTH_MODE_SYSKMT", None),
        "SYSRAC": getattr(oracledb, "AUTH_MODE_SYSRAC", None),
    }
    return mapping.get(role.upper())


def build_connect_kwargs(
    conn_def: Dict[str, Any],
    password: Optional[str],
    wallet_password: Optional[str] = None,
    tns_admin: Optional[str] = None,
) -> Dict[str, Any]:
    """Build keyword arguments for `oracledb.connect(**kwargs)`."""
    kwargs: Dict[str, Any] = {}
    conn_type = (conn_def.get("type") or "basic").lower()

    user = conn_def.get("user") or ""
    proxy_user = conn_def.get("proxy_user")
    if proxy_user and user:
        kwargs["user"] = f"{user}[{proxy_user}]"
    elif user and user != "/":
        kwargs["user"] = user
    elif user == "/":
        kwargs["externalauth"] = True

    if password is not None and not kwargs.get("externalauth"):
        kwargs["password"] = password

    mode = resolve_auth_mode(conn_def.get("role"))
    if mode is not None:
        kwargs["mode"] = mode

    if conn_type == "wallet":
        wallet_dir = extract_wallet_zip(conn_def["wallet_path"])
        kwargs["config_dir"] = str(wallet_dir)
        kwargs["wallet_location"] = str(wallet_dir)
        if wallet_password:
            kwargs["wallet_password"] = wallet_password
        kwargs["dsn"] = conn_def.get("tns_alias") or conn_def.get("service_name") or conn_def.get("dsn")
    elif conn_type == "tns":
        alias = conn_def.get("tns_alias") or conn_def.get("dsn") or ""
        tns_dir = conn_def.get("tns_admin") or tns_admin or os.environ.get("TNS_ADMIN")
        if tns_dir and (Path(tns_dir).expanduser() / "tnsnames.ora").is_file():
            kwargs["config_dir"] = str(Path(tns_dir).expanduser())
            kwargs["dsn"] = alias
        else:
            aliases = discover_tnsnames(tns_dir)
            kwargs["dsn"] = aliases.get(alias, alias)
    elif conn_type == "custom":
        kwargs["dsn"] = conn_def["dsn"]
    else:
        host = conn_def.get("host") or "localhost"
        port = int(conn_def.get("port") or 1521)
        service_name = conn_def.get("service_name")
        sid = conn_def.get("sid")
        if oracledb is not None:
            if service_name:
                kwargs["dsn"] = oracledb.makedsn(host, port, service_name=service_name)
            elif sid:
                kwargs["dsn"] = oracledb.makedsn(host, port, sid=sid)
            else:
                kwargs["dsn"] = f"{host}:{port}"
        else:
            suffix = service_name or sid or "FREEPDB1"
            kwargs["dsn"] = f"{host}:{port}/{suffix}"

    return kwargs
