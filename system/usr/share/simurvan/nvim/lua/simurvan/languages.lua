-- Every language the editor knows (ADR 0235): its file types, tree-sitter
-- parsers, language servers, formatters, linters and debugger, each used
-- only when its program is installed. All of them come from the system's
-- packages: the essential ones are on every machine, the rest come with
-- the language from the Simurvan menu's Install section (`install`, an id
-- of /usr/share/simurvan/apps.json). Nothing is ever downloaded here.
--
-- server: { lspconfig's name, the program it runs }
-- format: { conform's formatter, the program }   lint: { nvim-lint's linter, the program }
-- debug:  the adapter in simurvan.dap (lldb, delve, debugpy)
local L = {}

L.list = {
  { name = "Lua", ft = { "lua" }, parsers = { "lua", "luadoc" },
    servers = { { "lua_ls", "lua-language-server" } },
    format = { { "stylua", "stylua" } }, install = "lua" },
  { name = "Shell", ft = { "sh", "bash" }, parsers = { "bash" },
    servers = { { "bashls", "bash-language-server" } },
    format = { { "shfmt", "shfmt" } } },
  { name = "Python", ft = { "python" }, parsers = { "python" },
    servers = { { "pyright", "pyright-langserver" }, { "ruff", "ruff" } },
    format = { { "ruff_organize_imports", "ruff" }, { "ruff_format", "ruff" } },
    debug = "debugpy", tests = "neotest-python" },
  { name = "JSON", ft = { "json", "jsonc" }, parsers = { "json" },
    servers = { { "jsonls", "vscode-json-language-server" } },
    format = { { "prettier", "prettier" } } },
  { name = "YAML", ft = { "yaml" }, parsers = { "yaml" },
    servers = { { "yamlls", "yaml-language-server" } },
    format = { { "prettier", "prettier" } } },
  { name = "TOML", ft = { "toml" }, parsers = { "toml" },
    servers = { { "taplo", "taplo" } },
    format = { { "taplo", "taplo" } } },
  { name = "Markdown", ft = { "markdown" }, parsers = { "markdown", "markdown_inline" },
    servers = { { "marksman", "marksman" } },
    format = { { "prettier", "prettier" } } },
  { name = "Rust", ft = { "rust" }, parsers = { "rust" },
    servers = { { "rust_analyzer", "rust-analyzer" } },
    format = { { "rustfmt", "rustfmt" } }, debug = "lldb", install = "rust" },
  { name = "Go", ft = { "go", "gomod", "gosum" }, parsers = { "go", "gomod", "gosum" },
    servers = { { "gopls", "gopls" } },
    format = { { "gofumpt", "gofumpt" }, { "gofmt", "gofmt" } },
    lint = { { "golangcilint", "golangci-lint" } }, debug = "delve", install = "go" },
  { name = "JavaScript and TypeScript",
    ft = { "javascript", "javascriptreact", "typescript", "typescriptreact" },
    parsers = { "javascript", "typescript", "tsx", "jsdoc" },
    servers = { { "ts_ls", "typescript-language-server" } },
    format = { { "prettier", "prettier" } },
    lint = { { "eslint", "eslint", config = { "eslint.config.js", "eslint.config.mjs", "eslint.config.cjs", "eslint.config.ts" } } },
    install = "node" },
  { name = "HTML", ft = { "html" }, parsers = { "html" },
    servers = { { "html", "vscode-html-language-server" } },
    format = { { "prettier", "prettier" } }, install = "node" },
  { name = "CSS", ft = { "css", "scss", "less" }, parsers = { "css" },
    servers = { { "cssls", "vscode-css-language-server" } },
    format = { { "prettier", "prettier" } }, install = "node" },
  { name = "C and C++", ft = { "c", "cpp", "objc", "objcpp", "cuda" }, parsers = { "c", "cpp" },
    servers = { { "clangd", "clangd" } },
    format = { { "clang-format", "clang-format" } }, debug = "lldb", install = "cpp" },
  { name = "CMake and Make", ft = { "cmake", "make" }, parsers = { "cmake", "make" } },
  { name = "Zig", ft = { "zig", "zon" }, parsers = { "zig" },
    servers = { { "zls", "zls" } },
    format = { { "zigfmt", "zig" } }, debug = "lldb", install = "zig" },
  { name = "Ruby", ft = { "ruby", "eruby" }, parsers = { "ruby" },
    servers = { { "ruby_lsp", "ruby-lsp" } },
    format = { { "rubocop", "rubocop" } }, install = "ruby" },
  { name = "Java", ft = { "java" }, parsers = { "java" }, install = "java" },
  { name = "Kotlin", ft = { "kotlin" }, parsers = { "kotlin" },
    format = { { "ktlint", "ktlint" } }, lint = { { "ktlint", "ktlint" } }, install = "kotlin" },
  { name = "PHP", ft = { "php" }, parsers = { "php", "php_only" }, install = "php" },
  { name = "C#", ft = { "cs" }, parsers = { "c_sharp" }, install = "dotnet" },
  { name = "Elixir", ft = { "elixir", "heex", "eelixir" }, parsers = { "elixir", "heex" },
    format = { { "mix", "mix" } }, install = "elixir" },
  { name = "Dockerfile", ft = { "dockerfile" }, parsers = { "dockerfile" },
    servers = { { "dockerls", "docker-langserver" } }, install = "docker" },
  { name = "Git", ft = { "gitcommit", "gitrebase", "gitconfig", "diff" },
    parsers = { "gitcommit", "git_rebase", "git_config", "diff" } },
  { name = "Vim and Neovim", ft = { "vim", "help", "query" }, parsers = { "vim", "vimdoc", "query" } },
  { name = "Regular expressions", ft = {}, parsers = { "regex", "printf" } },
}

local cache = {}

--- Whether `bin` is installed (asked once per program).
function L.has(bin)
  if cache[bin] == nil then
    cache[bin] = vim.fn.executable(bin) == 1
  end
  return cache[bin]
end

--- Forgets what was found (after an install from the menu).
function L.forget()
  cache = {}
end

--- The language of file type `ft`.
function L.of(ft)
  for _, lang in ipairs(L.list) do
    if vim.tbl_contains(lang.ft, ft) then
      return lang
    end
  end
end

--- Every parser the editor knows, each once.
function L.parsers()
  local out, seen = {}, {}
  for _, lang in ipairs(L.list) do
    for _, p in ipairs(lang.parsers or {}) do
      if not seen[p] then
        seen[p] = true
        out[#out + 1] = p
      end
    end
  end
  return out
end

return L
