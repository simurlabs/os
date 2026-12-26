-- The editor's options: calm, square like the desktop, ready for code.
local o = vim.opt
local g = vim.g

g.mapleader = " "
g.maplocalleader = ","
-- Directories open in oil (the file editor), not netrw.
g.loaded_netrw = 1
g.loaded_netrwPlugin = 1
-- No remote plugin hosts: nothing to look for at startup.
g.loaded_python3_provider = 0
g.loaded_ruby_provider = 0
g.loaded_perl_provider = 0
g.loaded_node_provider = 0
g.simurvan_autoformat = g.simurvan_autoformat ~= false

o.termguicolors = true
o.number = true
o.relativenumber = true
o.signcolumn = "yes"
o.cursorline = true
o.cursorlineopt = "number,line"
o.mouse = "a"
o.undofile = true
o.ignorecase = true
o.smartcase = true
o.splitright = true
o.splitbelow = true
o.scrolloff = 6
o.sidescrolloff = 8
o.updatetime = 250
o.timeoutlen = 400
o.expandtab = true
o.shiftwidth = 4
o.tabstop = 4
o.smartindent = true
o.wrap = false
o.linebreak = true
o.breakindent = true
o.list = true
o.listchars = { tab = "» ", trail = "·", nbsp = "␣" }
o.fillchars = { eob = " ", fold = " ", foldopen = "\u{F078}", foldclose = "\u{F054}", foldsep = " ", diff = "╱" }
o.foldlevel = 99
o.foldlevelstart = 99
-- Folds follow the code once tree-sitter reads the buffer (simurvan.treesitter).
o.foldtext = ""
o.laststatus = 3
o.showmode = false
o.pumheight = 12
-- Square, as every corner of the desktop is (ADR 0185).
o.winborder = "single"
o.confirm = true
o.inccommand = "split"
o.smoothscroll = true
o.virtualedit = "block"
o.jumpoptions = "view"
o.completeopt = { "menu", "menuone", "noselect", "popup" }
o.shortmess:append("IcC")
o.title = true
-- "+" while the file has unsaved changes: the title changes as you edit
-- and again as you save, which is when the desktop counts a project's
-- changed files again (ADR 0332).
o.titlestring = "%t%( %M%) — Neovim"
o.spelllang = { "en" }
o.diffopt:append({ "algorithm:histogram", "indent-heuristic", "linematch:60" })

-- The clipboard is the desktop's (wl-clipboard), set once the editor is
-- up: finding the provider would otherwise wait at startup.
vim.schedule(function()
  o.clipboard = "unnamedplus"
end)

local icons = require("simurvan.icons")
vim.diagnostic.config({
  severity_sort = true,
  update_in_insert = false,
  underline = true,
  virtual_text = { spacing = 2, prefix = "●", source = "if_many" },
  float = { border = "single", source = "if_many", header = "" },
  signs = {
    text = {
      [vim.diagnostic.severity.ERROR] = icons.error,
      [vim.diagnostic.severity.WARN] = icons.warn,
      [vim.diagnostic.severity.INFO] = icons.info,
      [vim.diagnostic.severity.HINT] = icons.hint,
    },
  },
})

-- A yank shows what it took, briefly.
vim.api.nvim_create_autocmd("TextYankPost", {
  group = vim.api.nvim_create_augroup("simurvan.yank", { clear = true }),
  callback = function()
    vim.hl.on_yank({ higroup = "IncSearch", timeout = 150 })
  end,
})

-- Back where you left a file.
vim.api.nvim_create_autocmd("BufReadPost", {
  group = vim.api.nvim_create_augroup("simurvan.last-place", { clear = true }),
  callback = function(ev)
    local mark = vim.api.nvim_buf_get_mark(ev.buf, '"')
    local lines = vim.api.nvim_buf_line_count(ev.buf)
    if mark[1] > 0 and mark[1] <= lines and vim.bo[ev.buf].filetype ~= "gitcommit" then
      pcall(vim.api.nvim_win_set_cursor, 0, mark)
    end
  end,
})

-- The windows share the room again when the terminal is resized.
vim.api.nvim_create_autocmd("VimResized", {
  group = vim.api.nvim_create_augroup("simurvan.resize", { clear = true }),
  command = "tabdo wincmd =",
})
