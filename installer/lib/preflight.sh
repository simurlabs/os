# shellcheck shell=bash
# Read-only checks that must pass before the installer changes anything.
# They mirror `simurvan doctor`, which cannot be used here because the
# simurvan binary is not installed yet.
#
# Every path is read under ${SIMURVAN_ROOT:-} so tests can point the checks
# at a fake root. Each check prints one line and returns 0 (pass), 1 (fail).

: "${SIMURVAN_ROOT:=}"
: "${SIMURVAN_MIN_FREE_GB:=10}"

# Echo the value of KEY from an os-release file.
_os_release_get() {
    local key=$1 file=$2 line
    while IFS= read -r line || [[ -n $line ]]; do
        if [[ $line == "$key="* ]]; then
            line=${line#*=}
            line=${line#\"}; line=${line%\"}
            line=${line#\'}; line=${line%\'}
            printf '%s' "$line"
            return 0
        fi
    done <"$file"
    return 1
}

preflight_os() {
    local f="$SIMURVAN_ROOT/etc/os-release" id
    if [[ ! -r $f ]]; then
        log_err "os: cannot read /etc/os-release"
        return 1
    fi
    id=$(_os_release_get ID "$f") || id=unknown
    if [[ $id == arch ]]; then
        log_ok "os: Arch Linux"
        return 0
    fi
    # The simurvan package names the system Simurvan (ID_LIKE=arch, ADR
    # 0070), so a re-run after its install still resumes.
    if [[ $id == simurvan ]] && [[ " $(_os_release_get ID_LIKE "$f" || true) " == *" arch "* ]]; then
        log_ok "os: Simurvan (Arch Linux)"
        return 0
    fi
    log_err "os: '$id' is not Arch Linux; Simurvan installs on Arch only"
    return 1
}

preflight_uefi() {
    if [[ -d "$SIMURVAN_ROOT/sys/firmware/efi" ]]; then
        log_ok "uefi: booted in UEFI mode"
        return 0
    fi
    log_err "uefi: not booted in UEFI mode; legacy BIOS is not supported"
    return 1
}

preflight_root_fs() {
    local f="$SIMURVAN_ROOT/proc/self/mounts" dev mnt ty rest found=''
    [[ -r $f ]] || f="$SIMURVAN_ROOT/proc/mounts"
    if [[ ! -r $f ]]; then
        log_err "root-fs: cannot read the mount table"
        return 1
    fi
    # The last entry for / wins, as in the kernel's view.
    # shellcheck disable=SC2034  # dev and rest are positional placeholders
    while read -r dev mnt ty rest; do
        [[ $mnt == / ]] && found=$ty
    done <"$f"
    if [[ $found == btrfs ]]; then
        log_ok "root-fs: / is btrfs"
        return 0
    fi
    log_err "root-fs: / is '${found:-nothing}', not btrfs; snapshots need a btrfs root"
    return 1
}

preflight_not_root() {
    if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
        log_err "user: run as your normal user, not root; sudo is used where needed"
        return 1
    fi
    log_ok "user: $(id -un)"
}

preflight_sudo() {
    if command -v sudo >/dev/null 2>&1; then
        log_ok "sudo: available"
        return 0
    fi
    log_err "sudo: not installed (pacman -S sudo, then add your user to wheel)"
    return 1
}

preflight_free_space() {
    local avail_kb gb
    avail_kb=$(df -Pk "${SIMURVAN_ROOT:-/}" | awk 'NR==2 {print $4}')
    gb=$((avail_kb / 1024 / 1024))
    if ((gb >= SIMURVAN_MIN_FREE_GB)); then
        log_ok "disk: ${gb} GB free"
        return 0
    fi
    log_err "disk: ${gb} GB free, need at least ${SIMURVAN_MIN_FREE_GB} GB"
    return 1
}

# Does URL answer 200? Two tries, so one dropped connection is not a
# verdict on the network.
_preflight_url_answers() {
    local url=$1 try code
    for try in 1 2; do
        code=$(curl -sS -o /dev/null -w '%{http_code}' --connect-timeout 8 --max-time 20 "$url" 2>/dev/null) &&
            [[ $code == 200 ]] && return 0
        ((try < 2)) && sleep "${SIMURVAN_NET_RETRY_DELAY:-2}"
    done
    return 1
}

# The install downloads from pacman's mirrors, so those are what must
# answer: each active `Server =` in the mirrorlist is asked for core.db,
# the first file pacman fetches, and one answer is enough. archlinux.org's
# website is only asked when there is no mirrorlist; it can be down while
# the mirrors serve (2026-12-06), and up while they do not.
preflight_network() {
    if [[ -n ${SIMURVAN_OFFLINE:-} ]]; then
        log_warn "network: skipped (SIMURVAN_OFFLINE set); packages must come from a local mirror"
        return 0
    fi
    if ! command -v curl >/dev/null 2>&1; then
        log_err "network: curl is not installed, so nothing can be downloaded"
        return 1
    fi
    local list="$SIMURVAN_ROOT/etc/pacman.d/mirrorlist" arch line url host asked=0
    arch=$(uname -m)
    if [[ -r $list ]]; then
        while IFS= read -r line || [[ -n $line ]]; do
            line=${line%%#*}
            [[ $line =~ ^[[:space:]]*Server[[:space:]]*=[[:space:]]*([^[:space:]]+) ]] || continue
            url=${BASH_REMATCH[1]}
            url=${url//\$repo/core}
            url=${url//\$arch/$arch}/core.db
            host=${url#*://}
            host=${host%%/*}
            asked=$((asked + 1))
            if _preflight_url_answers "$url"; then
                log_ok "network: mirror $host answers"
                return 0
            fi
        done <"$list"
    fi
    if ((asked > 0)); then
        log_err "network: none of the $asked mirror(s) in /etc/pacman.d/mirrorlist answers (set SIMURVAN_OFFLINE=1 to use a local mirror)"
        return 1
    fi
    if _preflight_url_answers https://archlinux.org/mirrorlist/; then
        log_ok "network: archlinux.org reachable (no mirrorlist to ask)"
        return 0
    fi
    log_err "network: cannot reach archlinux.org and there is no mirrorlist (set SIMURVAN_OFFLINE=1 to use a local mirror)"
    return 1
}

# Run every check, report all failures, return non-zero if any failed.
preflight_all() {
    local failed=0 check
    for check in preflight_os preflight_uefi preflight_root_fs preflight_not_root \
        preflight_sudo preflight_free_space preflight_network; do
        "$check" || failed=$((failed + 1))
    done
    if ((failed > 0)); then
        log_err "$failed preflight check(s) failed; nothing was changed"
        return 1
    fi
    log_ok "all preflight checks passed"
}
