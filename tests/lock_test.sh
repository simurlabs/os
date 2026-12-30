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
# ADR 0158 (audit RX-UI-3): hypridle is never given up for good during a
# session (five failures in 30 s left it failed, and the lid then slept the
# machine unlocked), and a stop the desktop did not ask for is said once.
# ADR 0243: the lock screen's guard. hyprlock draws the way the compositor
# draws (with the GPU unless machine.txt says every card draws in
# software, or this session's clients were forced into software), never
# with the software set it inherits otherwise; a lock screen that dies
# (a stand-in that segfaults) is started again the other way, at most
# SIMURVAN_LOCK_TRIES times, and the way that worked is kept for this
# Hyprland instance; in software a lock screen with blur gets a copy
# without it; the end of the session is no failure; hypridle's lock goes
# through the same program.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
LOCK=$ROOT/system/usr/share/simurvan/bin/lock
UNIT=$ROOT/system/usr/lib/systemd/user/simurvan-hypridle.service
AUTOSTART=$ROOT/system/usr/share/simurvan/hypr/autostart.lua
KEYS=$ROOT/system/usr/share/simurvan/hypr/keys.lua
LOOK=$ROOT/system/usr/share/simurvan/hypr/look.lua
POWER=$ROOT/shell/panels/power/PowerPage.qml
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
how=gpu; [[ ${LIBGL_ALWAYS_SOFTWARE:-} == 1 ]] && how=software
echo "draw $how" >>"$WORK/calls"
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
# hyprctl -j monitors: this Hyprland's screens. While this person's hyprlock
# runs, Hyprland holds the session locked and every screen's
# solitaryBlockedBy names LOCK, as Hyprland 0.57.2 prints it
# (src/ipc/s1/Commands.cpp); HYPR_LOCKS=no: a hyprlock that never takes
# the session lock (it has not connected yet, or Hyprland refused it).
cat >"$bin/hyprctl" <<'S'
#!/usr/bin/env bash
[[ $* == "-j monitors" ]] || exit 1
[[ -e $WORK/hypr-gone ]] && exit 1
blocked=null
if [[ ${HYPR_LOCKS:-yes} == yes && -e $WORK/hyprlock-up && $(cat -- "$WORK/hyprlock-up") == "$(id -u)" ]]; then
    blocked='["LOCK","WORKSPACE"]'
fi
printf '[{"id": 0, "name": "eDP-1", "description": "LOCK panel", "solitaryBlockedBy": %s, "tearingBlockedBy": null}]\n' "$blocked"
S
# fprintd-list: a finger set for this person while finger-set exists;
# ADR 0326. (fc-list is not asked here: only the glyph asks.) It answers
# after LIST_SLEEP seconds (a reader fprintd wakes for).
cat >"$bin/fprintd-list" <<'S'
#!/usr/bin/env bash
echo "fprintd-list $*" >>"$WORK/calls"
sleep "${LIST_SLEEP:-0}"
if [[ -e $WORK/finger-set ]]; then
    printf 'Fingerprints for user %s on Goodix MOC Fingerprint Sensor (press):\n - #0: right-index-finger\n' "$1"
else
    printf 'User %s has no fingers enrolled for Goodix MOC Fingerprint Sensor.\n' "$1"
fi
S
# simurvan: `theme still` (ADR 0357) taking STILL_SLEEP seconds; it says
# when it starts and when it is done.
cat >"$bin/simurvan" <<'S'
#!/usr/bin/env bash
echo "simurvan $*" >>"$WORK/calls"
sleep "${STILL_SLEEP:-0}"
echo "simurvan done" >>"$WORK/calls"
S
# logger: logs what the guard says.
cat >"$bin/logger" <<'S'
#!/usr/bin/env bash
echo "logger $*" >>"$WORK/calls"
S
chmod +x "$bin"/*
export XDG_RUNTIME_DIR=$work/xdg-run HYPRLAND_INSTANCE_SIGNATURE=sig1 USER=saman
unset SIMURVAN_LOCK_FINGERPRINT
mkdir -p "$XDG_RUNTIME_DIR"
GUARD_FILE=$XDG_RUNTIME_DIR/simurvan/lock-guard
MODE_FILE=$XDG_RUNTIME_DIR/simurvan/lock-mode
REAL_LOCK=$(readlink -f -- "$LOCK")
# The guard runs on after lock returns: wait until it has ended.
wait_guard() {
    local i
    for ((i = 0; i < 200; i++)); do
        [[ -e $GUARD_FILE ]] || return 0
        flock -n "$GUARD_FILE" true && return 0
        sleep 0.05
    done
    echo "the guard did not end" >&2
    return 1
}

# What the guard does once the lock screen is up runs on in the
# background (ADR 0379): wait until it has ended too, so its calls are
# this run's and never land in the next one's.
GUARD_ARGS="${REAL_LOCK//./\\.} --guard"
wait_after() {
    local i
    for ((i = 0; i < 200; i++)); do
        pgrep -f -- "$GUARD_ARGS" >/dev/null || return 0
        sleep 0.05
    done
    echo "the guard's background work did not end" >&2
    return 1
}

# lock [ARGS]: run it with the stand-ins first on PATH; its exit in $rc,
# its calls in $calls (one per line), how long lock took in $took (tenths).
run_lock() {
    rm -f -- "$work/calls" "$work/hyprlock-up"
    [[ ${UP_BEFORE:-} == yes ]] && id -u >"$work/hyprlock-up"
    [[ ${OTHER_UP:-} == yes ]] && echo 4242 >"$work/hyprlock-up"
    [[ ${KEEP_MODE:-} == yes ]] || rm -f -- "$MODE_FILE"
    rm -f -- "$work/hypr-gone" "$work/tries"
    local t0
    t0=$(date +%s%N)
    PATH=$bin:$PATH SIMURVAN_LOCK_WAIT_TENTHS=${WAIT:-5} SIMURVAN_LOCK_SETTLE=0 SIMURVAN_LOCK_PAUSE=0 \
        SIMURVAN_LOCK_AFTER_TENTHS=${AFTER:-10} \
        SIMURVAN_MACHINE_TXT=${MACHINE:-$work/no-machine.txt} bash "$LOCK" "$@" >/dev/null 2>"$work/err"
    rc=$?
    took=$((($(date +%s%N) - t0) / 100000000))
    wait_guard
    # A worker that outlives the wait fails the run (CodeRabbit on #463).
    if ! wait_after; then
        printf 'FAIL %s\n' "the guard's background work ended within the wait"
        FAIL=$((FAIL + 1))
    fi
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
check "... through its guard, in its own session (it outlives the shell that ran it)" has "setsid -f -- bash $REAL_LOCK --guard"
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
check "another account's lock screen does not count as this desktop locked" has "setsid -f -- bash $REAL_LOCK --guard"
check "... and lock exits 0 once its own is up" test "$rc" -eq 0
OTHER_UP=yes run_lock --suspend
check "... nor lets Sleep suspend before its own is up" order "hyprlock " "systemctl suspend"

# ADR 0379 (review UI-20): nothing slow before the lock screen. A still
# that takes a second and a reader fprintd takes 1.5 s to answer
# both run only once the lock screen is up, so Sleep suspends at once, and
# well within hypridle's hold of a lid's suspend.
rm -f -- "$XDG_RUNTIME_DIR/simurvan/fingerprint"
touch "$work/finger-set"
STILL_SLEEP=1 LIST_SLEEP=1.5 AFTER=30 WAIT=30 run_lock --suspend
check "ADR 0379: a slow still and a slow reader: Sleep still suspends" has "systemctl suspend"
check "... and exits 0" test "$rc" -eq 0
check "... in well under a second (took ${took} tenths)" test "$took" -lt 10
check "... hyprlock started before the still is made" order "hyprlock " "simurvan theme still --quiet"
check "... and before fprintd is asked" order "hyprlock " "fprintd-list saman"
check "... the suspend not waiting on the still" order "systemctl suspend" "simurvan done"
check "... nor on fprintd" order "systemctl suspend" "fprintd-list saman"
check "... whose answer is kept for the next lock" grep -qx yes "$XDG_RUNTIME_DIR/simurvan/fingerprint"
rm -f -- "$work/finger-set" "$XDG_RUNTIME_DIR/simurvan/fingerprint"
# A lock screen that never comes up gets none of it: nothing is made or
# asked while the lock is failing.
HYPRLOCK_STARTS=no AFTER=3 run_lock
check "ADR 0379: no lock screen up: no still made, fprintd not asked" \
    bash -c '! grep -q "^simurvan\|^fprintd-list" <<<"$1"' _ "$calls"

# Sleep: locked first, then suspended.
run_lock --suspend
check "sleep locks first" order "hyprlock " "systemctl suspend"
check "... then suspends" has "systemctl suspend"
check "... exits 0" test "$rc" -eq 0

# ADR 0218: Hibernate is Sleep's lock first, then the memory to disk.
run_lock --hibernate
check "ADR 0218: hibernate locks first" order "hyprlock " "systemctl hibernate"
check "... then hibernates, never suspends" bash -c 'grep -qxF "systemctl hibernate" <<<"$1" && ! grep -qF "systemctl suspend" <<<"$1"' _ "$calls"
HYPRLOCK_STARTS=no run_lock --hibernate
check "... and with no lock screen does not hibernate" test "$(grep -c '^systemctl' <<<"$calls")" -eq 0
run_lock --bogus
check "a word lock does not know is refused" test "$rc" -eq 2

# The lock screen never comes up: no suspend into an open desktop; said.
HYPRLOCK_STARTS=no run_lock --suspend
check "sleep with no lock screen does not suspend" test "$(grep -c '^systemctl' <<<"$calls")" -eq 0
check "... says why" has_prefix "notify-send -a Simurvan -u critical Sleep cancelled"
check "... exits 1" test "$rc" -eq 1
# Audit RX-UI-10: a hyprlock process is not a locked session. Sleep waits
# until Hyprland itself holds the session locked; a hyprlock that never
# gets there (not connected yet, refused) never lets the machine sleep.
HYPR_LOCKS=no run_lock --suspend
check "RX-UI-10: sleep with hyprlock running but the session not locked does not suspend" \
    test "$(grep -c '^systemctl' <<<"$calls")" -eq 0
check "RX-UI-10: ... says why" has_prefix "notify-send -a Simurvan -u critical Sleep cancelled"
check "RX-UI-10: ... exits 1" test "$rc" -eq 1
HYPR_LOCKS=no run_lock
check "RX-UI-10: Lock alone still counts the lock screen up once it runs" test "$rc" -eq 0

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
# The installed program's path, as this checkout's.
idle_cmd=${lock_cmd//\/usr\/share\/simurvan\/bin\/lock/bash $LOCK}
run_idle_lock() {
    rm -f -- "$work/calls" "$work/hyprlock-up" "$MODE_FILE"
    [[ ${UP_BEFORE:-} == yes ]] && id -u >"$work/hyprlock-up"
    [[ ${OTHER_UP:-} == yes ]] && echo 4242 >"$work/hyprlock-up"
    PATH=$bin:$PATH SIMURVAN_LOCK_WAIT_TENTHS=5 SIMURVAN_LOCK_SETTLE=0 SIMURVAN_MACHINE_TXT=$work/no-machine.txt \
        /bin/sh -c "$idle_cmd" >/dev/null 2>&1
    wait_guard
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
    has "systemd-run --user --scope --collect --quiet -- bash $LOCK --idle"
check "ADR 0243: ... through the lock program and its guard, as the desktop's Lock" \
    bash -c '[[ $1 == *"-- /usr/share/simurvan/bin/lock --idle" ]] && grep -qxF "setsid -f -- bash $3 --guard" <<<"$2"' _ "$lock_cmd" "$calls" "$REAL_LOCK"
check "... and comes up" has "hyprlock "
# ADR 0132's loop: with no hyprlock, lock asks logind, and logind's lock
# runs hypridle's lock_cmd. From lock_cmd (--idle) it never does.
rm -f -- "$work/calls" "$work/hyprlock-up"
PATH=$nohl:/usr/bin:/bin SIMURVAN_HYPRLOCK=no-such-hyprlock SIMURVAN_LOCK_WAIT_TENTHS=2 bash "$LOCK" --idle >/dev/null 2>&1
rc=$?
calls=$(cat -- "$work/calls" 2>/dev/null)
check "ADR 0243: the idle lock with no hyprlock never asks logind (which would run lock_cmd again)" \
    test "$(grep -c 'loginctl' <<<"$calls")" -eq 0
check "... and says the screen could not be locked, exit 1" \
    bash -c '[[ $2 == 1 ]] && grep -q "^notify-send -a Simurvan -u critical The screen could not be locked" <<<"$1"' _ "$calls" "$rc"
# A grace period lets any key unlock a lock screen that just started; with
# restore on, that would be a lock screen started over a locked session.
check "no lock passes hyprlock a grace period" \
    bash -c '! grep -qE -- "(--grace|-g)([[:space:]=]|$)" <<<"$1" && ! grep -qE -- "--grace|HYPRLOCK.*-g" "$2"' _ "$lock_cmd" "$LOCK"
# Hyprland refuses a new lock screen over a locked session whose lock screen
# died unless misc.allow_session_lock_restore is on (it is off by default).
check "Hyprland lets a new lock screen take over a session whose lock screen died" \
    grep -qx '[[:space:]]*allow_session_lock_restore = true,' "$LOOK"

# ADR 0243: the lock screen's guard.
# hyprlock-flaky: each start is logged with how it draws and its
# arguments, and holds the session locked (as Hyprland does once it
# connected); start N of FAIL_STARTS ("1 2", "all") dies of SIGSEGV, as
# hyprlock did in llvmpipe; any other ends 0 (unlocked). END_WITH=143: it
# is stopped (the end of the session). GONE=yes: Hyprland is gone after
# the first death.
cat >"$bin/hyprlock-flaky" <<'S'
#!/usr/bin/env bash
n=$(($(cat -- "$WORK/tries" 2>/dev/null || echo 0) + 1))
echo "$n" >"$WORK/tries"
how=gpu; [[ ${LIBGL_ALWAYS_SOFTWARE:-} == 1 ]] && how=software
echo "start $n $how${*:+ $*}" >>"$WORK/calls"
echo "finger ${SIMURVAN_LOCK_FINGERPRINT:-no}" >>"$WORK/calls"
id -u >"$WORK/hyprlock-up"
if [[ ${END_WITH:-} == 143 ]]; then exit 143; fi
if [[ ${FAIL_STARTS:-} == all || " ${FAIL_STARTS:-} " == *" $n "* ]]; then
    [[ ${GONE:-} == yes ]] && : >"$WORK/hypr-gone"
    kill -SEGV $$
fi
sleep 0.4 # up until the person unlocks
rm -f -- "$WORK/hyprlock-up"
exit 0
S
chmod +x "$bin/hyprlock-flaky"
starts() { grep '^start ' <<<"$calls" | cut -d' ' -f3- | tr '\n' ';'; }
printf 'render\tcard0\tgpu\tvmwgfx\n' >"$work/machine-gpu.txt"
printf 'render\tcard0\tsoftware\tqxl has no 3D driver: Mesa draws with llvmpipe (the CPU)\n' >"$work/machine-soft.txt"
flaky() { SIMURVAN_HYPRLOCK=$bin/hyprlock-flaky run_lock; }

FAIL_STARTS=1 MACHINE=$work/machine-gpu.txt flaky
check "ADR 0243: the compositor on the GPU: the lock screen starts on the GPU; it dies (SIGSEGV) and starts again in software" \
    test "$(starts)" = "gpu;software;"
check "... what happened is said (status 139)" \
    has_prefix "logger -t simurvan-lock -- the lock screen (gpu) ended with status 139 (try 1 of"
check "... lock exits 0" test "$rc" -eq 0
check "... the way that worked is kept for this Hyprland instance" bash -c '[[ $(cat "$1") == "sig1 software" ]]' _ "$MODE_FILE"
KEEP_MODE=yes MACHINE=$work/machine-gpu.txt flaky
check "... the next lock in the same session starts that way" test "$(starts)" = "software;"
KEEP_MODE=yes MACHINE=$work/machine-gpu.txt HYPRLAND_INSTANCE_SIGNATURE=sig2 flaky
check "... a new session tries the GPU again" test "$(starts)" = "gpu;"

LIBGL_ALWAYS_SOFTWARE=1 MACHINE=$work/machine-gpu.txt flaky
check "on the GPU even when the lock was asked from a client in software (client.env's LIBGL_ALWAYS_SOFTWARE)" \
    test "$(starts)" = "gpu;"
check "... and an unlock is no failure: one start, nothing said" test "$(grep -c '^logger' <<<"$calls")" -eq 0

FAIL_STARTS=all MACHINE=$work/machine-gpu.txt SIMURVAN_LOCK_TRIES=3 flaky
check "a lock screen that always dies is started at most SIMURVAN_LOCK_TRIES times, the other way each time" \
    test "$(starts)" = "gpu;software;gpu;"
check "... then says so" has_prefix "notify-send -a Simurvan -u critical The lock screen keeps failing"
check "... and keeps no way as working" test ! -e "$MODE_FILE"
FAIL_STARTS=all MACHINE=$work/machine-gpu.txt flaky
check "... four starts by default" test "$(grep -c '^start ' <<<"$calls")" -eq 4

FAIL_STARTS=1 GONE=yes MACHINE=$work/machine-gpu.txt flaky
check "Hyprland gone after a death: not started again" test "$(starts)" = "gpu;"
END_WITH=143 MACHINE=$work/machine-gpu.txt flaky
check "stopped at the end of the session (SIGTERM): not started again, nothing said" \
    bash -c '[[ $1 == "gpu;" ]] && ! grep -q "^logger\|^notify-send" <<<"$2"' _ "$(starts)" "$calls"

MACHINE=$work/machine-soft.txt flaky
check "the compositor in software (every card): the lock screen starts in software" test "$(starts)" = "software;"
MACHINE=$work/machine-gpu.txt SIMURVAN_CLIENT_SOFTWARE=1 SIMURVAN_CLIENT_FORCED=1 flaky
check "this session's clients forced into software by a watchdog (SIMURVAN_CLIENT_FORCED): software first" test "$(starts)" = "software;"
# VMware's GPU: bin/session sets SIMURVAN_CLIENT_SOFTWARE for its apps
# (ADR 0038) with no watchdog's verdict; the compositor draws with the GPU,
# and so does the lock screen, first.
MACHINE=$work/machine-gpu.txt SIMURVAN_CLIENT_SOFTWARE=1 flaky
check "vmwgfx's default for apps (SIMURVAN_CLIENT_SOFTWARE alone): the GPU first" test "$(starts)" = "gpu;"
MACHINE=$work/no-machine.txt flaky
check "no machine.txt: the GPU first" test "$(starts)" = "gpu;"

# In software, the person's lock screen without blur, as a copy.
hl_conf=$work/hypr/hyprlock.conf
mkdir -p "$work/hypr"
printf 'source = simurvan-hyprlock-theme.conf\nsource = /etc/abs.conf\nbackground {\n    blur_passes = 3\n    blur_size = 8\n}\n' >"$hl_conf"
cp -- "$hl_conf" "$work/hyprlock.conf.orig"
SIMURVAN_HYPRLOCK_CONF=$hl_conf MACHINE=$work/machine-soft.txt flaky
copy=$XDG_RUNTIME_DIR/simurvan/hyprlock-software.conf
check "in software, a lock screen with blur is started with a copy of it" test "$(starts)" = "software -c $copy;"
check "... with no blur" grep -qx '    blur_passes = 0' "$copy"
check "... reading what it sources from where the person's file is" \
    bash -c 'grep -qxF "source = $2/simurvan-hyprlock-theme.conf" "$1" && grep -qxF "source = /etc/abs.conf" "$1"' _ "$copy" "$(readlink -f -- "$work/hypr")"
check "... the person's own file untouched" cmp -s "$hl_conf" "$work/hyprlock.conf.orig"
SIMURVAN_HYPRLOCK_CONF=$hl_conf MACHINE=$work/machine-gpu.txt flaky
check "on the GPU, their file as it is" test "$(starts)" = "gpu;"
printf 'background {\n    blur_passes = 0\n}\n' >"$hl_conf"
SIMURVAN_HYPRLOCK_CONF=$hl_conf MACHINE=$work/machine-soft.txt flaky
check "in software, a lock screen without blur as it is" test "$(starts)" = "software;"
# ADR 0250: Simurvan's own lock screen blurs the wallpaper; in software its
# copy has none, so it never stalls there.
cp -- "$ROOT/system/usr/share/simurvan/skel/hypr/hyprlock.conf" "$hl_conf"
SIMURVAN_HYPRLOCK_CONF=$hl_conf MACHINE=$work/machine-soft.txt flaky
check "Simurvan's own lock screen: in software, a copy" test "$(starts)" = "software -c $copy;"
check "... with no blur" bash -c '! grep -qE "^[[:space:]]*blur_passes[[:space:]]*=[[:space:]]*0*[1-9]" "$1" && grep -qx "    blur_passes = 0" "$1"' _ "$copy"

# ADR 0326: with a finger set (fprintd answers), the lock screen reads it:
# a copy of the person's file with the fingerprint before it (their own
# settings, later, win), sources still read from where theirs is, and the
# glyph and the line told so; without one, their file as it is and nothing
# told. ADR 0379: the guard reads the answer kept (lock-fingerprint ready)
# and asks fprintd again only once the lock screen is up, for the next lock.
fingers() { grep -c '^fprintd-list saman$' <<<"$calls"; }
printf 'source = simurvan-hyprlock-theme.conf\nauth {\n    fingerprint:enabled = false\n}\n' >"$hl_conf"
cp -- "$hl_conf" "$work/hyprlock.conf.orig"
fcopy=$XDG_RUNTIME_DIR/simurvan/hyprlock-gpu.conf
rm -f -- "$XDG_RUNTIME_DIR/simurvan/fingerprint"
SIMURVAN_HYPRLOCK_CONF=$hl_conf MACHINE=$work/machine-gpu.txt flaky
check "ADR 0326: no finger set: their file as it is, nothing told" bash -c '[[ $1 == "gpu;" ]] && grep -qx "finger no" <<<"$2"' _ "$(starts)" "$calls"
check "... fprintd asked once, for this person" test "$(fingers)" -eq 1
check "ADR 0379: ... and only after the lock screen started" bash -c 'grep -n . <<<"$1" | grep -m1 -E ":(start |fprintd-list)" | grep -q ":start "' _ "$calls"
touch "$work/finger-set"
SIMURVAN_HYPRLOCK_CONF=$hl_conf MACHINE=$work/machine-gpu.txt flaky
check "ADR 0379: a finger set since the last lock: this lock does not wait to ask (the answer kept says none)" \
    bash -c '[[ $1 == "gpu;" ]] && grep -qx "finger no" <<<"$2"' _ "$(starts)" "$calls"
check "... and asks after it is up, so the next lock reads it" grep -qx yes "$XDG_RUNTIME_DIR/simurvan/fingerprint"
SIMURVAN_HYPRLOCK_CONF=$hl_conf MACHINE=$work/machine-gpu.txt flaky
check "a finger set: a copy of their lock screen" test "$(starts)" = "gpu -c $fcopy;"
check "... the fingerprint first, then their file, whose own auth wins" \
    python3 -c 'import sys; c = open(sys.argv[1]).read(); i = c.index("fingerprint:enabled = true"); j = c.index("fingerprint:enabled = false"); sys.exit(0 if i < j and c.count("auth {") == 2 and "fingerprint:ready_message = Type your password, or touch the reader" in c else 1)' "$fcopy"
check "... its source read from where theirs is" grep -qxF "source = $(readlink -f -- "$work/hypr")/simurvan-hyprlock-theme.conf" "$fcopy"
check "... the glyph and the line told (SIMURVAN_LOCK_FINGERPRINT=1)" grep -qx 'finger 1' <<<"$calls"
check "... their own file untouched" cmp -s "$hl_conf" "$work/hyprlock.conf.orig"
FAIL_STARTS=1 SIMURVAN_HYPRLOCK_CONF=$hl_conf MACHINE=$work/machine-gpu.txt flaky
check "... asked once for every start of one lock screen (it died once)" test "$(fingers)" -eq 1
check "... and its start again in software reads it too" \
    test "$(starts)" = "gpu -c $fcopy;software -c $XDG_RUNTIME_DIR/simurvan/hyprlock-software.conf;"
cp -- "$ROOT/system/usr/share/simurvan/skel/hypr/hyprlock.conf" "$hl_conf"
SIMURVAN_HYPRLOCK_CONF=$hl_conf MACHINE=$work/machine-soft.txt flaky
check "Simurvan's own lock screen in software with a finger: one copy, no blur and the fingerprint" \
    bash -c '[[ $1 == "software -c $2;" ]] && grep -qx "    blur_passes = 0" "$2" && grep -qx "    fingerprint:enabled = true" "$2" && ! grep -qE "^[[:space:]]*blur_passes[[:space:]]*=[[:space:]]*0*[1-9]" "$2"' _ "$(starts)" "$copy"
rm -f -- "$work/finger-set"

# One guard: while it runs (between two starts), lock starts no second one.
mkdir -p "$XDG_RUNTIME_DIR/simurvan"
flock "$GUARD_FILE" sleep 3 &
holder=$!
sleep 0.3
rm -f -- "$work/calls" "$work/hyprlock-up"
PATH=$bin:$PATH SIMURVAN_LOCK_WAIT_TENTHS=3 bash "$LOCK" >/dev/null 2>&1
calls=$(cat -- "$work/calls" 2>/dev/null)
check "a guard already running: no second guard and no second hyprlock" \
    bash -c '! grep -q "^setsid\|^hyprlock\|^start " <<<"$1"' _ "$calls"
kill "$holder" 2>/dev/null
wait "$holder" 2>/dev/null

# The wiring.
# The key lives in the list of every action (ADR 0196); keys.lua binds it.
check "SUPER+CTRL+L runs the lock program, on the lock screen too (a dead lock screen is started again)" \
    python3 -c 'import json,sys; a=json.load(open(sys.argv[1]))["actions"]; sys.exit(0 if any(x.get("bind")=="CTRL + L" and x.get("do")=="exec:/usr/share/simurvan/bin/lock" and x.get("locked") is True for x in a) else 1)' "$ROOT/system/usr/share/simurvan/actions.json"
check "keys.lua binds locked actions on the lock screen too" grep -qF 'locked = true' "$KEYS"
check "no key locks only through logind" test "$(grep -c 'lock-session' "$KEYS")" -eq 0
check "the panel's Lock runs the lock program" grep -qF 'lock: ["/usr/share/simurvan/bin/lock"],' "$POWER"
check "the panel's Sleep locks, then suspends" grep -qF 'suspend: ["/usr/share/simurvan/bin/lock", "--suspend"],' "$POWER"
check "the panel's Hibernate locks, then hibernates (ADR 0218)" grep -qF 'hibernate: ["/usr/share/simurvan/bin/lock", "--hibernate"],' "$POWER"
check "the panel never hibernates without the lock" test "$(grep -cF '"systemctl", "hibernate"' "$POWER")" -eq 0
check "the panel never suspends without the lock" test "$(grep -cF '"systemctl", "suspend"' "$POWER")" -eq 0
check "hypridle is a user unit" test -f "$UNIT"
check "... started again when it dies" grep -qx 'Restart=on-failure' "$UNIT"
check "... with Simurvan's config" grep -qx 'ExecStart=/usr/bin/hypridle -c /usr/share/simurvan/hypr/hypridle.conf' "$UNIT"
check "the desktop no longer starts hypridle as a plain process" test "$(grep -c 'exec_cmd("hypridle' "$AUTOSTART")" -eq 0
check "the desktop starts the unit" grep -qF 'systemctl --user restart simurvan-hypridle.service' "$AUTOSTART"


# ADR 0158: never given up during a session, with a growing wait; a stop
# the desktop did not ask for is said, in one notification.
unit_has() { grep -qx -- "$1" "$UNIT"; }
check "hypridle is never given up for good (no start limit)" unit_has 'StartLimitIntervalSec=0'
check "... and no burst that would still give up" test "$(grep -c '^StartLimitBurst=' "$UNIT")" -eq 0
check "... started again after 1 s, then after longer waits up to 10 s" \
    bash -c 'grep -qx "RestartSec=1" "$1" && grep -qx "RestartSteps=3" "$1" && grep -qx "RestartMaxDelaySec=10" "$1"' _ "$UNIT"
check "... and a stop it did not ask for runs the notice (its failure never fails the unit)" \
    unit_has 'ExecStopPost=-/usr/share/simurvan/bin/idle-lock-stopped'
STOPPED=$ROOT/system/usr/share/simurvan/bin/idle-lock-stopped
# notify-send: logs, prints the id it was asked to replace, or 7.
cat >"$bin/notify-send" <<'S'
#!/usr/bin/env bash
echo "notify-send $*" >>"$WORK/calls"
id=7
while (($#)); do [[ $1 == -r ]] && id=$2; shift; done
echo "$id"
S
chmod +x "$bin/notify-send"
mkdir -p "$work/xdg"
run_stopped() { # run_stopped RESULT: the notice as systemd runs it
    rm -f -- "$work/calls"
    env -i PATH="$bin:/usr/bin:/bin" WORK="$work" XDG_RUNTIME_DIR="$work/xdg" SERVICE_RESULT="$1" \
        bash "$STOPPED" >/dev/null 2>&1
    rc=$?
    calls=$(cat -- "$work/calls" 2>/dev/null)
}
run_stopped success
check "a stop the desktop asked for (the logout) says nothing" test -z "$calls"
check "... exits 0" test "$rc" -eq 0
run_stopped signal
check "a crash says the idle lock stopped" \
    has "notify-send -a Simurvan -u critical -p The idle lock stopped; it is starting again Until it is back, the screen does not lock by itself or before the lid sleeps. Press Super+Ctrl+L to lock now."
check "... exits 0" test "$rc" -eq 0
run_stopped exit-code
check "the next one replaces it, never a second notification" has_prefix "notify-send -a Simurvan -u critical -p -r 7 "
rm -f -- "$work/xdg/simurvan-idle-lock-notice"
echo 42 >"$work/elsewhere"
ln -s "$work/elsewhere" "$work/xdg/simurvan-idle-lock-notice"
run_stopped core-dump
check "a link in the id's place is not read" has_prefix "notify-send -a Simurvan -u critical -p The idle lock"
check "... nor written through" bash -c '[[ $(cat "$1") == 42 && ! -L $2 && $(cat "$2") == 7 ]]' _ "$work/elsewhere" "$work/xdg/simurvan-idle-lock-notice"
rm -f -- "$work/xdg/simurvan-idle-lock-notice"
printf '#!/bin/sh\nexit 1\n' >"$bin/notify-send"
run_stopped signal
check "no notification daemon: still exits 0" test "$rc" -eq 0

# ADR 0250: the lock screen is one field. The skel hyprlock.conf has no
# clock, date, name or picture; one card that is the field, the wallpaper
# blurred under the theme's veil, the typed letters as one growing line, and the
# keyboard layout and Caps Lock under it.
SKEL=$ROOT/system/usr/share/simurvan/skel/hypr/hyprlock.conf
check "lock look: no clock, date, name or picture" bash -c '! grep -qE "\\\$TIME|date |%A|lock-person|\\\$USER|\\\$DESC|^image|\\.face" "$1"' _ "$SKEL"
check "lock look: one field, square, edged by the theme's hairline" bash -c '[[ $(grep -c "^input-field" "$1") == 1 ]] && grep -qx "    rounding = \\\$simurvan_radius" "$1" && grep -qx "    outline_thickness = \\\$simurvan_border_width" "$1" && grep -qx "    outer_color = \\\$simurvan_border" "$1"' _ "$SKEL"
check "lock look: the wallpaper under the veil" bash -c 'grep -qx "    path = \\\$simurvan_wallpaper" "$1" && grep -qx "    color = \\\$simurvan_scrim" "$1"' _ "$SKEL"
check "lock look: what is typed is one joined line in the accent" bash -c 'grep -qx "    dots_text_format = —" "$1" && grep -qx "    dots_spacing = 0" "$1" && grep -qx "    font_color = \\\$simurvan_accent" "$1"' _ "$SKEL"
check "lock look: the keyboard layout is the card's foot" grep -qx '    text = \$LAYOUT' "$SKEL"
check "lock look: the wallpaper blurred whole (the software path's copy drops it, ADR 0243)" grep -qx '    blur_passes = 4' "$SKEL"

# ADR 0379 (review UI-20): the answer the lock reads is kept fresh at
# login (after the cover, with the other helpers) and when the
# Fingerprint room's list changes; logind holds a lid's suspend for
# hypridle up to 10 s, not its own 5.
LOGIND=$ROOT/system/usr/lib/systemd/logind.conf.d/simurvan.conf
check "ADR 0379: the desktop asks fprintd once at login, off the lock's path" \
    bash -c 'sed -n "/^local function helpers()/,/^end/p" "$1" | grep -qF "hl.exec_cmd(\"/usr/share/simurvan/bin/lock-fingerprint refresh\")"' _ "$AUTOSTART"
check "... and again when a finger is set or taken away" \
    grep -qF 'onEnrolledChanged: Quickshell.execDetached(["/usr/share/simurvan/bin/lock-fingerprint", "refresh"])' "$ROOT/shell/services/Fingerprint.qml"
check "... logind waits up to 10 s for the lock before a sleep (a drop-in, [Login])" \
    bash -c 'grep -qx "\[Login\]" "$1" && grep -qx "InhibitDelayMaxSec=10" "$1" && [[ $(grep -c "^[A-Za-z]" "$1") == 1 ]]' _ "$LOGIND"
check "... and the guard asks fprintd only through ready (a file) before hyprlock" \
    bash -c 'sed -n "/^if \$guard; then/,/for ((try = 1/p" "$1" | grep -vE "^[[:space:]]*#" | grep -qE "still$|fprintd-list|FPRINT_BIN\" refresh" && exit 1; exit 0' _ "$LOCK"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
