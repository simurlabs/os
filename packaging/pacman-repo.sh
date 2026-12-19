#!/usr/bin/env bash
# Keep the simurvan repository (packaging/repo.conf) in a pacman.conf, in
# front of Arch's repositories, so pacman takes simurvan's packages from it.
#
#   bash packaging/pacman-repo.sh [--channel C] PACMAN_CONF   add or update it
#   bash packaging/pacman-repo.sh [--channel C] --print       print the block only
#   bash packaging/pacman-repo.sh [--channel C] --print-nonfree
#                                       print the [simurvan-nonfree] section only
#
# The section lives between "# BEGIN simurvan repository" and "# END simurvan
# repository" lines and is rewritten whenever it differs from repo.conf
# (another channel, a new mirror), so a promotion to stable or a new host
# reaches systems already installed. The machine's own choices live in
# /etc/simurvan/repo.conf (same keys, e.g. REPO_CHANNEL=stable or a local
# REPO_URL) and win over the packaged ones. A hand-written [simurvan] section is
# replaced by the marked one. Nothing outside the block changes, and an
# up-to-date file is not written at all. Used by the ISO installer and
# install.sh.
#
# Arch's own repositories ([core], [extra], [multilib]) are pointed at the
# dated snapshot (ADR 0012): their Include lines become
# "Include = /etc/pacman.d/simurvan-archive", the file the simurvan-snapshot
# package owns, but only while that file exists and names a server. Without
# it they are pointed back at /etc/pacman.d/mirrorlist, so pacman always has
# somewhere to go. Mixing the archive with live mirrors in one repository is
# never done (the Arch Linux Archive warns against it). The repository and its database must be signed by the key the
# simurvan-keyring package makes pacman trust: install that package first.
#
# On aarch64 (pacman's Architecture, else the machine's; ADR 0018, decision
# 5) Arch has no server at all, so the block also holds Simurvan's pinned
# copy of the base, [simurvan-core] and [simurvan-extra], each including the
# server list the simurvan-snapshot package owns
# (/etc/pacman.d/simurvan-aarch64-core, -extra); [simurvan] reads the
# channel's aarch64 release (<channel>-aarch64); and Arch's [core], [extra]
# and [multilib] sections are switched off line by line ("#aarch64-off: "),
# since a live Ports mirror next to the copy would be a partial upgrade.
# Without both server lists nothing changes and the run fails, saying why.
# On every other architecture the output is what it always was
# (tests/iso_test.sh compares it with tests/fixtures/pacman-repo), but for
# [multilib] (ADR 0240): with MULTILIB=on (repo.conf; the machine's
# /etc/simurvan/repo.conf may say off) pacman's commented "#[multilib]"
# and its Include and SigLevel lines are switched on (a commented Server
# line stays commented; a section left without an Include gets one), and
# a file with no [multilib] at all gets one at its end; like [core] and
# [extra] it then reads the dated snapshot. MULTILIB=off changes nothing in it. aarch64 never gets it.
#
# [simurvan-nonfree] (ADR 0043), x86_64 only: inside the same block, after
# [simurvan], when and only when a package of NONFREE_PACKAGES (repo.conf)
# is installed on the system the file belongs to (its pacman database,
# <root>/var/lib/pacman/local; SIMURVAN_PACMAN_LOCAL for tests). So the
# installer gets it exactly when it installed NVIDIA's 580 driver, every
# later run keeps it while the driver is there, and it goes with the last
# such package. It is served from REPO_URL alone, the release
# <channel>-nonfree: never from a mirror (Codeberg takes free software
# only). For a channel it is not published for (NONFREE_CHANNELS), the
# file is left unchanged and the run fails, saying why: a section naming a
# release that does not exist would stop every `pacman -Sy`.
#
# SIMURVAN_NONFREE_WANTED=1 (ADR 0045) writes the section with none of its
# packages installed yet: simurvan-hardware-later sets it for the one
# `simurvan update --add` that installs NVIDIA's 580 driver on the first
# boot with a network, and runs this again without it when that fails, so
# the section goes again with nothing of it installed.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# repo.conf sits beside this script in the checkout and on the ISO; an
# installed system keeps it in Simurvan's config/ (ADR 0028: this script is
# /usr/share/simurvan/bin/pacman-repo).
CONF=$HERE/repo.conf
[[ -f $CONF ]] || CONF=$HERE/../config/repo.conf
# shellcheck source=repo.conf
source "$CONF"
LOCAL_CONF=${SIMURVAN_REPO_LOCAL_CONF:-/etc/simurvan/repo.conf}
if [[ -f $LOCAL_CONF ]]; then
    # shellcheck source=/dev/null
    source "$LOCAL_CONF"
fi
die() { printf 'pacman-repo: %s\n' "$*" >&2; exit 1; }
NONFREE_NAME=${NONFREE_NAME:-simurvan-nonfree}
NONFREE_SUFFIX=${NONFREE_SUFFIX:--nonfree}

[[ $REPO_NAME =~ ^[a-z0-9_-]+$ ]] || die "bad REPO_NAME in repo.conf: $REPO_NAME"
[[ $NONFREE_NAME =~ ^[a-z0-9_-]+$ && $NONFREE_NAME != "$REPO_NAME" ]] || die "bad NONFREE_NAME in repo.conf: $NONFREE_NAME"
CHANNEL=$REPO_CHANNEL
if [[ ${1:-} == --channel ]]; then
    CHANNEL=${2:-}
    shift 2 || die "--channel needs a value"
fi
[[ $CHANNEL =~ ^[a-z0-9_-]+$ ]] || die "bad channel: $CHANNEL"
for u in "$REPO_URL" ${REPO_MIRRORS:-} ${CHANNEL_MIRRORS:-}; do
    [[ $u == https://* || $u == file:///* ]] || die "repository URL is not https:// (or file:///): $u"
done

# The architecture pacman.conf (or, with "auto" or none, the machine)
# installs for; only its first word matters (x86_64 x86_64_v3).
target_arch() { # target_arch [PACMAN_CONF]
    local a=''
    if [[ -n ${1:-} ]]; then
        a=$(awk '
            /^[[:space:]]*\[[^]]+\][[:space:]]*$/ { opt = ($0 ~ /^[[:space:]]*\[options\]/); next }
            opt && /^[[:space:]]*Architecture[[:space:]]*=/ { sub(/^[^=]*=[[:space:]]*/, ""); split($0, w, /[[:space:]]+/); print w[1]; exit }
        ' "$1")
    fi
    [[ -n $a && $a != auto ]] || a=${SIMURVAN_MACHINE:-$(uname -m)}
    printf '%s' "$a"
}
OFF='#aarch64-off: '
A64_CORE=/etc/pacman.d/simurvan-aarch64-core
A64_EXTRA=/etc/pacman.d/simurvan-aarch64-extra

BEGIN_MARK="# BEGIN simurvan repository (written by simurvan; edits inside are replaced)"
END_MARK="# END simurvan repository"
section() { # section ARCH
    local u ch=$CHANNEL r
    [[ $1 == aarch64 ]] && ch=${CHANNEL%-aarch64}-aarch64
    printf '%s\n' "$BEGIN_MARK"
    printf '[%s]\n' "$REPO_NAME"
    printf 'SigLevel = Required DatabaseRequired\n'
    # pacman tries the servers in order: the main host, then each mirror,
    # then the hosts that carry the channels only (ADR 0020).
    for u in "$REPO_URL" ${REPO_MIRRORS:-} ${CHANNEL_MIRRORS:-}; do
        printf 'Server = %s/%s\n' "$u" "$ch"
    done
    if [[ $1 == aarch64 ]]; then
        for r in core extra; do
            printf '\n[%s-%s]\nSigLevel = Required DatabaseRequired\nInclude = /etc/pacman.d/simurvan-aarch64-%s\n' "$REPO_NAME" "$r" "$r"
        done
    fi
    printf '%s\n\n' "$END_MARK"
}

# [simurvan-nonfree] (ADR 0043): REPO_URL only, the channel's -nonfree
# release, for a channel it is published for.
nonfree_published() { [[ " ${NONFREE_CHANNELS:-} " == *" $CHANNEL "* ]]; }
nonfree_section() {
    printf '\n[%s]\n' "$NONFREE_NAME"
    printf 'SigLevel = Required DatabaseRequired\n'
    printf 'Server = %s/%s%s\n' "$REPO_URL" "$CHANNEL" "$NONFREE_SUFFIX"
}
# The first package of NONFREE_PACKAGES installed in the pacman database
# LOCAL_DB (a package's entry is NAME-VERSION-REL/desc), or nothing.
nonfree_installed() {
    local x d
    for x in ${NONFREE_PACKAGES:-}; do
        for d in "$LOCAL_DB/$x"-*/desc; do
            [[ -f $d ]] || continue
            if [[ $(awk '/^%NAME%$/ { getline; print; exit }' "$d") == "$x" ]]; then
                printf '%s' "$x"
                return 0
            fi
        done
    done
    return 1
}

case ${1:-} in
    --print) section "$(target_arch)"; exit 0 ;;
    --print-nonfree)
        [[ $(target_arch) == x86_64 ]] || die "[$NONFREE_NAME] is x86_64 only"
        nonfree_published || die "[$NONFREE_NAME] is not published for the $CHANNEL channel (NONFREE_CHANNELS: ${NONFREE_CHANNELS:-none})"
        nonfree_section | sed 1d
        exit 0 ;;
    '' | -*) die "usage: bash pacman-repo.sh [--channel C] PACMAN_CONF | --print | --print-nonfree" ;;
esac
CONF=$1
[[ -f $CONF ]] || die "$CONF does not exist"
ARCH=$(target_arch "$CONF")
if [[ $ARCH == aarch64 ]]; then
    grep -qE "^[[:space:]]*(${OFF})?\\[core\\][[:space:]]*\$" -- "$CONF" || die "$CONF has no [core] section"
else
    grep -qE '^[[:space:]]*\[core\][[:space:]]*$' -- "$CONF" || die "$CONF has no [core] section"
fi

# The archive list as pacman.conf names it, and where it is on this disk
# (the config may belong to a system mounted elsewhere, as in the installer).
ARCHIVE_PATH=/etc/pacman.d/simurvan-archive
root=''
case $CONF in */etc/pacman.conf) root=${CONF%/etc/pacman.conf} ;; esac
ARCHIVE_FILE=${SIMURVAN_ARCHIVE_FILE:-$root$ARCHIVE_PATH}
LOCAL_DB=${SIMURVAN_PACMAN_LOCAL:-$root/var/lib/pacman/local}
nonfree=''
if [[ $ARCH == x86_64 ]] && nonfree=$(nonfree_installed); then
    nonfree_published ||
        die "$nonfree is installed, but [$NONFREE_NAME] is not published for the $CHANNEL channel (ADR 0043; NONFREE_CHANNELS: ${NONFREE_CHANNELS:-none}): its updates would stop, so $CONF is unchanged. Stay on a channel that has it, or remove $nonfree first"
elif [[ $ARCH == x86_64 && ${SIMURVAN_NONFREE_WANTED:-} == 1 ]]; then
    nonfree_published ||
        die "[$NONFREE_NAME] is wanted for the hardware plan (ADR 0045), but it is not published for the $CHANNEL channel (NONFREE_CHANNELS: ${NONFREE_CHANNELS:-none}); $CONF is unchanged"
    nonfree='the hardware plan (to install)'
fi
# ADR 0240: [multilib] on x86_64 only (Arch has it for no other).
multilib=0
if [[ $ARCH == x86_64 && ${MULTILIB:-on} == on ]]; then
    multilib=1
fi
use_archive=0
if [[ $ARCH != aarch64 ]] && [[ -f $ARCHIVE_FILE ]] && grep -qE '^[[:space:]]*Server[[:space:]]*=' -- "$ARCHIVE_FILE"; then
    use_archive=1
fi
if [[ $ARCH == aarch64 ]]; then
    for f in "$root$A64_CORE" "$root$A64_EXTRA"; do
        if [[ ! -f $f ]] || ! grep -qE '^[[:space:]]*Server[[:space:]]*=' -- "$f"; then
            die "aarch64: $f is missing or names no server (it comes with simurvan-snapshot); $CONF is unchanged"
        fi
    done
fi

nonfree_from() { [[ -z $nonfree ]] || printf ', and [%s] for %s' "$NONFREE_NAME" "$nonfree"; }
base_from() {
    if [[ $ARCH == aarch64 ]]; then echo "aarch64: the base from [$REPO_NAME-core] and [$REPO_NAME-extra] only"
    elif [[ $use_archive == 1 ]]; then echo "Arch from the dated snapshot"
    else echo "Arch from the mirrorlist"; fi
}

# Write next to the file and rename over it: a cut-off run never leaves a
# half-written pacman.conf. Mode and owner are kept.
tmp=$(mktemp -- "$CONF.simurvan.XXXXXX")
trap 'rm -f -- "$tmp"' EXIT
block=$(section "$ARCH"; printf x)
block=${block%x}
if [[ -n $nonfree ]]; then
    # Inside the block, before its END line.
    block=${block%"$END_MARK"$'\n\n'}$(nonfree_section)$'\n'"$END_MARK"$'\n\n'
fi
# Drop the old block (marked, or a hand-written [simurvan] section), then put the current one before the
# first repository section (testing repositories, when enabled, come before
# [core]).
awk -v block="$block" -v name="$REPO_NAME" -v nfname="$NONFREE_NAME" -v archive="$ARCHIVE_PATH" -v use_archive="$use_archive" \
    -v a64="$([[ $ARCH == aarch64 ]] && echo 1 || echo 0)" -v off="$OFF" -v multilib="$multilib" '
    function is_header(l) { return l ~ /^[[:space:]]*\[[^]]+\][[:space:]]*$/ }
    # ADR 0240: pacman'"'"'s commented [multilib] switched on, its header and
    # the commented lines right under it (Include, SigLevel). A commented
    # Server line stays commented: only Include lines are pointed at the
    # dated snapshot, so a live Server here would be an undated repository
    # beside a dated [core] and [extra]. A section left with no Include
    # gets the managed one where the commented lines end.
    function ml_include() { return "Include = " (use_archive == 1 ? archive : "/etc/pacman.d/mirrorlist") }
    multilib == 1 && !inblock && /^[[:space:]]*#[[:space:]]*\[multilib\][[:space:]]*$/ { $0 = "[multilib]"; uncomment = 1; ml_inc = 0 }
    uncomment && $0 != "[multilib]" {
        if (/^[[:space:]]*#[[:space:]]*(Include|SigLevel)[[:space:]]*=/) {
            sub(/^[[:space:]]*#[[:space:]]*/, "")
            if (/^Include[[:space:]]*=/) ml_inc = 1
        } else if (!/^[[:space:]]*#[[:space:]]*Server[[:space:]]*=/) {
            uncomment = 0
            if (!ml_inc) print ml_include()
        }
    }
    /^[[:space:]]*\[multilib\][[:space:]]*$/ { has_multilib = 1 }
    is_header($0) { sec = $0; gsub(/[][[:space:]]/, "", sec) }
    # aarch64: the copy only. A section switched off earlier is a comment
    # now; its header still marks where the block goes.
    a64 && !inblock && (sec == "core" || sec == "extra" || sec == "multilib") && !/^[[:space:]]*(#|$)/ {
        if (!done) { printf "%s", block; done = 1 }
        inold = 0; print off $0; next
    }
    a64 && !inblock && index($0, off "[") == 1 && !done { printf "%s", block; done = 1 }
    a64 && !inblock && $0 ~ ("^[[:space:]]*\\[" name "-(core|extra)\\][[:space:]]*$") { inold = 1; sec = ""; next }
    (sec == "core" || sec == "extra" || sec == "multilib") && /^[[:space:]]*Include[[:space:]]*=/ {
        if (use_archive == 1) { $0 = "Include = " archive }
        else if (index($0, archive) > 0) { $0 = "Include = /etc/pacman.d/mirrorlist" }
    }
    index($0, "# BEGIN simurvan repository") == 1 { inblock = 1; next }
    inblock { if (index($0, "# END simurvan repository") == 1) { inblock = 0; skipblank = 1 } ; next }
    $0 ~ ("^[[:space:]]*\\[" name "\\][[:space:]]*$") { inold = 1; next }
    # A [simurvan-nonfree] outside the block: the block has it when it should.
    $0 ~ ("^[[:space:]]*\\[" nfname "\\][[:space:]]*$") { inold = 1; next }
    inold && !is_header($0) { next }
    inold { inold = 0 }
    skipblank && /^[[:space:]]*$/ { skipblank = 0; next }
    { skipblank = 0 }
    !done && is_header($0) && $0 !~ /^[[:space:]]*\[options\]/ { printf "%s", block; done = 1 }
    { print }
    END {
        if (a64 && !done) printf "\n%s", block
        if (uncomment && !ml_inc) print ml_include()
        if (multilib == 1 && !has_multilib) printf "\n[multilib]\n%s\n", ml_include()
    }
' "$CONF" >"$tmp"
# Compared with sha256sum (coreutils, in base), not cmp (diffutils, which
# a minimal system may not have: the aarch64 E2E root printed
# "cmp: command not found" and rewrote an unchanged file).
if [[ $(sha256sum <"$tmp") == "$(sha256sum <"$CONF")" ]]; then
    rm -f -- "$tmp"
    trap - EXIT
    printf 'pacman-repo: %s already up to date ([%s] %s%s, %s); unchanged\n' "$CONF" "$REPO_NAME" "$CHANNEL" "$(nonfree_from)" "$(base_from)"
    exit 0
fi
grep -qxF "[$REPO_NAME]" -- "$tmp" || die "could not place [$REPO_NAME] in $CONF"
chmod --reference="$CONF" -- "$tmp"
chown --reference="$CONF" -- "$tmp" 2>/dev/null || true
sync -- "$tmp" 2>/dev/null || true
mv -f -- "$tmp" "$CONF"
trap - EXIT
printf 'pacman-repo: [%s] (%s%s) set in %s; %s\n' "$REPO_NAME" "$CHANNEL" "$(nonfree_from)" "$CONF" "$(base_from)"
