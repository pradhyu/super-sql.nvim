"""Content-Length framed JSON-RPC 2.0 stdio transport for supersql-daemon."""

from __future__ import annotations

import json
import sys
import threading
import traceback
from concurrent.futures import ThreadPoolExecutor
from typing import Any, BinaryIO, Dict, Optional

from .sessions import SessionManager
from .vault import VaultLockedError


def _write_message(out: BinaryIO, payload: Dict[str, Any], lock: threading.Lock) -> None:
    body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    header = f"Content-Length: {len(body)}\r\n\r\n".encode("ascii")
    with lock:
        out.write(header)
        out.write(body)
        out.flush()


def _read_message(inp: BinaryIO) -> Optional[Dict[str, Any]]:
    content_length: Optional[int] = None
    while True:
        line = inp.readline()
        if not line:
            return None
        decoded = line.decode("ascii", errors="replace").strip()
        if decoded == "":
            if content_length is not None:
                break
            continue
        if decoded.lower().startswith("content-length:"):
            content_length = int(decoded.split(":", 1)[1].strip())
    if content_length is None or content_length <= 0:
        return None
    body = inp.read(content_length)
    if not body:
        return None
    return json.loads(body.decode("utf-8"))


class RpcServer:
    """Concurrent JSON-RPC 2.0 server supporting non-blocking cancellation."""

    def __init__(self, manager: Optional[SessionManager] = None) -> None:
        self.manager = manager or SessionManager()
        self._write_lock = threading.Lock()
        self._executor = ThreadPoolExecutor(max_workers=8, thread_name_prefix="supersql-rpc")

    def _handle_request(self, msg: Dict[str, Any], out: BinaryIO) -> None:
        req_id = msg.get("id")
        method = msg.get("method")
        params = msg.get("params") or {}
        if not method:
            return
        try:
            result = self.manager.dispatch(method, params)
            if req_id is not None:
                _write_message(out, {"jsonrpc": "2.0", "id": req_id, "result": result}, self._write_lock)
        except VaultLockedError as exc:
            if req_id is not None:
                _write_message(
                    out,
                    {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "error": {"code": -32001, "message": str(exc), "data": {"vaultLocked": True}},
                    },
                    self._write_lock,
                )
        except Exception as exc:
            if req_id is not None:
                _write_message(
                    out,
                    {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "error": {
                            "code": -32000,
                            "message": str(exc),
                            "data": {"type": type(exc).__name__, "trace": traceback.format_exc(limit=4)},
                        },
                    },
                    self._write_lock,
                )

    def serve_forever(
        self,
        inp: Optional[BinaryIO] = None,
        out: Optional[BinaryIO] = None,
    ) -> None:
        stream_in = inp or sys.stdin.buffer
        stream_out = out or sys.stdout.buffer
        ASYNC_METHODS = {
            "query/execute", "script/execute", "tuning/explain", "sqlcl/execute",
            "session/connect", "connections/test",
        }
        pending_futures = []
        try:
            while True:
                msg = _read_message(stream_in)
                if msg is None:
                    break
                method = msg.get("method")
                if method == "shutdown":
                    for fut in pending_futures:
                        fut.result()
                    req_id = msg.get("id")
                    if req_id is not None:
                        _write_message(stream_out, {"jsonrpc": "2.0", "id": req_id, "result": {"ok": True}}, self._write_lock)
                    break
                if method in ASYNC_METHODS or (isinstance(method, str) and method.startswith("catalog/")):
                    pending_futures.append(self._executor.submit(self._handle_request, msg, stream_out))
                else:
                    self._handle_request(msg, stream_out)
        finally:
            self._executor.shutdown(wait=True)
            for sid in list(self.manager.sessions.keys()):
                self.manager.disconnect(sid)
