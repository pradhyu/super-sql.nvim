--- Persistent JSONL SQL execution history & auto-saved worksheet scratchpads.

local M = {}

local function data_dir()
  local dir = vim.fn.stdpath("data") .. "/super-sql"
  vim.fn.mkdir(dir, "p")
  return dir
end

function M.history_path()
  return data_dir() .. "/history.jsonl"
end

---@param entry { sql: string, connection?: string, sql_id?: string, elapsed_ms?: integer, rows?: integer, ok: boolean, error?: string }
function M.record(entry)
  local item = vim.tbl_extend("force", entry, {
    timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
  })
  local ok, line = pcall(vim.json.encode, item)
  if not ok then
    return
  end
  local f = io.open(M.history_path(), "a")
  if f then
    f:write(line .. "\n")
    f:close()
  end
end

---@param limit? integer
---@return table[]
function M.list(limit)
  limit = limit or 200
  local path = M.history_path()
  if vim.fn.filereadable(path) ~= 1 then
    return {}
  end
  local lines = vim.fn.readfile(path)
  local out = {}
  for i = #lines, 1, -1 do
    local ok, decoded = pcall(vim.json.decode, lines[i])
    if ok and type(decoded) == "table" then
      table.insert(out, decoded)
      if #out >= limit then
        break
      end
    end
  end
  return out
end

function M.scratchpad_path(conn_id)
  local dir = data_dir() .. "/scratchpads"
  vim.fn.mkdir(dir, "p")
  local safe = (conn_id or "default"):gsub("[^a-zA-Z0-9_-]", "_")
  return dir .. "/" .. safe .. ".sql"
end

return M
