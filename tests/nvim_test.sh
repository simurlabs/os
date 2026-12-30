#!/usr/bin/env bash
# simurvan:lane arch
# Simurvan's Neovim (ADR 0235), as the packages install it, in a headless
# Neovim with no network:
#  - every source of packaging/simurvan-nvim/PKGBUILD is fetched (or read
#    from NVIM_SOURCE_CACHE) and checked against its SHA-256; the parsers
#    are compiled and the package laid out by its own nvim-pack.sh, beside
#    the simurvan package's config (system/) and the ten themes rendered
#    by SIMURVAN (`simurvan theme render nvim`);
#  - the config loads with no error, and nothing it does reaches the
#    network: the editor runs in a network namespace of its own where
#    unshare can make one (said either way), and a guard records every
#    program it starts and every address it asks for: none may fetch;
#  - every vendored plugin loads and sets up;
#  - every tree-sitter parser loads, and its queries compile;
#  - each theme's colour scheme loads, is the theme's, and its text reads
#    at WCAG AA on the editor's backgrounds;
#  - a theme applied with `simurvan theme apply` recolours a running
#    Neovim through its socket;
#  - a language server attaches to a Lua file (lua-language-server; SKIP,
#    said, when it is not installed);
#  - the Persian layout's keys work in Normal mode;
#  - the start screen draws the Simurgh, its keys and the projects
#    `simurvan project list` gives;
#  - the startup time is said (--startuptime).
#
#   SIMURVAN_BIN=target/debug/simurvan tests/nvim_test.sh   (as tests/run starts it)
#   tests/nvim_test.sh SIMURVAN
#
# Needs nvim, curl, sha256sum, tar and a C compiler (CC, default cc).
# NVIM_TEST_DATA_DIRS: XDG_DATA_DIRS for the editor (where the system's
# neovim-lspconfig and tree-sitter-* parsers are), /usr/local/share:/usr/share
# by default.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# The binary from SIMURVAN_BIN, as tests/run's Arch jobs set it, else $1.
bin=${SIMURVAN_BIN:-${1:-}}
[[ -n $bin ]] || { echo "FAIL no simurvan binary: set SIMURVAN_BIN (or give it as the first argument)"; exit 1; }
SIMURVAN=$(realpath -- "$bin") || { echo "FAIL no simurvan binary at $bin"; exit 1; }
PKG=$ROOT/packaging/simurvan-nvim
CACHE=${NVIM_SOURCE_CACHE:-${TMPDIR:-/tmp}/simurvan-nvim-sources}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
fails=0
passed=0
ok() { printf 'ok   %s\n' "$1"; passed=$((passed + 1)); }
bad() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }
command -v nvim >/dev/null || { echo "FAIL nvim is not installed"; exit 1; }

# The sources, each checked by its SHA-256.
mkdir -p -- "$CACHE" "$work/src"
mapfile -t sources < <(bash -c 'source "$1"; printf "%s\n" "${source[@]}"' _ "$PKG/PKGBUILD")
mapfile -t sums < <(bash -c 'source "$1"; printf "%s\n" "${sha256sums[@]}"' _ "$PKG/PKGBUILD")
if ((${#sources[@]} == ${#sums[@]})); then
    ok "the PKGBUILD has a SHA-256 for each of its ${#sources[@]} sources"
else
    bad "the PKGBUILD has ${#sources[@]} sources and ${#sums[@]} SHA-256 sums"
fi
unpinned=0
fetched_all=1
for i in "${!sources[@]}"; do
    s=${sources[$i]} file=${sources[$i]%%::*} url=${sources[$i]#*::}
    [[ $url =~ /archive/(refs/tags/[^/]+|[0-9a-f]{40})\.tar\.gz$ ]] || { unpinned=1; echo "  not a tag or a commit: $s"; }
    if [[ ! -s $CACHE/$file ]]; then
        if ! curl -fsSL --retry 3 --retry-delay 2 -o "$CACHE/$file.part" "$url" ||
            ! mv -- "$CACHE/$file.part" "$CACHE/$file"; then
            fetched_all=0
            echo "  cannot fetch $url"
            continue
        fi
    fi
    if [[ $(sha256sum <"$CACHE/$file" | cut -d' ' -f1) != "${sums[$i]}" ]]; then
        echo "  $file is not its SHA-256 ${sums[$i]}"
        fetched_all=0
        rm -f -- "$CACHE/$file"
        continue
    fi
    tar -xzf "$CACHE/$file" -C "$work/src" || fetched_all=0
done
check "every source is a release tag or an exact commit" test "$unpinned" = 0
check "every source was fetched and is its SHA-256" test "$fetched_all" = 1
((fetched_all)) || { echo "FAIL the package cannot be laid out without its sources"; exit 1; }

# The package, laid out as its PKGBUILD does, with the simurvan package's
# config and themes beside it.
dest=$work/root
check "the parsers compile" bash "$PKG/nvim-pack.sh" parsers "$work/src" "$work/parsers"
check "the package lays out" bash "$PKG/nvim-pack.sh" install "$work/src" "$work/parsers" "$dest"
share=$dest/usr/share/simurvan/nvim
cp -r -- "$ROOT/system/usr/share/simurvan/nvim/." "$share/"
install -Dm644 -- "$ROOT/system/etc/xdg/nvim/init.lua" "$dest/etc/xdg/nvim/init.lua"
mkdir -p -- "$share/themes"
themes=(night porcelain lapis soar calm sunrise lagoon valley dawn sunset)
for t in "${themes[@]}"; do
    "$SIMURVAN" theme render nvim --theme "$t" --output "$share/themes/$t.lua" || bad "render nvim for $t"
done

# A home of its own, a stand-in simurvan for the projects, and the guard.
home=$work/home
mkdir -p -- "$home/.config" "$work/run" "$work/bin" "$work/proj"
chmod 700 "$work/run"
cat >"$work/bin/simurvan" <<EOF
#!/bin/sh
if [ "\$1 \$2" = "project list" ]; then
    printf '[{"name":"falcon","path":"%s","icon":null}]\n' "$work/proj"
    exit 0
fi
exec "$SIMURVAN" "\$@"
EOF
chmod +x "$work/bin/simurvan"
cat >"$work/guard.lua" <<'EOF'
-- Records every program the editor starts and every address it looks up.
local log = {}
_G.simurvan_test_spawned = log
local function note(cmd)
  if type(cmd) == "table" then
    log[#log + 1] = table.concat(vim.tbl_map(tostring, cmd), " ")
  else
    log[#log + 1] = tostring(cmd)
  end
end
local system = vim.system
vim.system = function(cmd, ...)
  note(cmd)
  return system(cmd, ...)
end
local jobstart = vim.fn.jobstart
vim.fn.jobstart = function(cmd, ...)
  note(cmd)
  return jobstart(cmd, ...)
end
local spawn = vim.uv.spawn
vim.uv.spawn = function(path, opts, ...)
  note({ path, unpack(opts and opts.args or {}) })
  return spawn(path, opts, ...)
end
for _, f in ipairs({ "getaddrinfo", "tcp_connect" }) do
  local orig = vim.uv[f]
  vim.uv[f] = function(...)
    log[#log + 1] = "NETWORK " .. f
    return orig(...)
  end
end
EOF

netns=()
if unshare -rn true 2>/dev/null; then
    netns=(unshare -rn)
    echo "  the editor runs in a network namespace of its own (no network at all)"
else
    echo "  unshare cannot make a network namespace here: the guard alone watches the network"
fi
run_nvim() { # run_nvim ARGS...: the editor as a person with no config of their own
    env -i HOME="$home" XDG_CONFIG_HOME="$home/.config" XDG_DATA_HOME="$home/.local/share" \
        XDG_STATE_HOME="$home/.local/state" XDG_CACHE_HOME="$home/.cache" \
        XDG_CONFIG_DIRS="$dest/etc/xdg" XDG_DATA_DIRS="${NVIM_TEST_DATA_DIRS:-/usr/local/share:/usr/share}" \
        XDG_RUNTIME_DIR="$work/run" SIMURVAN_NVIM_ROOT="$share" TERM=xterm-256color \
        http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 \
        PATH="$work/bin:$PATH" SIMURVAN_TEST_WORK="$work" SIMURVAN_TEST_THEMES="${SIMURVAN_TEST_THEMES:-}" \
        "${netns[@]}" nvim --headless --cmd "luafile $work/guard.lua" "$@"
}

# The checks inside the editor, one result line each.
cat >"$work/check.lua" <<'EOF'
local out = {}
local function res(ok, name, why)
  out[#out + 1] = (ok and "ok   " or "FAIL ") .. name .. ((not ok and why) and (": " .. why) or "")
end
local function skip(name, why)
  out[#out + 1] = "SKIP " .. name .. ": " .. why
end
local work = vim.env.SIMURVAN_TEST_WORK

-- Loaded, with no error.
local msgs = vim.fn.execute("messages")
res(not msgs:match("E%d+:") and not msgs:lower():match("error"), "the config loads with no error", msgs)
res(vim.v.errmsg == "", "no error message was given", vim.v.errmsg)
res(vim.g.colors_name == "simurvan", "the colour scheme is Simurvan's", tostring(vim.g.colors_name))

-- The start screen.
vim.wait(3000, function() return vim.g.simurvan_test_start_drawn end, 20)
local buf = vim.api.nvim_get_current_buf()
local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
res(vim.bo[buf].filetype == "simurvan-start", "the start screen is shown with nothing to open", vim.bo[buf].filetype)
res(text:find("S I M U R V A N", 1, true) ~= nil, "the start screen has its title")
res(text:find("▀██▄▄▄█████▄", 1, true) ~= nil, "the start screen draws the Simurgh")
res(text:find("f  Find a file", 1, true) ~= nil and text:find("p  Projects", 1, true) ~= nil, "the start screen lists its keys")
res(text:find("falcon", 1, true) ~= nil, "the start screen lists simurvan's projects", text)
res(#vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, {}) > 10, "the start screen is coloured")
res(vim.fn.maparg("f", "n", false, true).buffer == 1, "the start screen's keys are its own")

-- The plugins.
local lazy = require("simurvan.lazy")
local installed = lazy.installed()
res(#installed == 17, "the 17 vendored plugins are installed", table.concat(installed, ","))
for _, name in ipairs(installed) do
  local before = vim.v.errmsg
  local ok = lazy.load(name)
  res(ok and vim.v.errmsg == before, "plugin " .. name .. " loads and sets up", vim.v.errmsg)
end
res(pcall(require, "blink.cmp") and require("blink.cmp").get_lsp_capabilities ~= nil, "completion gives the servers its capabilities")

-- The parsers and their queries.
local langs = require("simurvan.languages")
for _, p in ipairs(langs.parsers()) do
  local ok, added = pcall(vim.treesitter.language.add, p)
  if not (ok and added) then
    res(false, "parser " .. p .. " loads", tostring(added))
  else
    require("simurvan.treesitter").queries()
    local bad = {}
    for _, q in ipairs({ "highlights", "injections", "folds", "indents", "locals" }) do
      local qok, err = pcall(vim.treesitter.query.get, p, q)
      if not qok then
        bad[#bad + 1] = q .. ": " .. tostring(err)
      end
    end
    res(#bad == 0, "parser " .. p .. " loads and its queries compile", table.concat(bad, "; "))
  end
end

-- Every theme: the scheme loads, is the theme's, and reads at AA.
local function lum(c)
  local function ch(v)
    v = v / 255
    return v <= 0.03928 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4
  end
  local r, g, b = bit.rshift(c, 16), bit.band(bit.rshift(c, 8), 255), bit.band(c, 255)
  return 0.2126 * ch(r) + 0.7152 * ch(g) + 0.0722 * ch(b)
end
local function contrast(a, b)
  local x, y = lum(a), lum(b)
  if x < y then x, y = y, x end
  return (x + 0.05) / (y + 0.05)
end
local function hl(name)
  return vim.api.nvim_get_hl(0, { name = name, link = false })
end
for _, theme in ipairs(vim.split(vim.env.SIMURVAN_TEST_THEMES or "", " ", { trimempty = true })) do
  vim.env.SIMURVAN_NVIM_THEME = vim.env.SIMURVAN_NVIM_ROOT .. "/themes/" .. theme .. ".lua"
  local ok, err = pcall(vim.cmd.colorscheme, "simurvan")
  local normal = hl("Normal")
  local low = {}
  if ok then
    local bgs = { normal.bg, hl("NormalFloat").bg, hl("CursorLine").bg }
    for _, g in ipairs({ "Normal", "Comment", "LineNr", "CursorLineNr", "String", "Function", "Keyword",
      "@keyword", "@type", "@variable.member", "DiagnosticError", "DiagnosticWarn", "DiagnosticHint",
      "GitSignsAdd", "WhichKeyGroup", "Directory" }) do
      local fg = hl(g).fg
      for _, bg in ipairs(bgs) do
        if fg and bg and contrast(fg, bg) < 4.5 then
          low[#low + 1] = ("%s %.2f"):format(g, contrast(fg, bg))
        end
      end
    end
    for _, g in ipairs({ "Pmenu", "PmenuSel", "StatusLine", "SimurvanStlNormal", "SimurvanStlInsert",
      "Search", "CurSearch", "DiffAdd", "DiffText", "DiagnosticVirtualTextError", "Folded" }) do
      local h = hl(g)
      if h.fg and h.bg and contrast(h.fg, h.bg) < 4.5 then
        low[#low + 1] = ("%s %.2f"):format(g, contrast(h.fg, h.bg))
      end
    end
  end
  res(ok and vim.g.simurvan_theme == theme and normal.bg ~= nil and #low == 0,
    "theme " .. theme .. ": its colour scheme loads and reads at AA",
    ok and (tostring(vim.g.simurvan_theme) .. " " .. table.concat(low, ", ")) or tostring(err))
end

-- A language server.
if vim.fn.executable("lua-language-server") == 1 then
  vim.cmd.edit(work .. "/proj/sample.lua")
  local attached = vim.wait(20000, function()
    local c = vim.lsp.get_clients({ bufnr = 0, name = "lua_ls" })[1]
    return c ~= nil and c.initialized
  end, 100)
  res(attached, "lua-language-server attaches to a Lua file")
  res(vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()] ~= nil, "tree-sitter highlights the Lua file")
else
  skip("lua-language-server attaches to a Lua file", "lua-language-server is not installed here")
end

-- The Persian layout in Normal mode.
vim.cmd.enew()
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "abc", "def", "ghi" })
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vim.api.nvim_feedkeys("ط", "tx", false) -- x
res(vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] == "bc", "Persian ط is x (delete a character)",
  vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
vim.api.nvim_feedkeys("یی", "tx", false) -- dd
res(vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] == "def", "Persian یی is dd (delete the line)",
  vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
vim.api.nvim_feedkeys("آ", "tx", false) -- H: the window's first line
vim.api.nvim_feedkeys("ت", "tx", false) -- j
res(vim.api.nvim_win_get_cursor(0)[1] == 2, "Persian ت is j (down)", tostring(vim.api.nvim_win_get_cursor(0)[1]))
vim.api.nvim_feedkeys("۲ک", "tx", false)
res(vim.o.langmap:find("ضq", 1, true) ~= nil and vim.o.langmap:find("۲2", 1, true) ~= nil, "the langmap maps the Persian letters and digits")

-- Nothing fetched.
local fetch = {}
for _, line in ipairs(_G.simurvan_test_spawned or {}) do
  if line:match("^NETWORK") or line:match("curl") or line:match("wget") or line:match("git clone")
    or line:match("git fetch") or line:match("cargo") or line:match("npm") or line:match("pip ")
    or line:match("tree%-sitter") then
    fetch[#fetch + 1] = line
  end
end
res(#fetch == 0, "nothing reached for the network (" .. #(_G.simurvan_test_spawned or {}) .. " programs started)",
  table.concat(fetch, "; "))

vim.fn.writefile(out, work .. "/results")
vim.cmd("qa!")
EOF

printf 'local M = {}\nfunction M.f(a)\n  return a + 1\nend\nreturn M\n' >"$work/proj/sample.lua"
export SIMURVAN_TEST_THEMES="${themes[*]}"
run_nvim \
    -c 'autocmd User SimurvanStartDrawn let g:simurvan_test_start_drawn = 1' \
    -c "lua vim.defer_fn(function() dofile('$work/check.lua') end, 300)" >"$work/out" 2>&1 &
pid=$!
for _ in $(seq 1 120); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
kill "$pid" 2>/dev/null && echo "  the editor did not finish in 120 s"
wait "$pid" 2>/dev/null
touch "$work/results"
cat "$work/results"
passed=$((passed + $(grep -c '^ok ' "$work/results")))
fails=$((fails + $(grep -c '^FAIL ' "$work/results")))
if ! grep -q '^ok   the config loads' "$work/results"; then
    bad "the checks inside the editor ran"
    echo "  the editor said:"
    sed 's/^/    /' "$work/out"
fi

# A theme applied while the editor runs recolours it through its socket.
sock=$work/run/nvim.4242.0
run_nvim --listen "$sock" >/dev/null 2>&1 &
npid=$!
for _ in $(seq 1 50); do [[ -S $sock ]] && break; sleep 0.2; done
remote() { nvim --server "$sock" --remote-expr "$1" 2>/dev/null; }
before=$(remote 'get(g:, "simurvan_theme", "")')
applied=$(env HOME="$home" XDG_CONFIG_HOME="$home/.config" XDG_STATE_HOME="$home/.local/state" \
    XDG_RUNTIME_DIR="$work/run" "$SIMURVAN" theme apply --theme lagoon 2>&1)
after=$(remote 'get(g:, "simurvan_theme", "")')
bg=$(remote 'printf("#%06X", nvim_get_hl(0, {"name": "Normal"}).bg)')
want_bg=$("$SIMURVAN" theme render nvim --theme lagoon | sed -n 's/^hl(0, "Normal", { fg = "[^"]*", bg = "\([^"]*\)" })$/\1/p')
kill "$npid" 2>/dev/null
wait "$npid" 2>/dev/null
check "a running editor in sunset ($before) is recoloured by \`simurvan theme apply --theme lagoon\` ($after)" \
    test "$before" = sunset -a "$after" = lagoon -a "$bg" = "$want_bg"
check "theme apply says it recoloured the editor" grep -q 'recoloured 1 running Neovim' <<<"$applied"
check "theme apply writes the editor's colours outside ~/.config/nvim" \
    test -s "$home/.config/simurvan/nvim-theme.lua" -a ! -e "$home/.config/nvim"

# A config of the person's own wins, and Simurvan's is not read.
mkdir -p -- "$home/.config/nvim"
echo 'vim.g.mine = 1' >"$home/.config/nvim/init.lua"
own=$(run_nvim -c 'lua io.stdout:write(tostring(vim.g.mine) .. " " .. tostring(package.loaded["simurvan"] ~= nil) .. "\n")' -c 'qa!' 2>&1)
check "a config of your own wins (~/.config/nvim/init.lua): $own" test "$own" = "1 false"
rm -rf -- "$home/.config/nvim"
check "the editor wrote nothing to ~/.config/nvim" test ! -e "$home/.config/nvim"

# How long it takes to start (said; not a gate).
run_nvim --startuptime "$work/startup" -c 'qa!' >/dev/null 2>&1
env -i HOME="$home" PATH="$PATH" nvim --clean --headless --startuptime "$work/clean" -c 'qa!' >/dev/null 2>&1
t=$(awk '/NVIM STARTED/ { print $1 }' "$work/startup" | tail -1)
c=$(awk '/NVIM STARTED/ { print $1 }' "$work/clean" | tail -1)
echo "  startup: ${t:-?} ms with Simurvan's config, ${c:-?} ms with none (--startuptime, headless, this machine)"

echo "nvim_test: $passed passed, $fails failed"
((fails == 0))
