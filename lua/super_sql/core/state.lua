--- Central runtime state registry & User autocmd emitter.

local M = {}

M.sessions = {}        -- session_id -> session metadata table
M.worksheets = {}      -- bufnr -> worksheet state { bufnr, session_id, connection_id, connection_name, env, read_only, last_result, last_elapsed_ms, dirty_txn_count }
M.active_bufnr = nil
M.custom_commands = {} -- command_id -> callback(worksheet)
M.bind_memory = {}     -- bind_name_upper -> { value, dataType, mode }
M.subst_memory = {}    -- subst_name_upper -> value
M.last_explain = nil   -- { lines, sql, sqlId }
M.pinned_explain = nil -- { lines, sql, sqlId }
M.active_grid = nil    -- current ResultGrid state handle

---@param pattern string
---@param data? table
function M.emit(pattern, data)
  vim.api.nvim_exec_autocmds("User", {
    pattern = pattern,
    modeline = false,
    data = data or {},
  })
end

function M.reset()
  M.sessions = {}
  M.worksheets = {}
  M.active_bufnr = nil
  M.custom_commands = {}
  M.last_explain = nil
  M.pinned_explain = nil
  M.active_grid = nil
end

---@param bufnr? integer
function M.get_worksheet(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  return M.worksheets[bufnr]
end

---@param bufnr integer
---@param info table
function M.set_worksheet(bufnr, info)
  local is_new = M.worksheets[bufnr] == nil
  M.worksheets[bufnr] = vim.tbl_extend("force", M.worksheets[bufnr] or { bufnr = bufnr }, info)
  M.active_bufnr = bufnr
  if is_new then
    M.emit("SuperSqlWorksheetOpened", { worksheet = M.worksheets[bufnr] })
  end
  M.emit("SuperSqlActiveWorksheetChanged", { worksheet = M.worksheets[bufnr] })
  return M.worksheets[bufnr]
end

---@param bufnr integer
function M.remove_worksheet(bufnr)
  local ws = M.worksheets[bufnr]
  if ws then
    M.worksheets[bufnr] = nil
    if M.active_bufnr == bufnr then
      M.active_bufnr = nil
    end
    M.emit("SuperSqlWorksheetClosed", { worksheet = ws })
  end
end

return M
