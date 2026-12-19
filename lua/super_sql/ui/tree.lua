--- Fast, 100% Async Collapsible Schema Explorer Sidebar (fallback when neo-tree is absent).
--- Zero UI blocking: all connection, table, and column nodes expand asynchronously via L1 cache.

local config = require("super_sql.config")
local rpc = require("super_sql.rpc.client")
local cache = require("super_sql.core.cache")
local state = require("super_sql.core.state")
local virtual_fs = require("super_sql.core.virtual_fs")

local M = {}

local drawer = {
  buf = nil,
  win = nil,
  target_win = nil,
  expanded = {},  -- node_id -> true
  children = {},  -- node_id -> items[]
  row_nodes = {}, -- 1-based line -> node
  conns = {},
}

local function render()
  if not drawer.buf or not vim.api.nvim_buf_is_valid(drawer.buf) then
    return
  end
  local lines = {
    "󰆼 Oracle Explorer",
    " [a]Add [R]Ref [g]Grid [c]Cols [i]Ins [q]Close",
    string.rep("─", 42),
  }
  drawer.row_nodes = {}

  local function push(text, node)
    table.insert(lines, text)
    drawer.row_nodes[#lines] = node
  end

  if #drawer.conns == 0 then
    push("  (No connections — press `a` to add)", nil)
  end

  for _, c in ipairs(drawer.conns) do
    local cid = "conn:" .. c.id
    local is_exp = drawer.expanded[cid] == true
    local dot = c.isConnected and "●" or "○"
    local arrow = is_exp and "▾" or "▸"
    local env = (c.env or "dev"):upper()
    local ro = c.read_only and "-RO" or ""
    push(string.format("%s %s [%s%s] %s", arrow, dot, env, ro, c.name), {
      id = cid,
      kind = "connection",
      conn = c,
      session_id = c.sessionId,
    })

    if is_exp and c.sessionId and state.sessions[c.sessionId] then
      local sess = state.sessions[c.sessionId]
      local categories = {
        { id = "cat:tables:" .. sess.id, label = "Tables & Views", kind = "cat_tables", sess = sess },
        { id = "cat:plsql:" .. sess.id, label = "PL/SQL & Objects", kind = "cat_plsql", sess = sess },
      }
      for _, cat in ipairs(categories) do
        local cexp = drawer.expanded[cat.id] == true
        push(string.format("  %s %s", cexp and "▾" or "▸", cat.label), cat)
        if cexp then
          local kids = drawer.children[cat.id] or {}
          if #kids == 0 then
            push("      (loading...)", nil)
          end
          for _, item in ipairs(kids) do
            if cat.kind == "cat_tables" then
              local tid = "tbl:" .. sess.id .. ":" .. item.name
              local texp = drawer.expanded[tid] == true
              local icon = item.type == "VIEW" and "󰡰" or "󰓫"
              push(string.format("    %s %s %s", texp and "▾" or "▸", icon, item.name), {
                id = tid,
                kind = "table",
                sess = sess,
                item = item,
              })
              if texp then
                local cols = drawer.children[tid] or {}
                for _, col in ipairs(cols) do
                  local badge = col.isPk and "󰌋 " or (col.fkTable and "󰌹 " or "  ")
                  push(string.format("      %s%s  %s", badge, col.name, col.displayType or ""), {
                    id = tid .. ":" .. col.name,
                    kind = "column",
                    sess = sess,
                    table = item.name,
                    col = col,
                  })
                end
              end
            else
              local status_tag = item.status == "INVALID" and " [INVALID]" or ""
              push(string.format("    󰊕 %s (%s)%s", item.name, item.type, status_tag), {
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

  vim.bo[drawer.buf].modifiable = true
  vim.api.nvim_buf_set_lines(drawer.buf, 0, -1, false, lines)
  vim.bo[drawer.buf].modifiable = false
end

function M.refresh()
  rpc.request("connections/list", {}, function(err, list)
    if err then return end
    drawer.conns = list or {}
    render()
  end)
end

local function insert_to_target(text)
  local win = (drawer.target_win and vim.api.nvim_win_is_valid(drawer.target_win)) and drawer.target_win or nil
  if win then
    vim.api.nvim_set_current_win(win)
  else
    vim.cmd("wincmd p")
  end
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local line = vim.api.nvim_get_current_line()
  vim.api.nvim_set_current_line(line:sub(1, col) .. text .. line:sub(col + 1))
  vim.api.nvim_win_set_cursor(0, { row, col + #text })
end

local function activate_node()
  if not drawer.win or not vim.api.nvim_win_is_valid(drawer.win) then return end
  local line = vim.api.nvim_win_get_cursor(drawer.win)[1]
  local node = drawer.row_nodes[line]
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
    if drawer.target_win and vim.api.nvim_win_is_valid(drawer.target_win) then
      vim.api.nvim_set_current_win(drawer.target_win)
    else
      vim.cmd("wincmd p")
    end
    virtual_fs.open(node.sess.id, node.item.schema, node.item.type, node.item.name)
  end
end

function M.open_sidebar(target_win)
  drawer.target_win = target_win or vim.api.nvim_get_current_win()
  if drawer.win and vim.api.nvim_win_is_valid(drawer.win) then
    M.refresh()
    return drawer.win
  end

  drawer.buf = vim.api.nvim_create_buf(false, true)
  vim.bo[drawer.buf].buftype = "nofile"
  vim.bo[drawer.buf].bufhidden = "wipe"
  vim.bo[drawer.buf].filetype = "supersql_tree"

  local w = (config.get().ui and config.get().ui.tree and config.get().ui.tree.width) or 36
  vim.cmd("topleft " .. w .. "vsplit")
  drawer.win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(drawer.win, drawer.buf)
  vim.wo[drawer.win].wrap = false
  vim.wo[drawer.win].number = false
  vim.wo[drawer.win].relativenumber = false
  vim.wo[drawer.win].cursorline = true

  local map = function(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = drawer.buf, silent = true, desc = "SuperSql Explorer: " .. desc })
  end

  map("q", function() M.toggle() end, "Close")
  map("<CR>", activate_node, "Expand / Open")
  map("l", activate_node, "Expand / Open")
  map("R", function() cache.invalidate(); M.refresh() end, "Refresh")
  map("a", function() require("super_sql.ui.conn_form").add_connection_wizard(function() M.refresh() end) end, "Add connection")
  map("g", function()
    local node = drawer.row_nodes[vim.api.nvim_win_get_cursor(drawer.win)[1]]
    if node and node.kind == "table" then
      if drawer.target_win and vim.api.nvim_win_is_valid(drawer.target_win) then vim.api.nvim_set_current_win(drawer.target_win) end
      require("super_sql").run_sql(string.format("SELECT * FROM %s.%s FETCH FIRST 100 ROWS ONLY", node.item.schema, node.item.name))
    end
  end, "Query table in grid")
  map("c", function()
    local node = drawer.row_nodes[vim.api.nvim_win_get_cursor(drawer.win)[1]]
    if node and node.kind == "table" then
      if drawer.target_win and vim.api.nvim_win_is_valid(drawer.target_win) then vim.api.nvim_set_current_win(drawer.target_win) end
      require("super_sql.ui.picker").pick_columns({ tables = { { schema = node.item.schema, table = node.item.name } } })
    end
  end, "Pick columns")
  map("i", function()
    local node = drawer.row_nodes[vim.api.nvim_win_get_cursor(drawer.win)[1]]
    if node and node.kind == "table" then insert_to_target(node.item.name:lower())
    elseif node and node.kind == "column" then insert_to_target(node.col.name:lower()) end
  end, "Insert identifier")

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
