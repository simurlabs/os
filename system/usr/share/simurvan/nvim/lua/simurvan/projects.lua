-- Simurvan's projects and themes, from the editor (ADR 0235): the
-- projects are `simurvan project list`'s, the themes `simurvan theme
-- list`'s; picking a theme changes the whole desktop's through
-- `simurvan appearance set`, and the editor follows it with the rest.
local M = {}

--- The projects, as { name, path }; calls back with them (none when
--- simurvan is not here or says nothing).
function M.list(cb)
  if vim.fn.executable("simurvan") ~= 1 then
    return cb({})
  end
  vim.system({ "simurvan", "project", "list" }, { text = true, timeout = 3000 }, function(r)
    local ok, list = pcall(vim.json.decode, r.stdout or "")
    vim.schedule(function()
      cb((r.code == 0 and ok and type(list) == "table") and list or {})
    end)
  end)
end

--- Opens the project at `path`: its folder becomes the editor's, then a
--- file is picked from it.
function M.open(path)
  vim.cmd.cd(vim.fn.fnameescape(path))
  local fzf = require("simurvan.lazy").use("fzf-lua")
  if fzf then
    fzf.files({ cwd = path })
  else
    vim.cmd.edit(vim.fn.fnameescape(path))
  end
end

function M.pick()
  M.list(function(list)
    if #list == 0 then
      vim.notify("No projects yet: add one with New project (SUPER+Ctrl+N)")
      return
    end
    vim.ui.select(list, {
      prompt = "Project",
      format_item = function(p)
        return ("%-20s %s"):format(p.name, vim.fn.fnamemodify(p.path, ":~"))
      end,
    }, function(p)
      if p then
        M.open(p.path)
      end
    end)
  end)
end

--- Picks the desktop's theme.
function M.theme()
  if vim.fn.executable("simurvan") ~= 1 then
    vim.notify("simurvan is not installed here", vim.log.levels.WARN)
    return
  end
  local r = vim.system({ "simurvan", "theme", "list" }, { text = true }):wait()
  local themes = {}
  for line in (r.stdout or ""):gmatch("[^\n]+") do
    local name, variant, display = line:match("^(%S+)\t(%S+)\t(.+)$")
    if name then
      themes[#themes + 1] = { name = name, variant = variant, display = display }
    end
  end
  vim.ui.select(themes, {
    prompt = "The desktop's theme",
    format_item = function(t)
      return ("%s%s"):format(t.display, t.name == vim.g.simurvan_theme and "  (now)" or "")
    end,
  }, function(t)
    if not t then
      return
    end
    vim.system({ "simurvan", "appearance", "set", "--theme", t.name }, { text = true }, function(res)
      vim.schedule(function()
        if res.code ~= 0 then
          vim.notify("The theme was not changed: " .. (res.stderr or ""), vim.log.levels.ERROR)
        end
        -- The desktop asked every Neovim to draw it; this one surely.
        pcall(vim.cmd.colorscheme, "simurvan")
      end)
    end)
  end)
end

return M
