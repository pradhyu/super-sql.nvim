--- Native zero-lag async `blink.cmp` completion provider for Oracle SQL & PL/SQL.
--- Never blocks the Neovim main thread: reads from Lua L1 cache (`core/cache.lua`)
--- and respects `lsp.intellisense_mode` ("hybrid" | "on_demand" | "auto").

local config = require("super_sql.config")
local cache = require("super_sql.core.cache")
local rpc = require("super_sql.rpc.client")
local state = require("super_sql.core.state")

local Source = {}
Source.__index = Source

function Source.new()
  return setmetatable({}, Source)
end

function Source:enabled()
  local ft = vim.bo.filetype
  if ft ~= "sql" and ft ~= "plsql" and ft ~= "supersql" then
    return false
  end
  local ws = state.get_worksheet(vim.api.nvim_get_current_buf())
  return ws ~= nil and ws.session_id ~= nil and state.sessions[ws.session_id] ~= nil
end

function Source:get_trigger_characters()
  return { ".", ":", " " }
end

---@param ctx table blink.cmp context
---@param callback fun(res: { items: table[], is_incomplete_forward?: boolean, is_incomplete_backward?: boolean })
function Source:get_completions(ctx, callback)
  local lsp_cfg = config.get().lsp
  local mode = (lsp_cfg and lsp_cfg.intellisense_mode) or "hybrid"
  local is_manual = ctx.trigger and ctx.trigger.kind == "manual"
  if mode == "on_demand" and not is_manual then
    callback({ items = {} })
    return
  end

  local bufnr = ctx.bufnr or vim.api.nvim_get_current_buf()
  local ws = state.get_worksheet(bufnr)
  local sess = ws and ws.session_id and state.sessions[ws.session_id]
  if not sess then
    callback({ items = {} })
    return
  end

  local line = ctx.line or vim.api.nvim_get_current_line()
  local col = (ctx.cursor and ctx.cursor[2]) or vim.api.nvim_win_get_cursor(0)[2]
  local prefix = line:sub(1, col)
  local base_key = sess.connection_id or sess.id

  -- 1. Qualifier dot completion (`e.` or `order_pkg.`)
  local qual = prefix:match("([A-Za-z_][A-Za-z0-9_$#]*)%.[A-Za-z0-9_$#]*$")
  if qual then
    local buf_text = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
    local row = ((ctx.cursor and ctx.cursor[1]) or vim.api.nvim_win_get_cursor(0)[1]) - 1
    rpc.request("sql/prepare", { sql = buf_text, position = { line = row, character = col } }, function(_, prep)
      local qual_u = qual:upper()
      local target_table, target_schema
      for _, ref in ipairs((prep and prep.tables) or {}) do
        if (ref.alias and ref.alias:upper() == qual_u) or (ref.table and ref.table:upper() == qual_u) then
          target_table = ref.table
          target_schema = ref.schema or sess.schema
          break
        end
      end
      if target_table then
        local ckey = base_key .. ":cols:" .. target_schema .. ":" .. target_table
        cache.fetch(ckey, "catalog/columns", { sessionId = sess.id, schema = target_schema, table = target_table }, function(_, cols)
          local items = {}
          for _, c in ipairs(cols or {}) do
            local tag = (c.isPk and "[PK] " or "") .. (c.fkTable and ("[FK->" .. c.fkTable .. "] ") or "")
            table.insert(items, {
              label = c.name:lower(),
              kind = 5, -- Field
              detail = tag .. (c.displayType or c.dataType or ""),
              documentation = c.comments or "",
            })
          end
          callback({ items = items })
        end)
      else
        local pkey = base_key .. ":pkg:" .. (sess.schema or "") .. ":" .. qual_u
        cache.fetch(pkey, "catalog/package_members", { sessionId = sess.id, packageName = qual_u }, function(_, members)
          local items = {}
          for _, m in ipairs(members or {}) do
            table.insert(items, {
              label = m.name:lower(),
              kind = 3, -- Function
              detail = m.signature or "",
            })
          end
          callback({ items = items })
        end)
      end
    end)
    return
  end

  -- 2. FK-aware JOIN suggestion after `JOIN `
  if lsp_cfg.fk_join_suggestions and prefix:match("[Jj][Oo][Ii][Nn]%s+[A-Za-z0-9_$#]*$") then
    local buf_text = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
    local row = ((ctx.cursor and ctx.cursor[1]) or vim.api.nvim_win_get_cursor(0)[1]) - 1
    rpc.request("sql/prepare", { sql = buf_text, position = { line = row, character = col } }, function(_, prep)
      local fkey = base_key .. ":fks:" .. (sess.schema or "")
      cache.fetch(fkey, "catalog/foreign_keys", { sessionId = sess.id, schema = sess.schema }, function(_, fks)
        local items = {}
        for _, ref in ipairs((prep and prep.tables) or {}) do
          local ref_alias = ref.alias or ref.table:lower()
          for _, fk in ipairs(fks or {}) do
            if fk.table == ref.table then
              local a = fk.refTable:sub(1, 1):lower()
              table.insert(items, {
                label = fk.refTable:lower() .. " (FK)",
                insertText = string.format("%s %s ON %s.%s = %s.%s", fk.refTable:lower(), a, a, fk.refColumn:lower(), ref_alias, fk.column:lower()),
                kind = 18, -- Reference
                detail = fk.column .. " -> " .. fk.refTable .. "." .. fk.refColumn,
              })
            end
          end
        end
        callback({ items = items })
      end)
    end)
    return
  end

  -- 3. Table suggestions after FROM/JOIN/INTO/UPDATE or manual trigger
  local after_tbl = prefix:match("[Ff][Rr][Oo][Mm]%s+[A-Za-z0-9_$#]*$")
    or prefix:match("[Jj][Oo][Ii][Nn]%s+[A-Za-z0-9_$#]*$")
    or prefix:match("[Ii][Nn][Tt][Oo]%s+[A-Za-z0-9_$#]*$")
    or prefix:match("[Uu][Pp][Dd][Aa][Tt][Ee]%s+[A-Za-z0-9_$#]*$")

  if mode == "hybrid" and not is_manual and not after_tbl then
    callback({ items = {} })
    return
  end

  local tkey = base_key .. ":tables:" .. (sess.schema or "")
  cache.fetch(tkey, "catalog/tables", { sessionId = sess.id, schema = sess.schema, includeViews = true }, function(_, tables)
    local items = {}
    for _, t in ipairs(tables or {}) do
      table.insert(items, {
        label = t.name:lower(),
        kind = t.type == "VIEW" and 8 or 7,
        detail = t.type .. (t.numRows and (" (" .. tostring(t.numRows) .. " rows)") or ""),
        documentation = t.comments or "",
      })
    end
    callback({ items = items })
  end)
end

return Source
