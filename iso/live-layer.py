#!/usr/bin/env python3
"""The live system's own layer over the system image (ADR 0089, S1c).

    iso/live-layer.py LIVE IMAGE_ROOT OUT_DIR

LIVE        the live root mkarchiso built (work/x86_64/airootfs)
IMAGE_ROOT  the block image's root subvolume as it is staged (STAGE/@):
            what the live system sees from root.btrfs, mounted read-only
OUT_DIR     where it writes, for mksquashfs (iso/live-root.sh):
              exclude.list  LIVE's files the image shows exactly as LIVE
                            has them (mksquashfs -wildcards -ef): left out
                            of the layer, read from the image
              whiteout.pseudo  overlayfs whiteouts (a character device
                            0:0, mksquashfs -pf) for what the image has and
                            LIVE does not: hidden in the live root
              from-image.list  the same paths as exclude.list, plain, for
                            iso/build.sh's checks of the live root

The live root is overlayfs: this layer over IMAGE_ROOT, a tmpfs over
both. It shows exactly LIVE: every path of LIVE, with LIVE's type, content,
mode, owner, extended attributes and link target, and nothing else.
A file of LIVE leaves the layer only when IMAGE_ROOT has the same path with
all of these equal (its time may differ; nothing in the live system reads
it). Every directory of LIVE stays in the layer (its own mode and owner,
merged with the image's). A file whose name this script cannot hand to
mksquashfs safely stays in the layer: keeping is always right, only
larger. A file with more than one name (a hard link) leaves the layer only
when every name of it does. A whiteout whose name cannot be written stops
the script: then the live root could not be exactly LIVE, and the build
keeps the whole live root instead (exit 1).

Prints one line of counts and sizes. Exit 0 done, 1 cannot be exact,
2 wrong call.
"""

import os
import re
import stat
import sys

SAFE = re.compile(r"^[A-Za-z0-9._+@%,:=~-]+$")
CHUNK = 1 << 20


def safe(rel):
    parts = rel.split("/")
    return all(SAFE.match(p) and p not in (".", "..") and not p.startswith("...") for p in parts)


def xattrs(path):
    try:
        names = os.listxattr(path, follow_symlinks=False)
    except OSError:
        return {}
    out = {}
    for n in names:
        try:
            out[n] = os.getxattr(path, n, follow_symlinks=False)
        except OSError:
            out[n] = None
    return out


def same_bytes(a, b, size):
    if size == 0:
        return True
    with open(a, "rb") as fa, open(b, "rb") as fb:
        while True:
            x = fa.read(CHUNK)
            y = fb.read(CHUNK)
            if x != y:
                return False
            if not x:
                return True


def same(live, image, ls):
    """Whether IMAGE shows exactly what LIVE has at this path (ls: LIVE's lstat)."""
    try:
        im = os.lstat(image)
    except FileNotFoundError:
        return False
    if stat.S_IFMT(ls.st_mode) != stat.S_IFMT(im.st_mode):
        return False
    if (ls.st_uid, ls.st_gid) != (im.st_uid, im.st_gid):
        return False
    if stat.S_ISLNK(ls.st_mode):
        return os.readlink(live) == os.readlink(image) and xattrs(live) == xattrs(image)
    if not stat.S_ISREG(ls.st_mode):
        return False  # devices, fifos, sockets: kept, they are few
    if stat.S_IMODE(ls.st_mode) != stat.S_IMODE(im.st_mode) or ls.st_size != im.st_size:
        return False
    if xattrs(live) != xattrs(image):
        return False
    return same_bytes(live, image, ls.st_size)


def is_real_dir(path):
    try:
        return stat.S_ISDIR(os.lstat(path).st_mode)
    except FileNotFoundError:
        return False


def main(argv):
    if len(argv) != 4:
        print("usage: live-layer.py LIVE IMAGE_ROOT OUT_DIR", file=sys.stderr)
        return 2
    live, image, out = argv[1], argv[2], argv[3]
    for d in (live, image):
        if not is_real_dir(os.path.join(d, "usr")):
            print(f"live-layer: no root at {d}", file=sys.stderr)
            return 2
    os.makedirs(out, exist_ok=True)

    # 1. LIVE's files the image shows as they are.
    from_image = set()
    kept_unsafe = 0
    kept_bytes = 0
    image_bytes = 0
    links = {}  # (dev, ino) of a file with more than one name -> [rel, taken]
    for top, dirs, files in os.walk(live):
        dirs.sort()
        for name in sorted(files + [d for d in dirs if os.path.islink(os.path.join(top, d))]):
            p = os.path.join(top, name)
            rel = os.path.relpath(p, live)
            ls = os.lstat(p)
            take = same(p, os.path.join(image, rel), ls)
            if take and not safe(rel):
                take = False
                kept_unsafe += 1
            if stat.S_ISREG(ls.st_mode) and ls.st_nlink > 1:
                links.setdefault((ls.st_dev, ls.st_ino), []).append((rel, take, ls.st_size))
                continue
            if take:
                from_image.add(rel)
                image_bytes += ls.st_size
            elif stat.S_ISREG(ls.st_mode):
                kept_bytes += ls.st_size
    for names in links.values():
        size = names[0][2]
        if all(t for _, t, _ in names):
            from_image.update(r for r, _, _ in names)
            image_bytes += size
        else:
            kept_bytes += size

    # 2. What the image has and LIVE does not: whiteouts, at the highest
    # path LIVE lacks below a directory both have.
    whiteouts = []
    stack = [""]
    while stack:
        rel = stack.pop()
        here = os.path.join(image, rel)
        for name in sorted(os.listdir(here)):
            r = os.path.join(rel, name) if rel else name
            lp = os.path.join(live, r)
            if not os.path.lexists(lp):
                whiteouts.append(r)
            elif is_real_dir(lp) and is_real_dir(os.path.join(image, r)):
                stack.append(r)
            # else: LIVE has something else there, which the layer keeps
            # and which hides the image's.
    bad = [w for w in whiteouts if not safe(w)]
    if bad:
        print(f"live-layer: cannot hide {len(bad)} path(s) of the image the live root lacks, e.g. {bad[0]!r}", file=sys.stderr)
        return 1

    def esc(r):  # mksquashfs -wildcards: nothing to escape in SAFE names
        return r

    with open(os.path.join(out, "exclude.list"), "w") as f:
        for r in sorted(from_image):
            f.write(esc(r) + "\n")
    with open(os.path.join(out, "from-image.list"), "w") as f:
        for r in sorted(from_image):
            f.write(r + "\n")
    with open(os.path.join(out, "whiteout.pseudo"), "w") as f:
        for r in sorted(whiteouts):
            f.write(f"{r} c 0000 0 0 0 0\n")
    print(
        f"{len(from_image)} files ({image_bytes >> 20} MiB) read from the image, "
        f"{kept_bytes >> 20} MiB of files kept in the layer ({kept_unsafe} for their names), "
        f"{len(whiteouts)} paths of the image hidden"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
