--- Telescope extension: `:Telescope super_sql [connections|tables|columns|objects|history]`

local ok, telescope = pcall(require, "telescope")
if not ok then
  return {}
end

local picker = require("super_sql.ui.picker")

return telescope.register_extension({
  exports = {
    super_sql = picker.pick_table,
    connections = picker.pick_connection,
    tables = picker.pick_table,
    columns = picker.pick_columns,
    objects = picker.pick_objects,
    history = picker.pick_history,
  },
})
