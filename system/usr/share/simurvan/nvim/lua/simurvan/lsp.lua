-- Language servers (ADR 0235): the configs are nvim-lspconfig's (the
-- system's neovim-lspconfig package); a server is enabled only when its
-- program is installed, the first time a file is opened, so the editor
-- starts without looking for any of them.
local M = {}
local langs = require("simurvan.languages")
local lazy = require("simurvan.lazy")

M.enabled = {}

local function lspconfig_on_rtp()
  if #vim.api.nvim_get_runtime_file("lsp/lua_ls.lua", false) > 0 then
    return true
  end
  -- Not installed system-wide: a copy vendored beside the plugins.
  return lazy.has("nvim-lspconfig") and lazy.load("nvim-lspconfig")
end

--- Enables every installed server; returns their names.
function M.enable_installed()
  if not lspconfig_on_rtp() then
    return {}
  end
  -- Completion's capabilities for every server.
  local blink = lazy.use("blink.cmp")
  if blink then
    vim.lsp.config("*", { capabilities = blink.get_lsp_capabilities() })
  end
  vim.lsp.config("lua_ls", {
    settings = {
      Lua = {
        runtime = { version = "LuaJIT" },
        workspace = { checkThirdParty = false },
        telemetry = { enable = false },
        hint = { enable = true },
      },
    },
  })
  local names = {}
  for _, lang in ipairs(langs.list) do
    for _, s in ipairs(lang.servers or {}) do
      if not M.enabled[s[1]] and langs.has(s[2]) then
        M.enabled[s[1]] = true
        names[#names + 1] = s[1]
      end
    end
  end
  if #names > 0 then
    vim.lsp.enable(names)
  end
  return names
end

local function on_attach(ev)
  local buf = ev.buf
  local client = vim.lsp.get_client_by_id(ev.data.client_id)
  local function map(lhs, rhs, desc, mode)
    vim.keymap.set(mode or "n", lhs, rhs, { buffer = buf, desc = desc })
  end
  local fzf = function(what)
    return function()
      local f = lazy.use("fzf-lua")
      if f then
        f[what]()
      end
    end
  end
  map("gd", fzf("lsp_definitions"), "Go to definition")
  map("gD", vim.lsp.buf.declaration, "Go to declaration")
  map("gr", fzf("lsp_references"), "References")
  map("gI", fzf("lsp_implementations"), "Implementations")
  map("gy", fzf("lsp_typedefs"), "Type definition")
  map("<leader>ca", vim.lsp.buf.code_action, "Code action", { "n", "x" })
  map("<leader>cr", vim.lsp.buf.rename, "Rename")
  map("<leader>cs", fzf("lsp_document_symbols"), "Symbols in this file")
  map("<leader>cS", fzf("lsp_live_workspace_symbols"), "Symbols in the project")
  map("<leader>ci", "<cmd>checkhealth vim.lsp<cr>", "Language servers")
  if client and client:supports_method("textDocument/inlayHint") then
    map("<leader>uh", function()
      vim.lsp.inlay_hint.enable(not vim.lsp.inlay_hint.is_enabled({ bufnr = buf }), { bufnr = buf })
    end, "Inlay hints")
  end
  if client and client:supports_method("textDocument/documentHighlight") then
    local group = vim.api.nvim_create_augroup("simurvan.lsp.highlight." .. buf, { clear = true })
    vim.api.nvim_create_autocmd({ "CursorHold", "CursorHoldI" }, {
      group = group, buffer = buf, callback = vim.lsp.buf.document_highlight,
    })
    vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "BufLeave" }, {
      group = group, buffer = buf, callback = vim.lsp.buf.clear_references,
    })
  end
end

function M.setup()
  local group = vim.api.nvim_create_augroup("simurvan.lsp", { clear = true })
  vim.api.nvim_create_autocmd("LspAttach", { group = group, callback = on_attach })
  -- The first real file: servers enabled before its FileType reaches them.
  vim.api.nvim_create_autocmd({ "BufReadPre", "BufNewFile" }, {
    group = group,
    once = true,
    callback = function()
      M.enable_installed()
    end,
  })
end

return M
