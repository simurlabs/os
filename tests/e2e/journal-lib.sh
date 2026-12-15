# shellcheck shell=bash
# Every boot of the installed system in the ISO E2E keeps its own journal
# (iso-x86_64.sh, iso-guest.sh). Test-only: nothing here is on the image.
#
# A run's logs had the serial console and the guest's own log, but not the
# journal of the boot that went wrong, so a shutdown or a unit that never
# finished could not be quoted from systemd's own words (PR #124: whether
# plymouth-quit timed out on boot 12 was only guessed). Now:
#
# Guest (iso-guest.sh, sourced from /root/e2e):
#   e2e_journal_keep     every few seconds while the test runs, journald
#                        writes its files to the @log disk (journalctl
#                        --sync): a boot cut short by a power cut, a panic
#                        or the runner's time limit loses at most those
#                        seconds of its persistent journal.
#   e2e_boot_record D N  before the boot ends (next_boot, finish, the power
#                        cut of boot 2): what systemd still had to do (its
#                        jobs, failed units, the boot screen's and the
#                        login's units with their times) and this boot's
#                        journal, as D/N.log on the @log disk.
#
# Runner (iso-x86_64.sh, sourced), after the VMs stopped:
#   e2e_journal_export OUT ROOT JDIR
#                        every boot of the chain's persistent journal,
#                        shutdowns and boots that ended unexpectedly
#                        included, read by the guest's own journalctl
#                        (chroot into ROOT, the installed root, with the
#                        journal at JDIR inside it: the host's journalctl
#                        may be older than the files' format); the host's
#                        own journalctl only when that cannot run.
#
# Stand-ins for tests (tests/e2e_journal_test.sh): E2E_PROC replaces /proc;
# E2E_SUDO is the runner's way to be root ("sudo -n"; empty in tests).

# The units whose start and end a record gives in monotonic microseconds:
# the boot screen (Plymouth) up to the login screen (greetd), ADR 0040.
E2E_JOURNAL_UNITS=(plymouth-start.service plymouth-quit.service plymouth-quit-wait.service greetd.service)
E2E_JOURNAL_PROPS=Id,ActiveState,SubState,Result,ExecMainStartTimestampMonotonic,ExecMainExitTimestampMonotonic,InactiveExitTimestampMonotonic,ActiveEnterTimestampMonotonic

e2e_journal_keep() { # e2e_journal_keep [SECONDS]: journald's files to disk every SECONDS (5), in the background
    local every=${1:-5}
    (
        while sleep "$every"; do
            journalctl --sync >/dev/null 2>&1
        done
    ) </dev/null >/dev/null 2>&1 &
}

e2e_boot_record() { # e2e_boot_record DIR NAME: this boot's state and journal as DIR/NAME.log; never fails the test
    local dir=$1 name=$2 proc=${E2E_PROC:-/proc} f
    f=$dir/$name.log
    mkdir -p -- "$dir" 2>/dev/null || return 0
    journalctl --sync >/dev/null 2>&1
    {
        printf '# boot_id %s\n' "$(cat "$proc/sys/kernel/random/boot_id" 2>/dev/null)"
        printf '# cmdline %s\n' "$(cat "$proc/cmdline" 2>/dev/null)"
        printf '# uptime %s s\n' "$(cut -d' ' -f1 "$proc/uptime" 2>/dev/null)"
        echo '--- systemctl list-jobs'
        systemctl list-jobs --no-pager 2>&1
        echo '--- systemctl --failed'
        systemctl --failed --no-pager 2>&1
        echo "--- systemctl show (monotonic microseconds)"
        systemctl show -p "$E2E_JOURNAL_PROPS" "${E2E_JOURNAL_UNITS[@]}" 2>&1
        echo '--- journalctl -b -o short-monotonic'
        journalctl -b -o short-monotonic --no-pager 2>&1
    } >"$f.part" 2>&1
    mv -f -- "$f.part" "$f" 2>/dev/null || return 0
    sync -f "$f" 2>/dev/null || sync
    return 0
}

e2e_journal_export() { # e2e_journal_export OUT ROOT JDIR: every boot in the persistent journal; 0 when one reader read it
    local out=$1 root=$2 jdir=$3 rel
    local -a sudo=()
    [[ -n ${E2E_SUDO:-} ]] && read -r -a sudo <<<"$E2E_SUDO"
    rel=/${jdir#"$root"}
    rel=${rel//\/\//\/}
    # The guest's own journalctl, inside its root.
    if "${sudo[@]}" chroot "$root" journalctl -D "$rel" --list-boots --no-pager >"$out.boots" 2>"$out.err" &&
        "${sudo[@]}" chroot "$root" journalctl -D "$rel" -o short-monotonic --no-pager >"$out.body" 2>>"$out.err" &&
        [[ -s $out.body ]]; then
        { echo "# read by the guest's journalctl (chroot $root, -D $rel)"; echo '--- journalctl --list-boots'; cat -- "$out.boots"; cat -- "$out.body"; } >"$out"
        rm -f -- "$out.boots" "$out.body" "$out.err"
        return 0
    fi
    # The host's, when the guest's cannot run here.
    local why
    why=$(tr '\n' ' ' <"$out.err" 2>/dev/null | cut -c1-300)
    if "${sudo[@]}" journalctl -D "$jdir" --list-boots --no-pager >"$out.boots" 2>"$out.err" &&
        "${sudo[@]}" journalctl -D "$jdir" -o short-monotonic --no-pager >"$out.body" 2>>"$out.err" &&
        [[ -s $out.body ]]; then
        { echo "# read by the host's journalctl (-D $jdir); the guest's could not run: $why"; echo '--- journalctl --list-boots'; cat -- "$out.boots"; cat -- "$out.body"; } >"$out"
        rm -f -- "$out.boots" "$out.body" "$out.err"
        return 0
    fi
    { echo "# no journal read: the guest's journalctl: $why; the host's: $(tr '\n' ' ' <"$out.err" 2>/dev/null | cut -c1-300)"; } >"$out"
    rm -f -- "$out.boots" "$out.body" "$out.err"
    return 1
}

# The boot screen lets go quickly (ADR 0040): plymouth-quit.service, which
# greetd's unit is ordered after, succeeded within LIMIT_MS of its start.
# Read from systemd's own monotonic unit times, never from the serial
# console: Plymouth tells systemd to stop printing status lines when it
# quits (SIGRTMIN+21, plymouthd_session_detach) and to print them again
# for the power-off screen (SIGRTMIN+20), so on a console=ttyS0 boot the
# line "Finished Terminate Plymouth Boot Screen" is never on the serial
# log though the unit finished in a tenth of a second (run 47446034111,
# kernel chain stage 12: started 7.157 s, finished 7.280 s).
#
# ADR 0180: an installed system with no encrypted root boots with
# plymouth.enable=0 (no boot screen at all), and Simurvan's drop-ins skip
# plymouth-quit.service then (ConditionKernelCommandLine): on such a boot
# the verdict is that it was skipped by that condition, never run. The
# command line is read from E2E_PROC_CMDLINE (the test's) or /proc/cmdline.
e2e_boot_screen_quit() { # e2e_boot_screen_quit LIMIT_MS [WAIT_S]: prints the verdict; 0 when it let go in time
    local limit=$1 wait=${2:-30} i out state result start end cond
    if [[ " $(cat -- "${E2E_PROC_CMDLINE:-/proc/cmdline}" 2>/dev/null) " == *" plymouth.enable=0 "* ]]; then
        # Its condition is checked when its start job runs, early in the
        # boot; a unit not checked yet is waited for.
        for ((i = 0; i <= wait * 10; i++)); do
            out=$(systemctl show -p ConditionResult,ConditionTimestampMonotonic,InactiveExitTimestampMonotonic plymouth-quit.service 2>&1)
            cond=$(sed -n 's/^ConditionTimestampMonotonic=//p' <<<"$out")
            [[ $cond =~ ^[1-9][0-9]*$ ]] && break
            sleep 0.1
        done
        start=$(sed -n 's/^InactiveExitTimestampMonotonic=//p' <<<"$out")
        if [[ $(sed -n 's/^ConditionResult=//p' <<<"$out") == no && $cond =~ ^[1-9][0-9]*$ && ! $start =~ ^[1-9][0-9]*$ ]]; then
            echo "no boot screen on this boot (plymouth.enable=0, ADR 0180): plymouth-quit.service skipped by its condition $((cond / 1000)) ms after the kernel started"
            return 0
        fi
        echo "plymouth.enable=0, but plymouth-quit.service was not skipped by its condition: $(tr '\n' ' ' <<<"$out")"
        return 1
    fi
    # This test's unit is not ordered after plymouth-quit.service, and can
    # start before it (run 47446034111, canary stage 3: the test at 6.839 s,
    # the quit at 6.916 s): a unit not started yet (inactive, no start time)
    # is waited for like one still running, never read as a failure.
    for ((i = 0; i <= wait * 10; i++)); do
        out=$(systemctl show -p ActiveState,Result,InactiveExitTimestampMonotonic,ActiveEnterTimestampMonotonic plymouth-quit.service 2>&1)
        state=$(sed -n 's/^ActiveState=//p' <<<"$out")
        start=$(sed -n 's/^InactiveExitTimestampMonotonic=//p' <<<"$out")
        [[ $state == activating || ($state == inactive && ! $start =~ ^[1-9][0-9]*$) ]] || break
        sleep 0.1
    done
    result=$(sed -n 's/^Result=//p' <<<"$out")
    end=$(sed -n 's/^ActiveEnterTimestampMonotonic=//p' <<<"$out")
    if [[ $state == activating ]]; then
        echo "plymouth-quit.service still running after ${wait} s"
        return 1
    fi
    if [[ $state == inactive && ! $start =~ ^[1-9][0-9]*$ ]]; then
        echo "plymouth-quit.service never started in ${wait} s"
        return 1
    fi
    if [[ $state != active || $result != success || ! $start =~ ^[1-9][0-9]*$ || ! $end =~ ^[1-9][0-9]*$ ]] || ((end < start)); then
        echo "plymouth-quit.service did not succeed: $(tr '\n' ' ' <<<"$out")"
        return 1
    fi
    local ms=$(((end - start) / 1000))
    if ((ms > limit)); then
        echo "plymouth-quit.service took $ms ms (limit $limit ms; Plymouth's own time limit is 20 s)"
        return 1
    fi
    echo "plymouth-quit.service succeeded in $ms ms, $((start / 1000)) ms after the kernel started"
}
