--- Lightweight built-in Schema Tree fallback drawer (used automatically when neo-tree is absent).

local config = require("super_sql.config")

local M = {}

local drawer = { buf = nil, win = nil }

function M.toggle()
  -- Prefer neo-tree native source when configured and available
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

  local supersql = require("super_sql")
  local conns = supersql.api.connections():list()
  local lines = { "󰆼 Oracle Connections  ([a]Add  [i]Import DBTools  [q]Close)", string.rep("─", 34) }
  local row_map = {}
  for _, c in ipairs(conns) do
    local dot = c.is_connected and "●" or "○"
    local env = (c.def.env or "dev"):upper()
    table.insert(lines, string.format("%s [%s] %s (%s)", dot, env, c.name, c.def.user or ""))
    row_map[#lines] = c
  end
  if #conns == 0 then
    table.insert(lines, "  (No connections yet — press `a` to add)")
  end

  drawer.buf = vim.api.nvim_create_buf(false, true)
  vim.bo[drawer.buf].buftype = "nofile"
  vim.bo[drawer.buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(drawer.buf, 0, -1, false, lines)
  vim.bo[drawer.buf].modifiable = false

  local w = config.get().ui.tree.width or 36
  vim.cmd("topleft " .. w .. "vsplit")
  drawer.win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(drawer.win, drawer.buf)

  vim.keymap.set("n", "q", function() M.toggle() end, { buffer = drawer.buf, silent = true })
  vim.keymap.set("n", "a", function()
    require("super_sql.ui.conn_form").add_connection_wizard(function() M.toggle() M.toggle() end)
  end, { buffer = drawer.buf, silent = true })
  vim.keymap.set("n", "<CR>", function()
    local line = vim.api.nvim_win_get_cursor(drawer.win)[1]
    local c = row_map[line]
    if c then
      vim.cmd("wincmd p")
      supersql.attach_connection(c.id, vim.api.nvim_get_current_buf())
    end
  end, { buffer = drawer.buf, silent = true })
end

return M
