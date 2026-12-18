-- Simurvan's Neovim (ADR 0235).
--
-- Fast to start: nothing but the options, the keys, the colours, the
-- statusline and the start screen run at startup. Every plugin is in
-- pack/simurvan/opt and is loaded the first time it is needed (a key, a
-- command, a file read, the first insert), by simurvan.lazy.
local M = {}

function M.setup(opts)
  opts = opts or {}
  M.root = opts.root or "/usr/share/simurvan/nvim"
  -- Lua modules compiled once and kept in Neovim's own cache folder.
  pcall(vim.loader.enable)

  local headless = vim.tbl_contains(vim.v.argv, "--headless")
  if not headless and not vim.g.simurvan_no_ui2 then
    -- Neovim 0.12's messages and command line, with no "Press ENTER".
    pcall(function()
      require("vim._core.ui2").enable({})
    end)
  end

  require("simurvan.options")
  require("simurvan.lazy").setup(M.root)
  require("simurvan.plugins")
  require("simurvan.keys")
  require("simurvan.langmap").setup()
  require("simurvan.lsp").setup()
  require("simurvan.treesitter").setup()
  require("simurvan.statusline").setup()
  require("simurvan.start").setup()

  local ok = pcall(vim.cmd.colorscheme, "simurvan")
  if not ok then
    pcall(vim.cmd.colorscheme, "default")
  end
end

return M
