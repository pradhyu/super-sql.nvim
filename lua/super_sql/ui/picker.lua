--- Unified Picker Router: Telescope (primary, with live previews & multi-select) -> vim.ui.select fallback.

local rpc = require("super_sql.rpc.client")
local state = require("super_sql.core.state")
local history = require("super_sql.core.history")
local virtual_fs = require("super_sql.core.virtual_fs")

local M = {}

local function has_telescope()
  local ok = pcall(require, "telescope.pickers")
  return ok
end

local function insert_at_cursor(text)
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local line = vim.api.nvim_get_current_line()
  local new_line = line:sub(1, col) .. text .. line:sub(col + 1)
  vim.api.nvim_set_current_line(new_line)
  vim.api.nvim_win_set_cursor(0, { row, col + #text })
end

local function active_session()
  local ws = state.get_worksheet(vim.api.nvim_get_current_buf())
  if ws and ws.session_id and state.sessions[ws.session_id] then
    return state.sessions[ws.session_id]
  end
  for _, s in pairs(state.sessions) do
    return s
  end
  return nil
end

--- Database / Connection Picker
function M.pick_connection(opts)
  opts = opts or {}
  local supersql = require("super_sql")
  local conns = supersql.api.connections():list()
  if #conns == 0 then
    vim.notify("No saved Oracle connections. Run :SuperSql connection add or :SuperSql connection import-dbtools", vim.log.levels.INFO)
    return
  end

  local function on_select(conn)
    if opts.on_select then
      opts.on_select(conn)
      return
    end
    supersql.attach_connection(conn.id, vim.api.nvim_get_current_buf())
  end

  if has_telescope() then
    local pickers = require("telescope.pickers")
    local finders = require("telescope.finders")
    local conf = require("telescope.config").values
    local actions = require("telescope.actions")
    local action_state = require("telescope.actions.state")
    local previewers = require("telescope.previewers")

    pickers.new(opts, {
      prompt_title = "SuperSql: Oracle Connections (<CR> attach, <C-n> new worksheet)",
      finder = finders.new_table({
        results = conns,
        entry_maker = function(c)
          local env = (c.def.env or "dev"):upper()
          local dot = c.is_connected and "●" or "○"
          local folder = (c.def.folder and c.def.folder ~= "") and (c.def.folder .. "/") or ""
          local disp = string.format("%s [%s] %s%s (%s@%s)", dot, env, folder, c.name, c.def.user or "?", c.def.host or c.def.tns_alias or "")
          return { value = c, display = disp, ordinal = disp }
        end,
      }),
      sorter = conf.generic_sorter(opts),
      previewer = previewers.new_buffer_previewer({
        title = "Connection Details",
        define_preview = function(self, entry)
          local c = entry.value
          local d = c.def or {}
          local lines = {
            "# " .. c.name,
            "",
            "- **ID**: `" .. c.id .. "`",
            "- **Status**: " .. (c.is_connected and "Connected" or "Disconnected"),
            "- **Environment**: `" .. (d.env or "dev"):upper() .. "`" .. (d.read_only and " (READ-ONLY)" or ""),
            "- **Type**: `" .. (d.type or "basic") .. "`",
            "- **User**: `" .. (d.user or "") .. "`",
            "- **Target**: `" .. (d.host and (d.host .. ":" .. tostring(d.port or 1521) .. "/" .. (d.service_name or d.sid or "")) or (d.tns_alias or d.dsn or "")) .. "`",
            "- **Role**: `" .. (d.role or "DEFAULT") .. "`",
          }
          vim.bo[self.state.bufnr].filetype = "markdown"
          vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, lines)
        end,
      }),
      attach_mappings = function(prompt_bufnr, map)
        actions.select_default:replace(function()
          local sel = action_state.get_selected_entry()
          actions.close(prompt_bufnr)
          if sel then on_select(sel.value) end
        end)
        map({ "i", "n" }, "<C-n>", function()
          local sel = action_state.get_selected_entry()
          actions.close(prompt_bufnr)
          if sel then supersql.new_worksheet(sel.value.id) end
        end)
        return true
      end,
    }):find()
    return
  end

  vim.ui.select(conns, {
    prompt = "Select Oracle Connection:",
    format_item = function(c)
      return string.format("[%s] %s (%s)", (c.def.env or "dev"):upper(), c.name, c.def.user or "")
    end,
  }, function(choice)
    if choice then on_select(choice) end
  end)
end

--- Context-Aware Column Picker (detects tables/aliases under cursor; supports <Tab> multi-select)
function M.pick_columns(opts)
  opts = opts or {}
  local sess = active_session()
  if not sess then
    vim.notify("Attach a connection first (<leader>Qa)", vim.log.levels.WARN)
    return
  end

  local table_refs = opts.tables
  if not table_refs then
    local buf_text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    local pos = vim.api.nvim_win_get_cursor(0)
    local prep = rpc.request_sync("sql/prepare", {
      sql = buf_text,
      position = { line = pos[1] - 1, character = pos[2] },
    }, 3000)
    table_refs = (prep and prep.tables) or {}
  end

  if #table_refs == 0 then
    -- No table referenced in statement -> pick a table first, then drill into columns
    M.pick_table({
      on_select = function(tbl)
        M.pick_columns({ tables = { { schema = tbl.schema, table = tbl.name, alias = nil } } })
      end,
    })
    return
  end

  local all_cols = {}
  for _, ref in ipairs(table_refs) do
    local cols = rpc.request_sync("catalog/columns", {
      sessionId = sess.id,
      schema = ref.schema or sess.schema,
      table = ref.table,
    }, 5000) or {}
    for _, c in ipairs(cols) do
      c._alias = ref.alias
      table.insert(all_cols, c)
    end
  end

  local function format_col_expr(c)
    if c._alias and c._alias ~= "" then
      return c._alias .. "." .. c.name:lower()
    end
    return c.name:lower()
  end

  if has_telescope() then
    local pickers = require("telescope.pickers")
    local finders = require("telescope.finders")
    local conf = require("telescope.config").values
    local actions = require("telescope.actions")
    local action_state = require("telescope.actions.state")
    local previewers = require("telescope.previewers")

    pickers.new(opts, {
      prompt_title = "SuperSql: Columns (<Tab> multi-select, <CR> insert, <C-w> WHERE :bind)",
      finder = finders.new_table({
        results = all_cols,
        entry_maker = function(c)
          local qual = c._alias or c.table
          local tags = (c.isPk and "[PK] " or "") .. (c.fkTable and ("[FK->" .. c.fkTable .. "] ") or "")
          local disp = string.format("%-32s %-18s %s%s", qual .. "." .. c.name, c.displayType or "", tags, c.nullable and "" or "NOT NULL")
          return { value = c, display = disp, ordinal = qual .. " " .. c.name .. " " .. (c.displayType or "") }
        end,
      }),
      sorter = conf.generic_sorter(opts),
      previewer = previewers.new_buffer_previewer({
        title = "Column Metadata",
        define_preview = function(self, entry)
          local c = entry.value
          local lines = {
            "# " .. c.table .. "." .. c.name,
            "",
            "- **Type**: `" .. (c.displayType or c.dataType or "") .. "`",
            "- **Nullable**: " .. (c.nullable and "YES" or "NO"),
            "- **Primary Key**: " .. (c.isPk and "YES" or "NO"),
            "- **Foreign Key**: " .. (c.fkTable and (c.fkTable .. "." .. (c.fkColumn or "")) or "None"),
            "- **Comments**: " .. (c.comments ~= "" and c.comments or "*(none)*"),
          }
          vim.bo[self.state.bufnr].filetype = "markdown"
          vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, lines)
        end,
      }),
      attach_mappings = function(prompt_bufnr, map)
        local function collect_selected()
          local picker = action_state.get_current_picker(prompt_bufnr)
          local multi = picker:get_multi_selection()
          if multi and #multi > 0 then
            return vim.tbl_map(function(e) return e.value end, multi)
          end
          local sel = action_state.get_selected_entry()
          return sel and { sel.value } or {}
        end

        actions.select_default:replace(function()
          local chosen = collect_selected()
          actions.close(prompt_bufnr)
          if #chosen > 0 then
            local exprs = vim.tbl_map(format_col_expr, chosen)
            insert_at_cursor(table.concat(exprs, ", "))
          end
        end)

        map({ "i", "n" }, "<C-w>", function()
          local chosen = collect_selected()
          actions.close(prompt_bufnr)
          if #chosen > 0 then
            local preds = vim.tbl_map(function(c)
              return string.format("%s = :%s", format_col_expr(c), c.name:lower())
            end, chosen)
            insert_at_cursor("WHERE " .. table.concat(preds, "\n  AND "))
          end
        end)

        return true
      end,
    }):find()
    return
  end

  vim.ui.select(all_cols, {
    prompt = "Select Column:",
    format_item = function(c)
      return string.format("%s.%s (%s)", c._alias or c.table, c.name, c.displayType or "")
    end,
  }, function(choice)
    if choice then insert_at_cursor(format_col_expr(choice)) end
  end)
end

--- Table & View Picker (live column/DDL preview, <C-c> drills into Column Picker, <C-s> inserts SELECT)
function M.pick_table(opts)
  opts = opts or {}
  local sess = active_session()
  if not sess then
    vim.notify("Attach a connection first (<leader>Qa)", vim.log.levels.WARN)
    return
  end

  local tables = rpc.request_sync("catalog/tables", { sessionId = sess.id, includeViews = true }, 10000) or {}
  if #tables == 0 then
    vim.notify("No tables/views found in schema " .. (sess.schema or ""), vim.log.levels.INFO)
    return
  end

  if has_telescope() then
    local pickers = require("telescope.pickers")
    local finders = require("telescope.finders")
    local conf = require("telescope.config").values
    local actions = require("telescope.actions")
    local action_state = require("telescope.actions.state")
    local previewers = require("telescope.previewers")

    pickers.new(opts, {
      prompt_title = "SuperSql: Tables (<CR> insert, <C-c> columns, <C-g> data, <C-s> SELECT, <C-l> DDL)",
      finder = finders.new_table({
        results = tables,
        entry_maker = function(t)
          local disp = string.format("[%s] %s.%s", t.type, t.schema, t.name)
          return { value = t, display = disp, ordinal = t.schema .. "." .. t.name .. " " .. t.type }
        end,
      }),
      sorter = conf.generic_sorter(opts),
      previewer = previewers.new_buffer_previewer({
        title = "Table Columns & Metadata",
        define_preview = function(self, entry)
          local t = entry.value
          local cols = rpc.request_sync("catalog/columns", {
            sessionId = sess.id,
            schema = t.schema,
            table = t.name,
          }, 4000) or {}
          local lines = {
            string.format("# %s.%s (%s)", t.schema, t.name, t.type),
            t.comments ~= "" and ("> " .. t.comments) or "",
            "",
            "| Column | Type | Keys | Nullable |",
            "| :--- | :--- | :--- | :--- |",
          }
          for _, c in ipairs(cols) do
            local key = (c.isPk and "PK" or "") .. (c.fkTable and (" FK->" .. c.fkTable) or "")
            table.insert(lines, string.format("| `%s` | %s | %s | %s |", c.name, c.displayType or "", vim.trim(key), c.nullable and "YES" or "NO"))
          end
          vim.bo[self.state.bufnr].filetype = "markdown"
          vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, lines)
        end,
      }),
      attach_mappings = function(prompt_bufnr, map)
        actions.select_default:replace(function()
          local sel = action_state.get_selected_entry()
          actions.close(prompt_bufnr)
          if not sel then return end
          if opts.on_select then
            opts.on_select(sel.value)
          else
            insert_at_cursor(sel.value.name:lower())
          end
        end)

        map({ "i", "n" }, "<C-c>", function()
          local sel = action_state.get_selected_entry()
          actions.close(prompt_bufnr)
          if sel then
            M.pick_columns({ tables = { { schema = sel.value.schema, table = sel.value.name } } })
          end
        end)

        map({ "i", "n" }, "<C-g>", function()
          local sel = action_state.get_selected_entry()
          actions.close(prompt_bufnr)
          if sel then
            require("super_sql").run_sql(string.format("SELECT * FROM %s.%s FETCH FIRST 100 ROWS ONLY", sel.value.schema, sel.value.name))
          end
        end)

        map({ "i", "n" }, "<C-s>", function()
          local sel = action_state.get_selected_entry()
          actions.close(prompt_bufnr)
          if sel then
            local cols = rpc.request_sync("catalog/columns", { sessionId = sess.id, schema = sel.value.schema, table = sel.value.name }, 4000) or {}
            local names = vim.tbl_map(function(c) return "    " .. c.name:lower() end, cols)
            local sql = "SELECT\n" .. table.concat(names, ",\n") .. "\nFROM " .. sel.value.name:lower() .. "\nFETCH FIRST 50 ROWS ONLY;"
            local row = vim.api.nvim_win_get_cursor(0)[1]
            vim.api.nvim_buf_set_lines(0, row, row, false, vim.split(sql, "\n", { plain = true }))
          end
        end)

        map({ "i", "n" }, "<C-l>", function()
          local sel = action_state.get_selected_entry()
          actions.close(prompt_bufnr)
          if sel then
            virtual_fs.open(sess.id, sel.value.schema, sel.value.type, sel.value.name)
          end
        end)

        return true
      end,
    }):find()
    return
  end

  vim.ui.select(tables, {
    prompt = "Select Table/View:",
    format_item = function(t) return t.schema .. "." .. t.name .. " (" .. t.type .. ")" end,
  }, function(choice)
    if not choice then return end
    if opts.on_select then opts.on_select(choice) else insert_at_cursor(choice.name:lower()) end
  end)
end

--- All Schema Objects Picker (Tables, Views, Packages, Procedures, Functions, Triggers)
function M.pick_objects(opts)
  opts = opts or {}
  local sess = active_session()
  if not sess then
    vim.notify("Attach a connection first (<leader>Qa)", vim.log.levels.WARN)
    return
  end
  local objects = rpc.request_sync("catalog/objects", { sessionId = sess.id }, 10000) or {}
  vim.ui.select(objects, {
    prompt = "Open Schema Object:",
    format_item = function(o)
      local badge = o.status == "INVALID" and " [INVALID]" or ""
      return string.format("[%s] %s.%s%s", o.type, o.schema, o.name, badge)
    end,
  }, function(o)
    if not o then return end
    if o.type == "TABLE" then
      require("super_sql").run_sql(string.format("SELECT * FROM %s.%s FETCH FIRST 100 ROWS ONLY", o.schema, o.name))
    else
      virtual_fs.open(sess.id, o.schema, o.type, o.name)
    end
  end)
end

--- SQL History Picker
function M.pick_history(opts)
  opts = opts or {}
  local entries = history.list(200)
  if #entries == 0 then
    vim.notify("SQL history is empty", vim.log.levels.INFO)
    return
  end

  if has_telescope() then
    local pickers = require("telescope.pickers")
    local finders = require("telescope.finders")
    local conf = require("telescope.config").values
    local actions = require("telescope.actions")
    local action_state = require("telescope.actions.state")
    local previewers = require("telescope.previewers")

    pickers.new(opts, {
      prompt_title = "SuperSql: History (<CR> insert, <C-x> execute)",
      finder = finders.new_table({
        results = entries,
        entry_maker = function(h)
          local one_line = (h.sql or ""):gsub("%s+", " "):sub(1, 80)
          local status = h.ok and "✓" or "✗"
          local disp = string.format("%s [%s] %dms │ %s", status, h.connection or "?", h.elapsed_ms or 0, one_line)
          return { value = h, display = disp, ordinal = (h.sql or "") .. " " .. (h.connection or "") }
        end,
      }),
      sorter = conf.generic_sorter(opts),
      previewer = previewers.new_buffer_previewer({
        title = "SQL Preview",
        define_preview = function(self, entry)
          vim.bo[self.state.bufnr].filetype = "sql"
          vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, vim.split(entry.value.sql or "", "\n", { plain = true }))
        end,
      }),
      attach_mappings = function(prompt_bufnr, map)
        actions.select_default:replace(function()
          local sel = action_state.get_selected_entry()
          actions.close(prompt_bufnr)
          if sel and sel.value.sql then
            local row = vim.api.nvim_win_get_cursor(0)[1]
            vim.api.nvim_buf_set_lines(0, row, row, false, vim.split(sel.value.sql, "\n", { plain = true }))
          end
        end)
        map({ "i", "n" }, "<C-x>", function()
          local sel = action_state.get_selected_entry()
          actions.close(prompt_bufnr)
          if sel and sel.value.sql then
            require("super_sql").run_sql(sel.value.sql)
          end
        end)
        return true
      end,
    }):find()
    return
  end

  vim.ui.select(entries, {
    prompt = "SQL History:",
    format_item = function(h) return (h.sql or ""):gsub("%s+", " "):sub(1, 90) end,
  }, function(choice)
    if choice and choice.sql then
      local row = vim.api.nvim_win_get_cursor(0)[1]
      vim.api.nvim_buf_set_lines(0, row, row, false, vim.split(choice.sql, "\n", { plain = true }))
    end
  end)
end

return M
