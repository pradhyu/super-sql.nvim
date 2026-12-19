--- Snappy Multi-Pane SQL IDE Workspace (`:SuperSql ide` / `<leader>Qi`).
--- Opens a dedicated tabpage with: Left Async Schema Explorer + Center Worksheet + Bottom Virtual Grid.

local config = require("super_sql.config")
local state = require("super_sql.core.state")
local history = require("super_sql.core.history")

local M = {}

local ide_state = {
  tab = nil,
  worksheet_win = nil,
  worksheet_buf = nil,
}

---@param conn_id? string
function M.open(conn_id)
  -- Focus existing IDE tab if still valid
  if ide_state.tab and vim.api.nvim_tabpage_is_valid(ide_state.tab) then
    vim.api.nvim_set_current_tabpage(ide_state.tab)
    if ide_state.worksheet_win and vim.api.nvim_win_is_valid(ide_state.worksheet_win) then
      vim.api.nvim_set_current_win(ide_state.worksheet_win)
    end
    return ide_state
  end

  local supersql = require("super_sql")
  vim.cmd("tabnew")
  ide_state.tab = vim.api.nvim_get_current_tabpage()

  -- Open auto-saved scratchpad worksheet
  local path = history.scratchpad_path(conn_id or "ide")
  vim.cmd("edit " .. vim.fn.fnameescape(path))
  ide_state.worksheet_buf = vim.api.nvim_get_current_buf()
  ide_state.worksheet_win = vim.api.nvim_get_current_win()
  vim.bo[ide_state.worksheet_buf].filetype = "sql"

  -- Seed helpful starter comment if scratchpad is empty
  local lines = vim.api.nvim_buf_get_lines(ide_state.worksheet_buf, 0, -1, false)
  if #lines == 1 and lines[1] == "" then
    vim.api.nvim_buf_set_lines(ide_state.worksheet_buf, 0, -1, false, {
      "-- SuperSql IDE │ Click ▶ or <C-CR>/<leader>or Run │ <leader>oa Conn │ <leader>ot Tables │ <leader>ok Cols │ <leader>om Menu",
      "SELECT 1 AS ok, SYSTIMESTAMP AS db_time FROM DUAL;",
    })
    vim.bo[ide_state.worksheet_buf].modified = false
  end

  require("super_sql.ui.gutter").attach(ide_state.worksheet_buf)
  vim.wo[ide_state.worksheet_win].winbar =
    " %#Title#󰆼 SuperSql IDE%* │ [oa]Conn [or/<C-CR>]Run [ot]Tables [ok]Cols [oe]Plan [oh]Hist [om]Menu"

  -- Open left Schema Explorer sidebar asynchronously
  require("super_sql.ui.tree").open_sidebar(ide_state.worksheet_win)

  -- Return focus to worksheet
  if vim.api.nvim_win_is_valid(ide_state.worksheet_win) then
    vim.api.nvim_set_current_win(ide_state.worksheet_win)
  end

  if conn_id then
    supersql.attach_connection(conn_id, ide_state.worksheet_buf)
  end

  return ide_state
end

function M.toggle(conn_id)
  if ide_state.tab and vim.api.nvim_tabpage_is_valid(ide_state.tab) then
    if vim.api.nvim_get_current_tabpage() == ide_state.tab then
      vim.cmd("tabprevious")
    else
      vim.api.nvim_set_current_tabpage(ide_state.tab)
    end
    return
  end
  M.open(conn_id)
end

return M
