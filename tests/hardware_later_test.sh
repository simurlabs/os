#!/usr/bin/env bash
# The rows the install left for the first boot with a network (ADR 0045):
# bin/hardware-later and the desktop's bin/hardware-notice, against
# stand-ins for pacman, simurvan update, pacman-repo, systemctl and
# notify-send, with every failure injected: no network, the update failing,
# an update that says it worked but did not, [simurvan-nonfree] not on this
# channel, an unreadable record, the back-off and a new network cutting it
# short. Each run must end 0 (never a failed unit, never a failed boot),
# install nothing outside `simurvan update --add`, and leave a state
# doctor and the notice read. Needs bash, jq, coreutils; no root, no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
B=$ROOT/system/usr/share/simurvan/bin
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 12 <<<"$out")"
    fi
}
fails() { ! "$@"; }
has() { grep -qF -- "$2" "$W/$1"; }
hasnt() { ! grep -qF -- "$2" "$W/$1" 2>/dev/null; }
state() { grep -qx -- "$1" "$W/state"; }

W=$(mktemp -d)
trap 'rm -rf -- "$W"' EXIT
mkdir -p "$W/bin" "$W/net"

# pacman -Qq NAME: installed when NAME is a line of $W/installed.
cat >"$W/bin/pacman" <<'EOF'
#!/usr/bin/env bash
[[ $1 == -Qq ]] || { echo "pacman: unexpected $*" >&2; exit 2; }
shift; [[ $1 == -- ]] && shift
grep -qxF -- "$1" "$FAKE/installed"
EOF
# simurvan update --yes --add PKGS: FAKE_UPDATE ok (installs them), fail,
# or lie (says it worked, installs nothing). simurvan state: $FAKE/facts,
# as `simurvan state` prints them; simurvan update --yes --state-only:
# FAKE_STATE ok (every fact then holds), fail, or lie (changes nothing).
cat >"$W/bin/simurvan" <<'EOF'
#!/usr/bin/env bash
# simurvan hardware modules: $FAKE/modules, as it prints them (ADR 0068).
if [[ $* == "hardware modules" ]]; then
    cat -- "$FAKE/modules" 2>/dev/null
    exit 0
fi
if [[ $* == state ]]; then
    cat -- "$FAKE/facts" 2>/dev/null
    exit 0
fi
printf '%s\n' "$*" >>"$FAKE/simurvan.log"
if [[ $* == "update --yes --state-only" ]]; then
    case ${FAKE_STATE:-ok} in
        ok) sed -i -E 's/^([a-z]+ +)next update.*/\1holds/' "$FAKE/facts"; echo "Updated. Snapshots 7 (before) and 8 (after)." ;;
        lie) echo "Updated. Snapshots 7 (before) and 8 (after)." ;;
        *) echo "The update was undone; your system is as it was (snapshot 7)." >&2
           echo "  because: could not bring the machine's state up to date: mkinitcpio -P failed" >&2; exit 1 ;;
    esac
    exit 0
fi
[[ "$1 $2 $3" == "update --yes --add" ]] || { echo "simurvan: unexpected $*" >&2; exit 2; }
shift 3
case ${FAKE_UPDATE:-ok} in
    ok) printf '%s\n' "$@" >>"$FAKE/installed"; echo "update: done" ;;
    lie) echo "update: done" ;;
    *) echo "error: failed retrieving file 'nvidia-utils' from archive.archlinux.org : Could not resolve host"
       echo "simurvan update: the download failed; nothing changed" >&2; exit 1 ;;
esac
EOF
cat >"$W/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE/systemctl.log"
EOF
cat >"$W/bin/notify-send" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE/notify.log"
echo 7
EOF
cat >"$W/repo" <<'EOF'
#!/usr/bin/env bash
printf 'wanted=%s %s\n' "${SIMURVAN_NONFREE_WANTED:-0}" "$*" >>"$FAKE/repo.log"
if [[ ${SIMURVAN_NONFREE_WANTED:-0} == 1 && ${FAKE_REPO:-ok} != ok ]]; then
    echo "pacman-repo: [simurvan-nonfree] is wanted for the hardware plan (ADR 0045), but it is not published for the stable channel" >&2
    exit 1
fi
EOF
chmod +x "$W/bin"/* "$W/repo"

# The record: an Intel laptop with a Turing GPU whose NVIDIA row waits
# (not in the driver cache), and an applied row that must not be touched.
record() { # record [nonfree]
    local nv='"packages":["nvidia-open","nvidia-utils"],"nonfree":[]'
    [[ ${1:-} == nonfree ]] && nv='"packages":[],"nonfree":["nvidia-580xx","nvidia-580xx-utils"]'
    cat >"$W/record.json" <<EOF
{"format":4,"source":"image","rows":[
 {"row":"intel-gpu","status":"applied","later":false,"packages":["intel-media-driver"],"nonfree":[]},
 {"row":"nvidia","status":"pending","later":true,$nv},
 {"row":"own","status":"pending","later":false,"packages":["never-this"],"nonfree":[]}
],"later":[]}
EOF
}
net() { # net none | eth0 | wlan0
    printf 'Iface\tDestination\tGateway\n' >"$W/net/route"
    : >"$W/net/ipv6_route"
    [[ $1 == none ]] || printf '%s\t00000000\t0102A8C0\n' "$1" >>"$W/net/route"
    printf 'lo\t00000000\t00000000\n' >>"$W/net/route"
}
reset() {
    rm -f "$W"/*.log "$W/state"
    printf 'intel-media-driver\n' >"$W/installed"
}
L() { # run hardware-later at time $1
    env PATH="$W/bin:$PATH" FAKE="$W" SIMURVAN_HW_RECORD="$W/record.json" SIMURVAN_HW_STATE="$W/state" \
        SIMURVAN_HW_NET="$W/net" SIMURVAN_PACMAN_REPO="$W/repo" SIMURVAN_PACMAN_CONF="$W/pacman.conf" \
        SIMURVAN_HW_NOW="$1" bash "$B/hardware-later" >"$W/out" 2>&1
}

check "bin/hardware-later is executable" test -x "$B/hardware-later"
check "bin/hardware-notice is executable" test -x "$B/hardware-notice"

# ---- no network: waits, installs nothing, ends 0
reset; record; net none
check "no network: ends 0" L 1000
check "no network: waiting-network" state status=waiting-network
check "it names what waits" state 'packages=nvidia-open nvidia-utils'
check "nothing installed without a network" fails test -e "$W/simurvan.log"
check "the timer stays" fails test -e "$W/systemctl.log"
check "a row not left for later (own) is never installed" hasnt out never-this

# ---- a network, the update fails: back-off, then a new network cuts it short
net eth0
FAKE_UPDATE=fail; export FAKE_UPDATE
check "the update fails: ends 0" L 2000
check "failed, with pacman's reason" state "error=simurvan update: the download failed; nothing changed"
check "attempt 1, next try in 2 min" bash -c "grep -qx attempts=1 '$W/state' && grep -qx next_try=2120 '$W/state'"
check "it went through simurvan update --add, with the missing packages only" grep -qx 'update --yes --add nvidia-open nvidia-utils' "$W/simurvan.log"
check "the network is recorded" state network=eth0
rm -f "$W/simurvan.log"
check "inside the back-off, same network: nothing tried" L 2060
check "... not even the update" fails test -e "$W/simurvan.log"
check "... and the state is kept" state attempts=1
net wlan0
check "a new network: tried at once" L 2061
check "... the update ran" test -s "$W/simurvan.log"
check "attempt 2, next in 5 min" bash -c "grep -qx attempts=2 '$W/state' && grep -qx next_try=$((2061 + 300)) '$W/state'"
for t in 3 4 5 6 7; do L $((10000 * t)); done
check "the back-off stops growing at 60 min" bash -c "grep -qx attempts=7 '$W/state' && grep -qx next_try=$((70000 + 3600)) '$W/state'"
check "never a disabled timer while it waits" fails grep -q disable "$W/systemctl.log"

# ---- the update says it worked but the package is not there
FAKE_UPDATE=lie
rm -f "$W/state"
check "a lying update: ends 0" L 90000
check "... it is a failure, not done" state status=failed
check "... saying what is missing" state 'error=nvidia-open nvidia-utils not installed after the update'

# ---- success: done, the timer disables itself, a second run is quiet
FAKE_UPDATE=ok
rm -f "$W/state"
check "success: ends 0" L 100000
check "done" state status=done
check "the timer disables itself" grep -qx "disable --now simurvan-hardware-later.timer" "$W/systemctl.log"
check "no [simurvan-nonfree] for Arch's packages" fails test -e "$W/repo.log"
rm -f "$W/simurvan.log"
check "already installed: nothing to do" L 100100
check "... no update" fails test -e "$W/simurvan.log"
check "... still done" state status=done

# ---- [simurvan-nonfree]: wanted for the one update, set back after
reset; record nonfree; net eth0
check "nonfree: ends 0" L 1000
check "the section is wanted before the update" bash -c "head -n1 '$W/repo.log' | grep -qx 'wanted=1 $W/pacman.conf'"
check "and pacman-repo runs again after it (keeps it with the driver)" bash -c "tail -n1 '$W/repo.log' | grep -qx 'wanted=0 $W/pacman.conf'"
check "nonfree installed: done" state status=done
reset; record nonfree; net eth0
FAKE_REPO=refused FAKE_UPDATE=ok
export FAKE_REPO
check "nonfree on a channel without it: ends 0" L 1000
check "... failed, saying why" bash -c "grep -q '^error=\[simurvan-nonfree\] cannot be read on this channel: pacman-repo: ' '$W/state'"
check "... no update tried" fails test -e "$W/simurvan.log"
check "... and the section set back" bash -c "tail -n1 '$W/repo.log' | grep -qx 'wanted=0 $W/pacman.conf'"
unset FAKE_REPO
FAKE_UPDATE=fail
reset; record nonfree; net eth0
check "nonfree update fails: ends 0" L 1000
check "... the section is set back without the driver" bash -c "tail -n1 '$W/repo.log' | grep -qx 'wanted=0 $W/pacman.conf'"

# ---- SH-L2: a record written before `nonfree` existed (ADR 0043) has
# rows without the key (and a row may lack `packages`): read as empty
# lists, as hardware-notice and the settings rows already read them, never
# an unreadable record that errors every minute and installs nothing.
reset; net eth0
cat >"$W/record.json" <<'EOF'
{"format":3,"source":"image","rows":[
 {"row":"intel-gpu","status":"applied","later":false,"packages":["intel-media-driver"]},
 {"row":"nvidia","status":"pending","later":true,"packages":["nvidia-open","nvidia-utils"]},
 {"row":"marvell","status":"pending","later":true,"nonfree":[]}
],"later":[]}
EOF
check "SH-L2: a row without nonfree: ends 0" env FAKE_UPDATE=ok bash -c "$(declare -f L); W='$W' B='$B'; L 1000"
check "SH-L2: ... not an unreadable record" fails state status=error
check "SH-L2: ... its pending packages are installed" grep -qx 'update --yes --add nvidia-open nvidia-utils' "$W/simurvan.log"
check "SH-L2: ... and the plan is done" state status=done

# ---- the record cannot be read, or is not there
reset; printf 'not json' >"$W/record.json"
check "an unreadable record: ends 0" L 1000
check "... error, said" bash -c "grep -qx status=error '$W/state' && grep -q '^error=the hardware plan record cannot be read' '$W/state'"
check "... nothing installed" fails test -e "$W/simurvan.log"
# A record a power cut left empty (jq reads no input and says nothing):
# never "nothing waits", which disabled the timer for good (audit CR-06).
reset; : >"$W/record.json"
check "CR-06: an empty record: ends 0" L 1000
check "CR-06: ... error, said as damaged" bash -c "grep -qx status=error '$W/state' && grep -q '^error=the hardware plan record is damaged (empty)' '$W/state'"
check "CR-06: ... the timer stays" fails grep -q disable "$W/systemctl.log"
check "CR-06: ... nothing installed" fails test -e "$W/simurvan.log"
rm -f "$W/record.json"
check "no record: ends 0 and disables the timer" bash -c "$(declare -f L); W='$W' B='$B'; L 1000 && grep -qx 'disable --now simurvan-hardware-later.timer' '$W/systemctl.log'"

# ---- the notice: what, why, the one thing to do; quiet when nothing waits
N() {
    env PATH="$W/bin:$PATH" FAKE="$W" SIMURVAN_HW_RECORD="$W/record.json" SIMURVAN_HW_STATE="$W/state" \
        SIMURVAN_HW_TOLD="$W/told" SIMURVAN_HW_TOLD_MODULES="$W/told-modules" SIMURVAN_HW_NOTICE_ONCE=1 bash "$B/hardware-notice"
}
reset; record; net none; FAKE_UPDATE=fail
L 1000
check "notice: waiting for a network" N
check "... names the driver in words, says it installs on its own" bash -c "grep -q 'Drivers are waiting for a network' '$W/notify.log' && grep -q 'the NVIDIA graphics driver' '$W/notify.log' && grep -q 'nothing to type' '$W/notify.log'"
# SH-L2: a row with neither packages nor nonfree (kernel arguments only)
# does not silence the notice for the rows that do have packages.
cat >"$W/record.json" <<'EOF'
{"format":4,"rows":[{"row":"nvidia","status":"pending","later":true,"packages":["nvidia-open","nvidia-utils"]},{"row":"quirk","status":"pending","later":true,"cmdline":["foo=1"]}]}
EOF
rm -f "$W/state" "$W/notify.log"
L 1000
names_nvidia() { N && grep -q 'the NVIDIA graphics driver' "$W/notify.log"; }
check "SH-L2: notice: a row without package lists still lets it name the driver" names_nvidia
record
printf 'intel-media-driver\n' >"$W/installed"
cat >"$W/record.json" <<'EOF'
{"format":4,"rows":[{"row":"marvell-wifi","status":"pending","later":true,"packages":["linux-firmware-marvell"],"nonfree":[]}]}
EOF
rm -f "$W/state" "$W/notify.log"
L 1000
check "notice: Marvell Wi-Fi" N
check "... says to use a cable or a phone over USB" bash -c "grep -q 'Marvell card' '$W/notify.log' && grep -q 'USB tethering' '$W/notify.log'"
# NVIDIA's VA-API driver (ADR 0047) is the NVIDIA driver to a person, never
# its package name beside it.
cat >"$W/record.json" <<'EOF'
{"format":4,"rows":[{"row":"nvidia-turing-and-newer","status":"pending","later":true,"packages":["libva-nvidia-driver","nvidia-open","nvidia-utils"],"nonfree":[]}]}
EOF
rm -f "$W/state" "$W/notify.log"
L 1000
check "notice: NVIDIA with its VA-API driver" N
check "... one driver in words, no package name" bash -c "grep -q 'the NVIDIA graphics driver' '$W/notify.log' && ! grep -q 'libva-nvidia-driver' '$W/notify.log'"
cat >"$W/record.json" <<'EOF'
{"format":4,"rows":[{"row":"marvell-wifi","status":"pending","later":true,"packages":["linux-firmware-marvell"],"nonfree":[]}]}
EOF
rm -f "$W/state" "$W/notify.log"
L 1000
net eth0; L 2000; rm -f "$W/notify.log"
check "notice: failed, when it tries again" N
check "... says it tries again" grep -q 'Drivers will try again' "$W/notify.log"
FAKE_UPDATE=ok; net eth0; rm -f "$W/state"; L 3000; rm -f "$W/notify.log"
check "notice: done" N
check "... says to restart" grep -q 'Restart the computer' "$W/notify.log"
# The rows stay in the record once installed: the next logins say nothing
# (ADR 0046; before, "Drivers installed" came back at every login).
rm -f "$W/notify.log"
check "notice: the next login after done" N
check "... says nothing again" fails test -e "$W/notify.log"
check "... it remembered which install it told" grep -qx 3000 "$W/told"
# A later install (a new try time) is said again, once.
sed -i 's/^last_try=.*/last_try=4000/' "$W/state"
check "notice: a later install" N
check "... is said once more" grep -q 'Drivers installed' "$W/notify.log"
rm -f "$W/told"

# ---- a row with nothing to install (ADR 0045, 0046): its settings
# (module lines, a service) through `simurvan update --state-only`, with no
# network needed; nothing for the notice to say
settings_record() { # settings_record [PACKAGE]: a later row giving module lines and a service
    local pk=''
    [[ -n ${1:-} ]] && pk="\"$1\""
    cat >"$W/record.json" <<EOF
{"format":4,"source":"image","rows":[
 {"row":"intel-gpu","status":"applied","later":false,"packages":["intel-media-driver"],"nonfree":[]},
 {"row":"e2e-settings","status":"pending","later":true,"packages":[$pk],"nonfree":[],"cmdline":[],"modprobe":["options dummy numdummies=1"],"services":["snapper-boot.timer"]}
],"later":[]}
EOF
}
facts_waiting() {
    printf '%s\n' 'cmdline    holds' 'fstrim     holds' \
        'modprobe   next update: /etc/modprobe.d/simurvan-hardware.conf lacks the module lines of e2e-settings' \
        'services   next update: snapper-boot.timer of the hardware plan not enabled' 'fallback   holds' >"$W/facts"
}
reset; settings_record; facts_waiting; net none; FAKE_STATE=ok; export FAKE_STATE
check "settings only, no network: ends 0" L 1000
check "... applied through simurvan update --state-only, without waiting for a network" grep -qx 'update --yes --state-only' "$W/simurvan.log"
check "... nothing installed (no --add)" fails grep -q -- '--add' "$W/simurvan.log"
check "... done, naming the row and its settings" bash -c "grep -qx status=done '$W/state' && grep -qx rows=e2e-settings '$W/state' && grep -qx 'settings=modprobe services' '$W/state' && grep -qx attempts=1 '$W/state'"
check "... the timer disables itself" grep -qx "disable --now simurvan-hardware-later.timer" "$W/systemctl.log"
check "... the output says what and from when" grep -q 'applied: the settings of e2e-settings; they take effect from the next boot' "$W/out"
rm -f "$W/simurvan.log" "$W/systemctl.log"
check "settings applied: the next run" L 1100
check "... runs no update" fails test -e "$W/simurvan.log"
check "... and is done" state status=done
rm -f "$W/notify.log"
check "notice: a settings-only row is nothing to tell (no driver waits)" N
check "... it says nothing" fails test -e "$W/notify.log"

FAKE_STATE=fail
reset; settings_record; facts_waiting; net none
check "settings only, the update is undone: ends 0" L 2000
check "... failed with the update's reason, attempt 1, next in 2 min" bash -c "grep -qx status=failed '$W/state' && grep -qx \"error=  because: could not bring the machine's state up to date: mkinitcpio -P failed\" '$W/state' && grep -qx attempts=1 '$W/state' && grep -qx next_try=2120 '$W/state'"
check "... the timer stays" fails grep -q disable "$W/systemctl.log"
rm -f "$W/simurvan.log"
check "... inside the back-off: nothing tried" L 2060
check "... not even the update" fails test -e "$W/simurvan.log"
net eth0
check "... a network changes nothing for settings (none needed): still waits" L 2061
check "... no update" fails test -e "$W/simurvan.log"
FAKE_STATE=ok
check "... after the back-off: tried again, done" L 2121
check "... attempt 2" bash -c "grep -qx status=done '$W/state' && grep -qx attempts=2 '$W/state' && grep -qx 'update --yes --state-only' '$W/simurvan.log'"

FAKE_STATE=lie
reset; settings_record; facts_waiting; net none
check "settings only, an update that changed nothing: ends 0" L 3000
check "... it is a failure, saying what is still not applied" bash -c "grep -qx status=failed '$W/state' && grep -qx 'error=modprobe services still not applied after the update' '$W/state'"
FAKE_STATE=ok

reset; settings_record thermald; facts_waiting; net none
check "settings with a package not installed: waits for a network" L 4000
check "... as a driver does, no state-only update" bash -c "grep -qx status=waiting-network '$W/state' && grep -qx packages=thermald '$W/state' && ! test -e '$W/simurvan.log'"
printf 'thermald\n' >>"$W/installed"
check "settings whose package came another way: applied without a network" L 4100
check "... through --state-only" bash -c "grep -qx status=done '$W/state' && grep -qx 'update --yes --state-only' '$W/simurvan.log'"

reset; record; printf 'nvidia-open\nnvidia-utils\n' >>"$W/installed"
printf '%s\n' 'cmdline    next update: simurvan lacks fbcon=nodefer' 'modprobe   holds' 'services   holds' >"$W/facts"
check "no row gives settings: a fact the next update changes is not this unit's" L 5000
check "... done, no update" bash -c "grep -qx status=done '$W/state' && ! test -e '$W/simurvan.log'"
rm -f "$W/facts"
unset FAKE_STATE

# ---- hardware found at a later boot (ADR 0046): named as new hardware
reset; net none
cat >"$W/record.json" <<'EOF2'
{"format":4,"rows":[
 {"row":"intel-gpu","status":"applied","later":false,"packages":["intel-media-driver"],"nonfree":[]},
 {"row":"nvidia-turing-and-newer","status":"pending","later":true,"packages":["nvidia-open","nvidia-utils"],"nonfree":[],"found":"boot","found_at":1765000000}
],"later":["nvidia-open","nvidia-utils"]}
EOF2
check "found at boot: hardware-later installs it like any later row (no network: waits)" L 1000
check "... waiting for nvidia-open nvidia-utils" bash -c "grep -qx status=waiting-network '$W/state' && grep -qx 'packages=nvidia-open nvidia-utils' '$W/state'"
check "notice: new hardware" N
check "... says new hardware was found, in words, and how to connect" bash -c "grep -q 'New hardware needs a driver' '$W/notify.log' && grep -q 'found new hardware in this computer: it needs the NVIDIA graphics driver' '$W/notify.log' && grep -q 'Connect to Wi-Fi or a network cable' '$W/notify.log'"
check "... not that the install medium lacked it" fails grep -q 'install medium' "$W/notify.log"
net eth0; FAKE_UPDATE=ok
check "found at boot: a network installs it through simurvan update --add" L 2000
check "... done" bash -c "grep -qx status=done '$W/state' && grep -qx 'update --yes --add nvidia-open nvidia-utils' '$W/simurvan.log'"
cat >"$W/record.json" <<'EOF'
{"format":4,"rows":[{"row":"intel-gpu","status":"applied","later":false,"packages":["intel-media-driver"],"nonfree":[]}]}
EOF
rm -f "$W/notify.log"
check "notice: nothing waits, it ends at once and says nothing" bash -c "$(declare -f N); W='$W' B='$B'; N && ! test -e '$W/notify.log'"

# ---- Broadcom's wl (ADR 0068 decision 3, ADR 0073): its packages wait for
# a network like any row; a module that does not build is said, never
# retried here, and the notice says it once
wl_record() {
    cat >"$W/record.json" <<'EOF'
{"format":4,"rows":[{"row":"broadcom-wl","status":"pending","later":true,"because":["pci 0000:02:00.0 [14e4:43a0]"],"packages":["broadcom-wl-dkms","dkms","linux-headers"],"nonfree":[],"dkms":["wl"]}]}
EOF
}
TAB=$'\t'
reset; wl_record; net none; rm -f "$W/modules" "$W/told-modules"
L 1000
check "wl: no network, waiting for its three packages" bash -c "grep -qx status=waiting-network '$W/state' && grep -qx 'packages=broadcom-wl-dkms dkms linux-headers' '$W/state'"
check "notice: wl waiting" N
check "... one driver in words, for the Broadcom card" bash -c "grep -q 'the Wi-Fi driver for this computer.s Broadcom card' '$W/notify.log' && ! grep -q 'broadcom-wl-dkms' '$W/notify.log'"
check "... a cable or a phone over USB, since the Wi-Fi itself waits" grep -q 'USB tethering' "$W/notify.log"
# A network; the install goes in, DKMS did not build wl.
printf 'missing%sbroadcom-wl%swl%slinux%s7.3.6-arch1-1%sthe wl module did not build for linux 7.3.6-arch1-1 (DKMS)%snothing to type: every Simurvan update builds wl again\n' \
    "$TAB" "$TAB" "$TAB" "$TAB" "$TAB" "$TAB" >"$W/modules"
net eth0; FAKE_UPDATE=ok
check "wl: installed, not built: ends 0" L 2000
check "... done: the packages are in, nothing to retry" bash -c "grep -qx status=done '$W/state' && grep -qx 'disable --now simurvan-hardware-later.timer' '$W/systemctl.log'"
check "... the state names the module that did not build, with why" grep -qx 'modules=the wl module did not build for linux 7.3.6-arch1-1 (DKMS)' "$W/state"
check "... and says it" grep -q 'a driver built on this computer is not there: the wl module did not build' "$W/out"
rm -f "$W/notify.log"
check "notice: not built" N
check "... says the Wi-Fi driver did not build, for which kernel, why and what to do" bash -c "grep -q 'Wi-Fi driver not built' '$W/notify.log' && grep -q 'for linux 7.3.6-arch1-1: the wl module did not build' '$W/notify.log' && grep -q 'every Simurvan update builds wl again' '$W/notify.log'"
check "... and a cable or a phone meanwhile" grep -q 'USB tethering' "$W/notify.log"
check "... never that the driver is installed" fails grep -q 'Drivers installed' "$W/notify.log"
rm -f "$W/notify.log"
check "notice: the next login" N
check "... says nothing again" fails test -e "$W/notify.log"
# The install path: the row pending, not later (its module did not build in
# the install); the notice still says it, once.
cat >"$W/record.json" <<'EOF'
{"format":4,"rows":[{"row":"broadcom-wl","status":"pending","later":false,"packages":["broadcom-wl-dkms","dkms","linux-headers"],"nonfree":[],"dkms":["wl"]}]}
EOF
rm -f "$W/told-modules" "$W/notify.log"
check "notice: not built in the install, nothing later" N
check "... said all the same" grep -q 'Wi-Fi driver not built' "$W/notify.log"
# A kernel update held back: said once, with the update's own reason.
printf 'held%sbroadcom-wl%swl%slinux%s7.4.1-arch1-1%sthe wl module did not build for linux 7.4.1-arch1-1 (DKMS)%snothing to type: every Simurvan update tries linux again, and the first one whose wl builds for it installs it\n' \
    "$TAB" "$TAB" "$TAB" "$TAB" "$TAB" "$TAB" >"$W/modules"
rm -f "$W/notify.log"
check "notice: a held kernel" N
check "... names the kernel, why, that the rest is updated, and what clears it" bash -c "grep -q 'Kernel update held back' '$W/notify.log' && grep -q 'linux 7.4.1-arch1-1 waits: the wl module did not build' '$W/notify.log' && grep -q 'Everything else is updated' '$W/notify.log' && grep -q 'Nothing to type: every Simurvan update tries linux again' '$W/notify.log'"
rm -f "$W/notify.log"
check "... once" bash -c "$(declare -f N); W='$W' B='$B'; N && ! test -e '$W/notify.log'"
rm -f "$W/modules" "$W/told-modules"
unset FAKE_UPDATE

# ---- the units: never on the boot's path, never a failed unit
U=$ROOT/system/usr/lib/systemd/system
check "the service is oneshot, started by its timer only" bash -c "grep -qx 'Type=oneshot' '$U/simurvan-hardware-later.service' && ! grep -q '^WantedBy' '$U/simurvan-hardware-later.service'"
check "it waits for an unfinished update to be undone first" grep -q '^After=.*simurvan-update-recover.service' "$U/simurvan-hardware-later.service"
check "the timer: a minute after boot, then every minute after a run" bash -c "grep -qx 'OnBootSec=1min' '$U/simurvan-hardware-later.timer' && grep -qx 'OnUnitInactiveSec=1min' '$U/simurvan-hardware-later.timer' && grep -qx 'WantedBy=timers.target' '$U/simurvan-hardware-later.timer'"
check "the desktop starts the notice" grep -qF 'hl.exec_cmd("/usr/share/simurvan/bin/hardware-notice")' "$ROOT/system/usr/share/simurvan/hypr/autostart.lua"
check "every exit of hardware-later is 0" bash -c "! grep -E 'exit [1-9]' '$B/hardware-later'"

# ---- the check at every boot (ADR 0046): never on the login's path, never
# a failed unit, enabled and removed with the package
C=$U/simurvan-hardware-check.service
check "the boot check is oneshot, runs simurvan hardware check --apply, a damaged record fails the unit (ADR 0067)" bash -c "grep -qx 'Type=oneshot' '$C' && grep -qx 'ExecStart=/usr/bin/simurvan hardware check --apply' '$C' && ! grep -q '^Requires\|^RequiredBy\|^Before=' '$C'"
check "... at every boot (multi-user.target)" grep -qx 'WantedBy=multi-user.target' "$C"
check "... only on an installed system with a record" grep -qx 'ConditionPathExists=/var/lib/simurvan/hardware-plan.json' "$C"
check "... never before the login screen" fails grep -qE '^Before=.*(greetd|display-manager)' "$C"
check "... after an unfinished update is undone" grep -q '^After=.*simurvan-update-recover.service' "$C"
check "... bounded" grep -qx 'TimeoutStartSec=60' "$C"
# The machine layer (ADR 0028) writes /etc/simurvan at every boot, inside
# @: never while an unfinished update is undone there (audit RX-SY-7).
check "the machine layer writes /etc/simurvan after an unfinished update is undone" grep -q '^After=.*simurvan-update-recover.service' "$U/simurvan-machine.service"
# Audit (root boundaries): it ran as unrestricted root. Its sandbox, as
# systemd.exec(5) names it: a read-only system with /etc/simurvan, which it
# writes, the one writable path; nothing else it does not use.
M=$U/simurvan-machine.service
for line in ConfigurationDirectory=simurvan ProtectSystem=strict ProtectHome=yes PrivateNetwork=yes NoNewPrivileges=yes \
    ProtectKernelTunables=yes ProtectKernelModules=yes ProtectKernelLogs=yes ProtectControlGroups=yes \
    RestrictSUIDSGID=yes RestrictRealtime=yes RestrictNamespaces=yes LockPersonality=yes MemoryDenyWriteExecute=yes \
    SystemCallArchitectures=native RestrictAddressFamilies=AF_UNIX; do
    check "the machine layer runs with $line" grep -qx -- "$line" "$M"
done
check "... and writes nowhere but /etc/simurvan (no other writable path)" \
    fails grep -qE '^(ReadWritePaths|StateDirectory|RuntimeDirectory|CacheDirectory|LogsDirectory)=' "$M"
check "... which is where machine detect writes" grep -qF 'let etc = root.join("etc/simurvan");' "$ROOT/crates/simurvan-cli/src/machine.rs"
I=$ROOT/packaging/simurvan/simurvan.install
check "the package enables it" grep -qx '    systemctl enable --quiet simurvan-hardware-check.service 2>/dev/null ||' "$I"
check "... and disables it on removal" bash -c "grep -A3 '^pre_remove' '$I' | grep -q 'simurvan-hardware-check.service'"

# ---- every unit Simurvan ships, read as systemd reads it (no
# systemd-analyze here): sections, Key=Value lines, keys known in their
# section, one ExecStart per oneshot, units it names spelled as units.
unit_ok() { # unit_ok FILE
    local f=$1 sec='' line key val n=0 execs=0
    while IFS= read -r line || [[ -n $line ]]; do
        n=$((n + 1))
        [[ -z $line || $line == \#* ]] && continue
        if [[ $line =~ ^\[(Unit|Service|Install|Timer)\]$ ]]; then sec=${BASH_REMATCH[1]}; continue; fi
        [[ $line =~ ^([A-Za-z]+)=(.*)$ ]] || { echo "$f:$n: not Key=Value: $line"; return 1; }
        key=${BASH_REMATCH[1]} val=${BASH_REMATCH[2]}
        [[ -n $val ]] || { echo "$f:$n: $key is empty"; return 1; }
        case $sec:$key in
            Unit:Description | Unit:After | Unit:Before | Unit:Wants | Unit:ConditionPathExists | Unit:Conflicts) ;;
            Service:Type | Service:ExecStart | Service:StandardOutput | Service:StandardError | Service:TimeoutStartSec | \
                Service:Nice | Service:IOSchedulingClass | Service:RemainAfterExit) ;;
            # The text login (ADR 0050): a getty of its own on tty1.
            Service:ExecStartPre | Service:Restart | Service:RestartSec | Service:UtmpIdentifier | Service:StandardInput | \
                Service:TTYPath | Service:TTYReset | Service:TTYVHangup | Service:TTYVTDisallocate | Service:IgnoreSIGPIPE | \
                Service:SendSIGHUP) ;;
            # The login prewarm (ADR 0074): at idle CPU priority (systemd.exec).
            Service:CPUSchedulingPolicy) ;;
            # The boot screen's frame held (ADR 0076): ready once its devices
            # are open, only while Plymouth runs, gone with greetd.
            Unit:PartOf | Service:NotifyAccess | Service:ExecCondition) ;;
            # The login screen's frame held for the desktop (ADR 0181): the
            # framebuffer console bound again however it ends, and its stop
            # bounded as its start is.
            Service:ExecStopPost | Service:TimeoutStopSec) ;;
            # The login's root units sandboxed to what their programs do
            # (audit UI-12, systemd.exec(5), systemd.resource-control(5)).
            Service:DynamicUser | Service:ProtectSystem | Service:ProtectHome | Service:PrivateNetwork | \
                Service:NoNewPrivileges | Service:RuntimeDirectory | Service:RuntimeDirectoryMode | \
                Service:RuntimeDirectoryPreserve | Service:DeviceAllow | Service:RestrictAddressFamilies) ;;
            # Exit 4 of `simurvan update` is "kept, with a state fact
            # skipped and written down" (ADR 0131): not a failed unit.
            Service:SuccessExitStatus) ;;
            # The machine layer sandboxed (audit, root boundaries).
            Service:ConfigurationDirectory | Service:ProtectKernelTunables | Service:ProtectKernelModules | \
                Service:ProtectKernelLogs | Service:ProtectControlGroups | Service:RestrictSUIDSGID | \
                Service:RestrictRealtime | Service:RestrictNamespaces | Service:LockPersonality | \
                Service:MemoryDenyWriteExecute | Service:SystemCallArchitectures) ;;
            # App data kept out of rollbacks (ADR 0260): an early-boot unit
            # (ordered before sysinit.target, which default dependencies
            # would order it after: a cycle), started only on a writable
            # root, whose stop moves a rollback's data at shutdown.
            Unit:DefaultDependencies | Unit:ConditionPathIsReadWrite | Service:ExecStop) ;;
            Install:WantedBy | Timer:OnBootSec | Timer:OnUnitInactiveSec | Timer:AccuracySec) ;;
            *) echo "$f:$n: $key is not a key Simurvan's units use in [$sec]"; return 1 ;;
        esac
        case $key in
            After | Before | Wants | WantedBy | Conflicts | PartOf)
                for u in $val; do
                    [[ $u =~ ^[A-Za-z0-9@_.-]+\.(service|target|timer|socket|mount)$ ]] || { echo "$f:$n: $u is not a unit name"; return 1; }
                done ;;
            ExecStart) execs=$((execs + 1)); [[ $val =~ ^-?/ ]] || { echo "$f:$n: ExecStart needs an absolute path"; return 1; } ;;
            ExecStartPre | ExecCondition | ExecStop) [[ $val =~ ^-?/ ]] || { echo "$f:$n: $key needs an absolute path"; return 1; } ;;
            ConditionPathIsReadWrite) [[ $val =~ ^!?/ ]] || { echo "$f:$n: $key needs an absolute path"; return 1; } ;;
            DefaultDependencies) [[ $val == no ]] || { echo "$f:$n: $key=$val (yes is the default: leave it out)"; return 1; } ;;
            NotifyAccess) [[ $val =~ ^(main|exec|all)$ ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
            DynamicUser | PrivateNetwork | NoNewPrivileges | ProtectKernelTunables | ProtectKernelModules | ProtectKernelLogs | \
                ProtectControlGroups | RestrictSUIDSGID | RestrictRealtime | RestrictNamespaces | LockPersonality | \
                MemoryDenyWriteExecute) [[ $val =~ ^(yes|no)$ ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
            SystemCallArchitectures) [[ $val =~ ^(native|x86-64|arm64)( (native|x86-64|arm64))*$ ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
            ConfigurationDirectory) [[ $val =~ ^[A-Za-z0-9_.-]+$ && $val != *..* ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
            ProtectSystem) [[ $val =~ ^(yes|no|full|strict)$ ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
            ProtectHome) [[ $val =~ ^(yes|no|read-only|tmpfs)$ ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
            RuntimeDirectoryPreserve) [[ $val =~ ^(yes|no|restart)$ ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
            RuntimeDirectoryMode) [[ $val =~ ^0?[0-7]{3,4}$ ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
            # Relative to /run, one directory or a path of them.
            RuntimeDirectory) [[ $val =~ ^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$ && $val != *..* ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
            DeviceAllow) [[ $val =~ ^(/dev/[^[:space:]]+|(char|block)-[A-Za-z0-9_-]+)( [rwm]{1,3})?$ ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
            RestrictAddressFamilies) [[ $val =~ ^(none|~?AF_[A-Z0-9]+( AF_[A-Z0-9]+)*)$ ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
            Type) [[ $val =~ ^(oneshot|simple|exec|notify|idle)$ ]] || { echo "$f:$n: Type=$val"; return 1; } ;;
            Restart) [[ $val =~ ^(no|always|on-failure)$ ]] || { echo "$f:$n: Restart=$val"; return 1; } ;;
            SuccessExitStatus) [[ $val =~ ^[0-9]+( [0-9]+)*$ ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
            TTYReset | TTYVHangup | TTYVTDisallocate | IgnoreSIGPIPE | SendSIGHUP)
                [[ $val =~ ^(yes|no)$ ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
            StandardInput) [[ $val =~ ^(null|tty)$ ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
            TimeoutStartSec | OnBootSec | OnUnitInactiveSec | AccuracySec)
                [[ $val =~ ^[0-9]+(s|min|h)?$ ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
            StandardOutput | StandardError) [[ $val =~ ^(journal|journal\+console|null|tty)$ ]] || { echo "$f:$n: $key=$val"; return 1; } ;;
        esac
    done <"$f"
    # systemd.special(7): a unit without default dependencies that should
    # stop at shutdown says so itself.
    if grep -qx 'DefaultDependencies=no' "$f" && ! { grep -qE '^Conflicts=(.* )?shutdown\.target( |$)' "$f" &&
        grep -qE '^Before=(.* )?shutdown\.target( |$)' "$f"; }; then
        echo "$f: DefaultDependencies=no without Conflicts= and Before=shutdown.target"
        return 1
    fi
    [[ $f == *.timer ]] || ((execs == 1)) || { echo "$f: $execs ExecStart lines"; return 1; }
    grep -qx '\[Unit\]' "$f" || { echo "$f: no [Unit]"; return 1; }
}
for f in "$U"/*.service "$U"/*.timer; do
    check "unit ${f##*/} reads as a unit" unit_ok "$f"
done

# ADR 0260 within ADR 0180 (from the firmware's logo straight to the login
# screen, no text between): simurvan-appdata.service runs at every boot,
# so what it did goes to the journal only; what went wrong (stderr) is
# also on the console.
D=$U/simurvan-appdata.service
check "the app-data unit's routine lines stay off the boot screen" grep -qx 'StandardOutput=journal' "$D"
check "... its problems are on the console too" grep -qx 'StandardError=journal+console' "$D"
check "... which is where the command says them" grep -qF 'tell!("error: app and service data places: {e}");' "$ROOT/crates/simurvan-cli/src/sys_cmds.rs"
check "... a place that could not become a subvolume included" grep -qF 'tell!("  /{u} stays inside the root, not kept out of rollbacks: {why}");' "$ROOT/crates/simurvan-cli/src/sys_cmds.rs"

# ---- SH-M3: apps-online (Chromium, ADR 0028) shares the update's lock
# with hardware-later at the same boot: another update holding it is
# waited for (bounded), never taken for "no network, next boot".
mkdir -p "$W/apps-bin"
cat >"$W/apps-bin/simurvan" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE/apps-simurvan.log"
if (($(wc -l <"$FAKE/apps-simurvan.log") <= ${APPS_BUSY:-0})); then
    # simurvan update's own words (crates/simurvan-system/src/update.rs, lock).
    echo 'error: another `simurvan update` is running' >&2
    exit 1
fi
[[ "$1 $2 $3" == "update --yes --add" ]] || { echo "simurvan: unexpected $*" >&2; exit 2; }
shift 3
case ${APPS_UPDATE:-ok} in
    ok) printf '%s\n' "$@" >>"$FAKE/installed"; echo "update: done" ;;
    *) echo "error: failed retrieving file 'chromium' from archive.archlinux.org : Could not resolve host" >&2; exit 1 ;;
esac
EOF
chmod +x "$W/apps-bin/simurvan"
A() { # apps-online with the stand-ins; its output in $W/apps.out
    rm -f "$W/apps-simurvan.log" "$W/systemctl.log"
    : >"$W/installed"
    env PATH="$W/apps-bin:$W/bin:$PATH" FAKE="$W" SIMURVAN_APPS_RETRY_WAIT=0 "$@" bash "$B/apps-online" >"$W/apps.out" 2>&1
}
calls() { if [[ -f $W/apps-simurvan.log ]]; then wc -l <"$W/apps-simurvan.log"; else echo 0; fi; }
check "SH-M3: apps-online: another update holding the lock is waited for" A APPS_BUSY=2
check "SH-M3: ... tried again in the same run (3 calls)" test "$(calls)" = 3
# UI-13: disabled without a daemon-reload, as firstboot does: a reload at
# boot stalls every other job (bin/firstboot); the next boot reads the link.
check "SH-M3: ... Chromium installed this boot, and the service done (UI-13: no reload)" bash -c "grep -qx chromium '$W/installed' && grep -qx 'disable --no-reload simurvan-apps-online.service' '$W/systemctl.log'"
check "SH-M3: ... the journal says it waited" grep -q 'another update holds the lock' "$W/apps.out"
check "no network (any other failure): ends 0" A APPS_UPDATE=fail
check "... tried once, pending until the next boot" bash -c "[[ \$(wc -l <'$W/apps-simurvan.log') == 1 ]] && grep -q 'trying again at the next boot' '$W/apps.out'"
check "... the service stays enabled" fails test -e "$W/systemctl.log"
t0=$SECONDS
check "SH-M3: a lock never freed: ends 0" A APPS_BUSY=1000000 SIMURVAN_APPS_LOCK_WAIT=2 SIMURVAN_APPS_RETRY_WAIT=0.2
check "SH-M3: ... within its bound ($((SECONDS - t0)) s)" test $((SECONDS - t0)) -le 4
check "SH-M3: ... then pending until the next boot, still enabled" bash -c "grep -q 'trying again at the next boot' '$W/apps.out' && ! test -e '$W/systemctl.log'"
# shellcheck disable=SC2016  # the backticks are literal
# ADR 0368: the line may go on with the holder's process; the scripts
# match the words, not the whole line.
check "SH-M3: the lock's words are simurvan update's own" grep -qF '"another `simurvan update` is running' "$ROOT/crates/simurvan-system/src/update.rs"

printf 'hardware later: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
