#!/usr/bin/env bash
# Runs inside the simurvan live ISO (archiso's script= boot parameter) for
# the refusal test, refuse-x86_64.sh (ADR 0025 decision 4). The host serves
# SCENARIO (corrupt-medium or secure-boot-on); this checks the verdict the
# installer must give, shows its screens, then asks for an unattended
# install that must be refused. The host then checks the disk is unchanged.
set -uo pipefail
# e2e_serial, e2e_fetch and e2e_finish: live-lib.sh, served in front of
# this file.
e2e_serial

say() { printf 'REFUSE-E2E: %s\n' "$*"; }
B=http://10.0.2.2:8000
e2e_fetch "$B/scenario" /root/scenario || { say "FAIL fetch the scenario"; e2e_finish; }
scenario=$(cat /root/scenario)
e2e_fetch "$B/answers" /root/answers || { say "FAIL fetch the answers"; e2e_finish; }
chmod 600 /root/answers
say "scenario $scenario"

# The medium check's verdict, once it is final.
for _ in $(seq 1 900); do
    grep -qxE 'state=(good|bad|off|unavailable)' /run/simurvan/medium 2>/dev/null && break
    sleep 1
done
medium=$(tr '\n' ' ' </run/simurvan/medium 2>&1)
say "medium: $medium"

case $scenario in
corrupt-medium)
    if grep -qx 'state=bad' /run/simurvan/medium && grep -q 'airootfs.sfs' /run/simurvan/medium; then
        say "PASS the medium check calls the changed airootfs.sfs bad and names it"
    else
        say "FAIL the medium check did not call the changed medium bad: $medium"
    fi
    ;;
secure-boot-on)
    if grep -qx 'state=good' /run/simurvan/medium; then
        say "PASS the medium is good (only Secure Boot stops this install)"
    else
        say "FAIL the medium is not good: $medium"
    fi
    ;;
*) say "FAIL unknown scenario $scenario"; e2e_finish ;;
esac

# The guided installer on the screen: its first screen (the medium's
# verdict, and a stop of the hardware report marked under it: ADR 0084),
# then Enter (held back there on Secure Boot on), for the screenshots.
# No key before the interface reads them (ADR 0153: its log says so; keys
# typed earlier are thrown away).
systemctl mask --runtime --now getty@tty2.service autovt@tty2.service >/dev/null 2>&1 || true
up=$(e2e_tui_count tty2)
TERM=linux openvt -c 2 -s -- /bin/bash -c \
    'env TERM=linux /usr/local/bin/simurvan-installer 2>/root/tui.err' &
if ! e2e_wait 120 e2e_tui_up tty2 "$up"; then
    say "FAIL the installer on tty2 did not read keys within 120 s: $(tr '\n' ' ' </root/tui.err 2>/dev/null)"
fi
echo "E2E-SHOT refuse-$scenario-1-welcome"
sleep 2
echo "E2E-KEYS {ret}"
sleep 3
echo "E2E-SHOT refuse-$scenario-2-enter"
sleep 2
echo "E2E-KEYS {ret}"
sleep 3
echo "E2E-SHOT refuse-$scenario-3-after"
sleep 3
pkill -fx /usr/local/bin/simurvan-installer || true
sleep 2
chvt 1 2>/dev/null || true

# The unattended install must be refused before any disk is touched.
out=$(simurvan-install --answers /root/answers 2>&1)
rc=$?
printf '%s\n' "$out" | sed 's/^/    /'
case $scenario in
corrupt-medium) want='install medium is damaged' ;;
secure-boot-on) want='Secure Boot off' ;;
esac
if ((rc != 0)) && grep -q "$want" <<<"$out"; then
    say "PASS the install was refused (exit $rc): $want"
else
    say "FAIL the install was not refused as expected (exit $rc)"
fi
# The hardware report the installer gathered (and kept in /run) for this
# machine: Secure Boot's stop line where the firmware enforces it.
hw=/run/simurvan/hardware.txt
say "hardware report: $(tr '\t\n' ' |' <"$hw" 2>&1)"
if [[ $scenario == secure-boot-on ]]; then
    if grep -qP '^stop\tsecure boot\ton' "$hw" 2>/dev/null &&
        grep -qE '^ +stop +secure boot: on' <<<"$out"; then
        say "PASS the hardware report has a stop line for Secure Boot on, shown and kept"
    else
        say "FAIL no stop line for Secure Boot on in the hardware report"
    fi
fi
if grep -q 'Simurvan is installed' <<<"$out"; then
    say "FAIL the installer says it installed"
fi
sync
say "REFUSE-DONE"
e2e_finish
