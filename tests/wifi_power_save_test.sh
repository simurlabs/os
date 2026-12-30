#!/usr/bin/env bash
# simurvan:lane arch
# ADR 0308: Wi-Fi power save is off unless a connection asks for it.
#  1. The installed system: NetworkManager's own parser (--print-config,
#     with only our vendor file) gives wifi.powersave=2 (off), the global
#     default every connection left at 0 (default) takes. Our file is in
#     the vendor directory, so a file in /etc/NetworkManager/conf.d still
#     overrides it; a connection's own powersave is untouched by design.
#  2. The package installs it there (packaging/stage.sh ships system/).
#  3. The live system: iwd disables power save for every driver.
# Needs bash and python3; NetworkManager for (1), else that part fails
# (SIMURVAN_NM_OPTIONAL=1 skips it where NetworkManager cannot be had).
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# Read inside the checks (eval).
# shellcheck disable=SC2034
CONF=system/usr/lib/NetworkManager/conf.d/50-simurvan-wifi-power-save.conf
# shellcheck disable=SC2034
CHECK=system/usr/lib/NetworkManager/conf.d/50-simurvan-connectivity.conf
# shellcheck disable=SC2034
IWD=iso/profile/airootfs/etc/iwd/main.conf
pass=0 fail=0
ok() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $1"; fi; }

ok "the vendor file is in NetworkManager's system configuration directory" "[[ -f \$ROOT/\$CONF ]]"
ok "the package ships everything under system/ to the same path" \
    "grep -qF 'cd \"\$ROOT/system\" && find . -type f -print0' \"\$ROOT/packaging/stage.sh\""

nm=$(command -v NetworkManager || true)
if [[ -z $nm && ${SIMURVAN_NM_OPTIONAL:-0} == 1 ]]; then
    echo "skip NetworkManager's own parser (not installed)"
elif [[ -z $nm ]]; then
    fail=$((fail + 1)); echo "FAIL NetworkManager is needed to read the file as NetworkManager does"
else
    work=$(mktemp -d "${TMPDIR:-/tmp}/wifi-ps.XXXXXX")
    trap 'rm -rf -- "$work"' EXIT
    mkdir -p "$work/sys" "$work/etc"
    : >"$work/NetworkManager.conf"
    [[ -f $ROOT/$CONF ]] && cp -- "$ROOT/$CONF" "$work/sys/"
    printed() {
        "$nm" --print-config --config="$work/NetworkManager.conf" --config-dir="$work/etc" \
            --system-config-dir="$work/sys" --intern-config="$work/intern.conf" 2>&1
    }
    # The value NetworkManager takes for [connection] wifi.powersave.
    value() { printed | awk '/^\[/{s=$0} s=="[connection]" && /^wifi.powersave=/{sub(/^wifi.powersave=/,""); print}'; }
    ok "NetworkManager reads power save off (2) from it" "[[ \$(value) == 2 ]]"
    ok "NetworkManager reads it from our file" "printed | head -n1 | grep -qF '50-simurvan-wifi-power-save.conf'"
    printf '[connection]\nwifi.powersave = 3\n' >"$work/etc/90-mine.conf"
    ok "a file in /etc/NetworkManager/conf.d still overrides it" "[[ \$(value) == 3 ]]"
    # ADR 0331: the connectivity check on, every 300 s, at the address the
    # network package ships (a stand-in here); none of ours is written.
    rm -f -- "$work/etc/90-mine.conf"
    printf '[connectivity]\nuri=http://check.example/nm.txt\n' >"$work/sys/20-connectivity.conf"
    [[ -f $ROOT/$CHECK ]] && cp -- "$ROOT/$CHECK" "$work/sys/"
    conn() { printed | awk -v k="$1" '/^\[/{s=$0} s=="[connectivity]" && index($0, k"=")==1 {sub(/^[^=]*=/,""); print}'; }
    ok "ADR 0331: NetworkManager reads the check on, every 300 s, at the package's address" \
        "[[ \$(conn enabled) == true && \$(conn interval) == 300 && \$(conn uri) == http://check.example/nm.txt ]]"
fi

ok "iwd on the live system disables power save for every driver" "python3 - \"\$ROOT/\$IWD\" <<'PY'
import configparser, sys
c = configparser.ConfigParser(interpolation=None)
c.optionxform = str
if not c.read(sys.argv[1]):
    sys.exit(1)
sys.exit(0 if c.get('DriverQuirks', 'PowerSaveDisable', fallback='') == '*' else 1)
PY"
ok "the ISO copies the profile's airootfs over the base profile" \
    "grep -qF 'cp -rT \"\$ROOT/iso/profile/airootfs\" \"\$P/airootfs\"' \"\$ROOT/iso/build.sh\""

echo "wifi power save: $pass passed, $fail failed"
((fail == 0))
