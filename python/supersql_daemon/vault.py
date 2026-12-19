"""AES-256-GCM encrypted credential vault & external secret backend resolver.

Supports:
  - "vault": Built-in AES-256-GCM + scrypt encrypted local vault (0600 perms)
      * unlock_mode = "keyring_auto": stores random 256-bit master key in OS keyring
      * unlock_mode = "passphrase": prompts once per session, RAM-only key with idle TTL
  - "keyring": Direct per-connection entries in OS keyring (secret-tool / macOS security)
  - "pass": GPG password-store CLI
  - "op": 1Password CLI
  - "env": Environment variables
  - "prompt": Never persist (caller prompts interactively)
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import secrets
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

VAULT_VERSION = 1
KEYRING_SERVICE = "super-sql.nvim"
MASTER_KEY_ACCOUNT = "__vault_master_key__"


class VaultLockedError(RuntimeError):
    """Raised when attempting to read/write the encrypted vault while locked."""


class VaultError(RuntimeError):
    """Raised on vault decryption, integrity, or backend failure."""


def _default_data_dir() -> Path:
    xdg = os.environ.get("XDG_DATA_HOME")
    base = Path(xdg) if xdg else Path.home() / ".local" / "share"
    return base / "nvim" / "super-sql"


def _os_keyring_available() -> bool:
    if sys.platform == "darwin":
        return shutil.which("security") is not None
    return shutil.which("secret-tool") is not None


def _keyring_get(account: str) -> Optional[str]:
    if sys.platform == "darwin" and shutil.which("security"):
        res = subprocess.run(
            ["security", "find-generic-password", "-s", KEYRING_SERVICE, "-a", account, "-w"],
            capture_output=True,
            text=True,
            check=False,
        )
        return res.stdout.rstrip("\r\n") if res.returncode == 0 else None
    if shutil.which("secret-tool"):
        res = subprocess.run(
            ["secret-tool", "lookup", "service", KEYRING_SERVICE, "account", account],
            capture_output=True,
            text=True,
            check=False,
        )
        return res.stdout.rstrip("\r\n") if res.returncode == 0 and res.stdout else None
    return None


def _keyring_set(account: str, secret: str) -> bool:
    if sys.platform == "darwin" and shutil.which("security"):
        res = subprocess.run(
            ["security", "add-generic-password", "-U", "-s", KEYRING_SERVICE, "-a", account, "-w", secret],
            capture_output=True,
            text=True,
            check=False,
        )
        return res.returncode == 0
    if shutil.which("secret-tool"):
        res = subprocess.run(
            [
                "secret-tool",
                "store",
                f"--label=super-sql.nvim ({account})",
                "service",
                KEYRING_SERVICE,
                "account",
                account,
            ],
            input=secret,
            capture_output=True,
            text=True,
            check=False,
        )
        return res.returncode == 0
    return False


def _keyring_delete(account: str) -> bool:
    if sys.platform == "darwin" and shutil.which("security"):
        res = subprocess.run(
            ["security", "delete-generic-password", "-s", KEYRING_SERVICE, "-a", account],
            capture_output=True,
            text=True,
            check=False,
        )
        return res.returncode == 0
    if shutil.which("secret-tool"):
        res = subprocess.run(
            ["secret-tool", "clear", "service", KEYRING_SERVICE, "account", account],
            capture_output=True,
            text=True,
            check=False,
        )
        return res.returncode == 0
    return False


def _derive_key(passphrase: str, salt: bytes, n: int = 2**14, r: int = 8, p: int = 1) -> bytes:
    return hashlib.scrypt(passphrase.encode("utf-8"), salt=salt, n=n, r=r, p=p, dklen=32)


def _atomic_write_0600(path: Path, payload: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=".vault-", suffix=".tmp", dir=str(path.parent))
    try:
        os.chmod(tmp_name, 0o600)
        with os.fdopen(fd, "wb") as f:
            f.write(payload)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp_name, path)
        os.chmod(path, 0o600)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


class EncryptedVault:
    """AES-256-GCM authenticated encrypted local credential store."""

    def __init__(
        self,
        vault_path: Optional[str | Path] = None,
        unlock_mode: str = "keyring_auto",
        auto_lock_minutes: int = 30,
        backend: str = "vault",
    ) -> None:
        self.path = Path(vault_path) if vault_path else _default_data_dir() / "secrets.vault.enc"
        self.unlock_mode = unlock_mode
        self.auto_lock_minutes = max(0, int(auto_lock_minutes))
        self.backend = backend

        self._master_secret: Optional[str] = None
        self._derived_key: Optional[bytes] = None
        self._salt: Optional[bytes] = None
        self._last_access: float = 0.0

    def _check_idle_lock(self) -> None:
        if self.auto_lock_minutes <= 0 or self._derived_key is None:
            return
        if time.monotonic() - self._last_access > self.auto_lock_minutes * 60:
            self.lock()

    def _touch(self) -> None:
        self._last_access = time.monotonic()

    @property
    def is_unlocked(self) -> bool:
        self._check_idle_lock()
        return self._derived_key is not None

    def lock(self) -> None:
        """Wipe in-memory master key material."""
        self._master_secret = None
        self._derived_key = None
        self._salt = None
        self._last_access = 0.0

    def _read_envelope(self) -> Optional[Dict[str, Any]]:
        if not self.path.exists():
            return None
        try:
            return json.loads(self.path.read_text(encoding="utf-8"))
        except Exception as exc:
            raise VaultError(f"Corrupt vault file {self.path}: {exc}") from exc

    def _ensure_keyring_master_secret(self) -> Optional[str]:
        if not _os_keyring_available():
            return None
        existing = _keyring_get(MASTER_KEY_ACCOUNT)
        if existing:
            return existing
        generated = base64.urlsafe_b64encode(secrets.token_bytes(32)).decode("ascii")
        if _keyring_set(MASTER_KEY_ACCOUNT, generated):
            return generated
        return None

    def unlock(self, passphrase: Optional[str] = None) -> Dict[str, Any]:
        """Unlock the vault using explicit passphrase or keyring_auto master key."""
        secret = passphrase
        if secret is None and self.unlock_mode == "keyring_auto":
            secret = self._ensure_keyring_master_secret()
        if not secret:
            raise VaultLockedError(
                "Vault is locked. Provide a master passphrase via :SuperSql vault unlock."
            )

        envelope = self._read_envelope()
        if envelope is None:
            salt = secrets.token_bytes(16)
            key = _derive_key(secret, salt)
            self._master_secret = secret
            self._salt = salt
            self._derived_key = key
            self._touch()
            self._write_secrets({})
            return self.status()

        try:
            salt = base64.b64decode(envelope["salt"])
            nonce = base64.b64decode(envelope["nonce"])
            ciphertext = base64.b64decode(envelope["ciphertext"])
            kdf_params = envelope.get("kdf_params", {})
            key = _derive_key(
                secret,
                salt,
                n=int(kdf_params.get("n", 2**14)),
                r=int(kdf_params.get("r", 8)),
                p=int(kdf_params.get("p", 1)),
            )
            aes = AESGCM(key)
            aad = f"super-sql.vault.v{envelope.get('version', VAULT_VERSION)}".encode("ascii")
            aes.decrypt(nonce, ciphertext, aad)
        except Exception as exc:
            raise VaultError("Invalid vault passphrase or corrupted vault file") from exc

        self._master_secret = secret
        self._salt = salt
        self._derived_key = key
        self._touch()
        return self.status()

    def _auto_unlock_if_configured(self) -> None:
        self._check_idle_lock()
        if self._derived_key is not None:
            return
        if self.unlock_mode == "keyring_auto":
            self.unlock(passphrase=None)
        else:
            raise VaultLockedError("Vault is locked. Unlock with :SuperSql vault unlock.")

    def _read_secrets(self) -> Dict[str, str]:
        self._auto_unlock_if_configured()
        assert self._derived_key is not None
        envelope = self._read_envelope()
        if envelope is None:
            return {}
        nonce = base64.b64decode(envelope["nonce"])
        ciphertext = base64.b64decode(envelope["ciphertext"])
        aad = f"super-sql.vault.v{envelope.get('version', VAULT_VERSION)}".encode("ascii")
        try:
            plaintext = AESGCM(self._derived_key).decrypt(nonce, ciphertext, aad)
            data = json.loads(plaintext.decode("utf-8"))
        except Exception as exc:
            raise VaultError(f"Failed to decrypt vault: {exc}") from exc
        self._touch()
        return dict(data.get("secrets", {}))

    def _write_secrets(self, secrets_map: Dict[str, str]) -> None:
        assert self._master_secret is not None
        salt = secrets.token_bytes(16)
        key = _derive_key(self._master_secret, salt)
        nonce = secrets.token_bytes(12)
        aad = f"super-sql.vault.v{VAULT_VERSION}".encode("ascii")
        payload = json.dumps({"secrets": secrets_map, "updated_at": int(time.time())}).encode("utf-8")
        ciphertext = AESGCM(key).encrypt(nonce, payload, aad)
        envelope = {
            "version": VAULT_VERSION,
            "cipher": "AES-256-GCM",
            "kdf": "scrypt",
            "kdf_params": {"n": 2**14, "r": 8, "p": 1},
            "salt": base64.b64encode(salt).decode("ascii"),
            "nonce": base64.b64encode(nonce).decode("ascii"),
            "ciphertext": base64.b64encode(ciphertext).decode("ascii"),
        }
        _atomic_write_0600(self.path, json.dumps(envelope, indent=2).encode("utf-8"))
        self._salt = salt
        self._derived_key = key
        self._touch()

    def set_secret(self, conn_id: str, secret: str) -> None:
        if self.backend == "keyring":
            if not _keyring_set(conn_id, secret):
                raise VaultError("Failed to store password in OS keyring")
            return
        if self.backend in ("env", "prompt"):
            return
        if self.backend == "vault":
            data = self._read_secrets()
            data[conn_id] = secret
            self._write_secrets(data)
            return
        raise VaultError(f"Saving passwords is not supported for backend '{self.backend}'")

    def get_secret(
        self,
        conn_id: str,
        *,
        env_var: Optional[str] = None,
        pass_entry: Optional[str] = None,
        op_ref: Optional[str] = None,
    ) -> Optional[str]:
        if env_var:
            return os.environ.get(env_var)
        if self.backend == "env":
            key = f"SUPERSQL_PASSWORD_{conn_id.upper().replace('-', '_')}"
            return os.environ.get(key)
        if self.backend == "prompt":
            return None
        if self.backend == "keyring":
            return _keyring_get(conn_id)
        if self.backend == "pass" and pass_entry:
            res = subprocess.run(["pass", "show", pass_entry], capture_output=True, text=True, check=False)
            return res.stdout.splitlines()[0] if res.returncode == 0 and res.stdout else None
        if self.backend == "op" and op_ref:
            res = subprocess.run(["op", "read", op_ref], capture_output=True, text=True, check=False)
            return res.stdout.rstrip("\r\n") if res.returncode == 0 else None
        if self.backend == "vault":
            data = self._read_secrets()
            return data.get(conn_id)
        return None

    def delete_secret(self, conn_id: str) -> bool:
        if self.backend == "keyring":
            return _keyring_delete(conn_id)
        if self.backend == "vault":
            data = self._read_secrets()
            removed = conn_id in data
            data.pop(conn_id, None)
            if removed:
                self._write_secrets(data)
            return removed
        return False

    def list_keys(self) -> List[str]:
        if self.backend != "vault":
            return []
        return sorted(self._read_secrets().keys())

    def rotate_key(self, new_passphrase: Optional[str] = None) -> Dict[str, Any]:
        """Re-encrypt vault with a brand-new passphrase or regenerated keyring key."""
        data = self._read_secrets()
        if new_passphrase:
            self._master_secret = new_passphrase
            self.unlock_mode = "passphrase"
        elif self.unlock_mode == "keyring_auto" and _os_keyring_available():
            new_secret = base64.urlsafe_b64encode(secrets.token_bytes(32)).decode("ascii")
            if not _keyring_set(MASTER_KEY_ACCOUNT, new_secret):
                raise VaultError("Failed to update OS keyring master key")
            self._master_secret = new_secret
        else:
            raise VaultError("Provide new_passphrase to rotate key")
        self._write_secrets(data)
        return self.status()

    def status(self) -> Dict[str, Any]:
        self._check_idle_lock()
        return {
            "backend": self.backend,
            "path": str(self.path),
            "exists": self.path.exists(),
            "unlock_mode": self.unlock_mode,
            "keyring_available": _os_keyring_available(),
            "unlocked": self._derived_key is not None,
            "auto_lock_minutes": self.auto_lock_minutes,
            "cipher": "AES-256-GCM",
            "kdf": "scrypt",
        }
