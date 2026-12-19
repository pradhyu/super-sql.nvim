#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DATA_HOME="${XDG_DATA_HOME:-${HOME}/.local/share}"
VENV_PY="${DATA_HOME}/nvim/super-sql/venv/bin/python"

if [[ -x "${VENV_PY}" ]]; then
  PY="${VENV_PY}"
else
  PY="$(command -v python3)"
fi

echo "==> Running Python daemon unit & RPC tests (pytest)"
PYTHONPATH="${ROOT}/python" "${PY}" -m pytest -q "${ROOT}/tests/python"

echo ""
echo "==> Running Headless Neovim Lua + live daemon specs"
nvim --headless -u NONE -i NONE \
  --cmd "set noswapfile rtp+=${ROOT}" \
  -c "luafile ${ROOT}/tests/lua/test_super_sql_spec.lua" \
  -c "qa!"
