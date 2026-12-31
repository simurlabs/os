#!/usr/bin/env bash
# shellcheck disable=SC2015  # `A && pass || fail` is intended: pass never fails
# End-to-end test of a dual-boot, encrypted install (ADR 0023, 0024), started
# at every boot by dual-e2e.service. The disk was prepared like a dual-boot
# laptop (EFI system partition with Microsoft's boot manager, MSR, NTFS,
# recovery, free space between), and the installer put Simurvan into the
# free space, encrypted. State lives in /var/log/e2e (@log, never rolled
# back). Prints "E2E: PASS|FAIL <name>", then "E2E-STAGE-DONE <n>" or
# "E2E-RESULT PASS|FAIL". See dualboot-x86_64.sh.
#
#   boot 1  the passphrase opened the root; Simurvan's partitions are inside
#           the gap and every other partition is there; Limine lists the boot manager
#           (by its partition GUID) after Simurvan, 5 s menu; doctor; when
#           the runner gave canaries, an update the health check undoes
#           (it deletes the initramfs) and one it keeps, inside the
#           encrypted root; a snapshot, a change, and a rollback to it
#   boot 2  the passphrase again; the change is gone (rolled back inside
#           the encrypted root); the other system is booted once (LoaderEntryOneShot)
#
# Never run this on a real machine.

set -uo pipefail

STATE=/var/log/e2e
mkdir -p "$STATE"
FAILS=0
EFI_GUID=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
DISK=/dev/vda

say() { printf 'E2E: %s\n' "$*"; printf '%s\n' "$*" >>"$STATE/log"; }
# ADR 0041: the hops of the boot screen's frame handed on, and when the
# desktop is on the screen (dual-live.sh puts the file beside this one).
# shellcheck source=e2e/handoff-lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/handoff-lib.sh"
pass() { say "PASS $1"; }
fail() { say "FAIL $1: $(printf '%s' "${2:-}" | tr '\n' ' ' | cut -c1-3000)"; FAILS=$((FAILS + 1)); echo "$1" >>"$STATE/failed"; }
efivar() { [[ -f /sys/firmware/efi/efivars/$1-$EFI_GUID ]] && tail -c +5 "/sys/firmware/efi/efivars/$1-$EFI_GUID" | iconv -f UTF-16LE -t UTF-8 | tr -d '\0'; }
setvar() { # setvar NAME VALUE: a Boot Loader Interface string variable
    local f=/sys/firmware/efi/efivars/$1-$EFI_GUID tmp
    [[ -e $f ]] && chattr -i "$f"
    # efivarfs takes a variable in a single write (attributes, then the
    # value): build it in a file first, then copy it in with one write.
    tmp=$(mktemp)
    { printf '\x07\x00\x00\x00'; printf '%s\0' "$2" | iconv -f UTF-8 -t UTF-16LE; } >"$tmp"
    dd if="$tmp" of="$f" bs=4096 count=1 status=none
    local rc=$?
    rm -f -- "$tmp"
    return "$rc"
}
# microsoft_title CONF: the title Limine's menu shows for Microsoft's boot
# manager, as Simurvan wrote it (`limine::MICROSOFT_TITLE`, ADR 0178): the
# entry line just before `comment: Microsoft Boot Manager`, its `/` taken off.
microsoft_title() {
    awk '/^\/[^\/]/ { t = substr($0, 2) } /^ *comment: Microsoft Boot Manager$/ { print t; exit }' <<<"$1"
}
finish() {
    if [[ -s $STATE/failed ]] || ((FAILS)); then say "E2E-RESULT FAIL"; else say "E2E-RESULT PASS"; fi
    touch "$STATE/finished"
    sync
}

stage=$(cat "$STATE/stage" 2>/dev/null || echo 1)
say "dual-boot stage $stage"

root_on_luks() {
    [[ $(findmnt -n -o SOURCE /) == /dev/mapper/simurvan* ]] &&
        cryptsetup status simurvan | grep -q 'type: *LUKS2'
}

POOL=/root/e2e/pool
REPO=/srv/e2e
sha() { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }
canary() { pacman -Q e2e-canary 2>/dev/null | awk '{print $2}'; }
publish() { # the [e2e] repository offers exactly this canary version
    sleep 2
    rm -f "$REPO"/*
    cp "$POOL/e2e-canary-$1-1-any.pkg.tar.gz" "$REPO/"
    repo-add -q "$REPO/e2e.db.tar.gz" "$REPO"/e2e-canary-*.pkg.tar.gz
}

# Update and undo inside the encrypted root (ADR 0024): pacman sees only
# the test repository; then the real configuration comes back.
updates_in_luks() {
    ls "$POOL"/e2e-canary-1-1-any.pkg.tar.gz >/dev/null 2>&1 || return 0
    cp /etc/pacman.conf /etc/pacman.conf.real
    cat >/etc/pacman.conf <<'CONF'
[options]
Architecture = auto
SigLevel = Required DatabaseOptional
LocalFileSigLevel = Optional

[e2e]
SigLevel = Optional TrustAll
Server = file:///srv/e2e
CONF
    mkdir -p "$REPO"
    publish 1
    pacman -Sy --noconfirm e2e-canary >>"$STATE/log" 2>&1 && simurvan boot backup >>"$STATE/log" 2>&1 &&
        pass "canary 1 installed on the encrypted root" || fail "canary 1"
    local o before
    before=$(sha /boot/initramfs-linux.img)
    publish 4
    o=$(simurvan update -y 2>&1; echo "exit=$?")
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=1' <<<"$o" && grep -q 'initramfs-linux.img is missing' <<<"$o" && [[ $(canary) == 1-1 ]] &&
        [[ $(sha /boot/initramfs-linux.img) == "$before" ]] && root_on_luks &&
        pass "an update that deleted the initramfs was undone inside LUKS, /boot restored" || fail "undo in LUKS" "$o"
    publish 7
    o=$(simurvan update -y 2>&1; echo "exit=$?")
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=0' <<<"$o" && [[ $(canary) == 7-1 ]] &&
        pass "a good update kept inside LUKS" || fail "update in LUKS" "$o"
    cp /etc/pacman.conf.real /etc/pacman.conf
}

# The login screen takes the password typed with US English keys (the host
# types it once this says E2E-GREETER-READY): its first layout types Latin
# on a machine installed with a Russian keyboard.
greeter_login() {
    local i
    for i in $(seq 1 120); do
        pgrep -u greeter -f 'simurvan/shell/greeter.qml' >/dev/null && break
        sleep 1
    done
    pgrep -u greeter -f 'simurvan/shell/greeter.qml' >/dev/null ||
        { fail "login screen" "$(login_report)"; return; }
    sleep 3   # the field takes focus
    # ADR 0041: which hops of the frame handed on this system carries.
    say "E2E-HANDOFF-HOPS $(e2e_handoff_hops /)"
    say "E2E-GREETER-READY"
    for i in $(seq 1 120); do
        pgrep -u saman -x Hyprland >/dev/null && break
        sleep 1
    done
    # The desktop on the screen (both shell layers): the runner's watch of
    # the handoff ends a moment after this. Measured, never judged here.
    for i in $(seq 1 300); do
        if e2e_desktop_layers saman; then
            say "E2E-DESKTOP-SHOWN"
            break
        fi
        sleep 0.2
    done
    # ADR 0074: Return to the desktop's first complete frame (the runner
    # gates on it).
    local speed
    speed=$(e2e_handoff_speed)
    [[ $speed =~ enter-to-desktop=([0-9]+) ]] && say "E2E-TIME enter-to-desktop ${BASH_REMATCH[1]}"
    pgrep -u saman -x Hyprland >/dev/null &&
        pass "the Latin password logs in at the login screen of a Russian-keyboard machine" ||
        fail "login with a Russian keyboard" "$(login_report)"
}

# What a failed login leaves to read, the shortest first (fail keeps
# 3000 characters): any core dump, saman's processes, the session's
# journal (start-hyprland says there how Hyprland ended), then greetd's.
login_report() {
    echo "core dumps:"
    coredumpctl list --no-pager -q 2>&1 | tail -n 3
    echo "| saman's processes:"
    pgrep -a -u saman 2>&1 | cut -c1-80 | tail -n 20
    echo "| simurvan-session:"
    journalctl -b -q --no-pager -o cat -t simurvan-session 2>&1 | cut -c1-160 | tail -n 15
    echo "| greetd:"
    journalctl -b -q --no-pager -o cat -u greetd 2>&1 | grep -v '^config:' | tail -n 6
}

stage1() {
    root_on_luks && pass "the root is the LUKS2 container, opened with the passphrase at boot" ||
        fail "encrypted root" "$(findmnt -n -o SOURCE /); $(cryptsetup status simurvan 2>&1)"
    # ADR 0030: a keyboard that is not Latin (KEYMAP=ru). The Latin
    # passphrase was typed with US English keys at the boot screen, which
    # reads keys with the Russian console keymap; the login screen and the
    # desktop start on US English, the Russian and Persian layouts after it:
    # Persian because this machine was installed in Tehran's time zone, and
    # Alt+Shift switches between them (ADR 0078).
    grep -qx 'KEYMAP=ru' /etc/vconsole.conf && grep -q 'kb_layout = "us,ru,ir"' /etc/simurvan/keyboard.lua &&
        grep -q 'kb_options = "grp:alt_shift_toggle"' /etc/simurvan/keyboard.lua &&
        pass "a Russian keyboard in Tehran's time zone: console ru, login screen and desktop us,ru,ir (Latin first, Alt+Shift)" ||
        fail "keyboard" "$(cat /etc/vconsole.conf /etc/simurvan/keyboard.lua 2>&1)"
    # ADR 0033: this boot has no PS/2 keyboard, only virtio, so the
    # passphrase above came through virtio_input in the initramfs.
    local kbd
    kbd=$(sed -n 's/^N: Name="\(.*\)"$/\1/p' /proc/bus/input/devices | tr '\n' ';')
    # The initramfs's systemd-modules-load reads the drop-in's MODULES as
    # they are: a name it cannot find (`virtio_input?`) is an error at boot.
    local modload
    modload=$(journalctl -b -o cat -t systemd-modules-load 2>&1)
    if grep -qw 'virtio_input' /etc/mkinitcpio.conf.d/simurvan-input.conf &&
        ! grep -q '?' <(grep -v '^#' /etc/mkinitcpio.conf.d/simurvan-input.conf) &&
        lsinitcpio -l /boot/initramfs-linux.img | grep -q '/virtio_input\.ko' &&
        ! grep -q 'Failed to find module' <<<"$modload" &&
        ! grep -q 'AT Translated Set 2 keyboard' <<<"$kbd"; then
        pass "the passphrase was typed on a virtio-only keyboard: virtio_input is in the initramfs (input devices: $kbd)"
    else
        fail "keyboard modules in the initramfs" "$(cat /etc/mkinitcpio.conf.d/simurvan-input.conf 2>&1) | $kbd | $(lsinitcpio -l /boot/initramfs-linux.img 2>&1 | grep -c virtio) | modules-load: $modload"
    fi
    # ADR 0180, 0049: an encrypted root keeps the boot screen for its
    # passphrase: Plymouth, Simurvan's theme and its renderer (CLOSEFB on
    # quit --retain-splash) are in the initramfs, splash is on the command
    # line and never plymouth.enable=0, and plymouthd shows only at the ask.
    local initrd
    initrd=$(mktemp -d)
    if (cd "$initrd" && lsinitcpio -x /boot/initramfs-linux.img >/dev/null 2>&1) &&
        [[ -f $initrd/usr/share/plymouth/themes/simurvan/simurvan.script ]] &&
        grep -aq '\[simurvan\] CLOSEFB' "$initrd/usr/lib/plymouth/renderers/drm.so" &&
        grep -qw splash /proc/cmdline && ! grep -qw 'plymouth.enable=0' /proc/cmdline &&
        grep -qx 'ShowDelay=30' /etc/plymouth/plymouthd.conf; then
        pass "an encrypted root keeps the boot screen for its passphrase: Simurvan's Plymouth (CLOSEFB) in the initramfs, splash (ADR 0180)"
    else
        fail "boot screen for the passphrase" "$(cat /proc/cmdline); $(cat /etc/plymouth/plymouthd.conf 2>&1); initramfs renderers: $(find "$initrd/usr/lib/plymouth/renderers/" -maxdepth 1 -type f -printf '%f %s B; ' 2>&1)"
    fi
    rm -rf -- "$initrd"
    # ADR 0034: the boot screen held the passphrase prompt. Plymouth's
    # agent forwards a password request only while plymouthd runs
    # (/run/plymouth/pid), and the console agent starts only when it does
    # not, so the first started and the second never did.
    local agents
    agents=$(journalctl -b -o cat --no-pager -u systemd-ask-password-plymouth.service \
        -u systemd-ask-password-console.service -u systemd-ask-password-console.path 2>&1)
    printf 'ask-password units this boot:\n%s\n' "$agents" >>"$STATE/log"
    if journalctl -b -q --no-pager -u systemd-ask-password-plymouth.service -o cat | grep -q '^Started ' &&
        ! journalctl -b -q --no-pager -u systemd-ask-password-console.service -o cat | grep -q '^Started '; then
        pass "the passphrase was asked on the boot screen (Plymouth's agent), never on the text console"
    else
        fail "the boot screen held the passphrase prompt" "$agents"
    fi
    systemd-analyze 2>&1 | head -n 1 >>"$STATE/log"
    # ADR 0390: the package's memory, swap and network settings took on
    # the installed machine: zswap off, zram as large as the RAM at top
    # priority, BBR; the boot's swap.target chain is logged beside the
    # boot time.
    local zsw cc zline ramkb zkb
    zsw=$(cat /sys/module/zswap/parameters/enabled 2>&1)
    cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>&1)
    zline=$(swapon --show=NAME,SIZE,PRIO --bytes --noheadings 2>&1 | awk '$1 == "/dev/zram0"')
    ramkb=$(awk '$1 == "MemTotal:" {print $2}' /proc/meminfo)
    zkb=$(($(awk '{print $2}' <<<"${zline:-x 0}") / 1024))
    systemd-analyze critical-chain swap.target 2>&1 | head -n 6 >>"$STATE/log"
    if [[ $zsw == N && $cc == bbr && $(awk '{print $3}' <<<"$zline") == 100 ]] && ((zkb * 100 >= ramkb * 95)); then
        pass "zswap off, zram the size of the RAM ($zkb of $ramkb KiB) at priority 100, BBR (ADR 0390)"
    else
        fail "memory, swap and network settings (ADR 0390)" "zswap=$zsw cc=$cc zram='$zline' ram=${ramkb}KiB"
    fi
    # ADR 0393: systemd-oomd runs and watches the machine's swap; ADR
    # 0395: the multi-gen LRU keeps the last second's working set.
    local oomd oswap ttl
    oomd=$(systemctl is-active systemd-oomd.service 2>&1)
    oswap=$(systemctl show -p ManagedOOMSwap -- -.slice 2>&1)
    ttl=$(cat /sys/kernel/mm/lru_gen/min_ttl_ms 2>&1)
    oomctl 2>&1 | head -n 20 >>"$STATE/log"
    if [[ $oomd == active && $oswap == ManagedOOMSwap=kill && $ttl == 1000 ]]; then
        pass "systemd-oomd runs and watches swap (ADR 0393), multi-gen LRU min_ttl_ms 1000 (ADR 0395)"
    else
        fail "systemd-oomd and the multi-gen LRU (ADR 0393, 0395)" "systemd-oomd=$oomd $oswap min_ttl_ms=$ttl"
    fi
    greeter_login
    # ADR 0032: the disk takes TRIM (discard=unmap), so the header carries
    # allow-discards (and the work-queue flags on a disk that does not
    # spin), fstrim reaches the disk
    # through dm-crypt, and doctor says so.
    local flags trim
    flags=$(cryptsetup luksDump "$(cryptsetup status simurvan | awk '$1 == "device:" {print $2}')" | sed -n 's/^Flags:[[:space:]]*//p')
    trim=$(fstrim -v / 2>&1)
    # virtio-blk may say it spins; the work-queue flags follow what it says.
    local wq=no
    grep -q no-read-workqueue <<<"$flags" && grep -q no-write-workqueue <<<"$flags" && wq=yes
    [[ $(cat /sys/block/vda/queue/rotational) == 0 ]] || wq=$([[ $wq == yes ]] && echo no || echo yes)
    # Doctor's output is read whole: `doctor | grep -q` under pipefail
    # failed whenever grep closed the pipe before doctor's last line.
    local doc
    doc=$(simurvan doctor 2>&1)
    if grep -q allow-discards <<<"$flags" && [[ $wq == yes ]] && grep -Eq '\([1-9][0-9]* bytes\) trimmed' <<<"$trim" &&
        grep -q 'TRIM reaches the disk' <<<"$doc"; then
        pass "TRIM passes through LUKS ($trim); header flags: $flags"
    else
        fail "TRIM through LUKS" "flags='$flags' fstrim='$trim' rotational=$(cat /sys/block/vda/queue/rotational) $(grep -i storage <<<"$doc")"
    fi
    local parts
    parts=$(lsblk -n -P -o NAME,PARTLABEL,FSTYPE "$DISK")
    echo "$parts" >"$STATE/partitions"
    grep -q '^NAME="vda1" .*FSTYPE="vfat"' <<<"$parts" && grep -q '^NAME="vda3" .*FSTYPE="ntfs"' <<<"$parts" &&
        grep -q '^NAME="vda4" ' <<<"$parts" &&
        grep -q '^NAME="vda5" PARTLABEL="Simurvan EFI" FSTYPE="vfat"' <<<"$parts" &&
        grep -q '^NAME="vda6" PARTLABEL="Simurvan" FSTYPE="crypto_LUKS"' <<<"$parts" &&
        pass "Simurvan took partitions 5 and 6; the other system's 1 to 4 are all there" || fail "partitions" "$parts"
    local wuuid conf
    wuuid=$(lsblk -n -o PARTUUID /dev/vda1 | tr '[:upper:]' '[:lower:]')
    conf=$(cat /boot/limine/limine.conf)
    local ms
    ms=$(microsoft_title "$conf")
    grep -qx 'timeout: 5' <<<"$conf" && grep -q "path: guid($wuuid):/EFI/Microsoft/Boot/bootmgfw.efi" <<<"$conf" &&
        [[ -n $ms ]] && [[ $(grep -nxF "/$ms" <<<"$conf" | cut -d: -f1) -gt $(grep -n '^/Advanced options$' <<<"$conf" | cut -d: -f1) ]] &&
        [[ $(grep -n '^/Advanced options$' <<<"$conf" | cut -d: -f1) -gt $(grep -n '^/Simurvan$' <<<"$conf" | cut -d: -f1) ]] &&
        pass "Limine lists Simurvan, Advanced options, then Microsoft's system ($ms) by its partition GUID, with a 5 s menu (ADR 0178)" || fail "the boot manager in the menu" "$conf"
    # The menu on top: Simurvan, the collapsed directory, Microsoft's system (ADR 0178).
    [[ $(grep -c '^/[^/]' <<<"$conf") == 3 ]] && grep -qx '//Previous kernel (A)' <<<"$conf" &&
        pass "the menu's top level is Simurvan, Advanced options and $ms; the rest is inside" || fail "menu top level" "$(grep '^/' <<<"$conf")"
    grep -q '^    cmdline: rd.luks.name=.*=simurvan rd.luks.options=tries=0 root=/dev/mapper/simurvan ' <<<"$conf" &&
        pass "every Simurvan entry opens the encrypted root" || fail "cmdline" "$conf"
    [[ $(efibootmgr | grep -c Simurvan) -ge 1 ]] && efibootmgr -v | grep Simurvan | grep -qi "$(lsblk -n -o PARTUUID /dev/vda5)" &&
        pass "the firmware entry points at Simurvan's own EFI partition" || fail "firmware entry" "$(efibootmgr -v)"
    out=$(simurvan boot config 2>&1) && grep -q 'Simurvan, then Microsoft Boot Manager' <<<"$out" &&
        pass "simurvan boot config finds the boot manager again" || fail "boot config" "$out"
    doc=$(simurvan doctor 2>&1)
    echo "$doc" >"$STATE/doctor"
    ! grep -q '^\[FAIL\] \(root-fs\|rollback\|boot\)' <<<"$doc" &&
        grep -q '^\[ ok \] boot .*firmware entry in order.*this boot came through Limine' <<<"$doc" &&
        pass "doctor: root, rollback and boot checks pass on the encrypted root" || fail "doctor" "$(grep -v '^\[ ok' <<<"$doc" | tr '\n' ';')"
    updates_in_luks
    # A snapshot, a change after it, then a rollback to the snapshot.
    local n
    n=$(snapper -c root create -p -d "e2e before the change" 2>&1)
    echo "e2e" >/etc/simurvan-e2e-change
    sync
    o=$(simurvan rollback "$n" 2>&1; echo "exit=$?")
    grep -q 'exit=0' <<<"$o" && pass "rollback to snapshot $n prepared on the encrypted root" || fail "rollback" "$o"
    echo 2 >"$STATE/stage"
    sync
    say "E2E-STAGE-DONE 1"
    systemctl reboot
}

stage2() {
    root_on_luks && pass "boot 2: the passphrase opened the root again" || fail "encrypted root, boot 2" "$(findmnt -n -o SOURCE /)"
    [[ ! -e /etc/simurvan-e2e-change ]] && pass "the change after the snapshot is gone: the rollback worked inside LUKS" ||
        fail "rollback result" "$(ls -la /etc/simurvan-e2e-change)"
    local ms
    ms=$(microsoft_title "$(cat /boot/limine/limine.conf)")
    [[ -n $ms ]] || fail "Microsoft's system in the menu" "$(cat /boot/limine/limine.conf)"
    setvar LoaderEntryOneShot "$ms"
    [[ -n $ms && $(efivar LoaderEntryOneShot) == "$ms" ]] && pass "the other system asked for the next boot (one-shot)" || fail "one-shot" "$(efivar LoaderEntryOneShot)"
    echo 3 >"$STATE/stage"
    finish
    say "E2E-STAGE-DONE 2"
    systemctl reboot
}

# simurvan-apps-online installs Chromium through simurvan update at boot;
# the test's own updates start only once it is done, so the two never meet
# at the update lock.
apps_online_settled() {
    local i
    systemctl is-enabled --quiet simurvan-apps-online.service || return 0
    for i in $(seq 1 900); do
        # Ran and ended in this boot (it may not have started yet). A
        # success disables the unit, and systemd then unloads it, which
        # resets its exit timestamp to 0: disabled and inactive is done too.
        if ! systemctl is-active --quiet simurvan-apps-online.service; then
            [[ $(systemctl show -P ExecMainExitTimestampMonotonic simurvan-apps-online.service) != 0 ]] && return 0
            systemctl is-enabled --quiet simurvan-apps-online.service || return 0
        fi
        ((i % 60)) || say "waiting for simurvan-apps-online ($i s)"
        sleep 1
    done
    return 1
}
apps_online_settled || say "simurvan-apps-online still running after 900 s"

case $stage in
    1) stage1 ;;
    2) stage2 ;;
    *) say "nothing left to do" ;;
esac
