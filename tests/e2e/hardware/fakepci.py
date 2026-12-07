#!/usr/bin/env python3
"""The PCI functions a harness machine claims, served to QEMU (ADR 0068).

    fakepci.py MACHINE_FILE SOCKET_DIR

For each [[pci]] function of the machine, a UNIX socket in SOCKET_DIR
(`pci-SS.F.sock`, machine.socket_path) that QEMU's vfio-user-pci device
connects to. Once every socket listens, the file SOCKET_DIR/ready is
written; the runner starts QEMU only then. Runs until it is killed; each
socket takes one QEMU at a time and the next after it (the install, then
the installed system's boot).

What it serves is a PCI function and nothing more: a configuration space
with the claimed vendor, device, class, subsystem and revision, a command
register that keeps what the guest writes to it, and no BAR, no
expansion ROM, no capability and no interrupt. Every other register reads
as 0 and ignores writes, as an unimplemented register does, so a guest
sizing a BAR reads back 0: there is none. A driver that binds the id
finds nothing to map and its probe fails; the harness asserts what
Simurvan decided, never that a driver drives the device (ADR 0068
decision 7).

The protocol is vfio-user (QEMU's docs/interop/vfio-user.rst, version
0.0), the subset QEMU's client (hw/vfio-user, QEMU 10.1 and later) uses for
such a device:

    VERSION                    0.0, capabilities: the limits below
    DMA_MAP, DMA_UNMAP         accepted; the guest memory's descriptors
                               are closed at once (this device never DMAs)
    DEVICE_GET_INFO            a PCI device, resettable, 9 regions, 5 IRQs
    DEVICE_GET_REGION_INFO     region 7 (config): 256 bytes, read and
                               write; every other region: size 0
    DEVICE_GET_IRQ_INFO        none but the error notifier (index 3):
                               one, by eventfd, so QEMU enables error
                               recovery as for any device instead of
                               warning that it cannot
    DEVICE_SET_IRQS            accepted; the eventfds are closed at once
                               (nothing is ever signalled)
    REGION_READ, REGION_WRITE  the configuration space; any other region
                               has no bytes, and is refused
    DEVICE_RESET               the configuration space as at start

Anything else is answered with the error ENOSYS, so a client that asks
for more says so instead of hanging. A malformed message ends the
connection with a line saying why; the next connection is served anew.
"""

from __future__ import annotations

import array
import errno
import json
import os
import selectors
import signal
import socket
import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import machine  # noqa: E402  (the harness's own module, beside this file)

# Header: message id, command, size (header included), flags, error.
HDR = struct.Struct("<HHIII")
VERSION, DMA_MAP, DMA_UNMAP, GET_INFO, GET_REGION_INFO = 1, 2, 3, 4, 5
GET_IRQ_INFO, SET_IRQS, REGION_READ, REGION_WRITE, DEVICE_RESET = 7, 8, 9, 10, 13
COMMANDS = {
    VERSION: "VERSION", DMA_MAP: "DMA_MAP", DMA_UNMAP: "DMA_UNMAP", GET_INFO: "DEVICE_GET_INFO",
    GET_REGION_INFO: "DEVICE_GET_REGION_INFO", GET_IRQ_INFO: "DEVICE_GET_IRQ_INFO",
    SET_IRQS: "DEVICE_SET_IRQS", REGION_READ: "REGION_READ", REGION_WRITE: "REGION_WRITE",
    DEVICE_RESET: "DEVICE_RESET",
}
REPLY, NO_REPLY, ERROR = 0x1, 0x10, 0x20
# struct vfio_device_info flags, and the PCI device's fixed layout.
DEVICE_FLAGS_RESET, DEVICE_FLAGS_PCI = 1 << 0, 1 << 1
NUM_REGIONS, NUM_IRQS = 9, 5
CONFIG_REGION = 7
# struct vfio_irq_info: the error notifier's index, by eventfd.
ERR_IRQ, IRQ_INFO_EVENTFD = 3, 1 << 0
REGION_FLAG_READ, REGION_FLAG_WRITE = 1 << 0, 1 << 1
CONFIG_SIZE = 256
# Command register bits a guest may set: I/O and memory space, bus master,
# SERR#, INTx disable. The device has no space to decode and never
# interrupts; the bits are kept only so the guest reads back what it wrote.
COMMAND_RW = 0x0507
# What the server offers, all within what QEMU's client accepts.
CAPABILITIES = {"capabilities": {
    "max_msg_fds": 8, "max_data_xfer_size": 1 << 20, "pgsizes": 4096, "max_dma_maps": 65535,
}}
# The longest message taken: a region access of max_data_xfer_size.
MAX_MESSAGE = HDR.size + 16 + (1 << 20)


class Broken(Exception):
    """A message that cannot be answered: the connection ends."""


def config_space(p: machine.Pci) -> bytearray:
    c = bytearray(CONFIG_SIZE)
    struct.pack_into("<HH", c, 0x00, p.vendor, p.device)
    c[0x08] = p.revision
    c[0x09:0x0C] = p.pci_class.to_bytes(3, "little")  # prog-if, subclass, class
    struct.pack_into("<HH", c, 0x2C, p.subsystem_vendor, p.subsystem_device)
    return c


class Function:
    """One claimed PCI function and its configuration space."""

    def __init__(self, p: machine.Pci) -> None:
        self.pci = p
        self.config = config_space(p)

    def reset(self) -> None:
        self.config = config_space(self.pci)

    def read(self, offset: int, count: int) -> bytes:
        return bytes(self.config[offset:offset + count])

    def write(self, offset: int, data: bytes) -> None:
        for i, b in enumerate(data):
            at = offset + i
            if at in (0x04, 0x05):  # command
                mask = (COMMAND_RW >> (8 * (at - 0x04))) & 0xFF
                self.config[at] = (self.config[at] & ~mask) | (b & mask)
            elif at in (0x0C, 0x3C):  # cache line size, interrupt line
                self.config[at] = b


def reply(hdr: tuple, body: bytes = b"") -> bytes:
    mid, cmd = hdr[0], hdr[1]
    return HDR.pack(mid, cmd, HDR.size + len(body), REPLY, 0) + body


def error(hdr: tuple, err: int) -> bytes:
    return HDR.pack(hdr[0], hdr[1], HDR.size, REPLY | ERROR, err)


def answer(fn: Function, hdr: tuple, body: bytes) -> bytes:
    """The reply to one message (header `hdr`, the rest `body`)."""
    cmd = hdr[1]
    if cmd == VERSION:
        if len(body) < 4:
            raise Broken("VERSION without a version")
        major, _minor = struct.unpack_from("<HH", body)
        if major != 0:
            return error(hdr, errno.ENOTSUP)
        caps = json.dumps(CAPABILITIES, separators=(",", ":")).encode() + b"\0"
        return reply(hdr, struct.pack("<HH", 0, 0) + caps)
    if cmd == DMA_MAP:
        return reply(hdr)
    if cmd == DMA_UNMAP:
        return reply(hdr, body)
    if cmd == GET_INFO:
        return reply(hdr, struct.pack("<IIII", 16, DEVICE_FLAGS_RESET | DEVICE_FLAGS_PCI, NUM_REGIONS, NUM_IRQS))
    if cmd == GET_REGION_INFO:
        if len(body) < 12:
            raise Broken("DEVICE_GET_REGION_INFO too short")
        index = struct.unpack_from("<I", body, 8)[0]
        if index >= NUM_REGIONS:
            return error(hdr, errno.EINVAL)
        if index == CONFIG_REGION:
            flags, size = REGION_FLAG_READ | REGION_FLAG_WRITE, CONFIG_SIZE
        else:
            flags, size = 0, 0
        # argsz, flags, index, cap_offset, size, offset (struct vfio_region_info)
        return reply(hdr, struct.pack("<IIIIQQ", 32, flags, index, 0, size, 0))
    if cmd == GET_IRQ_INFO:
        if len(body) < 12:
            raise Broken("DEVICE_GET_IRQ_INFO too short")
        index = struct.unpack_from("<I", body, 8)[0]
        if index >= NUM_IRQS:
            return error(hdr, errno.EINVAL)
        if index == ERR_IRQ:
            return reply(hdr, struct.pack("<IIII", 16, IRQ_INFO_EVENTFD, index, 1))
        return reply(hdr, struct.pack("<IIII", 16, 0, index, 0))
    if cmd == SET_IRQS:
        return reply(hdr)
    if cmd in (REGION_READ, REGION_WRITE):
        if len(body) < 16:
            raise Broken(f"{COMMANDS[cmd]} too short")
        offset, region, count = struct.unpack_from("<QII", body)
        if region != CONFIG_REGION or offset + count > CONFIG_SIZE:
            return error(hdr, errno.EINVAL)
        if cmd == REGION_READ:
            return reply(hdr, struct.pack("<QII", offset, region, count) + fn.read(offset, count))
        data = body[16:16 + count]
        if len(data) != count:
            raise Broken("REGION_WRITE with fewer bytes than its count")
        fn.write(offset, data)
        return reply(hdr, struct.pack("<QII", offset, region, count))
    if cmd == DEVICE_RESET:
        fn.reset()
        return reply(hdr)
    return error(hdr, errno.ENOSYS)


class Connection:
    """One QEMU on one function's socket: whole messages in, replies out."""

    def __init__(self, sock: socket.socket, fn: Function, log) -> None:
        self.sock, self.fn, self.log = sock, fn, log
        self.buf = bytearray()

    def receive(self) -> bool:
        """Read what arrived; answer each whole message. False: closed."""
        fds = array.array("i")
        data, anc, _flags, _addr = self.sock.recvmsg(1 << 16, socket.CMSG_SPACE(16 * fds.itemsize))
        for level, kind, payload in anc:
            if level == socket.SOL_SOCKET and kind == socket.SCM_RIGHTS:
                fds.frombytes(payload[: len(payload) - len(payload) % fds.itemsize])
        for fd in fds:  # guest memory (DMA_MAP), eventfds (SET_IRQS): unused
            os.close(fd)
        if not data:
            return False
        self.buf += data
        while len(self.buf) >= HDR.size:
            hdr = HDR.unpack_from(self.buf)
            size, flags = hdr[2], hdr[3]
            if size < HDR.size or size > MAX_MESSAGE:
                raise Broken(f"message size {size}")
            if len(self.buf) < size:
                break
            body = bytes(self.buf[HDR.size:size])
            del self.buf[:size]
            if flags & 0xF != 0:
                raise Broken(f"a reply ({flags:#x}) where a command was due")
            out = answer(self.fn, hdr, body)
            if not flags & NO_REPLY:
                self.sock.sendall(out)
        return True


def serve(m: machine.Machine, directory: Path, log=sys.stderr) -> None:
    sel = selectors.DefaultSelector()
    for p in m.pci:
        path = machine.socket_path(directory, p)
        # sockaddr_un holds 108 bytes, its last a NUL.
        if len(os.fsencode(path)) > 107:
            raise SystemExit(f"fakepci: {path} is too long for a UNIX socket; use a shorter directory")
        path.unlink(missing_ok=True)
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.bind(str(path))
        s.listen(1)
        sel.register(s, selectors.EVENT_READ, ("listen", Function(p)))
    (directory / "ready").write_text("".join(f"{p.slot} {p.ids()}\n" for p in m.pci))
    print(f"fakepci: serving {', '.join(f'{p.slot} [{p.ids()}]' for p in m.pci) or 'nothing'}", file=log, flush=True)
    while True:
        for key, _ in sel.select():
            kind, obj = key.data
            if kind == "listen":
                conn, _ = key.fileobj.accept()
                sel.register(conn, selectors.EVENT_READ, ("conn", Connection(conn, obj, log)))
                print(f"fakepci: {obj.pci.slot}: QEMU connected", file=log, flush=True)
                continue
            c: Connection = obj
            try:
                alive = c.receive()
            except (Broken, OSError) as e:
                print(f"fakepci: {c.fn.pci.slot}: connection ended: {e}", file=log, flush=True)
                alive = False
            if not alive:
                print(f"fakepci: {c.fn.pci.slot}: QEMU left", file=log, flush=True)
                sel.unregister(c.sock)
                c.sock.close()
                c.fn.reset()


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        m = machine.load(argv[1])
    except machine.Invalid as e:
        print(e, file=sys.stderr)
        return 1
    directory = Path(argv[2])
    directory.mkdir(parents=True, exist_ok=True)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    serve(m, directory)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
