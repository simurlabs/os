#!/usr/bin/env bash
# simurvan:lane arch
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
WIN=$ROOT/shell/bar/UpdateWindow.qml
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
A=$t/run/$me/hypr/sigA B=$t/run/$me/hypr/sigB

bash "$BIN" --pause
ok "pause: each desktop stops reloading by itself" bash -c "grep -c 'disable_autoreload = true' '$t/calls' | grep -qx 2"
ok "pause: each desktop hides config errors" bash -c "grep -c 'suppress_errors = true' '$t/calls' | grep -qx 2"
ok "pause: no reload" lacks "$t/calls" " reload$"
ok "pause: the shell is not marked yet" test ! -e "$t/run/$me/simurvan-shell-stale"
ok "pause: each paused desktop is marked so, in its own instance dir" bash -c "[[ -e '$A/simurvan-paused' && -e '$B/simurvan-paused' ]]"
: >"$t/calls"

bash "$BIN"
ok "post: a desktop on its own binary reads its config once" bash -c "grep -cx 'sigA reload' '$t/calls' | grep -qx 1"
ok "post: the reload brings back reload and errors as the user set them (no forced value)" lacks "$t/calls" "eval"
ok "post: a desktop that read its config is no longer paused" test ! -e "$A/simurvan-paused"
ok "post: a replaced compositor reads no config it predates" lacks "$t/calls" "^sigB (reload|eval)"
ok "post: the replaced compositor is marked for a restart, in its own instance dir" test -e "$B/simurvan-desktop-stale"
ok "post: the replaced compositor's pause is now its stale mark's (nothing resumes it)" test ! -e "$B/simurvan-paused"
ok "post: the mark is not the whole login's (a new Hyprland is not replaced)" test ! -e "$t/run/$me/simurvan-desktop-stale"
ok "post: the shell is marked stale" test -e "$t/run/$me/simurvan-shell-stale"

# shell-after-update: exactly once, never under pacman.
cat >"$t/bin/simurvan" <<SH
#!/usr/bin/env bash
echo "\$*" >>"$t/restarts"
SH
chmod +x "$t/bin/simurvan"
printf '#!/bin/sh\nexit 1\n' >"$t/bin/false-cli"
chmod +x "$t/bin/false-cli"
export SIMURVAN_LOCK=$t/db.lck XDG_RUNTIME_DIR=$t/run/$me SIMURVAN_SETTLE=0.2 SIMURVAN_CLI=$t/bin/simurvan
: >"$t/db.lck"
bash "$AFTER" &
p1=$!
bash "$AFTER" &
p2=$!
bash "$AFTER" &
p3=$!
# Each helper is in its wait on the held lock (its sleep), bounded.
waiting() {
    local p n
    for _ in $(seq 1 100); do
        n=0
        for p in "$p1" "$p2" "$p3"; do pgrep -P "$p" -x sleep >/dev/null && n=$((n + 1)); done
        ((n == 3)) && return 0
        sleep 0.05
    done
    return 1
}
ok "every helper waits on pacman's lock" waiting
ok "no restart while pacman holds its lock" test ! -e "$t/restarts"
rm -f "$t/db.lck"
wait "$p1" "$p2" "$p3"
ok "one restart after the transaction, however many asked" bash -c "[[ \$(wc -l <'$t/restarts') -eq 1 ]]"
ok "it is the safe shell restart" has "$t/restarts" "restart shell"
ok "the mark is used up" test ! -e "$t/run/$me/simurvan-shell-stale"
bash "$AFTER"
ok "no mark: no restart" bash -c "[[ \$(wc -l <'$t/restarts') -eq 1 ]]"

# A restart that fails keeps the mark, for the next look.
: >"$t/run/$me/simurvan-shell-stale"
SIMURVAN_CLI=$t/bin/false-cli bash "$AFTER"
ok "a failed restart puts the mark back" test -e "$t/run/$me/simurvan-shell-stale"
rm -f "$t/run/$me/simurvan-shell-stale"

# --resume: a desktop still paused once pacman is done (the transaction
# failed before its post hook) reads its config again, once.
: >"$t/calls"
: >"$A/simurvan-paused"
: >"$t/db.lck"
HYPRLAND_INSTANCE_SIGNATURE=sigA bash "$AFTER" --resume &
pr=$!
sleep 0.3
ok "resume: not while pacman holds its lock" test ! -s "$t/calls"
rm -f "$t/db.lck"
wait "$pr"
ok "resume: the paused desktop reads its config again" has "$t/calls" "sigA reload"
ok "resume: and is no longer paused" test ! -e "$A/simurvan-paused"
HYPRLAND_INSTANCE_SIGNATURE=sigA bash "$AFTER" --resume
ok "resume: not paused, nothing" test "$(wc -l <"$t/calls")" -eq 1
# A replaced Hyprland is never read again, even if a paused mark is left
# beside its stale mark (review on #411).
: >"$t/calls"
: >"$B/simurvan-paused"
HYPRLAND_INSTANCE_SIGNATURE=sigB bash "$AFTER" --resume
ok "resume: a replaced desktop reads no config it predates" test ! -s "$t/calls"
rm -f "$B/simurvan-paused"

# Never blocks pacman (review on #411): a lock file the user made a pipe,
# a desktop that never answers, many desktops: all bounded, a clean end.
mkdir -p "$t/run/$me/hypr/sigF" "$t/run/$me/hypr/sigH"
python3 - "$t/run/$me/hypr/sigF/.socket.sock" "$t/run/$me/hypr/sigH/.socket.sock" <<'PY'
import socket, sys
for p in sys.argv[1:]:
    s = socket.socket(socket.AF_UNIX)
    s.bind(p)
PY
mkfifo "$t/run/$me/hypr/sigF/hyprland.lock"
cat >"$t/bin/hyprctl-hang" <<SH
#!/usr/bin/env bash
printf '%s %s\n' "\$HYPRLAND_INSTANCE_SIGNATURE" "\$*" >>"$t/calls"
[[ \$HYPRLAND_INSTANCE_SIGNATURE == sigH ]] && exec sleep 60
exit 0
SH
chmod +x "$t/bin/hyprctl-hang"
: >"$t/calls"
rm -f "$t/run/$me/hypr/"*/simurvan-paused
s0=$SECONDS
SIMURVAN_HYPRCTL=$t/bin/hyprctl-hang SIMURVAN_HYPRCTL_LIMIT=1 timeout 30 bash "$BIN" --pause
rc=$?
ok "pause: a desktop that never answers is left, and the hook ends well" test "$rc" -eq 0
ok "pause: a desktop that never answers is not marked paused" test ! -e "$t/run/$me/hypr/sigH/simurvan-paused"
SIMURVAN_HYPRCTL=$t/bin/hyprctl-hang SIMURVAN_HYPRCTL_LIMIT=1 timeout 30 bash "$BIN"
rc=$?
ok "post: a lock file that is a pipe never holds the hook" test "$rc" -eq 0
ok "post: bounded however many desktops do not answer" test $((SECONDS - s0)) -lt 15
ok "post: the desktop behind the pipe still reads its config" has "$t/calls" "sigF reload"
: >"$t/calls"
SIMURVAN_HYPRCTL=$t/bin/hyprctl-hang SIMURVAN_DEADLINE=0 bash "$BIN"
ok "past its deadline the hook touches no desktop, and ends well" bash -c "[[ \$? -eq 0 && ! -s '$t/calls' ]]"

# The shell: one path to its restart, the mark; a replaced desktop asks calmly.
ok "the shell restarts through shell-after-update" hasin "$UPD" '"/usr/share/simurvan/bin/shell-after-update"'
ok "the shell watches its stale mark" hasin "$UPD" "simurvan-shell-stale"
ok "a replaced desktop asks for a restart, never forces one" hasin "$UPD" 'rebootWhy = "desktop"'
ok "the panel no longer restarts on its own" lacks "$UPD" '"restart", "shell"'
ok "the desktop marks are its own Hyprland's" hasin "$UPD" 'HYPRLAND_INSTANCE_SIGNATURE'
ok "a desktop still paused after pacman is resumed" hasin "$UPD" '"--resume"'
ok "the update window offers the restart a replaced desktop needs" hasin "$WIN" 'Updates.rebootWhy === "desktop"'

echo "update_restart: $PASS passed, $FAIL failed"
((FAIL == 0))
