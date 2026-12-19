"""CLI entrypoint for `python -m supersql_daemon`."""

from __future__ import annotations

import sys

from .rpc import RpcServer


def main() -> int:
    server = RpcServer()
    server.serve_forever()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
