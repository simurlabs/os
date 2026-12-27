#!/usr/bin/env bash
# ADR 0351: after an update no Quickshell or Hyprland error shows. Before
# the transaction every desktop stops reloading by itself and hides config
# errors; after it each desktop reads its config once (not one whose
# compositor binary was replaced: that one is marked for a restart), and
# the shell is marked stale. shell-after-update then starts the shell again
# exactly once, only after pacman is done.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
HOOKS=$ROOT/system/usr/share/libalpm/hooks
PRE=$HOOKS/91-simurvan-desktop-pause.hook
POST=$HOOKS/92-simurvan-desktop-reload.hook
BIN=$ROOT/system/usr/share/simurvan/bin/desktop-reload
AFTER=$ROOT/system/usr/share/simurvan/bin/shell-after-update
UPD=$ROOT/shell/services/Updates.qml
SHELLQML=$ROOT/shell/shell.qml
PASS=0 FAIL=0
ok() {
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL $name"; fi
}
has() { grep -qxF -- "$2" "$1"; }
hasin() { grep -qF -- "$2" "$1"; }
lacks() { ! grep -qE -- "$2" "$1"; }

# The hooks.
ok "a hook runs before the transaction" has "$PRE" "When = PreTransaction"
ok "it pauses the desktops" has "$PRE" "Exec = /usr/share/simurvan/bin/desktop-reload --pause"
for h in "$PRE" "$POST"; do
    for t in usr/share/simurvan/hypr/* usr/share/simurvan/shell/* usr/bin/Hyprland usr/bin/quickshell usr/lib/qt6/* usr/lib/libQt6*; do
        ok "$(basename "$h") watches $t" has "$h" "Target = $t"
    done
    ok "$(basename "$h") never stops the transaction" lacks "$h" "AbortOnFail|NeedsTargets"
done
ok "the post hook runs after the transaction" has "$POST" "When = PostTransaction"

# Quickshell never reloads half-replaced files by itself.
ok "the installed shell does not watch its own files" hasin "$SHELLQML" "Quickshell.watchFiles = false"

t=$(mktemp -d)
trap 'rm -rf -- "$t"' EXIT
me=$(id -u)
mkdir -p "$t/run/$me/hypr/sigA" "$t/run/$me/hypr/sigB" "$t/bin" "$t/proc/111" "$t/proc/222"
python3 - "$t/run/$me/hypr/sigA/.socket.sock" "$t/run/$me/hypr/sigB/.socket.sock" <<'PY'
import socket, sys
for p in sys.argv[1:]:
    s = socket.socket(socket.AF_UNIX)
    s.bind(p)
PY
echo 111 >"$t/run/$me/hypr/sigA/hyprland.lock"
echo 222 >"$t/run/$me/hypr/sigB/hyprland.lock"
ln -s /usr/bin/Hyprland "$t/proc/111/exe"
ln -s "/usr/bin/Hyprland (deleted)" "$t/proc/222/exe"
cat >"$t/bin/hyprctl" <<SH
#!/usr/bin/env bash
printf '%s %s\n' "\$HYPRLAND_INSTANCE_SIGNATURE" "\$*" >>"$t/calls"
SH
chmod +x "$t/bin/hyprctl"
export SIMURVAN_RUN_USER=$t/run SIMURVAN_HYPRCTL=$t/bin/hyprctl SIMURVAN_PROC=$t/proc

bash "$BIN" --pause
ok "pause: each desktop stops reloading by itself" bash -c "grep -c 'disable_autoreload = true' '$t/calls' | grep -qx 2"
ok "pause: each desktop hides config errors" bash -c "grep -c 'suppress_errors = true' '$t/calls' | grep -qx 2"
ok "pause: no reload" lacks "$t/calls" " reload$"
ok "pause: the shell is not marked yet" test ! -e "$t/run/$me/simurvan-shell-stale"
: >"$t/calls"

bash "$BIN"
ok "post: a desktop on its own binary reads its config once" bash -c "grep -cx 'sigA reload' '$t/calls' | grep -qx 1"
ok "post: its reload and errors come back after the reload" hasin "$t/calls" "sigA eval hl.config({ misc = { disable_autoreload = false }, debug = { suppress_errors = false } })"
ok "post: a replaced compositor reads no config it predates" lacks "$t/calls" "^sigB (reload|eval)"
ok "post: the replaced compositor is marked for a restart" test -e "$t/run/$me/simurvan-desktop-stale"
ok "post: the shell is marked stale" test -e "$t/run/$me/simurvan-shell-stale"

# shell-after-update: exactly once, never under pacman.
cat >"$t/bin/simurvan" <<SH
#!/usr/bin/env bash
echo "\$*" >>"$t/restarts"
SH
chmod +x "$t/bin/simurvan"
export SIMURVAN_LOCK=$t/db.lck XDG_RUNTIME_DIR=$t/run/$me SIMURVAN_SETTLE=0.2 SIMURVAN_CLI=$t/bin/simurvan
: >"$t/db.lck"
bash "$AFTER" &
p1=$!
bash "$AFTER" &
p2=$!
bash "$AFTER" &
p3=$!
sleep 0.6
ok "no restart while pacman holds its lock" test ! -e "$t/restarts"
rm -f "$t/db.lck"
wait "$p1" "$p2" "$p3"
ok "one restart after the transaction, however many asked" bash -c "[[ \$(wc -l <'$t/restarts') -eq 1 ]]"
ok "it is the safe shell restart" has "$t/restarts" "restart shell"
ok "the mark is used up" test ! -e "$t/run/$me/simurvan-shell-stale"
bash "$AFTER"
ok "no mark: no restart" bash -c "[[ \$(wc -l <'$t/restarts') -eq 1 ]]"

# The shell: one path to its restart, the mark; a replaced desktop asks calmly.
ok "the shell restarts through shell-after-update" hasin "$UPD" '"/usr/share/simurvan/bin/shell-after-update"'
ok "the shell watches its stale mark" hasin "$UPD" "simurvan-shell-stale"
ok "a replaced desktop asks for a restart, never forces one" hasin "$UPD" 'rebootWhy = "desktop"'
ok "the panel no longer restarts on its own" lacks "$UPD" '"restart", "shell"'

echo "update_restart: $PASS passed, $FAIL failed"
((FAIL == 0))
