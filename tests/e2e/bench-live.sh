#!/usr/bin/env bash
# Runs inside the simurvan live ISO (archiso's script= boot parameter) for
# the login bench (bench-x86_64.sh): an unattended whole-disk install, then
# the bench's guest on the installed system. The same for every side
# benched: only the ISO differs.
set -uo pipefail
# e2e_serial, e2e_fetch and e2e_finish: live-lib.sh, served in front of
# this file.
e2e_serial

say() { printf 'BENCH-E2E: %s\n' "$*"; }
B=http://10.0.2.2:8000
for f in answers bench-guest.sh pressure.sh bench-e2e.service; do
    e2e_fetch "$B/$f" "/root/$f" || { say "FAIL fetch $f"; e2e_finish; }
done
chmod 600 /root/answers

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
mkdir -p /mnt/root/e2e /mnt/var/log/e2e
# Chromium from the network (simurvan-apps-online) on the first boot would
# take the CPU while the first login is timed, on the side whose mirror
# answers fastest; the GPU job leaves it out for the same reason.
rm -f /mnt/etc/systemd/system/multi-user.target.wants/simurvan-apps-online.service
ln -sf /dev/null /mnt/etc/systemd/system/simurvan-apps-online.service
install -m755 /root/bench-guest.sh /mnt/root/e2e/bench-guest.sh
install -m755 /root/pressure.sh /mnt/root/e2e/pressure.sh
install -m644 /root/bench-e2e.service /mnt/etc/systemd/system/bench-e2e.service
ln -sf ../bench-e2e.service /mnt/etc/systemd/system/multi-user.target.wants/bench-e2e.service
sync
umount -R /mnt
say "INSTALL-DONE"
e2e_finish
