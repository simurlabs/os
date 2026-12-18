-- Tree-sitter (ADR 0235): highlighting, folds and indents from the
-- parsers on the machine. Neovim's own (C, Lua, Markdown, Vim, its help,
-- queries) and the system's tree-sitter-* packages (Bash, Python,
-- JavaScript, Rust) are found where Neovim looks; the rest are prebuilt in
-- <root>/parser by simurvan-nvim. Queries for languages Neovim has none
-- for come from the vendored nvim-treesitter; nothing is ever compiled or
-- downloaded here (its :TSInstall is the person's own choice).
local M = {}
local lazy = require("simurvan.lazy")

local queries_added = false

--- nvim-treesitter's queries (after Neovim's own) and its predicates.
function M.queries()
  if queries_added then
    return true
  end
  queries_added = true
  if not lazy.load("nvim-treesitter") then
    return false
  end
  vim.opt.runtimepath:append(lazy.dir("nvim-treesitter") .. "/runtime")
  return true
end

--- Starts tree-sitter in `buf` when there is a parser for its file type.
function M.attach(buf)
  local ft = vim.bo[buf].filetype
  if ft == "" then
    return false
  end
  -- Its file types for each language (sh is bash, ...) come with it.
  M.queries()
  local lang = vim.treesitter.language.get_lang(ft) or ft
  local ok, added = pcall(vim.treesitter.language.add, lang)
  if not ok or not added then
    return false
  end
  if not pcall(vim.treesitter.start, buf, lang) then
    return false
  end
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    vim.wo[win][0].foldmethod = "expr"
    vim.wo[win][0].foldexpr = "v:lua.vim.treesitter.foldexpr()"
  end
  if #vim.treesitter.query.get_files(lang, "indents") > 0 then
    local ok = pcall(require, "nvim-treesitter")
    if ok then
      vim.bo[buf].indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
    end
  end
  return true
end

function M.setup()
  vim.api.nvim_create_autocmd("FileType", {
    group = vim.api.nvim_create_augroup("simurvan.treesitter", { clear = true }),
    callback = function(ev)
      if vim.bo[ev.buf].buftype == "" or vim.bo[ev.buf].filetype == "markdown" then
        M.attach(ev.buf)
      end
    end,
  })
end

return M
