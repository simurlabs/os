#!/usr/bin/env bash
# Shared by every *-live.sh: the runner (e2e_live_script in host-lib.sh)
# puts this file in front of the test's own script and serves the two as
# one live.sh, so these functions are defined before the test's first line.
# Only functions here; the test calls e2e_serial first.
#
#   e2e_serial          everything this script prints goes to the serial
#                       port too (the runner's log) and to the console
#   e2e_fetch URL FILE  download with a bounded number of tries, each
#                       failed one logged; an HTTP error is not retried
#   e2e_finish          make sure the serial log has every line, then
#                       power off; never returns
#   e2e_wait SECS CMD…  0 once CMD succeeds (tried every second); 1 after
#                       SECS, or sooner when the VM's own limit is near
#                       (E2E_VM_LIMIT, see below; E2E_WAIT_CUT=1 then)
#   e2e_tui_count TTY   how many times the installer's interface has come
#                       up on /dev/TTY so far (its log, ADR 0153)
#   e2e_tui_up TTY N    0 once it has come up there more than N times
#
# Why e2e_finish: a bare poweroff stops tee with the last lines still in
# its pipe, and the runner then misses the line that says the test ended
# (ISO E2E run 47109237264, attempt 2: REFUSE-DONE never reached the log).
# Closing our end lets tee write what it holds and exit. And poweroff
# returns at once while systemd stops the machine, so a script that only
# called it went on to its next steps; e2e_finish exits.

E2E_TEE_PID=''
# The runner's time limit for this VM, in seconds (e2e_live_script's
# LIMIT; 0: none known), and what a wait leaves of it for the report: the
# screen, the journal, the serial log drained and the power-off.
E2E_VM_LIMIT=${E2E_VM_LIMIT:-0}
E2E_REPORT_RESERVE=${E2E_REPORT_RESERVE:-90}
E2E_UPTIME=${E2E_UPTIME:-/proc/uptime}
E2E_WAIT_CUT=0

e2e_serial() {
    exec > >(tee -a /dev/ttyS0) 2>&1
    E2E_TEE_PID=$!
}

e2e_finish() {
    sync
    exec >/dev/null 2>&1
    # At most 10 s, in case a child still holds the pipe open.
    local _
    for _ in $(seq 1 100); do
        if [[ -z $E2E_TEE_PID ]] || ! kill -0 "$E2E_TEE_PID" 2>/dev/null; then
            break
        fi
        sleep 0.1
    done
    systemctl poweroff || poweroff
    exit 0
}

# e2e_fetch URL FILE [TRIES]: 0 once FILE holds the URL's body. Every
# failed try says so (curl's exit status and message); the host's server
# being down or the guest's network not up yet is retried, an HTTP error
# (a file the runner did not serve) is reported at once.
e2e_fetch() {
    local url=$1 out=$2 tries=${3:-10} n rc err
    for ((n = 1; n <= tries; n++)); do
        err=$(curl -fsS --connect-timeout 5 --max-time 600 -o "$out" "$url" 2>&1) && return 0
        rc=$?
        printf 'E2E-FETCH: %s try %d of %d failed (curl %d: %s)\n' "$url" "$n" "$tries" "$rc" "$err"
        ((rc == 22)) && return 1
        ((n < tries)) && sleep 3
    done
    return 1
}

# e2e_timeline: the last install run's timeline, for the run's per-step
# times (tests/e2e/install_timeline.py, ADR 0039): from the installer's own log,
# each step, each command it ran (the block image's check and write, ADR
# 0088, are such lines: "$ simurvan-installer: ..."), and where a stretch
# of files began (./ from the image's archive, / copied from the live
# system). Seconds
# as the log counts them; nothing secret is in these lines (the log masks
# a hash, and no passphrase is ever an argument).
e2e_timeline() {
    awk '/^\[ *[0-9]+s\] === install begins/ { n = NR } { line[NR] = $0 }
    END {
        kind = ""
        for (i = n; i <= NR; i++) {
            l = line[i]
            if (l ~ /^\[ *[0-9]+s\] (===|==>| ok)/ || l ~ /^\[ *[0-9]+s\]       \$ /) { print l; kind = ""; continue }
            if (l ~ /^\[ *[0-9]+s\]       \.\//) k2 = "archive"
            else if (l ~ /^\[ *[0-9]+s\]       \//) k2 = "live"
            else continue
            if (k2 != kind) { sub(/       .*/, "       (files: " k2 ")", l); print l; kind = k2 }
        }
    }' /run/simurvan/install.log 2>/dev/null | cut -c1-200 | sed 's/^/E2E-TL /'
}

# Seconds since the guest's kernel started: the VM's own clock, which the
# runner's limit also counts (from a few seconds earlier: the firmware).
e2e_uptime() {
    local up
    read -r up _ <"$E2E_UPTIME" 2>/dev/null || up=0
    printf '%s\n' "${up%%.*}"
}

# e2e_wait SECS CMD...: a wait that never outlives the VM. Without it a
# step that never came (a key the guest never got, an install that never
# began) held the script in a loop of up to 2400 s inside a VM limited to
# 1200 s: the runner said only "the VM did not power off" (ISO E2E jobs
# 145669023683, 146088351618, 146421694576), with no FAIL line, no screen
# and no journal. Now the wait ends E2E_REPORT_RESERVE s before the
# limit, so the test says what it waited for, and shows it.
# shellcheck disable=SC2034  # E2E_WAIT_CUT is read by the *-live.sh scripts
e2e_wait() {
    local secs=$1 now end
    shift
    E2E_WAIT_CUT=0
    now=$(e2e_uptime)
    end=$((now + secs))
    if ((E2E_VM_LIMIT > 0 && E2E_VM_LIMIT - E2E_REPORT_RESERVE < end)); then
        end=$((E2E_VM_LIMIT - E2E_REPORT_RESERVE))
        E2E_WAIT_CUT=1
    fi
    while true; do
        "$@" && { E2E_WAIT_CUT=0; return 0; }
        (($(e2e_uptime) >= end)) && return 1
        sleep 1
    done
}

# The installer's interface says in its log, once per run, when it reads
# keys on its terminal (simurvan-installer's READS_KEYS, ADR 0153): every
# key typed before that is thrown away (it discards what was typed ahead
# once the machine is read, which takes seconds on a busy runner). So a
# console gets no key until that line names it, counted from before the
# installer was started:
#
#   n=$(e2e_tui_count tty2); openvt -c 2 ... simurvan-installer &
#   e2e_wait 120 e2e_tui_up tty2 "$n" || ...FAIL, no key sent...
#
# A fixed pause there lost the first keys of a run (ISO E2E run
# 49190381809, attempt 2: Enter on Welcome gone, then every key one
# screen off). Earlier runs' lines, and those for another console, do not
# count.
E2E_INSTALL_LOG=${E2E_INSTALL_LOG:-/run/simurvan/install.log}
e2e_tui_count() { # e2e_tui_count TTY
    local n
    n=$(grep -c -- "^\[ *[0-9]*s\] the interface reads keys on /dev/$1 " "$E2E_INSTALL_LOG" 2>/dev/null)
    printf '%s\n' "${n:-0}"
}
e2e_tui_up() { # e2e_tui_up TTY N
    (($(e2e_tui_count "$1") > $2))
}
