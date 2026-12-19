--- Custom Neo-tree visual components for Oracle connections, status badges & column types.

local common = require("neo-tree.sources.common.components")

local M = {}

M.icon = function(cfg, node, tree_state)
  local extra = node.extra or {}
  local kind = extra.node_kind
  if kind == "connection" then
    return {
      text = extra.is_connected and "● " or "○ ",
      highlight = extra.is_connected and "DiagnosticOk" or "Comment",
    }
  elseif kind == "table_or_view" then
    return { text = "󰓫 ", highlight = "Type" }
  elseif kind == "column" then
    local col = extra.column or {}
    if col.isPk then
      return { text = "󰌋 ", highlight = "DiagnosticWarn" }
    elseif col.fkTable then
      return { text = "󰌹 ", highlight = "DiagnosticInfo" }
    end
    return { text = "  ", highlight = "Comment" }
  elseif kind == "plsql" then
    return {
      text = "󰊕 ",
      highlight = extra.status == "INVALID" and "DiagnosticError" or "Function",
    }
  end
  return common.icon(cfg, node, tree_state)
end

M.name = function(cfg, node, tree_state)
  local extra = node.extra or {}
  local kind = extra.node_kind
  if kind == "connection" then
    local badge = string.format(" [%s%s]", (extra.env or "dev"):upper(), extra.read_only and "-RO" or "")
    local hl = extra.env == "prod" and "DiagnosticError" or (extra.env == "staging" and "DiagnosticWarn" or "DiagnosticOk")
    return { text = node.name .. badge, highlight = hl }
  elseif kind == "column" then
    local col = extra.column or {}
    local suffix = "  " .. (col.displayType or "")
    return { text = node.name .. suffix, highlight = "Normal" }
  elseif kind == "plsql" and extra.status == "INVALID" then
    return { text = node.name .. " [INVALID]", highlight = "DiagnosticError" }
  end
  return common.name(cfg, node, tree_state)
end

return vim.tbl_deep_extend("force", common, M)
