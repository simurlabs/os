#!/usr/bin/env bash
# What the simurvan repositories actually serve, read back from where
# installs read it, and held to this checkout (release step R1): the proof
# that the package pipeline ends where it should, not a note that it ran.
#
#   packaging/repo-audit.sh channel CHANNEL   (testing, testing-nonfree)
#   packaging/repo-audit.sh table CHANNEL     (on Arch, as root: pacman)
#
# channel: the channel's database and its file list, each checked against
# its signature by a key of REPO_TRUSTED_FPRS (packaging/repo.conf; during
# a key rotation the old key's signatures are still good, ADR 0145), with
# the keys from packaging/simurvan-keyring alone (no keyring of this
# machine is trusted); then every package the database names is downloaded
# with its signature: its SHA-256 and size are the database's, its
# signature is by a trusted key. Then what must be there:
# - a free channel ([simurvan], testing): no package of NONFREE_PACKAGES
#   and no LicenseRef-* license (ADR 0043); simurvan-keyring,
#   simurvan-snapshot, quickshell and hyprland each at its recipe's
#   version, and so the hardware kernels (ADR 0068 decision 4): linux-t2
#   and linux-surface, each with its -headers; simurvan, built from a
#   commit of this repository's history (when git can tell);
# - a -nonfree channel ([simurvan-nonfree], ADR 0043): exactly
#   NONFREE_PACKAGES, each at its recipe's version with a LicenseRef-*
#   license; the modules depend on exactly the snapshot's linux and on
#   their user space at its version, and every module file is under that
#   linux's /usr/lib/modules/<release>/ (a set for another kernel would
#   hold every update of the machines that have it, or not load at all).
#
# table: every x86_64 row of the hardware table
# (system/usr/share/simurvan/config/hardware.toml, ADR 0042) is installable
# from the snapshot and CHANNEL's [simurvan-nonfree]: pacman resolves the
# row's packages (packages and nonfree) with every dependency, signatures
# required, and every package of a row that depends on linux carries its
# modules for the snapshot's linux. This is each GPU generation's path:
# nvidia-open (Turing and newer), nvidia-580xx (Maxwell, Pascal, Volta),
# nouveau (no package: the kernel's own), AMD and Intel. Run where pacman
# reads the snapshot (packaging/use-snapshot.sh), as root (pacman-key);
# nothing of the machine's own pacman database changes.
#
# The snapshot's linux is that day's core.db's (ARCHIVE_URL, snapshot.conf)
# or AUDIT_LINUX. AUDIT_REPO_URL, AUDIT_ARCHIVE_URL, AUDIT_KEYRING,
# AUDIT_KEY_FPR and AUDIT_PACMAN_CONF (the snapshot's pacman.conf, default
# /etc/pacman.conf) point it at stand-ins (tests/repo_audit_test.sh).
# Needs curl, tar, zstd, sha256sum, gpg (gpgv when there); table also
# pacman, pacman-key and python3 (3.11 or newer: tomllib).
#
# Every finding is printed; the exit status is 1 when any is a failure.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd -- "$HERE/.." && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
# shellcheck source=snapshot.conf
source "$HERE/snapshot.conf"
# shellcheck source=signature.sh
source "$HERE/signature.sh"
die() { printf 'repo-audit: %s\n' "$*" >&2; exit 2; }
FAILS=0
ok() { printf 'ok    %s\n' "$*"; }
bad() { printf 'FAIL  %s\n' "$*"; FAILS=$((FAILS + 1)); }

REPO_BASE=${AUDIT_REPO_URL:-$REPO_URL}
ARCHIVE=${AUDIT_ARCHIVE_URL:-$ARCHIVE_URL}
KEYRING=${AUDIT_KEYRING:-$HERE/simurvan-keyring/simurvan.asc}
KEY_FPRS=${AUDIT_KEY_FPR:-$REPO_TRUSTED_FPRS}
KEY_FPR=${KEY_FPRS// / or }   # in messages
TABLE=$ROOT/system/usr/share/simurvan/config/hardware.toml
read -r -a NONFREE <<<"${NONFREE_PACKAGES:-}"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
get() { curl -fsSL --retry 3 -o "$2" -- "$1" 2>/dev/null; }

# ------------------------------------------------------------ signatures
# The key, and only it: a keyring of its own, never this machine's.
[[ -s $KEYRING ]] || die "no key at $KEYRING"
export GNUPGHOME=$work/gnupg
install -d -m700 -- "$GNUPGHOME"
gpg --batch --quiet --dearmor <"$KEYRING" >"$work/key.gpg" 2>/dev/null || die "cannot read the key $KEYRING"
# The primary key fingerprint of SIG's one good signature of FILE, or
# nothing: as pacman takes it, a check that fails, a signature by an
# expired or revoked key, an expired signature, and several signatures are
# none (packaging/signature.sh, audit RV-CI-6).
signer() { # signer SIG FILE
    local status fpr
    if command -v gpgv >/dev/null; then
        status=$(gpgv --status-fd 1 --keyring "$work/key.gpg" -- "$1" "$2" 2>/dev/null) || return 0
    else
        status=$(gpg --batch --no-default-keyring --keyring "$work/key.gpg" --trust-model always \
            --status-fd 1 --verify -- "$1" "$2" 2>/dev/null) || return 0
    fi
    fpr=$(sig_signer "$status") || return 0
    printf '%s' "$fpr"
}
# A good signature by one of KEY_FPRS; SIGNER says whose.
SIGNER=
signed_by_key() {
    SIGNER=$(signer "$1" "$2")
    [[ -n $SIGNER && " $KEY_FPRS " == *" $SIGNER "* ]]
}

# --------------------------------------------------------------- helpers
recipe_var() { # recipe_var RECIPE VAR
    # shellcheck disable=SC2016  # expanded by the inner bash
    bash -c 'source "$1" >/dev/null 2>&1; eval "printf %s \"\${$2}\""' _ "$HERE/$1/PKGBUILD" "$2"
}
recipe_version() { printf '%s-%s' "$(recipe_var "$1" pkgver)" "$(recipe_var "$1" pkgrel)"; }
# The kernel release a linux package version installs its modules under:
# 7.3.6.arch1-1 -> 7.3.6-arch1-1 (Arch's linux: pkgver with the first
# ".arch" as "-arch", then -pkgrel).
kernel_release() { local v=$1; printf '%s' "${v/.arch/-arch}"; }
snapshot_linux() {
    if [[ -n ${AUDIT_LINUX:-} ]]; then
        printf '%s' "$AUDIT_LINUX"
        return 0
    fi
    get "$ARCHIVE/$SNAPSHOT/core/os/x86_64/core.db" "$work/core.db" || return 1
    tar -tzf "$work/core.db" | sed -n 's|^linux-\([0-9][^/]*\)/$|\1|p' | head -n1
}
# db_entries DB: one line per package: NAME VERSION FILENAME SHA256 CSIZE
db_entries() {
    local d
    tar -tzf "$1" | grep '/desc$' | while read -r d; do
        tar -xzOf "$1" "$d" | awk '
            /^%[A-Z0-9]+%$/ { k = $0; next }
            NF && !(k in v) { v[k] = $0 }
            END { print v["%NAME%"], v["%VERSION%"], v["%FILENAME%"], v["%SHA256SUM%"], v["%CSIZE%"] }'
    done
}
db_field() { # db_field DB NAME-VERSION FIELD: the lines of one field
    tar -xzOf "$1" "$2/desc" | awk -v k="%$3%" '$0 == k { on = 1; next } /^%.*%$/ { on = 0 } on && NF'
}
pkginfo() { tar --zstd -xOf "$1" .PKGINFO 2>/dev/null || bsdtar -xOf "$1" .PKGINFO; }
pkgfiles() { { tar --zstd -tf "$1" 2>/dev/null || bsdtar -tf "$1"; } | sed 's|^\./||'; }
same_version() { # same_version CHANNEL NAME PUBLISHED RECIPE
    if [[ $3 == "$4" ]]; then
        ok "$1: $2 $3, its recipe's version"
    else
        bad "$1: $2 is $3, but its recipe builds $4"
    fi
}

# --------------------------------------------------------------- channel
channel() {
    local channel=$1 db nonfree=0 url
    if [[ $channel == *"$NONFREE_SUFFIX" ]]; then
        [[ " ${NONFREE_CHANNELS:-} " == *" ${channel%"$NONFREE_SUFFIX"} "* ]] ||
            die "$NONFREE_NAME is not published for ${channel%"$NONFREE_SUFFIX"} (NONFREE_CHANNELS: ${NONFREE_CHANNELS:-none})"
        nonfree=1
        db=$NONFREE_NAME
    else
        [[ $channel =~ ^(testing|stable)$ ]] || die "unknown channel: $channel (testing, stable, testing$NONFREE_SUFFIX)"
        db=$REPO_NAME
    fi
    url=$REPO_BASE/$channel
    printf '== %s: [%s] at %s\n' "$channel" "$db" "$url"
    local n f
    for n in db files; do
        if ! get "$url/$db.$n" "$work/$db.$n"; then
            bad "$channel: no $db.$n at $url"
            continue
        fi
        if get "$url/$db.$n.sig" "$work/$db.$n.sig" && signed_by_key "$work/$db.$n.sig" "$work/$db.$n"; then
            ok "$channel: $db.$n is signed by $SIGNER"
        else
            bad "$channel: $db.$n has no good signature by $KEY_FPR"
        fi
    done
    [[ -s $work/$db.db ]] || return 0
    local entries
    entries=$(db_entries "$work/$db.db") || { bad "$channel: $db.db is not a pacman database"; return 0; }
    [[ -n $entries ]] || { bad "$channel: $db.db names no package"; return 0; }
    declare -A ver=()
    local name v sha size got
    while read -r name v f sha size; do
        ver[$name]=$v
        if ! get "$url/$f" "$work/pkg"; then
            bad "$channel: $f is in the database but cannot be downloaded"
            continue
        fi
        got=$(sha256sum "$work/pkg" | awk '{ print $1 }')
        if [[ $got == "$sha" && $(stat -c %s "$work/pkg") == "$size" ]]; then
            ok "$channel: $f is the database's (SHA-256 and size)"
        else
            bad "$channel: $f is not the file the database names (SHA-256 $got, want $sha)"
        fi
        if get "$url/$f.sig" "$work/pkg.sig" && signed_by_key "$work/pkg.sig" "$work/pkg"; then
            ok "$channel: $f is signed by $SIGNER"
        else
            bad "$channel: $f has no good signature by $KEY_FPR"
        fi
        # What the package itself says, for the checks below.
        pkginfo "$work/pkg" >"$work/$name.PKGINFO" 2>/dev/null || : >"$work/$name.PKGINFO"
        pkgfiles "$work/pkg" >"$work/$name.files" 2>/dev/null || : >"$work/$name.files"
    done <<<"$entries"

    local p want lic
    if ((nonfree)); then
        for name in "${!ver[@]}"; do
            [[ " ${NONFREE[*]} " == *" $name "* ]] || bad "$channel: $name is not one of NONFREE_PACKAGES ($NONFREE_PACKAGES)"
        done
        for p in "${NONFREE[@]}"; do
            want=$(recipe_version "$p")
            if [[ -z ${ver[$p]:-} ]]; then
                bad "$channel: $p is not published (its recipe builds $want)"
                continue
            fi
            same_version "$channel" "$p" "${ver[$p]}" "$want"
            lic=$(db_field "$work/$db.db" "$p-${ver[$p]}" LICENSE)
            if grep -q '^LicenseRef-' <<<"$lic"; then
                ok "$channel: $p is $lic"
            else
                bad "$channel: $p's license is not LicenseRef-*: ${lic:-none}"
            fi
        done
        local linux mod=nvidia-580xx deps rel mods
        linux=$(snapshot_linux) || linux=''
        if [[ -z $linux ]]; then
            bad "$channel: cannot tell the snapshot's linux ($ARCHIVE/$SNAPSHOT/core/os/x86_64/core.db)"
        elif [[ -n ${ver[$mod]:-} ]]; then
            deps=$(db_field "$work/$db.db" "$mod-${ver[$mod]}" DEPENDS)
            if [[ $(grep '^linux[<>=]' <<<"$deps" || true) == "linux=$linux" ]]; then
                ok "$channel: $mod depends on exactly the snapshot's linux=$linux"
            else
                bad "$channel: $mod depends on $(grep '^linux' <<<"$deps" | tr '\n' ' ')but the snapshot's linux is $linux: no install or update can take it"
            fi
            if [[ -n ${ver[$mod-utils]:-} ]]; then
                if grep -qx "$mod-utils=${ver[$mod-utils]%-*}" <<<"$deps"; then
                    ok "$channel: $mod depends on the published $mod-utils=${ver[$mod-utils]%-*}"
                else
                    bad "$channel: $mod does not depend on the published $mod-utils=${ver[$mod-utils]%-*}"
                fi
            fi
            rel=$(kernel_release "$linux")
            mods=$(grep -E '\.ko(\.[a-z]+)?$' "$work/$mod.files" || true)
            if [[ -z $mods ]]; then
                bad "$channel: $mod carries no kernel module"
            elif grep -qv "^usr/lib/modules/$rel/" <<<"$mods"; then
                bad "$channel: $mod has modules outside /usr/lib/modules/$rel/: $(grep -v "^usr/lib/modules/$rel/" <<<"$mods" | head -n2 | tr '\n' ' ')"
            else
                ok "$channel: $mod's $(grep -c . <<<"$mods") modules are for $rel"
            fi
        fi
        # What makepkg made, as namcap would look at it: each package with
        # its license file and nothing under /usr/local; the user space with
        # what the table's 580 row relies on (nouveau blacklisted, the EGL,
        # GBM and Vulkan entry points, and every service the row enables).
        local svc
        for p in "${NONFREE[@]}"; do
            [[ -n ${ver[$p]:-} ]] || continue
            if grep -qx "usr/share/licenses/$p/LICENSE" "$work/$p.files"; then
                ok "$channel: $p carries its license (usr/share/licenses/$p/LICENSE)"
            else
                bad "$channel: $p carries no usr/share/licenses/$p/LICENSE"
            fi
            if grep -q '^usr/local/' "$work/$p.files"; then
                bad "$channel: $p puts files under /usr/local"
            fi
        done
        if [[ -n ${ver[$mod-utils]:-} ]]; then
            for f in usr/share/glvnd/egl_vendor.d/10_nvidia.json usr/lib/gbm/nvidia-drm_gbm.so usr/share/vulkan/icd.d/nvidia_icd.json; do
                grep -qx "$f" "$work/$mod-utils.files" || bad "$channel: $mod-utils lacks $f"
            done
            svc=$(awk '/^\[\[row\]\]/ { on = 0 } /^id = "nvidia-maxwell-pascal-volta"/ { on = 1 }
                on && /^services = \[/ { s = $0; sub(/^services = \[/, "", s); sub(/\].*/, "", s); gsub(/[",]/, " ", s); print s }' "$TABLE")
            [[ -n ${svc// /} ]] || bad "the table's 580 row names no service (nvidia-maxwell-pascal-volta)"
            for f in $svc; do
                grep -qx "usr/lib/systemd/system/$f" "$work/$mod-utils.files" ||
                    bad "$channel: $mod-utils lacks $f, which the table's 580 row enables"
            done
            if grep -qx 'usr/lib/modprobe.d/nvidia-580xx-utils.conf' "$work/$mod-utils.files"; then
                ok "$channel: $mod-utils has its EGL, GBM and Vulkan files, its modprobe file and the row's services ($(xargs <<<"$svc"))"
            else
                bad "$channel: $mod-utils has no usr/lib/modprobe.d/nvidia-580xx-utils.conf (nouveau would bind first)"
            fi
        fi
    else
        for name in "${!ver[@]}"; do
            [[ " ${NONFREE[*]} " != *" $name "* ]] || bad "$channel: $name is NONFREE_PACKAGES', never [$REPO_NAME]'s (ADR 0043)"
            lic=$(sed -n 's/^license = //p' "$work/$name.PKGINFO")
            ! grep -q '^LicenseRef-' <<<"$lic" || bad "$channel: $name has a LicenseRef-* license; it is not free software"
        done
        # Each recipe of a fixed version (simurvan's counts commits).
        if [[ $channel == testing ]]; then
            for p in simurvan-keyring simurvan-snapshot quickshell hyprland \
                linux-t2 linux-t2-headers linux-surface linux-surface-headers; do
                want=$(recipe_version "${p%-headers}")
                if [[ -z ${ver[$p]:-} ]]; then
                    bad "$channel: $p is not published (its recipe builds $want)"
                else
                    same_version "$channel" "$p" "${ver[$p]}" "$want"
                fi
            done
        fi
        if [[ -z ${ver[simurvan]:-} ]]; then
            bad "$channel: simurvan is not published"
        else
            local commit=${ver[simurvan]##*.g}
            commit=${commit%%-*}
            if ! git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1 || git -C "$ROOT" rev-parse --is-shallow-repository 2>/dev/null | grep -qx true; then
                ok "$channel: simurvan ${ver[simurvan]} (no full history here to place its commit)"
            elif [[ $commit =~ ^[0-9a-f]{7,}$ ]] && git -C "$ROOT" merge-base --is-ancestor "$commit" HEAD 2>/dev/null; then
                ok "$channel: simurvan ${ver[simurvan]}, built from $commit of this history"
            else
                bad "$channel: simurvan ${ver[simurvan]} names no commit of this history (${commit})"
            fi
        fi
    fi
}

# ----------------------------------------------------------------- table
# Each x86_64 row of the table that installs anything: ID<TAB>PACKAGES<TAB>NONFREE
table_rows() {
    python3 - "$TABLE" <<'PY'
import sys, tomllib
t = tomllib.load(open(sys.argv[1], "rb"))
for r in t.get("row", []):
    whens = r.get("when", [])
    if whens and not any("x86_64" in w.get("arch", ["x86_64"]) for w in whens):
        continue
    pk, nf = r.get("packages", []), r.get("nonfree", [])
    if pk or nf:
        print(f'{r["id"]}\t{" ".join(pk)}\t{" ".join(nf)}')
PY
}
table() {
    local channel=$1
    command -v pacman >/dev/null || die "table needs pacman (Arch, on the snapshot: packaging/use-snapshot.sh)"
    local linux rel rows id pk nf conf db=$work/db
    linux=$(snapshot_linux) || linux=''
    [[ -n $linux ]] || die "cannot tell the snapshot's linux"
    rel=$(kernel_release "$linux")
    printf '== the hardware table on snapshot %s (linux %s), [%s] of %s\n' "$SNAPSHOT" "$linux" "$NONFREE_NAME" "$channel"
    rows=$(table_rows) || die "cannot read $TABLE"
    [[ -n $rows ]] || die "the table gives no x86_64 row anything to install"
    # The key [simurvan-nonfree] is signed with, in this machine's pacman
    # keyring (as the installer does from the medium's simurvan-keyring).
    # A fresh Arch container has no keyring of its own yet: make one (its
    # master key is what signs the local trust), and show why when it fails.
    local pk_log=$work/pacman-key.log
    # (A container's keyring dir can hold a trustdb.gpg and still no secret
    # key: lsign-key then fails with "no secret key available to sign with".)
    gpg --homedir "${AUDIT_GPGDIR:-/etc/pacman.d/gnupg}" --list-secret-keys --with-colons 2>/dev/null | grep -q '^sec:' \
        || pacman-key --init >"$pk_log" 2>&1 \
        || { cat "$pk_log" >&2; die "pacman-key cannot make this machine's keyring"; }
    pacman-key --add "$KEYRING" >"$pk_log" 2>&1 || { cat "$pk_log" >&2; die "pacman-key cannot add $KEYRING"; }
    local k
    for k in $KEY_FPRS; do
        pacman-key --lsign-key "$k" >"$pk_log" 2>&1 || { cat "$pk_log" >&2; die "pacman-key cannot trust $k"; }
    done
    # This machine's pacman.conf (the snapshot) and the installer's own
    # section for [simurvan-nonfree], with a database of its own.
    conf=$work/pacman.conf
    {
        cat "${AUDIT_PACMAN_CONF:-/etc/pacman.conf}"
        printf '\n'
        bash "$HERE/pacman-repo.sh" --channel "$channel" --print-nonfree
    } >"$conf" || die "cannot write the audit's pacman.conf"
    if [[ -n ${AUDIT_REPO_URL:-} ]]; then
        sed -i "s|^Server = $REPO_URL/|Server = $AUDIT_REPO_URL/|" "$conf"
    fi
    install -d -- "$db" "$work/pkgs"
    pacman --config "$conf" --dbpath "$db" --disable-sandbox -Sy >"$work/sy.log" 2>&1 ||
        die "pacman -Sy with [$NONFREE_NAME]: $(tail -n3 "$work/sy.log" | tr '\n' ' ')"
    local list n v f deps
    while IFS=$'\t' read -r id pk nf; do
        # shellcheck disable=SC2086  # word lists
        if ! list=$(pacman --config "$conf" --dbpath "$db" --disable-sandbox -Sp --print-format '%n %v %f' -- $pk $nf 2>"$work/err"); then
            bad "row $id: pacman cannot resolve $(xargs <<<"$pk $nf"): $(tr '\n' ' ' <"$work/err")"
            continue
        fi
        ok "row $id: $(xargs <<<"$pk $nf") resolve, $(grep -c . <<<"$list") packages with their dependencies"
        for n in $nf; do
            # -Si names the repository of the package alone; -Sp would list
            # its dependencies too (their repositories before its own).
            if [[ $(pacman --config "$conf" --dbpath "$db" --disable-sandbox -Si -- "$n" 2>/dev/null | awk -F' *: *' '/^Repository/ { print $2; exit }') == "$NONFREE_NAME" ]]; then
                ok "row $id: $n comes from [$NONFREE_NAME]"
            else
                bad "row $id: $n does not come from [$NONFREE_NAME]"
            fi
        done
        # Kernel modules for the snapshot's linux: every package of the
        # row that depends on linux.
        for n in $pk $nf; do
            deps=$(pacman --config "$conf" --dbpath "$db" --disable-sandbox -Si -- "$n" 2>/dev/null | awk -F' *: *' '/^Depends On/ { print $2 }')
            grep -qE '(^| )linux([<>=]|$| )' <<<"$deps" || continue
            read -r _ v f < <(grep "^$n " <<<"$list") || true
            # -dd: only this package is wanted. Without it -Sw fetches the whole
            # dependency closure (the row alone resolves to ~165 packages), and
            # on a hosted runner that commit failed with "unexpected error"
            # (the disk, twice in a row on d7a0c8d).
            if ! pacman --config "$conf" --dbpath "$db" --disable-sandbox --cachedir "$work/pkgs" -Sw -dd --noconfirm -- "$n" >"$work/sw.log" 2>&1; then
                bad "row $id: cannot download $n: $(tail -n5 "$work/sw.log" | tr '\n' ' ') [free: $(df -h --output=avail "$work/pkgs" 2>/dev/null | tail -n1 | xargs)]"
                continue
            fi
            f=$(find "$work/pkgs" -name "$n-$v-*.pkg.tar.*" ! -name '*.sig' -print -quit)
            mods=$(pkgfiles "$f" | grep -E '\.ko(\.[a-z]+)?$' || true)
            if [[ -z $mods ]]; then
                bad "row $id: $n depends on linux but carries no module"
            elif grep -qv "^usr/lib/modules/$rel/" <<<"$mods"; then
                bad "row $id: $n $v has modules for another kernel than $rel: $(grep -v "^usr/lib/modules/$rel/" <<<"$mods" | head -n1)"
            else
                ok "row $id: $n $v carries its modules for $rel"
            fi
            rm -f -- "$work"/pkgs/*
        done
    done <<<"$rows"
}

cmd=${1:-}
shift || true
case $cmd in
channel) channel "${1:?CHANNEL}" ;;
table) table "${1:?CHANNEL}" ;;
*) die "usage: repo-audit.sh channel CHANNEL | table CHANNEL" ;;
esac
if ((FAILS)); then
    printf 'repo-audit: %d finding(s) failed\n' "$FAILS" >&2
    exit 1
fi
printf 'repo-audit: every check passed\n'
