-- Simurvan's start screen (ADR 0235): the Simurgh, what to do first, your
-- projects (`simurvan project list`) and your recent files, each a key
-- away; how long its config took to set up, at the foot.
local M = {}

-- The Simurgh in flight, from the installer's mask
-- (crates/simurvan-installer/src/tui/simurgh-mask.txt), in half blocks.
M.bird = {
  "            ▄",
  "            ██",
  "             ▀██▄",
  "            █▄ ▀███▄▄",
  "             ▀██▄▄▀▀███▄   ██▄▄▄▄",
  "             ▄ ▀▀███▄████    ▄██▀▀",
  "              ▀██▄▄▄█████▄  ▄██",
  "                 ▀▀▀▀▀████▄██▄█",
  "                       ███████▀",
  "              ▄▄▄▄▄▄▄▀▄█████▀",
  "    ▄▄▄▄████████████▄███▀▀▀",
  "  ▄██▀▄▄█▀▀██▀▀▄▀",
  "▄██▀ ██▀ ▄█▀         ▄▄▄▄▄▄",
  "██  ██   ▀       ▄▄█▀▀▀    ▀",
  "██  ██▄       ▄▄█▀",
  " █  ▀███▄▄▄▄█▀▀",
  "      ▀▀▀▀▀",
}

local ns = vim.api.nvim_create_namespace("simurvan.start")

M.actions = {
  { "f", "Find a file", function()
    require("simurvan.lazy").use("fzf-lua").files()
  end },
  { "g", "Find text", function()
    require("simurvan.lazy").use("fzf-lua").live_grep()
  end },
  { "r", "Recent files", function()
    require("simurvan.lazy").use("fzf-lua").oldfiles()
  end },
  { "p", "Projects", function()
    require("simurvan.projects").pick()
  end },
  { "e", "Files here", function()
    require("simurvan.lazy").use("oil.nvim", "oil").open(vim.fn.getcwd())
  end },
  { "n", "New file", function()
    vim.cmd.enew()
  end },
  { "l", "LazyGit", function()
    require("simurvan.lazygit").open()
  end },
  { "k", "Keys", function()
    vim.cmd("WhichKey")
  end },
  { "h", "Check the editor", function()
    vim.cmd("checkhealth simurvan")
  end },
  { "q", "Quit", function()
    vim.cmd("qall")
  end },
}

M.projects = nil

local function width(s)
  return vim.fn.strdisplaywidth(s)
end

local function recent(n)
  local out = {}
  for _, f in ipairs(vim.v.oldfiles or {}) do
    if #out >= n then
      break
    end
    if not f:match("^%a+://") and vim.uv.fs_stat(f) then
      out[#out + 1] = f
    end
  end
  return out
end

--- The screen's lines and their highlights, for a window `cols` wide.
function M.layout(cols)
  local lines, marks = {}, {}
  local function add(text, group, indent)
    indent = indent or math.max(0, math.floor((cols - width(text)) / 2))
    lines[#lines + 1] = string.rep(" ", indent) .. text
    if group then
      marks[#marks + 1] = { #lines - 1, indent, group, #text }
    end
    return #lines - 1, indent
  end
  local function mark(row, col, len, group)
    marks[#marks + 1] = { row, col, group, len }
  end

  local bw = 0
  for _, l in ipairs(M.bird) do
    bw = math.max(bw, width(l))
  end
  local bird_indent = math.max(0, math.floor((cols - bw) / 2))
  add("")
  for _, l in ipairs(M.bird) do
    add(l, "SimurvanStartBird", bird_indent)
  end
  add("")
  add("S I M U R V A N", "SimurvanStartTitle")
  add("Neovim, ready with no network", "SimurvanStartSub")
  add("")

  -- The actions in two columns.
  local colw = 22
  local block = colw * 2
  local left = math.max(0, math.floor((cols - block) / 2))
  for i = 1, #M.actions, 2 do
    local row = ""
    local spans = {}
    for j = i, math.min(i + 1, #M.actions) do
      local a = M.actions[j]
      local cell = ("%s  %s"):format(a[1], a[2])
      spans[#spans + 1] = { #row, a[1], cell }
      row = row .. cell .. string.rep(" ", colw - width(cell))
    end
    local r = add(row, nil, left)
    for _, sp in ipairs(spans) do
      mark(r, left + sp[1], #sp[2], "SimurvanStartKey")
      mark(r, left + sp[1] + #sp[2] + 2, #sp[3] - #sp[2] - 2, "SimurvanStartItem")
    end
  end

  M.keyed = {}
  local function list(title, items)
    if #items == 0 then
      return
    end
    add("")
    add(title, "SimurvanStartSection", left)
    for _, it in ipairs(items) do
      local key = tostring(#M.keyed + 1)
      if #M.keyed >= 9 then
        return
      end
      local name = it.name
      local path = vim.fn.fnamemodify(it.path, ":~")
      local room = block - 4 - width(name) - 2
      if width(path) > room then
        path = "…" .. path:sub(-math.max(1, room - 1))
      end
      local text = ("%s  %s  %s"):format(key, name, path)
      local r = add(text, nil, left)
      mark(r, left, #key, "SimurvanStartKey")
      mark(r, left + #key + 2, #name, "SimurvanStartItem")
      mark(r, left + #key + 2 + #name + 2, #path, "SimurvanStartPath")
      M.keyed[#M.keyed + 1] = it
    end
  end
  local projects = {}
  for i, p in ipairs(M.projects or {}) do
    if i > 5 then
      break
    end
    projects[#projects + 1] = { name = p.name, path = p.path, project = true }
  end
  list("Projects", projects)
  local files = {}
  for _, f in ipairs(recent(9 - #projects)) do
    files[#files + 1] = { name = vim.fn.fnamemodify(f, ":t"), path = f }
  end
  list("Recent files", files)

  add("")
  local ms = vim.g.simurvan_startup_ms
  local v = vim.version()
  local plugins = #require("simurvan.lazy").installed()
  local foot = ("Neovim %d.%d.%d · %d plugins on this machine%s"):format(
    v.major, v.minor, v.patch, plugins, ms and (" · set up in %.0f ms"):format(ms) or ""
  )
  add(foot, "SimurvanStartFooter")
  return lines, marks
end

function M.draw(buf, win)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  win = win or vim.fn.bufwinid(buf)
  local cols = win ~= -1 and vim.api.nvim_win_get_width(win) or vim.o.columns
  local rows = win ~= -1 and vim.api.nvim_win_get_height(win) or vim.o.lines
  local lines, marks = M.layout(cols)
  local top = math.max(0, math.floor((rows - #lines) / 2))
  local pad = {}
  for _ = 1, top do
    pad[#pad + 1] = ""
  end
  vim.list_extend(pad, lines)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, pad)
  vim.bo[buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    pcall(vim.api.nvim_buf_set_extmark, buf, ns, m[1] + top, m[2], {
      end_col = m[2] + m[4],
      hl_group = m[3],
    })
  end
end

function M.open()
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].buflisted = false
  -- Named, with no FileType event: nothing has to look for its plugins.
  vim.cmd("noautocmd setlocal filetype=simurvan-start")
  local win = vim.api.nvim_get_current_win()
  for opt, val in pairs({
    number = false, relativenumber = false, cursorline = false, list = false,
    signcolumn = "no", foldcolumn = "0", colorcolumn = "", spell = false, wrap = false,
  }) do
    vim.wo[win][0][opt] = val
  end
  M.buf = buf
  M.draw(buf, win)
  local function key(lhs, fn)
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, silent = true })
  end
  for _, a in ipairs(M.actions) do
    key(a[1], function()
      local ok, err = pcall(a[3])
      if not ok then
        vim.notify(tostring(err), vim.log.levels.WARN)
      end
    end)
  end
  for i = 1, 9 do
    key(tostring(i), function()
      local it = (M.keyed or {})[i]
      if not it then
        return
      end
      if it.project then
        require("simurvan.projects").open(it.path)
      else
        vim.cmd.edit(vim.fn.fnameescape(it.path))
      end
    end)
  end
  local group = vim.api.nvim_create_augroup("simurvan.start", { clear = true })
  vim.api.nvim_create_autocmd({ "VimResized", "WinResized" }, {
    group = group,
    callback = function()
      if vim.api.nvim_buf_is_valid(buf) then
        M.draw(buf)
      end
    end,
  })
  -- The projects come from simurvan, without holding the screen up.
  require("simurvan.projects").list(function(list)
    M.projects = list
    if #list > 0 and vim.api.nvim_buf_is_valid(buf) then
      M.draw(buf)
    end
    vim.api.nvim_exec_autocmds("User", { pattern = "SimurvanStartDrawn", modeline = false })
  end)
end

--- Whether the editor was started with nothing to open.
function M.wanted()
  if vim.fn.argc(-1) > 0 or vim.g.simurvan_no_start then
    return false
  end
  local buf = vim.api.nvim_get_current_buf()
  if vim.api.nvim_buf_get_name(buf) ~= "" or vim.bo[buf].modified then
    return false
  end
  local lines = vim.api.nvim_buf_get_lines(buf, 0, 2, false)
  if #lines > 1 or (lines[1] or "") ~= "" then
    return false
  end
  -- Not when text comes on stdin (`cmd | nvim -`).
  for _, a in ipairs(vim.v.argv) do
    if a == "-" then
      return false
    end
  end
  return true
end

function M.setup()
  vim.api.nvim_create_autocmd("VimEnter", {
    group = vim.api.nvim_create_augroup("simurvan.start.enter", { clear = true }),
    once = true,
    callback = function()
      if vim.g.simurvan_t0 then
        vim.g.simurvan_startup_ms = (vim.uv.hrtime() - vim.g.simurvan_t0) / 1e6
      end
      if M.wanted() then
        M.open()
      end
    end,
  })
end

return M
