#!/usr/bin/env python3
"""The join of packaging/hardware-coverage.sh (ADR 0044): the kernel's PCI
ids and firmware, with the Arch packages that carry the firmware, as one
sorted TSV. Called by that script only; reads files, no network.

Output lines (tab separated), after a comment header:

  snapshot        DAY
  linux           VERSION  SHA256
  linux-firmware  VERSION
  nvidia-open     VERSION
  broadcom-wl-dkms VERSION SHA256
  base-firmware   PACKAGE              linux-firmware's dependencies
  driver          MODULE   WHERE       every module in scope (scope.conf)
  pci             MODULE   VENDOR DEVICE CLASS [SUBSYSTEMS]
  fw-package      MODULE   PACKAGE     a package carrying firmware it names
  fw-missing      MODULE   FILE        firmware it names that no package has

VENDOR and DEVICE are four hex digits or `*`; CLASS is six hex digits with
`.` for what the alias leaves open, `~` in front when the class is
scope.conf's assumption rather than the alias's. SUBSYSTEMS is there only
when the module takes that id for some subsystems alone (every one of its
aliases for the id names a subsystem, as brcmfmac's 14e4:4365 does): the
`SUBVENDOR:SUBDEVICE` pairs, comma separated, `*` for what an alias leaves
open. Without it the module takes the id whatever the subsystem. `nvidia` is
the MODULE of the ids NVIDIA's README lists (the module is not Arch's
linux's); `wl` is the MODULE of the ids Broadcom's `wl` takes (ADR 0068),
read from the snapshot's broadcom-wl-dkms by broadcom-wl-ids.py.
"""

import argparse
import fnmatch
import os
import re
import sys
from collections import defaultdict

ALIAS = re.compile(
    r"^pci:v(?P<v>[0-9A-F]{8}|\*)d(?P<d>[0-9A-F]{8}|\*)"
    r"(?:sv(?P<sv>[0-9A-F]{8}|\*)sd(?P<sd>[0-9A-F]{8}|\*))?"
    r"bc(?P<bc>[0-9A-F]{2}|\*)sc(?P<sc>[0-9A-F]{2}|\*)i(?P<i>[0-9A-F]{2}|\*)?\*?$"
)


def norm(name):
    """A module's name as modules.alias and modules.dep give it."""
    base = os.path.basename(name)
    base = re.sub(r"\.ko(\.(zst|xz|gz))?$", "", base)
    return base.replace("-", "_")


def hexid(field):
    return "*" if field == "*" else field[-4:].lower()


def read_scope(path):
    dirs, modules = [], {}
    for line in open(path, encoding="utf-8"):
        line = line.split("#", 1)[0].split()
        if not line:
            continue
        kind, what, cls = line
        if not re.fullmatch(r"[0-9a-f.]{6}", cls):
            sys.exit(f"scope.conf: class {cls!r} is not six hex digits or dots")
        if kind == "dir":
            dirs.append((what.rstrip("/") + "/", cls))
        elif kind == "module":
            modules[what] = cls
        else:
            sys.exit(f"scope.conf: unknown rule {kind!r}")
    return dirs, modules


def read_files(paths):
    """Firmware path (without usr/lib/firmware/ and .zst/.xz) -> packages."""
    index = defaultdict(set)
    for path in paths:
        import tarfile

        with tarfile.open(path) as t:
            for m in t.getmembers():
                if not m.name.endswith("/files"):
                    continue
                pkgdir = m.name.split("/")[-2]
                pkg = pkgdir.rsplit("-", 2)[0]
                f = t.extractfile(m)
                if f is None:
                    continue
                for line in f.read().decode("utf-8", "replace").splitlines():
                    if not line.startswith("usr/lib/firmware/") or line.endswith("/"):
                        continue
                    name = re.sub(r"\.(zst|xz)$", "", line[len("usr/lib/firmware/"):])
                    index[name].add(pkg)
    return index


API = re.compile(r"^(?P<prefix>.*-c?)(?P<api>[0-9]+)\.ucode$")


def providers(fw, index, names):
    """The packages carrying firmware `fw` as the kernel would find it."""
    if fw in index:
        return index[fw]
    if any(c in fw for c in "*?["):
        found = set()
        for n in fnmatch.filter(names, fw):
            found |= index[n]
        if not found:  # "ath12k/WCN7850/hw2.0/*": anything in that directory
            d = fw.rsplit("/", 1)[0] + "/"
            for n in names:
                if n.startswith(d):
                    found |= index[n]
        return found
    m = API.match(fw)
    if m:
        # iwlwifi asks for the newest API it knows first and goes down to
        # the oldest: any older API of the same file is what it loads.
        best = None
        for n in names:
            if n.startswith(m["prefix"]) and n.endswith(".ucode"):
                a = n[len(m["prefix"]):-len(".ucode")]
                if a.isdigit() and int(a) <= int(m["api"]) and (best is None or int(a) > best[0]):
                    best = (int(a), n)
        if best:
            return index[best[1]]
    return set()


def main():
    ap = argparse.ArgumentParser()
    for a in ("snapshot", "linux", "linux-sha256", "firmware-version", "nvidia-open",
              "base-firmware", "scope", "modules", "firmware", "nvidia-readme",
              "wl-version", "wl-sha256", "wl-ids"):
        ap.add_argument("--" + a, required=True)
    ap.add_argument("--files", action="append", required=True)
    o = ap.parse_args()

    dirs, explicit = read_scope(o.scope)

    # Every module of the tree, by name, with its path in the tree.
    where = {}
    deps = {}
    for line in open(os.path.join(o.modules, "modules.dep"), encoding="utf-8"):
        mod, _, rest = line.partition(":")
        where[norm(mod)] = mod
        deps[norm(mod)] = [norm(d) for d in rest.split()]

    # Built-in modules: their path (modules.builtin), their aliases and
    # firmware (modules.builtin.modinfo, NUL-separated module.key=value).
    builtin_alias = []
    bpath = os.path.join(o.modules, "modules.builtin")
    if os.path.exists(bpath):
        for line in open(bpath, encoding="utf-8"):
            if line.strip():
                where.setdefault(norm(line.strip()), line.strip())
    bmod = os.path.join(o.modules, "modules.builtin.modinfo")
    if os.path.exists(bmod):
        for entry in open(bmod, "rb").read().decode("utf-8", "replace").split("\0"):
            key, _, value = entry.partition("=")
            mod, _, field = key.partition(".")
            if field == "alias" and value.startswith("pci:"):
                builtin_alias.append(f"alias {value} {mod.replace('-', '_')}")

    def scope_of(name):
        if name in explicit:
            return explicit[name]
        path = where.get(name, "")
        for d, cls in dirs:
            if path.startswith(d):
                return cls
        return None

    # (vendor, device, class) -> the subsystems an alias limits it to;
    # None once an alias takes it whatever the subsystem.
    pci = defaultdict(dict)
    aliases = open(os.path.join(o.modules, "modules.alias"), encoding="utf-8").read().splitlines()
    for line in aliases + builtin_alias:
        parts = line.split()
        if len(parts) != 3 or parts[0] != "alias" or not parts[1].startswith("pci:"):
            continue
        name = parts[2]
        cls = scope_of(name)
        if cls is None:
            continue
        m = ALIAS.match(parts[1])
        if not m:
            sys.exit(f"modules.alias: cannot read {parts[1]!r} ({name})")
        got = "".join(
            ".." if m[k] in (None, "*") else m[k].lower() for k in ("bc", "sc", "i")
        )
        if got == "......":
            got = "~" + cls
        key = (hexid(m["v"]), hexid(m["d"]), got)
        sv, sd = m["sv"] or "*", m["sd"] or "*"
        if sv == "*" and sd == "*":
            pci[name][key] = None
        elif pci[name].get(key, set()) is not None:
            pci[name].setdefault(key, set()).add(f"{hexid(sv)}:{hexid(sd)}")

    drivers = sorted(set(pci) | {n for n in explicit if n in where})
    missing_scope = [n for n in explicit if n not in where]
    if missing_scope:
        sys.exit(f"scope.conf names modules this kernel does not have: {missing_scope}")

    fw_of = defaultdict(set)
    for line in open(o.firmware, encoding="utf-8"):
        mod, _, fw = line.rstrip("\n").partition("\t")
        if fw:
            fw_of[mod].add(fw)

    index = read_files(o.files)
    names = sorted(index)

    out = []
    out.append("# Generated by packaging/hardware-coverage.sh (ADR 0044); do not edit.")
    out.append("# What the snapshot's kernel drives and the firmware it loads, for the")
    out.append("# coverage test (crates/simurvan-install-core/src/hardware_coverage.rs).")
    out.append(f"snapshot\t{o.snapshot}")
    out.append(f"linux\t{o.linux}\t{o.linux_sha256}")
    out.append(f"linux-firmware\t{o.firmware_version}")
    out.append(f"nvidia-open\t{o.nvidia_open}")
    out.append(f"broadcom-wl-dkms\t{o.wl_version}\t{o.wl_sha256}")
    for p in sorted(l.strip() for l in open(o.base_firmware, encoding="utf-8") if l.strip()):
        out.append(f"base-firmware\t{p}")

    for d in drivers:
        path = where[d]
        out.append(f"driver\t{d}\t{os.path.dirname(path)}")
        for (v, dev, cls), subs in sorted(pci[d].items()):
            tail = "" if subs is None else "\t" + ",".join(sorted(subs))
            out.append(f"pci\t{d}\t{v}\t{dev}\t{cls}{tail}")
        # The firmware of the module and of every module it needs.
        seen, todo = set(), [d]
        while todo:
            m = todo.pop()
            if m in seen:
                continue
            seen.add(m)
            todo.extend(deps.get(m, []))
        pkgs, miss = set(), set()
        for m in seen:
            for fw in fw_of.get(m, ()):
                p = providers(fw, index, names)
                if p:
                    pkgs |= p
                else:
                    miss.add(fw)
        for p in sorted(pkgs):
            out.append(f"fw-package\t{d}\t{p}")
        for f in sorted(miss):
            out.append(f"fw-missing\t{d}\t{f}")

    # NVIDIA's open kernel modules: the README's "Product Name | PCI ID" table.
    ids = set()
    table = False
    for line in open(o.nvidia_readme, encoding="utf-8"):
        if line.startswith("| Product Name"):
            table = True
            continue
        if table and line.startswith("|"):
            cells = [c.strip() for c in line.strip().strip("|").split("|")]
            if len(cells) >= 2 and re.fullmatch(r"[0-9A-F]{4}( [0-9A-F]{4} [0-9A-F]{4})?", cells[1]):
                ids.add(cells[1][:4].lower())
        elif table and not line.strip():
            continue
        elif table:
            table = False
    if len(ids) < 100:
        sys.exit(f"NVIDIA's README lists {len(ids)} GPUs: not the table this reads")
    out.append("driver\tnvidia\tNVIDIA open-gpu-kernel-modules README")
    for i in sorted(ids):
        out.append(f"pci\tnvidia\t10de\t{i}\t~03....")

    # Broadcom's wl (ADR 0068): the devices its wlc_chipmatch takes. Its own
    # alias is every network controller of class 0x0280, so the ids are
    # broadcom-wl-ids.py's, read from the binary the module is linked from.
    wl = [l.strip() for l in open(o.wl_ids, encoding="utf-8") if l.strip()]
    if len(wl) < 20 or any(not re.fullmatch(r"[0-9a-f]{4}", i) for i in wl):
        sys.exit(f"broadcom-wl-ids.py gave {len(wl)} ids: not wl's table")
    out.append("driver\twl\tbroadcom-wl-dkms wlc_hybrid.o_shipped wlc_chipmatch")
    for i in sorted(set(wl)):
        out.append(f"pci\twl\t14e4\t{i}\t~0280..")

    print("\n".join(out))


if __name__ == "__main__":
    main()
