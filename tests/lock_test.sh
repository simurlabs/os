#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the stand-ins
# Audit UI-3: the lock never depends on hypridle being up.
# system/usr/share/simurvan/bin/lock with stand-ins for hyprlock, pidof,
# pgrep, setsid, loginctl, systemctl and notify-send: Lock starts hyprlock itself
# (never only `loginctl lock-session`, which with no hypridle listening
# succeeds and locks nothing); Sleep suspends only once the lock screen is
# up, and when it cannot come up stays awake and says so. Then the wiring:
# the Lock key and the Power panel's Lock and Sleep run it, and hypridle is
# a user service started again when it dies, from the desktop's start;
# hypridle's own lock_cmd counts only this person's hyprlock.
# ADR 0157 (audit RX-UI-1): the idle lock's hyprlock runs in a scope of its
# own, never in hypridle's unit (whose restart stopped it); Hyprland lets a
# new lock screen take over a session whose lock screen died, and the Lock
# key works on the lock screen to start one; no lock passes a grace period.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
LOCK=$ROOT/system/usr/share/simurvan/bin/lock
UNIT=$ROOT/system/usr/lib/systemd/user/simurvan-hypridle.service
AUTOSTART=$ROOT/system/usr/share/simurvan/hypr/autostart.lua
KEYS=$ROOT/system/usr/share/simurvan/hypr/keys.lua
LOOK=$ROOT/system/usr/share/simurvan/hypr/look.lua
POWER=$ROOT/shell/panels/pages/PowerPage.qml
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
bin=$work/bin
mkdir -p "$bin"
export WORK=$work
# Every stand-in logs its call in calls; hyprlock "runs" while the file
# hyprlock-up exists, holding the uid it runs as (HYPRLOCK_STARTS=no: it
# never comes up). pidof sees every account's processes, pgrep -u only
# that uid's, as on a real machine.
for c in loginctl systemctl notify-send; do
    printf '#!/usr/bin/env bash\necho "%s $*" >>"$WORK/calls"\n' "$c" >"$bin/$c"
done
cat >"$bin/hyprlock" <<'S'
#!/usr/bin/env bash
echo "hyprlock $*" >>"$WORK/calls"
[[ ${HYPRLOCK_STARTS:-yes} == yes ]] && id -u >"$WORK/hyprlock-up"
exit 0
S
cat >"$bin/pidof" <<'S'
#!/usr/bin/env bash
[[ $1 == hyprlock && -e $WORK/hyprlock-up ]]
S
cat >"$bin/pgrep" <<'S'
#!/usr/bin/env bash
uid='' exact=false name=''
while (($#)); do
    case $1 in
        -u) uid=$2; shift ;;
        -x) exact=true ;;
        *) name=$1 ;;
    esac
    shift
done
[[ $exact == true && $name == hyprlock && -n $uid && -e $WORK/hyprlock-up ]] &&
    [[ $(cat -- "$WORK/hyprlock-up") == "$uid" ]]
S
# systemd-run: logs, then runs what follows -- (a scope runs it in the
# foreground, as the real one does).
cat >"$bin/systemd-run" <<'S'
#!/usr/bin/env bash
echo "systemd-run $*" >>"$WORK/calls"
while (($#)) && [[ $1 != -- ]]; do shift; done
shift
exec "$@"
S
cat >"$bin/setsid" <<'S'
#!/usr/bin/env bash
echo "setsid $*" >>"$WORK/calls"
[[ $1 == -f ]] && shift
[[ $1 == -- ]] && shift
"$@" &
S
chmod +x "$bin"/*

# lock [ARGS]: run it with the stand-ins first on PATH; its exit in $rc,
# its calls in $calls (one per line).
run_lock() {
    rm -f -- "$work/calls" "$work/hyprlock-up"
    [[ ${UP_BEFORE:-} == yes ]] && id -u >"$work/hyprlock-up"
    [[ ${OTHER_UP:-} == yes ]] && echo 4242 >"$work/hyprlock-up"
    PATH=$bin:$PATH SIMURVAN_LOCK_WAIT_TENTHS=5 SIMURVAN_LOCK_SETTLE=0 bash "$LOCK" "$@" >/dev/null 2>"$work/err"
    rc=$?
    wait
    calls=$(cat -- "$work/calls" 2>/dev/null)
}
has() { grep -qxF -- "$1" <<<"$calls"; }
has_prefix() { grep -q -- "^$1" <<<"$calls"; }
order() { # order A B: A was called before B
    local a b
    a=$(grep -nxF -- "$1" <<<"$calls" | head -n1 | cut -d: -f1)
    b=$(grep -nxF -- "$2" <<<"$calls" | head -n1 | cut -d: -f1)
    [[ -n $a && -n $b ]] && ((a < b))
}

check "the lock program exists" test -f "$LOCK"

# Lock: hyprlock itself, in its own session; never only a request to hypridle.
run_lock
check "lock starts hyprlock itself" has "hyprlock "
check "... in its own session (it outlives the shell that ran it)" has "setsid -f -- hyprlock"
check "... and does not leave the lock to hypridle" test "$(grep -c 'loginctl lock-session' <<<"$calls")" -eq 0
check "... exits 0 once the lock screen is up" test "$rc" -eq 0
check "... suspends nothing" test "$(grep -c '^systemctl' <<<"$calls")" -eq 0

# Already locked: no second hyprlock.
UP_BEFORE=yes run_lock
check "an existing lock screen is not started twice" test "$(grep -c '^hyprlock' <<<"$calls")" -eq 0
check "... and lock still exits 0" test "$rc" -eq 0

# Another person's lock screen (a second session on this machine) is not
# this desktop's: lock still starts this person's own.
OTHER_UP=yes run_lock
check "another account's lock screen does not count as this desktop locked" has "setsid -f -- hyprlock"
check "... and lock exits 0 once its own is up" test "$rc" -eq 0
OTHER_UP=yes run_lock --suspend
check "... nor lets Sleep suspend before its own is up" order "hyprlock " "systemctl suspend"

# Sleep: locked first, then suspended.
run_lock --suspend
check "sleep locks first" order "hyprlock " "systemctl suspend"
check "... then suspends" has "systemctl suspend"
check "... exits 0" test "$rc" -eq 0

# The lock screen never comes up: no suspend into an open desktop; said.
HYPRLOCK_STARTS=no run_lock --suspend
check "sleep with no lock screen does not suspend" test "$(grep -c '^systemctl' <<<"$calls")" -eq 0
check "... says why" has_prefix "notify-send -a Simurvan -u critical Sleep cancelled"
check "... exits 1" test "$rc" -eq 1
HYPRLOCK_STARTS=no run_lock
check "lock with no lock screen says so" has_prefix "notify-send -a Simurvan -u critical The screen could not be locked"
check "... exits 1" test "$rc" -eq 1

# No hyprlock installed: logind's lock (hypridle's lock_cmd) is the way left.
nohl=$work/nohl
mkdir -p "$nohl"
cp -- "$bin"/{loginctl,systemctl,notify-send,pidof,pgrep,setsid} "$nohl/"
rm -f -- "$work/calls" "$work/hyprlock-up"
PATH=$nohl:/usr/bin:/bin SIMURVAN_HYPRLOCK=no-such-hyprlock SIMURVAN_LOCK_WAIT_TENTHS=2 SIMURVAN_LOCK_SETTLE=0 \
    bash "$LOCK" --suspend >/dev/null 2>&1
rc=$?
calls=$(cat -- "$work/calls" 2>/dev/null)
check "with no hyprlock, logind's lock is asked" has "loginctl lock-session"
check "... and nothing is suspended while no lock screen is up" test "$(grep -c '^systemctl' <<<"$calls")" -eq 0
check "... exits 1" test "$rc" -eq 1

PATH=$bin:$PATH bash "$LOCK" --now >/dev/null 2>&1
check "an unknown argument is a usage error (2)" test $? -eq 2

# hypridle's lock_cmd (the idle lock; the lock before a sleep the system
# starts: the lid, the power key). hypridle runs it with /bin/sh -c; it
# must start this person's hyprlock unless their own already runs.
IDLE_CONF=$ROOT/system/usr/share/simurvan/hypr/hypridle.conf
lock_cmd=$(sed -n 's/^[[:space:]]*lock_cmd[[:space:]]*=[[:space:]]*//p' "$IDLE_CONF")
run_idle_lock() {
    rm -f -- "$work/calls" "$work/hyprlock-up"
    [[ ${UP_BEFORE:-} == yes ]] && id -u >"$work/hyprlock-up"
    [[ ${OTHER_UP:-} == yes ]] && echo 4242 >"$work/hyprlock-up"
    PATH=$bin:$PATH /bin/sh -c "$lock_cmd" >/dev/null 2>&1
    calls=$(cat -- "$work/calls" 2>/dev/null)
}
check "hypridle.conf has one lock_cmd" test "$(grep -c '^[[:space:]]*lock_cmd[[:space:]]*=' "$IDLE_CONF")" -eq 1
run_idle_lock
check "the idle lock starts hyprlock" has "hyprlock "
UP_BEFORE=yes run_idle_lock
check "... not a second one over this person's own" test "$(grep -c '^hyprlock' <<<"$calls")" -eq 0
OTHER_UP=yes run_idle_lock
check "... and another account's lock screen does not skip it" has "hyprlock "
# hypridle's default inhibit_sleep = 2 holds a sleep until the session is
# locked only while lock_cmd names hyprlock (and before_sleep_cmd is
# loginctl lock-session).
check "... lock_cmd still names hyprlock" grep -qF hyprlock <<<"$lock_cmd"
check "... before_sleep_cmd still locks through logind" grep -qx '[[:space:]]*before_sleep_cmd = loginctl lock-session' "$IDLE_CONF"
# ADR 0157: hypridle runs lock_cmd as its own child, in its unit's cgroup,
# and systemd stops that whole cgroup when the unit stops or restarts (a
# crash with Restart=on-failure): the lock screen died with it and the
# session stayed locked with nothing on it. The lock gets a scope of its own.
run_idle_lock
check "the idle lock's hyprlock runs in a scope of its own, not in hypridle's unit" \
    has "systemd-run --user --scope --collect --quiet -- hyprlock"
check "... and comes up" has "hyprlock "
# A grace period lets any key unlock a lock screen that just started; with
# restore on, that would be a lock screen started over a locked session.
check "no lock passes hyprlock a grace period" \
    bash -c '! grep -qE -- "(--grace|-g)([[:space:]=]|$)" <<<"$1" && ! grep -qE -- "--grace|HYPRLOCK.*-g" "$2"' _ "$lock_cmd" "$LOCK"
# Hyprland refuses a new lock screen over a locked session whose lock screen
# died unless misc.allow_session_lock_restore is on (it is off by default).
check "Hyprland lets a new lock screen take over a session whose lock screen died" \
    grep -qx '[[:space:]]*allow_session_lock_restore = true,' "$LOOK"

# The wiring.
check "MOD+CTRL+L runs the lock program, on the lock screen too (a dead lock screen is started again)" \
    grep -qxF 'hl.bind(key("CTRL + L"), run("/usr/share/simurvan/bin/lock"), { locked = true })' "$KEYS"
check "no key locks only through logind" test "$(grep -c 'lock-session' "$KEYS")" -eq 0
check "the panel's Lock runs the lock program" grep -qF 'root.act("lock", ["/usr/share/simurvan/bin/lock"])' "$POWER"
check "the panel's Sleep locks, then suspends" grep -qF 'root.act("suspend", ["/usr/share/simurvan/bin/lock", "--suspend"])' "$POWER"
check "the panel never suspends without the lock" test "$(grep -cF '"systemctl", "suspend"' "$POWER")" -eq 0
check "hypridle is a user unit" test -f "$UNIT"
check "... started again when it dies" grep -qx 'Restart=on-failure' "$UNIT"
check "... with Simurvan's config" grep -qx 'ExecStart=/usr/bin/hypridle -c /usr/share/simurvan/hypr/hypridle.conf' "$UNIT"
check "the desktop no longer starts hypridle as a plain process" test "$(grep -c 'exec_cmd("hypridle' "$AUTOSTART")" -eq 0
check "the desktop starts the unit" grep -qF 'systemctl --user restart simurvan-hypridle.service' "$AUTOSTART"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
