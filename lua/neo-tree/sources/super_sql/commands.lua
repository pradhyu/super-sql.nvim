--- Neo-tree commands for super_sql nodes (connect, query grid, insert SQL/col, column picker, DDL).

local cc = require("neo-tree.sources.common.commands")
local manager = require("neo-tree.sources.manager")

local M = {}

local function insert_into_last_editor(text)
  vim.cmd("wincmd p")
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local line = vim.api.nvim_get_current_line()
  vim.api.nvim_set_current_line(line:sub(1, col) .. text .. line:sub(col + 1))
  vim.api.nvim_win_set_cursor(0, { row, col + #text })
end

M.refresh = function(tree_state)
  manager.refresh("super_sql")
end

M.open = function(tree_state)
  local node = tree_state.tree:get_node()
  if not node then return end
  local extra = node.extra or {}
  local kind = extra.node_kind
  local supersql = require("super_sql")

  if kind == "connection" then
    if not extra.is_connected then
      supersql.connect(extra.conn_id)
      manager.refresh("super_sql")
    else
      if node:is_expanded() then node:collapse() else node:expand() end
      tree_state.tree:render()
    end
  elseif kind == "category_tables" or kind == "category_views" or kind == "category_packages" or kind == "category_procedures" or kind == "category_functions" or kind == "category_triggers" then
    require("neo-tree.sources.super_sql").load_children_for_node(tree_state, node)
    node:expand()
    tree_state.tree:render()
  elseif kind == "table_or_view" then
    if not node:has_children() then
      require("neo-tree.sources.super_sql").load_children_for_node(tree_state, node)
    end
    node:expand()
    tree_state.tree:render()
  elseif kind == "column" then
    insert_into_last_editor(extra.column.name:lower())
  elseif kind == "plsql" then
    vim.cmd("wincmd p")
    require("super_sql.core.virtual_fs").open(extra.session_id, extra.schema, extra.object_type, extra.object_name)
  end
end

M.query_table = function(tree_state)
  local node = tree_state.tree:get_node()
  if not node or not node.extra then return end
  local e = node.extra
  if e.node_kind == "table_or_view" then
    vim.cmd("wincmd p")
    local sess = e.session_id and require("super_sql.core.state").sessions[e.session_id] or nil
    local sql = require("super_sql.core.statement").select_sample_sql(sess and sess.dialect, e.schema, e.object_name, 100)
    require("super_sql").run_sql(sql)
  end
end

M.pick_columns = function(tree_state)
  local node = tree_state.tree:get_node()
  if not node or not node.extra then return end
  local e = node.extra
  if e.node_kind == "table_or_view" then
    vim.cmd("wincmd p")
    require("super_sql.ui.picker").pick_columns({
      tables = { { schema = e.schema, table = e.object_name } },
    })
  end
end

M.insert_name = function(tree_state)
  local node = tree_state.tree:get_node()
  if not node or not node.extra then return end
  local e = node.extra
  if e.node_kind == "column" then
    insert_into_last_editor(e.column.name:lower())
  elseif e.node_kind == "table_or_view" then
    insert_into_last_editor(e.object_name:lower())
  end
end

M.open_ddl = function(tree_state)
  local node = tree_state.tree:get_node()
  if not node or not node.extra then return end
  local e = node.extra
  if e.session_id and e.object_name then
    vim.cmd("wincmd p")
    require("super_sql.core.virtual_fs").open(e.session_id, e.schema, e.object_type, e.object_name)
  end
end

cc._add_common_commands(M)

return M
