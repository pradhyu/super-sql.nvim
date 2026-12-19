--- Ultra-fast Lua L1 cache with stale-while-revalidate & in-flight RPC coalescing.
--- Eliminates UI-thread stalls when opening Snacks/Telescope pickers or triggering IntelliSense.

local config = require("super_sql.config")
local rpc = require("super_sql.rpc.client")

local M = {}

local entries = {}   -- key -> { data = any, ts = number }
local inflight = {}  -- key -> fun(err, data)[]

local function now_sec()
  return vim.uv.hrtime() / 1e9
end

local function ttl_sec()
  return (config.get().lsp and config.get().lsp.catalog_cache_ttl_sec) or 300
end

---@param key string
---@return any|nil data, boolean is_stale
function M.get(key)
  local e = entries[key]
  if not e then
    return nil, true
  end
  return e.data, (now_sec() - e.ts) > ttl_sec()
end

---@param key string
---@param data any
function M.set(key, data)
  entries[key] = { data = data, ts = now_sec() }
  return data
end

---@param prefix? string
function M.invalidate(prefix)
  if not prefix then
    entries = {}
    return
  end
  for k, _ in pairs(entries) do
    if vim.startswith(k, prefix) then
      entries[k] = nil
    end
  end
end

--- Non-blocking stale-while-revalidate RPC fetch with request coalescing.
--- If fresh in L1 cache: invokes `cb(nil, data)` immediately (0ms).
--- If stale in L1 cache: invokes `cb(nil, stale_data)` immediately AND refreshes in background.
--- If missing: coalesces concurrent callers into a single async `rpc.request`.
---@param key string
---@param method string
---@param params table
---@param cb fun(err: table|nil, data: any)
function M.fetch(key, method, params, cb)
  local cached, stale = M.get(key)
  if cached ~= nil then
    cb(nil, cached)
    if stale and not inflight[key] then
      inflight[key] = {}
      rpc.request(method, params, function(err, res)
        inflight[key] = nil
        if not err and res ~= nil then
          M.set(key, res)
        end
      end)
    end
    return
  end

  if inflight[key] then
    table.insert(inflight[key], cb)
    return
  end

  inflight[key] = { cb }
  rpc.request(method, params, function(err, res)
    local waiters = inflight[key] or {}
    inflight[key] = nil
    if not err and res ~= nil then
      M.set(key, res)
    end
    for _, fn in ipairs(waiters) do
      fn(err, res)
    end
  end)
end

--- Pre-warm tables and FK graph asynchronously right after connecting to Oracle.
---@param sess table ConnectionSession
function M.prewarm_session(sess)
  if not sess or not sess.id then
    return
  end
  local base = sess.connection_id or sess.id
  local schema = sess.schema or ""
  M.fetch(base .. ":tables:" .. schema, "catalog/tables", { sessionId = sess.id, schema = schema, includeViews = true }, function() end)
  M.fetch(base .. ":fks:" .. schema, "catalog/foreign_keys", { sessionId = sess.id, schema = schema }, function() end)
end

return M
