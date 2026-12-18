-- Simurvan's statusline (ADR 0235): one line for every window, quiet on
-- the theme's `raised`, the mode a chip of its own colour. It shows what
-- you need while you work: the file, git's branch and changes, problems,
-- the language servers at work, where you are.
local M = {}
local icons = require("simurvan.icons")

local modes = {
  n = { "NORMAL", "Normal" },
  no = { "NORMAL", "Normal" },
  i = { "INSERT", "Insert" },
  ic = { "INSERT", "Insert" },
  v = { "VISUAL", "Visual" },
  V = { "V-LINE", "Visual" },
  ["\22"] = { "V-BLOCK", "Visual" },
  s = { "SELECT", "Visual" },
  S = { "S-LINE", "Visual" },
  R = { "REPLACE", "Replace" },
  Rv = { "REPLACE", "Replace" },
  c = { "COMMAND", "Command" },
  t = { "TERMINAL", "Terminal" },
  nt = { "NORMAL", "Normal" },
}

local function esc(s)
  return (s:gsub("%%", "%%%%"))
end

local function hl(group, text)
  return "%#" .. group .. "#" .. text
end

local function file(buf)
  local name = vim.api.nvim_buf_get_name(buf)
  local ft = vim.bo[buf].filetype
  if ft == "simurvan-start" then
    return hl("SimurvanStlStrong", " Simurvan ")
  end
  local shown = name == "" and "[No Name]" or vim.fn.fnamemodify(name, ":~:.")
  local icon = ""
  local mi = package.loaded["mini.icons"]
  if mi and name ~= "" then
    local glyph, group = mi.get("file", name)
    -- The icon's colour on the bar's own background.
    icon = "%#" .. group .. "#" .. glyph .. " "
  end
  local flags = ""
  if vim.bo[buf].modified then
    flags = flags .. hl("SimurvanStlAccent", " " .. icons.modified)
  end
  if vim.bo[buf].readonly or not vim.bo[buf].modifiable then
    flags = flags .. hl("SimurvanStlMuted", " " .. icons.readonly)
  end
  local dir = vim.fn.fnamemodify(shown, ":h")
  local tail = vim.fn.fnamemodify(shown, ":t")
  local path = (dir ~= "." and dir ~= "") and hl("SimurvanStlMuted", esc(dir) .. "/") or ""
  return " " .. icon .. path .. hl("SimurvanStlStrong", esc(tail)) .. flags .. " "
end

local function git(buf)
  local d = vim.b[buf].gitsigns_status_dict
  if not d or not d.head or d.head == "" then
    return ""
  end
  local s = hl("SimurvanStlGit", " " .. icons.branch .. " " .. esc(d.head))
  if (d.added or 0) > 0 then
    s = s .. hl("SimurvanStlAdded", " " .. icons.added .. d.added)
  end
  if (d.changed or 0) > 0 then
    s = s .. hl("SimurvanStlChanged", " " .. icons.changed .. d.changed)
  end
  if (d.removed or 0) > 0 then
    s = s .. hl("SimurvanStlRemoved", " " .. icons.removed .. d.removed)
  end
  return s .. " "
end

local function diagnostics(buf)
  local n = vim.diagnostic.count(buf)
  local sev = vim.diagnostic.severity
  local s = ""
  for _, x in ipairs({
    { sev.ERROR, "SimurvanStlError", icons.error },
    { sev.WARN, "SimurvanStlWarn", icons.warn },
    { sev.INFO, "SimurvanStlInfo", icons.info },
    { sev.HINT, "SimurvanStlHint", icons.hint },
  }) do
    if (n[x[1]] or 0) > 0 then
      s = s .. hl(x[2], " " .. x[3] .. " " .. n[x[1]])
    end
  end
  return s == "" and "" or s .. " "
end

local function servers(buf)
  local names = {}
  for _, c in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
    names[#names + 1] = c.name
  end
  if #names == 0 then
    return ""
  end
  return hl("SimurvanStlLsp", " " .. icons.lsp .. " " .. esc(table.concat(names, " "))) .. " "
end

function M.render()
  local win = vim.g.statusline_winid or vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_win_get_buf(win)
  local m = modes[vim.api.nvim_get_mode().mode] or { vim.api.nvim_get_mode().mode:upper(), "Normal" }
  local ft = vim.bo[buf].filetype
  local left = hl("SimurvanStl" .. m[2], " " .. m[1] .. " ") .. hl("SimurvanStl", "") .. file(buf) .. git(buf)
  local right = diagnostics(buf) .. servers(buf)
  if ft ~= "" and ft ~= "simurvan-start" then
    right = right .. hl("SimurvanStlMuted", " " .. esc(ft) .. " ")
  end
  if ft ~= "simurvan-start" then
    right = right .. hl("SimurvanStlAccent", " %l:%c ") .. hl("SimurvanStlMuted", "%P ")
  end
  return left .. hl("SimurvanStl", "%=") .. right
end

function M.setup()
  vim.o.statusline = "%!v:lua.require'simurvan.statusline'.render()"
  local group = vim.api.nvim_create_augroup("simurvan.statusline", { clear = true })
  vim.api.nvim_create_autocmd({ "LspAttach", "LspDetach", "DiagnosticChanged", "ModeChanged" }, {
    group = group,
    callback = function()
      vim.cmd.redrawstatus()
    end,
  })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "GitSignsUpdate",
    callback = function()
      vim.cmd.redrawstatus()
    end,
  })
end

return M
