# shellcheck shell=bash
# Test-only, the ISO E2E's installed system alone: the simurvan channels
# come from the copy the runner froze when its job started
# (tests/e2e/freeze-repo.sh) and serves for the whole run, never from the
# live repository, which a publish changes under a run (ISO E2E run
# 49078782434, attempt 1: a 404 for simurvan.db.sig in the middle of
# Packages' "Publish to testing"). Only the transport changes: the frozen
# files are the published, signed ones, and pacman checks them as before
# (SigLevel = Required DatabaseRequired, the system's own keyring).
#
# iso-live.sh applies it to the installed disk before its first boot,
# after it keeps the installer's pacman.conf as /root/e2e/pacman.conf.installed;
# iso-guest.sh holds that copy to what a real install has
# (Server = $REPO_URL/$REPO_CHANNEL), then checks that the system's
# pacman.conf differs from it only in the simurvan Server lines. Nothing
# outside tests/, the two workflows that run them and the changelog names
# any of this, nothing that goes into the ISO or a package names the
# runner's address, and pacman-repo.sh (the installer's and simurvan's
# writer of the section) refuses a repository that is not https:// or
# file:/// (tests/repo_frozen_test.sh). Sourced; defines a value and
# functions only.
#
#   E2E_REPO_FROZEN    the frozen copy as the guest reaches it: the runner's
#                      web server (host-lib.sh, e2e_serve) at 10.0.2.2:8000,
#                      under repo/<channel>/
#   e2e_repo_frozen CONF REPO_CONF [BASE]
#                      in the pacman.conf CONF, every Server line that names
#                      a host of REPO_CONF (REPO_URL, REPO_MIRRORS,
#                      CHANNEL_MIRRORS) names BASE (E2E_REPO_FROZEN)
#                      instead, for the same channel, once in its section;
#                      every other line is kept as it is. Fails, CONF
#                      unchanged, when no line names one of those hosts, or
#                      one names it with no channel after it.
#   e2e_repo_frozen_only CONF INSTALLED NAME CHANNEL [BASE]
#                      CONF is INSTALLED but for its Server lines, and
#                      pacman reads [NAME] from BASE/CHANNEL alone, with
#                      INSTALLED's signature levels (pacman-conf's view of
#                      both)

E2E_REPO_FROZEN=http://10.0.2.2:8000/repo

e2e_repo_frozen() {
    local conf=$1 repo_conf=$2 base=${3:-$E2E_REPO_FROZEN} hosts tmp n left
    [[ -f $conf ]] || { printf 'e2e_repo_frozen: no %s\n' "$conf" >&2; return 1; }
    # repo.conf's hosts, read in a subshell (nothing else of it here).
    # shellcheck disable=SC2016
    hosts=$(bash -c 'source "$1" && printf "%s\n" "$REPO_URL" ${REPO_MIRRORS:-} ${CHANNEL_MIRRORS:-}' _ "$repo_conf") &&
        [[ -n $hosts ]] || { printf 'e2e_repo_frozen: no repository URL in %s\n' "$repo_conf" >&2; return 1; }
    tmp=$(mktemp -- "$conf.e2e.XXXXXX") || return 1
    # Prints how many lines it moved and how many still name a host (a
    # Server line under a host that is not BASE/<channel>: left as it was).
    read -r n left < <(awk -v hosts="$hosts" -v base="$base" -v out="$tmp" '
        BEGIN { nh = split(hosts, h, "\n") }
        /^[[:space:]]*\[[^]]+\][[:space:]]*$/ { delete seen }
        /^[[:space:]]*Server[[:space:]]*=/ {
            u = $0; sub(/^[^=]*=[[:space:]]*/, "", u); sub(/[[:space:]]+$/, "", u)
            for (i = 1; i <= nh; i++) {
                p = h[i] "/"
                if (h[i] == "" || index(u, p) != 1) continue
                ch = substr(u, length(p) + 1)
                if (ch !~ /^[a-z0-9_-]+$/) { left++; break }
                line = "Server = " base "/" ch
                n++
                if (!(line in seen)) { seen[line] = 1; print line > out }
                next
            }
        }
        { print > out }
        END { close(out); print n + 0, left + 0 }
    ' "$conf") && [[ -n ${n:-} ]] || { rm -f -- "$tmp"; return 1; }
    if ((n == 0 || left > 0)); then
        rm -f -- "$tmp"
        printf 'e2e_repo_frozen: %s: %d simurvan Server lines moved, %d not (no channel after the host); unchanged\n' "$conf" "$n" "$left" >&2
        return 1
    fi
    # Written in place: the file keeps its owner and mode.
    cat -- "$tmp" >"$conf" && rm -f -- "$tmp"
}

e2e_repo_frozen_only() {
    local conf=$1 installed=$2 name=$3 channel=$4 base=${5:-$E2E_REPO_FROZEN} now was
    now=$(pacman-conf --config "$conf" --repo "$name" 2>/dev/null) &&
        was=$(pacman-conf --config "$installed" --repo "$name" 2>/dev/null) || return 1
    [[ $(grep '^Server' <<<"$now") == "Server = $base/$channel" ]] &&
        [[ $(grep -v '^Server' <<<"$now") == "$(grep -v '^Server' <<<"$was")" ]] &&
        cmp -s <(grep -vE '^[[:space:]]*Server[[:space:]]*=' "$conf") <(grep -vE '^[[:space:]]*Server[[:space:]]*=' "$installed")
}
