--- Content-Length framed JSON-RPC 2.0 client talking to `bin/supersql-daemon`.

local config = require("super_sql.config")

local M = {}

local state = {
  job_id = nil,
  next_id = 1,
  buffer = "",
  pending = {},
  configured = false,
  mock_handler = nil,
}

local function plugin_root()
  local src = debug.getinfo(1, "S").source
  if src:sub(1, 1) == "@" then
    src = src:sub(2)
  end
  return vim.fn.fnamemodify(src, ":h:h:h:h")
end

---@param fn? fun(method: string, params: table): any, table?
function M.set_mock_handler(fn)
  state.mock_handler = fn
end

---@param payload table
---@return string
local function encode_frame(payload)
  local body = vim.json.encode(payload)
  return string.format("Content-Length: %d\r\n\r\n%s", #body, body)
end

local function drain_frames()
  while true do
    local header_end = state.buffer:find("\r\n\r\n", 1, true)
    if not header_end then
      return
    end
    local header = state.buffer:sub(1, header_end - 1)
    local len_str = header:match("[Cc]ontent%-[Ll]ength:%s*(%d+)")
    local length = tonumber(len_str)
    if not length then
      state.buffer = state.buffer:sub(header_end + 4)
    else
      local body_start = header_end + 4
      local body_end = body_start + length - 1
      if #state.buffer < body_end then
        return
      end
      local raw_body = state.buffer:sub(body_start, body_end)
      state.buffer = state.buffer:sub(body_end + 1)

      local ok, msg = pcall(vim.json.decode, raw_body)
      if ok and type(msg) == "table" and msg.id ~= nil then
        local cb = state.pending[msg.id]
        state.pending[msg.id] = nil
        if cb then
          vim.schedule(function()
            cb(msg.error, msg.result)
          end)
        end
      end
    end
  end
end

function M.is_running()
  return state.mock_handler ~= nil or (state.job_id ~= nil and state.job_id > 0)
end

function M.start()
  if state.mock_handler then
    return true
  end
  if state.job_id and state.job_id > 0 then
    return true
  end

  local launcher = plugin_root() .. "/bin/supersql-daemon"
  if vim.fn.executable(launcher) ~= 1 then
    vim.notify("super-sql.nvim: daemon launcher not executable: " .. launcher, vim.log.levels.ERROR)
    return false
  end

  state.buffer = ""
  state.pending = {}
  state.configured = false

  local this_job_id
  this_job_id = vim.fn.jobstart({ launcher }, {
    rpc = false,
    stdout_buffered = false,
    stderr_buffered = false,
    on_stdout = function(_, data)
      if not data or state.job_id ~= this_job_id then
        return
      end
      -- Neovim splits stdout on \n; rejoin cleanly to preserve exact byte lengths.
      state.buffer = state.buffer .. table.concat(data, "\n")
      drain_frames()
    end,
    on_stderr = function(_, data)
      if not data then
        return
      end
      local msg = vim.trim(table.concat(data, "\n"))
      if msg ~= "" then
        vim.schedule(function()
          vim.notify("[supersql-daemon] " .. msg, vim.log.levels.WARN)
        end)
      end
    end,
    on_exit = function(_, code)
      if state.job_id ~= this_job_id then
        return
      end
      state.job_id = nil
      state.configured = false
      local pending = state.pending
      state.pending = {}
      for _, cb in pairs(pending) do
        vim.schedule(function()
          cb({ code = -32099, message = "supersql-daemon exited (code " .. tostring(code) .. ")" }, nil)
        end)
      end
    end,
  })

  if this_job_id <= 0 then
    vim.notify("super-sql.nvim: failed to start supersql-daemon", vim.log.levels.ERROR)
    return false
  end

  state.job_id = this_job_id
  -- Send initial configuration asynchronously
  M.request("configure", config.get(), function()
    state.configured = true
  end)
  return true
end

function M.stop()
  if state.job_id and state.job_id > 0 then
    pcall(vim.fn.chansend, state.job_id, encode_frame({ jsonrpc = "2.0", id = state.next_id, method = "shutdown", params = {} }))
    pcall(vim.fn.jobstop, state.job_id)
  end
  state.job_id = nil
  state.buffer = ""
  state.pending = {}
  state.configured = false
end

function M.restart()
  M.stop()
  return M.start()
end

---@param method string
---@param params? table
---@param cb fun(err: table|nil, result: any)
function M.request(method, params, cb)
  if state.mock_handler then
    local ok, res, err = pcall(state.mock_handler, method, params or {})
    if not ok then
      cb({ code = -32000, message = tostring(res) }, nil)
    else
      cb(err, res)
    end
    return
  end

  if not M.is_running() then
    if not M.start() then
      cb({ code = -32098, message = "supersql-daemon is not running" }, nil)
      return
    end
  end

  local id = state.next_id
  state.next_id = id + 1
  state.pending[id] = cb

  local frame = encode_frame({
    jsonrpc = "2.0",
    id = id,
    method = method,
    params = params or {},
  })
  local ok = pcall(vim.fn.chansend, state.job_id, frame)
  if not ok then
    state.pending[id] = nil
    cb({ code = -32097, message = "Failed to send RPC frame to supersql-daemon" }, nil)
  end
end

---@param method string
---@param params? table
---@param timeout_ms? integer
---@return any result, table|nil err
function M.request_sync(method, params, timeout_ms)
  local done = false
  local out_res, out_err
  M.request(method, params, function(err, res)
    out_err = err
    out_res = res
    done = true
  end)
  local ok = vim.wait(timeout_ms or 15000, function()
    return done
  end, 10)
  if not ok then
    return nil, { code = -32096, message = "RPC timeout calling " .. method }
  end
  return out_res, out_err
end

return M
