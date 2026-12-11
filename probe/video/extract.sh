#!/usr/bin/env bash
# Probe: read what the installed system kept (its journal, the install's
# logs, the desktop's outputs) from the VM's disk after it powered off.
#   sudo probe/video/extract.sh WORK_DIR
set -uo pipefail
W=${1:?work}
out=$W/guest
mkdir -p "$out"
modprobe nbd max_part=8
qemu-nbd --read-only --connect=/dev/nbd0 "$W/disk.qcow2" || exit 0
sleep 2; partprobe /dev/nbd0 2>/dev/null; udevadm settle
lsblk -f /dev/nbd0 >"$out/lsblk.txt" 2>&1
root=$(blkid -o device -t TYPE=btrfs /dev/nbd0p* 2>/dev/null | head -n1)
m=$(mktemp -d)
if [[ -n $root ]] && mount -o ro,subvol=@ "$root" "$m"; then
    mount -o ro,subvol=@log "$root" "$m/var/log" 2>/dev/null
    mount -o ro,subvol=@home "$root" "$m/home" 2>/dev/null
    btrfs subvolume list "$m" >"$out/subvolumes.txt" 2>&1
    cp -r "$m/var/log/simurvan" "$out/var-log-simurvan" 2>/dev/null
    for b in -1 0; do :; done
    chroot "$m" journalctl --directory=/var/log/journal -o short-monotonic --no-pager >"$out/journal-all.log" 2>&1 ||
        journalctl --directory="$m/var/log/journal" -o short-monotonic --no-pager >"$out/journal-all.log" 2>&1
    chroot "$m" journalctl --directory=/var/log/journal -p warning -o short-monotonic --no-pager >"$out/journal-warnings.log" 2>&1
    chroot "$m" journalctl --directory=/var/log/journal --list-boots --no-pager >"$out/boots.txt" 2>&1
    cp "$m"/home/*/probe-out.txt "$out/" 2>/dev/null
    find "$m/home" -maxdepth 6 \( -name '*.log' -o -name '*.txt' \) -size -5M 2>/dev/null | head -n 50 >"$out/home-logs.list"
    while read -r f; do d="$out/home${f#"$m/home"}"; mkdir -p "$(dirname "$d")"; cp "$f" "$d"; done <"$out/home-logs.list"
    cat "$m/etc/os-release" >"$out/os-release.txt" 2>/dev/null
    chroot "$m" pacman -Q >"$out/packages.txt" 2>/dev/null
    cp "$m/etc/vconsole.conf" "$m/etc/locale.conf" "$out/" 2>/dev/null
    cat "$m/etc/hostname" "$m/etc/localtime" 2>/dev/null | head -c 200 >"$out/hostname.txt"
    readlink "$m/etc/localtime" >>"$out/hostname.txt"
    umount -R "$m"
fi
qemu-nbd --disconnect /dev/nbd0
chmod -R a+rX "$out"
ls -laR "$out" | head -n 80
