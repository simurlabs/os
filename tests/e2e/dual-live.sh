#!/usr/bin/env bash
# Runs inside the simurvan live ISO (archiso's script= boot parameter) for
# the dual-boot test: the installer's plan for the free space next to
# Windows, the unattended free-space encrypted install, then the test's
# service put into the new (encrypted) system. See dualboot-x86_64.sh.
set -uo pipefail
# e2e_serial, e2e_fetch and e2e_finish: live-lib.sh, served in front of
# this file.
e2e_serial

say() { printf 'DUAL-E2E: %s\n' "$*"; }
B=http://10.0.2.2:8000
{ e2e_fetch "$B/dual-answers" /root/answers && e2e_fetch "$B/dual-guest.sh" /root/dual-guest.sh &&
    e2e_fetch "$B/handoff-lib.sh" /root/handoff-lib.sh && e2e_fetch "$B/dual-e2e.service" /root/dual-e2e.service; } || { say "FAIL fetch test files"; e2e_finish; }
chmod 600 /root/answers

# What the installer finds and plans (ADR 0023): the free space, every
# partition kept, nothing erased.
plan=$(simurvan-installer --plan /root/answers 2>&1)
printf '%s\n' "$plan"
if grep -q 'Kept as it is' <<<"$plan" && grep -q 'Use the free space on /dev/vda' <<<"$plan" &&
    ! grep -q 'Erase all of' <<<"$plan" && grep -q 'LUKS2' <<<"$plan"; then
    say "PASS the plan uses the free space, keeps every partition and encrypts"
else
    say "FAIL the plan for the free space"
fi

# BitLocker next to the free space (gap 5): the plan names it and how to
# keep Windows' key at hand.
if grep -q '/dev/vda7 is encrypted with BitLocker' <<<"$plan" && grep -q 'Suspend protection' <<<"$plan"; then
    say "PASS the plan names the BitLocker partition and what to do first"
else
    say "FAIL the plan does not name the BitLocker partition"
fi
# 2 GiB of RAM (gap 13): the installer's memory check passes.
if simurvan-installer --plan /root/answers >/dev/null 2>&1 && awk '/MemTotal/ {exit !($2 < 2097152)}' /proc/meminfo; then
    say "PASS installing with $(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo) MiB usable (a 2 GiB machine)"
else
    say "FAIL the 2 GiB case: $(grep MemTotal /proc/meminfo)"
fi

# The medium is the slow USB stick, and the installer does not offer it.
stick=$(lsblk -n -d -o PATH,TRAN | awk '$2 == "usb" {print $1; exit}')
if [[ -n $stick ]]; then
    say "PASS the ISO runs from a USB 2 stick ($stick, $(lsblk -n -d -o SIZE "$stick" | tr -d ' '))"
    grep -q "$stick" <<<"$plan" && say "FAIL the plan names the stick the ISO runs from"
else
    say "FAIL no USB stick: $(lsblk -n -d -o PATH,TRAN | tr '\n' ' ')"
fi

# ADR 0031: an entry already called "Simurvan" proves nothing. This one
# starts Simurvan's path on Windows' EFI partition (an earlier install's,
# or another disk's): the install keeps it and puts its own first.
decoy=$(lsblk -n -d -o PARTUUID /dev/vda1 | tr -d ' ')
efibootmgr -q --create --disk /dev/vda --part 1 --loader '\EFI\simurvan\BOOTX64.EFI' --label Simurvan ||
    say "FAIL the decoy boot entry could not be written"

t0=$(date +%s)
if simurvan-install --answers /root/answers; then
    say "PASS installed into the free space in $(($(date +%s) - t0))s"
    # Its timeline, for the run's per-step times (live-lib.sh, ADR 0039),
    # and its times by the installer's own clock, for the budget (ADR 0051).
    e2e_timeline
    e2e_times
else
    say "FAIL the free-space install"
    e2e_finish
fi

# The firmware entry (ADR 0031): exactly one starts Simurvan from its own
# EFI partition and comes first in BootOrder; the decoy is untouched.
own=$(lsblk -n -l -o PARTLABEL,PARTUUID /dev/vda | awk '$1 == "Simurvan" && $2 == "EFI" {print $3}')
entries=$(efibootmgr -v 2>&1)
first=$(sed -n 's/^BootOrder: \([0-9A-Fa-f]\{4\}\).*/\1/p' <<<"$entries")
ours=$(grep -i -- "$own" <<<"$entries" | grep -ic 'simurvan.BOOTX64.EFI')
if [[ -n $own && $ours -eq 1 ]] && grep -i -- "$own" <<<"$entries" | grep -q "^Boot$first" &&
    grep -i -- "$decoy" <<<"$entries" | grep -qi 'simurvan.BOOTX64.EFI'; then
    say "PASS one firmware entry starts Simurvan from its own EFI partition, first in BootOrder; the decoy is kept"
else
    say "FAIL the firmware entry: own=$own decoy=$decoy first=$first $(tr '\n' ' ' <<<"$entries")"
fi

# The test's service into the installed, encrypted system.
pass=$(sed -n 's/^PASSPHRASE=//p' /root/answers)
root=$(lsblk -n -l -p -o PATH,PARTLABEL /dev/vda | awk '$2 == "Simurvan" && NF == 2 {print $1}')
# The recovery key (ADR 0027 E): 8 groups of 6 digits, a second key slot,
# never in the install's journal or log.
rk=$(cat /run/simurvan/recovery-key 2>/dev/null)
if [[ $rk =~ ^[0-9]{6}(-[0-9]{6}){7}$ ]] &&
    printf '%s' "$rk" | cryptsetup open --test-passphrase --key-file - "$root" &&
    [[ $(cryptsetup luksDump "$root" | grep -cE '^ +[0-9]+: luks2') -ge 2 ]] &&
    ! grep -rqF -- "$rk" /run/simurvan/install.log /run/simurvan/*.journal /var/log/simurvan 2>/dev/null; then
    say "PASS the recovery key opens the encrypted root and is in no log"
else
    say "FAIL the recovery key: '${rk:0:7}...' $(cryptsetup luksDump "$root" 2>&1 | grep -E 'luks2|pbkdf' | tr '\n' ' ')"
fi
if cryptsetup luksDump "$root" | grep -qE 'PBKDF: +argon2id'; then
    say "PASS the passphrase's key slot uses Argon2id"
else
    say "FAIL no Argon2id key slot: $(cryptsetup luksDump "$root" | grep PBKDF | tr '\n' ' ')"
fi
if ! printf '%s' "$pass" | cryptsetup open --key-file - "$root" simurvan-e2e ||
    ! mount -o subvol=@ /dev/mapper/simurvan-e2e /mnt || ! mount -o subvol=@log /dev/mapper/simurvan-e2e /mnt/var/log; then
    say "FAIL open and mount the installed system ($root)"
    e2e_finish
fi
mkdir -p /mnt/root/e2e /mnt/var/log/e2e
# The canary packages for the updates inside the encrypted root, if any.
mkdir -p /mnt/root/e2e/pool
while read -r f; do
    [[ -n $f ]] && e2e_fetch "$B/pool/$f" "/mnt/root/e2e/pool/$f"
done < <(curl -fsS --retry 5 "$B/pool.list" 2>/dev/null)
# Chromium from the network (simurvan-apps-online) is the ISO install
# test's to prove; here it would only race this test's own updates for the
# update lock and spend the boot's time limit on a download.
rm -f /mnt/etc/systemd/system/multi-user.target.wants/simurvan-apps-online.service
ln -sf /dev/null /mnt/etc/systemd/system/simurvan-apps-online.service
install -m755 /root/dual-guest.sh /mnt/root/e2e/dual-guest.sh
install -m644 /root/handoff-lib.sh /mnt/root/e2e/handoff-lib.sh
install -m644 /root/dual-e2e.service /mnt/etc/systemd/system/dual-e2e.service
ln -sf ../dual-e2e.service /mnt/etc/systemd/system/multi-user.target.wants/dual-e2e.service
sync
umount -R /mnt
cryptsetup close simurvan-e2e
# The live system's shutdown ramfs (unmounts the live medium at poweroff)
# must still build: pacstrap binds the live /run into the new system, and
# plymouth's tmpfiles entry used to add a hook the live ISO does not have.
if systemctl start mkinitcpio-generate-shutdown-ramfs.service; then
    say "PASS the live system's shutdown ramfs builds after the install"
else
    say "FAIL the live system's shutdown ramfs:"
    journalctl -b -u mkinitcpio-generate-shutdown-ramfs.service --no-pager -o cat | tail -n 30
fi
say "INSTALL-DONE"
e2e_finish
