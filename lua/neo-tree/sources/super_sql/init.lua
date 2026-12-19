--- Native neo-tree.nvim source for super-sql.nvim (`:Neotree super_sql`).
--- Lazy-loads Connections -> Schemas -> Tables/Views/PLSQL -> Columns (with PK/FK/type badges).

local renderer = require("neo-tree.ui.renderer")
local manager = require("neo-tree.sources.manager")

local rpc = require("super_sql.rpc.client")
local state_store = require("super_sql.core.state")
local defaults = require("neo-tree.sources.super_sql.defaults")

local M = {
  name = "super_sql",
  display_name = " 󰆼 Oracle ",
  default_config = defaults,
}

local function build_root_items()
  local conns = require("super_sql").api.connections():list()
  local children = {}
  for _, c in ipairs(conns) do
    local sess_id = c.session and c.session.id or (c.def and c.def.sessionId)
    local node = {
      id = "conn:" .. c.id,
      name = c.name,
      type = "directory",
      extra = {
        node_kind = "connection",
        conn_id = c.id,
        session_id = sess_id,
        env = c.def.env or "dev",
        read_only = c.def.read_only == true,
        is_connected = c.is_connected == true,
      },
      children = {},
    }
    if sess_id and state_store.sessions[sess_id] then
      local sess = state_store.sessions[sess_id]
      local schema = sess.schema or (c.def.user or ""):upper()
      local categories = {
        { id = "cat:tables:" .. sess_id, name = "Tables", kind = "category_tables" },
        { id = "cat:views:" .. sess_id, name = "Views", kind = "category_views" },
        { id = "cat:packages:" .. sess_id, name = "Packages", kind = "category_packages" },
        { id = "cat:procedures:" .. sess_id, name = "Procedures", kind = "category_procedures" },
        { id = "cat:functions:" .. sess_id, name = "Functions", kind = "category_functions" },
        { id = "cat:triggers:" .. sess_id, name = "Triggers", kind = "category_triggers" },
      }
      for _, cat in ipairs(categories) do
        table.insert(node.children, {
          id = cat.id,
          name = cat.name,
          type = "directory",
          extra = {
            node_kind = cat.kind,
            session_id = sess_id,
            conn_id = c.id,
            schema = schema,
          },
          children = {},
        })
      end
    end
    table.insert(children, node)
  end

  return {
    {
      id = "supersql_root",
      name = "Oracle Connections",
      type = "directory",
      extra = { node_kind = "root" },
      children = children,
    },
  }
end

function M.load_children_for_node(tree_state, node)
  local extra = node.extra or {}
  local kind = extra.node_kind
  local sess_id = extra.session_id
  if not sess_id then
    return
  end

  if kind == "category_tables" or kind == "category_views" then
    local otype = kind == "category_tables" and "TABLE" or "VIEW"
    local objects = rpc.request_sync("catalog/objects", { sessionId = sess_id, schema = extra.schema, objectType = otype }, 8000) or {}
    local kids = {}
    for _, o in ipairs(objects) do
      table.insert(kids, {
        id = string.format("obj:%s:%s:%s:%s", sess_id, o.schema, o.type, o.name),
        name = o.name,
        type = "directory",
        extra = {
          node_kind = "table_or_view",
          session_id = sess_id,
          schema = o.schema,
          object_type = o.type,
          object_name = o.name,
          status = o.status,
        },
        children = {},
      })
    end
    renderer.show_nodes(kids, tree_state, node:get_id())
  elseif kind == "table_or_view" then
    local cols = rpc.request_sync("catalog/columns", { sessionId = sess_id, schema = extra.schema, table = extra.object_name }, 6000) or {}
    local kids = {}
    for _, col in ipairs(cols) do
      table.insert(kids, {
        id = string.format("col:%s:%s:%s", sess_id, extra.object_name, col.name),
        name = col.name,
        type = "file",
        extra = {
          node_kind = "column",
          session_id = sess_id,
          schema = extra.schema,
          table = extra.object_name,
          column = col,
        },
      })
    end
    renderer.show_nodes(kids, tree_state, node:get_id())
  elseif kind == "category_packages" or kind == "category_procedures" or kind == "category_functions" or kind == "category_triggers" then
    local map_type = {
      category_packages = "PACKAGE",
      category_procedures = "PROCEDURE",
      category_functions = "FUNCTION",
      category_triggers = "TRIGGER",
    }
    local objects = rpc.request_sync("catalog/objects", { sessionId = sess_id, schema = extra.schema, objectType = map_type[kind] }, 8000) or {}
    local kids = {}
    for _, o in ipairs(objects) do
      table.insert(kids, {
        id = string.format("plsql:%s:%s:%s:%s", sess_id, o.schema, o.type, o.name),
        name = o.name,
        type = "file",
        extra = {
          node_kind = "plsql",
          session_id = sess_id,
          schema = o.schema,
          object_type = o.type,
          object_name = o.name,
          status = o.status,
        },
      })
    end
    renderer.show_nodes(kids, tree_state, node:get_id())
  end
end

function M.navigate(tree_state)
  tree_state.path = "Oracle Connections"
  local items = build_root_items()
  renderer.show_nodes(items, tree_state)
end

function M.setup(cfg, global_config)
  M.default_config = vim.tbl_deep_extend("force", defaults, cfg or {})
  vim.api.nvim_create_autocmd("User", {
    pattern = "SuperSqlConnectionStatus",
    callback = function()
      pcall(manager.refresh, M.name)
    end,
  })
end

return M
