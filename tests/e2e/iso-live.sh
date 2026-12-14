#!/usr/bin/env bash
# Runs inside the simurvan live ISO (archiso's script= boot parameter).
# First the installer's terminal interface on tty2, driven by the runner
# (qmp_shots.py types what the E2E-KEYS lines say and saves the screens the
# E2E-SHOT lines name), up to its last screen and back out, nothing
# written; then the unattended install to /dev/vda, and the test for the
# installed system's first boot. See iso-x86_64.sh.
set -uo pipefail
# e2e_serial, e2e_fetch and e2e_finish: live-lib.sh, served in front of
# this file.
e2e_serial  # and tty1, where this runs

say() { printf 'ISO-E2E: %s\n' "$*"; }
# How this live system was started: by the ISO's own Limine (ADR 0021,
# amendment of 2026-12-01), which says so in the Boot Loader Interface
# (never QEMU -kernel), with the pinned binary.
bli() { local f=/sys/firmware/efi/efivars/$1-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f; [[ -f $f ]] && tail -c +5 "$f" | iconv -f UTF-16LE -t UTF-8 | tr -d '\0'; }
li=$(bli LoaderInfo) sel=$(bli LoaderEntrySelected)
if [[ $li == [Ll]imine* && -n $sel ]]; then
    say "PASS the live ISO booted through its own EFI loader ($li, entry $sel)"
else
    say "FAIL the live ISO's loader: LoaderInfo='$li' LoaderEntrySelected='$sel'"
fi
# The binary is the pinned one with the config's BLAKE2b enrolled (ADR
# 0147): with the hash reset by the live system's own limine program it is
# the package's, and the hash it holds is that of the medium's limine.conf.
esp_bin=$(find /run/archiso/bootmnt/EFI/BOOT -maxdepth 1 -iname 'BOOTX64.EFI' -print -quit)
mark='++CONFIG_B2SUM_SIGNATURE++'
held='' conf_b2=''
if [[ -n $esp_bin ]]; then
    at=$(LC_ALL=C grep -obUaF -- "$mark" "$esp_bin" | cut -d: -f1) || true
    [[ $at =~ ^[0-9]+$ ]] && held=$(dd if="$esp_bin" bs=1 skip=$((at + ${#mark})) count=128 status=none)
    conf_b2=$(b2sum /run/archiso/bootmnt/EFI/BOOT/limine.conf | cut -d' ' -f1) || true
    cp -- "$esp_bin" /tmp/bootx64.reset && limine enroll-config --quiet --reset /tmp/bootx64.reset || true
fi
if [[ -n $esp_bin && -f /usr/share/limine/BOOTX64.EFI ]] && cmp -s /tmp/bootx64.reset /usr/share/limine/BOOTX64.EFI &&
    [[ -n $held && $held == "$conf_b2" ]]; then
    say "PASS the ISO's EFI/BOOT/BOOTX64.EFI is the live system's limine ($(pacman -Q limine)) with the medium's limine.conf enrolled"
else
    say "FAIL the ISO's EFI binary is not the live system's limine with the medium's config enrolled: $(pacman -Q limine 2>&1), enrolled ${held:0:16}, limine.conf ${conf_b2:0:16}"
fi
rm -f /tmp/bootx64.reset
# Every file the ISO's Limine loads names its BLAKE2b, and it is that
# file's on the medium (ADR 0147).
unpinned=$(sed -n 's/^[[:space:]]*\(path\|module_path\|wallpaper\):[[:space:]]*//p' /run/archiso/bootmnt/EFI/BOOT/limine.conf |
    while read -r res; do
        f=${res#boot():/} want=${f##*#} f=${f%#*}
        [[ $res == *'#'* && $(b2sum "/run/archiso/bootmnt/$f" 2>/dev/null | cut -d' ' -f1) == "$want" ]] || printf '%s ' "$res"
    done)
pinned_n=$(grep -cE '^[[:space:]]*(path|module_path|wallpaper):' /run/archiso/bootmnt/EFI/BOOT/limine.conf) || true
if [[ -z $unpinned && ${pinned_n:-0} -ge 5 ]]; then
    say "PASS every file the ISO's Limine loads is pinned by its BLAKE2b ($pinned_n paths)"
else
    say "FAIL files the ISO's Limine loads without their BLAKE2b, or with another: ${unpinned:-none} ($pinned_n paths)"
fi
# The ISO starts as Simurvan (ADR 0026): its own entry, quiet with the boot
# screen, the theme in the live initramfs, and the live system's names.
if [[ $sel == Simurvan ]] && grep -qwE 'quiet' /proc/cmdline && grep -qwE 'splash' /proc/cmdline &&
    ! grep -qw 'accessibility=on' /proc/cmdline; then
    say "PASS the ISO started its Simurvan entry, quiet, with the boot screen"
else
    say "FAIL the ISO's entry: '$sel', command line: $(cat /proc/cmdline)"
fi
initrd=/run/archiso/bootmnt/arch/boot/x86_64/initramfs-linux.img
if lsinitcpio "$initrd" 2>/dev/null | grep -qx 'usr/share/plymouth/themes/simurvan/simurvan.script'; then
    say "PASS the live initramfs holds Simurvan's boot screen"
else
    say "FAIL the live initramfs: $(lsinitcpio "$initrd" 2>&1 | grep -c plymouth) plymouth files, no simurvan theme"
fi
if grep -qx 'PRETTY_NAME="Simurvan"' /etc/os-release && grep -q '^Simurvan ' /etc/issue &&
    [[ $(cat /etc/hostname) == simurvan ]] && [[ ! -e /etc/pacman.d/hooks/80-simurvan-live.hook ]]; then
    say "PASS the live system calls itself Simurvan (os-release, issue, host name; build hook gone)"
else
    say "FAIL the live system's names: $(grep PRETTY /etc/os-release) / $(head -n1 /etc/issue) / $(cat /etc/hostname) / $(ls /etc/pacman.d/hooks)"
fi
# ADR 0089: the medium carries the root once. When it carries the block
# image (simurvan/image/root.btrfs), the live root stands on that same
# file: its root subvolume mounted read-only from a loop device on it, the
# live system's layer (airootfs.sfs) over it, a tmpfs over both. Without
# the image, airootfs.sfs is the whole live root, as before.
live_on_image=0
if [[ -e /run/archiso/bootmnt/simurvan/image/root.btrfs || -e /run/archiso/bootmnt/arch/x86_64/airootfs.layer ]]; then
    live_on_image=1
    ir_src=$(findmnt -n -o SOURCE --mountpoint /run/simurvan/image-root 2>/dev/null)
    ir_fs=$(findmnt -n -o FSTYPE --mountpoint /run/simurvan/image-root 2>/dev/null)
    ir_opts=$(findmnt -n -o OPTIONS --mountpoint /run/simurvan/image-root 2>/dev/null)
    ir_back=$(losetup -n -O BACK-FILE "${ir_src:-none}" 2>/dev/null | sed 's/[[:space:]]*$//')
    root_fs=$(findmnt -n -o FSTYPE --mountpoint / 2>/dev/null)
    root_opts=$(findmnt -n -o OPTIONS --mountpoint / 2>/dev/null)
    if [[ $(cat /run/archiso/bootmnt/arch/x86_64/airootfs.layer 2>/dev/null) == 'simurvan/image/root.btrfs @' &&
        $ir_fs == btrfs && ,$ir_opts, == *,ro,* && $ir_opts == *subvol=/@* && $ir_back == */simurvan/image/root.btrfs &&
        $root_fs == overlay && $root_opts == *image-root* && -s /run/simurvan/live-root ]] &&
        cmp -s /usr/bin/pacman /run/simurvan/image-root/usr/bin/pacman; then
        say "PASS the live root is the system image: root.btrfs (@, read-only, $ir_src) under the live layer, one copy of the root on the medium (ADR 0089)"
    else
        say "FAIL the live root does not stand on the block image the medium carries: / $root_fs [$root_opts], image-root $ir_fs [$ir_opts] from ${ir_src:-nothing} (${ir_back:-no file}), live-root $(cat /run/simurvan/live-root 2>&1)"
    fi
else
    if [[ $(findmnt -n -o FSTYPE --mountpoint / 2>/dev/null) == overlay ]] && ! findmnt /run/simurvan/image-root >/dev/null 2>&1; then
        say "NOTE the live root is airootfs.sfs alone: this medium carries no block image (ADR 0089 needs it on the medium)"
    else
        say "FAIL the live root: $(findmnt -n -o FSTYPE,OPTIONS --mountpoint / 2>&1), image-root $(findmnt -n /run/simurvan/image-root 2>&1)"
    fi
fi
# Plymouth ran from the initramfs and gave the screen back before tty1.
if [[ $(systemctl show -P ActiveState plymouth-quit-wait.service) != failed ]] && ! pgrep -x plymouthd >/dev/null; then
    say "PASS the boot screen ended before the installer"
else
    say "FAIL plymouth: quit-wait $(systemctl show -P ActiveState plymouth-quit-wait.service), plymouthd $(pgrep -x plymouthd)"
fi
# The live main entry leaves fbcon's take-over deferred (iso/build.sh, ADR
# 0070: no fbcon=nodefer), so the GPU driver's arrival under the Simurgh
# mode-sets nothing; the console is bound when the screen is handed over
# (boot-screen handover, which a script= boot runs from ~/.zlogin).
fbcon_bound=0
for v in /sys/class/vtconsole/vtcon*; do
    grep -q 'frame buffer' "$v/name" 2>/dev/null && [[ $(cat "$v/bind" 2>/dev/null) == 1 ]] && fbcon_bound=1
done
if grep -qw splash /proc/cmdline && ! grep -qw 'fbcon=nodefer' /proc/cmdline && ((fbcon_bound)); then
    say "PASS the live kernel defers its console to the handover, and the console is bound now"
else
    say "FAIL the live console: $(cat /proc/cmdline); $(grep -H . /sys/class/vtconsole/vtcon*/name /sys/class/vtconsole/vtcon*/bind 2>&1 | tr '\n' ' ')"
fi
# Nothing on the live system may fail to start (a red FAILED at boot).
timeout 120 systemctl is-system-running --wait >/dev/null 2>&1
failed=$(systemctl list-units --failed --no-legend --plain 2>&1)
if [[ -z $failed ]]; then
    say "PASS no unit failed on the live ISO"
else
    say "FAIL units failed on the live ISO: $(tr '\n' ' ' <<<"$failed")"
    systemctl status --failed --no-pager --lines=5 2>&1 | head -n 40
    # Everything each failed unit and its children wrote (a helper's own
    # error, such as loadkeys's, is not in the status lines), with the
    # kernel's lines around it, on one monotonic clock.
    while read -r unit _; do
        [[ -n $unit ]] || continue
        echo "--- journal of $unit"
        journalctl -b -u "$unit" -o short-monotonic --no-pager 2>&1 | tail -n 60
    done <<<"$failed"
    echo "--- kernel and udev, last 80 lines"
    journalctl -b -k -o short-monotonic --no-pager 2>&1 | tail -n 80
    journalctl -b -u systemd-udevd -o short-monotonic --no-pager 2>&1 | tail -n 20
fi
# The medium's check passed before anything is installed (ADR 0025): every
# file against the signed manifest, read in the background from boot. An
# E2E ISO is signed with a throwaway key, so the verdict must say it is
# not the release key's (ADR 0146).
e2e_wait 900 grep -qxE 'state=(good|bad|off|unavailable)' /run/simurvan/medium
medium=$(tr '\n' ' ' </run/simurvan/medium 2>&1)
if grep -qx 'state=good' /run/simurvan/medium 2>/dev/null &&
    grep -qx 'signer=other' /run/simurvan/medium &&
    [[ $(systemctl show -P Result simurvan-medium-check.service) == success ]]; then
    say "PASS the install medium is intact, signed by a key that is not the release key: $medium"
else
    say "FAIL the install medium check: $medium"
    journalctl -b -u simurvan-medium-check.service --no-pager -o short-monotonic 2>&1 | tail -n 20
fi
# The medium's driver cache (ADR 0045, release step R1), read as the
# install reads it and held to the table: not empty, nothing left out in
# it; the line says how many of the table's packages it carries.
if dc=$(/usr/local/bin/simurvan-installer --driver-cache 2>&1); then
    say "PASS the medium's driver cache: $dc"
else
    say "FAIL the medium's driver cache: $dc"
fi
B=http://10.0.2.2:8000
{ e2e_fetch "$B/answers" /root/answers && e2e_fetch "$B/guest.tar" /root/guest.tar; } ||
    { say "FAIL fetch test files"; e2e_finish; }
chmod 600 /root/answers

# The guided installer, on the screen (ADR 0022). Each line below reaches
# the runner through the serial log; the pauses let it act and the
# interface redraw. A screen asked for is waited on: the runner says when
# it has the picture (qmp_shots.py, $B/shots/NAME), and only then may the
# test change what is on screen. The shot is taken a moment after the
# line, and a console switch in that moment was in the picture instead
# (2026-12-03: installer-9-done.png showed tty3, where the repair below
# starts, with a shell's "Terminated" left there by the Wi-Fi run).
tui() {
    sleep "${2:-2}"
    printf '%s\n' "$1"
    [[ $1 == "E2E-SHOT "* ]] || return 0
    local name=${1#E2E-SHOT } tries
    for ((tries = 0; tries < 60; tries++)); do
        curl -fsS -m 2 -o /dev/null "$B/shots/$name" 2>/dev/null && return 0
        sleep 0.5
    done
    say "FAIL the runner never took the screen $name"
}
# tty2 is the installer's alone: no login prompt may be started on it when
# the console switches there (it would hang up the installer's terminal).
systemctl mask --runtime --now getty@tty2.service autovt@tty2.service >/dev/null 2>&1 || true
# The installer on a console of its own, in the background: what it prints
# on stderr, how it ended, and anything its shell says go to FILE. Its
# shell's stderr is the console, and a shell whose program is killed says
# so there ("Terminated env TERM=linux ..."), on a screen a later shot may
# show; so the shell's stderr is FILE from its first command on.
# It returns once the interface reads keys there (ADR 0153: its log says
# so, e2e_tui_up in live-lib.sh), so the next key is never thrown away
# with what was typed ahead. An installer that ended first, or did not
# come up in TUI_UP_SECS, is a FAIL with its screen; nothing is typed.
TUI_UP_SECS=120
on_vt() { # on_vt N FILE ARGS...
    local vt=$1 log=$2 n
    shift 2
    n=$(e2e_tui_count "tty$vt")
    : >"$log"
    # shellcheck disable=SC2016  # expanded by the inner bash
    TERM=linux openvt -c "$vt" -s -- /bin/bash -c \
        'exec 2>"$0"; env TERM=linux /usr/local/bin/simurvan-installer "$@"; echo "installer exit status $?" >&2' "$log" "$@" &
    e2e_wait "$TUI_UP_SECS" tui_up_or_ended "tty$vt" "$n" "$log"
    e2e_tui_up "tty$vt" "$n" && return 0
    tui "E2E-SHOT installer-tty$vt-not-up" 1
    if grep -q '^installer exit status' "$log" 2>/dev/null; then
        say "FAIL the installer on tty$vt ended before it read a key; nothing was typed (screen: installer-tty$vt-not-up.png)"
    else
        say "FAIL the installer on tty$vt did not read keys within $TUI_UP_SECS s$(cut_note); nothing was typed (screen: installer-tty$vt-not-up.png)"
    fi
    tui_postmortem "$log"
    e2e_finish
}
tui_up_or_ended() { # tui_up_or_ended TTY N FILE
    e2e_tui_up "$1" "$2" || grep -q '^installer exit status' "$3" 2>/dev/null
}
on_tty2() { on_vt 2 "$@"; }
# Ends the installer on tty N (if it still runs) and waits until nothing is
# left on that console, its shell included, then clears it: what a run
# leaves there is never on screen when the console is shown again.
# (openvt -s gives the program a session with the console as its terminal,
# and no getty runs on these consoles, so the console's processes are the
# installer's.)
stop_vt() { # stop_vt N
    local tty=tty$1 tries
    pkill -t "$tty" -f '^/usr/local/bin/simurvan-installer' 2>/dev/null || true
    for ((tries = 0; tries < 40; tries++)); do
        pgrep -t "$tty" >/dev/null || break
        sleep 0.5
    done
    if pgrep -t "$tty" >/dev/null; then
        say "FAIL still running on $tty: $(pgrep -a -t "$tty" | tr '\n' ' ')"
        pkill -KILL -t "$tty" 2>/dev/null || true
    fi
    printf '\033[H\033[2J' >"/dev/$tty"
}
# Why the installer stopped: its stderr and the kernel's last words.
tui_postmortem() {
    say "installer's stderr and exit: $(tr '\n' ' ' <"$1" 2>/dev/null)"
    dmesg | tail -n 15 | sed 's/^/    dmesg: /'
    journalctl -b --no-pager -n 30 -o short-monotonic 2>/dev/null | sed 's/^/    journal: /'
}
# The guided install's runs so far: each begins with this line in the
# installer's full log, the moment the person confirms (or presses R).
install_runs() {
    local n
    n=$(grep -c '^\[ *[0-9]*s\] === install begins' /run/simurvan/install.log 2>/dev/null)
    printf '%s\n' "${n:-0}"
}
# gave_up WHAT SHOT: the step this test waited for never came. Say so with
# the screen it shows and the installer's end of things, then power off
# while the runner still waits (e2e_wait), instead of running into its
# limit with nothing said (ISO E2E jobs 145669023683, 146088351618,
# 146421694576: an Enter or R the installer never acted on, the screen
# still on Look again or You, and 20 minutes of silence).
gave_up() {
    tui "E2E-SHOT $2" 1
    say "FAIL $1 (screen: $2.png)"
    tui_postmortem /root/tui-2.err
    e2e_finish
}
cut_note() { ((E2E_WAIT_CUT)) && printf ' (ended %s s before the VM limit of %s s)' "$E2E_REPORT_RESERVE" "$E2E_VM_LIMIT"; }
# began_since N WHAT SHOT: a new run began after the key WHAT, else gave_up.
began_since() {
    local n=$1
    more_runs() { (($(install_runs) > n)); }
    e2e_wait 60 more_runs || gave_up "the install did not begin after $2$(cut_note)" "$3"
}
on_tty2 /root/tui-1.err
tui "E2E-SHOT installer-1-simurvan"
tui "E2E-KEYS {ret}"
# The keyboard first (US English here; the real install below takes German).
tui "E2E-SHOT installer-1-keyboard"
tui "E2E-KEYS {ret}"
# The disk next: the hardware report has no screen of its own (ADR 0084);
# nothing in it stops this VM, so Welcome let the install begin.
tui "E2E-SHOT installer-2-disk"
# How: the one way for an empty disk, then encryption yes and a passphrase
# (ADR 0023, 0024; every choice a list).
tui "E2E-KEYS {ret}{ret}{down}{ret}"
tui "E2E-KEYS walkthrough{ret}walkthrough"
tui "E2E-SHOT installer-3-how" 3
tui "E2E-KEYS {ret}"
# You: the name suggests the user name.
tui "E2E-KEYS Saman Shirdel{ret}{ret}pw{ret}{ret}pw{ret}"
tui "E2E-SHOT installer-4-you" 3
tui "E2E-KEYS {ret}"
# Time zone: typing iran finds Tehran.
tui "E2E-KEYS iran"
tui "E2E-SHOT installer-5-region" 3
tui "E2E-KEYS {ret}"
# The summary (ADR 0069): everything chosen and the disk before and after;
# then Install Simurvan opens "Are you sure?", which starts on Go back.
tui "E2E-SHOT installer-6-summary" 3
tui "E2E-KEYS {right}{ret}"
tui "E2E-SHOT installer-6-are-you-sure" 3
# Back out: nothing may have been written (the disk still has no table).
# More Esc than screens: the extra ones wait on tty2 and must not reach
# the next run (the installer discards keys typed before it starts).
tui "E2E-KEYS {esc}{esc}{esc}{esc}{esc}{esc}{esc}{esc}{esc}{esc}{esc}" 2
sleep 3
stop_vt 2
chvt 1
if [[ -z $(lsblk -no PTTYPE /dev/vda 2>/dev/null | tr -d '[:space:]') ]]; then
    say "PASS the guided installer wrote nothing to /dev/vda before the summary's second confirmation"
else
    say "FAIL the guided installer wrote to /dev/vda: $(lsblk -no PTTYPE /dev/vda)"
fi
# The report the guided installer showed (ADR 0025 decision 3): this VM is
# UEFI without Secure Boot (OVMF built without it), its standard VGA is a
# note (no 3D), and nothing on it stops the install.
hw=/run/simurvan/hardware.txt
if grep -qP '^ok\tfirmware\tUEFI$' "$hw" && grep -qP '^ok\tsecure boot\toff' "$hw" &&
    grep -qP '^note\tgpu\tvirtual GPU without 3D' "$hw" &&
    grep -qP '^ok\tdisk /dev/vda\t' "$hw" && ! grep -q '^stop' "$hw"; then
    say "PASS the hardware report: UEFI, Secure Boot off, the VM's GPU named, /dev/vda, no stop line"
else
    say "FAIL the hardware report: $(tr '\t\n' ' |' <"$hw" 2>&1)"
fi

# Wi-Fi from the installer (gap 10), on real (simulated) radios: two
# mac80211_hwsim radios, the second an iwd access point "Simurvan-AP"; W
# on Welcome lists it, Enter and its passphrase join it, iwd keeps the
# profile, and both installs below give it to the new system.
systemctl mask --runtime --now getty@tty3.service autovt@tty3.service >/dev/null 2>&1 || true
wifi_ok=0
# iwd makes and names the interfaces itself: wait for two, the second
# (by name) becomes the access point, the other stays the station.
wifs=()
# iwd keeps the kernel's own interfaces (wlan0, wlan1) instead of making
# its own per radio, which came up for only one of the two in one run.
# The radios come first and iwd starts after them: iwd that is already
# running when hwsim adds two wiphys at once lost the station in one run
# (PR #93, "Device wlan0 not found" after the access point started), and
# the wait is for iwd's own device list, not only the kernel's.
mkdir -p /etc/iwd
printf '[General]\nUseDefaultInterface=true\n' >/etc/iwd/main.conf
systemctl stop iwd.service 2>/dev/null || true
if modprobe mac80211_hwsim radios=2; then
    for _ in $(seq 1 60); do
        mapfile -t wifs < <(iw dev 2>/dev/null | awk '$1 == "Interface" {print $2}' | sort)
        ((${#wifs[@]} >= 2)) && break
        sleep 1
    done
    systemctl start iwd.service 2>/dev/null || true
    for _ in $(seq 1 60); do
        iwd_devs=$(iwctl device list 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g')
        grep -qw -- "${wifs[0]:-none}" <<<"$iwd_devs" && grep -qw -- "${wifs[1]:-none}" <<<"$iwd_devs" && break
        sleep 1
    done
fi
ap=${wifs[1]:-} sta=${wifs[0]:-}
if [[ -n $ap ]] && iwctl device "$ap" set-property Mode ap && sleep 2 &&
    iwctl ap "$ap" start Simurvan-AP e2e-ap-pass && sleep 2; then
    say "the simulated Wi-Fi: station $sta, access point $ap"
    # The station must still be iwd's before the installer looks for it.
    for _ in $(seq 1 20); do
        iwctl station "$sta" show >/dev/null 2>&1 && break
        sleep 1
    done
    on_vt 3 /root/tui-w.err --no-reboot
    tui "E2E-KEYS w"
    tui "E2E-SHOT installer-15-wifi" 8
    tui "E2E-KEYS {ret}" 2
    tui "E2E-KEYS e2e-ap-pass{ret}" 2
    tui "E2E-SHOT installer-16-wifi-joined" 12
    if iwctl station "$sta" show 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | grep -qE 'State +connected' &&
        [[ $(stat -c '%a' /var/lib/iwd/Simurvan-AP.psk 2>/dev/null) == 600 ]] &&
        grep -qx 'Passphrase=e2e-ap-pass' /var/lib/iwd/Simurvan-AP.psk; then
        wifi_ok=1
        say "PASS W joined the Wi-Fi network Simurvan-AP with its passphrase; iwd keeps it (0600)"
    else
        say "FAIL Wi-Fi from the installer: $(iwctl station "$sta" show 2>&1 | tr -s ' ' | tr '\n' ';' | cut -c1-300) $(find /var/lib/iwd -maxdepth 1 -type f -printf '%f ' 2>&1) $(tr '\n' ' ' </root/tui-w.err 2>/dev/null)"
    fi
    tui "E2E-KEYS {esc}" 2
    tui "E2E-KEYS {esc}" 3
    stop_vt 3
    chvt 2
else
    say "FAIL setting up the simulated Wi-Fi: $(iw dev 2>&1 | tr -s ' ' | tr '\n' ' ' | cut -c1-300)"
fi

# A Wi-Fi network as iwd keeps one joined on the ISO (gap 10): both
# installs below must give it to the new system's NetworkManager.
mkdir -p /var/lib/iwd
printf '[Security]\nPassphrase=e2e-wifi-pass\n' >/var/lib/iwd/Simurvan-E2E.psk
chmod 600 /var/lib/iwd/Simurvan-E2E.psk

# An old system left on the disk (gap 9 of the installer comparison): LVM
# inside an unlocked LUKS container, active and not mounted. The disk is
# offered (not refused as before); the erase below stops both, innermost
# first, then wipes their signatures.
old_ok=0
if sgdisk -n 1:0:0 -t 1:8309 /dev/vda >/dev/null && partprobe /dev/vda && udevadm settle &&
    printf 'old-secret' | cryptsetup luksFormat -q --pbkdf pbkdf2 --pbkdf-force-iterations 1000 --key-file - /dev/vda1 &&
    printf 'old-secret' | cryptsetup open --key-file - /dev/vda1 old-e2e &&
    pvcreate -q /dev/mapper/old-e2e && vgcreate -q oldvg /dev/mapper/old-e2e &&
    lvcreate -q -y -n root -l 100%FREE oldvg && udevadm settle &&
    lsblk -n -o TYPE /dev/vda | grep -qx lvm; then
    old_ok=1
    say "PASS an old LVM-on-LUKS system is active on /dev/vda: $(lsblk -n -l -o NAME,TYPE /dev/vda | tr '\n' ' ')"
else
    say "FAIL setting up an old LVM-on-LUKS system on /dev/vda: $(lsblk -n -l -o NAME,TYPE /dev/vda 2>&1 | tr '\n' ' ')"
fi

# An install cut off half way (ADR 0022): stopped while pacstrap installs
# the base system, mounts and pacstrap's gpg-agent left behind. The next
# run must release them, offer the disk again and install from scratch.
# (its output also on the serial log, where the runner checks step 6)
{ simurvan-install --answers /root/answers 2>&1 | tee /root/first.log; } &
first=$!
e2e_wait 900 grep -q '\[7/12\] Install the base system' /root/first.log
sleep 15
pkill -KILL -f '^/usr/local/bin/simurvan-installer'; pkill -KILL -x pacstrap; pkill -KILL -x pacman; pkill -KILL -f '^tar -x'
wait "$first" 2>/dev/null
# With the block image (ADR 0088) step 7 may still be writing the root
# when the cut comes, before anything is mounted: a half-written root
# partition is what the next run must release then.
cut_left=
if findmnt /mnt >/dev/null; then
    cut_left="its mounts left behind"
elif grep -q 'step 7 writes the root file system' /root/first.log; then
    cut_left="its root partition half written from the block image (ADR 0088)"
fi
if grep -q '\[7/12\] Install the base system' /root/first.log && ! grep -q 'Simurvan is installed' /root/first.log && [[ -n $cut_left ]]; then
    say "PASS a first install was cut off during the base system, $cut_left"
    if ((old_ok)) && ! dmsetup ls 2>/dev/null | grep -qE '^(old-e2e|oldvg-root)\b' &&
        ! lsblk -n -o TYPE /dev/vda | grep -qE '^(lvm|crypt)$'; then
        say "PASS the erase stopped the old LVM volume and LUKS container on /dev/vda"
    else
        say "FAIL the old volumes on /dev/vda: $(dmsetup ls 2>&1 | tr '\n' ' ') $(lsblk -n -l -o NAME,TYPE /dev/vda | tr '\n' ' ')"
    fi
else
    say "FAIL cutting off the first install: $(tail -n 3 /root/first.log | tr '\n' ' ')"
fi

# The real install, through the interface, as a person would: the disk of
# the cut-off run is offered again, the answers typed, the summary confirmed
# with the arrows and Enter twice (ADR 0069).
pw=$(sed -n 's/^PASSWORD=//p' /root/answers)
host=$(sed -n 's/^HOSTNAME=//p' /root/answers)
# ADR 0027 decision 3: the system image is on the medium, so the install
# needs no network. The way out is cut (no default route, no DNS); only
# the runner at 10.0.2.2, on the VM's own subnet, stays reachable for the
# test's files.
ip route del default 2>/dev/null || true
if curl -fsS -m 5 -o /dev/null https://geo.mirror.pkgbuild.com/ 2>/dev/null; then
    say "FAIL the network was not cut for the offline install"
else
    say "PASS the network is cut: the next install is offline"
fi
# What the install's speed rests on (ADR 0039), measured, never judged:
# processors, memory, where the live root is read from and how its
# squashfs decompresses.
printf 'E2E-INFO cpus=%s mem_kib=%s copytoram=%s squashfs=[%s] kconfig=[%s]\n' "$(nproc)" \
    "$(awk '/^MemTotal/ {print $2}' /proc/meminfo)" "$([[ -d /run/archiso/copytoram ]] && echo yes || echo no)" \
    "$(findmnt -n -t squashfs -o SOURCE,OPTIONS | tr '\n' ' ')" \
    "$(zgrep -h '^CONFIG_SQUASHFS_\(DECOMP\|CHOICE\|COMPILE\|MOUNT\|XZ\|ZSTD\)' /proc/config.gz 2>/dev/null | tr '\n' ' ')"
# The console font (packaging/console-font): chosen for this screen and
# loaded, so the installer's checks and spinner are drawn as themselves.
systemctl start simurvan-console-font.service 2>/dev/null
cf=$(sed -n 's/^FONT=//p' /etc/vconsole.conf 2>/dev/null)
if systemctl is-active --quiet simurvan-console-font.service && [[ $cf == simurvan-* ]]; then
    say "PASS console font $cf ($(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null))"
else
    say "FAIL console font: unit $(systemctl is-active simurvan-console-font.service), FONT=${cf:-none}"
    journalctl -b --no-pager -u simurvan-console-font.service -u systemd-vconsole-setup.service | tail -n 10 | sed 's/^/    journal: /'
fi
t0=$(date +%s)
on_tty2 /root/tui-2.err
tui "E2E-KEYS {ret}"
# The keyboard: German, loaded on the console at once. From here on the
# host sends the keys that type the text on a German keyboard (qmp_shots.py
# E2E-LAYOUT): the user's password, typed here, only logs in on the login
# screen when that reads German too (iso-guest.sh).
tui "E2E-KEYS de{ret}"
sleep 5
if [[ $(dumpkeys 2>/dev/null | grep -m1 -E '^keycode +21 =' | awk '{print $4}') == *[zZ]* ]]; then
    say "PASS the chosen keyboard is loaded at once (de: the key right of T types z)"
else
    say "FAIL the chosen keyboard is not loaded: $(dumpkeys 2>&1 | grep -m1 -E '^keycode +21 =')"
fi
tui "E2E-LAYOUT de" 0
# The disk of the cut-off run: its Simurvan partitions count as free space,
# offered first; the whole disk ({down}) is what this run installs on. No
# encryption here (the dual-boot run encrypts): Yes is preselected, so {up}.
tui "E2E-KEYS {ret}{down}{ret}{up}{ret}"
tui "E2E-KEYS Saman Shirdel{ret}{ret}$pw{ret}$pw{ret}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}{bksp}$host{ret}"
tui "E2E-KEYS utc{ret}" 3
tui "E2E-SHOT installer-7-summary" 2
tui "E2E-KEYS {right}{ret}{right}" 2
tui "E2E-SHOT installer-7-are-you-sure" 2
# A run that stops half way, then R (step 3 of the installer work): genfstab
# is taken away, so the install stops at the end of the base system, after
# the disk was erased, the image unpacked and everything mounted. The
# failure screen names the full log; R runs the same plan again from its
# first step (which releases the mounts), with genfstab back.
mv /usr/bin/genfstab /usr/bin/genfstab.e2e-off
runs=$(install_runs)
tui "E2E-KEYS {ret}"
began_since "$runs" "Enter on Are you sure" installer-9-not-begun
installer_up() { pgrep -f '^/usr/local/bin/simurvan-installer' >/dev/null; }
stopped_or_gone() { grep -q '^\[ *[0-9]*s\] === stopped' /run/simurvan/install.log 2>/dev/null || ! installer_up; }
if ! e2e_wait 900 stopped_or_gone; then
    mv /usr/bin/genfstab.e2e-off /usr/bin/genfstab
    gave_up "the install without genfstab neither stopped nor ended in time$(cut_note)" installer-9-not-stopped
fi
mv /usr/bin/genfstab.e2e-off /usr/bin/genfstab
tui "E2E-SHOT installer-9-stopped-once" 3
lines=$(grep -c '^\[ *[0-9]*s\]       \./\|^\[ *[0-9]*s\]       /' /run/simurvan/install.log 2>/dev/null || true)
# The block image (ADR 0088) writes the root as one stream: the log then
# names only /boot's files, and says the image was written instead.
block=
grep -q 'the block image is written' /run/simurvan/install.log 2>/dev/null && block=", the root written from the block image"
if grep -q '=== stopped: .*genfstab' /run/simurvan/install.log 2>/dev/null &&
    pgrep -f '^/usr/local/bin/simurvan-installer' >/dev/null && { ((${lines:-0} > 400)) || [[ -n $block ]]; } &&
    ! grep -qP '[\x00-\x08\x0b-\x1f\x7f]' /run/simurvan/install.log; then
    say "PASS a stopped install: the full log ($lines file lines$block, no control characters) names genfstab, the installer waits"
else
    say "FAIL a stopped install: $(grep -m3 '===' /run/simurvan/install.log 2>&1 | tr '\n' ' ') lines=$lines"
    tui_postmortem /root/tui-2.err
fi
runs=$(install_runs)
tui "E2E-KEYS r"
# The install time counts the run that finished.
t0=$(date +%s)
began_since "$runs" "R on the stopped install" installer-9-r-not-begun
# Enter opens the details (each command, each file written) and Enter
# closes them again; only while the install still runs, so no Enter
# reaches Done (where Enter restarts the machine).
# The installer says, in /run/simurvan/released, when a finished install
# has let go of its disk (before Done asks for the stick to be removed).
running() { [[ ! -e /mnt/var/lib/simurvan/installed && ! -e /run/simurvan/released ]]; }
if running; then
    tui "E2E-SHOT installer-8-progress" 2
    tui "E2E-KEYS {ret}" 1
    tui "E2E-SHOT installer-8-details" 3
    if running; then
        tui "E2E-KEYS {ret}" 1
        tui "E2E-SHOT installer-8-details-hidden" 2
    fi
fi
released_or_gone() { [[ -e /run/simurvan/released ]] || ! installer_up; }
e2e_wait 2400 released_or_gone
# The install's time ends when the installer has let go of the disk, not
# after this test's own wait and screenshot below (ADR 0051): those added
# about 7 s to every count.
secs=$(($(date +%s) - t0))
sleep 3
tui "E2E-SHOT installer-9-done" 4
if [[ $(cat /run/simurvan/released 2>/dev/null) != ok ]]; then
    tui "E2E-SHOT installer-9-stopped" 1
    say "FAIL install through the interface: $(cat /run/simurvan/released 2>&1) (screen: installer-9-stopped.png)"
    tui_postmortem /root/tui-2.err
    e2e_finish
fi
# The finished run's timeline, for the run's per-step times (live-lib.sh).
e2e_timeline
# How step 7 made the root this time (ADR 0088), beside its time: the
# block image written, or the files copied (and why).
step7=$(grep -o 'the block image is written: .*\|the block image is not used (.*' /run/simurvan/install.log 2>/dev/null | tail -n 1)
say "NOTE step 7 (ADR 0088): ${step7:-the files were copied (this medium carries no block image)}"
# ADR 0089: a live root that stands on the image means the medium carries
# it, so step 7 writes that same image; a copy of files here is a fault.
if ((live_on_image)); then
    if [[ $step7 == 'the block image is written'* ]]; then
        say "PASS step 7 took the block path (ADR 0088) with the image the live root stands on"
    else
        say "FAIL step 7 copied files although the live root stands on the block image: ${step7:-no word of the block image in the log}"
    fi
fi
# The medium check reads every file of the medium (ADR 0025), the block
# image too when it is there: how long it took, measured, never judged.
mc_a=$(systemctl show -P ExecMainStartTimestampMonotonic simurvan-medium-check.service 2>/dev/null)
mc_b=$(systemctl show -P ExecMainExitTimestampMonotonic simurvan-medium-check.service 2>/dev/null)
mc_bytes=$(du -sb /run/archiso/bootmnt 2>/dev/null | cut -f1)
if [[ $mc_a =~ ^[0-9]+$ && $mc_b =~ ^[0-9]+$ && $mc_b -gt $mc_a ]]; then
    say "NOTE medium check (ADR 0025): $(((mc_b - mc_a) / 1000000)) s for ${mc_bytes:-?} bytes, verdict $(sed -n 's/^state=//p' /run/simurvan/medium 2>/dev/null)"
else
    say "NOTE medium check (ADR 0025): no time read (start ${mc_a:-?}, end ${mc_b:-?}), verdict $(sed -n 's/^state=//p' /run/simurvan/medium 2>/dev/null)"
fi
# R ran the same plan again: the log holds both runs, the stopped one and
# this one (gap 3).
runs=$(grep -c '^\[ *[0-9]*s\] === install begins' /run/simurvan/install.log 2>/dev/null || true)
if ((${runs:-0} >= 2)) &&
    grep -q '=== installed' /run/simurvan/install.log 2>/dev/null; then
    say "PASS R ran the stopped install again to the end; the log keeps both runs"
else
    say "FAIL R: $(grep '===' /run/simurvan/install.log 2>&1 | tr '\n' ' ')"
fi
# Done asks for the stick only once nothing of the new system is in use.
if ! findmnt /mnt >/dev/null && [[ ! -e /dev/mapper/simurvan ]]; then
    say "PASS the new system was let go of before Done asked to remove the USB stick"
else
    say "FAIL Done showed with the new system still in use: $(findmnt -R /mnt | tr '\n' ' ')"
fi
# Repair from the ISO (installer comparison, gap 8; ADR 0027 D): R on
# Welcome finds the system just installed, opens it at /mnt the way it
# boots, runs its own doctor and boot loader repair, lists its snapshots,
# and Esc lets it go again. Nothing is rolled back here (the installed
# system's own tests follow).
# The guided installer still waits on Done on tty2 (its Enter restarts the
# machine, the end of this live run), so the repair runs on tty3.
rm -f /run/simurvan/repair.log
systemctl mask --runtime --now getty@tty3.service autovt@tty3.service >/dev/null 2>&1 || true
on_vt 3 /root/tui-r.err --no-reboot
tui "E2E-KEYS r"
tui "E2E-SHOT installer-11-repair-found" 3
tui "E2E-KEYS {ret}" 2
tui "E2E-SHOT installer-12-repair-open" 4
if findmnt -n -o SOURCE /mnt | grep -q '\[/@\]' && findmnt /mnt/boot >/dev/null && findmnt /mnt/.snapshots >/dev/null; then
    say "PASS repair opened the installed system at /mnt as it boots (@, /boot, /.snapshots)"
else
    say "FAIL repair did not open the system: $(findmnt -R /mnt 2>&1 | tr '\n' ' ')"
fi
tui "E2E-KEYS {down}{down}{down}{ret}" 1
tui "E2E-SHOT installer-13-repair-doctor" 20
tui "E2E-KEYS {ret}{up}{ret}" 1
sleep 20
tui "E2E-KEYS {ret}{up}{ret}" 1
tui "E2E-SHOT installer-14-repair-snapshots" 6
if grep -q '^Check the system (simurvan doctor): ' /run/simurvan/repair.log &&
    grep -q '^\[ ok \]' /run/simurvan/repair.log &&
    grep -q '^Repair the boot loader (Limine and its menu): done' /run/simurvan/repair.log; then
    say "PASS repair ran the system's own doctor and repaired its boot loader"
else
    say "FAIL repair's jobs: $(tr '\n' ' ' </run/simurvan/repair.log 2>&1 | cut -c1-600)"
fi
tui "E2E-KEYS {esc}" 2
tui "E2E-KEYS {esc}" 4
tui "E2E-KEYS {esc}" 3
repairing() { pgrep -f '^/usr/local/bin/simurvan-installer --no-reboot' >/dev/null; }
for _ in $(seq 1 20); do
    repairing || break
    sleep 1
done
if ! findmnt /mnt >/dev/null && ! repairing; then
    say "PASS repair let the system go again (nothing mounted at /mnt)"
else
    say "FAIL after repair: $(findmnt -R /mnt 2>&1 | tr '\n' ' ') $(pgrep -af simurvan-installer)"
fi
stop_vt 3
umount -R /mnt 2>/dev/null || true
# Back to the guided installer's Done on tty2.
chvt 2

# The test's own files go in now: the new system mounted again by the
# test, as the dual-boot run does.
root=$(lsblk -n -l -p -o PATH,PARTLABEL /dev/vda | awk '$2 == "Simurvan" && NF == 2 {print $1}')
if ! mount -o subvol=@ "$root" /mnt || ! mount -o subvol=@log "$root" /mnt/var/log ||
    ! mount -o subvol=@pkg "$root" /mnt/var/cache/pacman/pkg; then
    say "FAIL mount the installed system again ($root)"
    e2e_finish
fi
if ((wifi_ok)) && grep -qx 'psk=e2e-ap-pass' /mnt/etc/NetworkManager/system-connections/Simurvan-AP.nmconnection 2>/dev/null; then
    say "PASS the network joined in the installer is the new system's (NetworkManager)"
elif ((wifi_ok)); then
    say "FAIL the network joined in the installer is not in the new system"
fi
nm=/mnt/etc/NetworkManager/system-connections/Simurvan-E2E.nmconnection
if [[ $(stat -c '%a %U' "$nm" 2>/dev/null) == "600 root" ]] && grep -qx 'psk=e2e-wifi-pass' "$nm" &&
    grep -qx 'ssid=Simurvan-E2E' "$nm" && ! grep -rqF 'e2e-wifi-pass' /run/simurvan/install.log /run/simurvan/install.jsonl 2>/dev/null; then
    say "PASS the Wi-Fi joined on the ISO is the new system's too (NetworkManager, 0600), in no log"
else
    say "FAIL the Wi-Fi from the ISO: $(stat -c '%a %U' "$nm" 2>&1) $(grep -c psk "$nm" 2>&1)"
fi
if [[ -e /mnt/var/lib/simurvan/installed ]]; then
    say "PASS the installed system is marked installed"
else
    say "FAIL /var/lib/simurvan/installed is missing on the installed system"
fi
ip route add default via 10.0.2.2 2>/dev/null || true
# Nothing was downloaded: the new system's package cache (@pkg) is empty.
if [[ -z $(find /mnt/var/cache/pacman/pkg -type f -print -quit 2>/dev/null) ]] &&
    grep -q '"event":"note".*nothing will be downloaded' /run/simurvan/install.jsonl; then
    say "PASS installed offline from the image on the medium, nothing downloaded"
else
    say "FAIL the offline install downloaded something: $(find /mnt/var/cache/pacman/pkg -type f | head -n 3 | tr '\n' ' ')"
fi
mkdir -p /mnt/root/e2e /mnt/var/log/e2e
tar -xf /root/guest.tar -C /mnt/root/e2e
# Test-only, before the first boot (simurvan-apps-online syncs then): the
# installed system's simurvan servers become the copy the runner froze
# when the job started (repo-frozen-lib.sh); everything else of the
# pacman.conf the installer wrote stays. That file is kept first, as it
# was, for iso-guest.sh to hold to what a real install has.
# shellcheck source=e2e/repo-frozen-lib.sh
source /mnt/root/e2e/repo-frozen-lib.sh
if ! cp -a /mnt/etc/pacman.conf /mnt/root/e2e/pacman.conf.installed; then
    say "FAIL keep the installer's pacman.conf as /root/e2e/pacman.conf.installed"
    e2e_finish
fi
if err=$(e2e_repo_frozen /mnt/etc/pacman.conf /mnt/root/e2e/repo.conf 2>&1); then
    say "PASS test-only: the installed system reads the simurvan channels from the run's frozen copy ($E2E_REPO_FROZEN)"
else
    say "FAIL the frozen copy for the installed system: $err"
    e2e_finish
fi
# Arch's linux packages for the kernel update test, onto the installed
# disk directly (too big for the live ISO's copy-on-write space).
nk=0
e2e_fetch "$B/kernels.list" /root/kernels.list || { say "FAIL fetch the list of kernel packages"; e2e_finish; }
while read -r f; do
    [[ -n $f ]] || continue
    e2e_fetch "$B/kernels/$f" "/mnt/root/e2e/pool/$f" || { say "FAIL fetch $f"; e2e_finish; }
    nk=$((nk + 1))
done </root/kernels.list
((nk >= 4)) || { say "FAIL fetch the kernel packages: $nk of 4 files"; e2e_finish; }
install -m644 /mnt/root/e2e/iso-e2e.service /mnt/etc/systemd/system/iso-e2e.service
ln -sf ../iso-e2e.service /mnt/etc/systemd/system/multi-user.target.wants/iso-e2e.service
echo "$secs" >/mnt/var/log/e2e/install-seconds
sync
umount -R /mnt
say "PASS installed through the interface in ${secs}s, after the cut-off one"
# The name's animation (any key skips it), then Enter: the installer
# restarts the machine (QEMU -no-reboot ends
# there; the runner checks the kernel said "reboot: Restarting system").
say "INSTALL-DONE"
tui "E2E-SHOT installer-10-enter-restarts" 1
tui "E2E-KEYS {ret}" 2
tui "E2E-KEYS {ret}" 2
sleep 90
say "FAIL Enter on Done did not restart the machine: $(tr '\n' ' ' </root/tui-2.err 2>/dev/null) $(findmnt -R /mnt | tr '\n' ' ')"
e2e_finish
