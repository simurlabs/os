#!/usr/bin/env bash
# The driver cache's build (iso/driver-cache.sh, ADR 0045) and the release
# ISO's size guard (iso/compression.sh iso_size_check), against stand-ins
# for pacman, pacman-key and the installer: what goes in (the table's
# packages less LEAVE_OUT and what the image holds, with the dependencies
# the image lacks), the index the installer reads, and every refusal (a
# lib32- package, a file without its signature, a signature that does not
# verify, a package that does not install onto the image from the cache
# alone, a package left out that does not resolve onto the image from the
# snapshot, a cache over CACHE_MAX_MIB, a release ISO at or over its 8 GiB
# safety cap). The real
# cache is built by the ISO build and checked there. Needs bash,
# coreutils; no root, no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 12 <<<"$out")"
    fi
}
refuse() { # refuse <name> <pattern> <cmd...>: must fail, saying pattern
    local name=$1 pat=$2 out
    shift 2
    if out=$("$@" 2>&1) || ! grep -qE -- "$pat" <<<"$out"; then
        FAIL=$((FAIL + 1)); printf 'FAIL %s (accepted, or refused for another reason)\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    else PASS=$((PASS + 1)); fi
}
fails() { ! "$@"; }

W=$(mktemp -d)
trap 'rm -rf -- "$W"' EXIT
mkdir -p "$W/bin" "$W/img/var/lib/pacman/local" "$W/img/var/lib/pacman/sync" "$W/tree"
: >"$W/pacman.conf"

# The table gives these; the image holds intel-ucode; mesa-ish deps.
cat >"$W/installer" <<'S'
#!/usr/bin/env bash
[[ $1 == --table-packages && $2 == x86_64 ]] || exit 2
printf '%s\n' broadcom-wl-dkms dkms intel-ucode intel-media-driver libva-nvidia-driver linux-firmware-marvell linux-headers nvidia-open nvidia-prime nvidia-utils thermald vulkan-intel
S
# What each package brings that the image lacks ($FAKE/deps: NAME DEP...).
cat >"$W/deps" <<'S'
intel-media-driver intel-gmmlib libva
vulkan-intel vulkan-icd-loader
thermald
nvidia-prime nvidia-utils
S
# pacman: -Qq (the image), -Sw (download into --cachedir), -Sp (closure),
# -Up (FAKE_UP_FAIL names a package that does not install).
cat >"$W/bin/pacman" <<'S'
#!/usr/bin/env bash
op='' cache='' pkgs=()
while (($#)); do
    case $1 in
        --config | --root | --dbpath | --gpgdir | --print-format) shift 2; continue ;;
        --cachedir) cache=$2; shift 2; continue ;;
        -Qq | -Sw | -Sp | -Up) op=$1 ;;
        --noconfirm | --) ;;
        *) pkgs+=("$1") ;;
    esac
    shift
done
closure() { local d; d=$(awk -v p="$1" '$1 == p { $1 = ""; print }' "$FAKE/deps"); printf '%s\n' "$1" $d; }
file() { printf '%s-1.0-1-x86_64.pkg.tar.zst' "$1"; }
case $op in
    -Qq) echo intel-ucode ;;
    -Sw) for p in "${pkgs[@]}"; do for n in $(closure "$p"); do
            head -c "${FAKE_SIZE:-1000}" /dev/zero >"$cache/$(file "$n")"
            [[ $n == "${FAKE_NOSIG:-}" ]] || echo sig >"$cache/$(file "$n").sig"
         done; done
         [[ -n ${FAKE_LIB32:-} ]] && : >"$cache/lib32-x-1-1-x86_64.pkg.tar.zst"; exit 0 ;;
    -Sp) [[ ${pkgs[0]} == "${FAKE_SP_FAIL:-none}" ]] && { echo "error: target not found: ${pkgs[0]}" >&2; exit 1; }
         printf '%s\n' "${pkgs[0]}" >>"$FAKE/sp.calls"
         for n in $(closure "${pkgs[0]}"); do printf '%s %s\n' "$n" "$(file "$n")"; done
         [[ -n ${FAKE_LIB32:-} && ${pkgs[0]} == vulkan-intel ]] && echo "lib32-x lib32-x-1-1-x86_64.pkg.tar.zst"; exit 0 ;;
    -Up) # As pacman: the same file twice is refused.
         [[ $(printf '%s\n' "${pkgs[@]}" | sort | uniq -d) == "" ]] || { echo "error: '${pkgs[0]}': duplicate target" >&2; exit 1; }
         for f in "${pkgs[@]}"; do [[ $f == *"/${FAKE_UP_FAIL:-none}-1.0-1"* ]] && { echo "error: unable to satisfy dependency 'libfoo' required by ${FAKE_UP_FAIL}" >&2; exit 1; }; done; exit 0 ;;
esac
S
cat >"$W/bin/pacman-key" <<'S'
#!/usr/bin/env bash
[[ $2 == *"${FAKE_BADSIG:-none}-1.0-1"* ]] && exit 1
exit 0
S
chmod +x "$W/installer" "$W/bin"/*
D() { env PATH="$W/bin:$PATH" FAKE="$W" bash "$ROOT/iso/driver-cache.sh" "$W/img" "$W/tree" "$W/installer" "$W/pacman.conf"; }
I=$W/tree/simurvan/drivers/index.txt

check "the cache builds" D
check "index: format 1 and the snapshot of snapshot.conf" bash -c "grep -qx 'format 1' '$I' && grep -qx \"snapshot \$(sed -n 's/^SNAPSHOT=//p' '$ROOT/packaging/snapshot.conf')\" '$I'"
check "index: each package with its dependencies the image lacks" grep -qx 'needs intel-media-driver intel-gmmlib intel-media-driver libva' "$I"
check "index: every file named once" bash -c "[[ \$(grep -c '^package ' '$I') == 6 ]] && grep -qx 'package libva libva-1.0-1-x86_64.pkg.tar.zst' '$I'"
check "nothing LEAVE_OUT names" fails grep -qE 'nvidia|marvell|broadcom|dkms|linux-headers' "$I"
check "nothing the image holds" fails grep -q intel-ucode "$I"
check "each file beside its signature, nothing else" bash -c "cd '$W/tree/simurvan/drivers' && [[ \$(ls | grep -c '\.sig\$') == 6 && \$(ls | wc -l) == 13 ]]"
check "every package LEAVE_OUT names is resolved onto the image (first boot's path)" bash -c "source '$ROOT/iso/driver-cache.conf'; for p in \$LEAVE_OUT; do grep -qx \"\$p\" '$W/sp.calls' || exit 1; done"
refuse "a package left out that the snapshot cannot give" 'nvidia-open \(left out, for the first boot with a network\) does not resolve onto the image from the snapshot: error: target not found: nvidia-open' env FAKE_SP_FAIL=nvidia-open bash -c "$(declare -f D); W='$W' ROOT='$ROOT'; D"
refuse "a lib32- package" 'nothing lib32-' env FAKE_LIB32=1 bash -c "$(declare -f D); W='$W' ROOT='$ROOT'; D"
refuse "a file without its signature" 'thermald-1.0-1-x86_64.pkg.tar.zst has no signature' env FAKE_NOSIG=thermald bash -c "$(declare -f D); W='$W' ROOT='$ROOT'; D"
refuse "a signature that does not verify" 'libva-1.0-1-x86_64.pkg.tar.zst: its signature does not verify' env FAKE_BADSIG=libva bash -c "$(declare -f D); W='$W' ROOT='$ROOT'; D"
refuse "a package that needs more than the cache and the image" 'vulkan-intel does not install onto the image from the cache alone' env FAKE_UP_FAIL=vulkan-intel bash -c "$(declare -f D); W='$W' ROOT='$ROOT'; D"
refuse "a cache over CACHE_MAX_MIB" 'over its CACHE_MAX_MIB of 1' env FAKE_SIZE=400000 SIMURVAN_DRIVER_CACHE_MAX_MIB=1 bash -c "$(declare -f D); W='$W' ROOT='$ROOT'; D"
# A package that brings one LEAVE_OUT leaves out (nvidia-prime needs
# nvidia-utils) is refused, saying the fix, until it is left out too.
cp "$W/deps" "$W/deps.good"
echo "thermald nvidia-utils" >>"$W/deps"
refuse "a package that brings one left out" 'thermald brings nvidia-utils, which LEAVE_OUT leaves out: add thermald to LEAVE_OUT' D
mv -f "$W/deps.good" "$W/deps"
check "and the cache builds again without it" D
check "the conf's LEAVE_OUT is what the build reads" bash -c "source '$ROOT/iso/driver-cache.conf' && [[ \$LEAVE_OUT == 'nvidia-open nvidia-utils nvidia-prime libva-nvidia-driver linux-firmware-marvell broadcom-wl-dkms dkms linux-headers' && \$ISO_MARGIN_MIB == 64 ]]"

# ---- the release ISO's size guard (ADR 0045, amended 2026-12-18): an
# 8 GiB (8192 MiB) safety cap that catches a build that ran away. The ISO
# is on archive.org; the GitHub release holds only its .sha256, .sig and
# .download.md (ADR 0174), so GitHub's 2 GiB per file no longer bounds it,
# and no margin under the cap is asked (CACHE_MAX_MIB holds the cache).
S() { bash -c 'source "$1/iso/compression.sh" && iso_size_check "$2" "$3"' _ "$ROOT" "$@"; }
check "1907 MiB release: kept, with the room under the cap" bash -c "$(declare -f S); ROOT='$ROOT'; S release $((1907 << 20)) | grep -q '^the ISO is 1907 MiB (release compression), 6285 MiB under the 8 GiB safety cap'"
check "2249 MiB release (main's ISO, 2026-12-18): kept" bash -c "$(declare -f S); ROOT='$ROOT'; S release $((2249 << 20)) | grep -q '^the ISO is 2249 MiB (release compression), 5943 MiB under the 8 GiB safety cap'"
check "2 GiB exactly (GitHub's old per-file limit): kept" S release 2147483648
check "the verdict says where the ISO lives" bash -c "$(declare -f S); ROOT='$ROOT'; S release $((2249 << 20)) | grep -q 'archive.org'"
check "one byte under 8 GiB: kept" S release $(((8192 << 20) - 1))
refuse "8 GiB or more: refused as a runaway build" '^the ISO is 8589934592 bytes \(8192 MiB\): at or over the 8 GiB \(8192 MiB\) safety cap' S release 8589934592
refuse "far over: refused" '8 GiB \(8192 MiB\) safety cap' S release $((9000 << 20))
refuse "a size that is no number: refused" 'size in bytes' S release 12x
check "fast: under 2900 MiB kept" S fast $((2899 << 20))
refuse "fast: 2900 MiB refused" '2900 MiB' S fast $((2900 << 20))
check "iso/compression.sh holds a release ISO to no 2048 MiB limit any more" fails grep -qE "limit=2048|over GitHub's 2 GiB limit" "$ROOT/iso/compression.sh"
check "iso/build.sh keeps an ISO only through iso_size_check, with no margin" bash -c "grep -q 'iso_size_check \"\$ISO_COMPRESSION\" \"\$size\")' '$ROOT/iso/build.sh' && ! grep -q 'iso_size_check.*ISO_MARGIN_MIB' '$ROOT/iso/build.sh'"
# Release step R1: the ISO E2E reads the real medium's cache as the
# install does (Index::audit, unit-tested in driver_cache.rs).
check "the live E2E checks the medium's cache through the installer" bash -c "grep -q 'if dc=\$(/usr/local/bin/simurvan-installer --driver-cache 2>&1); then' '$ROOT/tests/e2e/iso-live.sh' && grep -q 'say \"FAIL the medium.s driver cache: \$dc\"' '$ROOT/tests/e2e/iso-live.sh'"
check "and the installer answers --driver-cache with the cache's audit" bash -c "grep -q '\[\"--driver-cache\"\] => driver_cache(),' '$ROOT/crates/simurvan-installer/src/main.rs' && grep -q 'cache.index.audit(&table, &driver_cache::leave_out())' '$ROOT/crates/simurvan-installer/src/main.rs'"
# shellcheck disable=SC2016  # the literal call in make-image.sh
check "iso/make-image.sh builds the cache from the image's root" grep -q '"$HERE/driver-cache.sh" "$tgt" "$tree" "$installer" "$conf"' "$ROOT/iso/make-image.sh"

printf 'driver cache: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
