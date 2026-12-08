#!/usr/bin/env bash
# The hardware harness's own parts (ADR 0068 decision 7), without a VM:
#
#   machine.py      every machine file is valid; a wrong one is refused
#                   with each of its problems; what it gives QEMU (-smbios
#                   with QEMU's doubled comma, -cpu's identity, a JSON
#                   vfio-user-pci device per function, multifunction when a
#                   slot has more than one, -acpitable, the SSDT, which
#                   iasl compiles)
#   fakepci.py      a vfio-user client against it: the claimed ids in the
#                   configuration space, the command register kept, no BAR
#                   to size, reset, the errors, a broken message ending one
#                   connection and the next one served
#   facts.sh        a machine laid out under HW_ROOT read into facts.sh's
#                   files, and the port found by its name
#   check.py        those facts held to the claims (--identity-only); a
#                   whole run's results held to a machine file, passing,
#                   and failing on each kind of wrong, a claim said as the
#                   harness's fault
#   notify-send.sh  the stand-in the desktop's notice is run with: each
#                   notification one line, an id printed
#   hardware-x86_64.sh, with a stand-in QEMU: the VM's own devices at their
#                   slots, the claims on both runs, no network card at the
#                   boot, the verdict; a VM that never came up is a claim
#                   failure; a QEMU without vfio-user-pci is refused
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
HW=$ROOT/tests/e2e/hardware
M=$HW/machines
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
has() { grep -qF -- "$2" "$1"; }
hasnt() { ! grep -qF -- "$2" "$1"; }

work=$(mktemp -d)
fake_pid=''
trap '[[ -n $fake_pid ]] && kill "$fake_pid" 2>/dev/null; rm -rf -- "$work"' EXIT
mp() { python3 "$HW/machine.py" "$@"; }

# ---------------------------------------------------------------- machine.py
mp check "$M"/*.toml >"$work/check.out" 2>&1
check "every machine file is valid" test $? = 0
check "machine.py list names each machine, as JSON" \
    test "$(mp list "$M")" = "$(cd "$M" && python3 -c 'import glob,json; print(json.dumps(sorted(f[:-5] for f in glob.glob("*.toml"))))')"
mkdir -p "$work/empty"
mp list "$work/empty" >/dev/null 2>&1
check "no machine to list is an error" test $? = 1
mp frob >/dev/null 2>&1
check "an unknown command is a usage error" test $? = 2

cat >"$work/wrong-name.toml" <<'EOF'
machine = "Other"
what = "x"
sources = []
battery = "yes"
colour = 1
[dmi]
sys_vendor = "A,B"
bios_vendor = "x"
[cpu]
vendor = "CyrixInstead"
family = 6
model = 300
stepping = 1
model_id = " padded"
hypervisor = false
[[pci]]
slot = "0000:00:02.0"
vendor = 0x8086
device = 1
class = 0
[[pci]]
slot = "0000:00:06.1"
vendor = 0x8086
device = 2
class = 0
[[pci]]
slot = "0000:00:07.0"
vendor = 0xffff
device = 3
class = 0
[[pci]]
slot = "0000:00:07.0"
vendor = 0x8086
device = 3
class = 0
[[acpi]]
hid = "PNP0C0A"
[[acpi]]
hid = "lower123"
[expect]
doctor = "hardware ok"
notice = "Drivers: no urgency"
[[expect.row]]
id = "a"
because = []
status = "applied"
later = true
packages = []
services = []
[[expect.row]]
id = "a"
because = ["x"]
status = "done"
later = false
packages = []
services = []
EOF
mp check "$work/wrong-name.toml" >"$work/wrong.out" 2>&1
check "a wrong machine file is refused" test $? = 1
for want in "machine: 'Other' is not the file's name ('wrong-name')" \
    "machine: 'Other' is not lowercase words joined by hyphens" \
    "sources: every claimed fact says where it comes from; none given" \
    "battery: not true or false: 'yes'" \
    ": unknown key 'colour'" \
    "dmi: unknown key 'bios_vendor'" \
    "cpu.vendor: not one of GenuineIntel, AuthenticAMD: 'CyrixInstead'" \
    "cpu.model: not a number from 0x0 to 0xff: 300" \
    "cpu.model_id: not one line of printable ASCII without spaces at its ends: ' padded'" \
    "pci[0].slot: 0000:00:02.0 is not free for a claim" \
    "pci: 0000:00:06.1 needs function 0 of its slot" \
    "pci[2].vendor: not a number from 0x1 to 0xfffe: 65535" \
    "pci: 0000:00:07.0 is claimed twice" \
    "acpi[0].hid: PNP0C0A is the battery; say battery = true" \
    "acpi[1].hid: not an ACPI or PNP hardware id" \
    "expect.row[0]: later is only for a pending row" \
    "expect.row[0].because: a row fires for a reason; none given" \
    "expect.row[1].status: not one of applied, pending: 'done'" \
    "expect.row: a is expected twice" \
    "expect.doctor: does not start with the hardware check's own line: 'hardware ok'" \
    "expect.notice: not [low|normal|critical] TITLE: BODY: 'Drivers: no urgency'"; do
    check "refused: $want" has "$work/wrong.out" "$want"
done
sed '/^notice = /d' "$M/qemu-q35.toml" >"$work/qemu-q35.toml"
mp check "$work/qemu-q35.toml" >"$work/nonotice.out" 2>&1
check "a machine file without the notice is refused" test $? = 1
check "  ... saying so" has "$work/nonotice.out" "expect: 'notice' is missing"
printf 'not toml [' >"$work/broken.toml"
mp check "$work/broken.toml" >"$work/broken.out" 2>&1
check "a file that is not TOML is refused, by name" test $? = 1
check "  ... naming it" has "$work/broken.out" "broken.toml"

MBP=$M/apple-macbookpro16-1.toml SP=$M/microsoft-surface-pro-6.toml Q=$M/qemu-q35.toml
mp qemu-args "$MBP" /s /t.aml >"$work/mbp.args"
check "DMI type 1, QEMU's comma doubled" has "$work/mbp.args" "type=1,manufacturer=Apple Inc.,product=MacBookPro16,,1,version=1.0,family=MacBook Pro"
check "DMI type 2" has "$work/mbp.args" "type=2,manufacturer=Apple Inc.,product=Mac-E1008331FDC96864,version=MacBookPro16,,1"
check "a vfio-user-pci device per function, its socket by JSON, multifunction on function 0" \
    has "$work/mbp.args" '{"driver":"vfio-user-pci","id":"pci-05.0","socket":{"type":"unix","path":"/s/pci-05.0.sock"},"addr":"05.0","multifunction":true}'
check "  ... and function 1 at its own address" \
    has "$work/mbp.args" '{"driver":"vfio-user-pci","id":"pci-05.1","socket":{"type":"unix","path":"/s/pci-05.1.sock"},"addr":"05.1"}'
check "a battery is an extra ACPI table" has "$work/mbp.args" "file=/t.aml"
mp qemu-args "$SP" /s /t.aml >"$work/sp.args"
check "one function in a slot is not multifunction" hasnt "$work/sp.args" "multifunction"
mp qemu-args "$Q" /s "" >"$work/q.args"
check "the control claims nothing to QEMU" test ! -s "$work/q.args"
mp qemu-args "$SP" /s "" >/dev/null 2>"$work/noaml.err"
check "ACPI claims with no compiled table are refused" test $? = 1 -a -s "$work/noaml.err"
check "the CPU's identity after -cpu, the hypervisor flag taken away" \
    test "$(mp cpu "$MBP")" = ",vendor=GenuineIntel,family=6,model=158,stepping=10,model-id=Intel(R) Core(TM) i7-9750H CPU @ 2.60GHz,-hypervisor"
check "the control keeps QEMU's CPU" test -z "$(mp cpu "$Q")"
check "the control has no SSDT" test -z "$(mp ssdt "$Q")"
mp ssdt "$SP" >"$work/sp.asl"
check "the SSDT has the claimed id" has "$work/sp.asl" 'Name (_HID, "MSHW0084")'
check "  ... and a Control Method Battery" has "$work/sp.asl" 'Name (_HID, EisaId ("PNP0C0A"))'
if command -v iasl >/dev/null; then
    (cd "$work" && iasl -p "$work/sp" "$work/sp.asl" >"$work/iasl.log" 2>&1)
    check "iasl compiles the SSDT" test -s "$work/sp.aml"
    check "  ... into an SSDT QEMU's -acpitable takes" test "$(head -c 4 "$work/sp.aml")" = SSDT
else
    printf 'FAIL iasl is not installed (acpica-tools): the SSDT is not compiled here\n'
    FAIL=$((FAIL + 1))
fi

# ---------------------------------------------------------------- fakepci.py
mkdir -p "$work/s"
python3 "$HW/fakepci.py" "$MBP" "$work/s" >"$work/fakepci.log" 2>&1 &
fake_pid=$!
for _ in $(seq 1 100); do [[ -f $work/s/ready ]] && break; sleep 0.1; done
check "fakepci.py says it is ready, with each function" \
    test "$(cat "$work/s/ready" 2>/dev/null)" = "$(printf '0000:00:05.0 106b:1801\n0000:00:05.1 106b:1802')"
cat >"$work/client.py" <<'PY'
import errno
import os
import socket
import struct
import sys

HDR = struct.Struct("<HHIII")
sock_dir = sys.argv[1]
fails = []


def ok(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
    if not cond:
        fails.append(what)


class C:
    def __init__(self, path):
        self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.s.connect(path)
        self.mid = 0

    def send(self, cmd, body=b"", flags=0, fds=()):
        self.mid += 1
        msg = HDR.pack(self.mid, cmd, HDR.size + len(body), flags, 0) + body
        if fds:
            self.s.sendmsg([msg], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, struct.pack(f"{len(fds)}i", *fds))])
        else:
            self.s.sendall(msg)

    def recv(self):
        h = b""
        while len(h) < HDR.size:
            part = self.s.recv(HDR.size - len(h))
            if not part:
                return None
            h += part
        mid, cmd, size, flags, err = HDR.unpack(h)
        body = b""
        while len(body) < size - HDR.size:
            body += self.s.recv(size - HDR.size - len(body))
        return mid, cmd, flags, err, body

    def call(self, cmd, body=b"", fds=()):
        self.send(cmd, body, fds=fds)
        return self.recv()

    def read(self, off, n):
        r = self.call(9, struct.pack("<QII", off, 7, n))
        return r[4][16:]

    def write(self, off, data):
        return self.call(10, struct.pack("<QII", off, 7, len(data)) + data)


c = C(os.path.join(sock_dir, "pci-05.0.sock"))
mid, cmd, flags, err, body = c.call(1, struct.pack("<HH", 0, 0) + b'{"capabilities":{}}\0')
ok(flags & 0x1 and not flags & 0x20 and body[:4] == b"\0\0\0\0" and b'"max_msg_fds"' in body,
   "VERSION 0.0 with its capabilities")
mid, cmd, flags, err, body = c.call(1, struct.pack("<HH", 1, 0))
ok(flags & 0x20 and err == errno.ENOTSUP, "VERSION 1 refused")
_, _, _, _, body = c.call(4, struct.pack("<IIII", 16, 0, 0, 0))
ok(struct.unpack("<IIII", body) == (16, 3, 9, 5), "DEVICE_GET_INFO: PCI, resettable, 9 regions, 5 IRQs")
_, _, _, _, body = c.call(5, struct.pack("<III", 32, 0, 7) + bytes(20))
ok(struct.unpack("<IIIIQQ", body)[1:5:3] == (3, 256), "region 7, the config space: 256 bytes, read and write")
_, _, _, _, body = c.call(5, struct.pack("<III", 32, 0, 0) + bytes(20))
ok(struct.unpack("<IIIIQQ", body)[4] == 0, "region 0 (BAR0): none")
_, _, flags, err, _ = c.call(5, struct.pack("<III", 32, 0, 9) + bytes(20))
ok(flags & 0x20 and err == errno.EINVAL, "region 9: EINVAL")
_, _, _, _, body = c.call(7, struct.pack("<III", 16, 0, 3) + bytes(4))
ok(struct.unpack("<IIII", body) == (16, 1, 3, 1), "IRQ 3, the error notifier: one, by eventfd")
_, _, _, _, body = c.call(7, struct.pack("<III", 16, 0, 0) + bytes(4))
ok(struct.unpack("<IIII", body)[3] == 0, "IRQ 0 (INTx): none")
cfg = c.read(0, 64)
ok(cfg[0:4] == bytes.fromhex("6b100118"), "vendor 106b device 1801")
ok(cfg[9:12] == bytes(3), "class 000000")
ok(cfg[0x2C:0x30] == bytes.fromhex("6b100118"), "subsystem 106b:1801")
ok(cfg[0x10:0x28] == bytes(24) and cfg[0x34] == 0 and cfg[0x3D] == 0, "no BAR, no capability, no interrupt pin")
c.write(4, b"\xff\xff")
ok(c.read(4, 2) == struct.pack("<H", 0x0507), "the command register keeps what may be set")
c.write(0x10, b"\xff\xff\xff\xff")
ok(c.read(0x10, 4) == bytes(4), "a BAR sized reads 0: there is none")
c.write(0, b"\0\0\0\0")
ok(c.read(0, 2) == bytes.fromhex("6b10"), "the vendor id cannot be written")
_, _, flags, err, _ = c.call(9, struct.pack("<QII", 250, 7, 16))
ok(flags & 0x20 and err == errno.EINVAL, "a read past the config space: EINVAL")
_, _, flags, err, _ = c.call(9, struct.pack("<QII", 0, 0, 4))
ok(flags & 0x20 and err == errno.EINVAL, "a read of another region: EINVAL")
r, w = os.pipe()
_, _, flags, _, _ = c.call(2, bytes(32), fds=(r,))
ok(flags == 0x1, "DMA_MAP with the guest memory's descriptor: accepted")
os.close(r)
c.send(8, bytes(20), flags=0x10)
_, _, flags, err, _ = c.call(13)
ok(flags == 0x1, "a message asking for no reply gets none; DEVICE_RESET answers")
ok(c.read(4, 2) == bytes(2), "after the reset the command register is 0 again")
_, _, flags, err, _ = c.call(99)
ok(flags & 0x20 and err == errno.ENOSYS, "an unknown command: ENOSYS")
c.s.sendall(HDR.pack(1, 1, 3, 0, 0))
ok(c.recv() is None, "a message shorter than its header ends the connection")
c = C(os.path.join(sock_dir, "pci-05.0.sock"))
ok(c.read(0, 4) == bytes.fromhex("6b100118"), "the next connection is served anew")
c = C(os.path.join(sock_dir, "pci-05.1.sock"))
ok(c.read(0, 4) == bytes.fromhex("6b100218"), "function 1 serves 106b:1802")
sys.exit(1 if fails else 0)
PY
python3 "$work/client.py" "$work/s" >"$work/client.out" 2>&1
check "a vfio-user client gets what QEMU's would ($(grep -c '^ok' "$work/client.out") checks)" test $? = 0
grep '^FAIL' "$work/client.out"
check "fakepci.py logs each connection and why one ended" has "$work/fakepci.log" "connection ended: message size 3"
kill "$fake_pid" 2>/dev/null
wait "$fake_pid" 2>/dev/null
fake_pid=''
long=$work/$(printf 'd%.0s' $(seq 1 110))
python3 "$HW/fakepci.py" "$MBP" "$long" >"$work/long.out" 2>&1
check "a socket path too long for UNIX sockets is refused" has "$work/long.out" "is too long for a UNIX socket"

# ------------------------------------------------------- facts.sh, check.py
# The Surface laid out as its kernel shows it, beside the harness VM's own
# functions, under HW_ROOT.
lay_out() { # lay_out DIR: the Surface Pro 6, as Linux on the harness VM shows it
    local r=$1 f
    mkdir -p "$r/sys/class/dmi/id" "$r/proc" "$r/sys/bus/acpi/devices" "$r/sys/class/power_supply" "$r/sys/bus/pci/drivers/virtio-pci"
    printf 'Microsoft Corporation\n' >"$r/sys/class/dmi/id/sys_vendor"
    printf 'Surface Pro 6\n' >"$r/sys/class/dmi/id/product_name"
    printf '124000000000000000000000D:0B:13F:5C:10P:38S:01E:0\n' >"$r/sys/class/dmi/id/product_version"
    printf 'Surface\n' >"$r/sys/class/dmi/id/product_family"
    printf 'Surface_Pro_6_1796_Consumer\n' >"$r/sys/class/dmi/id/product_sku"
    printf 'Microsoft Corporation\n' >"$r/sys/class/dmi/id/board_vendor"
    printf 'Surface Pro 6\n' >"$r/sys/class/dmi/id/board_name"
    printf 'processor\t: 0\nvendor_id\t: GenuineIntel\ncpu family\t: 6\nmodel\t\t: 142\nmodel name\t: Intel(R) Core(TM) i5-8250U CPU @ 1.60GHz\nstepping\t: 10\nflags\t\t: fpu sse2 lm\n\nprocessor\t: 1\nvendor_id\t: GenuineIntel\nflags\t\t: fpu hypervisor\n\n' >"$r/proc/cpuinfo"
    local slot vendor device class
    for f in "0000:00:00.0 0x8086 0x29c0 0x060000" "0000:00:02.0 0x1af4 0x1000 0x020000" "0000:00:05.0 0x11ab 0x2b38 0x020000"; do
        read -r slot vendor device class <<<"$f"
        mkdir -p "$r/sys/bus/pci/devices/$slot"
        printf '%s\n' "$vendor" >"$r/sys/bus/pci/devices/$slot/vendor"
        printf '%s\n' "$device" >"$r/sys/bus/pci/devices/$slot/device"
        printf '%s\n' "$class" >"$r/sys/bus/pci/devices/$slot/class"
        printf '0x045e\n' >"$r/sys/bus/pci/devices/$slot/subsystem_vendor"
        printf '0x0008\n' >"$r/sys/bus/pci/devices/$slot/subsystem_device"
    done
    ln -s ../../drivers/virtio-pci "$r/sys/bus/pci/devices/0000:00:02.0/driver"
    for f in MSHW0084:00 PNP0C0A:00 PNP0A08:00 PNP0A08:01; do
        mkdir -p "$r/sys/bus/acpi/devices/$f"
        printf '%s\n' "${f%%:*}" >"$r/sys/bus/acpi/devices/$f/hid"
    done
    mkdir -p "$r/sys/class/power_supply/BAT0" "$r/sys/class/power_supply/AC" "$r/sys/class/power_supply/hidpp_battery_0"
    printf 'Battery\n' >"$r/sys/class/power_supply/BAT0/type"
    printf 'Not charging\n' >"$r/sys/class/power_supply/BAT0/status"
    printf '80\n' >"$r/sys/class/power_supply/BAT0/capacity"
    printf 'Mains\n' >"$r/sys/class/power_supply/AC/type"
    printf 'Battery\n' >"$r/sys/class/power_supply/hidpp_battery_0/type"
    printf 'Device\n' >"$r/sys/class/power_supply/hidpp_battery_0/scope"
}
lay_out "$work/sp"
HW_ROOT=$work/sp sh -c '. "$1"; hw_identity "$2"' sh "$HW/facts.sh" "$work/facts"
check "facts.sh: the DMI fields there, by name" \
    test "$(head -n 2 "$work/facts/dmi.txt")" = "$(printf 'sys_vendor\tMicrosoft Corporation\nproduct_name\tSurface Pro 6')"
check "facts.sh: a field not there is left out" hasnt "$work/facts/dmi.txt" board_version
check "facts.sh: each PCI function, - with no driver" has "$work/facts/pci.txt" "0000:00:05.0 0x11ab 0x2b38 0x020000 0x045e 0x0008 -"
check "facts.sh: the driver bound" has "$work/facts/pci.txt" "0000:00:02.0 0x1af4 0x1000 0x020000 0x045e 0x0008 virtio-pci"
check "facts.sh: each ACPI id once, sorted" test "$(cat "$work/facts/acpi.txt")" = "$(printf 'MSHW0084\nPNP0A08\nPNP0C0A')"
check "facts.sh: power supplies, a missing file as -, a status with a space" \
    has "$work/facts/power.txt" "$(printf 'BAT0\tBattery\t-\tNot charging\t80')"
mkdir -p "$work/sp/sys/class/virtio-ports/vport1p1" "$work/sp/sys/class/virtio-ports/vport1p2" "$work/sp/dev"
printf 'org.qemu.guest_agent.0\n' >"$work/sp/sys/class/virtio-ports/vport1p1/name"
printf 'org.simurvan.hardware.0\n' >"$work/sp/sys/class/virtio-ports/vport1p2/name"
ln -s /dev/null "$work/sp/dev/vport1p2"
check "facts.sh: the port by its name" \
    test "$(HW_ROOT=$work/sp sh -c '. "$1"; hw_port org.simurvan.hardware.0' sh "$HW/facts.sh")" = /dev/vport1p2
HW_ROOT=$work/sp sh -c '. "$1"; hw_port org.other' sh "$HW/facts.sh" >/dev/null
check "facts.sh: no such port is status 1" test $? = 1

python3 "$HW/check.py" --identity-only "$SP" "$work/facts" >"$work/id.out"
check "check.py: the laid-out Surface is the Surface its file claims" test $? = 0
check "  ... every claim checked" has "$work/id.out" "microsoft-surface-pro-6: PASS (18 passed, 0 failed)"
python3 "$HW/check.py" --identity-only "$MBP" "$work/facts" >"$work/id2.out"
check "check.py: it is not the MacBook" test $? = 1
check "  ... a claim that did not reach the guest is the harness's fault" \
    has "$work/id2.out" "claim(s) did not reach the guest: the harness, not Simurvan, is wrong here"
check "  ... and says what the guest has" has "$work/id2.out" "FAIL claim: dmi product_name=MacBookPro16,1"
python3 "$HW/check.py" "$SP" >/dev/null 2>&1
check "check.py: wrong arguments are a usage error" test $? = 2

# A whole run's results for the Surface, as the guests send them.
results() { # results DIR: what a good run on the Surface sends back
    local d=$1
    mkdir -p "$d"
    cp -r "$work/facts" "$d/live"
    cp -r "$work/facts" "$d/installed"
    python3 - "$SP" "$d/installed" "$HW" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[3])
import machine
m = machine.load(sys.argv[1])
out = sys.argv[2]
rows = [{"row": r.id, "because": list(r.because), "status": r.status, "later": r.later,
         "packages": list(r.packages), "services": list(r.services), "nonfree": [],
         **({"why": "x"} if r.later else {})} for r in m.rows]
later = sorted(p for r in m.rows if r.later for p in r.packages)
json.dump({"format": 4, "rows": rows, "later": later}, open(f"{out}/hardware-plan.json", "w"))
json.dump({"fired": [{"row": r.id, "because": list(r.because)} for r in m.rows]}, open(f"{out}/plan.json", "w"))
open(f"{out}/pacman.txt", "w").write("\n".join(["base", "linux"] + [p for r in m.rows if not r.later for p in r.packages]) + "\n")
open(f"{out}/enabled.txt", "w").write("\n".join(["sshd.service", "simurvan-hardware-later.timer"]
                                                 + [s for r in m.rows for s in r.services]) + "\n")
open(f"{out}/doctor.txt", "w").write("[ ok ] boot           fine\n" + "\n".join(m.doctor) + "\n[ ok ] disk           fine\n")
open(f"{out}/hardware-check.txt", "w").write("no new hardware since the install\n")
open(f"{out}/notice.txt", "w").write("".join(l + "\n" for l in m.notice))
open(f"{out}/later-state.txt", "w").write("status=waiting-network\npackages=linux-firmware-marvell\n")
PY
}
verdict() { # verdict DIR: check.py's output in $work/v.out, its status
    python3 "$HW/check.py" "$SP" "$1" >"$work/v.out"
}
results "$work/r0"
verdict "$work/r0"
check "check.py: a good run on the Surface passes" test $? = 0
check "  ... each row's packages queued and not installed" \
    has "$work/v.out" "PASS plan: linux-firmware-marvell is queued for the first boot with a network, not installed (marvell-wifi)"
check "  ... doctor word for word" has "$work/v.out" "PASS plan: doctor's hardware check says, word for word:"
check "  ... the desktop's notice word for word" has "$work/v.out" "PASS plan: the desktop's notice says, word for word:"
check "  ... the live system's and the installed system's claims" has "$work/v.out" "PASS claim: live: acpi MSHW0084"
check "  ... both" has "$work/v.out" "PASS claim: installed: acpi MSHW0084"

wrong() { # wrong NAME EXPECTED_LINE SCRIPT: the results changed by SCRIPT (run in the dir) fail with EXPECTED_LINE
    local name=$1 want=$2 script=$3 d
    d=$work/r-$((++n))
    results "$d"
    (cd "$d" && eval "$script")
    verdict "$d"
    check "check.py: $name fails" test $? = 1
    check "  ... saying $want" has "$work/v.out" "$want"
}
n=0
wrong "a row's package installed when it should wait" "FAIL plan: linux-firmware-marvell is queued" \
    'echo linux-firmware-marvell >>installed/pacman.txt'
wrong "doctor's words changed" "FAIL plan: doctor's hardware check says" \
    'sed -i "s/waiting for a network/waiting/" installed/doctor.txt'
wrong "the notice's words changed" "FAIL plan: the desktop's notice says" \
    'sed -i "s/USB tethering/tethering/" installed/notice.txt'
wrong "the notice not run" "(it was not run: no notice.txt)" 'rm installed/notice.txt'
wrong "a notice where none is due" "FAIL plan: the desktop's notice says" \
    'echo "[normal] Drivers installed: x" >>installed/notice.txt'
wrong "no installed system" "FAIL plan: the installed system's facts came back" 'rm -rf installed'
wrong "a fallback in the record" "FAIL plan: the install did not fall back to the base set" \
    'python3 -c "import json; r=json.load(open(\"installed/hardware-plan.json\")); r[\"fallback\"]=[\"x\"]; json.dump(r, open(\"installed/hardware-plan.json\",\"w\"))"'
wrong "the later service failing instead of waiting" "FAIL plan: simurvan-hardware-later, run with no network" \
    'echo status=failed >installed/later-state.txt'
wrong "no later timer" "FAIL plan: simurvan-hardware-later.timer is enabled: a row waits" \
    'sed -i /hardware-later/d installed/enabled.txt'
wrong "a row in another order" "FAIL plan: the rows that fired" \
    'python3 -c "import json; r=json.load(open(\"installed/hardware-plan.json\")); r[\"rows\"].reverse(); json.dump(r, open(\"installed/hardware-plan.json\",\"w\"))"'
wrong "a service not enabled" "FAIL plan: thermald.service is enabled (intel-thermald)" \
    'sed -i /thermald/d installed/enabled.txt'
wrong "the boot finding new hardware" "FAIL plan: the boot's check finds nothing new" \
    'echo "new hardware: x" >installed/hardware-check.txt'
wrong "the installed plan differing" "FAIL plan: the installed system reads the same plan at boot" \
    'echo "{\"fired\": []}" >installed/plan.json'
wrong "a damaged record" "FAIL plan: the install's record parses" 'echo "{" >installed/hardware-plan.json'
wrong "the live system not the machine" "FAIL claim: live: dmi product_name=Surface Pro 6" \
    'sed -i "s/Surface Pro 6/Surface Pro 7/" live/dmi.txt'
check "  ... said as the harness's fault" has "$work/v.out" "the harness, not Simurvan, is wrong here"

# ------------------------------------------------------ notify-send.sh
# As hardware-notice calls it (notify(): -a -i -u -p, -r once it has an id).
HW_NOTICE_OUT=$work/n.txt "$HW/notify-send.sh" -a Simurvan -i computer -u critical -p "Wi-Fi driver not built" "Body: one, two." >"$work/n.id"
check "notify-send.sh: one line, [URGENCY] TITLE: BODY" \
    test "$(cat "$work/n.txt")" = "[critical] Wi-Fi driver not built: Body: one, two."
check "  ... and an id, as notify-send -p prints" test "$(cat "$work/n.id")" = 1
HW_NOTICE_OUT=$work/n.txt "$HW/notify-send.sh" -a Simurvan -i computer -u low -p -r 1 "Installing drivers" "x" >/dev/null
check "  ... a replacement is a line of its own" test "$(sed -n 2p "$work/n.txt")" = "[low] Installing drivers: x"
(unset HW_NOTICE_OUT; "$HW/notify-send.sh" -u low "t" "b" >/dev/null 2>&1)
check "  ... refuses to run with nowhere to write" test $? != 0

# ------------------------------------------------- hardware-x86_64.sh
# A stand-in QEMU: it says whether it has vfio-user-pci, keeps each run's
# arguments, checks the claimed functions are served, and plays the guest
# by $work/play: "good" sends the good results above, "dead" nothing (a VM
# that never came up), "install-fails" the live facts and a failed install.
# Its device list goes on past vfio-user-pci for more than a pipe holds,
# so a runner that stops reading at the name it wants (`grep -q` under
# pipefail) ends it with SIGPIPE on every run; with a two-line list that
# happened on about one check in seventeen, whenever grep was done before
# QEMU, as it can be with any QEMU still writing.
mkdir -p "$work/bin" "$work/fw"
: >"$work/fw/OVMF_CODE.fd"
: >"$work/fw/OVMF_VARS.fd"
results "$work/good"
cat >"$work/bin/qemu-system-x86_64" <<'SH'
#!/usr/bin/env bash
w=$HW_TEST_WORK
if [[ $1 == -device && $2 == help ]]; then
    [[ -e $w/no-vfio-user ]] || echo 'name "vfio-user-pci", bus PCI'
    echo 'name "virtio-net-pci", bus PCI'
    printf 'name "stand-in-%d", bus PCI\n' {1..40000}
    exit 0
fi
[[ $1 == --version ]] && { echo "QEMU emulator version 8.2.2 (stand-in)"; exit 0; }
run=boot tar='' serial=''
for a in "$@"; do [[ $a == -cdrom ]] && run=install; done
printf '%s\n' "$@" >"$w/args.$run"
prev=''
for a in "$@"; do
    case $prev in
        -chardev) tar=${a#*path=} ;;
        -serial) serial=${a#file:} ;;
    esac
    prev=$a
done
while read -r p; do
    [[ -S $p ]] || echo "no socket $p" >>"$w/qemu.err"
done < <(grep -o '"path":"[^"]*"' "$w/args.$run" | cut -d'"' -f4)
play=$(cat "$w/play")
case $play:$run in
    good:install) tar -cf "$tar" -C "$w/good" live; echo "HW-E2E: INSTALL-DONE" >"$serial" ;;
    good:boot) tar -cf "$tar" -C "$w/good" installed; echo "HW-E2E: FACTS-SENT /dev/vport1p1" >"$serial" ;;
    install-fails:install) tar -cf "$tar" -C "$w/good" live; echo "HW-E2E: FAIL the install" >"$serial" ;;
    *) echo "nothing" >"$serial" ;;
esac
SH
cat >"$work/bin/bsdtar" <<'SH'
#!/usr/bin/env bash
# The ISO's kernel and initramfs: empty stand-ins under -C DIR.
while (($#)); do [[ $1 == -C ]] && { d=$2; shift; }; shift; done
mkdir -p "$d/arch/boot/x86_64" && : >"$d/arch/boot/x86_64/vmlinuz-linux" && : >"$d/arch/boot/x86_64/initramfs-linux.img"
SH
printf '#!/bin/sh\necho SIMURVAN_TEST\n' >"$work/bin/blkid"
cat >"$work/bin/qemu-img" <<'SH'
#!/usr/bin/env bash
# qemu-img create -q -f qcow2 FILE SIZE: FILE, empty.
: >"${@: -2:1}"
SH
chmod +x "$work/bin"/*
: >"$work/test.iso"
runner() { # runner MACHINE: hardware-x86_64.sh with the stand-ins; output in $work/runner.out
    local rc=0 _
    rm -f "$work"/args.* "$work/qemu.err"
    PATH=$work/bin:$PATH HW_TEST_WORK=$work OVMF_CODE=$work/fw/OVMF_CODE.fd \
        bash "$ROOT/tests/e2e/hardware-x86_64.sh" "$1" "$work/test.iso" "$work/run" >"$work/runner.out" 2>&1 || rc=$?
    # Its HTTP server on port 8000 is gone before the next run starts one.
    for _ in $(seq 1 50); do
        curl -fsS -I -o /dev/null --max-time 1 http://127.0.0.1:8000/live.sh 2>/dev/null || break
        sleep 0.1
    done
    return "$rc"
}
cpu_of() { # cpu_of FILE: the value after -cpu in a run's arguments
    awk 'p { print; exit } $0 == "-cpu" { p = 1 }' "$1"
}
plain_cpu() { [[ $1 == max || $1 == host || $1 == host,-amx* ]]; }       # QEMU's own (e2e_accel)
claimed_cpu() { [[ $1 == max,vendor=* || $1 == host*,vendor=* ]]; } # an identity after the model
echo good >"$work/play"
runner microsoft-surface-pro-6
check "hardware-x86_64.sh: a good run passes" test $? = 0
check "  ... QEMU ran twice, the install and the boot" test -s "$work/args.install" -a -s "$work/args.boot"
check "  ... the claimed CPU is QEMU's model with the identity after it" \
    claimed_cpu "$(cpu_of "$work/args.install")"
check "  ... with check.py's verdict in result.txt" has "$work/run/result.txt" "microsoft-surface-pro-6: PASS"
check "  ... the claimed functions served while QEMU runs" test ! -e "$work/qemu.err"
for a in "virtio-blk-pci,drive=disk0,addr=03.0" "virtio-serial-pci,id=facts,addr=04.0" \
    "file,id=factsout,path=$work/run/live.tar" "type=1,manufacturer=Microsoft Corporation,product=Surface Pro 6" \
    '"driver":"vfio-user-pci","id":"pci-05.0"' "file=$work/run/ssdt.aml" \
    ",vendor=GenuineIntel,family=6,model=142,stepping=10,model-id=Intel(R) Core(TM) i5-8250U CPU @ 1.60GHz,-hypervisor" \
    "virtio-net-pci,netdev=n0,addr=02.0,romfile="; do
    check "  ... the install's QEMU has $a" has "$work/args.install" "$a"
done
check "  ... the boot has the same claims" has "$work/args.boot" '"driver":"vfio-user-pci","id":"pci-05.0"'
check "  ... its facts on their own file" has "$work/args.boot" "file,id=factsout,path=$work/run/installed.tar"
check "  ... and no network card" has "$work/args.boot" "-nic"
check "  ... none at all" hasnt "$work/args.boot" "virtio-net-pci"
check "  ... notify-send.sh served to the guest" test -x "$work/run/www/notify-send.sh"
echo dead >"$work/play"
runner microsoft-surface-pro-6
check "hardware-x86_64.sh: a VM that never came up fails" test $? = 1
check "  ... after QEMU ran" test -s "$work/args.install"
check "  ... as a claim, the harness's fault" has "$work/run/result.txt" "FAIL claim: the live system sent no facts: the VM did not boot as microsoft-surface-pro-6"
check "  ... no boot tried" test ! -e "$work/args.boot"
echo install-fails >"$work/play"
runner apple-macbookpro16-1
check "hardware-x86_64.sh: a failed install fails" test $? = 1
check "  ... after the install's QEMU ran, and no boot" test -s "$work/args.install" -a ! -e "$work/args.boot"
check "  ... said as the install's" has "$work/run/result.txt" "apple-macbookpro16-1: FAIL the install on the live ISO"
echo good >"$work/play"
runner qemu-q35
check "hardware-x86_64.sh: the control's run holds the Surface's results to the control and fails" test $? = 1
check "  ... by check.py's verdict" has "$work/run/result.txt" "qemu-q35: FAIL"
check "  ... the control keeps QEMU's CPU" plain_cpu "$(cpu_of "$work/args.install")"
check "  ... no claim argument" hasnt "$work/args.install" "vfio-user-pci"
check "  ... no SSDT" hasnt "$work/args.install" "-acpitable"
touch "$work/no-vfio-user"
runner qemu-q35
check "hardware-x86_64.sh: a QEMU without vfio-user-pci is refused" test $? = 1
check "  ... naming its version" has "$work/runner.out" "QEMU emulator version 8.2.2 (stand-in) has no vfio-user-pci device"
rm -f "$work/no-vfio-user"
runner no-such-machine
check "hardware-x86_64.sh: an unknown machine is refused" has "$work/runner.out" "no machine file"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
