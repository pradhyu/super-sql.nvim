--- Interactive Bind Variable & Substitution Prompt (honors EchoMode.HIDDEN & session memory).

local state = require("super_sql.core.state")

local M = {}

---@param prep SuperSqlPrepareResponse
---@param cb fun(binds: SuperSqlBindVariable[], substs: table<string, string>)
function M.prompt(prep, cb)
  local binds = vim.deepcopy(prep.binds or {})
  local substs_raw = prep.substitutions or {}

  -- Resolve substitutions first
  local subst_values = {}
  for _, s in ipairs(substs_raw) do
    local key = s.name:upper()
    if s.kind == "DEFINED" and s.value ~= nil then
      subst_values[s.name] = s.value
      state.subst_memory[key] = s.value
    else
      local prev = state.subst_memory[key] or s.defaultValue or ""
      local label = s.prompt or ("&" .. s.name .. (prev ~= "" and (" [" .. prev .. "]") or "") .. ": ")
      local val
      if s.echoMode == "HIDDEN" then
        val = vim.fn.inputsecret(label)
      else
        val = vim.fn.input(label, prev)
      end
      if val == "" and prev ~= "" then
        val = prev
      end
      subst_values[s.name] = val
      if s.echoMode ~= "HIDDEN" then
        state.subst_memory[key] = val
      end
    end
  end

  -- Prompt binds sequentially with remembered values/types
  for _, b in ipairs(binds) do
    local key = b.name:upper()
    local mem = state.bind_memory[key] or {}
    local default_val = mem.value or b.value or ""
    local default_type = mem.dataType or b.dataType or "VARCHAR2"
    local val = vim.fn.input(string.format(":%s (%s) = ", b.name, default_type), tostring(default_val))
    b.value = val
    b.dataType = default_type
    b.mode = mem.mode or b.mode or "IN"
    state.bind_memory[key] = { value = val, dataType = b.dataType, mode = b.mode }
  end

  cb(binds, subst_values)
end

return M
