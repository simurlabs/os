#!/usr/bin/env bash
# simurvan:lane arch
# simurvan:exclusive
# shellcheck disable=SC2016  # literal $ in the stand-ins and the inner bash -c lines
# Build the simurvan package with makepkg, install it, and check it. Runs as
# root on Arch Linux (CI: the archlinux container). Changes the machine:
# never run it on yours.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    local log
    log=$(mktemp)
    if "$@" >"$log" 2>&1; then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"
        tail -n 15 "$log" | sed 's/^/    | /'
    fi
    rm -f "$log"
}

# The build's work copy is on disk, never in /tmp: arch-chroot mounts a
# tmpfs there that simurvan's builds outgrew (build-packages.sh).
check "the work copy is not under /tmp" bash -c "grep -qx 'work=\$(mktemp -d -p /var/tmp simurvan-build.XXXXXX)' '$ROOT/packaging/build-packages.sh' && ! grep -qE '^work=\\\$\(mktemp -d\)' '$ROOT/packaging/build-packages.sh'"

# SH-17: simurvan's version is r<commits behind HEAD>.g<HEAD>, and the
# count orders the versions. Without the whole history there is no count:
# pkgver() fails instead of guessing r0 (which sorts below every published
# version, so the package never upgrades). The PKGBUILD's own pkgver() on
# a small history: whole, shallow (a depth-1 checkout), and no git at all.
sh17=$(mktemp -d) || { echo "FAIL temp dir"; exit 1; }
sh17_pkgver() { # sh17_pkgver CHECKOUT: the PKGBUILD's pkgver() run there, as makepkg does
    mkdir -p "$1/packaging/simurvan" && cp -- "$ROOT/packaging/simurvan/PKGBUILD" "$1/packaging/simurvan/"
    env -u SIMURVAN_REVISION GIT_CEILING_DIRECTORIES="$sh17" bash -c 'startdir=$1/packaging/simurvan; source "$startdir/PKGBUILD"; pkgver' _ "$1" 2>"$sh17/err"
}
git init -q -b main "$sh17/whole"
printf '[package]\nversion = "0.0.1"\n' >"$sh17/whole/Cargo.toml"
for i in 1 2 3; do
    echo "$i" >"$sh17/whole/n"
    git -C "$sh17/whole" add -A && git -C "$sh17/whole" -c user.name=t -c user.email=t@t commit -qm "$i"
done
h=$(git -C "$sh17/whole" rev-parse --short=8 HEAD)
git clone -q --depth 1 "file://$sh17/whole" "$sh17/shallow"
mkdir "$sh17/nogit" && cp -- "$sh17/whole/Cargo.toml" "$sh17/nogit/"
sh17_fails() { # sh17_fails CHECKOUT WORDS: pkgver() fails there, prints no version, and says WORDS
    local v
    ! v=$(sh17_pkgver "$1") && [[ -z $v ]] && grep -q -- "$2" "$sh17/err"
}
check "SH-17: pkgver counts the whole history" test "$(sh17_pkgver "$sh17/whole")" = "0.0.1.r3.g$h"
check "SH-17: a shallow checkout fails, no version guessed" sh17_fails "$sh17/shallow" shallow
check "SH-17: a tree without git fails, no version guessed" sh17_fails "$sh17/nogit" 'not a git checkout'
# A pre-release (v0.1.0-alpha.1): makepkg refuses a '-' in pkgver, so
# pkgver() writes the Cargo version X.Y.Z-<word>.<n> as X.Y.Z<word><n>,
# and any other shape fails the build instead of being guessed.
printf '[package]\nversion = "0.1.0-alpha.1"\n' >"$sh17/whole/Cargo.toml"
check "a pre-release's pkgver has no '-'" bash -c '[[ $1 == "0.1.0alpha1.r3.g$2" && $1 != *-* ]]' _ "$(sh17_pkgver "$sh17/whole")" "$h"
printf '[package]\nversion = "0.1.0-alpha"\n' >"$sh17/whole/Cargo.toml"
check "a pre-release with no number (0.1.0-alpha) is refused" sh17_fails "$sh17/whole" 'not a version this package maps'
rm -rf -- "$sh17"
# The PKGBUILD's static pkgver is the root Cargo.toml's version, mapped.
check "the static pkgver is the Cargo version's" bash -c 'source "$1/packaging/simurvan/PKGBUILD"; v=$(sed -nE "s/^version = \"([^\"]+)\"/\1/p" "$1/Cargo.toml" | head -n1); m=$(_pkgver_of "$v") && [[ -n $pkgver && $pkgver == "$m" ]]' _ "$ROOT"
# pacman sorts the mapped versions as their releases go: the 0.0.1 builds
# published before, then each pre-release, then the release itself.
vercmp_order() { # vercmp_order V1 V2...: each version sorts below the next
    while (($# > 1)); do
        [[ $(vercmp "$1" "$2") == -1 ]] || { echo "vercmp: $1 does not sort below $2"; return 1; }
        shift
    done
}
if command -v vercmp >/dev/null; then
    check "pacman sorts 0.0.1.r79.g89650ddc < 0.1.0alpha1 < 0.1.0alpha2 < 0.1.0" vercmp_order 0.0.1.r79.g89650ddc 0.1.0alpha1 0.1.0alpha2 0.1.0
    check "and so with the revision pkgver() adds" vercmp_order 0.0.1.r79.g89650ddc 0.1.0alpha1.r80.g00000000 0.1.0alpha2.r81.g00000000 0.1.0.r82.g00000000
else
    echo "    (no vercmp: the version order is not checked)"
fi

# SH-M5: installer/install.sh runs build-packages.sh on the person's own
# machine. It must leave git's ownership check (CVE-2022-24765) as it was
# for everyone else, and no `builder` account behind. Stand-ins for the
# account tools, runuser (makepkg) and git; as root here, or under
# fakeroot, or skipped. The real build below then checks the machine.
bp_run() { # bp_run [VAR=value...]: build-packages.sh --only simurvan-keyring with the stand-ins
    local s=$bpw/bin
    rm -f -- "$bpw"/*.log
    env PATH="$s:$PATH" BPW="$bpw" "$@" ${bp_wrap[@]+"${bp_wrap[@]}"} bash "$ROOT/packaging/build-packages.sh" "$bpw/out" --only simurvan-keyring >"$bpw/run.out" 2>&1
}
bp_wrap=()
if ((EUID != 0)) && command -v fakeroot >/dev/null; then bp_wrap=(fakeroot); fi
if ((EUID == 0)) || ((${#bp_wrap[@]})); then
    bpw=$(mktemp -d) || { echo "FAIL temp dir"; exit 1; }
    mkdir -p "$bpw/bin"
    # useradd: fails as for a name taken when USERADD_FAIL=1.
    printf '#!/bin/sh\necho "useradd $*" >>"$BPW/calls.log"\n[ "${USERADD_FAIL:-0}" != 1 ] || exit 9\n' >"$bpw/bin/useradd"
    for t in userdel chown; do
        printf '#!/bin/sh\necho "%s $*" >>"$BPW/calls.log"\n' "$t" >"$bpw/bin/$t"
    done
    # git: logged; `git config` changes nothing, anything else is the real git.
    printf '#!/bin/sh\necho "git $*" >>"$BPW/calls.log"\n[ "$1" = config ] && exit 0\nexec %s "$@"\n' "$(command -v git)" >"$bpw/bin/git"
    # id builder: the account exists only when BUILDER_EXISTS=1.
    printf '#!/bin/sh\necho "id $*" >>"$BPW/calls.log"\n[ "${BUILDER_EXISTS:-0}" = 1 ]\n' >"$bpw/bin/id"
    printf '#!/bin/sh\nexit 0\n' >"$bpw/bin/makepkg"
    # Stand in for makepkg; run the export commands on the fixture files.
    cat >"$bpw/bin/runuser" <<'S'
#!/usr/bin/env bash
if [[ $4 != env ]]; then shift 3; exec "$@"; fi
printf '%s\n' "$@" >>"$BPW/runuser.log"
[[ ${MAKEPKG_FAIL:-0} == 1 ]] && exit 4
work=${*: -2:1} pkg=${*: -1}
mkdir -p "$work/out"
file=$work/out/$pkg-1-1-any.pkg.tar.zst
case ${ARTIFACT:-regular} in
    regular) printf 'package fixture\n' >"$file" ;;
    link) printf 'source fixture\n' >"$work/source"; ln -s ../source "$file" ;;
    fifo) mkfifo "$file" ;;
    extra) touch "$file" "$work/out/extra-1-1-any.pkg.tar.zst" ;;
    missing) ;;
    duplicate) touch "$file" "$work/out/$pkg-2-1-any.pkg.tar.zst" ;;
    stray-sig) touch "$file" "$work/out/$pkg-2-1-any.pkg.tar.zst.sig" ;;
    signed) printf 'package fixture\n' >"$file"; printf 'sig fixture\n' >"$file.sig" ;;
esac
echo "$work" >"$BPW/work"
# SNAP=1: what the build's work copy held for makepkg.
[[ ${SNAP:-0} == 1 ]] && cp -a -- "$work/src" "$BPW/src"
exit 0
S
    chmod +x "$bpw/bin"/*
    check "SH-M5: build-packages.sh builds with the stand-ins" bp_run
    check "package export preserves regular artifact bytes" grep -qx 'package fixture' "$bpw/out/simurvan-keyring-1-1-any.pkg.tar.zst"
    check "SH-M5: it never changes git's system configuration" bash -c "! grep -q '^git config --system' '$bpw/calls.log'"
    check "SH-M5: makepkg alone gets safe.directory, in its own environment" bash -c "grep -qxF GIT_CONFIG_COUNT=1 '$bpw/runuser.log' && grep -qxF GIT_CONFIG_KEY_0=safe.directory '$bpw/runuser.log' && grep -qxF 'GIT_CONFIG_VALUE_0=*' '$bpw/runuser.log'"
    check "SH-M5: the account it made is removed again" bash -c "u=\$(sed -n 's/^useradd .* //p' '$bpw/calls.log' | tail -n1); [[ -n \$u ]] && grep -qx \"userdel \$u\" '$bpw/calls.log'"
    check "SH-M5: ... after the build, never before" bash -c "[[ \$(grep -n 'userdel' '$bpw/calls.log' | cut -d: -f1) -gt \$(grep -n 'chown' '$bpw/calls.log' | cut -d: -f1) ]]"
    check "SH-M5: and its work copy" bash -c "w=\$(cat '$bpw/work'); [[ -n \$w && ! -e \$w ]]"
    check "SH-M5: a builder account that was there stays" bp_run BUILDER_EXISTS=1
    check "SH-M5: ... (not made, not removed)" bash -c "! grep -qE '^(useradd|userdel) (.* )?builder\$' '$bpw/calls.log'"
    # SH-22: ... and makepkg never runs as it: an account the machine had
    # (a build box's own builder, its processes maybe running) could write
    # into the work copy while the packages install.sh installs as root
    # are built. Each build makes a system account of its own, by a name
    # of its own, and refuses one that is there already.
    check "SH-22: ... nor builds as it" bash -c "! grep -qx builder '$bpw/runuser.log' && ! grep -q 'builder:' '$bpw/calls.log'"
    check "SH-22: the build makes an account of its own" bash -c "grep -qE '^useradd --system --no-create-home --home-dir /var/tmp/simurvan-build\.[A-Za-z0-9]+ --shell /usr/bin/nologin simurvan-build-[0-9]+\$' '$bpw/calls.log'"
    check "SH-22: ... builds as it, removes it after" bash -c "u=\$(sed -n 's/^useradd .* //p' '$bpw/calls.log' | tail -n1); grep -qx \"\$u\" '$bpw/runuser.log' && grep -qx \"userdel \$u\" '$bpw/calls.log'"
    bp_fails() { ! bp_run "$@"; }
    check "SH-22: an account by that name already there is refused" bp_fails USERADD_FAIL=1
    check "SH-22: ... nothing built as it, and it is not removed" bash -c "[[ ! -s '$bpw/runuser.log' ]] && ! grep -q '^userdel' '$bpw/calls.log'"
    # ADR 0068: makepkg ran make one job at a time. Arch's makepkg.conf
    # leaves MAKEFLAGS commented out, so linux-t2's `make all` used one of
    # the runner's 4 cores and Hardware kernels cancelled it at its
    # 345-minute limit, still compiling. makepkg gets -j<cores> unless the
    # caller set MAKEFLAGS, which it then gets as it was.
    mf_build() { # mf_build WANT [VAR=value...]: built, and makepkg's environment set MAKEFLAGS=WANT
        local want=$1
        shift
        (unset MAKEFLAGS; bp_run "$@") && grep -qxF "MAKEFLAGS=$want" "$bpw/runuser.log"
    }
    check "ADR 0068: makepkg runs make with a job per core" mf_build "-j$(nproc)"
    check "ADR 0068: ... and a caller's MAKEFLAGS as it was" mf_build '-j3 -l2' MAKEFLAGS='-j3 -l2'
    check "SH-M5: a failed build ends non-zero" bash -c "! env PATH='$bpw/bin:$PATH' BPW='$bpw' MAKEPKG_FAIL=1 ${bp_wrap[*]} bash '$ROOT/packaging/build-packages.sh' '$bpw/out' --only simurvan-keyring"
    check "SH-M5: ... and removes the account it made too" bash -c "u=\$(sed -n 's/^useradd .* //p' '$bpw/calls.log' | tail -n1); [[ -n \$u ]] && grep -qx \"userdel \$u\" '$bpw/calls.log'"

    # SH-12: the work copy is the checkout's files as git sees them (tracked,
    # as edited, and new ones not ignored), never its .git, target/ or
    # out/ (an 18 GB history, a cargo build, the last ISO, copied to
    # /var/tmp by install.sh on the person's machine). simurvan's version
    # comes from the checkout itself (SH-17). A checkout of its own:
    fx=$bpw/fx
    mkdir -p "$fx/packaging/simurvan"
    cp -- "$ROOT/packaging/build-packages.sh" "$fx/packaging/"
    # ADR 0359: and every helper it runs from its checkout, read from the
    # script itself, as a real checkout has them: simurvan's build fetches
    # qt6-shadertools through packaging/pacman-fetch.sh (ADR 0355), which
    # this copy once lacked, so SH-12 failed on every pull request after.
    fx_helpers=$(grep -oE '"\$ROOT/packaging/[A-Za-z0-9_.-]+\.sh"' "$ROOT/packaging/build-packages.sh" | tr -d '"' | sed 's|^\$ROOT/packaging/||' | sort -u)
    check "SH-12: build-packages.sh's helpers are read from it (${fx_helpers//$'\n'/ })" test -n "$fx_helpers"
    for h in $fx_helpers; do cp -- "$ROOT/packaging/$h" "$fx/packaging/"; done
    cp -- "$ROOT/packaging/simurvan/PKGBUILD" "$fx/packaging/simurvan/"
    cp -- "$ROOT/.gitignore" "$fx/"
    echo one >"$fx/kept" && echo gone >"$fx/deleted"
    git init -q -b main "$fx" && git -C "$fx" add -A && git -C "$fx" -c user.name=t -c user.email=t@t commit -qm 1
    echo two >"$fx/kept" && git -C "$fx" -c user.name=t -c user.email=t@t commit -qam 2
    echo edited >"$fx/kept" && rm "$fx/deleted" && echo new >"$fx/untracked"
    mkdir -p "$fx/target/release" "$fx/out" && echo build >"$fx/target/release/simurvan" && echo iso >"$fx/out/simurvan.iso"
    fxh=$(git -C "$fx" rev-parse --short=8 HEAD)
    fx_run() { # fx_run CHECKOUT: its build-packages.sh --only simurvan with the stand-ins, the copy kept
        rm -rf -- "$bpw"/*.log "$bpw/src"
        env PATH="$bpw/bin:$PATH" BPW="$bpw" SNAP=1 ${bp_wrap[@]+"${bp_wrap[@]}"} bash "$1/packaging/build-packages.sh" "$bpw/out" --only simurvan >"$bpw/run.out" 2>&1
    }
    check "SH-12: build-packages.sh builds from a checkout" fx_run "$fx"
    check "SH-12: the copy has no .git" test ! -e "$bpw/src/.git"
    check "SH-12: ... no target/ (ignored)" test ! -e "$bpw/src/target"
    check "SH-12: ... no out/ (ignored)" test ! -e "$bpw/src/out"
    check "SH-12: ... the tracked files as edited" grep -qx edited "$bpw/src/kept"
    check "SH-12: ... a new file not ignored" grep -qx new "$bpw/src/untracked"
    check "SH-12: ... not a file deleted in the checkout" test ! -e "$bpw/src/deleted"
    check "SH-12: ... and the recipes" test -f "$bpw/src/packaging/simurvan/PKGBUILD"
    check "SH-12: makepkg gets the checkout's revision" grep -qxF "SIMURVAN_REVISION=r2.g$fxh" "$bpw/runuser.log"
    git clone -q --depth 1 "file://$fx" "$bpw/fxs"
    rm -f -- "$bpw/runuser.log"
    check "SH-17: a shallow checkout builds no simurvan" bash -c "! env PATH='$bpw/bin:$PATH' BPW='$bpw' ${bp_wrap[*]} bash '$bpw/fxs/packaging/build-packages.sh' '$bpw/out' --only simurvan"
    check "SH-17: ... before makepkg" test ! -e "$bpw/runuser.log"

    # ADR 0019: the build dependencies of a package built from someone
    # else's source (greetd here; the hardware kernels, Quickshell,
    # Hyprland, Plymouth, NVIDIA's and Broadcom's the same way) are
    # downloaded through pacman-fetch before they are installed. A stand-in
    # pacman plays the live mirror of 2026-12-12 (PR #211's linux-t2 and
    # linux-surface builds): it has the snapshot's package but answers 404
    # for its .sig, so every download through a configuration with a
    # CacheServer fails, as a plain `pacman -S` did there; only a download
    # from the archive alone (pacman-fetch's second pass) gets the files,
    # and the install then reads them from the cache.
    cat >"$bpw/pacman.conf" <<'C'
[options]
SigLevel = Required DatabaseOptional
[extra]
CacheServer = https://fastly.mirror.pkgbuild.com/$repo/os/$arch
Server = https://archive.archlinux.org/repos/2026/11/29/$repo/os/$arch
C
    cat >"$bpw/bin/pacman" <<'S'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$BPW/pacman.log"
conf=/etc/pacman.conf download=0
while (($#)); do
    case $1 in
        --config) conf=$2; shift ;;
        -Sw) download=1 ;;
    esac
    shift
done
sig404() {
    echo "error: failed retrieving file 'llvm-23.1.5-1-x86_64.pkg.tar.zst.sig' from fastly.mirror.pkgbuild.com : The requested URL returned error: 404" >&2
    echo "error: failed to commit transaction (failed to retrieve some files)" >&2
    exit 1
}
if ((download)); then
    grep -q '^CacheServer' "$conf" && sig404
    : >"$BPW/fetched"
    exit 0
fi
# The transaction itself: from the cache when the files are there.
[[ -e $BPW/fetched ]] || sig404
echo installed >"$BPW/installed"
S
    chmod +x "$bpw/bin/pacman"
    deps_run() { # deps_run: build-packages.sh --only greetd with the stand-ins and the mirror above
        rm -f -- "$bpw"/*.log "$bpw/fetched" "$bpw/installed"
        env PATH="$bpw/bin:$PATH" BPW="$bpw" PACMAN_CONF="$bpw/pacman.conf" ${bp_wrap[@]+"${bp_wrap[@]}"} bash "$ROOT/packaging/build-packages.sh" "$bpw/out" --only greetd >"$bpw/run.out" 2>&1 ||
            { cat -- "$bpw/run.out"; return 1; }
    }
    check "ADR 0019: build dependencies install when the live mirror lacks a .sig" deps_run
    check "ADR 0019: ... downloaded from the archive alone, then installed from the cache" \
        bash -c "grep -q 'pacman-fetch: downloaded (archive only' '$bpw/run.out' && [[ -e '$bpw/installed' ]]"
    check "ADR 0019: ... with the configuration they were downloaded with" \
        bash -c "[[ \$(grep -c -- '--config $bpw/pacman.conf ' '$bpw/pacman.log') == 2 && \$(wc -l <'$bpw/pacman.log') == 3 ]] && ! grep -v -- '--config ' '$bpw/pacman.log'"
    check "ADR 0019: ... and then greetd is built" grep -qx greetd "$bpw/runuser.log"
    rm -- "$bpw/out/"*.pkg.tar.zst
    export_rejects() {
        ! bp_run ARTIFACT="$1" && [[ -z $(ls -A -- "$bpw/out") ]] && grep -qF "$2" "$bpw/run.out"
    }
    check "package export rejects symlinks" export_rejects link 'cannot export simurvan-keyring'
    check "package export rejects FIFOs" export_rejects fifo 'not a regular file'
    check "package export rejects unexpected names without publishing any files" export_rejects extra 'unexpected package artifact'
    check "package export rejects a build with no archive" export_rejects missing 'no archive built for simurvan-keyring'
    check "package export rejects two archives of one package" export_rejects duplicate 'multiple archives for simurvan-keyring'
    check "package export rejects a signature without its archive" export_rejects stray-sig 'missing package for simurvan-keyring-2-1-any.pkg.tar.zst.sig'
    export_signed() {
        bp_run ARTIFACT=signed && grep -qx 'sig fixture' "$bpw/out/simurvan-keyring-1-1-any.pkg.tar.zst.sig" &&
            [[ $(ls -A -- "$bpw/out") == $'simurvan-keyring-1-1-any.pkg.tar.zst\nsimurvan-keyring-1-1-any.pkg.tar.zst.sig' ]]
    }
    check "package export publishes an archive with its signature, and nothing else" export_signed
    rm -rf -- "$bpw"
else
    echo "skip: build-packages.sh with stand-ins (needs root or fakeroot)"
fi
# git honours safe.directory from the command's own environment (the
# "command" scope, which git counts as protected configuration). Read with
# no global or system file, so an entry another file or the checkout left
# there cannot change what this sees.
check "SH-M5: git reads safe.directory from GIT_CONFIG_* as protected (command) configuration" \
    bash -c "[[ \$(GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0=/x git config --show-scope --get-all safe.directory) == \$'command\t/x' ]]"

((EUID == 0)) || { echo "run as root" >&2; exit 2; }
out=$(mktemp -d)
# The archlinux container image skips docs (NoExtract = usr/share/doc/*
# ...); a real system installs them, so the test does too.
sed -i -E 's/^[[:space:]]*NoExtract/#&/' /etc/pacman.conf
pacman -S --needed --noconfirm snapper btrfs-progs pacman-contrib fakeroot >/dev/null
# simurvan's version counts every commit (SH-17): a depth-1 checkout
# (CI's) gets its whole history first, and main's for the upgrade below.
(cd "$ROOT" && bash packaging/fetch-history.sh) || { echo "FAIL the checkout's history (packaging/fetch-history.sh)"; exit 1; }
git -C "$ROOT" fetch -q --no-tags origin '+refs/heads/main:refs/remotes/origin/main' 2>/dev/null || true
"$ROOT/packaging/build-packages.sh" "$out" || { echo "FAIL build"; exit 1; }
pkg=$(compgen -G "$out/simurvan-[0-9]*.pkg.tar.*" | head -n1)
snap=$(compgen -G "$out/simurvan-snapshot-*.pkg.tar.*" | head -n1)
check "a package was built" test -n "$pkg"
# installer/install.sh builds only the keyring (no Rust) to trust the repository.
konly=$(mktemp -d)
check "--only simurvan-keyring builds it" bash "$ROOT/packaging/build-packages.sh" "$konly" --only simurvan-keyring
check "and nothing else" bash -c "ls '$konly' | grep -v '\.sig\$' | grep -qvx 'simurvan-keyring-.*' && exit 1; compgen -G '$konly/simurvan-keyring-*.pkg.tar.*' >/dev/null"
# SH-M5: both builds left git's system configuration and the accounts as
# they were (the container has no builder account and no /etc/gitconfig).
check "SH-M5: the builds added no safe.directory to git's system configuration" bash -c '[[ -z $(git config --system --get-all safe.directory) ]]'
check "SH-M5: and left no builder account" bash -c '! id builder'
check "SH-22: nor an account of their own" bash -c '! getent passwd | grep -q "^simurvan-build-"'
# The snapshot package: the testing date from snapshot.conf, as its version
# and in its server list.
# shellcheck source=../packaging/snapshot.conf
source "$ROOT/packaging/snapshot.conf"
check "the snapshot package was built" test -n "$snap"
check "its version is the snapshot date" bash -c "[[ \$(basename '$snap') == simurvan-snapshot-${SNAPSHOT//\//.}-[0-9]*-any.pkg.tar.* ]]"
check "it installs (simurvan depends on it)" pacman -U --noconfirm "$snap"
check "its list names the archive for that day" grep -qxF "Server = $ARCHIVE_URL/$SNAPSHOT/\$repo/os/\$arch" /etc/pacman.d/simurvan-archive
check "the live mirrors serve package files only" bash -c "[[ \$(grep -c '^CacheServer = https://.*/\\\$repo/os/\\\$arch\$' /etc/pacman.d/simurvan-archive) == $(wc -w <<<"$PACKAGE_CACHES") ]] && ! grep -E '^Server' /etc/pacman.d/simurvan-archive | grep -v '/$SNAPSHOT/'"
check "and nothing else" bash -c "[[ \$(grep -c '^Server' /etc/pacman.d/simurvan-archive) == $((1 + $(wc -w <<<"$ARCHIVE_MIRRORS"))) ]]"
# aarch64 (ADR 0018): the copy's releases for the same date, the tags
# aarch64-snapshot.sh publishes, on the repository host and its mirrors.
# shellcheck source=../packaging/repo.conf
source "$ROOT/packaging/repo.conf"
for r in core extra; do
    check "its aarch64 $r list names the copy's release for that day" grep -qxF "Server = $REPO_URL/$(bash "$ROOT/packaging/aarch64-snapshot.sh" tag "$r")" "/etc/pacman.d/simurvan-aarch64-$r"
    check "and one server per host" bash -c "[[ \$(grep -c '^Server' /etc/pacman.d/simurvan-aarch64-$r) == $((1 + $(wc -w <<<"$REPO_MIRRORS"))) ]]"
done
check "the lock is for that day" grep -qxF "date=$SNAPSHOT" "$ROOT/packaging/aarch64.lock"
# ADR 0028: a system installed before Simurvan's one home (the package on
# main while that is the old layout: programs in /usr/lib/simurvan) is
# upgraded in place by the new package, and every old path still works.
# simurvan-themes (ADR 0403) is built from another repository and is not
# in this test's repository: pacman takes it as installed, so simurvan's
# own install is what is tested here.
THEMES=(--assume-installed simurvan-themes)
old=$(mktemp -d)
git config --global --add safe.directory '*' 2>/dev/null || true
# origin/main with its whole history (fetch-history.sh above): a depth-1
# fetch here would make the repository shallow again (SH-17).
if git -C "$ROOT" worktree add -q --detach "$old/os" origin/main 2>/dev/null; then
    bsdtar -xOf "$pkg" usr/bin/simurvan >"$old/simurvan" && chmod 755 "$old/simurvan"
    if bash "$old/os/packaging/build-packages.sh" "$old/out" --bin "$old/simurvan" --only simurvan >"$old/build.log" 2>&1; then
        oldpkg=$(compgen -G "$old/out/simurvan-[0-9]*.pkg.tar.*" | head -n1)
        # main's package depends on simurvan-themes too once ADR 0403 is
        # on main (CI on main after #490): taken as installed there as well.
        check "main's package installs first" pacman -U --noconfirm "${THEMES[@]}" "$oldpkg"
        if [[ -f /usr/lib/simurvan/greeter && ! -L /usr/lib/simurvan/greeter ]]; then
            echo "    (main still has the old layout: testing the upgrade from it)"
            upgraded_from_old=1
        fi
    else
        check "main's package builds" false
        tail -n 20 "$old/build.log"
    fi
    git -C "$ROOT" worktree remove --force "$old/os" 2>/dev/null || true
else
    echo "    (no origin/main to upgrade from: skipped)"
fi
check "it installs" pacman -U --noconfirm "${THEMES[@]}" "$pkg"
if [[ ${upgraded_from_old:-} == 1 ]]; then
    check "after the upgrade the old greeter path is a link into bin/" bash -c '[[ -L /usr/lib/simurvan/greeter && -x /usr/lib/simurvan/greeter ]]'
    check "and greetd's configuration moved with it" grep -qx 'ExecStart=/usr/bin/greetd --config /usr/share/simurvan/config/greetd.toml' /usr/lib/systemd/system/greetd.service.d/simurvan.conf
    check "nothing of the old layout is left behind" bash -c '! test -e /usr/share/simurvan/greetd.toml && ! test -e /usr/share/simurvan/hypr/greeter.lua'
fi
check "pacman owns /usr/bin/simurvan" bash -c 'pacman -Qqo /usr/bin/simurvan | grep -qx simurvan'
qkk=$(pacman -Qkk simurvan 2>&1)
check "every file is as packaged" pacman -Qkk simurvan || true
grep -q 'simurvan: [0-9]* total files, 0 altered files' <<<"$qkk" || printf '%s\n' "$qkk"
for f in /usr/lib/systemd/system/simurvan-update-recover.service \
    /usr/lib/systemd/system/simurvan-boot-check.service \
    /usr/share/libalpm/hooks/96-simurvan-limine.hook \
    /usr/lib/systemd/system/simurvan-firstboot.service \
    /usr/lib/systemd/system/simurvan-apps-online.service \
    /usr/lib/systemd/system/simurvan-hardware-later.service \
    /usr/lib/systemd/system/simurvan-hardware-later.timer \
    /usr/lib/systemd/system/simurvan-hardware-check.service \
    /usr/lib/systemd/system/simurvan-state-retry.service \
    /usr/lib/systemd/system/simurvan-appdata.service \
    /usr/lib/systemd/system/simurvan-power-auto.service \
    /usr/lib/udev/rules.d/90-simurvan-power-auto.rules \
    /usr/lib/udev/rules.d/70-simurvan-ddc.rules \
    /usr/lib/modules-load.d/simurvan-ddc.conf \
    /usr/share/libalpm/hooks/95-simurvan-boot-backup.hook \
    /usr/share/libalpm/hooks/00-simurvan-modules-save.hook \
    /usr/share/libalpm/hooks/00-simurvan-rollback-pending.hook \
    /usr/share/libalpm/hooks/94-simurvan-modules-restore.hook \
    /etc/snapper/filters/simurvan.txt \
    /etc/systemd/system/systemd-user-sessions.service \
    /usr/lib/systemd/system/ldconfig.service.d/simurvan.conf \
    /usr/share/simurvan/bin/greeter /usr/share/simurvan/bin/session /usr/share/simurvan/bin/pacman-fetch \
    /usr/share/simurvan/config/greetd.toml /usr/share/simurvan/config/repo.conf /usr/share/simurvan/config/hardware.toml \
    /usr/share/simurvan/packages/base.txt /usr/share/simurvan/baseline.conf \
    /usr/share/simurvan/greeter/hyprland.lua /usr/share/simurvan/hypr/layers.lua \
    /usr/share/simurvan/shell/greeter.qml /usr/share/simurvan/shell/components/Light.qml \
    /usr/share/simurvan/shell/bar/Bar.qml /usr/share/simurvan/shell/panels/Panel.qml \
    /usr/share/simurvan/shell/settings/bar.json /usr/share/simurvan/shell/services/Layers.qml \
    /usr/share/simurvan/shell/greeter/Conversation.js /usr/share/simurvan/shell/services/WifiArgs.js \
    /usr/lib/systemd/system/greetd.service.d/simurvan.conf \
    /usr/lib/systemd/system/plymouth-quit.service.d/simurvan-night.conf /usr/share/simurvan/bin/console-night \
    /usr/lib/systemd/system/plymouth-quit.service.d/simurvan-retain.conf \
    /usr/lib/systemd/system/plymouth-quit.service.d/simurvan-no-boot-screen.conf \
    /usr/lib/systemd/system/plymouth-quit-wait.service.d/simurvan-no-boot-screen.conf \
    /usr/lib/systemd/system/simurvan-machine.service \
    /usr/lib/systemd/system/simurvan-text-login.service /usr/lib/systemd/system/simurvan-login-watch.service \
    /usr/lib/systemd/system/simurvan-display-fallback.service \
    /usr/share/simurvan/bin/login-fallback \
    /usr/share/simurvan/bin/leave-frame /usr/share/simurvan/bin/login-prewarm \
    /usr/lib/systemd/system/simurvan-login-prewarm.service \
    /usr/share/simurvan/bin/splash-hold /usr/lib/systemd/system/simurvan-splash-hold.service \
    /usr/share/simurvan/bin/login-hold /usr/lib/systemd/system/simurvan-login-hold@.service /etc/pam.d/simurvan-login /etc/pam.d/polkit-1 \
    /usr/share/simurvan/shell/greeter/Handoff.js /usr/share/simurvan/shell/greeter/HandoffCover.qml \
    /usr/share/simurvan/shell/greeter/CoverScene.qml /usr/share/simurvan/shell/greeter/CoverFace.qml \
    /usr/share/simurvan/shell/greeter/CoverGrab.qml \
    /usr/share/simurvan/shell/bar/Wallpaper.qml \
    /usr/share/simurvan/bin/setup-user /usr/share/simurvan/bin/firstboot \
    /usr/share/simurvan/hypr/simurvan.lua /usr/share/simurvan/shell/shell.qml \
    /usr/share/simurvan/themes/night.json /usr/share/simurvan/themes/porcelain.json /usr/share/simurvan/themes/lapis.json \
    /usr/share/simurvan/themes/soar.json /usr/share/simurvan/themes/calm.json /usr/share/simurvan/themes/sunrise.json \
    /usr/share/simurvan/themes/lagoon.json /usr/share/simurvan/themes/valley.json /usr/share/simurvan/themes/dawn.json \
    /usr/share/simurvan/themes/sunset.json \
    /usr/share/simurvan/themes/soar/wallpapers/1-soar.jpg /usr/share/simurvan/themes/calm/wallpapers/1-calm.jpg \
    /usr/share/simurvan/themes/sunrise/wallpapers/1-sunrise.jpg /usr/share/simurvan/themes/lagoon/wallpapers/1-lagoon.jpg \
    /usr/share/simurvan/themes/valley/wallpapers/1-valley.jpg /usr/share/simurvan/themes/dawn/wallpapers/1-dawn.jpg \
    /usr/share/simurvan/themes/sunset/wallpapers/1-sunset.jpg \
    /usr/share/simurvan/themes/night/theme.toml /usr/share/simurvan/themes/sunset/theme.toml \
    /usr/share/simurvan/themes/porcelain/theme.toml /usr/share/simurvan/themes/valley/theme.toml \
    /usr/share/simurvan/skel/hypr/hyprland.lua /usr/share/simurvan/skel/simurvan/keys.lua \
    /usr/share/simurvan/boot/limine.png /usr/share/simurvan/boot/plymouth/simurvan.script \
    /usr/share/plymouth/themes/simurvan/simurvan.script \
    /usr/share/simurvan/fonts/simurvan-16.psf.gz /usr/share/kbd/consolefonts/simurvan-16.psf.gz \
    /usr/share/fonts/simurvan/simurvan-symbols.ttf /usr/share/simurvan/bin/lock-fingerprint; do
    check "ships $f" test -f "$f"
done
# ADR 0400: each built-in theme is one folder, every file in it 644; for
# one release the old picture paths are links into the folders.
for p in soar calm sunrise lagoon valley dawn sunset; do
    check "the old picture path $p.jpg links into its theme's folder" \
        test "$(readlink -f /usr/share/simurvan/wallpapers/$p.jpg)" = "/usr/share/simurvan/themes/$p/wallpapers/1-$p.jpg"
done
check "no file in a built-in theme's folder runs" \
    bash -c '! find /usr/share/simurvan/themes -mindepth 2 -type f -perm /111 | grep -q .'
check "no built-in theme keeps a colors.toml or theme.json" \
    bash -c '! find /usr/share/simurvan/themes -mindepth 2 -maxdepth 2 \( -name colors.toml -o -name theme.json \) | grep -q .'
for s in monitors env input look apps autostart rules keys; do
    check "the $s section is sealed" grep -q "  ./hypr/$s.lua\$" /usr/share/simurvan/MANIFEST.sha256
done
programs_sealed() {
    local p
    for p in greeter session text-session setup-user firstboot console-font pacman-fetch pacman-repo apps-online open-app hardware-later hardware-notice; do
        test -x "/usr/share/simurvan/bin/$p" && grep -q "  ./bin/$p\$" /usr/share/simurvan/MANIFEST.sha256 || return 1
    done
}
only_old_links() {
    local f
    for f in /usr/lib/simurvan/*; do
        test -L "$f" -a -e "$f" || return 1
    done
    [[ $(readlink /usr/lib/simurvan/greeter) == ../../share/simurvan/bin/greeter ]]
}
fonts_copied() {
    local f c
    for f in /usr/share/simurvan/fonts/*.psf.gz; do
        c=/usr/share/kbd/consolefonts/${f##*/}
        test ! -L "$c" && cmp -s "$f" "$c" || return 1
    done
    # ADR 0326: Simurvan Symbols where fontconfig finds it.
    for f in /usr/share/simurvan/fonts/*.ttf; do
        c=/usr/share/fonts/simurvan/${f##*/}
        test ! -L "$c" && cmp -s "$f" "$c" || return 1
    done
}
check "Simurvan's programs are executable and sealed" programs_sealed
check "only the old links are left in /usr/lib/simurvan" only_old_links
check "the old pacman.conf writer still runs through its link" bash -c 'bash /usr/lib/simurvan/pacman-repo.sh --print | grep -q "^# BEGIN simurvan repository"'
check "the Plymouth theme is a real copy of its source" bash -c 'test ! -L /usr/share/plymouth/themes/simurvan/simurvan.script && cmp -s /usr/share/plymouth/themes/simurvan/simurvan.script /usr/share/simurvan/boot/plymouth/simurvan.script'
check "the console fonts and Simurvan Symbols are real copies of their source" fonts_copied
check "greetd runs Simurvan's greeter from its one home" bash -c 'grep -qx "ExecStart=/usr/bin/greetd --config /usr/share/simurvan/config/greetd.toml" /usr/lib/systemd/system/greetd.service.d/simurvan.conf && grep -qx "command = \"/usr/share/simurvan/bin/greeter\"" /usr/share/simurvan/config/greetd.toml'
check "the machine layer service is enabled (ADR 0028)" test -L /etc/systemd/system/multi-user.target.wants/simurvan-machine.service
check "the recovery service is enabled" test -L /etc/systemd/system/multi-user.target.wants/simurvan-update-recover.service
check "the boot check is enabled (ADR 0021)" test -L /etc/systemd/system/multi-user.target.wants/simurvan-boot-check.service
check "the hardware check at every boot is enabled (ADR 0046)" test -L /etc/systemd/system/multi-user.target.wants/simurvan-hardware-check.service
check "the retry of skipped state facts is enabled (ADR 0131)" test -L /etc/systemd/system/multi-user.target.wants/simurvan-state-retry.service
check "app and service data is kept out of rollbacks (ADR 0260)" test -L /etc/systemd/system/sysinit.target.wants/simurvan-appdata.service
check "the hook runs the packaged binary" grep -qx 'Exec = /usr/bin/simurvan boot backup' /usr/share/libalpm/hooks/95-simurvan-boot-backup.hook
check "the modules hooks run the packaged binary" bash -c 'grep -qx "Exec = /usr/bin/simurvan boot modules-save" /usr/share/libalpm/hooks/00-simurvan-modules-save.hook && grep -qx AbortOnFail /usr/share/libalpm/hooks/00-simurvan-modules-save.hook && grep -qx "Exec = /usr/bin/simurvan boot modules-restore" /usr/share/libalpm/hooks/94-simurvan-modules-restore.hook'
check "the sealed files match their manifest" bash -c 'cd /usr/share/simurvan && sha256sum -c --quiet MANIFEST.sha256'
check "the manifest does not list itself" bash -c '! grep -q MANIFEST /usr/share/simurvan/MANIFEST.sha256'
check "nothing under /usr/local" bash -c '! pacman -Qlq simurvan | grep -q "^/usr/local"'
check "the binary runs" simurvan --version
# The keyring package: pacman trusts the repository key after installing it.
# shellcheck source=../packaging/repo.conf
source "$ROOT/packaging/repo.conf"
kr=$(compgen -G "$out/simurvan-keyring-*.pkg.tar.*" | head -n1)
check "the keyring package was built" test -n "$kr"
check "it installs" pacman -U --noconfirm "$kr"
check "pacman trusts the repository key" bash -c "gpg --homedir /etc/pacman.d/gnupg --with-colons --list-keys $REPO_KEY_FPR | awk -F: '\$1 == \"pub\" { exit !(\$2 == \"f\" || \$2 == \"u\") }'"
check "the key on disk is the one repo.conf names" bash -c "gpg --show-keys --with-colons /usr/share/pacman/keyrings/simurvan.gpg | grep -qx 'fpr:::::::::$REPO_KEY_FPR:'"
check "the keyring records when the key expires" bash -c "[[ \$(cat /usr/share/pacman/keyrings/simurvan.expires) =~ ^[0-9]+$ ]]"
# An upgrade rewrites an existing [simurvan] section to the package's
# repo.conf (here: a hand-written one).
cp /etc/pacman.conf "$out/pacman.conf.orig"
sed -i 's|^\[core\]$|[simurvan]\nSigLevel = Required DatabaseRequired\nServer = https://example.invalid/testing\n\n[core]|' /etc/pacman.conf
check "reinstall (post_upgrade)" pacman -U --noconfirm "${THEMES[@]}" "$pkg"
check "the section is now the managed one" grep -q '^# BEGIN simurvan repository' /etc/pacman.conf
check "pointing at repo.conf's server" bash -c "! grep -q example.invalid /etc/pacman.conf"
check "and Arch's repositories at the snapshot" bash -c "[[ \$(sed -n '/^\[core\]/,/^\[/p' /etc/pacman.conf | grep -c '^Include = /etc/pacman.d/simurvan-archive') == 1 ]]"
# Arch alone, from the snapshot, with a database of its own: syncing
# [simurvan] here would need the published key in this container's pacman
# keyring, which is not what this checks (iso-e2e syncs it on a real install).
mkdir -p "$out/db"
printf '[options]\nArchitecture = auto\nSigLevel = Required DatabaseOptional\n\n[core]\nInclude = /etc/pacman.d/simurvan-archive\n\n[extra]\nInclude = /etc/pacman.d/simurvan-archive\n' >"$out/arch.conf"
check "pacman syncs Arch from the snapshot" pacman --config "$out/arch.conf" --dbpath "$out/db" -Sy
check "and finds hyprland in it" pacman --config "$out/arch.conf" --dbpath "$out/db" -Si hyprland
mkdir -p /etc/simurvan && echo 'REPO_CHANNEL=stable' >/etc/simurvan/repo.conf
check "reinstall with a chosen channel" pacman -U --noconfirm "${THEMES[@]}" "$pkg"
check "the chosen channel is kept" grep -q '^Server = .*/stable$' /etc/pacman.conf
rm -f /etc/simurvan/repo.conf
cp "$out/pacman.conf.orig" /etc/pacman.conf
check "it removes cleanly" pacman -R --noconfirm simurvan simurvan-snapshot
check "the service link went with it" test ! -e /etc/systemd/system/multi-user.target.wants/simurvan-update-recover.service
rm -rf -- "$out"
echo "$PASS passed, $FAIL failed"
((FAIL == 0))
