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
#
# Why e2e_finish: a bare poweroff stops tee with the last lines still in
# its pipe, and the runner then misses the line that says the test ended
# (ISO E2E run 47109237264, attempt 2: REFUSE-DONE never reached the log).
# Closing our end lets tee write what it holds and exit. And poweroff
# returns at once while systemd stops the machine, so a script that only
# called it went on to its next steps; e2e_finish exits.

E2E_TEE_PID=''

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

# e2e_times: the last install run's times by the installer's own monotonic
# clock (/run/simurvan/install-times.tsv, ADR 0051): each step, the install,
# letting go of the disk and what the person waited, as E2E-TIMES lines the
# host checks against the budget (tests/ci/install_budget.py). A missing
# file prints a line that says so: the host then fails the budget check.
e2e_times() { # e2e_times [FILE]: FILE for tests only
    local f=${1:-/run/simurvan/install-times.tsv}
    if [[ -s $f ]]; then
        sed 's/^/E2E-TIMES /' "$f"
    else
        echo "E2E-TIMES # missing: $f"
    fi
}

# e2e_timeline: the last install run's timeline, for the run's per-step
# times (tests/e2e/install_timeline.py, ADR 0039): from the installer's own log,
# each step, each command it ran, and where a stretch of files began
# (./ from the image's archive, / copied from the live system). Seconds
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
