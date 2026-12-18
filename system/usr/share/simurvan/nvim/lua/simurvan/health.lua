-- :checkhealth simurvan (ADR 0235): what the editor has on this machine,
-- language by language, and where to get what is missing.
local M = {}

function M.check()
  local h = vim.health
  local lazy = require("simurvan.lazy")
  local langs = require("simurvan.languages")
  langs.forget()

  h.start("Simurvan's editor")
  local plugins = lazy.installed()
  if #plugins == 0 then
    h.error("No plugins in " .. (lazy.root or "?") .. "/pack/simurvan/opt", { "Install them: sudo pacman -S simurvan-nvim" })
  else
    h.ok(("%d plugins, vendored: %s"):format(#plugins, table.concat(plugins, ", ")))
  end
  if vim.g.colors_name == "simurvan" then
    h.ok("Colours: the desktop's theme, " .. tostring(vim.g.simurvan_theme))
  else
    h.info("Colours: " .. tostring(vim.g.colors_name) .. " (yours; :colorscheme simurvan for the desktop's)")
  end
  if vim.g.simurvan_startup_ms then
    h.ok(("Config set up in %.1f ms"):format(vim.g.simurvan_startup_ms))
  end

  h.start("Languages")
  for _, lang in ipairs(langs.list) do
    local have, lack = {}, {}
    local function want(kind, bin)
      if langs.has(bin) then
        have[#have + 1] = kind .. " " .. bin
      else
        lack[#lack + 1] = kind .. " " .. bin
      end
    end
    for _, s in ipairs(lang.servers or {}) do
      want("server", s[2])
    end
    for _, f in ipairs(lang.format or {}) do
      want("formatter", f[2])
    end
    for _, l in ipairs(lang.lint or {}) do
      want("linter", l[2])
    end
    if lang.debug == "lldb" then
      want("debugger", "lldb-dap")
    elseif lang.debug == "delve" then
      want("debugger", "dlv")
    end
    local parsers = {}
    for _, p in ipairs(lang.parsers or {}) do
      local ok, added = pcall(vim.treesitter.language.add, p)
      if not (ok and added) then
        parsers[#parsers + 1] = p
      end
    end
    local line = lang.name .. ": " .. (#have > 0 and table.concat(have, ", ") or "highlighting only")
    if #parsers > 0 then
      line = line .. "; no parser for " .. table.concat(parsers, ", ")
    end
    if #lack == 0 and #parsers == 0 then
      h.ok(line)
    elseif #have == 0 and lang.install then
      h.info(line, { ("Add %s from the Simurvan menu: Install › Languages"):format(lang.name) })
    else
      h.info(line .. "; not installed: " .. table.concat(lack, ", "))
    end
  end
end

return M
