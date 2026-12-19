return {
  renderers = {
    directory = {
      { "indent" },
      { "icon" },
      { "name" },
    },
    file = {
      { "indent" },
      { "icon" },
      { "name" },
    },
  },
  window = {
    mappings = {
      ["<cr>"] = "open",
      ["l"] = "open",
      ["g"] = "query_table",
      ["c"] = "pick_columns",
      ["i"] = "insert_name",
      ["L"] = "open_ddl",
      ["R"] = "refresh",
    },
  },
}
