#!/usr/bin/env bash
# shellcheck disable=SC2016  # the greps below look for the scripts' literal text
# Every boot of the ISO E2E's installed system keeps its own journal
# (tests/e2e/journal-lib.sh), checked here against stand-ins before it runs
# in a VM: the guest's record of a boot (its systemd jobs, failed units,
# the boot screen's and the login's unit times, its journal), the sync
# that keeps a boot cut short readable, the runner's export of a chain's
# whole persistent journal by the guest's own journalctl (and the host's
# when that cannot run), and that the real scripts call them where a boot
# ends: next_boot, finish, before boot 2's power cut; the runner's layer
# mounted through a qemu-nbd snapshot (a dirty btrfs log cannot be replayed
# on a read-only device). Needs bash and coreutils; no root, no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASSED=0 FAILED=0
ok() { PASSED=$((PASSED + 1)); }
bad() { FAILED=$((FAILED + 1)); printf 'FAIL %s\n' "$1"; [[ -n ${2:-} ]] && printf '%s\n' "$2" | tail -n 30; }
check() { # check NAME COMMAND...: the command succeeds
    local name=$1
    shift
    if "$@"; then ok; else bad "$name"; fi
}

W=$(mktemp -d)
trap 'kill "${keep_pid:-}" 2>/dev/null; rm -rf -- "$W"' EXIT
mkdir -p "$W/bin" "$W/proc/sys/kernel/random"
echo 8f0171f658334401b46bd46b98f904dd >"$W/proc/sys/kernel/random/boot_id"
echo 'root=UUID=x rw quiet splash console=ttyS0,115200' >"$W/proc/cmdline"
echo '59.12 100.00' >"$W/proc/uptime"
export FAKE=$W

cat >"$W/bin/journalctl" <<'EOF'
#!/usr/bin/env bash
printf 'journalctl %s\n' "$*" >>"$FAKE/calls"
case "$*" in
    --sync) exit 0 ;;
    "-b -o short-monotonic --no-pager") echo "[    1.000000] simurvan-e2e systemd[1]: Started plymouth-start.service" ;;
    *"--list-boots"*) [[ -e $FAKE/host-jctl-fails && ${JCTL_WHO:-host} == host ]] && { echo "unsupported file format" >&2; exit 1; }
        echo " -1 8f0171f658334401b46bd46b98f904dd Sat 2026-12-05 boot one"
        echo "  0 84a0cc30179e4fd4803e97bb92a9902e Sat 2026-12-05 boot two" ;;
    *"-o short-monotonic --no-pager") [[ -e $FAKE/host-jctl-fails && ${JCTL_WHO:-host} == host ]] && exit 1
        printf -- '-- Boot 8f0171f658334401b46bd46b98f904dd --\n[ 1.0] first boot (%s)\n-- Boot 84a0cc30179e4fd4803e97bb92a9902e --\n[ 70.0] systemd-shutdown[1]: Powering off.\n' "${JCTL_WHO:-host}" ;;
    *) echo "journalctl: unexpected $*" >&2; exit 2 ;;
esac
EOF
cat >"$W/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >>"$FAKE/calls"
case $1 in
    list-jobs) echo "JOB UNIT TYPE STATE"; echo "123 iso-e2e.service start running" ;;
    --failed) echo "0 loaded units listed." ;;
    show) echo "Id=plymouth-quit.service"; echo "Result=success"; echo "ExecMainStartTimestampMonotonic=5100000"; echo "ExecMainExitTimestampMonotonic=5400000" ;;
    *) echo "systemctl: unexpected $*" >&2; exit 2 ;;
esac
EOF
# The runner's chroot: the guest's journalctl, inside the given root.
cat >"$W/bin/chroot" <<'EOF'
#!/usr/bin/env bash
printf 'chroot %s\n' "$*" >>"$FAKE/calls"
[[ -e $FAKE/chroot-fails ]] && { echo "chroot: failed to run command 'journalctl': No such file or directory" >&2; exit 127; }
root=$1
shift
[[ -d $root ]] || exit 125
JCTL_WHO=guest "$@"
EOF
chmod +x "$W/bin/"*
PATH=$W/bin:$PATH
# shellcheck source=tests/e2e/journal-lib.sh
source "$ROOT/tests/e2e/journal-lib.sh"

# --- the guest's record of a boot
E2E_PROC=$W/proc e2e_boot_record "$W/log/e2e/journal" kernel-stage12
rec=$W/log/e2e/journal/kernel-stage12.log
if [[ -s $rec ]]; then ok; else bad "the record is written as DIR/NAME.log"; fi
check "no part file is left" test ! -e "$rec.part"
check "the record names its boot" grep -qx '# boot_id 8f0171f658334401b46bd46b98f904dd' "$rec"
check "the record has the command line (console=ttyS0 or not)" grep -q '^# cmdline .*console=ttyS0,115200' "$rec"
check "the record has the uptime" grep -qx '# uptime 59.12 s' "$rec"
check "the record has systemd's jobs still waiting" grep -q '^123 iso-e2e.service start running' "$rec"
check "the record has the failed units" grep -q '^--- systemctl --failed' "$rec"
check "the record has the boot screen's units with their times" grep -qx 'ExecMainExitTimestampMonotonic=5400000' "$rec"
check "the record has this boot's journal" grep -q 'Started plymouth-start.service' "$rec"
show_args=$(grep '^systemctl show' "$W/calls")
for u in plymouth-start.service plymouth-quit.service plymouth-quit-wait.service greetd.service; do
    check "the record shows $u" grep -q " $u" <<<"$show_args"
done
check "its times are monotonic (comparable with the journal's)" grep -q 'ExecMainStartTimestampMonotonic,ExecMainExitTimestampMonotonic' <<<"$show_args"
first_sync=$(grep -n 'journalctl --sync' "$W/calls" | head -n1 | cut -d: -f1)
first_read=$(grep -n 'journalctl -b -o short-monotonic' "$W/calls" | head -n1 | cut -d: -f1)
if [[ -n $first_sync && -n $first_read ]] && ((first_sync < first_read)); then ok; else bad "journald is synced before the boot's journal is read" "$(cat "$W/calls")"; fi
# A record that cannot be written never fails the test.
: >"$W/notadir"
if E2E_PROC=$W/proc e2e_boot_record "$W/notadir/journal" x; then ok; else bad "a record that cannot be written returns 0"; fi

# --- journald's files to disk while the test runs
: >"$W/calls"
e2e_journal_keep 0.1
keep_pid=$!
sleep 1
kill "$keep_pid" 2>/dev/null
wait "$keep_pid" 2>/dev/null
n=$(grep -c '^journalctl --sync$' "$W/calls")
if ((n >= 3)); then ok; else bad "e2e_journal_keep syncs journald again and again ($n times in 1 s at 0.1 s)"; fi

# --- the runner's export of a chain's whole persistent journal
mkdir -p "$W/root/var/log/journal"
: >"$W/calls"
if e2e_journal_export "$W/journal-kernel.log" "$W/root" "$W/root/var/log/journal"; then ok; else bad "the export succeeds with the guest's journalctl"; fi
check "the guest's own journalctl read it, inside its root" grep -q "^chroot $W/root journalctl -D /var/log/journal --list-boots" "$W/calls"
check "the export says who read it" grep -q "^# read by the guest's journalctl" "$W/journal-kernel.log"
check "the export lists every boot" grep -q '84a0cc30179e4fd4803e97bb92a9902e Sat' "$W/journal-kernel.log"
check "the export holds every boot, its shutdown included" grep -q 'systemd-shutdown\[1\]: Powering off.' "$W/journal-kernel.log"
check "the export is the guest's reading" grep -q 'first boot (guest)' "$W/journal-kernel.log"
check "no part files are left" test -z "$(find "$W" -maxdepth 1 -name 'journal-kernel.log.*')"
# The guest's journalctl cannot run here: the host's reads it, and says why.
touch "$W/chroot-fails"
if e2e_journal_export "$W/journal-canary.log" "$W/root" "$W/root/var/log/journal"; then ok; else bad "the host's journalctl reads it when the guest's cannot run"; fi
check "the host's reading says why the guest's was not used" grep -q "^# read by the host's journalctl (-D $W/root/var/log/journal); the guest's could not run: chroot: failed" "$W/journal-canary.log"
check "the host's reading holds the boots" grep -q 'first boot (host)' "$W/journal-canary.log"
# Neither can: the export says so and returns 1, never a silent empty file.
touch "$W/host-jctl-fails"
if e2e_journal_export "$W/journal-none.log" "$W/root" "$W/root/var/log/journal"; then bad "an export nobody could read returns 1"; else ok; fi
check "an export nobody could read says why" grep -q "^# no journal read: the guest's journalctl: chroot: failed.*the host's: unsupported file format" "$W/journal-none.log"
rm -f "$W/chroot-fails" "$W/host-jctl-fails"

# --- the boot screen let go in time (systemd's unit times, not the serial log)
cat >"$W/bin/systemctl" <<'EOF2'
#!/usr/bin/env bash
if [[ $* == "show -p ConditionResult,ConditionTimestampMonotonic,InactiveExitTimestampMonotonic plymouth-quit.service" ]]; then
    # "COND STAMP START": the condition's result, when it was checked, and
    # when the unit started (0: never).
    read -r cr ct cs <"$FAKE/quit-cond"
    printf 'ConditionResult=%s\nConditionTimestampMonotonic=%s\nInactiveExitTimestampMonotonic=%s\n' "$cr" "$ct" "$cs"
    exit 0
fi
[[ $* == "show -p ActiveState,Result,InactiveExitTimestampMonotonic,ActiveEnterTimestampMonotonic plymouth-quit.service" ]] || { echo "systemctl: unexpected $*" >&2; exit 2; }
n=$(cat "$FAKE/quit-reads" 2>/dev/null || echo 0)
echo $((n + 1)) >"$FAKE/quit-reads"
# "activating N": activating for the first N reads, then the case's values.
# "pending N": not started yet (inactive, no times) for the first N reads.
read -r st a b c d <"$FAKE/quit"
if [[ $st == activating ]] && ((n < a)); then
    printf 'ActiveState=activating\nResult=success\nInactiveExitTimestampMonotonic=7157139\nActiveEnterTimestampMonotonic=0\n'
    exit 0
fi
if [[ $st == pending ]] && ((n < a)); then
    printf 'ActiveState=inactive\nResult=success\nInactiveExitTimestampMonotonic=0\nActiveEnterTimestampMonotonic=0\n'
    exit 0
fi
[[ $st == activating || $st == pending ]] && read -r st a b c d < <(sed -n 2p "$FAKE/quit")
printf 'ActiveState=%s\nResult=%s\nInactiveExitTimestampMonotonic=%s\nActiveEnterTimestampMonotonic=%s\n' "$st" "$a" "$b" "$c"
EOF2
chmod +x "$W/bin/systemctl"
quit_case() { # quit_case NAME EXPECT(0|1) PATTERN LINE1 [LINE2]: e2e_boot_screen_quit 5000 1
    local name=$1 want=$2 pat=$3 v rc
    printf '%s\n' "$4" ${5:+"$5"} >"$W/quit"
    rm -f "$W/quit-reads"
    v=$(e2e_boot_screen_quit 5000 1)
    rc=$?
    if [[ $rc == "$want" ]] && grep -q -- "$pat" <<<"$v"; then ok; else bad "boot screen quit: $name (rc $rc)" "$v"; fi
}
quit_case "run 47446034111's boot 12 (123 ms) passes" 0 'succeeded in 123 ms, 7157 ms after the kernel started' 'active success 7157139 7280450'
quit_case "still running at first, then done, passes" 0 'succeeded in 123 ms' 'activating 3' 'active success 7157139 7280450'
quit_case "slower than the limit fails" 1 'took 6000 ms (limit 5000 ms' 'active success 1000000 7000000'
quit_case "Plymouth's 20 s time limit hit fails" 1 'did not succeed: ActiveState=failed Result=timeout' 'failed timeout 7157139 0'
quit_case "not started yet when the test starts, then done, passes" 0 'succeeded in 123 ms' 'pending 3' 'active success 7157139 7280450'
quit_case "never started fails" 1 'never started in 1 s' 'inactive success 0 0'
quit_case "stopped again after it ran is read as it is" 1 'did not succeed' 'inactive success 7157139 7280450'
quit_case "still running after the wait fails" 1 'still running after 1 s' 'activating 999' 'active success 1 2'
quit_case "an end before the start fails" 1 'did not succeed' 'active success 7280450 7157139'
# ADR 0180: no boot screen (plymouth.enable=0): skipped by its condition.
printf 'root=UUID=r rw quiet plymouth.enable=0 loglevel=3\n' >"$W/cmdline-nosplash"
nosplash_case() { # nosplash_case NAME EXPECT PATTERN "COND STAMP START"
    local v rc
    printf '%s\n' "$4" >"$W/quit-cond"
    v=$(E2E_PROC_CMDLINE=$W/cmdline-nosplash e2e_boot_screen_quit 5000 1)
    rc=$?
    if [[ $rc == "$2" ]] && grep -q -- "$3" <<<"$v"; then ok; else bad "boot screen quit: $1 (rc $rc)" "$v"; fi
}
nosplash_case "0180: plymouth.enable=0, skipped by its condition, passes" 0 'no boot screen on this boot (plymouth.enable=0, ADR 0180): plymouth-quit.service skipped by its condition 1234 ms' 'no 1234567 0'
nosplash_case "0180: plymouth.enable=0 but it ran fails" 1 'was not skipped' 'yes 1234567 1300000'
nosplash_case "0180: plymouth.enable=0, never checked in the wait, fails" 1 'was not skipped' ' 0 0'
printf 'root=UUID=r rw quiet splash loglevel=3\n' >"$W/cmdline-splash"
printf 'active success 7157139 7280450\n' >"$W/quit"
rm -f "$W/quit-reads"
if v=$(E2E_PROC_CMDLINE=$W/cmdline-splash e2e_boot_screen_quit 5000 1) && grep -q 'succeeded in 123 ms' <<<"$v"; then ok; else bad "0180: with splash the quit is still timed" "$v"; fi

# --- where the real scripts use it
G=$ROOT/tests/e2e/iso-guest.sh
X=$ROOT/tests/e2e/iso-x86_64.sh
body() { sed -n "/^$1() {/,/^}/p" "$G"; }
check "iso-guest.sh sources journal-lib.sh" grep -q '^source "$(dirname -- "${BASH_SOURCE\[0\]}")/journal-lib.sh"' "$G"
check "iso-guest.sh syncs journald while it runs" grep -qx 'e2e_journal_keep 5' "$G"
check "next_boot records the boot before its poweroff" grep -q 'e2e_boot_record.*poweroff' <<<"$(body next_boot | tr '\n' ' ')"
check "finish records the boot before its poweroff" grep -q 'e2e_boot_record.*poweroff' <<<"$(body finish | tr '\n' ' ')"
check "boot 2 records itself before its power cut" grep -q 'e2e_boot_record.*sysrq-trigger' <<<"$(body stage2 | tr '\n' ' ')"
check "the record is named for its chain and stage before any stage runs" \
    grep -q 'JOURNAL_NAME=$chain-stage$stage .* if \[\[ $chain == kernel' <<<"$(tr '\n' ' ' <"$G" | tr -s ' ')"
check "every boot checks the boot screen let go within 5 s" \
    grep -q 'if v=$(e2e_boot_screen_quit 5000); then pass "the boot screen let go: $v"; else fail "boot screen quit" "$v"; fi' "$G"
check "the boot screen check runs before any stage" \
    grep -q 'e2e_boot_screen_quit 5000.* if \[\[ $chain == kernel' <<<"$(tr '\n' ' ' <"$G" | tr -s ' ')"
check "the runner serves journal-lib.sh to the guest" grep -q 'install -m644 "$HERE/journal-lib.sh" "$WORK/www/guest/journal-lib.sh"' "$X"
check "the runner mounts each layer through a qemu-nbd snapshot" grep -q 'sudo qemu-nbd --snapshot -c /dev/nbd0' "$X"
if grep -qE 'qemu-nbd (-r|--read-only)' "$X"; then bad "the runner no longer mounts a layer read-only (no btrfs log replay)"; else ok; fi
check "the runner copies each boot's record" grep -q '"$WORK/journal-$(basename "$f")"' "$X"
check "the runner exports each chain's persistent journal" grep -q 'e2e_journal_export "$WORK/journal-$1.log" "$root" "$root/var/log/journal"' "$X"
check "the logs artifact takes the journal files (*.log)" \
    grep -q '/tmp/iso-e2e/\*.log' "$ROOT/.github/workflows/iso-e2e.yml"

printf '%s passed, %s failed\n' "$PASSED" "$FAILED"
((FAILED == 0))
