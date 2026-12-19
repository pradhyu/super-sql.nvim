--- 1:1 Lua mirror of `@oracle/sql-developer-api` (`Connections`, `Connection`, `ConnectionSession`, `ResultSet`).

local rpc = require("super_sql.rpc.client")
local state = require("super_sql.core.state")

local M = {}

local ResultSet = {}
ResultSet.__index = ResultSet

function ResultSet.new(query_obj, initial_page)
  return setmetatable({
    _query = query_obj,
    _cursor_id = initial_page.cursorId,
    _metadata = initial_page.metadata or {},
    _rows = initial_page.items or {},
    _has_more = initial_page.hasMore == true,
    _offset = initial_page.offset or 0,
    _limit = initial_page.limit or 100,
  }, ResultSet)
end

function ResultSet:query()
  return self._query
end

function ResultSet:rows()
  return self._rows
end

function ResultSet:metadata()
  return self._metadata
end

function ResultSet:has_next()
  return self._has_more and self._cursor_id ~= nil
end

---@param cb? fun(err: table|nil, next_rows: table[]|nil)
---@param page_size? integer
function ResultSet:next(cb, page_size)
  if not self:has_next() then
    if cb then cb(nil, nil) end
    return nil
  end
  local params = { cursorId = self._cursor_id, pageSize = page_size or self._limit }
  local function handle(err, page)
    if err or not page then
      if cb then cb(err, nil) end
      return nil, err
    end
    self._has_more = page.hasMore == true
    local items = page.items or {}
    for _, row in ipairs(items) do
      table.insert(self._rows, row)
    end
    if not self._has_more then
      self._cursor_id = nil
    end
    if cb then cb(nil, items) end
    return items, nil
  end
  if cb then
    rpc.request("cursor/next", params, handle)
    return nil
  end
  local page, err = rpc.request_sync("cursor/next", params)
  return handle(err, page)
end

function ResultSet:close()
  if self._cursor_id then
    local cid = self._cursor_id
    self._cursor_id = nil
    self._has_more = false
    rpc.request("cursor/close", { cursorId = cid }, function() end)
  end
end

local ConnectionSession = {}
ConnectionSession.__index = ConnectionSession

function ConnectionSession.new(meta)
  return setmetatable({
    id = meta.sessionId,
    connection_id = meta.connectionId,
    connection_name = meta.connectionName,
    dialect = meta.dialect or "oracle",
    schema = meta.schema or "",
    env = meta.env or "dev",
    read_only = meta.readOnly == true,
    status = meta.status or "connected",
    dirty_txn_count = meta.dirtyTxnCount or 0,
    server_version = meta.serverVersion or "",
    thin_mode = meta.thinMode ~= false,
  }, ConnectionSession)
end

---@param sql string
---@param position? { line: integer, character: integer }
---@param cb? fun(err: table|nil, resp: SuperSqlPrepareResponse|nil)
function ConnectionSession:prepare_sql(sql, position, cb)
  local params = { sql = sql, position = position }
  if cb then
    rpc.request("sql/prepare", params, cb)
    return nil
  end
  return rpc.request_sync("sql/prepare", params)
end

---@param query { sql: string, binds?: SuperSqlBindVariable[], substitutions?: table<string, string> }
---@param opts? { pageSize?: integer, dbmsOutput?: boolean }
---@param cb? fun(err: table|nil, rs: table|nil, raw_stmt: SuperSqlStatementResponse|nil)
function ConnectionSession:execute_query(query, opts, cb)
  opts = opts or {}
  local params = {
    sessionId = self.id,
    sql = query.sql,
    binds = query.binds,
    substitutions = query.substitutions,
    pageSize = opts.pageSize or 100,
    dbmsOutput = opts.dbmsOutput ~= false,
  }
  local function handle(err, res)
    if err or not res then
      if cb then cb(err, nil, nil) end
      return nil, err
    end
    self.dirty_txn_count = res.dirtyTxnCount or self.dirty_txn_count
    if res.error then
      if cb then cb(res.error, nil, res) end
      return nil, res.error, res
    end
    local rs = res.resultSet and ResultSet.new(query, res.resultSet) or nil
    if cb then cb(nil, rs, res) end
    return rs, nil, res
  end
  if cb then
    rpc.request("query/execute", params, handle)
    return nil
  end
  local res, err = rpc.request_sync("query/execute", params, 60000)
  return handle(err, res)
end

---@param script { sql: string, binds?: SuperSqlBindVariable[], substitutions?: table<string, string> }
---@param opts? { responseFormat?: "json"|"text"|"binary", pageSize?: integer, engine?: "auto"|"oracledb"|"sqlcl" }
---@param cb? fun(err: table|nil, resp: SuperSqlScriptResponse|string|nil)
function ConnectionSession:execute(script, opts, cb)
  opts = opts or {}
  local method = (opts.engine == "sqlcl") and "sqlcl/execute" or "script/execute"
  local params = {
    sessionId = self.id,
    connectionId = self.connection_id,
    sql = script.sql,
    binds = script.binds,
    substitutions = script.substitutions,
    pageSize = opts.pageSize or 100,
  }
  local function handle(err, res)
    if err or not res then
      if cb then cb(err, nil) end
      return nil, err
    end
    if res.dirtyTxnCount ~= nil then
      self.dirty_txn_count = res.dirtyTxnCount
    end
    if opts.responseFormat == "text" and type(res) == "table" and res.items then
      local lines = {}
      for _, item in ipairs(res.items) do
        if item.formattedOutput then
          table.insert(lines, item.formattedOutput)
        end
        for _, line in ipairs(item.response or {}) do
          table.insert(lines, line)
        end
        if item.error then
          table.insert(lines, item.error.errorCode .. ": " .. item.error.message)
        end
      end
      local out = table.concat(lines, "\n")
      if cb then cb(nil, out) end
      return out, nil
    end
    if cb then cb(nil, res) end
    return res, nil
  end
  if cb then
    rpc.request(method, params, handle)
    return nil
  end
  local res, err = rpc.request_sync(method, params, 120000)
  return handle(err, res)
end

function ConnectionSession:commit(cb)
  local function handle(err, res)
    if not err then
      self.dirty_txn_count = 0
    end
    if cb then cb(err, res) end
    return res, err
  end
  if cb then
    rpc.request("session/commit", { sessionId = self.id }, handle)
    return nil
  end
  local res, err = rpc.request_sync("session/commit", { sessionId = self.id })
  return handle(err, res)
end

function ConnectionSession:rollback(cb)
  local function handle(err, res)
    if not err then
      self.dirty_txn_count = 0
    end
    if cb then cb(err, res) end
    return res, err
  end
  if cb then
    rpc.request("session/rollback", { sessionId = self.id }, handle)
    return nil
  end
  local res, err = rpc.request_sync("session/rollback", { sessionId = self.id })
  return handle(err, res)
end

function ConnectionSession:cancel(cb)
  rpc.request("query/cancel", { sessionId = self.id }, cb or function() end)
end

local Connection = {}
Connection.__index = Connection

function Connection.new(def)
  return setmetatable({
    id = def.id,
    name = def.name,
    def = def,
    is_connected = def.isConnected == true,
    session = def.sessionId and state.sessions[def.sessionId] or nil,
  }, Connection)
end

---@param opts? { password?: string, savePassword?: boolean, readOnly?: boolean }
---@param cb? fun(err: table|nil, session: table|nil)
function Connection:connect(opts, cb)
  opts = opts or {}
  local params = {
    connectionId = self.id,
    password = opts.password,
    savePassword = opts.savePassword == true,
    readOnly = opts.readOnly,
  }
  local function handle(err, meta)
    if err or not meta then
      if cb then cb(err, nil) end
      return nil, err
    end
    local sess = ConnectionSession.new(meta)
    state.sessions[sess.id] = sess
    self.session = sess
    self.is_connected = true
    require("super_sql.core.cache").prewarm_session(sess)
    state.emit("SuperSqlConnectionStatus", { connection = self, status = "opened" })
    if cb then cb(nil, sess) end
    return sess, nil
  end
  if cb then
    rpc.request("session/connect", params, handle)
    return nil
  end
  local meta, err = rpc.request_sync("session/connect", params, 30000)
  return handle(err, meta)
end

function Connection:disconnect(cb)
  if not self.session then
    if cb then cb(nil, false) end
    return false
  end
  local sid = self.session.id
  local function handle(err, res)
    if not err then
      state.sessions[sid] = nil
      self.session.status = "disconnected"
      self.session = nil
      self.is_connected = false
      state.emit("SuperSqlConnectionStatus", { connection = self, status = "closed" })
    end
    if cb then cb(err, res and res.disconnected == true) end
    return res and res.disconnected == true, err
  end
  if cb then
    rpc.request("session/disconnect", { sessionId = sid }, handle)
    return nil
  end
  local res, err = rpc.request_sync("session/disconnect", { sessionId = sid })
  return handle(err, res)
end

function Connection:reconnect(opts, cb)
  if not self.session then
    return self:connect(opts, cb)
  end
  opts = opts or {}
  local sid = self.session.id
  local function handle(err, meta)
    if err or not meta then
      if cb then cb(err, nil) end
      return nil, err
    end
    state.sessions[sid] = nil
    local sess = ConnectionSession.new(meta)
    state.sessions[sess.id] = sess
    self.session = sess
    self.is_connected = true
    state.emit("SuperSqlConnectionStatus", { connection = self, status = "reconnected" })
    if cb then cb(nil, sess) end
    return sess, nil
  end
  if cb then
    rpc.request("session/reconnect", { sessionId = sid, password = opts.password }, handle)
    return nil
  end
  local meta, err = rpc.request_sync("session/reconnect", { sessionId = sid, password = opts.password }, 30000)
  return handle(err, meta)
end

--- Connections collection interface (`api.connections()`).
local Connections = {}
Connections.__index = Connections

function Connections:list()
  local raw, err = rpc.request_sync("connections/list", {})
  if err or type(raw) ~= "table" then
    return {}
  end
  local out = {}
  for _, def in ipairs(raw) do
    table.insert(out, Connection.new(def))
  end
  return out
end

function Connections:upsert(conn_def, password)
  local saved, err = rpc.request_sync("connections/upsert", { connection = conn_def, password = password })
  if err or not saved then
    return nil, err
  end
  local conn = Connection.new(saved)
  state.emit("SuperSqlConnectionStatus", { connection = conn, status = "updated" })
  return conn, nil
end

function Connections:delete(conn_id)
  local res, err = rpc.request_sync("connections/delete", { id = conn_id })
  if err then
    return false, err
  end
  state.emit("SuperSqlConnectionStatus", { connection = { id = conn_id }, status = "removed" })
  return res and res.deleted == true, nil
end

M.ResultSet = ResultSet
M.ConnectionSession = ConnectionSession
M.Connection = Connection

function M.instance()
  return setmetatable({}, Connections)
end

return M
