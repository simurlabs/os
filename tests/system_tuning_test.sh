#!/usr/bin/env bash
# ADR 0390: the machine's memory, swap, network and stop settings, read
# from the files the simurvan package ships (so an update brings them to
# every machine, not only new installs):
#  - zram: as large as the RAM, zstd, top swap priority, freed pages
#    discarded as they go (no whole-device discard at swapon that holds
#    swap.target), from a drop-in in /usr/lib that also wins over an older
#    install's /etc file; the installer writes no zram file of its own;
#  - zswap off (it would compress in front of zram a second time);
#  - one sysctl file: swap early into zram and read it back a page at a
#    time, no watermark boost, bounded dirty memory, inodes kept, no NMI
#    watchdog, BBR with fq and MTU probing for downloads;
#  - a hung service or app holds shutdown 15 s (system) or 10 s (user)
#    instead of 90 s; the journal holds at most 200 MB on disk and 32 MB in
#    memory.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import configparser, os, re, sys
root = sys.argv[1]
def rd(p):
    try:
        return open(os.path.join(root, p)).read()
    except OSError:
        return ""
fails = []
passed = [0]
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)
def sec(c, name):
    return dict(c[name]) if c is not None and c.has_section(name) else None
def ini(p):
    c = configparser.ConfigParser(interpolation=None, strict=True)
    c.optionxform = str
    try:
        c.read_string(rd(p))
    except configparser.Error as e:
        print(f"     {p}: {e}")
        return None
    return c

z = ini("system/usr/lib/systemd/zram-generator.conf.d/simurvan.conf")
ok("zram: one device, as large as the RAM, zstd, top priority",
   z is not None and z.sections() == ["zram0"] and sec(z, "zram0") == {
       "zram-size": "ram", "compression-algorithm": "zstd",
       "swap-priority": "100", "options": "discard=pages"})
steps = rd("crates/simurvan-install-core/src/steps.rs")
ok("the installer writes no zram file of its own (the package's drop-in is the one)",
   "zram-generator.conf" not in steps and "zram-size" not in steps)
tmp = rd("system/usr/lib/tmpfiles.d/simurvan-zswap.conf").splitlines()
ok("zswap is turned off at every boot",
   [l for l in tmp if l and not l.startswith("#")] == ["w /sys/module/zswap/parameters/enabled - - - - N"])

want = {
    "vm.swappiness": "100",
    "vm.page-cluster": "0",
    "vm.watermark_boost_factor": "0",
    "vm.watermark_scale_factor": "125",
    "vm.vfs_cache_pressure": "50",
    "vm.dirty_bytes": "268435456",
    "vm.dirty_background_bytes": "67108864",
    "vm.dirty_writeback_centisecs": "1500",
    "kernel.nmi_watchdog": "0",
    "net.core.default_qdisc": "fq",
    "net.ipv4.tcp_congestion_control": "bbr",
    "net.ipv4.tcp_mtu_probing": "1",
    "net.ipv4.tcp_slow_start_after_idle": "0",
}
got, bad = {}, []
for l in rd("system/usr/lib/sysctl.d/70-simurvan.conf").splitlines():
    l = l.strip()
    if not l or l.startswith("#"):
        continue
    m = re.fullmatch(r"([a-z0-9_.-]+) = (\S+)", l)
    if not m or m[1] in got:
        bad.append(l)
        continue
    got[m[1]] = m[2]
ok("one sysctl file, each key once as 'key = value'", not bad and got != {})
ok("its values: swap early into zram, page at a time, no boost, bounded dirty memory, BBR",
   got == want)
ok("no ratio beside a bytes limit (the kernel takes the last one written)",
   "vm.dirty_ratio" not in got and "vm.dirty_background_ratio" not in got)

s = ini("system/usr/lib/systemd/system.conf.d/simurvan.conf")
u = ini("system/usr/lib/systemd/user.conf.d/simurvan.conf")
ok("a hung service holds shutdown 15 s, a hung app 10 s",
   sec(s, "Manager") == {"DefaultTimeoutStopSec": "15s"}
   and sec(u, "Manager") == {"DefaultTimeoutStopSec": "10s"})
j = ini("system/usr/lib/systemd/journald.conf.d/simurvan.conf")
ok("the journal: at most 200 MB on disk, 32 MB in memory",
   sec(j, "Journal") == {"SystemMaxUse": "200M", "RuntimeMaxUse": "32M"})

ok("the record is written and indexed",
   os.path.exists(os.path.join(root, "docs/adr/0390-memory-swap-network-and-stop.md"))
   and "0390-memory-swap-network-and-stop.md" in rd("docs/adr/README.md"))
print(f"system tuning: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
