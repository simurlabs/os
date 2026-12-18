-- Simurvan's colour scheme (ADR 0235): the theme the desktop shows, as
-- `simurvan theme apply` rendered it for this person
-- (~/.config/simurvan/nvim-theme.lua, `simurvan theme render nvim`), else
-- the theme rendered for the system (the default, Sunset). When the theme
-- changes in Appearance, every running Neovim loads this again.
local function readable(p)
  return p and vim.uv.fs_stat(p) ~= nil and p or nil
end
local config = vim.env.XDG_CONFIG_HOME
if not config or config:sub(1, 1) ~= "/" then
  config = (vim.env.HOME or "") .. "/.config"
end
local here = debug.getinfo(1, "S").source:sub(2):match("(.*)/colors/[^/]*$") or "/usr/share/simurvan/nvim"
local file = readable(vim.env.SIMURVAN_NVIM_THEME)
  or readable(config .. "/simurvan/nvim-theme.lua")
  or readable(here .. "/themes/sunset.lua")
if not file then
  vim.notify("No Simurvan colour scheme is rendered; using Neovim's own", vim.log.levels.WARN)
  vim.cmd.colorscheme("default")
  return
end
local ok, err = pcall(dofile, file)
if not ok then
  vim.notify("Simurvan's colour scheme " .. file .. " failed: " .. tostring(err), vim.log.levels.ERROR)
  return
end
pcall(vim.api.nvim_exec_autocmds, "User", { pattern = "SimurvanColors", modeline = false })
