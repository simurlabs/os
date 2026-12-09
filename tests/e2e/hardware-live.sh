#!/usr/bin/env bash
# Runs inside the simurvan live ISO (archiso's script= boot parameter) for
# the hardware harness (ADR 0068 decision 7, hardware-x86_64.sh): the VM
# claims a machine's identity, and the live system reads it as that
# machine. This script sends what the live system read (facts.sh) and the
# install's own preview of its hardware plan back on the harness's port,
# runs the unattended whole-disk install, whose hardware plan is made from
# that same reading, and leaves hardware-guest.sh to run at the installed
# system's first boot. Prints "HW-E2E: PASS|FAIL <what>", then
# "HW-E2E: INSTALL-DONE".
#
# The live ISO carries simurvan-installer, not simurvan (iso/build.sh): the
# preview is `simurvan-installer --plan`, the same lines the guided install
# shows before it writes anything (steps::hardware_preview).
set -uo pipefail
# e2e_serial, e2e_fetch and e2e_finish: live-lib.sh, served in front of
# this file.
e2e_serial

say() { printf 'HW-E2E: %s\n' "$*"; }
B=http://10.0.2.2:8000
PORT_NAME=org.simurvan.hardware.0
for f in answers hardware-guest.sh hardware-e2e.service facts.sh notify-send.sh; do
    e2e_fetch "$B/$f" "/root/$f" || { say "FAIL fetch $f"; e2e_finish; }
done
chmod 600 /root/answers

# What the live system reads of the machine, before the install decides
# on it: the same reading the installer's hardware plan is made from.
# shellcheck source=tests/e2e/hardware/facts.sh
. /root/facts.sh
mkdir -p /root/e2e/live
hw_identity /root/e2e/live || say "FAIL read the live system's facts"
/usr/local/bin/simurvan-installer --plan /root/answers >/root/e2e/live/install-plan.txt 2>&1 ||
    say "FAIL simurvan-installer --plan: $(tail -n 3 /root/e2e/live/install-plan.txt | tr '\n' ' ')"
say "the install's plan for this hardware:"
sed -n '/What the install adds for this hardware/,$p' /root/e2e/live/install-plan.txt | sed 's/^/HW-E2E:   /'
# The port can be slow to appear after boot (virtio_console is a module).
port=''
for _ in $(seq 1 100); do
    port=$(hw_port "$PORT_NAME") && break
    sleep 0.1
done
if [[ -n $port ]] && tar -cf "$port" -C /root/e2e live; then
    say "PASS the live system's facts sent on $port"
else
    say "FAIL no $PORT_NAME port to send the live system's facts on"
    e2e_finish
fi

t0=$(date +%s)
if simurvan-install --answers /root/answers; then
    say "PASS installed in $(($(date +%s) - t0))s"
else
    say "FAIL the install"
    e2e_finish
fi

root=$(lsblk -n -l -p -o PATH,PARTLABEL /dev/vda | awk '$2 == "Simurvan" && NF == 2 {print $1}')
if ! mount -o subvol=@ "$root" /mnt || ! mount -o subvol=@log "$root" /mnt/var/log; then
    say "FAIL mount the installed system ($root)"
    e2e_finish
fi
# The installed system boots with no network card (hardware-x86_64.sh), so
# a row left for the first boot with a network stays waiting. Chromium from
# the network (simurvan-apps-online) would only wait for one: left out.
rm -f /mnt/etc/systemd/system/multi-user.target.wants/simurvan-apps-online.service
ln -sf /dev/null /mnt/etc/systemd/system/simurvan-apps-online.service
mkdir -p /mnt/root/e2e
install -m755 /root/hardware-guest.sh /mnt/root/e2e/hardware-guest.sh
install -m644 /root/facts.sh /mnt/root/e2e/facts.sh
install -m755 /root/notify-send.sh /mnt/root/e2e/notify-send.sh
install -m644 /root/hardware-e2e.service /mnt/etc/systemd/system/hardware-e2e.service
ln -sf ../hardware-e2e.service /mnt/etc/systemd/system/multi-user.target.wants/hardware-e2e.service
sync
umount -R /mnt
say "INSTALL-DONE"
e2e_finish
