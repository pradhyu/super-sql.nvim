--- Ultra-fast pure-Lua Oracle SQL & PL/SQL statement splitter (< 0.2ms on typical buffers).
--- Powers the clickable `▶` Play Button gutter and instant cursor-statement execution (`;`-terminated
--- SQL statements and `/`-terminated PL/SQL blocks, respecting comments, strings, and q'[...]' quotes).

local M = {}

local Q_CLOSE = { ["["] = "]", ["("] = ")", ["{"] = "}", ["<"] = ">" }

local function build_line_starts(text)
  local starts = { 1 }
  local pos = 1
  while true do
    local nl = text:find("\n", pos, true)
    if not nl then break end
    table.insert(starts, nl + 1)
    pos = nl + 1
  end
  return starts
end

local function offset_to_pos(line_starts, offset)
  local lo, hi = 1, #line_starts
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    if line_starts[mid] <= offset then
      lo = mid + 1
    else
      hi = mid - 1
    end
  end
  local line_idx = math.max(1, hi)
  return line_idx - 1, math.max(0, offset - line_starts[line_idx])
end

local function skip_leading_ws_and_comments(text, i, n)
  while i <= n do
    local b = text:byte(i)
    if b == 32 or b == 9 or b == 10 or b == 13 then
      i = i + 1
    elseif text:sub(i, i + 1) == "--" then
      local nl = text:find("\n", i + 2, true)
      i = nl and (nl + 1) or (n + 1)
    elseif text:sub(i, i + 1) == "/*" then
      local close = text:find("*/", i + 2, true)
      i = close and (close + 2) or (n + 1)
    else
      break
    end
  end
  return i
end

local function is_plsql_header(code)
  local head = code:sub(1, 160):upper():gsub("%s+", " ")
  if head:match("^DECLARE%f[%W]") or head:match("^BEGIN%f[%W]") then
    return true
  end
  if head:match("^CREATE%s+OR%s+REPLACE%s+PROCEDURE%f[%W]")
    or head:match("^CREATE%s+OR%s+REPLACE%s+FUNCTION%f[%W]")
    or head:match("^CREATE%s+OR%s+REPLACE%s+PACKAGE%f[%W]")
    or head:match("^CREATE%s+OR%s+REPLACE%s+TRIGGER%f[%W]")
    or head:match("^CREATE%s+OR%s+REPLACE%s+TYPE%f[%W]")
    or head:match("^CREATE%s+PROCEDURE%f[%W]")
    or head:match("^CREATE%s+FUNCTION%f[%W]")
    or head:match("^CREATE%s+PACKAGE%f[%W]")
    or head:match("^CREATE%s+TRIGGER%f[%W]")
    or head:match("^CREATE%s+TYPE%f[%W]")
  then
    return true
  end
  return false
end

local function classify(code)
  local head = code:sub(1, 80):upper():gsub("%s+", " ")
  if is_plsql_header(code) then return "plsql" end
  if head:match("^SELECT%f[%W]") or head:match("^WITH%f[%W]") then return "query" end
  if head:match("^INSERT%f[%W]") or head:match("^UPDATE%f[%W]") or head:match("^DELETE%f[%W]") or head:match("^MERGE%f[%W]") then return "dml" end
  if head:match("^COMMIT%f[%W]") or head:match("^ROLLBACK%f[%W]") or head:match("^SAVEPOINT%f[%W]") then return "transaction-control" end
  if head:match("^CREATE%f[%W]") or head:match("^ALTER%f[%W]") or head:match("^DROP%f[%W]") or head:match("^TRUNCATE%f[%W]") or head:match("^GRANT%f[%W]") then return "ddl" end
  return "other"
end

--- Split a SQL/PLSQL script into exact 0-based statement spans.
---@param text string
---@return table[] spans
function M.split_statements(text)
  local n = #text
  if n == 0 then return {} end
  local line_starts = build_line_starts(text)
  local spans = {}
  local i = 1

  local function push(code_start, raw_end)
    -- Trim trailing whitespace
    local e = raw_end
    while e >= code_start do
      local b = text:byte(e)
      if b == 32 or b == 9 or b == 10 or b == 13 then
        e = e - 1
      else
        break
      end
    end
    if code_start > e then return end
    local chunk = text:sub(code_start, e)
    local sl, sc = offset_to_pos(line_starts, code_start)
    local el, ec = offset_to_pos(line_starts, e)
    table.insert(spans, {
      text = chunk,
      start_offset = code_start,
      end_offset = e,
      start_line = sl,
      start_col = sc,
      end_line = el,
      end_col = ec,
      statement_type = classify(chunk),
    })
  end

  while i <= n do
    local code_start = skip_leading_ws_and_comments(text, i, n)
    if code_start > n then break end

    -- Skip standalone `/`
    if text:sub(code_start, code_start) == "/" then
      local nl = text:find("\n", code_start, true)
      local rest = text:sub(code_start + 1, nl and (nl - 1) or n)
      if rest:match("^%s*$") then
        i = nl and (nl + 1) or (n + 1)
        goto continue
      end
    end

    local is_plsql = is_plsql_header(text:sub(code_start, math.min(n, code_start + 180)))
    i = code_start
    local terminated = false

    while i <= n do
      local ch = text:sub(i, i)
      -- Line comment
      if ch == "-" and text:sub(i, i + 1) == "--" then
        local nl = text:find("\n", i + 2, true)
        i = nl and (nl + 1) or (n + 1)
      -- Block comment
      elseif ch == "/" and text:sub(i, i + 1) == "/*" then
        local close = text:find("*/", i + 2, true)
        i = close and (close + 2) or (n + 1)
      -- Oracle q'[...]' alternative quote
      elseif (ch == "q" or ch == "Q") and text:sub(i + 1, i + 1) == "'" and i + 2 <= n then
        local d = text:sub(i + 2, i + 2)
        local cd = Q_CLOSE[d] or d
        local end_q = text:find(cd .. "'", i + 3, true)
        i = end_q and (end_q + 2) or (n + 1)
      -- Single-quoted string
      elseif ch == "'" then
        i = i + 1
        while i <= n do
          if text:sub(i, i) == "'" then
            if text:sub(i + 1, i + 1) == "'" then
              i = i + 2
            else
              i = i + 1
              break
            end
          else
            i = i + 1
          end
        end
      -- Double-quoted identifier
      elseif ch == '"' then
        i = i + 1
        while i <= n and text:sub(i, i) ~= '"' do
          i = i + 1
        end
        i = i + 1
      -- Standalone `/` on its own line terminates PL/SQL (or SQL)
      elseif ch == "/" and (i == 1 or text:sub(i - 1, i - 1) == "\n") then
        local nl = text:find("\n", i + 1, true)
        local rest = text:sub(i + 1, nl and (nl - 1) or n)
        if rest:match("^%s*$") then
          push(code_start, i - 1)
          i = nl and (nl + 1) or (n + 1)
          terminated = true
          break
        else
          i = i + 1
        end
      -- Semicolon terminates non-PL/SQL statement
      elseif ch == ";" and not is_plsql then
        push(code_start, i - 1)
        i = i + 1
        terminated = true
        break
      else
        i = i + 1
      end
    end

    if not terminated then
      push(code_start, n)
    end
    ::continue::
  end

  return spans
end

--- Find the statement under (or immediately enclosing) 0-based `row` in `bufnr`.
---@param bufnr integer
---@param row_0based integer
---@return table|nil span, table[] all_spans
function M.at_line(bufnr, row_0based)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local spans = M.split_statements(table.concat(lines, "\n"))
  if #spans == 0 then
    return nil, spans
  end
  for _, sp in ipairs(spans) do
    if row_0based >= sp.start_line and row_0based <= sp.end_line then
      return sp, spans
    end
  end
  -- If cursor is on a comment/blank line immediately above a statement, pick the next statement; else nearest previous
  local best_prev
  for _, sp in ipairs(spans) do
    if sp.start_line > row_0based then
      return sp, spans
    end
    best_prev = sp
  end
  return best_prev or spans[1], spans
end

--- Short uppercase badge for a database dialect (`ORA`, `PG`, `MYSQL`, `SQLITE`).
---@param dialect? string
---@return string
function M.dialect_badge(dialect)
  local d = tostring(dialect or "oracle"):lower()
  if d == "postgres" or d == "postgresql" or d == "pg" then return "PG" end
  if d == "mysql" or d == "mariadb" then return "MYSQL" end
  if d == "sqlite" or d == "sqlite3" then return "SQLITE" end
  return "ORA"
end

--- Dialect-aware row-limit clause (`FETCH FIRST N ROWS ONLY` on Oracle, `LIMIT N` on PG/MySQL/SQLite).
---@param dialect? string
---@param limit? integer
---@return string
function M.limit_clause(dialect, limit)
  limit = tonumber(limit) or 100
  local d = tostring(dialect or "oracle"):lower()
  if d == "oracle" then
    return string.format("FETCH FIRST %d ROWS ONLY", limit)
  end
  return string.format("LIMIT %d", limit)
end

--- Dialect-aware `SELECT *` sample query for a table/view.
---@param dialect? string
---@param schema? string
---@param table_name string
---@param limit? integer
---@return string
function M.select_sample_sql(dialect, schema, table_name, limit)
  limit = tonumber(limit) or 100
  local d = tostring(dialect or "oracle"):lower()
  local target
  if d == "sqlite" or d == "sqlite3" then
    target = string.format('"%s"', tostring(table_name):gsub('"', '""'))
  elseif d == "mysql" or d == "mariadb" then
    if schema and schema ~= "" then
      target = string.format("`%s`.`%s`", schema, table_name)
    else
      target = string.format("`%s`", table_name)
    end
  else
    target = (schema and schema ~= "") and (schema .. "." .. table_name) or table_name
  end
  return string.format("SELECT * FROM %s %s", target, M.limit_clause(d, limit))
end

return M
