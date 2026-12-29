#!/usr/bin/env bash
# shellcheck disable=SC2016  # bash -c and grep read their text as written
# The Install page's Packages section (ADR 0362), read from the files and
# run where it can be:
#  - the package index is made by `simurvan apps index --system` from the
#    synced databases (Rust, never pacman -Si) into /var/cache/simurvan,
#    readable by all, after every transaction by a pacman hook that never
#    blocks or fails one: bounded by a timeout, exit 0 whatever happens
#    (run here with a stand-in simurvan that fails and one that hangs);
#  - the Packages section reads the list file through a FileView, only
#    once the section or a search wants it (no program started when the
#    menu or the page opens, ADR 0312), falls back to the account's own
#    list when the machine's is missing, and says the count in the search
#    field;
#  - a row is the one shared package glyph, the name and its state
#    (Install, Installed, or the job's progress); its Install goes through
#    the confirm sheet of ADR 0258 (`Installs.ask`);
#  - the section sits after a gap below the curated sections, before
#    Installed by you; the search's packages head says Packages;
#  - the 32-bit packages switch row shows only with MULTILIB=off and turns
#    it on through `pkexec simurvan apps multilib on`;
#  - the CLI has `apps index --system` and `apps multilib`, docs/CLI.md a
#    row for each; the ADR and the CHANGELOG say it.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
fails=0
passed=0
ok() { printf 'ok   %s\n' "$1"; passed=$((passed + 1)); }
bad() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }

HOOK=$ROOT/system/usr/share/libalpm/hooks/93-simurvan-packages-index.hook
BIN=$ROOT/system/usr/share/simurvan/bin/packages-index
INSTALLS=$ROOT/shell/services/Installs.qml
VIEW=$ROOT/shell/launcher/install/InstallView.qml
MAIN=$ROOT/crates/simurvan-cli/src/main.rs

# The hook.
check "a post-transaction hook makes the index after every package change" bash -c '
    f=$1; [[ -f $f ]] || exit 1
    body=$(grep -v "^#" "$f")
    grep -qx "Type = Package" <<<"$body" &&
    grep -qx "Operation = Install" <<<"$body" &&
    grep -qx "Operation = Upgrade" <<<"$body" &&
    grep -qx "Operation = Remove" <<<"$body" &&
    grep -qx "Target = \*" <<<"$body" &&
    grep -qx "When = PostTransaction" <<<"$body" &&
    grep -qx "Exec = /usr/share/simurvan/bin/packages-index" <<<"$body" &&
    ! grep -q "AbortOnFail\|NeedsTargets" <<<"$body"' _ "$HOOK"
check "its script runs simurvan apps index --system under a timeout" bash -c '
    grep -q "timeout" "$1" && grep -q "apps index --system" "$1"' _ "$BIN"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
printf '#!/bin/sh\necho broken >&2\nexit 3\n' >"$work/fails"
printf '#!/bin/sh\nexec sleep 30\n' >"$work/hangs"
printf '#!/bin/sh\necho "$@" >"%s/args"\n' "$work" >"$work/records"
chmod +x "$work/fails" "$work/hangs" "$work/records"
if [[ -x $BIN ]]; then
    out=$(SIMURVAN_CLI=$work/fails bash "$BIN" 2>&1)
    check "a failing index never fails the transaction (exit 0, nothing said)" test "$?/$out" = "0/"
    start=$(date +%s)
    SIMURVAN_CLI=$work/hangs SIMURVAN_INDEX_TIMEOUT=1 bash "$BIN"
    rc=$?
    took=$(($(date +%s) - start))
    check "a hanging index is stopped by the timeout and exits 0 (${took}s)" test "$rc" = 0 -a "$took" -le 8
    SIMURVAN_CLI=$work/records bash "$BIN"
    check "it asks for the machine's own index" test "$(cat "$work/args" 2>/dev/null)" = "apps index --system"
else
    bad "the hook's script is there and executable"
fi

# The CLI.
check "simurvan apps index has --system" grep -q 'Index {' "$MAIN"
check "... and apps multilib on" grep -q 'Multilib {' "$MAIN"
check "docs/CLI.md has a row for apps index --system and apps multilib" bash -c '
    grep -q "^| \`simurvan apps index \[--system\]\` |" "$1" && grep -q "^| \`simurvan apps multilib on\` |" "$1"' _ "$ROOT/docs/CLI.md"

# The shell: the list through a FileView, only once wanted.
check "Installs reads the machine's list file through a FileView" bash -c '
    grep -q "FileView" "$1" && grep -q "/var/cache/simurvan/packages.list" "$1"' _ "$INSTALLS"
check "... and the account's own list beside it" grep -q '.cache/simurvan/packages.list' "$INSTALLS"
check "... both read, the newer by the made-at time in its head shows" bash -c '
    grep -q "id: systemFile" "$1" && grep -q "id: userFile" "$1" &&
    grep -q "made=" "$1" && grep -q "function showNewer" "$1" &&
    ! grep -q "useUserList" "$1"' _ "$INSTALLS"
check "... only once the section or a search wants it (empty path before)" bash -c '
    [[ $(grep -c "path: root.packagesWanted" "$1") -ge 3 ]]' _ "$INSTALLS"
check "... read again when a file changes and the account's after each index" bash -c '
    grep -q "watchChanges: true" "$1" && grep -q "onFileChanged" "$1" && grep -q "userFile.reload()" "$1"' _ "$INSTALLS"
check "... the account's list where the CLI writes it: XDG_CACHE_HOME only when absolute" bash -c '
    grep -q "startsWith(\"/\")" "$1"' _ "$INSTALLS"
check "the 32-bit switch reads /etc/simurvan/repo.conf, only once wanted" bash -c '
    grep -q "/etc/simurvan/repo.conf" "$1" && grep -q "multilibOff" "$1"' _ "$INSTALLS"
check "... and turns it on through pkexec simurvan apps multilib on" grep -q '"pkexec", "simurvan", "apps", "multilib", "on"' "$INSTALLS"
check "nothing in Installs runs on the menu's or the page's open for the list" bash -c '
    ! grep -n "onVisibleChanged" "$1"' _ "$INSTALLS"

# The page.
check "the rail has Packages after the sections, before Installed by you" grep -q 'concat(\["packages", "mine"\])' "$VIEW"
check "... after a gap" grep -q 'tab.packagesTab' "$VIEW"
check "the search field says how many packages there are" grep -q '"Search " + ' "$VIEW"
check "a package row is the shared package glyph, the name and its state" bash -c '
    grep -q "kind: \"plain\"" "$1" && grep -q ": \"package\"" "$1" && grep -q "Installed" "$1"' _ "$VIEW"
check "a package's Install or Remove goes through the confirm sheet (ADR 0258)" grep -q 'r.kind === "plain"' "$VIEW"
check "the switch's own word while it runs (Turning on), before the generic job word" bash -c '
    body=$(sed -n "/function actionText/,/^    }/p" "$1")
    sw=$(grep -n "r.kind === \"switch\"" <<<"$body" | head -1 | cut -d: -f1)
    gen=$(grep -n "\"Installing\" : \"Removing\"" <<<"$body" | head -1 | cut -d: -f1)
    [[ -n $sw && -n $gen && $sw -lt $gen ]] && grep -q "\"Turning on\"" <<<"$body"' _ "$VIEW"
check "the switch row shows only while multilib is off" grep -q 'Installs.multilibOff' "$VIEW"
check "the search's packages head says Packages" bash -c '
    grep -q "kind: \"head\", text: \"Packages\"" "$1" && ! grep -q "From the repositories" "$1"' _ "$VIEW"
check "the package glyph is in the shell's icon set" grep -q '"package"' "$ROOT/shell/components/Icons.js"

# The record.
check "ADR 0362 is written and indexed" bash -c '
    compgen -G "$1/docs/adr/0362-*.md" >/dev/null && grep -q "^| \[0362\](0362-" "$1/docs/adr/README.md"' _ "$ROOT"
check "the CHANGELOG says it under Unreleased" bash -c '
    awk "/^## \\[Unreleased\\]/{u=1; next} /^## \\[/{u=0} u" "$1" | grep -q "ADR 0362"' _ "$ROOT/CHANGELOG.md"

printf '%d passed, %d failed\n' "$passed" "$fails"
((fails == 0))
