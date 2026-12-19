"""Tests for AES-256-GCM EncryptedVault."""

from __future__ import annotations

import json
import os
import stat
from pathlib import Path

import pytest

from supersql_daemon.vault import EncryptedVault, VaultError, VaultLockedError


def test_vault_encrypt_decrypt_and_permissions(tmp_path: Path) -> None:
    vault_file = tmp_path / "secrets.vault.enc"
    v = EncryptedVault(vault_path=vault_file, unlock_mode="passphrase", auto_lock_minutes=30)

    assert not v.is_unlocked
    with pytest.raises(VaultLockedError):
        v.get_secret("local-oracle")

    v.unlock("super-secret-master-pass")
    assert v.is_unlocked

    v.set_secret("local-oracle", "DevPass123!")
    v.set_secret("prod-erp", "UltraSecret#99")

    # Verify strict 0600 file permissions and zero plaintext leakage on disk
    mode = stat.S_IMODE(os.stat(vault_file).st_mode)
    assert mode == 0o600
    raw_disk = vault_file.read_text(encoding="utf-8")
    assert "DevPass123!" not in raw_disk
    assert "UltraSecret#99" not in raw_disk
    assert "AES-256-GCM" in raw_disk

    # Lock wipes in-memory key; re-opening requires valid passphrase
    v.lock()
    assert not v.is_unlocked

    v2 = EncryptedVault(vault_path=vault_file, unlock_mode="passphrase")
    with pytest.raises(VaultError):
        v2.unlock("wrong-passphrase")

    v2.unlock("super-secret-master-pass")
    assert v2.get_secret("local-oracle") == "DevPass123!"
    assert v2.get_secret("prod-erp") == "UltraSecret#99"
    assert v2.list_keys() == ["local-oracle", "prod-erp"]

    # Rotate passphrase and verify secrets survive
    v2.rotate_key("rotated-master-2026")
    v3 = EncryptedVault(vault_path=vault_file, unlock_mode="passphrase")
    with pytest.raises(VaultError):
        v3.unlock("super-secret-master-pass")
    v3.unlock("rotated-master-2026")
    assert v3.get_secret("local-oracle") == "DevPass123!"

    # Delete secret
    assert v3.delete_secret("prod-erp") is True
    assert v3.get_secret("prod-erp") is None


def test_vault_detects_tampered_ciphertext(tmp_path: Path) -> None:
    vault_file = tmp_path / "tampered.vault.enc"
    v = EncryptedVault(vault_path=vault_file, unlock_mode="passphrase")
    v.unlock("master")
    v.set_secret("conn1", "secret1")

    env = json.loads(vault_file.read_text(encoding="utf-8"))
    # Flip a character in base64 ciphertext
    ct = env["ciphertext"]
    env["ciphertext"] = ("A" if ct[0] != "A" else "B") + ct[1:]
    vault_file.write_text(json.dumps(env), encoding="utf-8")

    v2 = EncryptedVault(vault_path=vault_file, unlock_mode="passphrase")
    with pytest.raises(VaultError):
        v2.unlock("master")
