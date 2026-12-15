#!/usr/bin/env bash
# shellcheck disable=SC2015  # `A && pass || fail` is intended: pass never fails
# End-to-end test of moving a systemd-boot install to Limine and back
# (ADR 0021, amendment of 2026-12-01), started at every boot by
# migrate-e2e.service, after simurvan-boot-check. The live ISO made this a
# systemd-boot install with no Limine (migrate-live.sh). State lives in
# /var/log/e2e (@log). Prints "E2E: PASS|FAIL <name>", then
# "E2E-STAGE-DONE <n>" or "E2E-RESULT PASS|FAIL". See migrate-x86_64.sh.
#
#   boot 1  systemd-boot; doctor says so; `simurvan boot migrate` installs
#           limine and sets it up beside systemd-boot (BootNext, trial
#           one-shot, systemd-boot still first); updates wait; the test
#           breaks the trial entry's initramfs
#   boot 2  (no script) the trial through Limine panics and resets
#   boot 3  systemd-boot again by itself; the boot check undid the move;
#           doctor says so; the move again, this time whole
#   boot 4  through Limine (its trial entry); the boot check committed:
#           Limine first in BootOrder and the removable copy; doctor
#   boot 5  through Limine from BootOrder (no BootNext); `--back`
#   boot 6  systemd-boot first again; Limine's config set aside; doctor
#
# Never run this on a real machine.

set -uo pipefail

STATE=/var/log/e2e
mkdir -p "$STATE"
FAILS=0
EFI_GUID=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f

say() { printf 'E2E: %s\n' "$*"; printf '%s\n' "$*" >>"$STATE/log"; }
pass() { say "PASS $1"; }
fail() { say "FAIL $1: $(printf '%s' "${2:-}" | tr '\n' ' ' | cut -c1-3000)"; FAILS=$((FAILS + 1)); echo "$1" >>"$STATE/failed"; }
efivar() { [[ -f /sys/firmware/efi/efivars/$1-$EFI_GUID ]] && tail -c +5 "/sys/firmware/efi/efivars/$1-$EFI_GUID" | iconv -f UTF-16LE -t UTF-8 | tr -d '\0'; }
num_of() { efibootmgr | sed -n "s/^Boot\\([0-9A-Fa-f]\\{4\\}\\)\\*\\{0,1\\} $1\\([[:space:]].*\\)\\{0,1\\}\$/\\1/p" | head -n1; }
first_in_order() { efibootmgr | sed -n 's/^BootOrder: \([0-9A-Fa-f]\{4\}\).*/\1/p'; }
marker_state() { sed -n 's/^state=//p' /boot/simurvan/migration 2>/dev/null; }
out_of() { "$@" 2>&1; echo "exit=$?"; }
finish() {
    if [[ -s $STATE/failed ]] || ((FAILS)); then say "E2E-RESULT FAIL"; else say "E2E-RESULT PASS"; fi
    touch "$STATE/finished"
    sync
}
next() { # next STAGE: the next boot runs STAGE
    echo "$1" >"$STATE/stage"
    sync
    say "E2E-STAGE-DONE $(cat "$STATE/stage.now")"
    systemctl reboot
    exit 0
}
on_systemd_boot() { [[ $(efivar LoaderInfo) == systemd-boot* ]]; }
on_limine() { [[ $(efivar LoaderInfo) == Limine* ]]; }

stage=$(cat "$STATE/stage" 2>/dev/null || echo 1)
echo "$stage" >"$STATE/stage.now"
say "migration stage $stage ($(efivar LoaderInfo), entry $(efivar LoaderEntrySelected))"
efibootmgr >>"$STATE/log" 2>&1

migrate() { # the move, checked up to the restart
    local o sd
    o=$(out_of simurvan boot migrate)
    printf '%s\n' "$o" >>"$STATE/log"
    sd=$(num_of 'Linux Boot Manager')
    grep -q 'exit=0' <<<"$o" && [[ -f /boot/limine/limine.conf && $(marker_state) == trial ]] &&
        [[ $(pacman -Q limine | cut -d' ' -f2) == "$(awk '$1 == "limine" {print $2}' /usr/lib/simurvan-snapshot/pins)" ]] &&
        pass "$1: simurvan boot migrate set Limine up (the pinned $(pacman -Q limine))" || fail "$1: migrate" "$o"
    [[ -n $sd && $(first_in_order) == "$sd" && -n $(num_of Simurvan) ]] &&
        efibootmgr | grep -q "^BootNext: $(num_of Simurvan)" && [[ $(efivar LoaderEntryOneShot) == Advanced-options.New-kernel--trial- ]] &&
        pass "$1: systemd-boot stays first; BootNext is Limine's entry, its trial entry once" ||
        fail "$1: firmware after migrate" "$(efibootmgr) oneshot=$(efivar LoaderEntryOneShot)"
    cmp -s /boot/EFI/BOOT/BOOTX64.EFI /boot/EFI/systemd/systemd-bootx64.efi && [[ -f /boot/loader/entries/simurvan.conf ]] &&
        pass "$1: systemd-boot's removable copy and entry untouched" || fail "$1: systemd-boot touched" "$(ls -la /boot/EFI/BOOT /boot/loader/entries)"
    grep -qxF "    cmdline: $(sed -n 's/^options //p' /boot/loader/entries/simurvan.conf)" /boot/limine/limine.conf &&
        pass "$1: Limine's entries have systemd-boot's command line" || fail "$1: cmdline" "$(cat /boot/limine/limine.conf)"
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
1)
    on_systemd_boot && pass "boot 1: started by systemd-boot ($(efivar LoaderInfo))" || fail "boot 1 loader" "$(efivar LoaderInfo)"
    ! pacman -Q limine >/dev/null 2>&1 && [[ ! -e /boot/limine ]] && pass "no Limine on the machine" || fail "Limine present" "$(pacman -Q limine 2>&1)"
    doc=$(simurvan doctor 2>&1)
    grep -q '^\[ ok \] boot .*systemd-boot' <<<"$doc" && pass "doctor: systemd-boot, and how to move" || fail "doctor on systemd-boot" "$(grep boot <<<"$doc")"
    migrate "first move"
    o=$(out_of timeout 300 simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=[1-9]' <<<"$o" && grep -q 'waits for its trial boot' <<<"$o" &&
        pass "an update waits while the move waits for its trial" || fail "update during the move" "$o"
    doc=$(simurvan doctor 2>&1)
    grep -q '^\[warn\] boot .*waits for its trial boot' <<<"$doc" && pass "doctor: the move waits for its trial boot" ||
        fail "doctor during the move" "$(grep boot <<<"$doc")"
    # The trial must fail: its entry gets an initramfs that cannot boot (a
    # non-empty file of garbage), so the kernel panics and panic=10 resets.
    head -c 4194304 /dev/urandom >/boot/simurvan/e2e-broken.img
    # Simurvan's menu (ADR 0178): the trial is `New kernel (trial)` in its
    # Advanced options directory; any entry line after it ends it.
    awk '/^\/\/New kernel \(trial\)$/ { f = 1; print; next } /^\// { f = 0 }
         f && /^    module_path: boot\(\):\/initramfs-linux.img$/ { $0 = "    module_path: boot():/simurvan/e2e-broken.img" } { print }' \
        /boot/limine/limine.conf >/boot/limine/limine.conf.e2e && mv /boot/limine/limine.conf.e2e /boot/limine/limine.conf
    grep -q 'e2e-broken.img' /boot/limine/limine.conf && pass "the trial entry now loads a broken initramfs" || fail "break the trial"
    say "E2E-NEXT-BOOT-FAILS"
    next 3
    ;;
3)
    on_systemd_boot && pass "boot 3: systemd-boot again, by itself, after the trial panicked" || fail "boot 3 loader" "$(efivar LoaderInfo)"
    [[ $(marker_state) == failed && ! -e /boot/limine/limine.conf && -f /boot/limine/limine.conf.failed ]] &&
        [[ -z $(num_of Simurvan) && -z $(efivar LoaderEntryOneShot) ]] &&
        pass "the boot check undid the move: config set aside, firmware entry gone" ||
        fail "undo after the failed trial" "state=$(marker_state) $(ls /boot/limine 2>&1) $(efibootmgr)"
    journalctl -b -u simurvan-boot-check --no-pager -o cat 2>/dev/null | grep -q 'did not come up' &&
        pass "the boot check said why" || fail "boot check message" "$(journalctl -b -u simurvan-boot-check --no-pager -o cat 2>&1 | tail -n 5)"
    doc=$(simurvan doctor 2>&1)
    grep -q '^\[warn\] boot .*move to Limine was undone' <<<"$doc" && pass "doctor: the move was undone" ||
        fail "doctor after the undo" "$(grep boot <<<"$doc")"
    rm -f /boot/simurvan/e2e-broken.img
    migrate "second move"
    next 4
    ;;
4)
    on_limine && [[ $(efivar LoaderEntrySelected) == Advanced-options.New-kernel--trial- ]] &&
        pass "boot 4: through Limine, its trial entry ($(efivar LoaderInfo))" ||
        fail "boot 4 loader" "$(efivar LoaderInfo) / $(efivar LoaderEntrySelected)"
    [[ $(marker_state) == "done" && $(first_in_order) == "$(num_of Simurvan)" ]] &&
        cmp -s /boot/EFI/BOOT/BOOTX64.EFI /usr/share/limine/BOOTX64.EFI && [[ -z $(efivar LoaderEntryOneShot) ]] &&
        pass "the boot check committed: Limine first in BootOrder and the removable copy" ||
        fail "commit" "state=$(marker_state) $(efibootmgr)"
    [[ -f /boot/EFI/BOOT/BOOTX64.EFI.systemd-boot && -f /boot/loader/entries/simurvan.conf ]] &&
        pass "systemd-boot's files are kept for the way back" || fail "kept for the way back" "$(ls /boot/EFI/BOOT)"
    doc=$(simurvan doctor 2>&1)
    echo "$doc" >"$STATE/doctor-4"
    grep -q '^\[ ok \] boot .*this boot came through Limine' <<<"$doc" && pass "doctor: boot through Limine" ||
        fail "doctor on Limine" "$(grep boot <<<"$doc")"
    next 5
    ;;
5)
    on_limine && [[ $(efivar LoaderEntrySelected) == Simurvan ]] && ! efibootmgr | grep -q '^BootNext' &&
        pass "boot 5: Limine from BootOrder, the normal entry" || fail "boot 5 loader" "$(efivar LoaderInfo) / $(efivar LoaderEntrySelected)"
    o=$(out_of simurvan boot migrate --back)
    printf '%s\n' "$o" >>"$STATE/log"
    sd=$(num_of 'Linux Boot Manager')
    grep -q 'exit=0' <<<"$o" && [[ -n $sd && $(first_in_order) == "$sd" && -z $(num_of Simurvan) ]] &&
        cmp -s /boot/EFI/BOOT/BOOTX64.EFI /boot/EFI/systemd/systemd-bootx64.efi &&
        [[ ! -e /boot/limine/limine.conf && -f /boot/limine/limine.conf.off && ! -e /boot/simurvan/migration ]] &&
        pass "--back: systemd-boot first, its removable copy back, Limine's config set aside" || fail "--back" "$o $(efibootmgr)"
    next 6
    ;;
6)
    on_systemd_boot && pass "boot 6: systemd-boot again after --back" || fail "boot 6 loader" "$(efivar LoaderInfo)"
    doc=$(simurvan doctor 2>&1)
    grep -q '^\[ ok \] boot .*systemd-boot' <<<"$doc" && pass "doctor: systemd-boot" || fail "doctor after --back" "$(grep boot <<<"$doc")"
    finish
    say "E2E-STAGE-DONE 6"
    poweroff
    ;;
*) say "nothing left to do" ;;
esac
