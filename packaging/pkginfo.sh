# shellcheck shell=bash
# Shared by check-packages.sh and make-repo.sh. The caller supplies die().
read_pkginfo() {
    local p=$1 b=${1##*/} members info odd
    # Like repo-add, extract the first match. Reject additional matches so
    # every reader sees the same metadata, regardless of its tar options.
    members=$(bsdtar -tf "$p" .PKGINFO 2>/dev/null) || die "$b: cannot list .PKGINFO"
    [[ -n $members && $members != *$'\n'* ]] || die "$b: expected exactly one .PKGINFO"
    info=$(bsdtar -xOqf "$p" .PKGINFO 2>/dev/null) || die "$b: no .PKGINFO"
    [[ -n $info ]] || die "$b: empty .PKGINFO"

    # repo-add splits on spaces and '=' and declares variables from the
    # resulting keys. Require makepkg's syntax and only the keys emitted by
    # makepkg's write_pkginfo (including PKGINFO v2's xdata).
    if odd=$(LC_ALL=C grep -nvE '^(#.*|[a-z0-9_]+ = .*)?$' <<<"$info"); then
        die "$b: its .PKGINFO has a line repo-add would read otherwise: ${odd%%$'\n'*}"
    fi
    local keys='pkgname|pkgbase|pkgver|pkgdesc|url|builddate|packager|size|arch|license|replaces|group|conflict|provides|backup|depend|optdepend|makedepend|checkdepend|xdata'
    if odd=$(LC_ALL=C grep -nvE "^(#.*|($keys) = .*)?$" <<<"$info"); then
        die "$b: its .PKGINFO has an unsupported field: ${odd%% = *}"
    fi
    printf '%s\n' "$info"
}
