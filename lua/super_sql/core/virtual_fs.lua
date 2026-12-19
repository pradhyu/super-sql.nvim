--- Live `supersql://` virtual PL/SQL & DDL buffer filesystem (`BufReadCmd` / `BufWriteCmd`).
--- URI format: supersql://<session_id>/<SCHEMA>/<OBJECT_TYPE>/<OBJECT_NAME>.<ext>

local rpc = require("super_sql.rpc.client")
local state = require("super_sql.core.state")
local diagnostics = require("super_sql.lsp.diagnostics")

local M = {}

local EXT_MAP = {
  PACKAGE = "pks",
  PACKAGE_BODY = "pkb",
  PROCEDURE = "prc",
  FUNCTION = "fnc",
  TRIGGER = "trg",
  VIEW = "sql",
  TABLE = "sql",
  TYPE = "tps",
  TYPE_BODY = "tpb",
}

---@param uri string
---@return table|nil
function M.parse_uri(uri)
  local session_id, schema, obj_type, name_ext = uri:match("^supersql://([^/]+)/([^/]+)/([^/]+)/(.+)$")
  if not session_id then
    return nil
  end
  local obj_name = name_ext:gsub("%.[^%.]+$", "")
  return {
    session_id = session_id,
    schema = schema,
    object_type = obj_type,
    object_name = obj_name,
  }
end

---@param session_id string
---@param schema string
---@param object_type string
---@param object_name string
---@return string
function M.build_uri(session_id, schema, object_type, object_name)
  local norm_type = object_type:upper():gsub("%s+", "_")
  local ext = EXT_MAP[norm_type] or "sql"
  return string.format("supersql://%s/%s/%s/%s.%s", session_id, schema:upper(), norm_type, object_name:upper(), ext)
end

---@param session_id string
---@param schema string
---@param object_type string
---@param object_name string
function M.open(session_id, schema, object_type, object_name)
  local uri = M.build_uri(session_id, schema, object_type, object_name)
  vim.cmd("edit " .. vim.fn.fnameescape(uri))
end

function M.setup()
  local group = vim.api.nvim_create_augroup("SuperSqlVirtualFs", { clear = true })

  vim.api.nvim_create_autocmd("BufReadCmd", {
    group = group,
    pattern = "supersql://*",
    callback = function(ev)
      local info = M.parse_uri(ev.match)
      if not info then
        return
      end
      local bufnr = ev.buf
      vim.bo[bufnr].buftype = "acwrite"
      vim.bo[bufnr].swapfile = false
      vim.bo[bufnr].filetype = "sql"

      rpc.request("catalog/source", {
        sessionId = info.session_id,
        schema = info.schema,
        objectType = info.object_type,
        objectName = info.object_name,
      }, function(err, res)
        if err or not res then
          vim.notify("super-sql: failed to load " .. ev.match .. ": " .. (err and err.message or "unknown"), vim.log.levels.ERROR)
          return
        end
        if not vim.api.nvim_buf_is_valid(bufnr) then
          return
        end
        local lines = vim.split(res.source or "", "\n", { plain = true })
        vim.bo[bufnr].modifiable = true
        vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
        vim.bo[bufnr].modified = false
        diagnostics.set_compiler_errors(bufnr, res.diagnostics or {})

        local sess = state.sessions[info.session_id]
        if sess then
          state.set_worksheet(bufnr, {
            bufnr = bufnr,
            session_id = sess.id,
            connection_id = sess.connection_id,
            connection_name = sess.connection_name,
            env = sess.env,
            read_only = sess.read_only,
            schema = info.schema,
          })
        end
      end)
    end,
  })

  vim.api.nvim_create_autocmd("BufWriteCmd", {
    group = group,
    pattern = "supersql://*",
    callback = function(ev)
      local info = M.parse_uri(ev.match)
      if not info then
        return
      end
      local bufnr = ev.buf
      local src = table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
      rpc.request("object/compile", {
        sessionId = info.session_id,
        schema = info.schema,
        objectType = info.object_type,
        objectName = info.object_name,
        source = src,
      }, function(err, res)
        if err or not res then
          vim.notify("super-sql compile failed: " .. (err and err.message or "unknown"), vim.log.levels.ERROR)
          return
        end
        local diags = res.diagnostics or {}
        diagnostics.set_compiler_errors(bufnr, diags)
        if res.execution and res.execution.error then
          diagnostics.set_execution_error(bufnr, res.execution.error, 0)
          vim.notify("Compile error: " .. res.execution.error.message, vim.log.levels.ERROR)
          return
        end
        if vim.api.nvim_buf_is_valid(bufnr) then
          vim.bo[bufnr].modified = false
        end
        if #diags > 0 then
          vim.notify(string.format("Compiled %s.%s with %d diagnostic(s)", info.schema, info.object_name, #diags), vim.log.levels.WARN)
        else
          vim.notify(string.format("Compiled %s.%s successfully", info.schema, info.object_name), vim.log.levels.INFO)
        end
      end)
    end,
  })
end

return M
