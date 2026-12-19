--- Oracle SQL Developer-Style Tabbed Table Browser:
---   [1] Columns  │  [2] Data (inline SELECT *)  │  [3] Constraints & Indexes  │  [4] SQL (DDL)  │  [5] ERD
--- Switch tabs via `1`–`5`, `<Tab>`/`<S-Tab>`, or Left-Clicking any tab directly with your mouse!

local config = require("super_sql.config")
local cache = require("super_sql.core.cache")
local rpc = require("super_sql.rpc.client")
local conn_api = require("super_sql.api.connections")
local grid = require("super_sql.ui.grid")
local highlights = require("super_sql.ui.highlights")

local M = {}

local TABS = {
  { id = "columns",     key = "1", label = " [1] Columns " },
  { id = "data",        key = "2", label = " [2] Data " },
  { id = "constraints", key = "3", label = " [3] Constraints " },
  { id = "ddl",         key = "4", label = " [4] SQL (DDL) " },
  { id = "erd",         key = "5", label = " [5] ERD " },
}

local tab_ns = vim.api.nvim_create_namespace("super_sql_inspector_tabs")

---@param sess table ConnectionSession
---@param schema string
---@param table_name string
---@param obj_type? string "TABLE"|"VIEW"
---@param initial_tab? string
function M.open_table(sess, schema, table_name, obj_type, initial_tab)
  highlights.setup()
  obj_type = obj_type or "TABLE"
  local active_tab = initial_tab or "columns"
  if active_tab == "fks" then active_tab = "constraints" end
  local base_key = sess.connection_id or sess.id

  local state_tab = {
    border_style = (config.get().ui and config.get().ui.grid and config.get().ui.grid.border_style) or "unicode",
    last_rs = nil,
    last_ddl = nil,
    tab_spans = {}, -- { id, b_start, b_end } on line 1 for mouse click!
  }

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].filetype = "markdown"

  local width = math.min(math.floor(vim.o.columns * 0.88), 124)
  local height = math.min(math.floor(vim.o.lines * 0.82), 42)
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor((vim.o.lines - height) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    border = config.get().ui.border or "rounded",
    title = string.format(" 󰓫 %s.%s (%s) ", schema, table_name, obj_type),
    title_pos = "center",
  })
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false
  vim.wo[win].winhighlight = "Normal:Normal,NormalNC:Normal"

  local function build_tab_strip()
    local parts = {}
    local spans = {}
    local byte_pos = 0
    for i, t in ipairs(TABS) do
      if i > 1 then
        table.insert(parts, "│")
        byte_pos = byte_pos + #"│"
      end
      local s_start = byte_pos
      local s_end = byte_pos + #t.label
      table.insert(spans, { id = t.id, b_start = s_start, b_end = s_end, active = (t.id == active_tab) })
      table.insert(parts, t.label)
      byte_pos = s_end
    end
    state_tab.tab_spans = spans
    return table.concat(parts), string.rep("─", math.max(60, width - 2))
  end

  local function set_content(body_lines, ft, footer_hint)
    if not vim.api.nvim_buf_is_valid(buf) then return end
    local tab_line, rule_line = build_tab_strip()
    local all = { tab_line, rule_line }
    for _, l in ipairs(body_lines) do
      table.insert(all, l)
    end

    vim.bo[buf].filetype = ft or "markdown"
    if vim.api.nvim_win_is_valid(win) then
      vim.wo[win].wrap = false
    end
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, all)
    vim.bo[buf].modifiable = false

    vim.api.nvim_buf_clear_namespace(buf, tab_ns, 0, -1)
    for _, sp in ipairs(state_tab.tab_spans) do
      pcall(vim.api.nvim_buf_set_extmark, buf, tab_ns, 0, sp.b_start, {
        end_col = sp.b_end,
        hl_group = sp.active and "SuperSqlNavTitle" or "SuperSqlNavHint",
        priority = 200,
      })
    end
    pcall(vim.api.nvim_buf_set_extmark, buf, tab_ns, 1, 0, {
      end_col = #rule_line,
      hl_group = "SuperSqlNavRule",
      priority = 150,
    })

    if vim.api.nvim_win_is_valid(win) then
      local hint = footer_hint or "[1-5/Click]Tab  [G]Pop-out Data Grid  [y]Yank SQL  [e]Open SQL in Worksheet  [q]Close"
      vim.wo[win].winbar = " %#SuperSqlNavHint#" .. hint .. "%*"
    end
  end

  local function render_inline_data(rs, elapsed_ms)
    state_tab.last_rs = rs
    local table_lines = grid.format_table(rs, { elapsed_ms = elapsed_ms }, { border_style = state_tab.border_style })
    local header = {
      string.format("-- SELECT * FROM %s.%s FETCH FIRST 100 ROWS ONLY  (%dms, %d rows)  │  [gA]ASCII/UI  [G]Full Interactive Grid",
        schema, table_name, elapsed_ms or 0, #(rs and rs:rows() or {})),
      "",
    }
    local body = vim.list_extend(header, table_lines)
    set_content(body, "text", "[1-5/Click]Tab  [gA]ASCII/UI  [G]Open Full Rainbow/Filter/Sort Grid  [q]Close")
  end

  local function load_tab(tab_id)
    active_tab = tab_id
    set_content({ string.format("Loading %s for %s.%s ...", tab_id, schema, table_name) }, "markdown")

    if tab_id == "columns" then
      local ckey = base_key .. ":cols:" .. schema .. ":" .. table_name
      cache.fetch(ckey, "catalog/columns", { sessionId = sess.id, schema = schema, table = table_name }, function(err, cols)
        if err then
          set_content({ "Error loading columns: " .. (err.message or "") }, "markdown")
          return
        end
        local lines = {
          string.format("# 󰓫 %s.%s — Columns (%d)", schema, table_name, #(cols or {})),
          "",
          "| # | Column Name | Data Type | Keys | Nullable | Comments |",
          "| ---: | :--- | :--- | :--- | :---: | :--- |",
        }
        for i, c in ipairs(cols or {}) do
          local key_badges = {}
          if c.isPk then table.insert(key_badges, "󰌋 PK") end
          if c.fkTable then table.insert(key_badges, "󰌹 FK→" .. c.fkTable .. "." .. (c.fkColumn or "")) end
          table.insert(lines, string.format(
            "| %d | `%s` | `%s` | %s | %s | %s |",
            c.columnId or i,
            c.name,
            c.displayType or c.dataType or "",
            table.concat(key_badges, ", "),
            c.nullable and "YES" or "**NO**",
            (c.comments or ""):gsub("|", "\\|")
          ))
        end
        set_content(lines, "markdown")
      end)

    elseif tab_id == "data" then
      local sql = string.format("SELECT * FROM %s.%s FETCH FIRST 100 ROWS ONLY", schema, table_name)
      sess:execute_query({ sql = sql }, { pageSize = 100, dbmsOutput = false }, function(err, rs, raw)
        if err or not rs then
          set_content({
            "Failed to fetch table data:",
            "",
            (err and ((err.errorCode or "ORA") .. ": " .. (err.message or ""))) or "No rows returned",
          }, "markdown")
          return
        end
        render_inline_data(rs, raw and raw.elapsedMs or 0)
      end)

    elseif tab_id == "constraints" then
      local cons_key = base_key .. ":cons:" .. schema .. ":" .. table_name
      local idx_key = base_key .. ":idx:" .. schema .. ":" .. table_name
      cache.fetch(cons_key, "catalog/constraints", { sessionId = sess.id, schema = schema, table = table_name }, function(_, cons)
        cache.fetch(idx_key, "catalog/indexes", { sessionId = sess.id, schema = schema, table = table_name }, function(_, idxs)
          local lines = {
            string.format("# 󰌹 %s.%s — Reverse-Engineered Constraints & Indexes", schema, table_name),
            "",
            "## Constraints (" .. tostring(#(cons or {})) .. ")",
            "| Name | Type | Columns | Reference / Check Condition | Status |",
            "| :--- | :--- | :--- | :--- | :---: |",
          }
          if not cons or #cons == 0 then
            table.insert(lines, "| *(none)* | — | — | — | — |")
          else
            for _, c in ipairs(cons) do
              local detail = ""
              if c.refTable and c.refTable ~= "" then
                detail = string.format("→ `%s(%s)`%s", c.refTable, c.refColumns or "", (c.deleteRule and c.deleteRule ~= "NO ACTION") and (" ON DELETE " .. c.deleteRule) or "")
              elseif c.condition and c.condition ~= "" then
                detail = "`" .. tostring(c.condition):gsub("|", "\\|") .. "`"
              end
              table.insert(lines, string.format(
                "| `%s` | **%s** | `%s` | %s | %s |",
                c.name or "",
                c.type or "",
                c.columns or "",
                detail,
                c.status or "ENABLED"
              ))
            end
          end

          table.insert(lines, "")
          table.insert(lines, "## Indexes (" .. tostring(#(idxs or {})) .. ")")
          table.insert(lines, "| Index Name | Uniqueness | Type | Columns | Status |")
          table.insert(lines, "| :--- | :---: | :--- | :--- | :---: |")
          if not idxs or #idxs == 0 then
            table.insert(lines, "| *(none)* | — | — | — | — |")
          else
            for _, ix in ipairs(idxs) do
              table.insert(lines, string.format(
                "| `%s` | %s | %s | `%s` | %s |",
                ix.name or "",
                ix.uniqueness or "",
                ix.type or "NORMAL",
                ix.columns or "",
                ix.status or "VALID"
              ))
            end
          end
          set_content(lines, "markdown")
        end)
      end)

    elseif tab_id == "ddl" then
      rpc.request("catalog/ddl", { sessionId = sess.id, schema = schema, objectType = obj_type, objectName = table_name }, function(err, res)
        if not err and res and res.ddl and res.ddl ~= "" then
          state_tab.last_ddl = res.ddl
          set_content(vim.split(res.ddl, "\n", { plain = true }), "sql", "[1-5/Click]Tab  [y]Yank SQL DDL  [e]Open SQL in Worksheet  [q]Close")
          return
        end
        -- Synthesize full reverse-engineered SQL (CREATE TABLE + PK/FK/CHECK + Comments) from catalog
        local ckey = base_key .. ":cols:" .. schema .. ":" .. table_name
        local cons_key = base_key .. ":cons:" .. schema .. ":" .. table_name
        cache.fetch(ckey, "catalog/columns", { sessionId = sess.id, schema = schema, table = table_name }, function(_, cols)
          cache.fetch(cons_key, "catalog/constraints", { sessionId = sess.id, schema = schema, table = table_name }, function(_, cons)
            local lines = {
              string.format("-- Reverse-engineered SQL DDL for %s.%s", schema, table_name),
              string.format("CREATE TABLE %s.%s (", schema, table_name),
            }
            local body_defs = {}
            for _, c in ipairs(cols or {}) do
              local nn = c.nullable and "" or " NOT NULL"
              table.insert(body_defs, string.format("    %-20s %s%s", c.name, c.displayType or c.dataType or "", nn))
            end
            for _, cn in ipairs(cons or {}) do
              if cn.typeCode == "P" then
                table.insert(body_defs, string.format("    CONSTRAINT %s PRIMARY KEY (%s)", cn.name, cn.columns))
              elseif cn.typeCode == "U" then
                table.insert(body_defs, string.format("    CONSTRAINT %s UNIQUE (%s)", cn.name, cn.columns))
              elseif cn.typeCode == "R" and cn.refTable then
                local del = (cn.deleteRule and cn.deleteRule ~= "NO ACTION") and (" ON DELETE " .. cn.deleteRule) or ""
                table.insert(body_defs, string.format("    CONSTRAINT %s FOREIGN KEY (%s) REFERENCES %s.%s (%s)%s", cn.name, cn.columns, schema, cn.refTable, cn.refColumns or cn.columns, del))
              elseif cn.typeCode == "C" and cn.condition and cn.condition ~= "" and not cn.condition:find("IS NOT NULL") then
                table.insert(body_defs, string.format("    CONSTRAINT %s CHECK (%s)", cn.name, cn.condition))
              end
            end
            for i, d in ipairs(body_defs) do
              table.insert(lines, d .. (i < #body_defs and "," or ""))
            end
            table.insert(lines, ");")
            for _, c in ipairs(cols or {}) do
              if c.comments and c.comments ~= "" then
                table.insert(lines, string.format("COMMENT ON COLUMN %s.%s.%s IS '%s';", schema, table_name, c.name, c.comments:gsub("'", "''")))
              end
            end
            state_tab.last_ddl = table.concat(lines, "\n")
            set_content(lines, "sql", "[1-5/Click]Tab  [y]Yank SQL DDL  [e]Open SQL in Worksheet  [q]Close")
          end)
        end)
      end)

    elseif tab_id == "erd" then
      rpc.request("catalog/erd", { sessionId = sess.id, schema = schema, table = table_name }, function(err, res)
        if err or not res then
          set_content({ "Failed to generate ERD: " .. (err and err.message or "") }, "markdown")
          return
        end
        local lines = { "# 󰙅 ERD — " .. schema .. "." .. table_name, "", "```mermaid" }
        for _, l in ipairs(vim.split(res.mermaid or "", "\n", { plain = true })) do
          table.insert(lines, l)
        end
        table.insert(lines, "```")
        set_content(lines, "markdown")
      end)
    end
  end

  local close = function()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end
  local map = function(lhs, fn)
    vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true })
  end

  map("q", close)
  map("<Esc>", close)
  map("1", function() load_tab("columns") end)
  map("2", function() load_tab("data") end)
  map("3", function() load_tab("constraints") end)
  map("4", function() load_tab("ddl") end)
  map("5", function() load_tab("erd") end)

  map("<Tab>", function()
    for i, t in ipairs(TABS) do
      if t.id == active_tab then
        load_tab(TABS[(i % #TABS) + 1].id)
        return
      end
    end
  end)

  map("<S-Tab>", function()
    for i, t in ipairs(TABS) do
      if t.id == active_tab then
        load_tab(TABS[((i - 2) % #TABS) + 1].id)
        return
      end
    end
  end)

  -- Mouse-clickable tab bar on line 1!
  map("<LeftMouse>", function()
    local m = vim.fn.getmousepos()
    if m.winid == win and m.line == 1 then
      local col0 = math.max(0, m.column - 1)
      for _, sp in ipairs(state_tab.tab_spans) do
        if col0 >= sp.b_start and col0 <= sp.b_end then
          load_tab(sp.id)
          return
        end
      end
    end
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<LeftMouse>", true, false, true), "n", false)
  end)

  -- Pop out inline Data tab into full interactive Rainbow/Filter/Sort DataTable Grid
  map("G", function()
    local rs = state_tab.last_rs
    close()
    if rs then
      grid.show(rs, { title = schema .. "." .. table_name })
    else
      require("super_sql").run_sql(string.format("SELECT * FROM %s.%s FETCH FIRST 100 ROWS ONLY", schema, table_name))
    end
  end)

  -- Toggle ASCII / UI border inside inline Data tab
  map("gA", function()
    if active_tab == "data" and state_tab.last_rs then
      state_tab.border_style = state_tab.border_style == "ascii" and "unicode" or "ascii"
      render_inline_data(state_tab.last_rs, 0)
    end
  end)

  -- Yank SQL DDL
  map("y", function()
    if state_tab.last_ddl then
      vim.fn.setreg("+", state_tab.last_ddl)
      vim.notify("Yanked reverse-engineered SQL DDL for " .. schema .. "." .. table_name .. " to clipboard (+)", vim.log.levels.INFO)
    end
  end)

  -- Open SQL DDL into a new SQL worksheet buffer
  map("e", function()
    if not state_tab.last_ddl then
      load_tab("ddl")
      return
    end
    local ddl = state_tab.last_ddl
    close()
    vim.cmd("enew")
    vim.bo.filetype = "sql"
    vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.split(ddl, "\n", { plain = true }))
    require("super_sql.ui.gutter").attach(vim.api.nvim_get_current_buf())
  end)

  load_tab(active_tab)
  return buf, win
end

return M
