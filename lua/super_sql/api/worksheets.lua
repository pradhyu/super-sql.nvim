--- 1:1 Lua mirror of `@oracle/sql-developer-api` (`Worksheets`, `Worksheet`, `registerCommand`).

local state = require("super_sql.core.state")

local M = {}

local Worksheet = {}
Worksheet.__index = Worksheet

function Worksheet.new(bufnr)
  local info = state.get_worksheet(bufnr) or { bufnr = bufnr }
  return setmetatable({
    bufnr = bufnr,
    session = info.session_id and state.sessions[info.session_id] or nil,
    connection_id = info.connection_id,
    connection_name = info.connection_name,
  }, Worksheet)
end

function Worksheet:get_text()
  local lines = vim.api.nvim_buf_get_lines(self.bufnr, 0, -1, false)
  return table.concat(lines, "\n")
end

---@param session table ConnectionSession instance
function Worksheet:attach(session)
  self.session = session
  self.connection_id = session.connection_id
  self.connection_name = session.connection_name
  state.set_worksheet(self.bufnr, {
    bufnr = self.bufnr,
    session_id = session.id,
    connection_id = session.connection_id,
    connection_name = session.connection_name,
    dialect = session.dialect or "oracle",
    env = session.env,
    read_only = session.read_only,
    schema = session.schema,
    dirty_txn_count = session.dirty_txn_count,
  })
  return session
end

function Worksheet:detach()
  self.session = nil
  state.remove_worksheet(self.bufnr)
end

local Worksheets = {}
Worksheets.__index = Worksheets

function Worksheets:active_worksheet()
  local bufnr = state.active_bufnr or vim.api.nvim_get_current_buf()
  if state.worksheets[bufnr] then
    return Worksheet.new(bufnr)
  end
  return nil
end

function Worksheets:visible_worksheets()
  local out = {}
  for bufnr, _ in pairs(state.worksheets) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      table.insert(out, Worksheet.new(bufnr))
    end
  end
  return out
end

---@param command_id string
---@param callback fun(worksheet: table)
---@return fun() dispose
function Worksheets:register_command(command_id, callback)
  state.custom_commands[command_id] = callback
  return function()
    if state.custom_commands[command_id] == callback then
      state.custom_commands[command_id] = nil
    end
  end
end

---@param command_id string
---@param bufnr? integer
function Worksheets:invoke_command(command_id, bufnr)
  local cb = state.custom_commands[command_id]
  if not cb then
    return nil, "Unknown worksheet command: " .. tostring(command_id)
  end
  local ws = Worksheet.new(bufnr or vim.api.nvim_get_current_buf())
  state.emit("SuperSqlWillExecuteCommand", { worksheet = ws, commandId = command_id })
  local ok, res = pcall(cb, ws)
  state.emit("SuperSqlDidExecuteCommand", {
    worksheet = ws,
    commandId = command_id,
    result = ok and { data = res, error = nil } or { data = nil, error = tostring(res) },
  })
  if not ok then
    return nil, tostring(res)
  end
  return res, nil
end

M.Worksheet = Worksheet

function M.instance()
  return setmetatable({}, Worksheets)
end

return M
