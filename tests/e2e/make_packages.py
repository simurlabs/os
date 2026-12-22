#!/usr/bin/env python3
"""Build the tiny pacman packages the end-to-end test upgrades between.

e2e-canary owns /usr/bin/qs (the health check runs `qs --version`) and
/usr/share/e2e/version. Versions:

  1  the installed baseline
  2  a good upgrade; its install script also changes the initramfs, as a
     kernel upgrade would, so rollback must put the old one back
  3  a bad upgrade: qs no longer starts (health check must undo it)
  4  a bad upgrade: its install script deletes /boot/initramfs-linux.img
     (health check must undo it and put the kernel files back), and
     writes app data under /var/lib, as a service running meanwhile would
     (the undo must keep it, ADR 0260)
  5  an upgrade cut off by a power cut: its install script deletes the
     initramfs, says so in /run/e2e-in-scriptlet and hangs, so the test can
     cut the power while pacman is half done (recovery at the next boot
     must undo it)
  6  a good upgrade like 2 (the initramfs changes): its first boot is a
     trial on Limine (ADR 0021), confirmed by simurvan-boot-check
  7  a good upgrade, offered while the EFI partition is full, read-only,
     unmounted or its config broken: every update must refuse it before
     anything changes
  8  a bad upgrade the health check cannot see: its install script
     replaces the initramfs with zeros (non-empty, unbootable). The trial
     boot panics, and the next boot must be the previous kernel's slot
  9  a bad upgrade: its install script overwrites the kernel image with
     zeros (non-empty; Limine would refuse it and wait for a key). The
     health check must see it has no boot signature and undo it
  10 the fix after 8: its install script builds the initramfs again
     (mkinitcpio -P). Offered while 8's trial is recorded as failed and the
     previous kernel's slot is the default: that slot must stay the
     fallback, and the trial of the rebuilt initramfs answers the failure

With --no-qs the packages own only /usr/share/e2e/version (for a real
simurvan install, where quickshell owns /usr/bin/qs) and version 3 is not
built.

Usage: make_packages.py [--no-qs] OUT_DIR
"""

import io
import sys
import tarfile
import time
from pathlib import Path

QS_OK = "#!/bin/sh\necho \"qs (e2e canary) $(cat /usr/share/e2e/version)\"\n"
QS_BROKEN = "#!/bin/sh\necho 'qs: error while loading shared libraries: libQt6Core.so.6' >&2\nexit 127\n"

INSTALL = {
    # Zero padding after a cpio archive is allowed, so the initramfs still
    # boots on a real machine.
    2: "post_upgrade() {\n  head -c 512 /dev/zero >> /boot/initramfs-linux.img\n}\n",
    4: "post_upgrade() {\n  rm -f /boot/initramfs-linux.img\n  mkdir -p /var/lib/e2e-app\n  echo 4 > /var/lib/e2e-app/during-update\n}\n",
    5: "post_upgrade() {\n  rm -f /boot/initramfs-linux.img\n  touch /run/e2e-in-scriptlet\n  sleep 3600\n}\n",
    6: "post_upgrade() {\n  head -c 512 /dev/zero >> /boot/initramfs-linux.img\n}\n",
    8: "post_upgrade() {\n  head -c 65536 /dev/zero > /boot/initramfs-linux.img\n}\n",
    9: "post_upgrade() {\n  head -c 1048576 /dev/zero > /boot/vmlinuz-linux\n}\n",
    10: "post_upgrade() {\n  mkinitcpio -P\n}\n",
}


def add(tar: tarfile.TarFile, name: str, data: bytes, mode: int) -> None:
    info = tarfile.TarInfo(name)
    info.size = len(data)
    info.mode = mode
    info.mtime = int(time.time())
    info.uid = info.gid = 0
    info.uname = info.gname = "root"
    tar.addfile(info, io.BytesIO(data))


def dirent(tar: tarfile.TarFile, name: str) -> None:
    info = tarfile.TarInfo(name)
    info.type = tarfile.DIRTYPE
    info.mode = 0o755
    info.mtime = int(time.time())
    tar.addfile(info)


def build(out: Path, ver: int, with_qs: bool) -> Path:
    qs = QS_BROKEN if ver == 3 else QS_OK
    files = {"usr/share/e2e/version": (f"{ver}\n".encode(), 0o644)}
    if with_qs:
        files["usr/bin/qs"] = (qs.encode(), 0o755)
    size = sum(len(d) for d, _ in files.values())
    pkginfo = (
        "pkgname = e2e-canary\n"
        "pkgbase = e2e-canary\n"
        f"pkgver = {ver}-1\n"
        "pkgdesc = simurvan end-to-end test canary\n"
        "url = https://github.com/simurlabs/os\n"
        f"builddate = {int(time.time())}\n"
        "packager = simurvan e2e\n"
        f"size = {size}\n"
        "arch = any\n"
        "license = GPL-3.0-only\n"
    )
    path = out / f"e2e-canary-{ver}-1-any.pkg.tar.gz"
    with tarfile.open(path, "w:gz", format=tarfile.GNU_FORMAT) as tar:
        add(tar, ".PKGINFO", pkginfo.encode(), 0o644)
        if ver in INSTALL:
            add(tar, ".INSTALL", INSTALL[ver].encode(), 0o644)
        for d in ["usr", "usr/bin", "usr/share", "usr/share/e2e"]:
            if d != "usr/bin" or with_qs:
                dirent(tar, d)
        for name, (data, mode) in files.items():
            add(tar, name, data, mode)
    return path


def main() -> int:
    args = sys.argv[1:]
    with_qs = "--no-qs" not in args
    args = [a for a in args if a != "--no-qs"]
    if len(args) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    out = Path(args[0])
    out.mkdir(parents=True, exist_ok=True)
    for v in (1, 2, 3, 4, 5, 6, 7, 8, 9, 10):
        if v == 3 and not with_qs:
            continue
        print(build(out, v, with_qs))
    return 0


if __name__ == "__main__":
    sys.exit(main())
