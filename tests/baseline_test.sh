#!/usr/bin/env bash
# Every machine is the same machine (ADR 0222): installer/install.sh, the
# ISO's installer (simurvan-install-core) and `simurvan update` apply one
# set of data, never three copies of it:
#  - install.sh's apply_baseline runs exactly the commands baseline.conf
#    asks for (each unit enabled, each file copied with its mode, the
#    masks, the firmware consent respected, an edited file kept);
#  - the ISO's installer and the update read the same file (compiled in,
#    and shipped), and nothing hardcodes a unit or file it lists;
#  - the simurvan package ships base.txt and baseline.conf.
# What leaves the base leaves every machine (ADR 0223):
#  - only what Simurvan installed leaves, marked as a dependency first and
#    removed with pacman -Rsu (never a cascade, never the person's);
#  - a replacement is one transaction; the dry run and the Updates panel
#    say what leaves; the same base set asks pacman nothing.
set -Euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT
export NO_COLOR=1
export SIMURVAN_ROOT="$TMP/root"
export SIMURVAN_STATE_DIR="$TMP/state"
# shellcheck source=../installer/install.sh
source "$ROOT_DIR/installer/install.sh"
set +e
trap - ERR

PASS=0 FAIL=0
check() { # check <description> <want> <got>
    if [[ $2 == "$3" ]]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL: %s\n--- want\n%s\n--- got\n%s\n' "$1" "$2" "$3"
    fi
}
ok() { # ok <description> <command...>
    local d=$1
    shift
    if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$d"; fi
}

CONF=$ROOT_DIR/system/usr/share/simurvan/baseline.conf

# What baseline.conf asks for, read by python, not by install.sh's awk:
# the enables, the copies, then one mask of everything to mask (consent
# yes leaves the mask-until-consent units out).
expected() { # expected <consent yes|no> [kept target]
    python3 - "$CONF" "$1" "${2:-}" <<'PY'
import sys
conf, consent, kept = sys.argv[1], sys.argv[2] == "yes", sys.argv[3]
lines = [l.split("#")[0].split() for l in open(conf)]
lines = [l for l in lines if l]
out = [f"sudo systemctl enable {l[1]}" for l in lines if l[0] == "enable"]
out += [f"sudo install -m {l[1]} {l[2]} {l[3]}" for l in lines if l[0] == "config" and l[3] != kept]
masks = [l[1] for l in lines if l[0] == "mask-until-consent" and not consent] + [l[1] for l in lines if l[0] == "mask"]
if masks:
    out.append("sudo systemctl mask " + " ".join(masks))
print("\n".join(out))
PY
}

run() { printf '%s\n' "$*"; }
log_dim() { :; }
log_warn() { :; }

mkdir -p "$SIMURVAN_ROOT"
check "install.sh applies baseline.conf as written" "$(expected no)" "$(apply_baseline)"

mkdir -p "$SIMURVAN_ROOT/etc/simurvan"
printf '# answer\nyes\n' >"$SIMURVAN_ROOT/etc/simurvan/firmware-consent"
check "with firmware updates on, install.sh does not mask fwupd-refresh.timer again" "$(expected yes)" "$(apply_baseline)"
rm -f "$SIMURVAN_ROOT/etc/simurvan/firmware-consent"

# A file Simurvan placed before (the record names it) and the person
# since edited: kept. One never placed by Simurvan is copied.
mkdir -p "$SIMURVAN_ROOT/etc/fwupd" "$SIMURVAN_ROOT/var/lib/simurvan" "$SIMURVAN_ROOT/usr/share/simurvan/fwupd"
cp "$ROOT_DIR/system/usr/share/simurvan/fwupd/fwupd.conf" "$SIMURVAN_ROOT/usr/share/simurvan/fwupd/fwupd.conf"
printf '[fwupd]\nP2pPolicy=metadata\n' >"$SIMURVAN_ROOT/etc/fwupd/fwupd.conf"
check "a file not yet placed by Simurvan is copied" "$(expected no)" "$(apply_baseline)"
printf '{"version":1,"configs":{"/etc/fwupd/fwupd.conf":"0"}}\n' >"$SIMURVAN_ROOT/var/lib/simurvan/baseline.json"
check "a file Simurvan placed and the person edited is kept" "$(expected no /etc/fwupd/fwupd.conf)" "$(apply_baseline)"

ok "every line of baseline.conf is one of the four kinds" python3 - "$CONF" <<'PY'
import re, sys
for l in open(sys.argv[1]):
    w = l.split("#")[0].split()
    if not w:
        continue
    assert (w[0] in ("enable", "mask", "mask-until-consent") and len(w) == 2 and re.fullmatch(r"[A-Za-z0-9@._-]+\.(service|timer|socket|path)", w[1])) or \
        (w[0] == "config" and len(w) == 4 and re.fullmatch(r"0[0-7]{3}", w[1]) and w[2].startswith("/usr/share/simurvan/") and w[3].startswith("/etc/")), l
PY

steps=$ROOT_DIR/crates/simurvan-install-core/src/steps.rs
inst=$ROOT_DIR/installer/install.sh
lib=$ROOT_DIR/crates/simurvan-system/src/baseline.rs
ok "the ISO's installer enables, copies and masks from baseline.conf" \
    grep -q 'baseline::enabled(&baseline)' "$steps"
ok "  … its copies" grep -q 'baseline::configs(&baseline)' "$steps"
ok "  … its masks, with no consent asked yet" grep -q 'baseline::masked(&baseline, false)' "$steps"
ok "  … and writes what the machine has" grep -q 'baseline::install_record' "$steps"
# No unit or file of baseline.conf is spelled out in either installer's
# commands any more (comments may name them).
while read -r u; do
    ok "steps.rs does not hardcode $u" bash -c "! grep -v '^[[:space:]]*//' '$steps' | grep -qF '\"$u\"'"
    ok "install.sh does not hardcode $u" bash -c "! grep -v '^[[:space:]]*#' '$inst' | grep -qF -- '$u'"
done < <(awk '{ sub(/#.*/, "") } NF { print $NF }' "$CONF")
ok "the compiled-in lists are the repository's files" \
    grep -qF 'include_str!("../../../system/usr/share/simurvan/baseline.conf")' "$lib"
ok "  … base.txt too" grep -qF 'include_str!("../../../installer/packages/base.txt")' "$lib"
# shellcheck disable=SC2016 # stage.sh's own words, not expanded here
ok "the package ships base.txt where the update reads it" \
    grep -qF 'install -Dm644 -- "$ROOT/installer/packages/base.txt" "$share/packages/base.txt"' "$ROOT_DIR/packaging/stage.sh"
ok "  … at SHIPPED_BASE_TXT" grep -qF 'pub const SHIPPED_BASE_TXT: &str = "/usr/share/simurvan/packages/base.txt";' "$lib"
ok "baseline.conf ships from system/ (stage.sh copies every file there)" \
    grep -qF 'pub const SHIPPED_BASELINE: &str = "/usr/share/simurvan/baseline.conf";' "$lib"
ok "the update holds every machine to them" \
    grep -qF '"packages" => baseline::packages_status(m)' "$ROOT_DIR/crates/simurvan-system/src/state.rs"
ok "a whole upgrade brings missing base packages in its own transaction" \
    grep -qF 'crate::baseline::packages_to_add(m)' "$ROOT_DIR/crates/simurvan-system/src/update.rs"

sys=$ROOT_DIR/crates/simurvan-system/src
# shellcheck disable=SC2016 # Rust source, not expanded here
ok "0223: a leaving package is marked as a dependency first" grep -qF '"-D", "--asdeps", "--"' "$lib"
ok "  … then removed with -Rsu (only targets nothing needs, never explicit dependencies)" grep -qF '"-Rsu", "--noconfirm", "--"' "$lib"
ok "  … and never with a cascade anywhere in the update" \
    bash -c "! grep -rnE -- '\"-R[a-z]*c|--cascade' '$sys'"
ok "  … only what Simurvan installed (the record's placed set)" grep -qF 'rec.placed.iter().chain(&rec.demoted)' "$lib"
ok "  … the installer counts what it installed as Simurvan's" grep -qF 'rec.placed = rec.packages.clone();' "$lib"
ok "  … and so does an update's own transaction" grep -qF 'crate::baseline::intend(m, &base)' "$ROOT_DIR/crates/simurvan-system/src/update.rs"
ok "a replacement is one transaction that says yes to its conflict alone" grep -qF '"--ask=4"' "$lib"
ok "the same base set asks pacman nothing (the record's hash first)" grep -qF 'rec.shipped == shipped_hash(&s.packages, &s.lines)' "$lib"
ok "the dry run lists what leaves as NAME (dropped)" grep -qF 'pub const DROPPED: &str = "(dropped)";' "$ROOT_DIR/crates/simurvan-system/src/update.rs"
ok "  … and its JSON says dropped" grep -qF '"dropped": true' "$ROOT_DIR/crates/simurvan-cli/src/sys_cmds.rs"
ok "the Updates panel says it leaves" grep -qF 'leaves: no longer part of every Simurvan system' "$ROOT_DIR/shell/panels/pages/UpdatesPage.qml"

# The record's new keys read back in python as the update writes them: a
# record from before ADR 0223 (no placed, no shipped) places nothing, so
# nothing leaves a machine on a guess.
ok "a record without placed removes nothing" python3 - "$lib" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
for key in ("placed", "demoted", "placing", "shipped"):
    assert f'"{key}": self.{key}' in src, key
assert 'placed: set("placed")' in src
PY

# base.txt is resolved against the aarch64 copy (packaging/aarch64-snapshot.sh
# roots), and a published copy is never changed (ADR 0224): each of its
# names is in packaging/aarch64.lock or is one of our own packages
# (packaging/<name>/PKGBUILD). A package the copy lacks goes in BASE_TOOLS
# (crates/simurvan-system/src/baseline.rs) until a snapshot move locks it.
missing_aarch64() {
    local p
    while read -r p; do
        [[ -f $ROOT_DIR/packaging/$p/PKGBUILD ]] && continue
        awk -F'\t' -v p="$p" '$2 == p { f = 1 } END { exit !f }' "$ROOT_DIR/packaging/aarch64.lock" || printf '%s\n' "$p"
    done < <(sed -e 's/#.*//' -e 's/[[:space:]]//g' "$ROOT_DIR/installer/packages/base.txt" | grep -v '^$')
}
check "every base.txt package is in the aarch64 copy or is ours" "" "$(missing_aarch64)"
check "  … bash-completion, fwupd and pkgfile wait in BASE_TOOLS" "3" \
    "$(sed -n '/^pub const BASE_TOOLS/,/^];/p' "$lib" | grep -cE '^    "(bash-completion|fwupd|pkgfile)",')"
check "  … fzf in DEVELOPER" "1" "$(sed -n '/^pub const DEVELOPER/,/^];/p' "$lib" | grep -cxF '    "fzf",')"

# A Simurvan unit baseline.conf enables is one the simurvan package ships,
# so the update that brings the line brings the unit (ADR 0261).
unshipped_units() {
    local u
    while read -r u; do
        [[ -f $ROOT_DIR/system/usr/lib/systemd/system/$u ]] || printf '%s\n' "$u"
    done < <(awk '$1 == "enable" && $2 ~ /^simurvan-/ { print $2 }' "$CONF")
}
check "every simurvan unit baseline.conf enables ships in the package" "" "$(unshipped_units)"
ok "  … the automatic power profiles among them (ADR 0261)" grep -qx 'enable simurvan-power-auto.service' "$CONF"
# Enabled under multi-user.target, it must not be ordered after a unit that
# waits for that target (power-profiles-daemon): a boot cycle drops a job.
check "  … the power profiles unit is ordered after no unit of the daemon's" "" \
    "$(grep -E '^After=.*power-profiles-daemon' "$ROOT_DIR/system/usr/lib/systemd/system/simurvan-power-auto.service")"

# ADR 0291: powerprofilesctl imports gi (GObject); without python-gobject it
# fails, `simurvan status` reads no power mode and the Battery panel hides it.
ok "powerprofilesctl's GObject is installed with the daemon (ADR 0291)" \
    grep -qxF '    "python-gobject",' "$ROOT_DIR/crates/simurvan-system/src/baseline.rs"

printf 'baseline: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
