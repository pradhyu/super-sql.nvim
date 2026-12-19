"""Secondary Engine: optional Oracle SQLcl (`sql`) script runner bridge."""

from __future__ import annotations

import shutil
import subprocess
from typing import Any, Dict, Optional


def find_sqlcl(bin_path: str = "sql") -> Optional[str]:
    return shutil.which(bin_path)


def run_sqlcl_script(
    dsn_url: str,
    script: str,
    bin_path: str = "sql",
    timeout_sec: int = 120,
) -> Dict[str, Any]:
    """Execute a SQL*Plus/SQLcl script via `sql -S /nolog` and return structured output."""
    exe = find_sqlcl(bin_path)
    if not exe:
        return {
            "ok": False,
            "error": {
                "errorCode": "SQLCL-0001",
                "message": f"Oracle SQLcl binary '{bin_path}' not found on $PATH.",
                "action": "Install Oracle SQLcl or set engine.sqlcl.bin in require('super_sql').setup().",
            },
        }

    stdin_payload = f"SET FEEDBACK ON\nSET ECHO OFF\nCONNECT {dsn_url}\n{script}\nEXIT\n"
    try:
        proc = subprocess.run(
            [exe, "-S", "/nolog"],
            input=stdin_payload,
            capture_output=True,
            text=True,
            timeout=timeout_sec,
            check=False,
        )
        lines = proc.stdout.splitlines()
        err_lines = proc.stderr.splitlines()
        return {
            "ok": proc.returncode == 0,
            "returncode": proc.returncode,
            "stdout": lines,
            "stderr": err_lines,
        }
    except subprocess.TimeoutExpired:
        return {
            "ok": False,
            "error": {
                "errorCode": "SQLCL-TIMEOUT",
                "message": f"SQLcl execution timed out after {timeout_sec}s.",
            },
        }
