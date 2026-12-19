--- Managed Python virtualenv bootstrapper for supersql-daemon.

local M = {}

function M.venv_dir()
  return vim.fn.stdpath("data") .. "/super-sql/venv"
end

function M.venv_python()
  return M.venv_dir() .. "/bin/python"
end

function M.is_ready()
  local py = M.venv_python()
  if vim.fn.executable(py) ~= 1 then
    return false
  end
  local res = vim.system({ py, "-c", "import oracledb, cryptography" }, { text = true }):wait()
  return res.code == 0
end

---@param cb? fun(ok: boolean, msg: string)
function M.bootstrap(cb)
  local venv = M.venv_dir()
  local py = M.venv_python()
  vim.fn.mkdir(vim.fn.fnamemodify(venv, ":h"), "p")

  local cmd
  if vim.fn.executable("uv") == 1 then
    cmd = { "sh", "-c", string.format("uv venv %q && uv pip install --python %q oracledb cryptography 'psycopg[binary]' pymysql", venv, py) }
  else
    cmd = {
      "sh",
      "-c",
      string.format("python3 -m venv %q && %q -m pip install --upgrade pip oracledb cryptography 'psycopg[binary]' pymysql", venv, py),
    }
  end

  vim.notify("super-sql.nvim: bootstrapping Python daemon venv (oracledb + psycopg + pymysql + cryptography)...", vim.log.levels.INFO)
  vim.system(cmd, { text = true }, function(res)
    vim.schedule(function()
      if res.code == 0 then
        vim.notify("super-sql.nvim: daemon virtualenv ready at " .. venv, vim.log.levels.INFO)
        if cb then cb(true, venv) end
      else
        local err = (res.stderr or res.stdout or "unknown error")
        vim.notify("super-sql.nvim: bootstrap failed: " .. err, vim.log.levels.ERROR)
        if cb then cb(false, err) end
      end
    end)
  end)
end

return M
