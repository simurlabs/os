-- LazyGit in a float (ADR 0235), in the theme's colours: a theme file for
-- it is made in Neovim's temporary folder (never in your home) and read
-- before your own LazyGit config, which still wins.
local M = {}

local function theme_file()
  local p = vim.g.simurvan_palette
  if not p then
    return nil
  end
  local path = vim.fn.tempname() .. "-lazygit.yml"
  local lines = {
    "gui:",
    "  border: single",
    "  theme:",
    ('    activeBorderColor: ["%s", bold]'):format(p.accent),
    ('    inactiveBorderColor: ["%s"]'):format(p.muted),
    ('    searchingActiveBorderColor: ["%s", bold]'):format(p.warn),
    ('    optionsTextColor: ["%s"]'):format(p.info),
    ('    selectedLineBgColor: ["%s"]'):format(p.accent_soft),
    ('    inactiveViewSelectedLineBgColor: ["%s"]'):format(p.bg_raised),
    ('    cherryPickedCommitFgColor: ["%s"]'):format(p.accent),
    ('    cherryPickedCommitBgColor: ["%s"]'):format(p.accent_soft),
    ('    markedBaseCommitFgColor: ["%s"]'):format(p.info),
    ('    markedBaseCommitBgColor: ["%s"]'):format(p.accent_soft),
    ('    unstagedChangesColor: ["%s"]'):format(p.error),
    ('    defaultFgColor: ["%s"]'):format(p.fg),
  }
  if vim.fn.writefile(lines, path) ~= 0 then
    return nil
  end
  return path
end

function M.open()
  if vim.fn.executable("lazygit") ~= 1 then
    vim.notify("LazyGit is not installed", vim.log.levels.WARN)
    return
  end
  local cols, rows = vim.o.columns, vim.o.lines
  local width = math.max(60, math.floor(cols * 0.9))
  local height = math.max(16, math.floor(rows * 0.85))
  local buf = vim.api.nvim_create_buf(false, true)
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = math.min(width, cols - 2),
    height = math.min(height, rows - 3),
    col = math.floor((cols - math.min(width, cols - 2)) / 2),
    row = math.floor((rows - math.min(height, rows - 3)) / 2) - 1,
    style = "minimal",
    border = "single",
    title = " LazyGit ",
    title_pos = "center",
  })
  vim.wo[win].winhighlight = "NormalFloat:Normal,FloatBorder:SimurvanLazygitBorder"
  local env = {}
  local ours = theme_file()
  if ours then
    local own = (vim.env.XDG_CONFIG_HOME or (vim.env.HOME .. "/.config")) .. "/lazygit/config.yml"
    env.LG_CONFIG_FILE = vim.uv.fs_stat(own) and (ours .. "," .. own) or ours
  end
  vim.fn.jobstart({ "lazygit" }, {
    term = true,
    env = env,
    on_exit = function()
      vim.schedule(function()
        if vim.api.nvim_win_is_valid(win) then
          vim.api.nvim_win_close(win, true)
        end
        if vim.api.nvim_buf_is_valid(buf) then
          vim.api.nvim_buf_delete(buf, { force = true })
        end
        if ours then
          vim.uv.fs_unlink(ours)
        end
        vim.cmd.checktime()
      end)
    end,
  })
  vim.cmd.startinsert()
end

return M
