--- Unified Snappy Async Picker: Snacks.picker (primary, zero-lag) -> Telescope -> vim.ui.select.
--- All data fetching is non-blocking and backed by Lua L1 cache (`core/cache.lua`).

local config = require("super_sql.config")
local rpc = require("super_sql.rpc.client")
local cache = require("super_sql.core.cache")
local state = require("super_sql.core.state")
local statement = require("super_sql.core.statement")
local history = require("super_sql.core.history")
local virtual_fs = require("super_sql.core.virtual_fs")

local M = {}

local function use_snacks()
  local pref = (config.get().ui and config.get().ui.picker) or "auto"
  if pref == "telescope" or pref == "select" then
    return false
  end
  local ok, snacks = pcall(require, "snacks")
  return ok and snacks and snacks.picker ~= nil
end

local function use_telescope()
  local pref = (config.get().ui and config.get().ui.picker) or "auto"
  if pref == "select" then
    return false
  end
  return pcall(require, "telescope.pickers")
end

local function insert_at_cursor(text, target_win)
  local win = (target_win and vim.api.nvim_win_is_valid(target_win)) and target_win or vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(win)
  local row, col = unpack(vim.api.nvim_win_get_cursor(win))
  local line = vim.api.nvim_get_current_line()
  vim.api.nvim_set_current_line(line:sub(1, col) .. text .. line:sub(col + 1))
  vim.api.nvim_win_set_cursor(win, { row, col + #text })
end

local function insert_lines_below(text, target_win)
  local win = (target_win and vim.api.nvim_win_is_valid(target_win)) and target_win or vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(win)
  local row = vim.api.nvim_win_get_cursor(win)[1]
  vim.api.nvim_buf_set_lines(vim.api.nvim_win_get_buf(win), row, row, false, vim.split(text, "\n", { plain = true }))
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

--- Render a markdown preview buffer cleanly inside Snacks.picker
local function snacks_md_preview(ctx, lines, ft)
  ctx.preview:reset()
  ctx.preview:set_lines(lines)
  ctx.preview:highlight({ ft = ft or "markdown" })
end

--- 1. Database / Connection Picker (`<leader>Qa`) — 100% async
function M.pick_connection(opts)
  opts = opts or {}
  local origin_win = vim.api.nvim_get_current_win()
  local origin_buf = vim.api.nvim_get_current_buf()
  local supersql = require("super_sql")

  rpc.request("connections/list", {}, function(err, raw_conns)
    if err then
      vim.notify("Failed to list connections: " .. (err.message or ""), vim.log.levels.ERROR)
      return
    end
    local conn_api = require("super_sql.api.connections")
    local conns = {}
    for _, def in ipairs(raw_conns or {}) do
      table.insert(conns, conn_api.Connection.new(def))
    end
    if #conns == 0 then
      vim.notify("No saved Oracle connections. Run :SuperSql connection add or :SuperSql connection import-dbtools", vim.log.levels.INFO)
      return
    end

    local function on_select(conn, run_after)
      if opts.on_select then
        opts.on_select(conn)
        return
      end
      local sess = supersql.attach_connection(conn.id, origin_buf)
      if sess and run_after then
        vim.api.nvim_set_current_win(origin_win)
        supersql.run_statement()
      end
    end

    local prefer_telescope = (opts.force_picker == "telescope") or (not use_snacks() and use_telescope())
    if prefer_telescope and pcall(require, "telescope.pickers") then
      local pickers = require("telescope.pickers")
      local finders = require("telescope.finders")
      local conf = require("telescope.config").values
      local actions = require("telescope.actions")
      local action_state = require("telescope.actions.state")
      local previewers = require("telescope.previewers")

      pickers.new(opts, {
        prompt_title = "󰆼 SQL Datasource for Buffer (<CR> attach, <C-r> attach+run, <C-w> pin @connection, <C-n> worksheet)",
        finder = finders.new_table({
          results = conns,
          entry_maker = function(c)
            local d = c.def or {}
            local env = (d.env or "dev"):upper()
            local d_badge = statement.dialect_badge(d.dialect)
            local dot = c.is_connected and "●" or "○"
            local folder = (d.folder and d.folder ~= "") and (d.folder .. "/") or ""
            local target
            if (d.dialect or "oracle") == "sqlite" then
              target = d.database or d.file or ":memory:"
            elseif d.host then
              target = d.host .. ":" .. tostring(d.port or 1521) .. "/" .. (d.database or d.service_name or d.sid or "")
            else
              target = d.tns_alias or d.dsn or ""
            end
            local user_pfx = (d.user and d.user ~= "") and (d.user .. "@") or ""
            local disp = string.format("%s [%s:%s] %s%s (%s%s)", dot, d_badge, env, folder, c.name, user_pfx, target)
            return { value = c, display = disp, ordinal = disp }
          end,
        }),
        sorter = conf.generic_sorter(opts),
        previewer = previewers.new_buffer_previewer({
          title = "Datasource Details",
          define_preview = function(self, entry)
            local c = entry.value
            local d = c.def or {}
            local d_badge = statement.dialect_badge(d.dialect)
            local target = (d.dialect == "sqlite")
              and (d.database or d.file or ":memory:")
              or (d.host and (d.host .. ":" .. tostring(d.port or 1521) .. "/" .. (d.database or d.service_name or d.sid or "")) or (d.tns_alias or d.dsn or ""))
            vim.bo[self.state.bufnr].filetype = "markdown"
            vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, {
              "# 󰆼 " .. c.name,
              "",
              "- **ID**: `" .. c.id .. "`",
              "- **Engine**: `" .. d_badge .. "` (`" .. (d.dialect or "oracle") .. "`)",
              "- **Status**: " .. (c.is_connected and "● Connected" or "○ Disconnected"),
              "- **Environment**: `" .. (d.env or "dev"):upper() .. "`" .. (d.read_only and " (READ-ONLY)" or ""),
              "- **User**: `" .. (d.user or "") .. "`",
              "- **Target**: `" .. target .. "`",
              "",
              "## Actions",
              "- `<CR>`: Attach datasource to this SQL file (remembered per file)",
              "- `<C-r>`: Attach datasource & immediately run statement under cursor",
              "- `<C-w>`: Pin `-- @connection: " .. c.id .. "` directive at top of file",
              "- `<C-n>`: Open new SQL worksheet on this datasource",
            })
          end,
        }),
        attach_mappings = function(prompt_bufnr, map)
          actions.select_default:replace(function()
            local sel = action_state.get_selected_entry()
            actions.close(prompt_bufnr)
            if sel then on_select(sel.value, false) end
          end)
          map({ "i", "n" }, "<C-r>", function()
            local sel = action_state.get_selected_entry()
            actions.close(prompt_bufnr)
            if sel then on_select(sel.value, true) end
          end)
          map({ "i", "n" }, "<C-w>", function()
            local sel = action_state.get_selected_entry()
            actions.close(prompt_bufnr)
            if sel then
              require("super_sql.core.file_bindings").write_header_directive(origin_buf, sel.value.id)
              on_select(sel.value, false)
              vim.notify("Pinned -- @connection: " .. sel.value.id .. " in file", vim.log.levels.INFO)
            end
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

    if use_snacks() then
      local items = {}
      for _, c in ipairs(conns) do
        local d = c.def or {}
        local env = (d.env or "dev"):upper()
        local d_badge = statement.dialect_badge(d.dialect)
        local dot = c.is_connected and "●" or "○"
        local folder = (d.folder and d.folder ~= "") and (d.folder .. "/") or ""
        local target = (d.dialect == "sqlite")
          and (d.database or d.file or ":memory:")
          or (d.host and (d.host .. ":" .. tostring(d.port or 1521) .. "/" .. (d.database or d.service_name or d.sid or "")) or (d.tns_alias or d.dsn or ""))
        local user_pfx = (d.user and d.user ~= "") and (d.user .. "@") or ""
        table.insert(items, {
          text = string.format("%s [%s:%s] %s%s (%s%s)", dot, d_badge, env, folder, c.name, user_pfx, target),
          conn = c,
          preview = {
            text = table.concat({
              "# " .. c.name,
              "",
              "- **ID**: `" .. c.id .. "`",
              "- **Engine**: `" .. d_badge .. "` (`" .. (d.dialect or "oracle") .. "`)",
              "- **Status**: " .. (c.is_connected and "● Connected" or "○ Disconnected"),
              "- **Environment**: `" .. env .. "`" .. (d.read_only and " (READ-ONLY)" or ""),
              "- **Type**: `" .. (d.type or "basic") .. "`",
              "- **User**: `" .. (d.user or "") .. "`",
              "- **Target**: `" .. target .. "`",
              "",
              "Keys: `<CR>` Attach/Connect  |  `<C-n>` New Worksheet  |  `<C-a>` Add Connection",
            }, "\n"),
            ft = "markdown",
          },
        })
      end

      require("snacks").picker.pick({
        title = "󰆼 SQL Connections (<CR> attach, <C-n> worksheet)",
        items = items,
        format = "text",
        preview = "preview",
        confirm = function(p, item)
          p:close()
          if item and item.conn then
            on_select(item.conn)
          end
        end,
        actions = {
          new_worksheet = function(p, item)
            p:close()
            if item and item.conn then
              supersql.new_worksheet(item.conn.id)
            end
          end,
          add_connection = function(p)
            p:close()
            require("super_sql.ui.conn_form").add_connection_wizard()
          end,
        },
        win = {
          input = {
            keys = {
              ["<C-n>"] = { "new_worksheet", mode = { "i", "n" }, desc = "New Worksheet" },
              ["<C-a>"] = { "add_connection", mode = { "i", "n" }, desc = "Add Connection" },
            },
          },
        },
      })
      return
    end

    if use_telescope() then
      local pickers = require("telescope.pickers")
      local finders = require("telescope.finders")
      local conf = require("telescope.config").values
      local actions = require("telescope.actions")
      local action_state = require("telescope.actions.state")
      local previewers = require("telescope.previewers")

      pickers.new(opts, {
        prompt_title = "SuperSql: Oracle Connections (<CR> attach, <C-n> worksheet)",
        finder = finders.new_table({
          results = conns,
          entry_maker = function(c)
            local env = (c.def.env or "dev"):upper()
            local dot = c.is_connected and "●" or "○"
            local disp = string.format("%s [%s] %s (%s@%s)", dot, env, c.name, c.def.user or "?", c.def.host or c.def.tns_alias or "")
            return { value = c, display = disp, ordinal = disp }
          end,
        }),
        sorter = conf.generic_sorter(opts),
        previewer = previewers.new_buffer_previewer({
          title = "Connection Details",
          define_preview = function(self, entry)
            local c = entry.value
            local d = c.def or {}
            vim.bo[self.state.bufnr].filetype = "markdown"
            vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, {
              "# " .. c.name, "", "- **User**: `" .. (d.user or "") .. "`",
              "- **Target**: `" .. (d.host or "") .. ":" .. tostring(d.port or 1521) .. "/" .. (d.service_name or d.sid or "") .. "`",
            })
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
      if choice then
        vim.api.nvim_set_current_win(origin_win)
        on_select(choice)
      end
    end)
  end)
end

--- 2. Context-Aware Multi-Select Column Picker (`<leader>Qk`) — 100% async
function M.pick_columns(opts)
  opts = opts or {}
  local origin_win = vim.api.nvim_get_current_win()
  local origin_buf = vim.api.nvim_get_current_buf()
  local sess = active_session()
  if not sess then
    vim.notify("Attach a connection first (<leader>Qa)", vim.log.levels.WARN)
    return
  end

  local function open_with_tables(table_refs)
    if #table_refs == 0 then
      M.pick_table({
        on_select = function(tbl)
          M.pick_columns({ tables = { { schema = tbl.schema, table = tbl.name, alias = nil } } })
        end,
      })
      return
    end

    -- Fetch all referenced tables' columns concurrently via L1 cache
    local remaining = #table_refs
    local all_cols = {}
    local function finish()
      if #all_cols == 0 then
        vim.notify("No columns found", vim.log.levels.INFO)
        return
      end

      local function format_col_expr(c)
        if c._alias and c._alias ~= "" then
          return c._alias .. "." .. c.name:lower()
        end
        return c.name:lower()
      end

      if use_snacks() then
        local items = {}
        for _, c in ipairs(all_cols) do
          local qual = c._alias or c.table
          local tags = (c.isPk and "[PK] " or "") .. (c.fkTable and ("[FK->" .. c.fkTable .. "] ") or "")
          table.insert(items, {
            text = string.format("%-30s %-16s %s%s", qual .. "." .. c.name, c.displayType or "", tags, c.nullable and "" or "NOT NULL"),
            col = c,
            preview = {
              text = table.concat({
                "# " .. c.table .. "." .. c.name,
                "",
                "- **Type**: `" .. (c.displayType or c.dataType or "") .. "`",
                "- **Nullable**: " .. (c.nullable and "YES" or "NO"),
                "- **Primary Key**: " .. (c.isPk and "YES" or "NO"),
                "- **Foreign Key**: " .. (c.fkTable and (c.fkTable .. "." .. (c.fkColumn or "")) or "None"),
                "- **Comments**: " .. (c.comments ~= "" and c.comments or "*(none)*"),
              }, "\n"),
              ft = "markdown",
            },
          })
        end

        require("snacks").picker.pick({
          title = "󰠵 Columns (<Tab> multi, <CR> insert, <C-w> WHERE :bind)",
          items = items,
          format = "text",
          preview = "preview",
          confirm = function(p, item)
            local sel = p:selected({ fallback = true })
            p:close()
            local chosen = {}
            for _, s in ipairs(sel) do
              if s.col then table.insert(chosen, s.col) end
            end
            if #chosen == 0 and item and item.col then chosen = { item.col } end
            if #chosen > 0 then
              insert_at_cursor(table.concat(vim.tbl_map(format_col_expr, chosen), ", "), origin_win)
            end
          end,
          actions = {
            insert_where = function(p, item)
              local sel = p:selected({ fallback = true })
              p:close()
              local chosen = {}
              for _, s in ipairs(sel) do
                if s.col then table.insert(chosen, s.col) end
              end
              if #chosen == 0 and item and item.col then chosen = { item.col } end
              if #chosen > 0 then
                local preds = vim.tbl_map(function(c)
                  return string.format("%s = :%s", format_col_expr(c), c.name:lower())
                end, chosen)
                insert_at_cursor("WHERE " .. table.concat(preds, "\n  AND "), origin_win)
              end
            end,
          },
          win = {
            input = {
              keys = {
                ["<C-w>"] = { "insert_where", mode = { "i", "n" }, desc = "Insert WHERE :bind" },
              },
            },
          },
        })
        return
      end

      if use_telescope() then
        local pickers = require("telescope.pickers")
        local finders = require("telescope.finders")
        local conf = require("telescope.config").values
        local actions = require("telescope.actions")
        local action_state = require("telescope.actions.state")
        pickers.new(opts, {
          prompt_title = "SuperSql: Columns (<Tab> multi, <CR> insert, <C-w> WHERE :bind)",
          finder = finders.new_table({
            results = all_cols,
            entry_maker = function(c)
              local qual = c._alias or c.table
              local disp = string.format("%-32s %-18s", qual .. "." .. c.name, c.displayType or "")
              return { value = c, display = disp, ordinal = qual .. " " .. c.name }
            end,
          }),
          sorter = conf.generic_sorter(opts),
          attach_mappings = function(prompt_bufnr, map)
            local function collect()
              local p = action_state.get_current_picker(prompt_bufnr)
              local multi = p:get_multi_selection()
              if multi and #multi > 0 then return vim.tbl_map(function(e) return e.value end, multi) end
              local sel = action_state.get_selected_entry()
              return sel and { sel.value } or {}
            end
            actions.select_default:replace(function()
              local chosen = collect()
              actions.close(prompt_bufnr)
              if #chosen > 0 then insert_at_cursor(table.concat(vim.tbl_map(format_col_expr, chosen), ", "), origin_win) end
            end)
            map({ "i", "n" }, "<C-w>", function()
              local chosen = collect()
              actions.close(prompt_bufnr)
              if #chosen > 0 then
                local preds = vim.tbl_map(function(c) return string.format("%s = :%s", format_col_expr(c), c.name:lower()) end, chosen)
                insert_at_cursor("WHERE " .. table.concat(preds, "\n  AND "), origin_win)
              end
            end)
            return true
          end,
        }):find()
        return
      end

      vim.ui.select(all_cols, {
        prompt = "Select Column:",
        format_item = function(c) return string.format("%s.%s (%s)", c._alias or c.table, c.name, c.displayType or "") end,
      }, function(choice)
        if choice then insert_at_cursor(format_col_expr(choice), origin_win) end
      end)
    end

    for _, ref in ipairs(table_refs) do
      local sch = ref.schema or sess.schema
      local ckey = (sess.connection_id or sess.id) .. ":cols:" .. sch .. ":" .. ref.table
      cache.fetch(ckey, "catalog/columns", { sessionId = sess.id, schema = sch, table = ref.table }, function(_, cols)
        for _, c in ipairs(cols or {}) do
          local copy = vim.deepcopy(c)
          copy._alias = ref.alias
          table.insert(all_cols, copy)
        end
        remaining = remaining - 1
        if remaining == 0 then
          finish()
        end
      end)
    end
  end

  if opts.tables then
    open_with_tables(opts.tables)
    return
  end

  local buf_text = table.concat(vim.api.nvim_buf_get_lines(origin_buf, 0, -1, false), "\n")
  local pos = vim.api.nvim_win_get_cursor(origin_win)
  rpc.request("sql/prepare", {
    sql = buf_text,
    position = { line = pos[1] - 1, character = pos[2] },
  }, function(_, prep)
    open_with_tables((prep and prep.tables) or {})
  end)
end

--- 3. Table & View Picker (`<leader>Qt`) — 100% async with L1 cache & live column preview
function M.pick_table(opts)
  opts = opts or {}
  local origin_win = vim.api.nvim_get_current_win()
  local sess = active_session()
  if not sess then
    vim.notify("Attach a connection first (<leader>Qa)", vim.log.levels.WARN)
    return
  end

  local ckey = (sess.connection_id or sess.id) .. ":tables:" .. (sess.schema or "")
  cache.fetch(ckey, "catalog/tables", { sessionId = sess.id, schema = sess.schema, includeViews = true }, function(err, tables)
    if err then
      vim.notify("Failed to load tables: " .. (err.message or ""), vim.log.levels.ERROR)
      return
    end
    tables = tables or {}
    if #tables == 0 then
      vim.notify("No tables/views found in schema " .. (sess.schema or ""), vim.log.levels.INFO)
      return
    end

    if use_snacks() then
      local items = {}
      for _, t in ipairs(tables) do
        table.insert(items, {
          text = string.format("[%s] %s.%s%s", t.type, t.schema, t.name, t.numRows and (" (" .. tostring(t.numRows) .. " rows)") or ""),
          tbl = t,
        })
      end

      require("snacks").picker.pick({
        title = "󰓫 Tables (<CR> insert, <C-c> cols, <C-g> grid, <C-s> SELECT, <C-l> DDL)",
        items = items,
        format = "text",
        preview = function(ctx)
          local t = ctx.item and ctx.item.tbl
          if not t then return end
          snacks_md_preview(ctx, { string.format("# %s.%s (%s)", t.schema, t.name, t.type), "", "_Loading columns..._" })
          local col_key = (sess.connection_id or sess.id) .. ":cols:" .. t.schema .. ":" .. t.name
          cache.fetch(col_key, "catalog/columns", { sessionId = sess.id, schema = t.schema, table = t.name }, function(_, cols)
            local lines = {
              string.format("# %s.%s (%s)", t.schema, t.name, t.type),
              t.comments ~= "" and ("> " .. t.comments) or "",
              "",
              "| Column | Type | Keys | Nullable |",
              "| :--- | :--- | :--- | :--- |",
            }
            for _, c in ipairs(cols or {}) do
              local key = (c.isPk and "PK" or "") .. (c.fkTable and (" FK->" .. c.fkTable) or "")
              table.insert(lines, string.format("| `%s` | %s | %s | %s |", c.name, c.displayType or "", vim.trim(key), c.nullable and "YES" or "NO"))
            end
            pcall(snacks_md_preview, ctx, lines)
          end)
        end,
        confirm = function(p, item)
          p:close()
          if not item or not item.tbl then return end
          if opts.on_select then
            opts.on_select(item.tbl)
          else
            insert_at_cursor(item.tbl.name:lower(), origin_win)
          end
        end,
        actions = {
          drill_columns = function(p, item)
            p:close()
            if item and item.tbl then
              M.pick_columns({ tables = { { schema = item.tbl.schema, table = item.tbl.name } } })
            end
          end,
          query_grid = function(p, item)
            p:close()
            if item and item.tbl then
              require("super_sql").run_sql(statement.select_sample_sql(sess.dialect, item.tbl.schema, item.tbl.name, 100))
            end
          end,
          insert_select = function(p, item)
            p:close()
            if not item or not item.tbl then return end
            local t = item.tbl
            local col_key = (sess.connection_id or sess.id) .. ":cols:" .. t.schema .. ":" .. t.name
            cache.fetch(col_key, "catalog/columns", { sessionId = sess.id, schema = t.schema, table = t.name }, function(_, cols)
              local names = vim.tbl_map(function(c) return "    " .. c.name:lower() end, cols or {})
              local sql = "SELECT\n" .. table.concat(names, ",\n") .. "\nFROM " .. t.name:lower() .. "\n" .. statement.limit_clause(sess.dialect, 50) .. ";"
              insert_lines_below(sql, origin_win)
            end)
          end,
          open_ddl = function(p, item)
            p:close()
            if item and item.tbl then
              virtual_fs.open(sess.id, item.tbl.schema, item.tbl.type, item.tbl.name)
            end
          end,
        },
        win = {
          input = {
            keys = {
              ["<C-c>"] = { "drill_columns", mode = { "i", "n" }, desc = "Pick Columns" },
              ["<C-g>"] = { "query_grid", mode = { "i", "n" }, desc = "Open Data Grid" },
              ["<C-s>"] = { "insert_select", mode = { "i", "n" }, desc = "Insert SELECT" },
              ["<C-l>"] = { "open_ddl", mode = { "i", "n" }, desc = "Open DDL" },
            },
          },
        },
      })
      return
    end

    if use_telescope() then
      local pickers = require("telescope.pickers")
      local finders = require("telescope.finders")
      local conf = require("telescope.config").values
      local actions = require("telescope.actions")
      local action_state = require("telescope.actions.state")
      pickers.new(opts, {
        prompt_title = "SuperSql: Tables (<CR> insert, <C-c> columns, <C-g> data)",
        finder = finders.new_table({
          results = tables,
          entry_maker = function(t)
            return { value = t, display = string.format("[%s] %s.%s", t.type, t.schema, t.name), ordinal = t.schema .. "." .. t.name }
          end,
        }),
        sorter = conf.generic_sorter(opts),
        attach_mappings = function(prompt_bufnr, map)
          actions.select_default:replace(function()
            local sel = action_state.get_selected_entry()
            actions.close(prompt_bufnr)
            if not sel then return end
            if opts.on_select then opts.on_select(sel.value) else insert_at_cursor(sel.value.name:lower(), origin_win) end
          end)
          map({ "i", "n" }, "<C-c>", function()
            local sel = action_state.get_selected_entry()
            actions.close(prompt_bufnr)
            if sel then M.pick_columns({ tables = { { schema = sel.value.schema, table = sel.value.name } } }) end
          end)
          map({ "i", "n" }, "<C-g>", function()
            local sel = action_state.get_selected_entry()
            actions.close(prompt_bufnr)
            if sel then require("super_sql").run_sql(statement.select_sample_sql(sess.dialect, sel.value.schema, sel.value.name, 100)) end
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
      if opts.on_select then opts.on_select(choice) else insert_at_cursor(choice.name:lower(), origin_win) end
    end)
  end)
end

--- 4. All Schema Objects Picker (`<leader>Qf`) — 100% async
function M.pick_objects()
  local sess = active_session()
  if not sess then
    vim.notify("Attach a connection first (<leader>Qa)", vim.log.levels.WARN)
    return
  end
  local ckey = (sess.connection_id or sess.id) .. ":objects:" .. (sess.schema or "")
  cache.fetch(ckey, "catalog/objects", { sessionId = sess.id, schema = sess.schema }, function(err, objects)
    if err then
      vim.notify("Failed to list objects: " .. (err.message or ""), vim.log.levels.ERROR)
      return
    end
    objects = objects or {}
    local function open_obj(o)
      if o.type == "TABLE" then
        require("super_sql").run_sql(statement.select_sample_sql(sess.dialect, o.schema, o.name, 100))
      else
        virtual_fs.open(sess.id, o.schema, o.type, o.name)
      end
    end

    if use_snacks() then
      local items = {}
      for _, o in ipairs(objects) do
        local badge = o.status == "INVALID" and " [INVALID]" or ""
        table.insert(items, { text = string.format("[%-12s] %s.%s%s", o.type, o.schema, o.name, badge), obj = o })
      end
      require("snacks").picker.pick({
        title = "󰆼 Schema Objects (<CR> open / query)",
        items = items,
        format = "text",
        confirm = function(p, item)
          p:close()
          if item and item.obj then open_obj(item.obj) end
        end,
      })
      return
    end

    vim.ui.select(objects, {
      prompt = "Open Schema Object:",
      format_item = function(o) return string.format("[%s] %s.%s", o.type, o.schema, o.name) end,
    }, function(o) if o then open_obj(o) end end)
  end)
end

--- 5. SQL History Picker (`<leader>Qh`) — instant local JSONL + live syntax preview
function M.pick_history(opts)
  opts = opts or {}
  local origin_win = vim.api.nvim_get_current_win()
  local entries = history.list(250)
  if #entries == 0 then
    vim.notify("SQL history is empty", vim.log.levels.INFO)
    return
  end

  if use_snacks() then
    local items = {}
    for _, h in ipairs(entries) do
      local one_line = (h.sql or ""):gsub("%s+", " "):sub(1, 80)
      local status = h.ok and "✓" or "✗"
      table.insert(items, {
        text = string.format("%s [%s] %dms │ %s", status, h.connection or "?", h.elapsed_ms or 0, one_line),
        entry = h,
        preview = { text = h.sql or "", ft = "sql" },
      })
    end
    require("snacks").picker.pick({
      title = "󰋚 SQL History (<CR> insert, <C-x> execute)",
      items = items,
      format = "text",
      preview = "preview",
      confirm = function(p, item)
        p:close()
        if item and item.entry and item.entry.sql then
          insert_lines_below(item.entry.sql, origin_win)
        end
      end,
      actions = {
        execute_now = function(p, item)
          p:close()
          if item and item.entry and item.entry.sql then
            require("super_sql").run_sql(item.entry.sql)
          end
        end,
      },
      win = {
        input = {
          keys = {
            ["<C-x>"] = { "execute_now", mode = { "i", "n" }, desc = "Execute SQL" },
          },
        },
      },
    })
    return
  end

  vim.ui.select(entries, {
    prompt = "SQL History:",
    format_item = function(h) return (h.sql or ""):gsub("%s+", " "):sub(1, 90) end,
  }, function(choice)
    if choice and choice.sql then insert_lines_below(choice.sql, origin_win) end
  end)
end

--- 6. Snappy SQL IDE Action Hub (`<leader>Q?` / `:SuperSql hub`)
function M.hub()
  local actions_list = {
    { label = "󰍹  Open Snappy SQL IDE Workspace", cmd = "ide", key = "<leader>oi" },
    { label = "󰆼  Pick / Attach Oracle Connection", cmd = "pick connections", key = "<leader>oa" },
    { label = "󰓫  Pick Table / View (live columns preview)", cmd = "pick tables", key = "<leader>ot" },
    { label = "󰠵  Multi-Select Columns for Active Query", cmd = "pick columns", key = "<leader>ok" },
    { label = "󰈞  Find Any Schema Object (PL/SQL, Views, Tables)", cmd = "pick objects", key = "<leader>of" },
    { label = "󰐊  Run SQL Statement Under Cursor (ends with ;)", cmd = "run", key = "<C-CR> / <leader>or" },
    { label = "󰐌  Run Full Buffer as Script", cmd = "run-script", key = "<leader>os" },
    { label = "󰙨  Explain Plan (with :diffsplit baseline)", cmd = "explain", key = "<leader>oe" },
    { label = "󰋚  Search SQL Execution History", cmd = "history", key = "<leader>oh" },
    { label = "󰱼  Grep Oracle PL/SQL Source (ALL_SOURCE)", cmd = "search-source", key = ":SuperSql search-source" },
    { label = "󰀨  List & Fix Invalid Objects", cmd = "invalid-objects", key = ":SuperSql invalid-objects" },
    { label = "󰙅  Generate Mermaid ERD from Foreign Keys", cmd = "erd", key = ":SuperSql erd" },
    { label = "󰌆  Encrypted Password Vault Status", cmd = "vault status", key = ":SuperSql vault status" },
    { label = "󰐕  Add New Oracle Connection (Encrypted Vault)", cmd = "connection add", key = ":SuperSql connection add" },
    { label = "󰋺  Import ~/.DBTools/connections.json", cmd = "connection import-dbtools", key = ":SuperSql connection import-dbtools" },
    { label = "󰓩  Open Active ResultSet in super-datatables.nvim", cmd = "datatables", key = "<leader>od" },
    { label = "󰚩  Send Query / Error / DDL / Plan to super-harness", cmd = "send-agent", key = "<leader>op" },
  }

  local function run_item(a)
    require("super_sql").command(vim.split(a.cmd, "%s+"))
  end

  if use_snacks() then
    local items = vim.tbl_map(function(a)
      return { text = string.format("%-54s %s", a.label, a.key), action = a }
    end, actions_list)
    require("snacks").picker.pick({
      title = "󰆼 SuperSql IDE Hub",
      items = items,
      format = "text",
      layout = { preset = "select" },
      confirm = function(p, item)
        p:close()
        if item and item.action then run_item(item.action) end
      end,
    })
    return
  end

  vim.ui.select(actions_list, {
    prompt = "SuperSql IDE Hub:",
    format_item = function(a) return string.format("%s  (%s)", a.label, a.key) end,
  }, function(choice)
    if choice then run_item(choice) end
  end)
end

return M
