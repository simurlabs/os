#!/usr/bin/env bash
# The hardware harness's installed-system half (ADR 0068 decision 7),
# started once at the installed system's first boot by hardware-e2e.service,
# after the boot's own hardware check (ADR 0046) and the first-boot setup.
# hardware-live.sh put it there. Never run this on a real machine.
#
# It asserts nothing itself: it writes what the installed system is and
# decided into /var/log/e2e/installed, as one tar on the harness's
# virtio-serial port (org.simurvan.hardware.0), and powers off. The runner
# (hardware-x86_64.sh) holds it to the machine file with check.py:
#
#   facts.sh's files       what Linux reads of the machine at this boot
#   hardware-plan.json     the install's record (ADR 0042)
#   plan.json              simurvan hardware plan --json, made now
#   hardware-check.txt     simurvan hardware check (read only)
#   later-state.txt        simurvan-hardware-later's state after one run,
#                          when a row waits for a network (- when none)
#   pacman.txt             the installed packages, one name a line
#   enabled.txt            the enabled unit files, one a line
#   doctor.txt             simurvan doctor, whole
#   notice.txt             the desktop's notice (hardware-notice), run once
#                          after the later run with notify-send.sh in front
#                          of notify-send: one line a notification
#   dmesg.txt              the kernel's log of this boot, for a red run
#
# Prints "HW-E2E: <what>" lines, the last "HW-E2E: FACTS-SENT <port>" or
# "HW-E2E: FAIL <why>".

set -uo pipefail

OUT=/var/log/e2e/installed
PORT_NAME=org.simurvan.hardware.0
say() { printf 'HW-E2E: %s\n' "$*"; }
# This boot is the only one: a second would collect again over the first.
mkdir -p /var/log/e2e
[[ -e /var/log/e2e/finished ]] && exit 0
touch /var/log/e2e/finished
sync

# shellcheck source=tests/e2e/hardware/facts.sh
. /root/e2e/facts.sh
rm -rf "$OUT"
mkdir -p "$OUT"
hw_identity "$OUT" || say "FAIL read the installed system's facts"
cp /var/lib/simurvan/hardware-plan.json "$OUT/" 2>/dev/null || say "no /var/lib/simurvan/hardware-plan.json"
simurvan hardware plan --json >"$OUT/plan.json" 2>"$OUT/plan.err" || say "simurvan hardware plan --json failed: $(cat "$OUT/plan.err")"
simurvan hardware check >"$OUT/hardware-check.txt" 2>&1 || say "simurvan hardware check exited $?"
# A row left for the first boot with a network: its timer would start the
# service a minute after boot. Run it once now, as the timer would: with
# no network card it must keep waiting, and say so in its state.
if [[ -e /etc/systemd/system/timers.target.wants/simurvan-hardware-later.timer ]]; then
    systemctl start simurvan-hardware-later.service || say "simurvan-hardware-later.service failed"
    cat /var/lib/simurvan/hardware-later.state >"$OUT/later-state.txt" 2>/dev/null || echo - >"$OUT/later-state.txt"
else
    echo - >"$OUT/later-state.txt"
fi
# The desktop's word on what waits (hardware-notice, started with the
# desktop): once, as the first login would see it after that run, with
# the stand-in notify-send writing each notification down.
mkdir -p /run/e2e-notice/bin
install -m755 /root/e2e/notify-send.sh /run/e2e-notice/bin/notify-send
: >"$OUT/notice.txt"
HW_NOTICE_OUT=$OUT/notice.txt PATH=/run/e2e-notice/bin:$PATH HOME=/root \
    SIMURVAN_HW_NOTICE_ONCE=1 SIMURVAN_HW_TOLD=/run/e2e-notice/told SIMURVAN_HW_TOLD_MODULES=/run/e2e-notice/told-modules \
    bash /usr/share/simurvan/bin/hardware-notice >"$OUT/notice.err" 2>&1 || say "hardware-notice exited $?"
pacman -Qq >"$OUT/pacman.txt" 2>&1
systemctl list-unit-files --state=enabled --no-legend --plain 2>/dev/null | awk '{print $1}' >"$OUT/enabled.txt"
simurvan doctor >"$OUT/doctor.txt" 2>&1
dmesg >"$OUT/dmesg.txt" 2>&1
say "doctor's hardware check:"
awk '/^\[/ { on = ($0 ~ /^\[....\] hardware /) } on' "$OUT/doctor.txt" | sed 's/^/HW-E2E:   /'

port=$(hw_port "$PORT_NAME") || { say "FAIL no $PORT_NAME port to send the facts on"; systemctl poweroff; exit 0; }
if tar -cf "$port" -C /var/log/e2e installed; then
    say "FACTS-SENT $port"
else
    say "FAIL writing the facts to $port"
fi
sync
systemctl poweroff
