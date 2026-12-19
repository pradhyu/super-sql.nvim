--- Explain Plan viewer & side-by-side `:diffsplit` Plan Diff.

local state = require("super_sql.core.state")

local M = {}

---@param plan { lines: string[], sqlId?: string, statementId?: string }
---@param sql string
function M.show(plan, sql)
  state.last_explain = { lines = plan.lines or {}, sql = sql, sqlId = plan.sqlId }
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "supersql_plan"

  local header = {
    "-- Explain Plan │ SQL_ID: " .. tostring(plan.sqlId or "n/a") .. " │ [P]Pin baseline  [D]Diff vs pinned  [q]Close",
    "",
  }
  local all = vim.list_extend(header, plan.lines or {})
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, all)
  vim.bo[buf].modifiable = false

  vim.cmd("botright 18split")
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(win, buf)
  vim.wo[win].wrap = false

  vim.keymap.set("n", "q", function()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end, { buffer = buf, silent = true })

  vim.keymap.set("n", "P", function()
    state.pinned_explain = vim.deepcopy(state.last_explain)
    vim.notify("Pinned Explain Plan (SQL_ID: " .. tostring(plan.sqlId or "") .. ") as baseline", vim.log.levels.INFO)
  end, { buffer = buf, silent = true })

  vim.keymap.set("n", "D", function()
    M.diff_plans()
  end, { buffer = buf, silent = true })
end

function M.diff_plans()
  if not state.pinned_explain or not state.last_explain then
    vim.notify("Pin a baseline Explain Plan first (press P in Explain Plan view), then run a new plan.", vim.log.levels.WARN)
    return
  end
  vim.cmd("tabnew")
  local left_buf = vim.api.nvim_get_current_buf()
  vim.bo[left_buf].buftype = "nofile"
  vim.api.nvim_buf_set_name(left_buf, "Plan_Baseline_" .. tostring(state.pinned_explain.sqlId or "A"))
  vim.api.nvim_buf_set_lines(left_buf, 0, -1, false, state.pinned_explain.lines)
  vim.cmd("diffthis")

  vim.cmd("vnew")
  local right_buf = vim.api.nvim_get_current_buf()
  vim.bo[right_buf].buftype = "nofile"
  vim.api.nvim_buf_set_name(right_buf, "Plan_Current_" .. tostring(state.last_explain.sqlId or "B"))
  vim.api.nvim_buf_set_lines(right_buf, 0, -1, false, state.last_explain.lines)
  vim.cmd("diffthis")
end

return M
