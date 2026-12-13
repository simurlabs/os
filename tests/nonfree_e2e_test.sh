#!/usr/bin/env bash
# The ISO E2E's check of the NVIDIA paths on the installed system
# (tests/e2e/nonfree-lib.sh, iso-guest.sh after the real update; R1, ADR
# 0043) against a stand-in pacman, before a VM runs it:
#
# - [simurvan-nonfree] is synced with the installer's own section
#   (pacman-repo.sh --print-nonfree: signatures required), into a copy of
#   pacman's database, never the system's;
# - it must offer every package of NONFREE_PACKAGES;
# - the Maxwell, Pascal, Volta row resolves onto the system with its
#   nonfree packages from [simurvan-nonfree] when the modules are for the
#   system's linux, and is said (not failed) when they are for another;
# - the Turing-and-newer row resolves from the snapshot;
# - a sync that fails, a package missing, a nonfree package from another
#   repository, a row pacman refuses: each is a failure;
# - each row's packages are read from the real table as the installer
#   reads them; iso-guest.sh and the runner wire it in;
# - the test-only transport (a fourth argument; iso-guest.sh's
#   repo_frozen_conf, tests/e2e/repo-frozen-lib.sh) moves the section's
#   server to the run's frozen copy before pacman reads it, the signature
#   levels kept; one that fails is a failure, and nothing is synced.
#
# Needs bash, coreutils, python3 (tomllib); no root, no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TABLE=$ROOT/system/usr/share/simurvan/config/hardware.toml
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 12 <<<"$out")"
    fi
}

W=$(mktemp -d)
trap 'rm -rf -- "$W"' EXIT
mkdir -p "$W/bin" "$W/var/lib/pacman/local/linux-7.3.6.arch1-1"
printf '[options]\nArchitecture = x86_64\n\n[core]\nServer = file:///none\n' >"$W/pacman.conf"

# pacman: -Q linux (FAKE_ILINUX), -Sy (FAKE_SY_FAIL), -Slq, -Si nvidia-580xx
# (FAKE_MLINUX), -Sp (FAKE_SP_FAIL, FAKE_WRONG_REPO names a nonfree package
# served from extra). Every call with --config is logged with its dbpath.
cat >"$W/bin/pacman" <<'S'
#!/usr/bin/env bash
op='' conf='' db='' fmt='' pkgs=()
while (($#)); do
    case $1 in
        --config) conf=$2; shift 2; continue ;;
        --dbpath) db=$2; shift 2; continue ;;
        --print-format) fmt=$2; shift 2; continue ;;
        -Q | -Sy | -Slq | -Si | -Sp) op=$1 ;;
        --disable-sandbox | --) ;;
        *) pkgs+=("$1") ;;
    esac
    shift
done
[[ -n $conf ]] && echo "$op db=$db" >>"$FAKE/calls"
case $op in
    -Q) echo "linux ${FAKE_ILINUX:-7.3.6.arch1-1}" ;;
    -Sy) [[ -z ${FAKE_SY_FAIL:-} ]] || { echo "error: simurvan-nonfree: signature from \"x\" is unknown trust" >&2; exit 1; }
         cp "$conf" "$FAKE/sy.conf"
         sed -n '/^\[simurvan-nonfree\]$/,/^$/p' "$conf" | grep -qx 'SigLevel = Required DatabaseRequired' || { echo "no signed section" >&2; exit 1; }
         [[ -d $db/local ]] || { echo "no local copy" >&2; exit 1; } ;;
    -Slq) printf '%s\n' nvidia-580xx nvidia-580xx-utils | grep -vx "${FAKE_MISSING:-none}" ;;
    -Si) printf 'Name            : nvidia-580xx\nDepends On      : linux=%s  nvidia-580xx-utils=580.196.07\n' "${FAKE_MLINUX:-7.3.6.arch1-1}" ;;
    -Sp) [[ " ${pkgs[*]} " == *" ${FAKE_SP_FAIL:-none} "* ]] && { echo "error: failed to prepare transaction (conflicting dependencies)" >&2; exit 1; }
         for p in "${pkgs[@]}"; do
             r=extra
             [[ $p == nvidia-580xx* && $p != "${FAKE_WRONG_REPO:-none}" ]] && r=simurvan-nonfree
             case $fmt in '%r %n') echo "$r $p" ;; *) echo "$p" ;; esac
         done
         echo "$( [[ $fmt == '%r %n' ]] && echo 'extra ')egl-wayland" ;;
esac
S
chmod +x "$W/bin/pacman"

# run [VAR=VALUE...]: the lib as iso-guest.sh calls it; prints PASS/FAIL lines.
run() {
    # shellcheck disable=SC2016  # expanded by the inner bash
    env "$@" PATH="$W/bin:$PATH" FAKE="$W" ROOT="$ROOT" SIMURVAN_MACHINE=x86_64 \
        NONFREE_E2E_PACMAN_CONF="$W/pacman.conf" NONFREE_E2E_DBPATH="$W/var/lib/pacman" \
        bash -c '
            pass() { echo "PASS $1"; }
            fail() { echo "FAIL $1: ${2:-}"; }
            source "$1/tests/e2e/nonfree-lib.sh"
            source "$1/tests/e2e/repo-frozen-lib.sh"
            repo_frozen_conf() { e2e_repo_frozen "$1" "$ROOT/packaging/repo.conf"; }
            broken_transport() { echo "cannot move the servers" >&2; return 1; }
            nonfree_paths "$1/packaging/repo.conf" "$1/packaging/pacman-repo.sh" "$1/system/usr/share/simurvan/config/hardware.toml" ${TRANSPORT:-}
        ' _ "$ROOT"
}

: >"$W/calls"
run >"$W/out" 2>&1
check "the kernel matches: four passes, no failure" bash -c "[[ \$(grep -c '^PASS' '$W/out') == 4 ]] && ! grep -q '^FAIL' '$W/out'"
check "[simurvan-nonfree] synced with the installer's signed section" grep -q '^PASS \[simurvan-nonfree\] synced on the installed system' "$W/out"
check "into a copy of pacman's database, never the system's" bash -c "grep '^-Sy' '$W/calls' | grep -q 'db=/tmp/nonfree-e2e\.' && ! grep -q 'db=$W/var/lib/pacman' '$W/calls'"
check "it offers both packages" grep -q '^PASS \[simurvan-nonfree\] offers nvidia-580xx nvidia-580xx-utils' "$W/out"
check "the 580 row resolves, the driver from [simurvan-nonfree]" grep -q '^PASS the Maxwell, Pascal, Volta row resolves onto this system (linux 7.3.6.arch1-1): nvidia-580xx nvidia-580xx-utils libva-nvidia-driver, the driver from \[simurvan-nonfree\]' "$W/out"
check "the open row resolves from the snapshot" grep -q '^PASS the Turing-and-newer row resolves onto this system from the snapshot: libva-nvidia-driver nvidia-open nvidia-utils' "$W/out"
check "the copy is removed" bash -c "d=\$(sed -n 's/^-Sy db=//p' '$W/calls' | head -n1); [[ -n \$d && ! -e \${d%/db} ]]"

run FAKE_MLINUX=7.3.5.arch1-1 >"$W/out" 2>&1
check "modules for another linux: said, not failed" bash -c "grep -q \"^PASS \[simurvan-nonfree\]'s modules are for linux 7.3.5.arch1-1, this system has 7.3.6.arch1-1\" '$W/out' && ! grep -q '^FAIL' '$W/out'"
run FAKE_SY_FAIL=1 >"$W/out" 2>&1
check "a sync that fails (signature) is a failure, and stops there" bash -c "grep -q '^FAIL \[simurvan-nonfree\] sync: error: simurvan-nonfree: signature' '$W/out' && [[ \$(grep -c . '$W/out') == 1 ]]"
run FAKE_MISSING=nvidia-580xx-utils >"$W/out" 2>&1
check "a package missing is a failure" grep -q '^FAIL \[simurvan-nonfree\] contents' "$W/out"
run FAKE_WRONG_REPO=nvidia-580xx-utils >"$W/out" 2>&1
check "a nonfree package from another repository is a failure" grep -q "^FAIL nvidia 580 row's repository: not from \[simurvan-nonfree\]: nvidia-580xx-utils" "$W/out"
run FAKE_SP_FAIL=nvidia-580xx >"$W/out" 2>&1
check "pacman refusing the 580 row is a failure" grep -q '^FAIL nvidia 580 row on this system: .*conflicting dependencies' "$W/out"
run FAKE_SP_FAIL=nvidia-open >"$W/out" 2>&1
check "pacman refusing the open row is a failure" grep -q '^FAIL nvidia open row on this system: .*conflicting dependencies' "$W/out"

# The test-only transport: the section pacman reads names the frozen copy
# (and no live host), still signature-checked.
NF_URL=$(bash -c 'source "$1"; printf "%s/%s%s" "$REPO_URL" "$REPO_CHANNEL" "$NONFREE_SUFFIX"' _ "$ROOT/packaging/repo.conf")
NF_FROZEN=$(bash -c 'source "$1"; source "$2"; printf "%s/%s%s" "$E2E_REPO_FROZEN" "$REPO_CHANNEL" "$NONFREE_SUFFIX"' _ "$ROOT/packaging/repo.conf" "$ROOT/tests/e2e/repo-frozen-lib.sh")
rm -f "$W/sy.conf"
run >"$W/out" 2>&1
check "without a transport the section names the live server" grep -qxF "Server = $NF_URL" "$W/sy.conf"
rm -f "$W/sy.conf"
run TRANSPORT=repo_frozen_conf >"$W/out" 2>&1
check "with iso-guest.sh's transport: four passes, no failure" bash -c "[[ \$(grep -c '^PASS' '$W/out') == 4 ]] && ! grep -q '^FAIL' '$W/out'"
check "with it, [simurvan-nonfree] is read from the frozen copy alone, signatures required" bash -c "
    sec=\$(sed -n '/^\[simurvan-nonfree\]\$/,/^\$/p' '$W/sy.conf')
    [[ \$(grep '^Server' <<<\"\$sec\") == 'Server = $NF_FROZEN' ]] && grep -qx 'SigLevel = Required DatabaseRequired' <<<\"\$sec\" &&
        ! grep -qF '$NF_URL' '$W/sy.conf'"
rm -f "$W/sy.conf"
run TRANSPORT=broken_transport >"$W/out" 2>&1
check "a transport that fails is a failure, and nothing is synced" bash -c "grep -q '^FAIL nvidia paths: broken_transport: cannot move the servers' '$W/out' && [[ \$(grep -c . '$W/out') == 1 && ! -e '$W/sy.conf' ]]"

# Each row's packages as the table gives them (the installer reads TOML).
for id in nvidia-maxwell-pascal-volta nvidia-turing-and-newer nvidia-hybrid amd-gpu; do
    want=$(python3 - "$TABLE" "$id" <<'PY'
import sys, tomllib
r = next(r for r in tomllib.load(open(sys.argv[1], "rb"))["row"] if r["id"] == sys.argv[2])
print(" ".join(sorted(r.get("packages", []) + r.get("nonfree", []))))
PY
)
    got=$(bash -c 'source "$1"; nonfree_row_packages "$2" "$3"' _ "$ROOT/tests/e2e/nonfree-lib.sh" "$TABLE" "$id" | sort | xargs)
    check "row $id's packages read as the table gives them ($want)" test "$got" = "$want"
done
check "the 580 row names both nonfree packages" bash -c "source '$ROOT/tests/e2e/nonfree-lib.sh'; [[ \$(nonfree_row_packages '$TABLE' nvidia-maxwell-pascal-volta | grep -c '^nvidia-580xx') == 2 ]]"

# Wiring: the guest sources it and runs it after the real update; the
# runner ships it. The patterns are the literal lines.
# shellcheck disable=SC2016
check "iso-guest.sh sources nonfree-lib.sh" grep -q 'source "$(dirname -- "${BASH_SOURCE\[0\]}")/nonfree-lib.sh"' "$ROOT/tests/e2e/iso-guest.sh"
check "iso-guest.sh runs it right after repo_synced, with the installed files and the frozen copy" bash -c "grep -A1 '^    repo_synced\$' '$ROOT/tests/e2e/iso-guest.sh' | grep -qx '    nonfree_paths /root/e2e/repo.conf /usr/share/simurvan/bin/pacman-repo /usr/share/simurvan/config/hardware.toml repo_frozen_conf'"
# shellcheck disable=SC2016
check "iso-guest.sh's transport is the frozen copy's, on the test's repo.conf" grep -qx 'repo_frozen_conf() { e2e_repo_frozen "$1" /root/e2e/repo.conf; }' "$ROOT/tests/e2e/iso-guest.sh"
# shellcheck disable=SC2016
check "the runner ships it to the guest" grep -q 'install -m644 "$HERE/nonfree-lib.sh" "$WORK/www/guest/nonfree-lib.sh"' "$ROOT/tests/e2e/iso-x86_64.sh"
# shellcheck disable=SC2016
check "the package installs pacman-repo.sh where the guest calls it" grep -q '"$ROOT/packaging/pacman-repo.sh" "$share/bin/pacman-repo"' "$ROOT/packaging/stage.sh"

printf 'nonfree e2e: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
