--- Vivid, 100% Async Schema Explorer Navigation Sidebar with SQL Developer Table Browsing,
--- Full Mouse Support (Left-Click, Double-Click, Right-Click Context Menu) & `?` Cheatsheet.

local config = require("super_sql.config")
local rpc = require("super_sql.rpc.client")
local cache = require("super_sql.core.cache")
local state = require("super_sql.core.state")
local statement = require("super_sql.core.statement")
local virtual_fs = require("super_sql.core.virtual_fs")
local highlights = require("super_sql.ui.highlights")
local inspector = require("super_sql.ui.inspector")

local M = {}

local nav_ns = vim.api.nvim_create_namespace("super_sql_nav_hl")

local drawer = {
  buf = nil,
  win = nil,
  target_win = nil,
  expanded = {},  -- node_id -> true
  children = {},  -- node_id -> items[]
  row_nodes = {}, -- 1-based line -> node
  row_hls = {},   -- 1-based line -> list of { col_start, col_end, hl }
  conns = {},
}

local function focus_target_win()
  if drawer.target_win and vim.api.nvim_win_is_valid(drawer.target_win) then
    vim.api.nvim_set_current_win(drawer.target_win)
  else
    vim.cmd("wincmd p")
  end
end

local function insert_to_target(text)
  focus_target_win()
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local line = vim.api.nvim_get_current_line()
  vim.api.nvim_set_current_line(line:sub(1, col) .. text .. line:sub(col + 1))
  vim.api.nvim_win_set_cursor(0, { row, col + #text })
end

local function insert_lines_to_target(text)
  focus_target_win()
  local row = vim.api.nvim_win_get_cursor(0)[1]
  vim.api.nvim_buf_set_lines(0, row, row, false, vim.split(text, "\n", { plain = true }))
end

local function render()
  if not drawer.buf or not vim.api.nvim_buf_is_valid(drawer.buf) then
    return
  end
  highlights.setup()

  local lines = {}
  drawer.row_nodes = {}
  drawer.row_hls = {}

  local function push(segments, node)
    local text_parts = {}
    local spans = {}
    local byte_pos = 0
    for _, seg in ipairs(segments) do
      local txt, hlg = seg[1], seg[2]
      local s_end = byte_pos + #txt
      if hlg then
        table.insert(spans, { byte_pos, s_end, hlg })
      end
      table.insert(text_parts, txt)
      byte_pos = s_end
    end
    local line = table.concat(text_parts)
    table.insert(lines, line)
    drawer.row_nodes[#lines] = node
    drawer.row_hls[#lines] = spans
  end

  push({ { " 󰆼 SQL Explorer ", "SuperSqlNavTitle" }, { "  [?]Help", "SuperSqlNavHint" } }, nil)
  push({ { " [b]Browse [g]Data [m/RClick]Menu [q]Close", "SuperSqlNavHint" } }, nil)
  push({ { string.rep("─", 42), "SuperSqlNavRule" } }, nil)

  if #drawer.conns == 0 then
    push({ { "  (No connections — press `a` to add)", "SuperSqlNavHint" } }, nil)
  end

  for _, c in ipairs(drawer.conns) do
    local cid = "conn:" .. c.id
    local is_exp = drawer.expanded[cid] == true
    local arrow = is_exp and "▾ " or "▸ "
    local dot = c.isConnected and "● " or "○ "
    local dot_hl = c.isConnected and "SuperSqlNavDotOn" or "SuperSqlNavDotOff"
    local env_l = (c.env or "dev"):lower()
    local env_hl = env_l == "prod" and "SuperSqlNavEnvProd" or (env_l == "staging" and "SuperSqlNavEnvStage" or "SuperSqlNavEnvDev")
    local d_badge = statement.dialect_badge(c.dialect)
    local env_tag = "[" .. d_badge .. ":" .. env_l:upper() .. (c.read_only and "-RO" or "") .. "] "

    push({
      { arrow, "SuperSqlNavHint" },
      { dot, dot_hl },
      { env_tag, env_hl },
      { c.name, "SuperSqlNavConn" },
    }, {
      id = cid,
      kind = "connection",
      conn = c,
      session_id = c.sessionId,
    })

    if is_exp and c.sessionId and state.sessions[c.sessionId] then
      local sess = state.sessions[c.sessionId]
      local categories = {
        { id = "cat:tables:" .. sess.id, label = "󰓫 Tables & Views", kind = "cat_tables", sess = sess },
        { id = "cat:plsql:" .. sess.id, label = "󰊕 PL/SQL & Objects", kind = "cat_plsql", sess = sess },
      }
      for _, cat in ipairs(categories) do
        local cexp = drawer.expanded[cat.id] == true
        push({
          { "  " .. (cexp and "▾ " or "▸ "), "SuperSqlNavHint" },
          { cat.label, "SuperSqlNavCategory" },
        }, cat)

        if cexp then
          local kids = drawer.children[cat.id]
          if not kids then
            push({ { "      (loading...)", "SuperSqlNavHint" } }, nil)
          elseif #kids == 0 then
            push({ { "      (empty)", "SuperSqlNavHint" } }, nil)
          else
            for _, item in ipairs(kids) do
              if cat.kind == "cat_tables" then
                local tid = "tbl:" .. sess.id .. ":" .. item.name
                local texp = drawer.expanded[tid] == true
                local is_view = item.type == "VIEW"
                local icon = is_view and "󰡰 " or "󰓫 "
                local t_hl = is_view and "SuperSqlNavView" or "SuperSqlNavTable"
                local cnt = item.numRows and (" (" .. tostring(item.numRows) .. ")") or ""
                push({
                  { "    " .. (texp and "▾ " or "▸ "), "SuperSqlNavHint" },
                  { icon, t_hl },
                  { item.name, t_hl },
                  { cnt, "SuperSqlNavHint" },
                }, {
                  id = tid,
                  kind = "table",
                  sess = sess,
                  item = item,
                })
                if texp then
                  local cols = drawer.children[tid] or {}
                  for _, col in ipairs(cols) do
                    local badge, b_hl = "  ", "SuperSqlNavHint"
                    if col.isPk then badge, b_hl = "󰌋 ", "SuperSqlNavPk"
                    elseif col.fkTable then badge, b_hl = "󰌹 ", "SuperSqlNavFk" end
                    push({
                      { "      ", nil },
                      { badge, b_hl },
                      { col.name, "SuperSqlNavColumn" },
                      { "  " .. (col.displayType or ""), "SuperSqlNavType" },
                    }, {
                      id = tid .. ":" .. col.name,
                      kind = "column",
                      sess = sess,
                      table = item.name,
                      col = col,
                    })
                  end
                end
              else
                local is_inv = item.status == "INVALID"
                local o_hl = is_inv and "SuperSqlNavInvalid" or "SuperSqlNavPlsql"
                local status_tag = is_inv and " [INVALID]" or ""
                push({
                  { "    󰊕 ", o_hl },
                  { item.name, o_hl },
                  { " (" .. item.type .. ")", "SuperSqlNavHint" },
                  { status_tag, "SuperSqlNavInvalid" },
                }, {
                  id = "obj:" .. sess.id .. ":" .. item.type .. ":" .. item.name,
                  kind = "object",
                  sess = sess,
                  item = item,
                })
              end
            end
          end
        end
      end
    end
  end

  vim.bo[drawer.buf].modifiable = true
  vim.api.nvim_buf_set_lines(drawer.buf, 0, -1, false, lines)
  vim.bo[drawer.buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(drawer.buf, nav_ns, 0, -1)
  for lnum, spans in pairs(drawer.row_hls) do
    for _, sp in ipairs(spans) do
      pcall(vim.api.nvim_buf_set_extmark, drawer.buf, nav_ns, lnum - 1, sp[1], {
        end_col = sp[2],
        hl_group = sp[3],
        priority = 110,
      })
    end
  end
end

function M.refresh()
  rpc.request("connections/list", {}, function(err, list)
    if err then return end
    drawer.conns = list or {}
    -- Auto-expand connected connections on first open for immediate table browsing!
    for _, c in ipairs(drawer.conns) do
      if c.isConnected and drawer.expanded["conn:" .. c.id] == nil then
        drawer.expanded["conn:" .. c.id] = true
        if c.sessionId and state.sessions[c.sessionId] then
          local cat_id = "cat:tables:" .. c.sessionId
          drawer.expanded[cat_id] = true
          local sess = state.sessions[c.sessionId]
          local ckey = (sess.connection_id or sess.id) .. ":tables:" .. (sess.schema or "")
          cache.fetch(ckey, "catalog/tables", { sessionId = sess.id, schema = sess.schema, includeViews = true }, function(_, tables)
            drawer.children[cat_id] = tables or {}
            render()
          end)
        end
      end
    end
    render()
  end)
end

local function node_at_cursor()
  if not drawer.win or not vim.api.nvim_win_is_valid(drawer.win) then return nil end
  local line = vim.api.nvim_win_get_cursor(drawer.win)[1]
  return drawer.row_nodes[line]
end

local function browse_table_node(node, tab_id)
  if not node or node.kind ~= "table" then return end
  focus_target_win()
  inspector.open_table(node.sess, node.item.schema, node.item.name, node.item.type, tab_id or "columns")
end

local function query_table_node(node)
  if not node or node.kind ~= "table" then return end
  focus_target_win()
  local sql = statement.select_sample_sql(node.sess and node.sess.dialect, node.item.schema, node.item.name, 100)
  require("super_sql").run_sql(sql)
end

local function insert_select_for_table(node)
  if not node or node.kind ~= "table" then return end
  local ckey = (node.sess.connection_id or node.sess.id) .. ":cols:" .. node.item.schema .. ":" .. node.item.name
  cache.fetch(ckey, "catalog/columns", { sessionId = node.sess.id, schema = node.item.schema, table = node.item.name }, function(_, cols)
    local names = vim.tbl_map(function(c) return "    " .. c.name:lower() end, cols or {})
    local dialect = node.sess and node.sess.dialect or "oracle"
    local tbl_ref = dialect == "sqlite" and node.item.name:lower() or (node.item.schema:lower() .. "." .. node.item.name:lower())
    local sql = "SELECT\n" .. table.concat(names, ",\n") .. "\nFROM " .. tbl_ref .. "\n" .. statement.limit_clause(dialect, 50) .. ";"
    insert_lines_to_target(sql)
  end)
end

local function expand_or_toggle(node)
  if not node then return end
  if node.kind == "connection" then
    if not node.conn.isConnected then
      local sess = require("super_sql").connect(node.conn.id)
      if sess then
        drawer.expanded[node.id] = true
        M.refresh()
      end
    else
      drawer.expanded[node.id] = not drawer.expanded[node.id]
      render()
    end
  elseif node.kind == "cat_tables" then
    drawer.expanded[node.id] = not drawer.expanded[node.id]
    render()
    if drawer.expanded[node.id] then
      local ckey = (node.sess.connection_id or node.sess.id) .. ":tables:" .. (node.sess.schema or "")
      cache.fetch(ckey, "catalog/tables", { sessionId = node.sess.id, schema = node.sess.schema, includeViews = true }, function(_, tables)
        drawer.children[node.id] = tables or {}
        render()
      end)
    end
  elseif node.kind == "cat_plsql" then
    drawer.expanded[node.id] = not drawer.expanded[node.id]
    render()
    if drawer.expanded[node.id] then
      local ckey = (node.sess.connection_id or node.sess.id) .. ":objects:" .. (node.sess.schema or "")
      cache.fetch(ckey, "catalog/objects", { sessionId = node.sess.id, schema = node.sess.schema }, function(_, objs)
        drawer.children[node.id] = vim.tbl_filter(function(o)
          return o.type ~= "TABLE" and o.type ~= "VIEW" and o.type ~= "INDEX"
        end, objs or {})
        render()
      end)
    end
  elseif node.kind == "table" then
    drawer.expanded[node.id] = not drawer.expanded[node.id]
    render()
    if drawer.expanded[node.id] then
      local ckey = (node.sess.connection_id or node.sess.id) .. ":cols:" .. node.item.schema .. ":" .. node.item.name
      cache.fetch(ckey, "catalog/columns", { sessionId = node.sess.id, schema = node.item.schema, table = node.item.name }, function(_, cols)
        drawer.children[node.id] = cols or {}
        render()
      end)
    end
  elseif node.kind == "column" then
    insert_to_target(node.col.name:lower())
  elseif node.kind == "object" then
    focus_target_win()
    virtual_fs.open(node.sess.id, node.item.schema, node.item.type, node.item.name)
  end
end

--- Context menu triggered by Right-Click (`<RightMouse>`) or `m` key!
local function open_context_menu(node)
  if not node then return end
  local actions = {}
  local title = "Actions"

  if node.kind == "table" then
    title = "󰓫 " .. node.item.schema .. "." .. node.item.name
    actions = {
      { label = "󰓫  Browse Table (Columns / Data / FKs / DDL / ERD)  [b]", fn = function() browse_table_node(node, "columns") end },
      { label = "󰓩  View Data in Rainbow/Zebra DataTable Grid        [g]", fn = function() query_table_node(node) end },
      { label = "󰠵  Multi-Select Columns (Snacks Picker)             [c]", fn = function()
        focus_target_win()
        require("super_sql.ui.picker").pick_columns({ tables = { { schema = node.item.schema, table = node.item.name } } })
      end },
      { label = "󰘦  Insert SELECT Statement into Worksheet           [s]", fn = function() insert_select_for_table(node) end },
      { label = "󰅍  Insert Table Name at Cursor                      [i]", fn = function() insert_to_target(node.item.name:lower()) end },
      { label = "󰌹  View Foreign Keys & Relationships                [3]", fn = function() browse_table_node(node, "fks") end },
      { label = "󰈙  View Table DDL                                   [d]", fn = function() browse_table_node(node, "ddl") end },
      { label = "󰙅  View Mermaid ERD                                 [e]", fn = function() browse_table_node(node, "erd") end },
      { label = "󰒠  Quick Row Count (SELECT COUNT(*))                [#]", fn = function()
        focus_target_win()
        require("super_sql").run_sql(string.format("SELECT COUNT(*) AS row_count FROM %s.%s", node.item.schema, node.item.name))
      end },
    }
  elseif node.kind == "connection" then
    title = "󰆼 " .. node.conn.name
    actions = {
      { label = "󱘖  Connect / Expand                                 [<CR>]", fn = function() expand_or_toggle(node) end },
      { label = "󰈔  New SQL Worksheet for Connection                 [n]", fn = function()
        focus_target_win()
        require("super_sql").new_worksheet(node.conn.id)
      end },
      { label = "󰌷  Attach Current Worksheet to Connection           [A]", fn = function()
        focus_target_win()
        require("super_sql").attach_connection(node.conn.id, vim.api.nvim_get_current_buf())
      end },
      { label = "󰐕  Add New Oracle Connection (Encrypted Vault)      [a]", fn = function()
        require("super_sql.ui.conn_form").add_connection_wizard(function() M.refresh() end)
      end },
      { label = "󰑐  Refresh Catalog Cache                            [R]", fn = function() cache.invalidate(); M.refresh() end },
    }
  elseif node.kind == "column" then
    title = "󰠵 " .. node.table .. "." .. node.col.name
    actions = {
      { label = "󰅍  Insert Column Name                               [i]", fn = function() insert_to_target(node.col.name:lower()) end },
      { label = "󰅍  Insert table.column                              [I]", fn = function() insert_to_target(node.table:lower() .. "." .. node.col.name:lower()) end },
      { label = "󰈲  Insert WHERE col = :bind                         [w]", fn = function()
        insert_to_target(string.format("WHERE %s = :%s", node.col.name:lower(), node.col.name:lower()))
      end },
      { label = "󰆏  Yank Column Name to Clipboard                    [y]", fn = function()
        vim.fn.setreg("+", node.col.name:lower())
        vim.notify("Yanked " .. node.col.name:lower(), vim.log.levels.INFO)
      end },
    }
  elseif node.kind == "object" then
    title = "󰊕 " .. node.item.name .. " (" .. node.item.type .. ")"
    actions = {
      { label = "󰏫  Open Live Source (supersql:// + diagnostics)     [<CR>]", fn = function()
        focus_target_win()
        virtual_fs.open(node.sess.id, node.item.schema, node.item.type, node.item.name)
      end },
      { label = "󰅍  Insert Object Name                               [i]", fn = function() insert_to_target(node.item.name:lower()) end },
      { label = "󰆏  Yank Object Name                                 [y]", fn = function() vim.fn.setreg("+", node.item.name:lower()) end },
    }
  else
    return
  end

  local ok_s, snacks = pcall(require, "snacks")
  if ok_s and snacks and snacks.picker then
    local items = vim.tbl_map(function(a) return { text = a.label, fn = a.fn } end, actions)
    snacks.picker.pick({
      title = title,
      items = items,
      format = "text",
      layout = { preset = "select" },
      confirm = function(p, item)
        p:close()
        if item and item.fn then item.fn() end
      end,
    })
    return
  end

  vim.ui.select(actions, {
    prompt = title .. ":",
    format_item = function(a) return a.label end,
  }, function(choice)
    if choice and choice.fn then choice.fn() end
  end)
end

local function show_cheatsheet()
  local lines = {
    "# 󰆼 Oracle Navigation Explorer — Keyboard & Mouse Cheatsheet",
    "",
    "## Mouse Actions",
    "| Mouse | Action |",
    "| :--- | :--- |",
    "| **Left-Click** | Focus node / expand or collapse Connection, Category, or Table |",
    "| **Double-Click** | **Browse Table** (Columns/Data/FKs/DDL/ERD) · Insert Column · Open PL/SQL |",
    "| **Right-Click** | Open **Context Action Menu** for the clicked Table, Column, or Connection |",
    "",
    "## Keyboard Shortcuts",
    "| Key | Action |",
    "| :--- | :--- |",
    "| `<CR>` / `l` / `h` | Expand / Collapse node (or open PL/SQL / insert column) |",
    "| **`b`** | **Browse Table** (SQL Developer tabs: `[1]Cols [2]Data [3]FKs [4]DDL [5]ERD`) |",
    "| **`g`** | Query table rows straight into **Rainbow/Zebra DataTable Grid** |",
    "| **`m`** | Open **Context Action Menu** (keyboard equivalent of Right-Click) |",
    "| **`c`** | Open Multi-Select **Column Picker** for highlighted table |",
    "| **`s`** | Generate & insert `SELECT <all cols> FROM table` into worksheet |",
    "| **`i`** / **`I`** | Insert identifier (`name`) / qualified (`table.column`) into worksheet |",
    "| **`d`** / **`e`** | Open Table **DDL** / Mermaid **ERD** directly |",
    "| **`#`** | Quick `SELECT COUNT(*)` on highlighted table |",
    "| **`a`** / **`R`** | Add new Oracle connection (encrypted vault) / Refresh catalog cache |",
    "| **`?`** / **`q`** | Toggle this Cheatsheet / Close Explorer |",
  }

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "markdown"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local width = math.min(math.floor(vim.o.columns * 0.78), 96)
  local height = math.min(math.floor(vim.o.lines * 0.76), #lines + 2)
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor((vim.o.lines - height) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    border = config.get().ui.border or "rounded",
    title = " Oracle Explorer Cheatsheet (? / q / Esc) ",
    title_pos = "center",
  })
  local close = function() if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end end
  vim.keymap.set("n", "q", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "?", close, { buffer = buf, silent = true })
end

function M.open_sidebar(target_win)
  drawer.target_win = target_win or vim.api.nvim_get_current_win()
  if drawer.win and vim.api.nvim_win_is_valid(drawer.win)
    and vim.api.nvim_win_get_tabpage(drawer.win) == vim.api.nvim_get_current_tabpage()
  then
    M.refresh()
    return drawer.win
  end

  drawer.buf = vim.api.nvim_create_buf(false, true)
  vim.bo[drawer.buf].buftype = "nofile"
  vim.bo[drawer.buf].bufhidden = "wipe"
  vim.bo[drawer.buf].filetype = "supersql_tree"

  local w = (config.get().ui and config.get().ui.tree and config.get().ui.tree.width) or 38
  vim.cmd("topleft " .. w .. "vsplit")
  drawer.win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(drawer.win, drawer.buf)
  vim.wo[drawer.win].wrap = false
  vim.wo[drawer.win].number = false
  vim.wo[drawer.win].relativenumber = false
  vim.wo[drawer.win].cursorline = true
  vim.wo[drawer.win].signcolumn = "no"
  -- Keep crisp Normal background/foreground without dim NormalNC fade
  vim.wo[drawer.win].winhighlight = "Normal:Normal,NormalNC:Normal"

  local map = function(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = drawer.buf, silent = true, desc = "SuperSql Nav: " .. desc })
  end

  -- Keyboard navigation & SQL Developer table actions
  map("q", function() M.toggle() end, "Close")
  map("?", show_cheatsheet, "Show Navigation Cheatsheet")
  map("<CR>", function() expand_or_toggle(node_at_cursor()) end, "Expand / Open")
  map("l", function() expand_or_toggle(node_at_cursor()) end, "Expand / Open")
  map("h", function()
    local n = node_at_cursor()
    if n and drawer.expanded[n.id] then
      drawer.expanded[n.id] = false
      render()
    end
  end, "Collapse")
  map("b", function() browse_table_node(node_at_cursor(), "columns") end, "Browse Table (SQL Dev Tabs)")
  map("g", function() query_table_node(node_at_cursor()) end, "View Table Data in Grid")
  map("m", function() open_context_menu(node_at_cursor()) end, "Open Context Action Menu")
  map("d", function() browse_table_node(node_at_cursor(), "ddl") end, "View Table DDL")
  map("e", function() browse_table_node(node_at_cursor(), "erd") end, "View Table ERD")
  map("s", function() insert_select_for_table(node_at_cursor()) end, "Insert SELECT statement")
  map("#", function()
    local n = node_at_cursor()
    if n and n.kind == "table" then
      focus_target_win()
      require("super_sql").run_sql(string.format("SELECT COUNT(*) AS row_count FROM %s.%s", n.item.schema, n.item.name))
    end
  end, "Quick Row Count")
  map("c", function()
    local n = node_at_cursor()
    if n and n.kind == "table" then
      focus_target_win()
      require("super_sql.ui.picker").pick_columns({ tables = { { schema = n.item.schema, table = n.item.name } } })
    end
  end, "Multi-Select Columns")
  map("i", function()
    local n = node_at_cursor()
    if not n then return end
    if n.kind == "table" then insert_to_target(n.item.name:lower())
    elseif n.kind == "column" then insert_to_target(n.col.name:lower())
    elseif n.kind == "object" then insert_to_target(n.item.name:lower()) end
  end, "Insert identifier")
  map("I", function()
    local n = node_at_cursor()
    if n and n.kind == "column" then
      insert_to_target(n.table:lower() .. "." .. n.col.name:lower())
    elseif n and n.kind == "table" then
      insert_to_target(n.item.schema:lower() .. "." .. n.item.name:lower())
    end
  end, "Insert qualified identifier")
  map("y", function()
    local n = node_at_cursor()
    if not n then return end
    local name = (n.kind == "table" and n.item.name) or (n.kind == "column" and n.col.name) or (n.kind == "object" and n.item.name)
    if name then
      vim.fn.setreg("+", name:lower())
      vim.notify("Yanked " .. name:lower(), vim.log.levels.INFO)
    end
  end, "Yank identifier")
  map("R", function() cache.invalidate(); M.refresh() end, "Refresh")
  map("a", function() require("super_sql.ui.conn_form").add_connection_wizard(function() M.refresh() end) end, "Add connection")

  -- Full Mouse Support: Left-Click expand/select, Double-Click browse table, Right-Click context menu!
  map("<LeftMouse>", function()
    local m = vim.fn.getmousepos()
    if m.winid ~= drawer.win or m.line < 1 then
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<LeftMouse>", true, false, true), "n", false)
      return
    end
    vim.api.nvim_set_current_win(drawer.win)
    pcall(vim.api.nvim_win_set_cursor, drawer.win, { m.line, math.max(0, m.column - 1) })
    local node = drawer.row_nodes[m.line]
    if node and (node.kind == "connection" or node.kind == "cat_tables" or node.kind == "cat_plsql" or node.kind == "table") then
      expand_or_toggle(node)
    end
  end, "Mouse click expand / select")

  map("<2-LeftMouse>", function()
    local m = vim.fn.getmousepos()
    if m.winid ~= drawer.win or m.line < 1 then return end
    vim.api.nvim_set_current_win(drawer.win)
    pcall(vim.api.nvim_win_set_cursor, drawer.win, { m.line, math.max(0, m.column - 1) })
    local node = drawer.row_nodes[m.line]
    if not node then return end
    if node.kind == "table" then
      browse_table_node(node, "columns")
    else
      expand_or_toggle(node)
    end
  end, "Mouse double-click browse table / open")

  map("<RightMouse>", function()
    local m = vim.fn.getmousepos()
    if m.winid ~= drawer.win or m.line < 1 then return end
    vim.api.nvim_set_current_win(drawer.win)
    pcall(vim.api.nvim_win_set_cursor, drawer.win, { m.line, math.max(0, m.column - 1) })
    open_context_menu(drawer.row_nodes[m.line])
  end, "Mouse right-click context menu")

  render()
  M.refresh()
  return drawer.win
end

function M.toggle()
  local explorer = config.get().ui.explorer
  if explorer ~= "builtin" then
    local ok = pcall(require, "neo-tree")
    if ok then
      vim.cmd("Neotree toggle super_sql")
      return
    end
  end

  if drawer.win and vim.api.nvim_win_is_valid(drawer.win) then
    vim.api.nvim_win_close(drawer.win, true)
    drawer.win = nil
    return
  end
  M.open_sidebar(vim.api.nvim_get_current_win())
end

return M
