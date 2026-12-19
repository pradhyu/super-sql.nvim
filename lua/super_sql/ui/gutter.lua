--- Clickable `▶` Play Button Signcolumn Gutter + `<C-CR>` SQL Developer query runner.
--- Places a lightweight debounced extmark sign on the start line of every SQL/PLSQL statement
--- (< 0.2ms pure-Lua scan) with live status feedback (`▶` -> `󰑐` -> `✓` / `✗`).

local statement = require("super_sql.core.statement")

local M = {}

local ns = vim.api.nvim_create_namespace("super_sql_play_gutter")
local attached_bufs = {} -- bufnr -> { timer, spans, status_by_line }

local function ensure_hl()
  vim.api.nvim_set_hl(0, "SuperSqlPlaySign", { link = "DiagnosticOk", default = true })
  vim.api.nvim_set_hl(0, "SuperSqlRunningSign", { link = "DiagnosticWarn", default = true })
  vim.api.nvim_set_hl(0, "SuperSqlErrorSign", { link = "DiagnosticError", default = true })
end

---@param bufnr integer
function M.refresh(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    attached_bufs[bufnr] = nil
    return
  end
  ensure_hl()
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local spans = statement.split_statements(table.concat(lines, "\n"))

  local entry = attached_bufs[bufnr] or { spans = {}, status_by_line = {} }
  entry.spans = spans
  attached_bufs[bufnr] = entry

  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  local line_count = #lines
  for _, sp in ipairs(spans) do
    if sp.start_line >= 0 and sp.start_line < line_count then
      local st = entry.status_by_line[sp.start_line]
      local icon, hlg = "▶", "SuperSqlPlaySign"
      if st == "running" then
        icon, hlg = "󰑐", "SuperSqlRunningSign"
      elseif st == "ok" then
        icon, hlg = "✓", "SuperSqlPlaySign"
      elseif st == "error" then
        icon, hlg = "✗", "SuperSqlErrorSign"
      end
      pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, sp.start_line, 0, {
        sign_text = icon,
        sign_hl_group = hlg,
        priority = 20,
      })
    end
  end
end

--- Update gutter icon state for a statement line ("running" | "ok" | "error" | nil).
---@param bufnr integer
---@param start_line integer 0-based
---@param status? "running"|"ok"|"error"
function M.set_status(bufnr, start_line, status)
  local entry = attached_bufs[bufnr]
  if not entry then return end
  entry.status_by_line[start_line] = status
  M.refresh(bufnr)
end

local function schedule_refresh(bufnr)
  local entry = attached_bufs[bufnr]
  if not entry then return end
  if entry.timer then
    entry.timer:stop()
  else
    entry.timer = vim.uv.new_timer()
  end
  entry.timer:start(120, 0, vim.schedule_wrap(function()
    if entry.status_by_line then
      entry.status_by_line = {}
    end
    M.refresh(bufnr)
  end))
end

local function jump_statement(bufnr, delta)
  local entry = attached_bufs[bufnr]
  local spans = (entry and entry.spans) or statement.split_statements(table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n"))
  if #spans == 0 then return end
  local cur_line = vim.api.nvim_win_get_cursor(0)[1] - 1
  if delta > 0 then
    for _, sp in ipairs(spans) do
      if sp.start_line > cur_line then
        vim.api.nvim_win_set_cursor(0, { sp.start_line + 1, 0 })
        return
      end
    end
    vim.api.nvim_win_set_cursor(0, { spans[1].start_line + 1, 0 })
  else
    for i = #spans, 1, -1 do
      if spans[i].start_line < cur_line then
        vim.api.nvim_win_set_cursor(0, { spans[i].start_line + 1, 0 })
        return
      end
    end
    vim.api.nvim_win_set_cursor(0, { spans[#spans].start_line + 1, 0 })
  end
end

--- Attach play-button gutter, clickable gutter runner, `<C-CR>` run-statement, and `]q`/`[q` navigation.
---@param bufnr integer
function M.attach(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  if attached_bufs[bufnr] then
    M.refresh(bufnr)
    return
  end

  attached_bufs[bufnr] = { timer = nil, spans = {}, status_by_line = {} }
  -- Ensure signcolumn is visible so the `▶` Play Button renders crisply
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(w) == bufnr and vim.wo[w].signcolumn == "no" then
      vim.wo[w].signcolumn = "yes"
    end
  end

  local grp = vim.api.nvim_create_augroup("SuperSqlGutter_" .. bufnr, { clear = true })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufEnter" }, {
    group = grp,
    buffer = bufnr,
    callback = function()
      schedule_refresh(bufnr)
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = grp,
    buffer = bufnr,
    callback = function()
      local entry = attached_bufs[bufnr]
      if entry and entry.timer then
        entry.timer:stop()
        entry.timer:close()
      end
      attached_bufs[bufnr] = nil
    end,
  })

  -- SQL Developer-style <C-CR> runs the single `;`-terminated statement under cursor!
  vim.keymap.set({ "n", "i" }, "<C-CR>", function()
    if vim.fn.mode() == "i" then
      vim.cmd("stopinsert")
    end
    require("super_sql").run_statement()
  end, { buffer = bufnr, silent = true, desc = "SuperSql: Run statement at cursor (ends with ;)" })

  -- Jump between queries cleanly with ]q / [q
  vim.keymap.set("n", "]q", function() jump_statement(bufnr, 1) end, { buffer = bufnr, silent = true, desc = "SuperSql: Next SQL statement" })
  vim.keymap.set("n", "[q", function() jump_statement(bufnr, -1) end, { buffer = bufnr, silent = true, desc = "SuperSql: Previous SQL statement" })

  -- Clickable `▶` Play Button in the signcolumn gutter!
  vim.keymap.set("n", "<LeftMouse>", function()
    local m = vim.fn.getmousepos()
    if m.winid > 0 and vim.api.nvim_win_get_buf(m.winid) == bufnr and m.line >= 1 then
      local winfo = vim.fn.getwininfo(m.winid)[1]
      local textoff = winfo and winfo.textoff or 0
      if m.wincol <= textoff then
        local entry = attached_bufs[bufnr]
        local target_row = m.line - 1
        for _, sp in ipairs((entry and entry.spans) or {}) do
          if sp.start_line == target_row then
            vim.api.nvim_set_current_win(m.winid)
            vim.api.nvim_win_set_cursor(m.winid, { m.line, sp.start_col })
            require("super_sql").run_statement()
            return
          end
        end
      end
    end
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<LeftMouse>", true, false, true), "n", false)
  end, { buffer = bufnr, silent = true, desc = "SuperSql: Click ▶ gutter to run query" })

  M.refresh(bufnr)
end

return M
