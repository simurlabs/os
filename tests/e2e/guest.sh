#!/usr/bin/env bash
# shellcheck disable=SC2015  # `A && pass || fail` is intended: pass never fails
# End-to-end test of `simurvan update` and `simurvan rollback`, run inside a
# disposable aarch64 VM (the pinned Arch Linux Ports copy, ADR 0016) on real
# btrfs, snapper and pacman. Started at boot
# by e2e.service; state lives in /var/log/e2e (the @log subvolume), which a
# rollback of @ does not touch. Prints "E2E: PASS|FAIL <name>" lines to the
# console and ends with "E2E-RESULT PASS|FAIL" or "E2E-STAGE-DONE <n>".
#
# Never run this on a real machine: it rewrites pacman.conf and /boot, and
# installs and removes test packages.

set -uo pipefail

STATE=/var/log/e2e
POOL=/root/e2e/pool          # all canary package versions
REPO=/srv/e2e                # the [e2e] repository pacman sees
BOOTSTASH=/root/e2e/boot     # kernel files to place in /boot
mkdir -p "$STATE"
FAILS=0

say() { printf 'E2E: %s\n' "$*"; printf '%s\n' "$*" >>"$STATE/log"; }
pass() { say "PASS $1"; }
fail() { say "FAIL $1: ${2:-}"; FAILS=$((FAILS + 1)); echo "$1" >>"$STATE/failed"; }
check() { # check <name> <cmd...>
    local name=$1; shift
    if "$@" >>"$STATE/log" 2>&1; then pass "$name"; else fail "$name" "command failed: $*"; fi
}
out_of() { "$@" 2>&1; echo "exit=$?"; }

publish() { # publish <version>: the repo offers exactly this canary version
    rm -f "$REPO"/*
    cp "$POOL/e2e-canary-$1-1-any.pkg.tar.gz" "$REPO/"
    repo-add -q "$REPO/e2e.db.tar.gz" "$REPO"/e2e-canary-*.pkg.tar.gz
}

# After a failed undo: what snapper saw and what is on disk.
diagnose() {
    local pre post
    pre=$(grep -oE 'snapshot [0-9]+' <<<"$1" | head -n1 | grep -oE '[0-9]+')
    [[ -n $pre ]] || return 0
    post=$((pre + 1))
    {
        echo "--- diagnose $pre..$post"
        snapper --no-dbus -c root list
        snapper --no-dbus -c root status "$pre..$post"
        ls -li /usr/bin/qs "/.snapshots/$pre/snapshot/usr/bin/qs" "/.snapshots/$post/snapshot/usr/bin/qs"
        head -n3 /usr/bin/qs "/.snapshots/$pre/snapshot/usr/bin/qs"
        cat /usr/share/e2e/version "/.snapshots/$pre/snapshot/usr/share/e2e/version"
        echo "--- undochange again, verbose"
        snapper -v --no-dbus -c root undochange "$pre..$post"
        head -n3 /usr/bin/qs
        echo "--- end diagnose"
    } 2>&1 | tee -a "$STATE/log"
}

canary() { pacman -Q e2e-canary 2>/dev/null | awk '{print $2}'; }
sha() { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }
finish() {
    if ((FAILS == 0)) && [[ ! -s $STATE/failed ]]; then
        say "E2E-RESULT PASS"; echo "E2E-RESULT PASS"
    else
        say "E2E-RESULT FAIL ($(sort -u "$STATE/failed" | tr '\n' ' '))"; echo "E2E-RESULT FAIL"
    fi
    echo finished >"$STATE/finished"
    sync; systemctl poweroff
}

stage1() {
    say "stage 1: set up the machine as the simurvan installer would"
    pacman-key --init >/dev/null 2>&1
    cp "$BOOTSTASH"/* /boot/
    # The root filesystem comes from the pinned aarch64 copy (ADR 0016,
    # packaging/aarch64-rootfs.sh) with these already in: the VM needs no
    # network and runs exactly the copied files.
    check "snapper, btrfs-progs, pacman-contrib, fakeroot from the pinned copy" \
        pacman -Q snapper btrfs-progs pacman-contrib fakeroot
    pacman -Q snapper >/dev/null 2>&1 || finish

    # ADR 0018, step 5: simurvan comes from [simurvan] as built for aarch64,
    # and pacman.conf is what pacman-repo.sh writes on aarch64 (the pinned
    # copy and the channel's aarch64 release, no Arch server), which doctor
    # accepts. Checked before the test swaps pacman.conf for its own.
    check "simurvan is the aarch64 package" bash -c "pacman -Qi simurvan | grep -qE '^Architecture +: aarch64\$'"
    check "every simurvan file as packaged" pacman -Qkk simurvan
    check "pacman.conf: [simurvan] reads testing-aarch64" grep -qE '^Server = .*/testing-aarch64$' /etc/pacman.conf
    check "pacman.conf: the base from the pinned copy only" bash -c \
        "grep -qx '\[simurvan-core\]' /etc/pacman.conf && grep -qx '\[simurvan-extra\]' /etc/pacman.conf && ! grep -qE '^[[:space:]]*\[(core|extra|multilib)\]' /etc/pacman.conf"
    local d0
    d0=$(simurvan doctor 2>&1)
    printf '%s\n' "$d0" >>"$STATE/log"
    grep -qE '^\[ ok \] arch-snapshot.*aarch64' <<<"$d0" && pass "doctor: the aarch64 base from the pinned copy" ||
        fail "doctor: arch-snapshot on aarch64" "$(grep arch-snapshot <<<"$d0")"

    # The installer's setup_snapper_root (Arch wiki: Configuration of snapper
    # and mount point), on the live system.
    umount /.snapshots && rmdir /.snapshots &&
        snapper --no-dbus -c root create-config / &&
        btrfs subvolume delete /.snapshots >/dev/null &&
        mkdir -m 750 /.snapshots && mount /.snapshots &&
        pass "snapper config with @snapshots" || fail "snapper config with @snapshots"

    # From here on pacman only sees the test repository.
    cp /etc/pacman.conf /etc/pacman.conf.base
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
    check "install canary 1" pacman -Sy --noconfirm e2e-canary
    check "first copy of /boot" simurvan boot backup

    local doc
    doc=$(simurvan doctor 2>&1)
    printf '%s\n' "$doc" >>"$STATE/log"
    grep -q '^\[ ok \] rollback' <<<"$doc" && pass "doctor: rollback layout ok" || fail "doctor: rollback layout" "$(grep rollback <<<"$doc")"

    sha /boot/initramfs-linux.img >"$STATE/initramfs.orig"
    echo "before-update" >/etc/e2e-marker

    # A. dry run, as an ordinary user, changes nothing.
    publish 2
    local o
    o=$(out_of runuser -u nobody -- simurvan update --dry-run)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'e2e-canary 1-1 -> 2-1' <<<"$o" && grep -q 'exit=0' <<<"$o" && [[ $(canary) == 1-1 ]] &&
        pass "A dry run lists the upgrade and changes nothing" || fail "A dry run" "$o"

    # B. a good upgrade (it also changes the initramfs, like a kernel update).
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    local pre
    pre=$(sed -nE 's/^Updated\. Snapshots ([0-9]+) \(before\).*/\1/p' <<<"$o")
    if grep -q 'exit=0' <<<"$o" && [[ $(canary) == 2-1 && -n $pre ]] &&
        [[ $(sha /boot/initramfs-linux.img) != $(cat "$STATE/initramfs.orig") ]] &&
        [[ $(sha /var/lib/simurvan/boot/initramfs-linux.img) == $(sha /boot/initramfs-linux.img) ]]; then
        pass "B good update applied, /boot copy follows the new initramfs (snapshot $pre)"
        echo "$pre" >"$STATE/pre_b"
    else
        fail "B good update" "$o"
    fi
    echo "after-update" >/etc/e2e-marker
    sha /boot/initramfs-linux.img >"$STATE/initramfs.v2"

    # C. an upgrade that breaks a program the desktop needs is undone.
    publish 3
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    if grep -q 'exit=1' <<<"$o" && grep -q 'qs does not start' <<<"$o" && [[ $(canary) == 2-1 ]] && qs --version >/dev/null 2>&1 &&
        [[ $(cat /usr/share/e2e/version) == 2 ]]; then
        pass "C broken program detected and undone in place"
    else
        fail "C broken program undo" "$o"
        diagnose "$o"
    fi

    # D. an upgrade that deletes the initramfs is undone, /boot included.
    publish 4
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=1' <<<"$o" && grep -q 'initramfs-linux.img is missing' <<<"$o" && [[ $(canary) == 2-1 ]] &&
        [[ $(cat /usr/share/e2e/version) == 2 ]] &&
        [[ $(sha /boot/initramfs-linux.img) == $(cat "$STATE/initramfs.v2") ]] &&
        pass "D deleted initramfs detected, undone, kernel files back in /boot" || fail "D boot undo" "$o"
    # ADR 0260: what a service wrote under /var/lib during that update is
    # app data, kept by the undo.
    [[ $(cat /var/lib/e2e-app/during-update 2>/dev/null) == 4 ]] && grep -q 'App and service data' <<<"$o" &&
        pass "D app data written during the undone update is kept" || fail "D app data kept" "$(ls -la /var/lib/e2e-app 2>&1) $o"

    # E-G. refusals change nothing.
    install -d -m 0700 /run/simurvan/lock
    exec 9>/run/simurvan/lock/update
    flock 9
    o=$(out_of simurvan update -y 9>&-)
    exec 9>&-
    # shellcheck disable=SC2016  # literal backticks in simurvan's message
    grep -q 'exit=1' <<<"$o" && grep -q 'another `simurvan update` is running' <<<"$o" &&
        pass "E a second update is refused while one runs" || fail "E update lock" "$o"
    touch /var/lib/pacman/db.lck
    o=$(out_of simurvan update -y)
    rm -f /var/lib/pacman/db.lck
    grep -q 'exit=1' <<<"$o" && grep -q 'pacman is running' <<<"$o" &&
        pass "F update refused while pacman holds its lock" || fail "F pacman lock" "$o"
    o=$(out_of runuser -u nobody -- simurvan update -y)
    grep -q 'exit=2' <<<"$o" && grep -q 'needs root' <<<"$o" &&
        pass "G update refused without root" || fail "G root" "$o"

    o=$(out_of simurvan rollback --list)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -qE "^ +$(cat "$STATE/pre_b" 2>/dev/null || echo X) " <<<"$o" &&
        pass "rollback --list shows the pre-update snapshot" || fail "rollback --list" "$o"

    # H. roll back to before update B; takes effect at the next boot.
    # App data written after that snapshot must move to the restored root
    # as this one shuts down (ADR 0260).
    echo "after-b" >/var/lib/e2e-app/after-snapshot
    pre=$(cat "$STATE/pre_b" 2>/dev/null || echo 0)
    o=$(out_of simurvan rollback "$pre")
    printf '%s\n' "$o" >>"$STATE/log"
    if grep -q 'exit=0' <<<"$o" && [[ $(sha /boot/initramfs-linux.img) == $(cat "$STATE/initramfs.orig") ]]; then
        pass "H rollback to $pre prepared, its initramfs is back in /boot"
    else
        fail "H rollback" "$o"
    fi
    echo 2 >"$STATE/stage"
    echo "E2E-STAGE-DONE 1"
    sync; systemctl poweroff
}

stage2() {
    say "stage 2: booted after the rollback"
    [[ $(findmnt -no FSROOT /) == /@ ]] && pass "root is the subvolume @" || fail "root subvolume" "$(findmnt -no FSROOT /)"
    [[ $(canary) == 1-1 ]] && pass "packages are as before update B (canary 1-1)" || fail "rolled back packages" "$(canary)"
    [[ $(cat /etc/e2e-marker 2>/dev/null) == before-update ]] && pass "files in / are as before update B" || fail "rolled back files" "$(cat /etc/e2e-marker 2>/dev/null)"
    [[ $(sha /boot/initramfs-linux.img) == $(cat "$STATE/initramfs.orig") ]] && pass "/boot holds that snapshot's initramfs" || fail "rolled back /boot"
    local top=/run/e2e-top kept
    mkdir -p "$top" && mount -o subvolid=5 /dev/vda "$top"
    kept=$(find "$top" -maxdepth 1 -name '@.broken-*' -printf '%f\n' | head -n1)
    [[ -n $kept && -f $top/$kept/etc/e2e-marker && $(cat "$top/$kept/etc/e2e-marker") == after-update ]] &&
        pass "the previous root is kept as $kept" || fail "kept root" "$(ls "$top")"
    [[ -n $kept && ! -e $top/$kept/var/lib/e2e-app ]] &&
        pass "the kept root holds no app data any more" || fail "app data left in the kept root" "$(ls "$top/$kept/var/lib" 2>&1)"
    umount "$top"
    [[ $(cat /var/lib/e2e-app/after-snapshot 2>/dev/null) == after-b && $(cat /var/lib/e2e-app/during-update 2>/dev/null) == 4 ]] &&
        pass "app data written after the snapshot survived the rollback (ADR 0260)" || fail "app data after rollback" "$(ls -la /var/lib/e2e-app 2>&1)"
    btrfs subvolume show /var/lib/e2e-app >/dev/null 2>&1 &&
        pass "the app's data is its own subvolume" || fail "app data subvolume" "$(btrfs subvolume show /var/lib/e2e-app 2>&1)"
    ! grep -E '[[:space:]]btrfs[[:space:]]' /etc/fstab | grep -q subvolid= && pass "fstab mounts by name" || fail "fstab"
    local pre
    pre=$(cat "$STATE/pre_b")
    snapper --no-dbus -c root list | grep -qE "^ *$pre " && pass "snapshots survived the rollback" || fail "snapshots kept"
    local doc
    doc=$(simurvan doctor 2>&1)
    grep -q '^\[ ok \] rollback' <<<"$doc" && pass "doctor: rollback layout still ok" || fail "doctor after rollback" "$(grep rollback <<<"$doc")"
    grep -q '^\[ ok \] app-data' <<<"$doc" && pass "doctor: no app data left behind" || fail "doctor app-data" "$(grep -A3 app-data <<<"$doc")"

    # The rolled-back system updates normally again.
    publish 2
    local o
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=0' <<<"$o" && [[ $(canary) == 2-1 ]] && pass "I update works after the rollback" || fail "I update after rollback" "$o"
    sha /boot/initramfs-linux.img >"$STATE/initramfs.i"

    # J. power cut in the middle of pacman. Canary 5's install script
    # deletes the initramfs and hangs; while it hangs the power goes (sysrq
    # b: no sync, no unmount). The next boot must undo the half-done update.
    publish 5
    echo 3 >"$STATE/stage"
    sync
    rm -f /run/e2e-in-scriptlet
    simurvan update -y >>"$STATE/log" 2>&1 &
    local waited=0
    while [[ ! -e /run/e2e-in-scriptlet ]] && ((waited < 600)); do sleep 1; waited=$((waited + 1)); done
    if [[ ! -e /run/e2e-in-scriptlet ]]; then
        fail "J reach the middle of pacman" "the canary 5 install script never ran"
        finish
    fi
    grep -q '^phase=pacman$' /var/lib/simurvan/update/journal &&
        pass "J the journal says pacman while pacman runs" || fail "J journal phase" "$(cat /var/lib/simurvan/update/journal)"
    [[ ! -e /boot/initramfs-linux.img ]] && pass "J the half-done update broke /boot" || fail "J canary 5 did not run"
    sync "$STATE/log"
    echo "E2E-STAGE-DONE 2"
    echo 1 >/proc/sys/kernel/sysrq
    echo b >/proc/sysrq-trigger
    sleep 60
}

stage3() {
    say "stage 3: booted after a power cut in the middle of an update"
    local j
    j=$(cat /var/lib/simurvan/update/journal 2>/dev/null)
    printf '%s\n' "$j" >>"$STATE/log"
    journalctl -b -u simurvan-update-recover.service --no-pager >>"$STATE/log" 2>&1
    grep -q '^phase=finished$' <<<"$j" && grep -q 'undone' <<<"$j" &&
        pass "K the boot service undid the interrupted update" || fail "K recovery at boot" "$j"
    [[ $(canary) == 2-1 && $(cat /usr/share/e2e/version) == 2 ]] &&
        pass "K packages and files are as before the cut (canary 2-1)" || fail "K packages after recovery" "$(canary)"
    [[ $(sha /boot/initramfs-linux.img) == $(cat "$STATE/initramfs.i") ]] &&
        pass "K /boot has the initramfs from before the cut" || fail "K /boot after recovery"
    [[ ! -e /var/lib/pacman/db.lck ]] && pass "K pacman's stale lock is gone" || fail "K db.lck left behind"
    local doc o
    doc=$(simurvan doctor 2>&1)
    grep -q '^\[ ok \] update' <<<"$doc" && pass "K doctor: no unfinished update" || fail "K doctor update" "$(grep update <<<"$doc")"
    o=$(out_of simurvan update --recover)
    grep -q 'exit=0' <<<"$o" && grep -q 'No unfinished update' <<<"$o" &&
        pass "K recovering again is a no-op" || fail "K recover twice" "$o"
    publish 2
    o=$(out_of simurvan update -y)
    printf '%s\n' "$o" >>"$STATE/log"
    grep -q 'exit=0' <<<"$o" && pass "K updates work again after recovery" || fail "K update after recovery" "$o"
    # The journal changed between that update's pre and post snapshots; the
    # snapper filter must hide it, or undochange would rewind it mid-undo.
    local n st
    n=$(snapper --no-dbus --csvout -c root list --columns number | tail -n1)
    st=$(snapper --no-dbus -c root status "$((n - 1))..$n" 2>&1)
    printf '%s\n' "$st" >>"$STATE/log"
    ! grep -q '/var/lib/simurvan/update' <<<"$st" && grep -q '/var/lib/simurvan/update' /etc/snapper/filters/simurvan.txt &&
        pass "K snapper does not see the update journal" || fail "K snapper filter" "$st"
    finish
}

case $(cat "$STATE/stage" 2>/dev/null || echo 1) in
    1) stage1 ;;
    2) stage2 ;;
    3) stage3 ;;
    *) say "nothing to do" ;;
esac
