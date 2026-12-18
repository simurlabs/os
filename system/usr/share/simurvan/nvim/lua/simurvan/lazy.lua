-- The plugins' loader (ADR 0235): each vendored plugin is in
-- <root>/pack/simurvan/opt and is added the first time it is needed, with
-- its dependencies first and its own setup after. Nothing is downloaded,
-- ever: a plugin that is not there is said once and the editor goes on.
local M = { specs = {}, loaded = {}, root = nil, warned = false }

function M.setup(root)
  M.root = root
end

function M.dir(name)
  return M.root .. "/pack/simurvan/opt/" .. name
end

function M.has(name)
  return M.root ~= nil and vim.uv.fs_stat(M.dir(name)) ~= nil
end

--- Declares a plugin: { deps = {...}, config = function() end }.
function M.spec(name, spec)
  M.specs[name] = spec or {}
end

--- The vendored plugins, by name.
function M.installed()
  local out = {}
  local dir = M.root and (M.root .. "/pack/simurvan/opt") or nil
  local handle = dir and vim.uv.fs_scandir(dir)
  while handle do
    local name = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    out[#out + 1] = name
  end
  table.sort(out)
  return out
end

local function missing(name)
  if M.warned then
    return
  end
  M.warned = true
  vim.schedule(function()
    vim.notify(
      ("%s is not installed: the editor's plugins come with the simurvan-nvim package"):format(name),
      vim.log.levels.WARN
    )
  end)
end

--- Loads `name` (and what it needs); true when it is there.
function M.load(name)
  local state = M.loaded[name]
  if state ~= nil then
    return state
  end
  local spec = M.specs[name] or {}
  M.loaded[name] = true -- a dependency cycle stops here
  for _, dep in ipairs(spec.deps or {}) do
    if not M.load(dep) then
      M.loaded[name] = false
      return false
    end
  end
  if not M.has(name) then
    M.loaded[name] = false
    missing(name)
    return false
  end
  local ok, err = pcall(vim.cmd.packadd, name)
  if not ok then
    M.loaded[name] = false
    vim.notify(("Could not load %s: %s"):format(name, err), vim.log.levels.ERROR)
    return false
  end
  if spec.config then
    local cok, cerr = pcall(spec.config)
    if not cok then
      vim.notify(("%s's setup failed: %s"):format(name, cerr), vim.log.levels.ERROR)
    end
  end
  return true
end

--- The module `module` of plugin `name`, loading it first; nil when the
--- plugin is not there.
function M.use(name, module)
  if not M.load(name) then
    return nil
  end
  return require(module or name)
end

--- Runs `fn` once, on the first of `events`.
function M.on(events, fn, pattern)
  local group = vim.api.nvim_create_augroup("simurvan.lazy." .. tostring(fn), { clear = true })
  vim.api.nvim_create_autocmd(events, {
    group = group,
    pattern = pattern,
    once = true,
    callback = function(ev)
      fn(ev)
    end,
  })
end

--- A command that loads `name`, then runs itself as the plugin defines it.
function M.command(cmd, name)
  vim.api.nvim_create_user_command(cmd, function(a)
    pcall(vim.api.nvim_del_user_command, cmd)
    if not M.load(name) then
      return
    end
    vim.cmd(("%s%s %s"):format(cmd, a.bang and "!" or "", a.args))
  end, { nargs = "*", bang = true, desc = "Loads " .. name })
end

return M
