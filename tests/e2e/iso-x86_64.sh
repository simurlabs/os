#!/usr/bin/env bash
# End-to-end test of the real thing on x86_64: the simurvan ISO installs
# itself unattended into a UEFI VM (QEMU + OVMF), the installed system boots
# from its own disk through Limine, and then proves updates, undo,
# rollback and a power cut mid-update on that real install. See
# iso-guest.sh for what is checked after the install.
#
# After the install, two chains of boots run side by side (ADR 0037), each
# on its own qcow2 copy-on-write layer over the installed disk, so neither
# reinstalls and neither sees the other's changes: canary (boots 1 to 8,
# the updates, undo, rollback, power cut and failed trial; boot 1 also
# the desktop at work by its keys, the time from the login to the shell,
# and its login screen and desktop screens judged by their pixels here;
# then every panel of the shell at work, ADR 0228, its PANEL lines shown
# in this job's log as they come)
# and kernel (a
# real kernel update from the fresh install, boots 8 to 12; then a hardware
# row's settings through the later path, undone and applied, and a rollback
# checked at boot 13). Each VM has a
# time limit: ISO_E2E_INSTALL_TIMEOUT (1200 s; an install takes about 500),
# ISO_E2E_FIRST_BOOT_TIMEOUT (900 s; a first boot about 220, Chromium
# included) and ISO_E2E_BOOT_TIMEOUT (480 s; any other boot at most 70).
# Each VM's seconds go to WORK_DIR/timings.tsv, after a first row naming
# the runner's CPU (tests/ci/host-cpu.sh: cpu, its class, cores, model),
# since the VMs run on the host's CPU and its class sets their speed.
#
#   tests/e2e/iso-x86_64.sh ISO POOL_DIR WORK_DIR
#
# POOL_DIR holds the canary packages (make_packages.py --no-qs), Arch's
# linux in two releases (fetch-kernels.sh) and, in POOL_DIR/repo, the
# simurvan channels frozen when the job started (freeze-repo.sh): the
# installed system reads those for the whole run, served here, and never
# the live repository (repo-frozen-lib.sh). Needs:
# qemu-system-x86 qemu-utils ovmf libarchive-tools util-linux mtools fdisk
# python3, and /dev/kvm for a run of tens of minutes instead of hours. Never touches a
# real disk: the VM's disk is a file in WORK_DIR.

set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/e2e/host-lib.sh
source "$HERE/host-lib.sh"
ISO=$(realpath -- "${1:?ISO}")
POOL=$(realpath -- "${2:?canary pool}")
WORK=${3:?work dir}
INSTALL_TIMEOUT=${ISO_E2E_INSTALL_TIMEOUT:-1200}
FIRST_BOOT_TIMEOUT=${ISO_E2E_FIRST_BOOT_TIMEOUT:-900}
BOOT_TIMEOUT=${ISO_E2E_BOOT_TIMEOUT:-480}
# The variable that sets a limit, for the message when a VM hits it.
limit_var_of() {
    case $1 in
        "$INSTALL_TIMEOUT") echo ISO_E2E_INSTALL_TIMEOUT ;;
        "$FIRST_BOOT_TIMEOUT") echo ISO_E2E_FIRST_BOOT_TIMEOUT ;;
        "$BOOT_TIMEOUT") echo ISO_E2E_BOOT_TIMEOUT ;;
        *) echo "a boot that must fail by itself" ;;
    esac
}
mkdir -p -- "$WORK"
WORK=$(realpath -- "$WORK")

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
# shellcheck source=tests/e2e/iso-esp.sh
source "$HERE/iso-esp.sh"
export MTOOLS_SKIP_CHECK=1

code=''
for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd; do
    [[ -f $c ]] && { code=$c; break; }
done
[[ -n $code ]] || die "no OVMF firmware found (install ovmf)"
vars=${code/CODE/VARS}
[[ -f $vars ]] || die "no OVMF variable store next to $code"

label=$(blkid -o value -s LABEL -- "$ISO")
[[ -n $label ]] || die "cannot read the ISO label"
say "ISO $ISO (label $label), firmware $code"

rm -rf -- "$WORK/www" "$WORK/iso"
mkdir -p -- "$WORK/www/guest/pool" "$WORK/iso"
bsdtar -xf "$ISO" -C "$WORK/iso" arch/boot/x86_64/vmlinuz-linux arch/boot/x86_64/initramfs-linux.img
e2e_live_script iso "$WORK/www/live.sh" "$INSTALL_TIMEOUT"
install -m755 "$HERE/iso-guest.sh" "$WORK/www/guest/iso-guest.sh"
# A hardware row's settings through the later path (iso-guest.sh, boots 12, 13).
install -m644 "$HERE/hw-settings-guest.sh" "$WORK/www/guest/hw-settings-guest.sh"
# Each boot keeps its own journal (iso-guest.sh; guest_log below).
install -m644 "$HERE/journal-lib.sh" "$WORK/www/guest/journal-lib.sh"
# The hops of the boot screen's frame handed on (iso-guest.sh, ADR 0041).
install -m644 "$HERE/handoff-lib.sh" "$WORK/www/guest/handoff-lib.sh"
# The NVIDIA paths as the installed system would take them (iso-guest.sh, R1).
install -m644 "$HERE/nonfree-lib.sh" "$WORK/www/guest/nonfree-lib.sh"
# Test-only: the installed system's simurvan servers are the frozen copy
# below (iso-live.sh before its first boot, iso-guest.sh's checks).
install -m644 "$HERE/repo-frozen-lib.sh" "$WORK/www/guest/repo-frozen-lib.sh"
install -m644 "$HERE/iso-e2e.service" "$WORK/www/guest/iso-e2e.service"
# The app that asks the portal for a file chooser (iso-guest.sh, boot 1).
install -m755 "$HERE/portal_chooser.py" "$WORK/www/guest/portal_chooser.py"
# Every panel of the desktop shell at work, and the media player it drives
# (iso-guest.sh, boot 1, ADR 0228).
install -m644 "$HERE/panels-guest.sh" "$WORK/www/guest/panels-guest.sh"
install -m755 "$HERE/mpris_player.py" "$WORK/www/guest/mpris_player.py"
# The installer, for its dry run on the installed system (iso-guest.sh).
cp -r -- "$HERE/../../installer" "$WORK/www/guest/installer"
# install.sh reads system/usr/share/simurvan/baseline.conf (ADR 0222).
install -Dm644 "$HERE/../../system/usr/share/simurvan/baseline.conf" \
    "$WORK/www/guest/system/usr/share/simurvan/baseline.conf"
# Which repository and key the installed system must use (iso-guest.sh).
cp -- "$HERE/../../packaging/repo.conf" "$WORK/www/guest/repo.conf"
cp -- "$POOL"/e2e-canary-*.pkg.tar.gz "$WORK/www/guest/pool/"
# Arch's linux, two releases, for the real kernel update (fetch-kernels.sh).
[[ -f $POOL/kernels.env ]] || die "no kernels.env in $POOL (run tests/e2e/fetch-kernels.sh $POOL)"
# They are served on their own (www/kernels, listed in kernels.list) and
# go straight onto the installed disk: in guest.tar they would not fit in
# the live ISO's copy-on-write space, where the tar is first written.
cp -- "$POOL"/kernels.env "$WORK/www/guest/pool/"
mkdir -p -- "$WORK/www/kernels"
cp -- "$POOL"/linux-*.pkg.tar.zst "$POOL"/linux-*.pkg.tar.zst.sig "$WORK/www/kernels/"
(cd "$WORK/www/kernels" && ls -1 >../kernels.list)
# The simurvan channels as they were when the job started, each database
# with its signature and the packages the guest may take, all checked by
# freeze-repo.sh; served as www/repo/<channel>/ (E2E_REPO_FROZEN).
read -r REPO_NAME REPO_CHANNEL < <(bash -c 'source "$1" && printf "%s %s\n" "$REPO_NAME" "$REPO_CHANNEL"' _ "$HERE/../../packaging/repo.conf")
[[ -s $POOL/repo/$REPO_CHANNEL/$REPO_NAME.db && -s $POOL/repo/$REPO_CHANNEL/$REPO_NAME.db.sig ]] ||
    die "no frozen $REPO_CHANNEL channel in $POOL/repo (run tests/e2e/freeze-repo.sh $POOL/repo)"
rm -rf -- "$WORK/www/repo"
cp -r -- "$POOL/repo" "$WORK/www/repo"
tar -C "$WORK/www/guest" -cf "$WORK/www/guest.tar" .
# The password the installer sets, and the login screen test types.
E2E_PASSWORD=simurvan-e2e
cat >"$WORK/www/answers" <<ANS
DISK=/dev/vda
ERASE=/dev/vda
USERNAME=saman
PASSWORD=$E2E_PASSWORD
HOSTNAME=simurvan-e2e
TIMEZONE=UTC
ANS

e2e_serve "$WORK/www" "$WORK/http.log" || die "no HTTP server for the guest"

rm -f -- "$WORK/disk.qcow2" "$WORK/vars.fd"
qemu-img create -q -f qcow2 "$WORK/disk.qcow2" 30G
cp -- "$vars" "$WORK/vars.fd"

e2e_accel

mkdir -p -- "$WORK/shots"
rm -f -- "$WORK"/boot*.log "$WORK"/kernel-boot*.log "$WORK/timings.tsv" "$WORK/handoff.tsv"
# The runner's CPU first: the seconds below are compared by CPU class.
bash "$HERE/../ci/host-cpu.sh" >"$WORK/timings.tsv" || true
say "this runner's CPU: $(cut -f2- "$WORK/timings.tsv" | tr '\t' ' ')"
# The runner says here, on the guest's web server, when it has taken a
# screen the guest asked for (qmp_shots.py QMP_SHOT_ACKS): iso-live.sh
# changes the screen only after that.
mkdir -p -- "$WORK/www/shots"
vm() { # vm <name> <disk> <vars> <seconds> <extra qemu args...>: serial log $WORK/<name>.log, screens in $WORK/shots
    local name=$1 disk=$2 nvram=$3 limit=$4 shooter t0=$SECONDS
    local log=$WORK/$name.log sock=$WORK/qmp-$name.sock
    shift 4
    rm -f -- "$sock"
    # When the guest says its login screen is up, type the password on it
    # (iso-guest.sh checks the desktop starts). The live system starts on
    # US English; the installed one reads keys with the German keyboard the
    # install chose (iso-live.sh).
    local layout=de
    [[ $name == install ]] && layout=us
    # Boot 1 is also watched closely from the boot screen to the login
    # screen (ADR 0040, check_handoff.py): a screen every 0.1 s; and on,
    # through the password, to the desktop (ADR 0041): 2 s past the
    # guest's E2E-DESKTOP-SHOWN, 180 s past its last line at most.
    local watch=''
    [[ $name == boot1 ]] && watch=$WORK/handoff.tsv
    QMP_WATCH=$watch QMP_WATCH_UNTIL=E2E-DESKTOP-SHOWN QMP_WATCH_MARKS=E2E-GREETER-READY QMP_WATCH_TAIL=2 QMP_WATCH_LIMIT=180 \
        QMP_LAYOUT=$layout QMP_SHOT_ACKS=$WORK/www/shots python3 "$HERE/qmp_shots.py" "$sock" "$WORK/shots" "$name" "${ISO_E2E_SHOT_INTERVAL:-1}" \
        "$log" E2E-GREETER-READY "$E2E_PASSWORD" &
    shooter=$!
    local rc=0 qpid
    : >"$log"
    timeout "$limit" qemu-system-x86_64 -machine q35 "${accel[@]}" -smp 2 -m 4096 \
        -qmp "unix:$sock,server,nowait" \
        -drive "if=pflash,format=raw,readonly=on,file=$code" \
        -drive "if=pflash,format=raw,file=$nvram" \
        -drive "file=$disk,if=virtio,format=qcow2" \
        -netdev user,id=n0 -device virtio-net-pci,netdev=n0,romfile= \
        -display none -serial "file:$log" -no-reboot "$@" &
    qpid=$!
    # ADR 0228: the panels' lines in this job's log while the VM runs
    # (the desktop is up, each panel's result as it ends, the total).
    tail -n +1 -F --pid="$qpid" -- "$log" 2>/dev/null | grep -a --line-buffered -E 'E2E: (PANELS:|PANEL )' |
        sed -u "s/^.*E2E: /[$name] /" &
    wait "$qpid" || rc=$?
    wait "$shooter" 2>/dev/null || true
    e2e_time_limit "$name" "$rc" "$limit" "$(limit_var_of "$limit")"
    printf '%s\t%s\t%s\n' "$name" "$((SECONDS - t0))" "$([[ $rc == 124 ]] && echo timeout || echo ended)" >>"$WORK/timings.tsv"
}

say "installing from the ISO (serial log: $WORK/install.log)"
# The ISO as a USB stick or DVD boots on UEFI: OVMF starts the ISO's own
# EFI loader (Limine, from its El Torito image), never QEMU -kernel.
# Its menu is hidden (ADR 0026): a copy of the ISO gets the test's script
# and a serial console in its default entry's options, in the ESP;
# everything else is the ISO's.
cp -- "$ISO" "$WORK/under-test.iso"
esp_add_options "$WORK/under-test.iso" "script=http://10.0.2.2:8000/live.sh console=ttyS0,115200" ||
    die "cannot prepare the ISO's entry"
# ADR 0027 decision 2: the installer's events come out on a virtio-serial
# port; the test decides on them (tests/e2e/check_events.py).
vm install "$WORK/disk.qcow2" "$WORK/vars.fd" "$INSTALL_TIMEOUT" -cdrom "$WORK/under-test.iso" -boot d \
    -device virtio-serial-pci -chardev "file,id=ev,path=$WORK/install-events.jsonl" \
    -device virtserialport,chardev=ev,name=org.simurvan.install.0
rm -f -- "$WORK/under-test.iso"
# What the firmware, the loader and the live system's start printed (the
# serial console shows lines the screen hides), before the test's first
# word: no Arch Linux. (systemd's own greeting is hidden by quiet; the
# names it takes it from are checked on the live system, iso-live.sh.)
started=$(sed -n '1,/ISO-E2E:/p' "$WORK/install.log" | tr -d '\r' | sed 's/\x1b\[[0-9;]*m//g')
if grep -aiE 'arch linux|welcome to arch' <<<"$started" | head -n 3 | grep .; then
    die "the ISO's start still names Arch (ADR 0026)"
fi
say "PASS nothing named Arch while the ISO started"
grep -a 'ISO-E2E' "$WORK/install.log" || true
grep -aq 'ISO-E2E: INSTALL-DONE' "$WORK/install.log" || die "the install did not finish"
# Enter on the installer's last screen restarts the machine (QEMU
# -no-reboot then exits): the kernel's own last words, after the install.
sed -n '/ISO-E2E: INSTALL-DONE/,$p' "$WORK/install.log" | grep -aq 'reboot: Restarting system' ||
    die "Enter on the installer's last screen did not restart the machine"
say "PASS Enter on the installer's last screen restarted the machine"
grep -aq 'ISO-E2E: PASS the live ISO booted through its own EFI loader' "$WORK/install.log" ||
    die "the live ISO did not boot through its own EFI loader"
grep -aq 'ISO-E2E: PASS the install medium is intact' "$WORK/install.log" ||
    die "the install medium's check did not pass, or did not say its key is not the release key (ADR 0025, ADR 0146)"
if grep -aq 'ISO-E2E: FAIL' "$WORK/install.log"; then
    grep -a 'ISO-E2E: FAIL' "$WORK/install.log" | tr -d '\r'
    die "a check on the live ISO failed"
fi
python3 "$HERE/check_events.py" "$WORK/install-events.jsonl" ||
    die "the installer's events over virtio-serial are not the whole line of steps (ADR 0027)"
say "PASS the installer's events over virtio-serial: every step in order, installed"
# Where the install's time went (ADR 0039): each step from the events,
# each command inside them from the installer's log; measured, never judged.
python3 "$HERE/install_timeline.py" "$WORK/install-events.jsonl" "$WORK/install.log" "$WORK" || true
# Nothing on the installer's screens past the card's right edge (x 1112 of
# 1280 at 160 columns): text there was drawn by the console, not the
# interface (a tool's tab, 2026-12-02). The last shot is the reboot.
for shot in "$WORK"/shots/installer-*.png; do
    [[ $shot == */installer-10-* ]] && continue
    python3 "$HERE/check_shot_edge.py" "$shot" 1112 || die "text the interface never drew is on $(basename "$shot")"
done
say "PASS the installer's screens hold only what it drew (nothing past the card)"
# ADR 0027: the base system came from the image on the medium.
grep -aq 'ok \[6/12\] Get the base system' "$WORK/install.log" ||
    die "the installer did not get the base system"
grep -aq 'ISO-E2E: PASS installed offline from the image on the medium' "$WORK/install.log" ||
    die "the install was not offline from the image (ADR 0027)"

# The installed disk stays as the install left it; each chain boots its own
# copy-on-write layer over it, with its own copy of the firmware's variables.
# The chain reaches the guest as the credential simurvan.e2e.chain.
# Boot 6 is a trial of an initramfs that cannot boot: it must panic and
# reset by itself (panic=10; -no-reboot ends QEMU), well inside a short
# limit, and boot 7 checks that the firmware then took the previous slot.
chain() { # chain NAME FIRST LAST: iso-guest.sh's stages FIRST..LAST on NAME's layer
    local name=$1 first=$2 last=$3 n prefix=boot prev='' limit t0
    [[ $name == kernel ]] && prefix=kernel-boot
    local disk=$WORK/chain-$name.qcow2 nvram=$WORK/vars-$name.fd
    local oem=(-smbios "type=11,value=io.systemd.credential:simurvan.e2e.chain=$name")
    for n in $(seq "$first" "$last"); do
        say "$name: booting the installed system from its disk, boot $n (serial log: $WORK/$prefix$n.log)"
        if [[ -n $prev ]] && grep -aq 'E2E-NEXT-BOOT-FAILS' "$WORK/$prev.log"; then
            t0=$SECONDS
            vm "$prefix$n" "$disk" "$nvram" 300 "${oem[@]}"
            if grep -aq 'E2E: ' "$WORK/$prefix$n.log" || ((SECONDS - t0 >= 290)); then
                say "$name: boot $n should have failed by itself and did not ($((SECONDS - t0)) s)"
                return 1
            fi
            say "$name: boot $n failed by itself, as it should, in $((SECONDS - t0)) s"
            prev=$prefix$n
            continue
        fi
        limit=$BOOT_TIMEOUT
        [[ -z $prev ]] && limit=$FIRST_BOOT_TIMEOUT
        vm "$prefix$n" "$disk" "$nvram" "$limit" "${oem[@]}"
        prev=$prefix$n
        grep -aq 'E2E-RESULT' "$WORK/$prefix$n.log" && return 0
        grep -aq "E2E-STAGE-DONE $n" "$WORK/$prefix$n.log" || { say "$name: boot $n did not finish its stage"; return 1; }
    done
    say "$name: no result after boot $last"
    return 1
}
for c in canary kernel; do
    rm -f -- "$WORK/chain-$c.qcow2"
    qemu-img create -q -f qcow2 -b "$WORK/disk.qcow2" -F qcow2 "$WORK/chain-$c.qcow2"
    cp -- "$WORK/vars.fd" "$WORK/vars-$c.fd"
done
t0=$SECONDS
chain canary 1 8 > >(sed -u 's/^/[canary] /') 2>&1 &
canary_pid=$!
chain kernel 8 13 > >(sed -u 's/^/[kernel] /') 2>&1 &
kernel_pid=$!
wait "$canary_pid" || true
wait "$kernel_pid" || true
say "both chains ended in $((SECONDS - t0)) s"
# shellcheck source=tests/e2e/journal-lib.sh
source "$HERE/journal-lib.sh"
# shellcheck source=tests/e2e/handoff-lib.sh
source "$HERE/handoff-lib.sh"
# The guest's own log (full command output) from its @log subvolume, and
# the journal of every boot of the chain (journal-lib.sh): the record each
# boot made before it ended (journal-CHAIN-stageN.log) and the whole
# persistent journal, shutdowns and boots cut short included
# (journal-CHAIN.log).
guest_log() { # guest_log CHAIN: from that chain's layer
    command -v qemu-nbd >/dev/null && sudo -n true 2>/dev/null || return 0
    sudo modprobe nbd max_part=8 || return 0
    # --snapshot, not -r: a layer whose last boot ended without unmounting
    # (a time limit, a panic, a power cut) has a btrfs log to replay, which
    # Linux refuses on a read-only device ("log replay required on RO
    # media"): exactly the run whose journal is wanted would have none.
    # The replay's writes go to a temporary overlay; the layer is untouched.
    sudo qemu-nbd --snapshot -c /dev/nbd0 "$WORK/chain-$1.qcow2" || return 0
    sleep 2
    local mnt root f
    mnt=$(mktemp -d)
    root=$(mktemp -d)
    if sudo mount -o ro,subvol=@log /dev/nbd0p2 "$mnt"; then
        # shellcheck disable=SC2024  # the copy belongs to the runner, not root
        sudo cat "$mnt/e2e/log" >"$WORK/guest-$1.log" 2>/dev/null || true
        for f in "$mnt"/e2e/journal/*.log; do
            [[ -e $f ]] || continue
            # shellcheck disable=SC2024
            sudo cat "$f" >"$WORK/journal-$(basename "$f")" 2>/dev/null || true
        done
        # The guest's root, read-only, with its @log, /proc and /dev: its
        # own journalctl reads its journal there (the host's may be older
        # than the files' format).
        if sudo mount -o ro,subvol=@ /dev/nbd0p2 "$root" && sudo mount -o ro,subvol=@log /dev/nbd0p2 "$root/var/log" &&
            sudo mount -t proc proc "$root/proc" && sudo mount --bind /dev "$root/dev"; then
            E2E_SUDO="sudo -n" e2e_journal_export "$WORK/journal-$1.log" "$root" "$root/var/log/journal" ||
                say "$1: no journal read from the layer ($(head -c 300 "$WORK/journal-$1.log"))"
        else
            say "$1: cannot mount the layer's root to read its journal"
        fi
        for f in dev proc var/log ''; do
            if mountpoint -q "$root/$f"; then sudo umount "$root/$f" || true; fi
        done
        # The desktop after the login, as saman's Hyprland drew it (grim).
        if [[ $1 == canary ]]; then
            # shellcheck disable=SC2024
            sudo cat "$mnt/e2e/desktop.png" >"$WORK/shots/desktop-after-login.png" 2>/dev/null || rm -f "$WORK/shots/desktop-after-login.png"
        fi
        sudo umount "$mnt"
    fi
    sudo qemu-nbd -d /dev/nbd0 >/dev/null || true
}
guest_log canary
guest_log kernel
grep -ah 'E2E: ' "$WORK"/install.log "$WORK"/boot*.log "$WORK"/kernel-boot*.log | sed 's/^.*E2E: /E2E: /' || true
ok=1
# What reached the screen on boot 1, judged by its pixels (QEMU's
# screendump, taken when the guest asked): the login screen before the
# password, the desktop with its shell, then with the terminal and the
# file manager open. A screen that fails stays in the artifact
# iso-e2e-screens (shots/NAME.png).
for s in greeter:check_greeter.py desktop:check_desktop.py desktop-apps:check_desktop.py; do
    f=$WORK/shots/${s%%:*}.png
    if [[ ! -s $f ]]; then
        say "FAIL the screen ${s%%:*} was not taken"
        ok=0
    elif python3 "$HERE/${s#*:}" "$f"; then
        say "PASS the screen ${s%%:*} is what it should be (its pixels)"
    else
        say "FAIL the screen ${s%%:*} is not what it should be (its pixels): shots/${s%%:*}.png in iso-e2e-screens"
        ok=0
    fi
done
# Audit LOGIN-TAB: boot 2's login screen, a password shown with Tab and
# refused, then typed again: hidden again (iso-guest.sh greeter_keys).
reveal=() taken=1
for s in greeter-keys-hidden greeter-keys-shown greeter-keys-after-wrong; do
    reveal+=("$WORK/shots/$s.png")
    [[ -s $WORK/shots/$s.png ]] || taken=0
done
if ((!taken)); then
    say "FAIL boot 2's login screen was not taken three times for the Tab check (shots/greeter-keys-*.png)"
    ok=0
elif verdict=$(python3 "$HERE/check_reveal.py" "${reveal[@]}"); then
    say "PASS a password shown with Tab is hidden again after a wrong one: $verdict"
else
    say "FAIL a password shown with Tab after a wrong one: $verdict (shots/greeter-keys-*.png in iso-e2e-screens)"
    ok=0
fi
# ADR 0180: this install has no encrypted root, so boot 1 has no boot
# screen: from power-on to the login screen, a screen every 0.1 s
# (handoff.tsv; the screens where it changed are shots/boot1-handoff-*.png):
# after the firmware's, only the kernel's night (or black) until the login
# screen rises, never the boot screen, never a console with text. (ADR
# 0040's judge of the boot screen's handoff, check_handoff.py TSV, is the
# dual-boot run's, whose encrypted root asks its passphrase there.)
if [[ ! -s $WORK/handoff.tsv ]]; then
    say "FAIL boot 1 was not watched from power-on to the login screen (no handoff.tsv)"
    ok=0
elif verdict=$(python3 "$HERE/check_handoff.py" --nosplash "$WORK/handoff.tsv"); then
    say "PASS boot 1 went straight to the login screen, no boot screen and no text (ADR 0180): $verdict"
else
    say "FAIL boot 1, from power-on to the login screen: $verdict (handoff.tsv, shots/boot1-handoff-*.png)"
    ok=0
fi
# ADR 0041: from the password to the desktop, never a console frame.
# A measurement until the guest says every hop is built (ADR 0048), a
# check from then on (handoff-lib.sh); no boot screen to hold before it.
if verdict=$(e2e_handoff_verdict "$WORK/handoff.tsv" "$WORK/boot1.log" nosplash); then
    say "$verdict"
else
    say "$verdict (handoff.tsv, shots/boot1-handoff-*.png)"
    ok=0
fi
# ADR 0074: from Return to the desktop, one picture (none darker than the
# login screen's background, a monotonic cross-fade) and fast (the guest's
# E2E-TIME enter-to-desktop under the gate of this runner's CPU class, the
# cpu row of timings.tsv): always a check.
if verdict=$(e2e_login_verdict "$WORK/handoff.tsv" "$WORK/boot1.log" "$WORK/timings.tsv"); then
    say "$verdict"
else
    say "$verdict (handoff.tsv, shots/boot1-handoff-*.png)"
    ok=0
fi
# Boot 1's login to the shell's layers (iso-guest.sh, E2E-TIME), for the
# run's speed summary; a missing measure is a failure there.
login_ms=$(grep -aoE 'E2E-TIME login-to-shell-layers [0-9]+' "$WORK/boot1.log" 2>/dev/null | grep -oE '[0-9]+$' | head -n1)
if [[ -n $login_ms ]]; then
    printf '%s\n' "$login_ms" >"$WORK/login-shell-ms"
    say "boot 1: the shell's layers were up $login_ms ms after the login"
fi
# ADR 0409: boot 1's shell memory at idle (iso-guest.sh, E2E-TIME), for
# the run's speed summary and its budget; a missing one is not checked
# and never stops this script (e2e_boot_idle_mb always succeeds).
idle_mb=$(e2e_boot_idle_mb "$WORK/boot1.log")
if [[ -n $idle_mb ]]; then
    printf '%s\n' "$idle_mb" >"$WORK/shell-idle-mb"
    say "boot 1: the shell held $idle_mb MB resident at idle"
fi
# ADR 0411: boot 1's kernel to graphical.target (iso-guest.sh, E2E-TIME),
# for the run's speed summary; said, no budget yet, never stops this
# script (e2e_boot_time always succeeds).
graphical_ms=$(e2e_boot_time "$WORK/boot1.log" kernel-to-graphical-ms)
if [[ -n $graphical_ms ]]; then
    printf '%s\n' "$graphical_ms" >"$WORK/kernel-to-graphical-ms"
    say "boot 1: graphical.target $graphical_ms ms after the kernel's start"
fi
# A step of the desktop stage that failed left the screen as it was then.
for f in "$WORK"/shots/desktop-fail-*.png; do
    if [[ -e $f ]]; then
        say "FAIL the desktop stage: its screen at the failure is shots/$(basename "$f") (artifact iso-e2e-screens)"
    fi
done
# The guest read [simurvan] from the frozen copy (repo-frozen-lib.sh),
# and found everything it asked for there: the web server's log has its
# requests (e2e_serve's http.log: "GET /repo/... HTTP/1.1" STATUS).
missing=$(grep -aoE '"GET /repo/[^ ]+ HTTP/[0-9.]+" 404 ' "$WORK/http.log" | awk '{ print $2 }' | sort -u | tr '\n' ' ' || true)
if ! grep -aqE "\"GET /repo/$REPO_CHANNEL/$REPO_NAME\.db HTTP/[0-9.]+\" (200|304) " "$WORK/http.log"; then
    say "FAIL the installed system never read the frozen $REPO_CHANNEL channel (no GET /repo/$REPO_CHANNEL/$REPO_NAME.db in http.log)"
    ok=0
elif [[ -n $missing ]]; then
    say "FAIL the installed system asked for files the frozen copy does not have (freeze-repo.sh --without in iso-e2e.yml?): $missing"
    ok=0
else
    say "PASS the installed system read the simurvan channels from the copy frozen when the job started, and found all it asked for"
fi
# ADR 0228: every panel of the shell at work on boot 1, one line each
# (iso-guest.sh, panels-guest.sh); a boot 1 that never got there failed.
if grep -aq 'E2E: PANELS: [0-9]* of [0-9]* panels passed' "$WORK/boot1.log" 2>/dev/null; then
    grep -ah 'E2E: PANEL' "$WORK/boot1.log" | sed 's/^.*E2E: /    /'
    if grep -aq 'E2E: PANEL [a-z]*: FAIL' "$WORK/boot1.log"; then
        say "FAIL a panel of the desktop shell does not work on the installed system (PANEL lines above)"
        ok=0
    else
        say "PASS every panel of the desktop shell works on the installed system ($(grep -aoE 'PANELS: [0-9]+ of [0-9]+ panels passed' "$WORK/boot1.log" | head -n1))"
    fi
else
    say "FAIL the panels of the desktop shell were not tested on boot 1 (no 'PANELS: ... panels passed' line in boot1.log)"
    ok=0
fi
for c in canary:boot kernel:kernel-boot; do
    if grep -aq 'E2E-RESULT PASS' "$WORK/${c#*:}"[0-9]*.log 2>/dev/null; then
        say "PASS the ${c%%:*} chain"
    else
        say "FAIL the ${c%%:*} chain"
        ok=0
    fi
done
if ((!ok)); then
    for f in "$WORK"/install.log "$WORK"/boot*.log "$WORK"/kernel-boot*.log; do
        [[ -f $f ]] || continue
        printf '\n----- last lines of %s -----\n' "$f"
        tail -n 120 -- "$f" | tr -d '\r' | sed 's/\x1b\[[0-9;]*[A-Za-z]//g'
    done
    exit 1
fi
