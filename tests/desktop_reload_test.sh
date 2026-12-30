#!/usr/bin/env bash
# simurvan:lane arch
# ADR 0338: after a transaction that changed Simurvan's Hyprland files,
# every running Hyprland reads its config again, as its own user, and
# nothing stops the transaction.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
HOOK=$ROOT/system/usr/share/libalpm/hooks/92-simurvan-desktop-reload.hook
BIN=$ROOT/system/usr/share/simurvan/bin/desktop-reload
PASS=0 FAIL=0
# ok NAME COMMAND...: one check, passed when COMMAND succeeds.
ok() {
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL $name"; fi
}
has() { grep -qxF -- "$2" "$1"; }
lacks() { ! grep -qE -- "$2" "$1"; }

ok "the hook runs after the transaction" has "$HOOK" "When = PostTransaction"
ok "the hook watches paths" has "$HOOK" "Type = Path"
ok "the hook watches Simurvan's Hyprland files" has "$HOOK" "Target = usr/share/simurvan/hypr/*"
ok "the hook runs desktop-reload" has "$HOOK" "Exec = /usr/share/simurvan/bin/desktop-reload"
ok "it never stops the transaction (no AbortOnFail)" lacks "$HOOK" "AbortOnFail|NeedsTargets"
# The Shell job lints desktop-reload (shellcheck) with every system script
# (ci.yml: system/usr/share/simurvan/bin/*), where shellcheck is installed.

t=$(mktemp -d)
trap 'rm -rf -- "$t"' EXIT
me=$(id -u)
mkdir -p "$t/run/$me/hypr/sigA" "$t/run/$me/hypr/sigB" "$t/run/abc/hypr/sigC" "$t/bin"
python3 - "$t/run/$me/hypr/sigA/.socket.sock" "$t/run/abc/hypr/sigC/.socket.sock" <<'PY'
import socket, sys
for p in sys.argv[1:]:
    s = socket.socket(socket.AF_UNIX)
    s.bind(p)
PY
: >"$t/run/$me/hypr/sigB/.socket.sock" # a plain file: no desktop there
cat >"$t/bin/hyprctl" <<SH
#!/usr/bin/env bash
printf '%s %s %s\n' "\$HYPRLAND_INSTANCE_SIGNATURE" "\$XDG_RUNTIME_DIR" "\$*" >>"$t/calls"
SH
chmod +x "$t/bin/hyprctl"
SIMURVAN_RUN_USER=$t/run SIMURVAN_HYPRCTL=$t/bin/hyprctl bash "$BIN"
ok "it ends well whatever it meets" test $? -eq 0
ok "each running desktop of this user is reloaded, with its own runtime dir" has "$t/calls" "sigA $t/run/$me reload"
ok "a socket that is not one, or a runtime dir that is not a user id, is left" lacks "$t/calls" "sigB|sigC"
ok "one reload per desktop" test "$(grep -c " reload$" "$t/calls")" -eq 1
SIMURVAN_RUN_USER=$t/none SIMURVAN_HYPRCTL=$t/bin/false bash "$BIN"
ok "no desktop at all: nothing, and still a clean end" test $? -eq 0

echo "desktop reload: $PASS passed, $FAIL failed"
((FAIL == 0))
