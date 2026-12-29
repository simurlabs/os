#!/usr/bin/env bash
# The script= boot parameter: fetch that script (a URL or a path) and run
# it, once, on the first console. A cleartext URL requires script_sha256=
# with the SHA-256 of the expected file, supplied on the same trusted
# kernel command line. HTTPS can also be pinned this way. Simurvan's own (it replaces the releng
# profile's file of this name), for one reason: a download must not fail
# in silence. releng's version runs curl in a transient unit after
# network-online.target with -s: a refused connection is retried, but a
# link with no address yet ("couldn't connect", network unreachable) is
# not, and on failure it runs nothing and says nothing. That target is
# also reached when systemd-networkd-wait-online gives up after 120 s. An
# E2E boot then sat at its prompt from 138 s with no request in the
# server's log.
#
# Here every try is logged, a network that is not up yet is waited for
# within a bound, an HTTP error is reported at once, and a script that
# never arrives says so. Lines go to this console and to each serial
# console the kernel was given (console=ttyS…), where a test runner reads
# them.
#
#   SIMURVAN_CMDLINE      read instead of /proc/cmdline (tests)
#   SIMURVAN_SCRIPT_DEST  where the script goes (/tmp/startup_script)
#   SIMURVAN_SCRIPT_TRIES download tries (20), SIMURVAN_SCRIPT_PAUSE s between (3)
#   SIMURVAN_ONLINE_WAIT  s to wait for network-online.target (150)
#   SIMURVAN_DEV          where the consoles' device files are (/dev)
#   SIMURVAN_SERIAL_RETRIES, SIMURVAN_SERIAL_PAUSE  a cut-off serial
#                         line is written again (5 times, 0.2 s apart)

set -u

cmdline=${SIMURVAN_CMDLINE:-/proc/cmdline}
dest=${SIMURVAN_SCRIPT_DEST:-/tmp/startup_script}
tries=${SIMURVAN_SCRIPT_TRIES:-20}
pause=${SIMURVAN_SCRIPT_PAUSE:-3}
online_wait=${SIMURVAN_ONLINE_WAIT:-150}
devdir=${SIMURVAN_DEV:-/dev}
serial_retries=${SIMURVAN_SERIAL_RETRIES:-5}
serial_pause=${SIMURVAN_SERIAL_PAUSE:-0.2}

# The last occurrence of the parameter wins.
boot_param() {
    local key=$1 word value words=()
    read -r -a words 2>/dev/null <"$cmdline"
    for word in "${words[@]}"; do
        [[ $word == "$key="* ]] && value=${word#*=}
    done
    [[ -v value ]] || return 1
    printf '%s' "$value"
}

# Serial consoles named on the command line (console=ttyS0,115200).
serial_consoles() {
    local word dev words=()
    read -r -a words 2>/dev/null <"$cmdline"
    for word in "${words[@]}"; do
        [[ $word == console=ttyS* ]] || continue
        dev=${word#console=}
        printf '%s/%s\n' "$devdir" "${dev%%,*}"
    done
}

# One line to one serial console. A write can be cut off: when
# serial-getty@ttyS0 starts, systemd hangs the tty up (TTYVHangup=) and
# every descriptor open on it fails mid-write, so a line comes out
# half-written and the rest is lost (seen in an E2E: "simurvan script="
# then the next line). A failed write is made again on a fresh open,
# on its own line, a bounded number of times.
serial_put() {
    local dev=$1 line=$2 n
    printf '%s\r\n' "$line" >>"$dev" 2>/dev/null && return 0
    for ((n = 1; n <= serial_retries; n++)); do
        sleep "$serial_pause"
        printf '\r\n%s\r\n' "$line" >>"$dev" 2>/dev/null && return 0
    done
    return 1
}

log() {
    local line dev
    line="simurvan script=: $*"
    printf '%s\n' "$line"
    while read -r dev; do
        [[ -n $dev && -w $dev ]] && serial_put "$dev" "$line"
    done < <(serial_consoles)
    return 0
}

# What the network looks like, for a failed try's log.
net_state() {
    local addr route
    addr=$(ip -brief address show 2>/dev/null | grep -v '^lo ' | tr -s ' ' | tr '\n' ';')
    route=$(ip route show default 2>/dev/null | tr '\n' ';')
    printf 'addresses: %s default route: %s' "${addr:-none}" "${route:-none}"
}

download() {
    local url=$1 protocols=${1%%:*} n rc err
    [[ $protocols == https ]] || protocols+=,https
    # Nothing else in the live system pulls network-online.target in, so
    # it is started here (as releng's transient unit does with Wants=):
    # that waits for systemd-networkd-wait-online, which ends when a link
    # is online or after its own 120 s. Bounded here too.
    if ((online_wait > 0)); then
        log "waiting for the network (network-online.target, at most ${online_wait} s)"
        if ! timeout "$online_wait" systemctl start network-online.target 2>/dev/null; then
            log "the network is not online after ${online_wait} s; trying anyway ($(net_state))"
        fi
    fi
    log "downloading $url"
    for ((n = 1; n <= tries; n++)); do
        err=$(curl -q -fgsSL --proto "=$protocols" --proto-redir "=$protocols" \
            --connect-timeout 5 --max-time 120 -o "$dest" -- "$url" 2>&1) && return 0
        rc=$?
        log "try $n of $tries failed: curl $rc: ${err:-no message} ($(net_state))"
        # The server answered with an error (404, 500): no network
        # problem a wait would fix.
        ((rc == 22)) && return 1
        ((n < tries)) && sleep "$pause"
    done
    return 1
}

main() {
    local script digest actual
    script=$(boot_param script) || return 0
    [[ -n $script ]] || return 0
    # Once per boot: a second login on tty1 does not run it again.
    [[ -e $dest ]] && return 0
    if [[ $script =~ ^(http|https|ftp|tftp):// ]]; then
        if digest=$(boot_param script_sha256); then
            if [[ ! $digest =~ ^[0-9a-fA-F]{64}$ ]]; then
                log "FAILED: invalid script_sha256; nothing was run"
                return 1
            fi
        elif [[ $script != https://* ]]; then
            log "FAILED: cleartext startup scripts require script_sha256; nothing was run"
            return 1
        fi
        if ! download "$script"; then
            rm -f -- "$dest"
            log "FAILED: could not download $script; nothing was run"
            return 1
        fi
        if [[ -n $digest ]] &&
            { ! actual=$(sha256sum <"$dest") || [[ ${actual%% *} != "${digest,,}" ]]; }; then
            rm -f -- "$dest"
            log "FAILED: could not verify script_sha256 for $script; nothing was run"
            return 1
        fi
    elif ! cp -- "$script" "$dest" 2>/dev/null; then
        log "FAILED: cannot read $script; nothing was run"
        return 1
    fi
    chmod +x -- "$dest"
    log "running $script"
    "$dest"
}

if [[ ${SIMURVAN_CMDLINE:-} || $(tty) == /dev/tty1 ]]; then
    main
fi
