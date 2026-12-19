--- Theme-adapted highlight palette for super-sql.nvim DataTable Viewer.
--- Provides 10-color Rainbow Columns, subtle Zebra Row Banding (alpha-blended with Normal bg),
--- 5-level Numeric Heatmaps, Header/Border accents, and <NULL> dimming.

local M = {}

M.num_rainbow = 10
M._initialized = false

local DARK_RAINBOW = {
  "#7aa2f7", -- 1: Sky Blue
  "#9ece6a", -- 2: Emerald Green
  "#ff9e64", -- 3: Tangerine Orange
  "#2ac3de", -- 4: Cyan Teal
  "#bb9af7", -- 5: Lavender Purple
  "#e0af68", -- 6: Amber Gold
  "#f7768e", -- 7: Coral Rose
  "#7dcfff", -- 8: Ice Aqua
  "#f5c2e7", -- 9: Orchid Pink
  "#73daca", -- 10: Mint Seafoam
}

local LIGHT_RAINBOW = {
  "#1d4ed8", -- 1: Royal Blue
  "#15803d", -- 2: Forest Green
  "#c2410c", -- 3: Burnt Orange
  "#0e7490", -- 4: Deep Cyan
  "#7e22ce", -- 5: Deep Violet
  "#b45309", -- 6: Warm Amber
  "#be123c", -- 7: Crimson
  "#0284c7", -- 8: Cerulean
  "#db2777", -- 9: Magenta
  "#0f766e", -- 10: Teal
}

local DARK_HEAT = { "#2a4365", "#2c5282", "#2f855a", "#b7791f", "#c53030" }
local LIGHT_HEAT = { "#dbeafe", "#bfdbfe", "#bbf7d0", "#fef08a", "#fecaca" }

local function int_to_hex(n)
  if type(n) ~= "number" then return nil end
  return string.format("#%06x", bit.band(n, 0xffffff))
end

local function hex_to_rgb(hex)
  hex = (hex or ""):gsub("^#", "")
  if #hex ~= 6 then return nil end
  return tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16)
end

local function blend(fg_hex, bg_hex, alpha)
  local r1, g1, b1 = hex_to_rgb(fg_hex)
  local r2, g2, b2 = hex_to_rgb(bg_hex)
  if not r1 or not r2 then return bg_hex end
  local function clamp(v) return math.max(0, math.min(255, math.floor(v + 0.5))) end
  return string.format(
    "#%02x%02x%02x",
    clamp(r1 * alpha + r2 * (1 - alpha)),
    clamp(g1 * alpha + g2 * (1 - alpha)),
    clamp(b1 * alpha + b2 * (1 - alpha))
  )
end

function M.setup()
  local is_light = vim.o.background == "light"
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  local bg_hex = int_to_hex(normal.bg) or (is_light and "#ffffff" or "#1a1b26")
  local fg_hex = int_to_hex(normal.fg) or (is_light and "#1f2937" or "#c0caf5")

  local zebra_bg = blend(fg_hex, bg_hex, is_light and 0.05 or 0.06)
  local header_bg = blend(is_light and "#1d4ed8" or "#7aa2f7", bg_hex, is_light and 0.12 or 0.16)
  local border_fg = blend(fg_hex, bg_hex, 0.35)
  local null_fg = blend(fg_hex, bg_hex, 0.42)

  vim.api.nvim_set_hl(0, "SuperSqlGridBorder", { fg = border_fg })
  vim.api.nvim_set_hl(0, "SuperSqlGridHeader", { fg = fg_hex, bg = header_bg, bold = true })
  vim.api.nvim_set_hl(0, "SuperSqlGridZebra", { bg = zebra_bg })
  vim.api.nvim_set_hl(0, "SuperSqlGridNull", { fg = null_fg, italic = true })
  vim.api.nvim_set_hl(0, "SuperSqlGridNullZebra", { fg = null_fg, bg = zebra_bg, italic = true })
  vim.api.nvim_set_hl(0, "SuperSqlGridFooter", { fg = blend(fg_hex, bg_hex, 0.65), italic = true })
  vim.api.nvim_set_hl(0, "SuperSqlGridFilter", { fg = is_light and "#b45309" or "#e0af68", bold = true })

  local palette = is_light and LIGHT_RAINBOW or DARK_RAINBOW
  for i = 1, M.num_rainbow do
    local col_fg = palette[i]
    vim.api.nvim_set_hl(0, "SuperSqlRainbow" .. i, { fg = col_fg })
    vim.api.nvim_set_hl(0, "SuperSqlRainbowZebra" .. i, { fg = col_fg, bg = zebra_bg })
    vim.api.nvim_set_hl(0, "SuperSqlRainbowHeader" .. i, { fg = col_fg, bg = header_bg, bold = true })
  end

  local heat = is_light and LIGHT_HEAT or DARK_HEAT
  for i = 1, 5 do
    vim.api.nvim_set_hl(0, "SuperSqlHeat" .. i, {
      bg = heat[i],
      fg = is_light and "#111827" or "#ffffff",
      bold = i >= 4,
    })
  end

  -- Vivid, high-contrast Navigation / Schema Explorer highlights (fixes dim sidebar text)
  vim.api.nvim_set_hl(0, "SuperSqlNavTitle", { fg = is_light and "#1d4ed8" or "#7aa2f7", bg = header_bg, bold = true })
  vim.api.nvim_set_hl(0, "SuperSqlNavHint", { fg = is_light and "#374151" or "#a9b1d6" })
  vim.api.nvim_set_hl(0, "SuperSqlNavRule", { fg = is_light and "#9ca3af" or "#565f89" })
  vim.api.nvim_set_hl(0, "SuperSqlNavConn", { fg = is_light and "#111827" or "#eceff4", bold = true })
  vim.api.nvim_set_hl(0, "SuperSqlNavDotOn", { fg = is_light and "#15803d" or "#9ece6a", bold = true })
  vim.api.nvim_set_hl(0, "SuperSqlNavDotOff", { fg = is_light and "#b45309" or "#e0af68", bold = true })
  vim.api.nvim_set_hl(0, "SuperSqlNavEnvDev", { fg = is_light and "#15803d" or "#9ece6a", bold = true })
  vim.api.nvim_set_hl(0, "SuperSqlNavEnvStage", { fg = is_light and "#b45309" or "#e0af68", bold = true })
  vim.api.nvim_set_hl(0, "SuperSqlNavEnvProd", { fg = is_light and "#be123c" or "#f7768e", bold = true })
  vim.api.nvim_set_hl(0, "SuperSqlNavCategory", { fg = is_light and "#7e22ce" or "#bb9af7", bold = true })
  vim.api.nvim_set_hl(0, "SuperSqlNavTable", { fg = is_light and "#0369a1" or "#7dcfff", bold = true })
  vim.api.nvim_set_hl(0, "SuperSqlNavView", { fg = is_light and "#0f766e" or "#73daca", bold = true })
  vim.api.nvim_set_hl(0, "SuperSqlNavColumn", { fg = is_light and "#1f2937" or "#e0e6ff" })
  vim.api.nvim_set_hl(0, "SuperSqlNavType", { fg = is_light and "#c2410c" or "#ff9e64" })
  vim.api.nvim_set_hl(0, "SuperSqlNavPk", { fg = is_light and "#b45309" or "#e0af68", bold = true })
  vim.api.nvim_set_hl(0, "SuperSqlNavFk", { fg = is_light and "#0e7490" or "#2ac3de", bold = true })
  vim.api.nvim_set_hl(0, "SuperSqlNavPlsql", { fg = is_light and "#15803d" or "#9ece6a" })
  vim.api.nvim_set_hl(0, "SuperSqlNavInvalid", { fg = is_light and "#be123c" or "#f7768e", bold = true })

  if not M._initialized then
    M._initialized = true
    vim.api.nvim_create_autocmd("ColorScheme", {
      group = vim.api.nvim_create_augroup("SuperSqlHighlights", { clear = true }),
      callback = function()
        M.setup()
      end,
    })
  end
end

return M
