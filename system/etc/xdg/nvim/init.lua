-- Simurvan's Neovim (ADR 0235): used while you have no config of your own.
-- A ~/.config/nvim/init.lua (or init.vim) always wins, and nothing here
-- ever writes to it. The config itself is /usr/share/simurvan/nvim; the
-- plugins are vendored there by the simurvan-nvim package, so the editor
-- is whole from its first start, with no network.
vim.g.simurvan_t0 = vim.uv.hrtime()
local root = vim.env.SIMURVAN_NVIM_ROOT or "/usr/share/simurvan/nvim"
if not vim.uv.fs_stat(root .. "/lua/simurvan/init.lua") then
  vim.notify("Simurvan's editor is not installed in " .. root, vim.log.levels.WARN)
  return
end
vim.opt.runtimepath:prepend(root)
vim.opt.packpath:prepend(root)
local ok, err = pcall(function()
  require("simurvan").setup({ root = root })
end)
if not ok then
  vim.notify("Simurvan's editor config stopped: " .. tostring(err), vim.log.levels.ERROR)
end
