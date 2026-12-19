--- On-Demand & Hybrid Schema-Aware IntelliSense (omnifunc, blink.cmp/nvim-cmp source, FK joins).

local config = require("super_sql.config")
local rpc = require("super_sql.rpc.client")
local state = require("super_sql.core.state")

local M = {}

local KEYWORDS = {
  "SELECT", "FROM", "WHERE", "JOIN", "INNER JOIN", "LEFT JOIN", "RIGHT JOIN",
  "FULL OUTER JOIN", "CROSS JOIN", "ON", "USING", "GROUP BY", "HAVING",
  "ORDER BY", "FETCH FIRST", "ROWS ONLY", "OFFSET", "WITH", "UNION", "UNION ALL",
  "INTERSECT", "MINUS", "INSERT INTO", "VALUES", "UPDATE", "SET", "DELETE FROM",
  "MERGE INTO", "WHEN MATCHED THEN", "WHEN NOT MATCHED THEN", "COMMIT", "ROLLBACK",
  "CREATE OR REPLACE", "BEGIN", "DECLARE", "END", "EXCEPTION", "DBMS_OUTPUT.PUT_LINE",
  "NVL", "COALESCE", "CASE WHEN", "SYSDATE", "SYSTIMESTAMP", "DUAL", "ROWNUM", "ROWID",
}

---@param bufnr integer
---@return table|nil session
local function active_session(bufnr)
  local ws = state.get_worksheet(bufnr)
  if ws and ws.session_id and state.sessions[ws.session_id] then
    return state.sessions[ws.session_id]
  end
  return nil
end

--- Compute context-aware completion candidates at cursor (used by omnifunc, blink.cmp, nvim-cmp).
---@param bufnr integer
---@param line string
---@param col integer 0-based cursor col
---@param explicit? boolean true when explicitly invoked via <C-Space> / <C-x><C-o>
---@return table[] items { word, abbr?, menu?, info?, kind? }
function M.complete(bufnr, line, col, explicit)
  local lsp_cfg = config.get().lsp
  local mode = lsp_cfg.intellisense_mode or "hybrid"
  local prefix_line = line:sub(1, col)

  -- In "on_demand" mode, never auto-trigger unless explicitly requested
  if mode == "on_demand" and not explicit then
    return {}
  end

  local sess = active_session(bufnr)
  if not sess then
    return {}
  end

  -- Case 1: qualifier.<prefix> -> alias columns or package members or schema tables
  local qual, partial = prefix_line:match("([A-Za-z_][A-Za-z0-9_$#]*)%.([A-Za-z0-9_$#]*)$")
  if qual then
    local buf_text = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
    local row = vim.api.nvim_win_get_cursor(0)[1] - 1
    local prep = rpc.request_sync("sql/prepare", { sql = buf_text, position = { line = row, character = col } }, 3000)
    local target_table, target_schema
    local qual_u = qual:upper()
    if prep and prep.tables then
      for _, ref in ipairs(prep.tables) do
        if (ref.alias and ref.alias:upper() == qual_u) or (ref.table and ref.table:upper() == qual_u) then
          target_table = ref.table
          target_schema = ref.schema or sess.schema
          break
        end
      end
    end
    local items = {}
    local p_low = partial:lower()
    if target_table then
      local cols = rpc.request_sync("catalog/columns", {
        sessionId = sess.id,
        schema = target_schema,
        table = target_table,
      }, 4000) or {}
      for _, c in ipairs(cols) do
        if p_low == "" or c.name:lower():find(p_low, 1, true) == 1 then
          local tag = (c.isPk and "PK " or "") .. (c.fkTable and ("FK->" .. c.fkTable .. " ") or "")
          table.insert(items, {
            word = c.name:lower(),
            abbr = c.name,
            kind = "Field",
            menu = tag .. (c.displayType or c.dataType or ""),
            info = c.comments or "",
          })
        end
      end
      return items
    end

    -- Fallback: try PL/SQL package members (e.g., ORDER_PKG.)
    local members = rpc.request_sync("catalog/package_members", {
      sessionId = sess.id,
      packageName = qual_u,
    }, 4000) or {}
    for _, m in ipairs(members) do
      if p_low == "" or m.name:lower():find(p_low, 1, true) == 1 then
        table.insert(items, {
          word = m.name:lower(),
          abbr = m.name,
          kind = "Function",
          menu = m.signature or "",
        })
      end
    end
    return items
  end

  -- Case 2: FK-aware JOIN suggestion after `JOIN `
  if lsp_cfg.fk_join_suggestions and prefix_line:match("[Jj][Oo][Ii][Nn]%s+([A-Za-z0-9_$#]*)$") then
    local partial_j = prefix_line:match("[Jj][Oo][Ii][Nn]%s+([A-Za-z0-9_$#]*)$") or ""
    local buf_text = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
    local row = vim.api.nvim_win_get_cursor(0)[1] - 1
    local prep = rpc.request_sync("sql/prepare", { sql = buf_text, position = { line = row, character = col } }, 3000)
    local fks = rpc.request_sync("catalog/foreign_keys", { sessionId = sess.id }, 4000) or {}
    local items = {}
    local p_low = partial_j:lower()
    if prep and prep.tables then
      for _, ref in ipairs(prep.tables) do
        local ref_alias = ref.alias or ref.table:lower()
        for _, fk in ipairs(fks) do
          if fk.table == ref.table and (p_low == "" or fk.refTable:lower():find(p_low, 1, true) == 1) then
            local alias_new = fk.refTable:sub(1, 1):lower()
            table.insert(items, {
              word = string.format("%s %s ON %s.%s = %s.%s", fk.refTable:lower(), alias_new, alias_new, fk.refColumn:lower(), ref_alias, fk.column:lower()),
              abbr = fk.refTable .. " (FK)",
              kind = "Reference",
              menu = fk.column .. " -> " .. fk.refTable .. "." .. fk.refColumn,
            })
          elseif fk.refTable == ref.table and (p_low == "" or fk.table:lower():find(p_low, 1, true) == 1) then
            local alias_new = fk.table:sub(1, 1):lower()
            table.insert(items, {
              word = string.format("%s %s ON %s.%s = %s.%s", fk.table:lower(), alias_new, alias_new, fk.column:lower(), ref_alias, fk.refColumn:lower()),
              abbr = fk.table .. " (child FK)",
              kind = "Reference",
              menu = fk.table .. "." .. fk.column .. " -> " .. fk.refColumn,
            })
          end
        end
      end
    end
    if #items > 0 then
      return items
    end
  end

  -- In "hybrid" mode, stay quiet unless explicit <C-Space> or after FROM/JOIN/INTO/UPDATE or `:`
  local after_table_kw = prefix_line:match("[Ff][Rr][Oo][Mm]%s+[A-Za-z0-9_$#]*$")
    or prefix_line:match("[Jj][Oo][Ii][Nn]%s+[A-Za-z0-9_$#]*$")
    or prefix_line:match("[Ii][Nn][Tt][Oo]%s+[A-Za-z0-9_$#]*$")
    or prefix_line:match("[Uu][Pp][Dd][Aa][Tt][Ee]%s+[A-Za-z0-9_$#]*$")

  if mode == "hybrid" and not explicit and not after_table_kw then
    return {}
  end

  local word = prefix_line:match("([A-Za-z0-9_$#]*)$") or ""
  local w_low = word:lower()
  local items = {}

  if after_table_kw or explicit then
    local tables = rpc.request_sync("catalog/tables", { sessionId = sess.id, includeViews = true }, 4000) or {}
    for _, t in ipairs(tables) do
      if w_low == "" or t.name:lower():find(w_low, 1, true) == 1 then
        table.insert(items, {
          word = t.name:lower(),
          abbr = t.name,
          kind = t.type == "VIEW" and "Interface" or "Class",
          menu = t.type .. (t.numRows and (" (" .. tostring(t.numRows) .. " rows)") or ""),
          info = t.comments or "",
        })
      end
    end
  end

  if explicit or mode == "auto" then
    for _, kw in ipairs(KEYWORDS) do
      if w_low == "" or kw:lower():find(w_low, 1, true) == 1 then
        table.insert(items, { word = kw, kind = "Keyword", menu = "SQL" })
      end
    end
  end

  return items
end

--- Native Neovim omnifunc (`setlocal omnifunc=v:lua.require'super_sql.lsp.intellisense'.omnifunc`).
function M.omnifunc(findstart, base)
  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2]
  if findstart == 1 then
    local start = col
    while start > 0 and line:sub(start, start):match("[A-Za-z0-9_$#]") do
      start = start - 1
    end
    return start
  end
  local items = M.complete(vim.api.nvim_get_current_buf(), line, col, true)
  if base and base ~= "" then
    local b_low = base:lower()
    items = vim.tbl_filter(function(it)
      return (it.abbr or it.word):lower():find(b_low, 1, true) ~= nil
    end, items)
  end
  return items
end

--- Attach omnifunc & optional <C-Space> manual trigger to a worksheet buffer.
function M.attach_buffer(bufnr)
  local cfg = config.get()
  if not cfg.lsp.enabled or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  vim.bo[bufnr].omnifunc = "v:lua.require'super_sql.lsp.intellisense'.omnifunc"
  local trigger = cfg.keymaps and cfg.keymaps.trigger_intellisense
  if trigger and trigger ~= false then
    vim.keymap.set("i", trigger, "<C-x><C-o>", {
      buffer = bufnr,
      silent = true,
      desc = "SuperSql: Trigger Schema IntelliSense",
    })
  end
end

return M
