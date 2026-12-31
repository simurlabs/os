#!/usr/bin/env bash
# simurvan:lane arch
# shellcheck disable=SC2016  # the greps below look for the files' literal text
# Simurvan's Plymouth and greetd (ADR 0049: two hops of ADR 0041's handoff),
# short of building them (the ISO build and the Packages workflow do that,
# their PKGBUILDs' check() greps what was built, and the ISO E2E runs them):
#
# - each PKGBUILD's checksums: its own patch, and the files it reads from
#   Arch's packaging repository at the tag of the snapshot's build;
# - each patch applies to the exact source the PKGBUILD builds (checksum
#   checked first; Plymouth after Arch's cherry-pick) without fuzz, and
#   says what ADR 0049 says: Plymouth closes the framebuffers it shows with
#   DRM_IOCTL_MODE_CLOSEFB only on quit --retain-splash, falls back to the
#   kernel's removal, and can be told plymouth.rmfb; greetd skips text mode
#   only when keep_graphics_mode is set, and still resets the VT when the
#   greeter cannot start;
# - greetd's own tests, its new one among them, pass on the patched source;
# - what the ISO E2E's probes read (tests/e2e/handoff-lib.sh: CLOSEFB in
#   Plymouth's DRM renderer, keep_graphics_mode in /usr/bin/greetd) is what
#   the patches add and what the PKGBUILDs check in the built files;
# - the wiring: build-packages.sh builds them, the ISO builds or fetches
#   them, the image and the installer install them, the Packages workflow
#   publishes them, the ISO E2E caches them, move-snapshot.sh follows them.
#
# Needs git, curl, patch, sha256sum, cargo and PAM's development files
# (greetd links libpam). The sources are downloaded once into
# HANDOFF_SOURCE_CACHE (default ~/.cache/simurvan-test). Every missing tool
# is a failure, never a skip.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 20 <<<"$out")"
    fi
}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cache=${HANDOFF_SOURCE_CACHE:-$HOME/.cache/simurvan-test}
mkdir -p -- "$cache"
same_sum() { [[ $(sha256sum -- "$1" | cut -d' ' -f1) == "$2" ]]; }
# fetch URL FILE SUM: FILE (in the cache) is URL's, by its checksum; a
# network failure (gitlab.archlinux.org's TLS handshake, its 403s) is tried
# again within a bound, anything else fails at once (tests/pinned-fetch.sh).
# shellcheck source=tests/pinned-fetch.sh
source "$ROOT/tests/pinned-fetch.sh"
fetch() { pinned_fetch "$@"; }
pkgvar() { # pkgvar PKG EXPR: EXPR as makepkg reads the PKGBUILD
    # shellcheck disable=SC2016
    bash -c 'source "$1/PKGBUILD"; eval "printf \"%s\\n\" $2"' _ "$ROOT/packaging/$1" "$2"
}
no_fuzz() { # no_fuzz PATCH: applies here with -Np1, no fuzz, no rejects
    local out
    out=$(patch -Np1 -i "$1" 2>&1) || { echo "$out"; return 1; }
    ! grep -qiE 'fuzz|reject|offset [0-9]+ lines' <<<"$out" || { echo "$out"; return 1; }
}
added() { grep '^+' "$1" | grep -v '^+++'; } # added PATCH: the lines it adds

for pkg in plymouth greetd; do
    mapfile -t src < <(pkgvar "$pkg" '"${source[@]}"')
    mapfile -t sums < <(pkgvar "$pkg" '"${sha256sums[@]}"')
    ver=$(pkgvar "$pkg" '"$pkgver-$pkgrel"')
    check "$pkg: one checksum per source" test "${#src[@]}" -eq "${#sums[@]}"
    check "$pkg: the version is a Simurvan pkgrel on Arch's (N.M)" bash -c "[[ '$ver' =~ ^[0-9.]+-[0-9]+\\.[0-9]+\$ ]]"
    check "$pkg: says it is Simurvan's build (iso-guest.sh reads it)" grep -q "^pkgdesc='.*(Simurvan build: " "$ROOT/packaging/$pkg/PKGBUILD"
    check "$pkg: x86_64 only, as the other own builds" grep -qx 'arch=(x86_64)' "$ROOT/packaging/$pkg/PKGBUILD"
    for i in "${!src[@]}"; do
        s=${src[$i]}
        case $s in
            git+*) ;; # Plymouth's tag, checked below
            *::https://gitlab.archlinux.org/*)
                check "$pkg: Arch's ${s%%::*} is the one at the tag of the snapshot's build" \
                    fetch "${s#*::}" "$cache/$pkg-${s%%::*}" "${sums[$i]}" ;;
            *::*) ;; # the upstream tarball, checked below
            *) check "$pkg: the checksum of $s is the file's" same_sum "$ROOT/packaging/$pkg/$s" "${sums[$i]}" ;;
        esac
    done
done

# --- greetd ------------------------------------------------------------------
G=$ROOT/packaging/greetd
GP=$G/keep-graphics-mode.patch
mapfile -t gsrc < <(pkgvar greetd '"${source[@]}"')
mapfile -t gsum < <(pkgvar greetd '"${sha256sums[@]}"')
gtar=$cache/${gsrc[0]%%::*}
check "greetd: the source is the one the PKGBUILD names (${gsrc[0]#*::})" fetch "${gsrc[0]#*::}" "$gtar" "${gsum[0]}"
gdir=$work/greetd-$(pkgvar greetd '"$pkgver"')
check "greetd: the patch applies to it without fuzz" bash -c "tar -xzf '$gtar' -C '$work' && cd '$gdir' && $(declare -f no_fuzz); no_fuzz '$GP'"
check "greetd: the worker skips text mode only with keep_graphics_mode" \
    grep -Pzq 'if !keep_graphics \{\n\s*target_term\.kd_setmode\(terminal::KdMode::Text\)\?;\n\s*\}' "$gdir/greetd/src/session/worker.rs"
check "greetd: a greeter that cannot start still gets the VT in text mode" \
    grep -Pzq 'fn reset_vt\(term_mode: &TerminalMode\).*\n(.*\n){0,3}\s*term\.kd_setmode\(terminal::KdMode::Text\)\?;' "$gdir/greetd/src/server.rs"
check "greetd: the key is read from [terminal], false unless set" \
    grep -Pzq '\.get\("keep_graphics_mode"\)\n\s*\.unwrap_or\(&"false"\)' "$gdir/greetd/src/config/mod.rs"
check "greetd: every terminal greetd picks carries the setting" \
    test "$(grep -c 'keep_graphics: config.file.terminal.keep_graphics_mode' "$gdir/greetd/src/server.rs")" -eq 4
check "greetd: an older worker's message still parses (serde default)" \
    grep -Pzq '#\[serde\(default\)\]\n\s*keep_graphics: bool' "$gdir/greetd/src/session/worker.rs"
check "greetd: its manual says so" grep -q '^\*keep_graphics_mode\* = true|false' "$gdir/man/greetd-5.scd"
gtest() {
    command -v cargo >/dev/null || { echo "cargo is missing"; return 1; }
    cd "$gdir" || return 1
    CARGO_TARGET_DIR=${HANDOFF_GREETD_TARGET:-$cache/greetd-target} RUSTFLAGS='' cargo test --locked -p greetd 2>&1 |
        tee "$work/greetd-test.log" | grep -E '^test result|FAILED|panicked|error' || true
    grep -q 'test config::tests::keep_graphics_mode ... ok' "$work/greetd-test.log" &&
        ! grep -qE 'FAILED|test result: FAILED' "$work/greetd-test.log"
}
check "greetd: its tests pass on the patched source, the new one too" gtest
check "greetd: the PKGBUILD applies the patch" grep -q 'patch -Np1 -i "$srcdir/keep-graphics-mode.patch"' "$G/PKGBUILD"
check "greetd: and checks the probe's key in the binary it packages" grep -q "grep -aq 'keep_graphics_mode' target/release/greetd" "$G/PKGBUILD"
check "greetd: Arch's text greeter stays its dependency (Simurvan's text login)" grep -q 'greetd-agreety' "$G/PKGBUILD"

# --- Plymouth ----------------------------------------------------------------
P=$ROOT/packaging/plymouth
PP=$P/closefb-retain-splash.patch
mapfile -t psrc < <(pkgvar plymouth '"${source[@]}"')
mapfile -t psum < <(pkgvar plymouth '"${sha256sums[@]}"')
url=${psrc[0]#git+}
tag=${url##*#tag=}
url=${url%%#*}
pick=$(sed -n 's/^ *git cherry-pick -n \([0-9a-f]\{40\}\)$/\1/p' "$P/PKGBUILD")
prepo=$cache/plymouth.git
pclone() {
    command -v git >/dev/null || { echo "git is missing"; return 1; }
    [[ -d $prepo ]] || git init -q --bare "$prepo" || return 1
    pinned_git_fetch "$prepo" -q --depth 2 "$url" "refs/tags/$tag:refs/tags/$tag" "+$pick:refs/heads/cherry-pick" || return 1
    # makepkg's checksum of a git source: the tree of the tag, as git archive writes it.
    [[ $(git -C "$prepo" -c core.abbrev=no archive --format tar "$tag" | sha256sum | cut -d' ' -f1) == "${psum[0]}" ]]
}
check "plymouth: the source is the tag the PKGBUILD names ($tag, by makepkg's checksum)" pclone
pdir=$work/plymouth
papply() {
    git clone -q "$prepo" "$pdir" 2>/dev/null || return 1
    cd "$pdir" && git -c advice.detachedHead=false checkout -q "$tag" &&
        git -c user.name=t -c user.email=t@invalid cherry-pick -n "$pick" >/dev/null && no_fuzz "$PP"
}
check "plymouth: the patch applies after Arch's cherry-pick, without fuzz" papply
pl=$pdir/src/plugins/renderers/drm/plugin.c
check "plymouth: the renderer closes its framebuffers with DRM_IOCTL_MODE_CLOSEFB" \
    grep -q 'drmIoctl (backend->device_fd, DRM_IOCTL_MODE_CLOSEFB, &close_fb_request)' "$pl"
check "plymouth: a kernel without it keeps the old removal" \
    grep -Pzq 'DRM_IOCTL_MODE_CLOSEFB, &close_fb_request\) < 0\) \{\n.*\n.*\n\s*continue;' "$pl"
check "plymouth: a closed framebuffer is never removed afterwards" grep -q 'buffer->added_fb = false;' "$pl"
check "plymouth: plymouth.rmfb keeps the old behaviour" grep -q 'ply_kernel_command_line_has_argument ("plymouth.rmfb")' "$pl"
check "plymouth: the renderer offers it to the device manager" grep -q '\.retain_scan_out *= retain_scan_out,' "$pl"
check "plymouth: only on quit --retain-splash, before the devices are freed" \
    grep -Pzq 'if \(state->should_retain_splash\) \{\n.*\n\s*ply_device_manager_retain_scan_out \(state->device_manager\);\n\s*\}\n\n\s*ply_trace \("cleaning up devices"\);\n\s*ply_device_manager_free' "$pdir/src/main.c"
check "plymouth: other renderers need nothing (an optional callback)" \
    grep -Pzq 'if \(renderer->plugin_interface->retain_scan_out != NULL\)' "$pdir/src/libply-splash-core/ply-renderer.c"
check "plymouth: a libdrm older than Linux 6.8 still builds" grep -q '^#ifndef DRM_IOCTL_MODE_CLOSEFB' "$pl"
check "plymouth: the ioctl's number is the kernel's" grep -q 'DRM_IOWR (0xD0, struct drm_mode_closefb)' "$pl"
check "plymouth: the PKGBUILD applies the patch after Arch's cherry-pick" \
    grep -Pzq 'git cherry-pick -n [0-9a-f]{40}\n(.*\n){1,3}\s*patch -Np1 -i "\$srcdir/closefb-retain-splash.patch"' "$P/PKGBUILD"
check "plymouth: and checks the probe's CLOSEFB in the renderer it packages" \
    grep -q "grep -aq '\\\\\[simurvan\\\\\] CLOSEFB' build/src/plugins/renderers/drm/drm.so" "$P/PKGBUILD"
check "plymouth: Arch's recipe otherwise (same edits)" bash -c \
    "grep -q 'mkinitcpio -P' '$P/PKGBUILD' && grep -q 'Theme=bgrt' '$P/PKGBUILD' && grep -q 'Adwaita Mono 12' '$P/PKGBUILD'"

# --- what the E2E's probes read -------------------------------------------------
L=$ROOT/tests/e2e/handoff-lib.sh
check "the closefb probe reads CLOSEFB in Plymouth's DRM renderer" grep -q '_handoff_has CLOSEFB "$root/usr/lib/plymouth/renderers/drm.so"' "$L"
check "the patch puts CLOSEFB in the renderer's own strings" bash -c "$(declare -f added); added '$PP' | grep -q 'ply_trace (\"\\[simurvan\\] CLOSEFB'"
check "the vt_graphics probe reads keep_graphics_mode in greetd's binary and [terminal]" bash -c \
    "grep -q '_handoff_has keep_graphics_mode \"\$1/usr/bin/greetd\"' '$L' && grep -q '_handoff_terminal \"\$conf\" keep_graphics_mode' '$L'"
check "the patch reads that key, by that name" bash -c "$(declare -f added); added '$GP' | grep -q '\\.get(\"keep_graphics_mode\")'"
check "Simurvan's greetd configuration sets it in [terminal]" \
    grep -Pzq '\[terminal\]\nvt = 1\n(#.*\n)*keep_graphics_mode = true\n' "$ROOT/system/usr/share/simurvan/config/greetd.toml"
check "Plymouth quits retaining its splash (the retain probe's drop-in)" \
    grep -Pzq '\[Service\]\nExecStart=\nExecStart=-/usr/bin/plymouth quit --retain-splash\n' "$ROOT/system/usr/lib/systemd/system/plymouth-quit.service.d/simurvan-retain.conf"

# --- the wiring --------------------------------------------------------------
B=$ROOT/packaging/build-packages.sh
for pkg in plymouth greetd; do
    check "build-packages.sh: --$pkg builds it as an own build" bash -c \
        "grep -q -- '--$pkg) ' '$B' && grep -q 'own_build $pkg; fi' '$B' && grep -q '|$pkg|' '$B'"
    check "iso/build.sh takes the published $pkg or builds it" grep -q "^own_pkg $pkg \"\${SIMURVAN_${pkg^^}_CACHE:-}\"" "$ROOT/iso/build.sh"
    check "iso/build.sh stops without a $pkg package" grep -q "compgen -G \"\$S/pkgs/$pkg-\\[0-9\\]\\*.pkg.tar.\\*\"" "$ROOT/iso/build.sh"
    check "iso-e2e.yml caches the $pkg built there" grep -q "SIMURVAN_${pkg^^}_CACHE: /var/cache/simurvan-handoff" "$ROOT/.github/workflows/iso-e2e.yml"
    check "the installer installs and checks the ISO's $pkg" bash -c \
        "grep -q '\"$pkg-\",' '$ROOT/crates/simurvan-install-core/src/steps.rs' && grep -Pzq '\"hyprland\",\n\s*\"plymouth\",\n\s*\"greetd\",\n(\s*\"[a-z-]+\",\n)*\s*\] \{\n\s*chroot\(m, env, STEPS\[9\], &\[\"pacman\", \"-Qkk\", p\]\)' '$ROOT/crates/simurvan-install-core/src/steps.rs'"
done
check "the image installs both and checks them" bash -c \
    "test \$(grep -c 'quickshell hyprland plymouth greetd' '$ROOT/iso/make-image.sh') -eq 2"
check "the Packages workflow publishes both when not published" grep -Eq 'for p in ([a-z-]+ )*quickshell hyprland plymouth greetd( [a-z-]+)*; do' "$ROOT/.github/workflows/packages.yml"
check "move-snapshot.sh follows both" grep -q 'for name in plymouth greetd; do' "$ROOT/packaging/move-snapshot.sh"
check "move-snapshot.yml commits both PKGBUILDs" bash -c \
    "grep -q 'packaging/plymouth/PKGBUILD' '$ROOT/.github/workflows/move-snapshot.yml' && grep -q 'packaging/greetd/PKGBUILD' '$ROOT/.github/workflows/move-snapshot.yml'"
# ADR 0180: the unencrypted install (iso-guest.sh) has no Plymouth in its
# initramfs; the encrypted one (dual-guest.sh) carries the renderer there.
check "iso-guest.sh checks both builds; dual-guest.sh the renderer in the encrypted root's initramfs" bash -c \
    "grep -q 'boot handoff builds' '$ROOT/tests/e2e/iso-guest.sh' && grep -q 'lsinitcpio -x /boot/initramfs-linux.img' '$ROOT/tests/e2e/dual-guest.sh' && grep -q 'CLOSEFB' '$ROOT/tests/e2e/dual-guest.sh'"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
