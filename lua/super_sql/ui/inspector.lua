--- SQL Developer-Style Tabbed Table Browser (`Columns | Data | Foreign Keys | DDL | ERD`).
--- Opened from the Navigation Sidebar via `b`, double-click, or right-click -> Browse Table.

local config = require("super_sql.config")
local cache = require("super_sql.core.cache")
local rpc = require("super_sql.rpc.client")
local highlights = require("super_sql.ui.highlights")

local M = {}

local TABS = {
  { id = "columns", label = "[1] Columns" },
  { id = "data", label = "[2] Data (Grid)" },
  { id = "fks", label = "[3] Constraints & FKs" },
  { id = "ddl", label = "[4] DDL" },
  { id = "erd", label = "[5] ERD" },
}

---@param sess table ConnectionSession
---@param schema string
---@param table_name string
---@param obj_type? string "TABLE"|"VIEW"
---@param initial_tab? string
function M.open_table(sess, schema, table_name, obj_type, initial_tab)
  highlights.setup()
  obj_type = obj_type or "TABLE"
  local active_tab = initial_tab or "columns"
  local base_key = sess.connection_id or sess.id

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].filetype = "markdown"

  local width = math.min(math.floor(vim.o.columns * 0.84), 116)
  local height = math.min(math.floor(vim.o.lines * 0.78), 38)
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

  local function set_content(lines, ft)
    if not vim.api.nvim_buf_is_valid(buf) then return end
    vim.bo[buf].filetype = ft or "markdown"
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false

    local tabs_bar = {}
    for _, t in ipairs(TABS) do
      if t.id == active_tab then
        table.insert(tabs_bar, "%#SuperSqlNavTitle# " .. t.label .. " %*")
      else
        table.insert(tabs_bar, "%#SuperSqlNavHint# " .. t.label .. " %*")
      end
    end
    if vim.api.nvim_win_is_valid(win) then
      vim.wo[win].winbar = " " .. table.concat(tabs_bar, "│") .. " │ [g]Open Grid [s]SELECT [q]Close"
    end
  end

  local function load_tab(tab_id)
    active_tab = tab_id
    if tab_id == "data" then
      if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_close(win, true)
      end
      require("super_sql").run_sql(string.format("SELECT * FROM %s.%s FETCH FIRST 100 ROWS ONLY", schema, table_name))
      return
    end

    set_content({ string.format("# %s.%s — Loading %s...", schema, table_name, tab_id) }, "markdown")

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
        table.insert(lines, "")
        table.insert(lines, "> Press `2` or `g` to browse rows in the Rainbow/Zebra DataTable Grid, `3` for FKs, `4` for DDL, `5` for ERD.")
        set_content(lines, "markdown")
      end)
    elseif tab_id == "fks" then
      local fkey = base_key .. ":fks:" .. schema
      cache.fetch(fkey, "catalog/foreign_keys", { sessionId = sess.id, schema = schema }, function(_, fks)
        local outgoing, incoming = {}, {}
        for _, fk in ipairs(fks or {}) do
          if fk.table == table_name then table.insert(outgoing, fk) end
          if fk.refTable == table_name then table.insert(incoming, fk) end
        end
        local lines = {
          string.format("# 󰌹 %s.%s — Foreign Key Relationships", schema, table_name),
          "",
          "## Outgoing (References Parent Tables)",
          "| Constraint | Column | References |",
          "| :--- | :--- | :--- |",
        }
        if #outgoing == 0 then
          table.insert(lines, "| *(none)* | — | — |")
        else
          for _, f in ipairs(outgoing) do
            table.insert(lines, string.format("| `%s` | `%s` | `%s.%s` |", f.constraint or "", f.column, f.refTable, f.refColumn))
          end
        end
        table.insert(lines, "")
        table.insert(lines, "## Incoming (Referenced By Child Tables)")
        table.insert(lines, "| Child Table | Child Column | Constraint |")
        table.insert(lines, "| :--- | :--- | :--- |")
        if #incoming == 0 then
          table.insert(lines, "| *(none)* | — | — |")
        else
          for _, f in ipairs(incoming) do
            table.insert(lines, string.format("| `%s` | `%s` | `%s` |", f.table, f.column, f.constraint or ""))
          end
        end
        set_content(lines, "markdown")
      end)
    elseif tab_id == "ddl" then
      rpc.request("catalog/ddl", { sessionId = sess.id, schema = schema, objectType = obj_type, objectName = table_name }, function(err, res)
        if err or not res or not res.ddl or res.ddl == "" then
          -- Fallback synthetic CREATE TABLE preview from columns if DDL unavailable (e.g. demo sandbox)
          local ckey = base_key .. ":cols:" .. schema .. ":" .. table_name
          cache.fetch(ckey, "catalog/columns", { sessionId = sess.id, schema = schema, table = table_name }, function(_, cols)
            local lines = { string.format("CREATE TABLE %s.%s (", schema, table_name) }
            for i, c in ipairs(cols or {}) do
              local comma = i < #(cols or {}) and "," or ""
              local nn = c.nullable and "" or " NOT NULL"
              local pk = c.isPk and " PRIMARY KEY" or ""
              table.insert(lines, string.format("    %-20s %s%s%s%s", c.name, c.displayType or c.dataType or "", nn, pk, comma))
            end
            table.insert(lines, ");")
            set_content(lines, "sql")
          end)
          return
        end
        set_content(vim.split(res.ddl, "\n", { plain = true }), "sql")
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
  map("3", function() load_tab("fks") end)
  map("4", function() load_tab("ddl") end)
  map("5", function() load_tab("erd") end)
  map("g", function() load_tab("data") end)

  map("<Tab>", function()
    for i, t in ipairs(TABS) do
      if t.id == active_tab then
        local next_t = TABS[(i % #TABS) + 1]
        load_tab(next_t.id == "data" and TABS[((i + 1) % #TABS) + 1].id or next_t.id)
        return
      end
    end
  end)

  map("s", function()
    local ckey = base_key .. ":cols:" .. schema .. ":" .. table_name
    cache.fetch(ckey, "catalog/columns", { sessionId = sess.id, schema = schema, table = table_name }, function(_, cols)
      close()
      local names = vim.tbl_map(function(c) return "    " .. c.name:lower() end, cols or {})
      local sql = "SELECT\n" .. table.concat(names, ",\n") .. "\nFROM " .. schema:lower() .. "." .. table_name:lower() .. "\nFETCH FIRST 50 ROWS ONLY;"
      local row = vim.api.nvim_win_get_cursor(0)[1]
      vim.api.nvim_buf_set_lines(0, row, row, false, vim.split(sql, "\n", { plain = true }))
    end)
  end)

  load_tab(active_tab)
  return buf, win
end

return M
