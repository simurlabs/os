-- The vendored plugins (ADR 0235), each set up the first time it is
-- needed. Every float is square and every colour is the theme's (the
-- scheme sets each plugin's groups).
local lazy = require("simurvan.lazy")
local langs = require("simurvan.languages")
local spec = lazy.spec

spec("mini.icons", {
  config = function()
    local icons = require("mini.icons")
    icons.setup()
    -- The plugins that ask for nvim-web-devicons get mini.icons.
    icons.mock_nvim_web_devicons()
  end,
})

spec("which-key.nvim", {
  deps = { "mini.icons" },
  config = function()
    local wk = require("which-key")
    wk.setup({
      preset = "helix",
      delay = 300,
      win = { border = "single", title = " Keys ", title_pos = "center" },
      icons = { rules = false, separator = "→" },
    })
    wk.add(require("simurvan.keys").groups)
  end,
})

spec("gitsigns.nvim", {
  config = function()
    require("gitsigns").setup({
      signs = {
        add = { text = "▎" },
        change = { text = "▎" },
        delete = { text = "▁" },
        topdelete = { text = "▔" },
        changedelete = { text = "▎" },
        untracked = { text = "┆" },
      },
      preview_config = { border = "single" },
      on_attach = function(buf)
        local gs = require("gitsigns")
        local function map(mode, lhs, rhs, desc)
          vim.keymap.set(mode, lhs, rhs, { buffer = buf, desc = desc })
        end
        map("n", "]h", function()
          gs.nav_hunk("next")
        end, "Next change")
        map("n", "[h", function()
          gs.nav_hunk("prev")
        end, "Previous change")
        map("n", "<leader>gs", gs.stage_hunk, "Stage this change")
        map("n", "<leader>gr", gs.reset_hunk, "Undo this change")
        map("x", "<leader>gs", function()
          gs.stage_hunk({ vim.fn.line("."), vim.fn.line("v") })
        end, "Stage the lines")
        map("n", "<leader>gS", gs.stage_buffer, "Stage the file")
        map("n", "<leader>gp", gs.preview_hunk_inline, "Show this change")
        map("n", "<leader>gb", function()
          gs.blame_line({ full = true })
        end, "Who wrote this line")
        map("n", "<leader>gB", gs.blame, "Who wrote the file")
        map({ "o", "x" }, "ih", gs.select_hunk, "A change")
      end,
    })
  end,
})

spec("friendly-snippets", {})

spec("blink.cmp", {
  deps = { "friendly-snippets" },
  config = function()
    require("blink.cmp").setup({
      keymap = { preset = "enter" },
      appearance = { nerd_font_variant = "mono" },
      completion = {
        list = { selection = { preselect = true, auto_insert = false } },
        menu = {
          border = "single",
          draw = {
            treesitter = { "lsp" },
            columns = { { "kind_icon" }, { "label", "label_description", gap = 1 }, { "source_name" } },
          },
        },
        documentation = { auto_show = true, auto_show_delay_ms = 200, window = { border = "single" } },
        ghost_text = { enabled = true },
      },
      signature = { enabled = true, window = { border = "single" } },
      sources = { default = { "lsp", "path", "snippets", "buffer" } },
      -- Matched in Lua: no library to download or build.
      fuzzy = { implementation = "lua", prebuilt_binaries = { download = false } },
      cmdline = { enabled = true },
    })
  end,
})

spec("conform.nvim", {
  config = function()
    local by_ft = {}
    for _, lang in ipairs(langs.list) do
      local list = {}
      for _, f in ipairs(lang.format or {}) do
        list[#list + 1] = f[1]
      end
      if #list > 0 then
        for _, ft in ipairs(lang.ft) do
          -- Go: gofumpt where it is installed, else gofmt.
          by_ft[ft] = lang.name == "Go" and { "gofumpt", "gofmt", stop_after_first = true } or list
        end
      end
    end
    require("conform").setup({
      formatters_by_ft = by_ft,
      default_format_opts = { lsp_format = "fallback" },
      notify_no_formatters = false,
    })
  end,
})

spec("nvim-lint", {
  config = function()
    local lint = require("lint")
    local by_ft = {}
    for _, lang in ipairs(langs.list) do
      for _, l in ipairs(lang.lint or {}) do
        for _, ft in ipairs(lang.ft) do
          by_ft[ft] = by_ft[ft] or {}
          table.insert(by_ft[ft], l)
        end
      end
    end
    lint.linters_by_ft = {}
    lint.simurvan = by_ft
  end,
})

spec("nvim-nio", {})
spec("plenary.nvim", {})

spec("nvim-dap", {
  config = function()
    require("simurvan.dap").setup()
  end,
})

spec("nvim-dap-ui", {
  deps = { "nvim-dap", "nvim-nio" },
  config = function()
    local dap, ui = require("dap"), require("dapui")
    ui.setup({ floating = { border = "single" } })
    dap.listeners.after.event_initialized["simurvan"] = ui.open
    dap.listeners.before.event_terminated["simurvan"] = ui.close
    dap.listeners.before.event_exited["simurvan"] = ui.close
  end,
})

spec("neotest-python", {})

spec("neotest", {
  deps = { "nvim-nio", "plenary.nvim", "nvim-treesitter" },
  config = function()
    local adapters = {}
    if lazy.load("neotest-python") then
      adapters[#adapters + 1] = require("neotest-python")({ dap = { justMyCode = false } })
    end
    require("simurvan.treesitter").queries()
    require("neotest").setup({
      adapters = adapters,
      floating = { border = "single" },
      status = { virtual_text = true },
      output = { open_on_run = true },
    })
  end,
})

spec("diffview.nvim", {
  deps = { "mini.icons" },
  config = function()
    require("diffview").setup({
      enhanced_diff_hl = true,
      view = { merge_tool = { layout = "diff3_mixed" } },
    })
  end,
})

spec("fzf-lua", {
  deps = { "mini.icons" },
  config = function()
    require("fzf-lua").setup({
      fzf_colors = true,
      winopts = {
        border = "single",
        height = 0.85,
        width = 0.85,
        preview = { border = "single", layout = "flex", flip_columns = 140, scrollbar = false },
      },
      hls = { border = "FloatBorder", preview_border = "FloatBorder" },
      files = { cwd_prompt = false, formatter = "path.filename_first" },
      oldfiles = { include_current_session = true },
      grep = { rg_glob = true },
      keymap = { fzf = { ["ctrl-q"] = "select-all+accept" } },
    })
    require("fzf-lua").register_ui_select()
  end,
})

spec("oil.nvim", {
  deps = { "mini.icons" },
  config = function()
    require("oil").setup({
      default_file_explorer = true,
      columns = { "icon" },
      delete_to_trash = true,
      skip_confirm_for_simple_edits = true,
      view_options = { show_hidden = true },
      float = { border = "single", max_width = 0.7, max_height = 0.8 },
      confirmation = { border = "single" },
      progress = { border = "single" },
      keymaps_help = { border = "single" },
      watch_for_changes = true,
    })
  end,
})

spec("nvim-treesitter", {})

-- Commands that load their plugin on first use.
for cmd, name in pairs({
  DiffviewOpen = "diffview.nvim",
  DiffviewFileHistory = "diffview.nvim",
  DiffviewClose = "diffview.nvim",
  Oil = "oil.nvim",
  FzfLua = "fzf-lua",
  Gitsigns = "gitsigns.nvim",
  Neotest = "neotest",
  ConformInfo = "conform.nvim",
  WhichKey = "which-key.nvim",
}) do
  lazy.command(cmd, name)
end

-- What needs no key: the key guide once the editor is up, git signs and
-- the linters on the first file, completion on the first insert.
lazy.on("UIEnter", function()
  vim.defer_fn(function()
    lazy.load("which-key.nvim")
  end, 20)
end)
lazy.on({ "BufReadPost", "BufNewFile" }, function()
  vim.schedule(function()
    lazy.load("gitsigns.nvim")
  end)
end)
lazy.on({ "InsertEnter", "CmdlineEnter" }, function()
  lazy.load("blink.cmp")
end)

-- A directory given on the command line opens in oil.
local arg = vim.fn.argv(0)
if type(arg) == "string" and arg ~= "" and vim.fn.isdirectory(arg) == 1 then
  lazy.load("oil.nvim")
end

local aug = vim.api.nvim_create_augroup("simurvan.tools", { clear = true })

-- Formatting on save, unless turned off (<leader>uf): conform with the
-- language's formatter, else the language server's.
vim.api.nvim_create_autocmd("BufWritePre", {
  group = aug,
  callback = function(ev)
    if not vim.g.simurvan_autoformat or vim.b[ev.buf].simurvan_autoformat == false then
      return
    end
    if vim.bo[ev.buf].buftype ~= "" then
      return
    end
    local conform = lazy.use("conform.nvim", "conform")
    if conform then
      conform.format({ bufnr = ev.buf, timeout_ms = 1500 })
    end
  end,
})

-- Linters, where installed and (for some) configured in the project.
local function lint(buf)
  local by_ft = (lazy.use("nvim-lint", "lint") or {}).simurvan
  if not by_ft then
    return
  end
  local names = {}
  for _, l in ipairs(by_ft[vim.bo[buf].filetype] or {}) do
    local configured = not l.config
      or vim.fs.find(l.config, { upward = true, path = vim.fs.dirname(vim.api.nvim_buf_get_name(buf)) })[1]
    if langs.has(l[2]) and configured then
      names[#names + 1] = l[1]
    end
  end
  if #names > 0 then
    require("lint").try_lint(names)
  end
end
vim.api.nvim_create_autocmd({ "BufReadPost", "BufWritePost", "InsertLeave" }, {
  group = aug,
  callback = function(ev)
    if vim.bo[ev.buf].buftype == "" and langs.of(vim.bo[ev.buf].filetype) and (langs.of(vim.bo[ev.buf].filetype).lint) then
      lint(ev.buf)
    end
  end,
})
