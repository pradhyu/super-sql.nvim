--- Per-file Oracle datasource binding persistence & `-- @connection:` directive parser.
--- Each `.sql` / `.plsql` / `.sqlnb` file can remember and switch its own datasource independently.

local M = {}

local function store_path()
  local dir = vim.fn.stdpath("data") .. "/super-sql"
  vim.fn.mkdir(dir, "p")
  return dir .. "/file_bindings.json"
end

local function load_map()
  local p = store_path()
  if vim.fn.filereadable(p) ~= 1 then
    return {}
  end
  local ok, data = pcall(vim.json.decode, table.concat(vim.fn.readfile(p), "\n"))
  return (ok and type(data) == "table") and data or {}
end

local function save_map(tbl)
  local ok, encoded = pcall(vim.json.encode, tbl)
  if not ok then return end
  local f = io.open(store_path(), "w")
  if f then
    f:write(encoded)
    f:close()
  end
end

local function buf_key(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  if not name or name == "" then return nil end
  return vim.fn.fnamemodify(name, ":p")
end

--- Parse optional `-- @connection: <id_or_name>` header directive from lines 1..10.
---@param bufnr integer
---@return string|nil
function M.parse_header_directive(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then return nil end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, 10, false)
  for _, line in ipairs(lines) do
    local conn = line:match("^%s*%-%-%s*@connection:%s*(.-)%s*$")
      or line:match("^%s*<!%-%-%s*@connection:%s*(.-)%s*%-%->%s*$")
    if conn and conn ~= "" then
      return conn
    end
  end
  return nil
end

--- Write or update `-- @connection: <id>` at line 1 of a SQL buffer.
---@param bufnr integer
---@param conn_id string
function M.write_header_directive(bufnr, conn_id)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, 10, false)
  local directive = "-- @connection: " .. conn_id
  for i, line in ipairs(lines) do
    if line:match("^%s*%-%-%s*@connection:") then
      vim.api.nvim_buf_set_lines(bufnr, i - 1, i, false, { directive })
      return
    end
  end
  vim.api.nvim_buf_set_lines(bufnr, 0, 0, false, { directive })
end

---@param bufnr integer
---@param conn_id string
---@param conn_name? string
function M.bind_file(bufnr, conn_id, conn_name)
  local key = buf_key(bufnr)
  if not key then return end
  local map = load_map()
  map[key] = { connection_id = conn_id, connection_name = conn_name or conn_id }
  save_map(map)
end

---@param bufnr integer
---@return string|nil conn_id
function M.get_for_buffer(bufnr)
  local header = M.parse_header_directive(bufnr)
  if header then return header end
  local key = buf_key(bufnr)
  if not key then return nil end
  local map = load_map()
  local entry = map[key]
  return entry and entry.connection_id or nil
end

return M
