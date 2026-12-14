#!/usr/bin/env bash
# Simurvan's broadcom-wl-dkms recipe (ADR 0071), short of building it
# (makepkg and DKMS need Arch and kernel headers: the Broadcom wl workflow,
# tests/broadcom_wl_build.sh):
#
# - it is Arch's 6.30.223.271-50: the same version, the same 23 patches and
#   two files at the b2sums Arch pinned (written here, so a changed byte in
#   any of them fails), Arch's prepare() and package(), Broadcom's tarball;
# - one patch more, 024-linux704.patch, last in the order, every line it
#   adds or removes under a LINUX_VERSION_CODE test for 7.4 (so older
#   kernels compile Arch's source), and it is the one another distribution took;
# - the version the hardware table's broadcom-wl row names, x86_64 only,
#   and nothing publishes or installs it yet (repo.conf, the table).
#
# Needs bash, coreutils (b2sum), grep, sed.
# shellcheck disable=SC2016  # literal $ in the patterns and bash -c bodies
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
P=$ROOT/packaging/broadcom-wl-dkms
TABLE=$ROOT/system/usr/share/simurvan/config/hardware.toml
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 20 <<<"$out")"
    fi
}
fails() { ! "$@"; }
# shellcheck disable=SC2016
var() { bash -c 'source "$1/PKGBUILD" >/dev/null; eval "printf \"%s\n\" \"\${$2[@]}\""' _ "$P" "$1"; }

check "PKGBUILD parses" bash -n "$P/PKGBUILD"
check "the .install parses" bash -n "$P/broadcom-wl-dkms.install"
check "Arch's version, pkgrel 50.1" test "$(var pkgver)-$(var pkgrel)" = 6.30.223.271-50.1
check "x86_64 only" test "$(var arch)" = x86_64
check "the table's row is on Arch's -50" grep -qF 'Arch broadcom-wl-dkms 6.30.223.271-50 on snapshot' "$TABLE"

# Arch's sources at the b2sums of Arch's PKGBUILD for 6.30.223.271-50
# (gitlab.archlinux.org/archlinux/packaging/packages/broadcom-wl-dkms,
# commit 281691ac02), then the one Simurvan adds.
arch_sums=(
    'broadcom-wl-dkms.conf 7c4eaa825a37358509a08e5105665eeabc9f097945b6fa163cd5722b00638da5889f5466bd2c5f1b01172f2d0c9fb195f6e18329f2880adb2774406684cbc4c0'
    'dkms.conf.in 2d9d5cf410b74c9eb9238a469ff04cd3c4223716c51fa6431abb36c3d31e13ce2bea7179df392e92c23e615ee9d4f34ff156aefa2ea9bf6a2754b2079fcad5db'
    '001-null-pointer-fix.patch 038150b9a50025dbd3c81d09755956216b83c0b54db29dc4bfbc3b46bd67cf4640ad643d69ba7f8d486f52cedeb00929b97e02152e72404e6126a05855f97d6f'
    '002-rdtscl.patch bbc80e1ac01683ccc2d940212347fc11c74bdc252d492ca79a292015ac25df6a153ac97cb6c0f0a8d51c1c33d5dc0de4fdd61b1958499b946dc817d29646b72f'
    '003-linux407.patch ecf3eb75f8eb3331b0a36b39851536de43cffd3b303db9e9f4fe6fe55d463c3343aba17a99668448427764a719e15e3e862d6a3dc0bc61cb68da9934fb427c6f'
    '004-linux408.patch 7e091ac44616ea4cfa80b3a5563f4c6a235d2431b911f6bc52074a76b2c1d609dc546430f048abf042f862907f573c6b1dfa24c8c424aeefe73ff13ae3f34900'
    '005-debian-fix-kernel-warnings.patch 3b65cccde7ed80bd88bf945cca6b71fca9eccc4a910666dad4df56a24471535e1d6007e1ea24567002c927357b525683b02c6a7ad2986aca738fc81ab736219f'
    '006-linux411.patch 28ef5e50fa11fc15b409f3b3ee42aaf329756354ba8b7923d1b27939a6b21bd64b72a4adfb2eeff3c48bb8c4c1bc4294e8fd7744b83768974bf5d0592e20c148'
    '007-linux412.patch 06035b1bca121c72b5e6bf120df644d5496d6020cf8537ec83917bb0f5b5a0a25129730f46201da2cc61e48cbcf4e9d3ed7757f3223e1d3b6e29b531c4c8fabb'
    '008-linux415.patch 091e1da266ebaa0d429663facf3e81c849fe900c446e1c270ba23b65c15a99efeb1ae6c20905dfcc21b5f4bc3f91b32eb3b7bc9841f2a23508c71312403af774'
    '009-fix_mac_profile_discrepancy.patch 7c8012fa51592a3fca6dfde7a7a9c6dd37eb6c406d3f8695927e32c9e714c3faa23295b116a6cd97ec0403b123747b9095883bd7e3abe6c1888c3c9a4630f9f4'
    '010-linux506.patch 21f7fc163ffcf6857f3a21a8519a42600fd6b3658d14b32191ef1142c817c10c8dc691a3bc39228927ac29d7b7ac5c3a62eb786853046bacb9cc74efb51b6cb0'
    '011-linux509.patch c1f522f6554a7bfe0f7b789b042ada14316ecc87bc196c83bec95f684152f323a4c31f60ff26843e36338b8c7949bf36719a5c8afa439ff71f7c74dae4c755b6'
    '012-linux517.patch d84d08161530bb9f05f627ec798a0897643869ea9b80781ae9eee85b072922c52e5127e55f04265c53fcfedc4e9da166eb3bb9f9fc2e139d62517ec54c2f45bb'
    '013-linux518.patch e5ae3570dc2f27105c50e6dec807c1f4f1a2824995e0951e7ff405114d519e4f33992d8d2ea2c2d4fc3f9271d57f89bfb5b6b5c79af2c89492209a86ad673456'
    '014-linux414.patch 0b1075bd59e8046969052ceb9cbe305ac2373b5d1600701ffcffb5219d3765ef5d15465c3aff63bbc547ed4f663dc4816d1b4fa09176d6c78828e488a9a863c4'
    '015-linux600.patch 7d4dfe48577456436d0932bd1eca78fc1f0a952e141f13641b93bb24161a9f6847152966631cc05a6d707f9cf8adbded55a19aeaa2c15c963fffb5db9eff9f63'
    '016-linux601.patch ca3aa742339bbe767916c8e2b62ec0b96e0e3f9b74bde55737fb98b7d71e97ecf7bf772fa9c4e8a50a4e8d821eeb8638d8d060c8e01de1a6fc7df58167459c38'
    '017-linux612.patch 89a234cfbe2ddf3c938fc33b846c29cbf67907919bc3b103405b4e020bbaeb615ad0fc884ec314b17ca9c3ac63256dea2387851383934b7483cfca67dccbed17'
    '018-linux613.patch 03e42e33a1fa2a1b64f36cd38f83ca431aa9d3914d52015bac6e4717071938e05c69c53f644653823a4a2a2278243a4d8564477597e8cae28bdb017615b4b102'
    '019-linux614.patch bf7b311155338d9bd2ea087aa24b5601f3ca291c2aaf6509ad6c196f956f8d8311487a30965eb1db562f6caa3fddb2537e4246519582ceb0ca4e8d07ac4027ee'
    '020-linux615.patch 437331014f32b0359f9a2158bbc76f784a5c2ffa1a40896650208ceec59444d806a2b03e9b93b53647dd4898f1f50b3559b05ebda6d1812a2bf032f83d485718'
    '021-linux617.patch baca8629fbe97fc784b1b79cd454a06fa1a30d246f9263be6296a12d277f688e712a5b74e7a2d1c3d0b283f380434bdbf90495d307537e04cf0cdea600e60c67'
    '022-linux701.patch 747c62eb4b1da55138defd91a427963e4e9f007894b459f07e2741fd32fc330d22414a5bca2eea5ee858d0bdffb53e980550396c0ed94d52c5ebca514a151c08'
    '023-linux702.patch 392869ceef508c47f5fcc548fd17dd318d0e81f4d143099a3606e3b5a3f9344f7bb3aafb7447fc9fd2544693fa65e8155af7368908e08bfdaa05a0e73553b43b'
    '024-linux704.patch c68f62bafec7f653a907eb9f8b112c34d70063fd8f8b7e6022d142e73d8f1050fc33e9b4018d3e948ebbcd1e84bfae0e03341ef2984038cde4a331e78a998d76'
)
broadcom_tar='https://docs.broadcom.com/docs-and-downloads/docs/linux_sta/hybrid-v35_64-nodebug-pcoem-6_30_223_271.tar.gz'
broadcom_sum=e9d01c1a1a63c07f720e3ee53ee3ef634ab12694135300cb0ce47ade0e9e0084967a0b6df64d983e8184240eb3defb128f650bddb7727e901d50315307f3398a

mapfile -t src < <(var source)
mapfile -t sums < <(var b2sums)
check "one b2sum per source" test "${#src[@]}" = "${#sums[@]}"
check "Arch's 25 files, 024, Broadcom's tarball, in this order" test "${#src[@]}" = $((${#arch_sums[@]} + 1))
for i in "${!arch_sums[@]}"; do
    read -r name sum <<<"${arch_sums[$i]}"
    check "source $((i + 1)) is $name" test "${src[$i]:-}" = "$name"
    check "$name: the recipe pins its b2sum" test "${sums[$i]:-}" = "$sum"
    check "$name: the file has it" test "$(b2sum <"$P/$name" | cut -d' ' -f1)" = "$sum"
done
check "Broadcom's tarball, last" test "${src[-1]:-}" = "$broadcom_tar"
check "Broadcom's tarball at Arch's b2sum" test "${sums[-1]:-}" = "$broadcom_sum"
check "no file in the recipe's directory it does not name" bash -c '
    cd "$1" && for f in *; do
        case $f in PKGBUILD | broadcom-wl-dkms.install) continue ;; esac
        grep -qF -- "$f" PKGBUILD || { echo "unnamed: $f"; exit 1; }
    done' _ "$P"

# prepare() and package() are Arch's: patches in source order, then Arch's
# two sed edits; DKMS source under /usr/src, the blob and the blacklist.
body=$(sed -n '/^prepare() {/,$p' "$P/PKGBUILD")
check "prepare applies every patch in source order" grep -qF 'patch -Np1 --no-backup-if-mismatch < "./$src"' <<<"$body"
check "the interface is wlan, as Arch names it" grep -qF "/BRCM_WLAN_IFNAME/s/eth/wlan/" <<<"$body"
check "the blob from /usr/lib/broadcom-wl-dkms" grep -qF 's|\$(src)/lib|/usr/lib/$pkgname|' <<<"$body"
check "DKMS source in /usr/src/broadcom-wl-<ver>" grep -qF 'local dest="$pkgdir/usr/src/${pkgname/-dkms/}-$pkgver"' <<<"$body"
check "dkms.conf builds wl" grep -qx 'BUILT_MODULE_NAME\[0\]="wl"' "$P/dkms.conf.in"

# 024: Joan Bruguera's patch for 7.4, as another distribution took it (48-linux74.patch in
# broadcom-sta 6.30.223.271-33: the same hunks under amd64/).
p=$P/024-linux704.patch
check "024 is Joan Bruguera's 7.4 patch" grep -qF 'Subject: [PATCH] Tentative patch for broadcom-wl 6.30.223.271 driver for Linux 7.4-rc1' "$p"
check "024 touches wl_linux.c and wl_cfg80211_hybrid.c only" test "$(grep -c '^diff --git' "$p")" = 2
check "024 changes the ioctl and the key callbacks only" bash -c '
    grep "^+++ " "$1" | grep -vE "^\+\+\+ b/src/wl/sys/(wl_linux|wl_cfg80211_hybrid)\.c$" && exit 1
    exit 0' _ "$p"
# Every line 024 adds sits under a 7.4 test: in wl_cfg80211_hybrid.c four
# `#if >= 7.4` each with Arch's 7.1 code moved to an `#elif`, in
# wl_linux.c two `#if < 7.4` around the ioctl, each closed. (The b2sum
# above pins the bytes; this says what they are.)
check "024: four #if >= 7.4, each turning Arch's 7.1 test into #elif" bash -c '
    test "$(grep -cx "+#if LINUX_VERSION_CODE >= KERNEL_VERSION(7, 4, 0)" "$1")" = 4 &&
    test "$(grep -cx "+#elif LINUX_VERSION_CODE >= KERNEL_VERSION(7, 1, 0)" "$1")" = 4' _ "$p"
check "024: the ioctl kept below 7.4, twice, each closed" bash -c '
    test "$(grep -cx "+#if LINUX_VERSION_CODE < KERNEL_VERSION(7, 4, 0)" "$1")" = 2 &&
    test "$(grep -cx "+#endif" "$1")" = 2 &&
    test "$(grep -c "^+[[:space:]]*\.ndo_do_ioctl" "$1")" = 0' _ "$p"
check "024 removes only the 7.1 tests it turns into #elif" bash -c '
    test "$(grep -c "^-" "$1" | tr -d " ")" -ge 1
    ! grep "^-[^-]" "$1" | grep -vx "-#if LINUX_VERSION_CODE >= KERNEL_VERSION(7, 1, 0)"' _ "$p"

# Published nowhere, installed by no row yet (ADR 0071 decision 2).
check "not in [simurvan-nonfree]'s packages" fails grep -qE '^NONFREE_PACKAGES=.*broadcom' "$ROOT/packaging/repo.conf"
check "not named as nonfree by any row" fails grep -qE '^nonfree = .*broadcom' "$TABLE"
check "not built by default" grep -qx 'pkgs=(simurvan simurvan-keyring simurvan-snapshot)' "$ROOT/packaging/build-packages.sh"
check "build-packages.sh builds it on --only broadcom-wl-dkms" grep -qF 'broadcom-wl-dkms) BROADCOMWL=1 ;;' "$ROOT/packaging/build-packages.sh"

echo "broadcom_wl_test: $PASS passed, $FAIL failed"
((FAIL == 0))
