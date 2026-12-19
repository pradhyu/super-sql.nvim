--- Oracle SQL Developer `.sqlnb` Notebook Support (100% compatible with VS Code SQL Notebooks 25.2+).
--- Opens `.sqlnb` JSON files as clean native Markdown buffers with fenced ```sql cells,
--- clickable `▶` Play Buttons on every SQL cell, inline collapsible outcomes right under each cell,
--- `:SuperSql notebook run-all`, `:SuperSql notebook add-cell`, and clean `:w` JSON round-trip!

local inline_result = require("super_sql.ui.inline_result")
local highlights = require("super_sql.ui.highlights")

local M = {}

local nb_ns = vim.api.nvim_create_namespace("super_sql_notebook")
local nb_meta = {} -- bufnr -> { metadata = table, cells_meta = table }

--- Parse an Oracle SQL Developer `.sqlnb` JSON string into Markdown buffer lines + metadata.
---@param raw_json string
---@return string[] lines, table metadata
function M.parse_sqlnb(raw_json)
  local ok, data = pcall(vim.json.decode, raw_json)
  if not ok or type(data) ~= "table" then
    return { "# New Oracle SQL Notebook", "", "```sql", "SELECT 1 FROM DUAL;", "```" }, {}
  end
  local cells = data.cells or {}
  local lines = {}
  local meta = data.metadata or {}

  if meta.connectionName and meta.connectionName ~= "" then
    table.insert(lines, "<!-- @connection: " .. meta.connectionName .. " -->")
    table.insert(lines, "")
  end

  for idx, cell in ipairs(cells) do
    local kind = cell.kind
    local lang = (cell.languageId or "sql"):lower()
    local val = (cell.value or ""):gsub("\r\n", "\n")
    local is_code = (kind == 2 or kind == "code" or kind == "sql" or lang == "sql" or lang == "oracle-sql" or lang == "plsql")
    if kind == 1 or kind == "markdown" or kind == "markup" then
      is_code = false
    end

    if idx > 1 then
      table.insert(lines, "")
    end

    if is_code then
      local fence_lang = (lang == "plsql") and "plsql" or "sql"
      table.insert(lines, "```" .. fence_lang)
      for _, l in ipairs(vim.split(val, "\n", { plain = true })) do
        table.insert(lines, l)
      end
      table.insert(lines, "```")
    else
      for _, l in ipairs(vim.split(val, "\n", { plain = true })) do
        table.insert(lines, l)
      end
    end
  end

  if #lines == 0 then
    lines = { "# Oracle SQL Notebook", "", "```sql", "SELECT SYSTIMESTAMP FROM DUAL;", "```" }
  end
  return lines, meta
end

--- Extract all fenced SQL/PLSQL cells from a Markdown / `.sqlnb` buffer (0-based line indices).
---@param lines string[]
---@return table[] cells { index, lang, start_line (code start), end_line (code end), fence_start, fence_end, sql }
function M.extract_code_cells(lines)
  local cells = {}
  local in_cell = false
  local cur
  for i, line in ipairs(lines) do
    local row0 = i - 1
    if not in_cell then
      local lang = line:match("^%s*```%s*(sql|plsql|oracle%-sql)%s*$")
        or line:match("^%s*```%s*(sql)%s*$")
        or line:match("^%s*```%s*(plsql)%s*$")
        or line:match("^%s*```%s*(oracle%-sql)%s*$")
      if lang then
        in_cell = true
        cur = {
          index = #cells + 1,
          lang = lang,
          fence_start = row0,
          start_line = row0 + 1,
          code_lines = {},
        }
      end
    else
      if line:match("^%s*```%s*$") then
        cur.fence_end = row0
        cur.end_line = math.max(cur.start_line, row0 - 1)
        cur.sql = vim.trim(table.concat(cur.code_lines, "\n"))
        table.insert(cells, cur)
        in_cell = false
        cur = nil
      else
        table.insert(cur.code_lines, line)
      end
    end
  end
  return cells
end

--- Serialize Markdown buffer lines back to VS Code Oracle SQL Developer `.sqlnb` JSON format.
---@param lines string[]
---@param existing_meta? table
---@return string json_text
function M.serialize_sqlnb(lines, existing_meta)
  local meta = vim.deepcopy(existing_meta or {})
  local cells = {}
  local md_buf = {}
  local in_code = false
  local code_lang = "oracle-sql"
  local code_buf = {}

  local function flush_md()
    local txt = vim.trim(table.concat(md_buf, "\n"))
    if txt ~= "" then
      table.insert(cells, { kind = 1, value = txt, languageId = "markdown" })
    end
    md_buf = {}
  end

  for _, line in ipairs(lines) do
    local conn = line:match("^%s*<!%-%-%s*@connection:%s*(.-)%s*%-%->%s*$")
    if conn and conn ~= "" then
      meta.connectionName = conn
    elseif not in_code then
      local lang = line:match("^%s*```%s*(sql)%s*$")
        or line:match("^%s*```%s*(plsql)%s*$")
        or line:match("^%s*```%s*(oracle%-sql)%s*$")
      if lang then
        flush_md()
        in_code = true
        code_lang = (lang == "plsql") and "plsql" or "oracle-sql"
        code_buf = {}
      else
        table.insert(md_buf, line)
      end
    else
      if line:match("^%s*```%s*$") then
        table.insert(cells, {
          kind = 2,
          value = table.concat(code_buf, "\n"),
          languageId = code_lang,
        })
        in_code = false
        code_buf = {}
      else
        table.insert(code_buf, line)
      end
    end
  end
  if in_code and #code_buf > 0 then
    table.insert(cells, { kind = 2, value = table.concat(code_buf, "\n"), languageId = code_lang })
  else
    flush_md()
  end

  local payload = {
    cells = cells,
    metadata = meta,
  }
  -- Pretty-format JSON via python3 json.tool if available, fallback to vim.json.encode
  local raw = vim.json.encode(payload)
  local ok_py, res = pcall(function()
    return vim.system({ "python3", "-m", "json.tool", "--indent", "2" }, { stdin = raw, text = true }):wait()
  end)
  if ok_py and res and res.code == 0 and res.stdout and res.stdout ~= "" then
    return res.stdout
  end
  return raw
end

--- Find the SQL code cell enclosing 0-based `row`.
function M.cell_at_line(bufnr, row_0based)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local cells = M.extract_code_cells(lines)
  for _, c in ipairs(cells) do
    if row_0based >= c.fence_start and row_0based <= c.fence_end then
      return c, cells
    end
  end
  return nil, cells
end

--- Render `▶` Play Button gutter signs and cell headers on every SQL cell in a notebook buffer.
function M.refresh_decorations(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  highlights.setup()
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local cells = M.extract_code_cells(lines)
  vim.api.nvim_buf_clear_namespace(bufnr, nb_ns, 0, -1)
  for _, c in ipairs(cells) do
    pcall(vim.api.nvim_buf_set_extmark, bufnr, nb_ns, c.fence_start, 0, {
      sign_text = "▶",
      sign_hl_group = "SuperSqlPlaySign",
      virt_text = { { string.format("  󰆼 Cell #%d  [Click ▶ / <C-CR> / <leader>or Run]", c.index), "SuperSqlNavHint" } },
      virt_text_pos = "eol",
      priority = 30,
    })
  end
end

--- Run a specific SQL cell in a `.sqlnb` / Markdown notebook, displaying inline collapsible output under the cell!
function M.run_cell(bufnr, cell)
  if not cell or not cell.sql or cell.sql == "" then
    vim.notify("Empty SQL cell", vim.log.levels.WARN)
    return
  end
  local supersql = require("super_sql")
  -- Strip trailing semicolon for single SQL queries (keep for PL/SQL)
  local sql = cell.sql
  if not sql:upper():match("^%s*DECLARE") and not sql:upper():match("^%s*BEGIN") then
    sql = sql:gsub(";%s*$", "")
  end
  supersql.run_sql(sql, bufnr, cell.fence_start, cell.fence_end)
end

--- Run ALL SQL cells in the current `.sqlnb` / Markdown notebook sequentially!
function M.run_all(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local cells = M.extract_code_cells(lines)
  if #cells == 0 then
    vim.notify("No SQL cells found in notebook", vim.log.levels.INFO)
    return
  end
  vim.notify(string.format("Running %d SQL notebook cell(s)...", #cells), vim.log.levels.INFO)
  for _, c in ipairs(cells) do
    M.run_cell(bufnr, c)
  end
end

--- Append a new SQL or Markdown cell below the cursor in a notebook buffer.
function M.add_cell(kind)
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local block
  if kind == "md" or kind == "markdown" then
    block = { "", "## Section Title", "", "Describe your query notes here." }
  else
    block = { "", "```sql", "SELECT * FROM dual;", "```" }
  end
  vim.api.nvim_buf_set_lines(0, row, row, false, block)
  vim.api.nvim_win_set_cursor(0, { row + 3, 0 })
  M.refresh_decorations(vim.api.nvim_get_current_buf())
end

function M.is_notebook_buf(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(bufnr)
  return name:match("%.sqlnb$") ~= nil or vim.b[bufnr].supersql_notebook == true
end

function M.attach_buffer(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  vim.b[bufnr].supersql_notebook = true
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(w) == bufnr and vim.wo[w].signcolumn == "no" then
      vim.wo[w].signcolumn = "yes"
    end
  end

  local grp = vim.api.nvim_create_augroup("SuperSqlNotebook_" .. bufnr, { clear = true })
  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "BufEnter" }, {
    group = grp,
    buffer = bufnr,
    callback = function()
      M.refresh_decorations(bufnr)
    end,
  })

  vim.keymap.set({ "n", "i" }, "<C-CR>", function()
    if vim.fn.mode() == "i" then vim.cmd("stopinsert") end
    local cell = M.cell_at_line(bufnr, vim.api.nvim_win_get_cursor(0)[1] - 1)
    if cell then M.run_cell(bufnr, cell) end
  end, { buffer = bufnr, silent = true, desc = "SuperSql Notebook: Run SQL cell" })

  vim.keymap.set("n", "<LeftMouse>", function()
    local m = vim.fn.getmousepos()
    if m.winid > 0 and vim.api.nvim_win_get_buf(m.winid) == bufnr and m.line >= 1 then
      local winfo = vim.fn.getwininfo(m.winid)[1]
      local textoff = winfo and winfo.textoff or 0
      if m.wincol <= textoff then
        local cell = M.cell_at_line(bufnr, m.line - 1)
        if cell and cell.fence_start == m.line - 1 then
          vim.api.nvim_set_current_win(m.winid)
          vim.api.nvim_win_set_cursor(m.winid, { m.line, 0 })
          M.run_cell(bufnr, cell)
          return
        end
      end
    end
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<LeftMouse>", true, false, true), "n", false)
  end, { buffer = bufnr, silent = true, desc = "SuperSql Notebook: Click ▶ gutter to run cell" })

  M.refresh_decorations(bufnr)
end

function M.setup()
  local grp = vim.api.nvim_create_augroup("SuperSqlSqlnb", { clear = true })

  vim.api.nvim_create_autocmd("BufReadCmd", {
    group = grp,
    pattern = "*.sqlnb",
    callback = function(ev)
      local bufnr = ev.buf
      local path = ev.match
      local raw = ""
      if vim.fn.filereadable(path) == 1 then
        raw = table.concat(vim.fn.readfile(path), "\n")
      end
      local lines, meta = M.parse_sqlnb(raw)
      nb_meta[bufnr] = { metadata = meta }
      vim.bo[bufnr].buftype = "acwrite"
      vim.bo[bufnr].filetype = "markdown"
      vim.bo[bufnr].modifiable = true
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
      vim.bo[bufnr].modified = false
      M.attach_buffer(bufnr)
    end,
  })

  vim.api.nvim_create_autocmd("BufWriteCmd", {
    group = grp,
    pattern = "*.sqlnb",
    callback = function(ev)
      local bufnr = ev.buf
      local path = ev.match
      local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
      local existing = nb_meta[bufnr] and nb_meta[bufnr].metadata or {}
      local ws = require("super_sql.core.state").get_worksheet(bufnr)
      if ws and ws.connection_name then
        existing.connectionName = ws.connection_name
      end
      local json_str = M.serialize_sqlnb(lines, existing)
      local f = io.open(path, "w")
      if not f then
        vim.notify("super-sql: failed to write " .. path, vim.log.levels.ERROR)
        return
      end
      f:write(json_str)
      f:close()
      vim.bo[bufnr].modified = false
      vim.notify("Saved Oracle SQL Notebook: " .. vim.fn.fnamemodify(path, ":t"), vim.log.levels.INFO)
    end,
  })
end

return M
