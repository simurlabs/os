#!/usr/bin/env bash
# Simurvan's Hyprland (ADR 0038), short of building it (the ISO build and
# the Packages workflow do that, and the ISO E2E runs it):
#
# - the PKGBUILD's checksums are those of the patch and the header it ships;
# - the handle release (simurvan-drm-handles.hpp) against stand-ins for
#   libdrm (tests/hyprland/drm_handles_test.cpp), built with the real
#   libdrm headers and -Wall -Wextra -Werror;
# - the patches apply to the exact source the PKGBUILD builds (checksum
#   checked first) without fuzz, and the patched linux-dmabuf releases
#   through it: no bare GEM_CLOSE is left; the buffer attached for a
#   modeset is painted the background first (ADR 0040); an exiting
#   Hyprland with SIMURVAN_LEAVE_FRAME closes its scanout framebuffers and
#   keeps its backend (ADR 0074); cursor:invisible holds from the first
#   frame (ADR 0074).
#
# Needs a C++20 compiler (CXX, default g++), libdrm's headers (DRM_CFLAGS,
# default `pkg-config --cflags libdrm`), git, curl and sha256sum. The
# source comes from HYPRLAND_SOURCE (a file) or is downloaded once into
# HYPRLAND_SOURCE_CACHE (default ~/.cache/simurvan-test). Every missing
# tool is a failure, never a skip.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PKG=$ROOT/packaging/hyprland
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

# The PKGBUILD, read the way makepkg reads it.
# shellcheck disable=SC2016
mapfile -t src < <(bash -c 'source "$1/PKGBUILD"; printf "%s\n" "${source[@]}"' _ "$PKG")
# shellcheck disable=SC2016
mapfile -t sums < <(bash -c 'source "$1/PKGBUILD"; printf "%s\n" "${sha256sums[@]}"' _ "$PKG")
# shellcheck disable=SC2016
ver=$(bash -c 'source "$1/PKGBUILD"; echo "$pkgver-$pkgrel"' _ "$PKG")
check "one checksum per source" test "${#src[@]}" -eq "${#sums[@]}" -a "${#src[@]}" -eq 6
same_sum() { [[ $(sha256sum -- "$1" | cut -d' ' -f1) == "$2" ]]; }
for i in "${!src[@]}"; do
    s=${src[$i]}
    [[ $s == *::* ]] && continue
    check "the checksum of $s is the file's" same_sum "$PKG/$s" "${sums[$i]}"
done
check "the version is a Simurvan pkgrel on Arch's (N.M)" bash -c "[[ '$ver' =~ ^[0-9.]+-[0-9]+\\.[0-9]+\$ ]]"

# The handle release, against stand-ins for libdrm.
cxx=${CXX:-g++}
if [[ -n ${DRM_CFLAGS:-} ]]; then
    read -ra drm_cflags <<<"$DRM_CFLAGS"
else
    read -ra drm_cflags < <(pkg-config --cflags libdrm 2>/dev/null || echo MISSING)
fi
build_unit() {
    [[ ${drm_cflags[0]:-} != MISSING ]] || { echo "libdrm's headers: pkg-config --cflags libdrm found nothing"; return 1; }
    "$cxx" -std=c++20 -Wall -Wextra -Werror "${drm_cflags[@]}" -I"$PKG" \
        -o "$work/drm_handles_test" "$ROOT/tests/hyprland/drm_handles_test.cpp"
}
check "the handle release builds with the real libdrm headers" build_unit
check "the handle release does what ADR 0038 says" "$work/drm_handles_test"
# ADR 0074: the leave-frame function as the patch adds it, compiled on its
# own against aquamarine's and hyprutils' headers (AQUAMARINE_CFLAGS, default
# `pkg-config --cflags aquamarine hyprutils pixman-1`: hyprutils' Region.hpp
# includes <pixman.h>, which lives in pixman-1/ and which neither .pc file
# names) and libdrm's, -Wall -Wextra -Werror.
build_leave() {
    local aq
    if [[ -n ${AQUAMARINE_CFLAGS:-} ]]; then
        read -ra aq <<<"$AQUAMARINE_CFLAGS"
    else
        read -ra aq < <(pkg-config --cflags aquamarine hyprutils pixman-1 2>/dev/null || echo MISSING)
    fi
    [[ ${aq[0]:-} != MISSING ]] || { echo "aquamarine's, hyprutils' and pixman's headers: pkg-config --cflags aquamarine hyprutils pixman-1 found nothing"; return 1; }
    {
        printf '%s\n' '#include <aquamarine/backend/Backend.hpp>' '#include <xf86drm.h>' '#include <xf86drmMode.h>' \
            '#include <cstddef>' 'using Hyprutils::Memory::CSharedPointer;' '#define SP CSharedPointer'
        sed -n '/^static size_t simurvanLeaveFrame/,/^}/p' "$work/hyprland-source/src/Compositor.cpp"
        printf '%s\n' 'size_t simurvanLeaveFrameProbe(const SP<Aquamarine::CBackend>& b) { return simurvanLeaveFrame(b); }'
    } >"$work/leave_frame.cpp"
    "$cxx" -std=c++23 -fsyntax-only -Wall -Wextra -Werror "${aq[@]}" "${drm_cflags[@]}" "$work/leave_frame.cpp"
}

# The patch against the exact source.
url=${src[0]#*::}
file=${HYPRLAND_SOURCE:-}
if [[ -z $file ]]; then
    cache=${HYPRLAND_SOURCE_CACHE:-$HOME/.cache/simurvan-test}
    mkdir -p -- "$cache"
    file=$cache/${src[0]%%::*}
    if ! same_sum "$file" "${sums[0]}" 2>/dev/null; then
        curl -fsSL --retry 3 --retry-delay 5 --connect-timeout 20 -o "$file.part" "$url" && mv -f -- "$file.part" "$file"
    fi
fi
check "the source is the one the PKGBUILD names ($url)" same_sum "$file" "${sums[0]}"
apply() {
    tar -xzf "$file" -C "$work" || return 1
    cd "$work/hyprland-source" || return 1
    install -m0644 "$PKG/simurvan-drm-handles.hpp" src/protocols/SimurvanDrmHandles.hpp
    # Context must match exactly: no fuzz, no offset guessing.
    git apply --check -p1 "$PKG/vmwgfx-dmabuf-handles.patch" && git apply -p1 "$PKG/vmwgfx-dmabuf-handles.patch" &&
        git apply --check -p1 "$PKG/first-frame-background.patch" && git apply -p1 "$PKG/first-frame-background.patch" &&
        git apply --check -p1 "$PKG/leave-frame.patch" && git apply -p1 "$PKG/leave-frame.patch" &&
        git apply --check -p1 "$PKG/cursor-first-frame.patch" && git apply -p1 "$PKG/cursor-first-frame.patch"
}
check "the four patches apply to that source exactly, in the PKGBUILD's order" apply
check "prepare() applies them, in that order" bash -c "grep -n 'patch -Np1' '$PKG/PKGBUILD' | grep -q 'vmwgfx-dmabuf-handles.patch' && grep -A1 'vmwgfx-dmabuf-handles.patch\"\$' '$PKG/PKGBUILD' | grep -q 'first-frame-background.patch' && grep -A1 'first-frame-background.patch\"\$' '$PKG/PKGBUILD' | grep -q 'leave-frame.patch' && grep -A1 'leave-frame.patch\"\$' '$PKG/PKGBUILD' | grep -q 'cursor-first-frame.patch'"
dmabuf=$work/hyprland-source/src/protocols/LinuxDMABUF.cpp
check "linux-dmabuf includes the handle release" grep -qx '#include "SimurvanDrmHandles.hpp"' "$dmabuf"
check "commence() releases through it" grep -q 'SimurvanDrm::releaseImportedHandle(fd, handle, \*vmwgfx)' "$dmabuf"
check "no bare GEM_CLOSE is left in linux-dmabuf" bash -c "! grep -n 'drmCloseBufferHandle' '$dmabuf'"
check "the vmwgfx line the ISO E2E looks for is there" grep -q '\[simurvan\] linux-dmabuf' "$dmabuf"
check "the PKGBUILD's check() looks for that same line" grep -qF "grep -aq '\\[simurvan\\] linux-dmabuf'" "$PKG/PKGBUILD"
check "the device answer has a member to live in" grep -q 'std::optional<bool> *m_mainDeviceIsVmwgfx;' "$work/hyprland-source/src/protocols/LinuxDMABUF.hpp"
# ADR 0040: the buffer attached only for a modeset is painted the
# background before it is committed.
monitor=$work/hyprland-source/src/output/Monitor.cpp
check "ensureBufferPresent paints the buffer it attaches" bash -c "sed -n '/^void CMonitorState::ensureBufferPresent/,/^}/p' '$monitor' | grep -q 'simurvanPaintBackground(m_owner->m_output->state->state().buffer);'"
check "only the first buffer a monitor ever gets" bash -c "sed -n '/^void CMonitorState::ensureBufferPresent/,/^}/p' '$monitor' | grep -q 'SIMURVANFIRST = !STATE.buffer && simurvanPainted.insert(this).second;' && sed -n '/^void CMonitorState::ensureBufferPresent/,/^}/p' '$monitor' | grep -B1 'simurvanPaintBackground(' | grep -q 'if (SIMURVANFIRST)'"
check "only 8-bit RGB; any other format is left as it was" bash -c "sed -n '/^static void simurvanPaintBackground/,/^}/p' '$monitor' | grep -q 'default: return;'"
check "with misc:background_color" bash -c "sed -n '/^static void simurvanPaintBackground/,/^}/p' '$monitor' | grep -q 'misc:background_color'"
check "through a mapping for writing" bash -c "sed -n '/^static void simurvanPaintBackground/,/^}/p' '$monitor' | grep -q 'beginDataPtr(GBM_BO_TRANSFER_WRITE)'"
check "and lets go of the mapping every time" bash -c "sed -n '/^static void simurvanPaintBackground/,/^}/p' '$monitor' | grep -q 'buf->endDataPtr();'"
check "the first-frame line the ISO E2E looks for is there" grep -q '\[simurvan\] first frame' "$monitor"
check "the PKGBUILD's check() looks for that same line" grep -qF "grep -aq '\\[simurvan\\] first frame'" "$PKG/PKGBUILD"
# ADR 0074: an exiting Hyprland leaves its last frame, only when asked.
comp=$work/hyprland-source/src/Compositor.cpp
sed -n '/^void CCompositor::cleanup/,/^}/p' "$comp" >"$work/cleanup.cpp"
sed -n '/^static size_t simurvanLeaveFrame/,/^}/p' "$comp" >"$work/leave.cpp"
check "cleanup asks for SIMURVAN_LEAVE_FRAME" grep -qF 'Env::envEnabled("SIMURVAN_LEAVE_FRAME")' "$work/cleanup.cpp"
check "it closes the framebuffers on the screen" grep -qF 'drmModeCloseFB(fd, crtc->buffer_id)' "$work/leave.cpp"
check "and never removes one" bash -c "! grep -q 'drmModeRmFB' '$work/leave.cpp'"
check "only lit CRTCs, on DRM backends" bash -c "grep -qF 'crtc->mode_valid && crtc->buffer_id' '$work/leave.cpp' && grep -qF 'AQ_BACKEND_DRM' '$work/leave.cpp'"
check "the backend is kept only when something was closed" bash -c "grep -B3 'new SP<Aquamarine::CBackend>(m_aqBackend)' '$work/cleanup.cpp' | grep -qF 'if (CLOSED > 0)'"
check "and the teardown is upstream's otherwise" grep -qF 'm_aqBackend.reset();' "$work/cleanup.cpp"
check "the leave-frame line the ISO E2E looks for is there" grep -q '\[simurvan\] leave frame' "$comp"
check "the PKGBUILD's check() looks for that same line" grep -qF "grep -aq '\\[simurvan\\] leave frame'" "$PKG/PKGBUILD"
check "the leave-frame code builds against aquamarine's and libdrm's headers" build_leave
# ADR 0074: cursor:invisible holds from the first frame: the cursor's mode
# is asked for before startCompositor sets the first cursor.
sed -n '/^void CCompositor::startCompositor/,/^}/p' "$comp" >"$work/start.cpp"
check "startCompositor asks for the cursor's mode before the first cursor" bash -c "grep -n 'ensureCursorRenderingMode();\|setCursorFromName(\"left_ptr\");' '$work/start.cpp' | head -n2 | tr '\n' ' ' | grep -q 'ensureCursorRenderingMode();.*setCursorFromName(\"left_ptr\");'"
check "the renderer still declares that call" grep -q 'void *ensureCursorRenderingMode();' "$work/hyprland-source/src/render/Renderer.hpp"
check "cursor:invisible is still the option ensureCursorRenderingMode reads" bash -c "sed -n '/^void IHyprRenderer::ensureCursorRenderingMode/,/^}/p' '$work/hyprland-source/src/render/Renderer.cpp' | grep -qF 'CConfigValue<Config::INTEGER>(\"cursor:invisible\")'"
check "the cursor line is there" grep -q '\[simurvan\] cursor hidden from the first frame' "$comp"
check "the PKGBUILD's check() looks for that same line" grep -qF "grep -aq '\\[simurvan\\] cursor hidden from the first frame'" "$PKG/PKGBUILD"
# The glaze line the PKGBUILD's prepare() rewrites is still where it was.
check "start/ still asks for glaze 7 the way prepare() rewrites" grep -qF 'find_package(glaze 7...<8 QUIET)' "$work/hyprland-source/start/CMakeLists.txt"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
