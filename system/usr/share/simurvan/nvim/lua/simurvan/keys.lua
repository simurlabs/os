-- The editor's keys (ADR 0235). Space leads; which-key shows each group
-- as you wait. docs/EDITOR.md lists them all.
local lazy = require("simurvan.lazy")
local map = vim.keymap.set

local function plugin(name, module, fn, ...)
  local args = { ... }
  return function()
    local m = lazy.use(name, module)
    if m then
      m[fn](unpack(args))
    end
  end
end
local fzf = function(fn, opts)
  return plugin("fzf-lua", "fzf-lua", fn, opts)
end

-- Everyday.
map("n", "<Esc>", "<cmd>nohlsearch<cr>", { desc = "Clear the search" })
map({ "n", "x" }, "j", "v:count == 0 ? 'gj' : 'j'", { expr = true, silent = true })
map({ "n", "x" }, "k", "v:count == 0 ? 'gk' : 'k'", { expr = true, silent = true })
map("n", "<C-h>", "<C-w>h", { desc = "Window left" })
map("n", "<C-j>", "<C-w>j", { desc = "Window below" })
map("n", "<C-k>", "<C-w>k", { desc = "Window above" })
map("n", "<C-l>", "<C-w>l", { desc = "Window right" })
map("n", "<S-h>", "<cmd>bprevious<cr>", { desc = "Previous buffer" })
map("n", "<S-l>", "<cmd>bnext<cr>", { desc = "Next buffer" })
map("n", "<A-j>", "<cmd>move .+1<cr>==", { desc = "Move the line down" })
map("n", "<A-k>", "<cmd>move .-2<cr>==", { desc = "Move the line up" })
map("x", "<A-j>", ":move '>+1<cr>gv=gv", { desc = "Move the lines down", silent = true })
map("x", "<A-k>", ":move '<-2<cr>gv=gv", { desc = "Move the lines up", silent = true })
map("x", "<", "<gv")
map("x", ">", ">gv")
map({ "n", "i", "x" }, "<C-s>", "<cmd>write<cr><esc>", { desc = "Save" })
map("t", "<Esc><Esc>", "<C-\\><C-n>", { desc = "Leave the terminal's input" })

-- Find (fzf-lua).
map("n", "<leader><space>", fzf("files"), { desc = "Find a file" })
map("n", "<leader>/", fzf("live_grep"), { desc = "Find text" })
map("n", "<leader>,", fzf("buffers"), { desc = "Open buffers" })
map("n", "<leader>ff", fzf("files"), { desc = "Files" })
map("n", "<leader>fg", fzf("live_grep"), { desc = "Text in the project" })
map({ "n", "x" }, "<leader>fw", fzf("grep_cword"), { desc = "This word in the project" })
map("n", "<leader>fb", fzf("buffers"), { desc = "Buffers" })
map("n", "<leader>fr", fzf("oldfiles"), { desc = "Recent files" })
map("n", "<leader>fh", fzf("helptags"), { desc = "Help" })
map("n", "<leader>fk", fzf("keymaps"), { desc = "Keys" })
map("n", "<leader>fc", fzf("commands"), { desc = "Commands" })
map("n", "<leader>fd", fzf("diagnostics_document"), { desc = "Problems in this file" })
map("n", "<leader>fD", fzf("diagnostics_workspace"), { desc = "Problems in the project" })
map("n", "<leader>f/", fzf("blines"), { desc = "Lines of this file" })
map("n", "<leader>fm", fzf("marks"), { desc = "Marks" })
map("n", "<leader>fq", fzf("quickfix"), { desc = "Quickfix list" })
map("n", "<leader>fR", fzf("resume"), { desc = "The last search again" })
map("n", "<leader>fp", function()
  require("simurvan.projects").pick()
end, { desc = "Projects" })

-- Files (oil): the folder as a buffer you edit.
map("n", "-", plugin("oil.nvim", "oil", "open"), { desc = "This file's folder" })
map("n", "<leader>e", plugin("oil.nvim", "oil", "open_float", nil), { desc = "Files (float)" })
map("n", "<leader>E", function()
  local oil = lazy.use("oil.nvim", "oil")
  if oil then
    oil.open(vim.fn.getcwd())
  end
end, { desc = "Files of the project" })

-- Git.
map("n", "<leader>gg", function()
  require("simurvan.lazygit").open()
end, { desc = "LazyGit" })
map("n", "<leader>gd", "<cmd>DiffviewOpen<cr>", { desc = "What changed (diff)" })
map("n", "<leader>gh", "<cmd>DiffviewFileHistory %<cr>", { desc = "This file's history" })
map("n", "<leader>gH", "<cmd>DiffviewFileHistory<cr>", { desc = "The project's history" })
map("n", "<leader>gq", "<cmd>DiffviewClose<cr>", { desc = "Close the diff" })
map("n", "<leader>gc", fzf("git_commits"), { desc = "Commits" })
map("n", "<leader>gC", fzf("git_branches"), { desc = "Branches" })
map("n", "<leader>gf", fzf("git_status"), { desc = "Changed files" })

-- Code.
map({ "n", "x" }, "<leader>cf", function()
  local conform = lazy.use("conform.nvim", "conform")
  if conform then
    conform.format({ async = true })
  end
end, { desc = "Format" })
map("n", "<leader>cd", vim.diagnostic.open_float, { desc = "This line's problems" })
map("n", "<leader>cl", function()
  vim.api.nvim_exec_autocmds("BufWritePost", { buffer = 0 })
end, { desc = "Lint now" })
map("n", "<leader>cF", "<cmd>ConformInfo<cr>", { desc = "Formatters here" })

-- Debug.
local dap = function(fn, ...)
  return plugin("nvim-dap-ui", "dap", fn, ...)
end
map("n", "<leader>db", dap("toggle_breakpoint"), { desc = "Breakpoint" })
map("n", "<leader>dB", function()
  local d = lazy.use("nvim-dap-ui", "dap")
  if d then
    d.set_breakpoint(vim.fn.input("Stop when: "))
  end
end, { desc = "Breakpoint with a condition" })
map("n", "<leader>dc", dap("continue"), { desc = "Start or continue" })
map("n", "<leader>dn", dap("step_over"), { desc = "Step over" })
map("n", "<leader>di", dap("step_into"), { desc = "Step into" })
map("n", "<leader>do", dap("step_out"), { desc = "Step out" })
map("n", "<leader>dl", dap("run_last"), { desc = "Run the last again" })
map("n", "<leader>dr", function()
  local d = lazy.use("nvim-dap-ui", "dap")
  if d then
    d.repl.toggle()
  end
end, { desc = "REPL" })
map("n", "<leader>dt", dap("terminate"), { desc = "Stop" })
map("n", "<leader>du", plugin("nvim-dap-ui", "dapui", "toggle"), { desc = "Debugger's panels" })
map({ "n", "x" }, "<leader>de", plugin("nvim-dap-ui", "dapui", "eval"), { desc = "Value of this" })

-- Tests (neotest).
local nt = function(path)
  return function(...)
    local n = lazy.use("neotest")
    if not n then
      return
    end
    local f = n
    for part in path:gmatch("[^.]+") do
      f = f[part]
    end
    f(...)
  end
end
map("n", "<leader>tt", function()
  nt("run.run")()
end, { desc = "The test here" })
map("n", "<leader>tf", function()
  nt("run.run")(vim.fn.expand("%"))
end, { desc = "The tests of this file" })
map("n", "<leader>ta", function()
  nt("run.run")(vim.fn.getcwd())
end, { desc = "Every test" })
map("n", "<leader>tl", function()
  nt("run.run_last")()
end, { desc = "The last run again" })
map("n", "<leader>td", function()
  nt("run.run")({ strategy = "dap" })
end, { desc = "Debug the test here" })
map("n", "<leader>ts", function()
  nt("summary.toggle")()
end, { desc = "Tests (summary)" })
map("n", "<leader>to", function()
  nt("output.open")({ enter = true, auto_close = true })
end, { desc = "Its output" })
map("n", "<leader>tS", function()
  nt("run.stop")()
end, { desc = "Stop" })

-- Buffers.
map("n", "<leader>bd", function()
  local buf = vim.api.nvim_get_current_buf()
  vim.cmd("bprevious")
  if vim.api.nvim_get_current_buf() == buf then
    vim.cmd("enew")
  end
  pcall(vim.cmd.bdelete, buf)
end, { desc = "Close this buffer" })
map("n", "<leader>bo", "<cmd>%bdelete|edit#|bdelete#<cr>", { desc = "Close the others" })

-- Toggles.
map("n", "<leader>uf", function()
  vim.g.simurvan_autoformat = not vim.g.simurvan_autoformat
  vim.notify("Format on save: " .. (vim.g.simurvan_autoformat and "on" or "off"))
end, { desc = "Format on save" })
map("n", "<leader>uw", "<cmd>set wrap!<cr>", { desc = "Wrap lines" })
map("n", "<leader>ur", "<cmd>set relativenumber!<cr>", { desc = "Relative numbers" })
map("n", "<leader>us", "<cmd>set spell!<cr>", { desc = "Spelling" })
map("n", "<leader>ud", function()
  vim.diagnostic.enable(not vim.diagnostic.is_enabled())
end, { desc = "Problems shown" })
map("n", "<leader>ut", function()
  require("simurvan.projects").theme()
end, { desc = "The desktop's theme" })

-- Problems and lists.
map("n", "<leader>xq", "<cmd>copen<cr>", { desc = "Quickfix list" })
map("n", "<leader>xx", function()
  vim.diagnostic.setqflist({ open = true })
end, { desc = "Every problem in a list" })

map("n", "<leader>qq", "<cmd>confirm qall<cr>", { desc = "Quit" })
map("n", "<leader>?", fzf("keymaps"), { desc = "Search the keys" })

local M = {}

-- which-key's groups.
M.groups = {
  { "<leader>f", group = "Find", icon = "\u{F002}" },
  { "<leader>g", group = "Git", icon = "\u{E702}" },
  { "<leader>c", group = "Code", icon = "\u{F121}" },
  { "<leader>d", group = "Debug", icon = "\u{F188}" },
  { "<leader>t", group = "Test", icon = "󰙨" },
  { "<leader>b", group = "Buffers", icon = "\u{F0C5}" },
  { "<leader>u", group = "Turn on or off", icon = "\u{F205}" },
  { "<leader>x", group = "Problems", icon = "\u{F06A}" },
  { "<leader>q", group = "Quit", icon = "\u{F011}" },
  { "<leader>w", proxy = "<c-w>", group = "Window" },
  { "[", group = "Previous" },
  { "]", group = "Next" },
  { "g", group = "Go to" },
  { "z", group = "Fold and view" },
}

return M
