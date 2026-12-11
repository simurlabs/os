#!/usr/bin/env python3
"""Probe (not a test): install the Simurvan ISO in a UEFI VM the way a
person would, through the installer's screens, then log in and use the
desktop, recording the screen as video.

    drive.py ISO WORK_DIR

Writes WORK_DIR/installer.mp4, login.mp4, desktop.mp4, frames.tsv (every
screen change: time, segment, kind, size), steps.tsv (every step the
driver took, with its time), shots/*.png (full-size screens at each step),
events.jsonl (the installer's own events port), serial-*.log.

Keys are sent with QMP send-key; screens are taken with QMP screendump on a
second QMP socket, ~FPS times a second, scaled onto 1280x720 and piped to
ffmpeg (x264). A bar under the picture names the step and the time.
"""

import hashlib
import json
import os
import socket
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
E2E = os.path.join(HERE, "..", "..", "tests", "e2e")
sys.path.insert(0, E2E)
from check_handoff import kind_of, read_ppm  # noqa: E402
from PIL import Image, ImageDraw, ImageFont  # noqa: E402

FPS = float(os.environ.get("PROBE_FPS", "8"))
W, H, BAR = 1280, 720, 30
PASSWORD = os.environ.get("PROBE_PASSWORD", "simurvan-test")
SMP = os.environ.get("PROBE_SMP", "2")
MEM = os.environ.get("PROBE_MEM", "4096")

T0 = time.time()


def now():
    return time.time() - T0


# ---------------------------------------------------------------- QMP


class QMP:
    def __init__(self, path, wait=60.0):
        end = time.time() + wait
        while True:
            try:
                s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                s.connect(path)
                break
            except OSError:
                if time.time() > end:
                    raise
                time.sleep(0.2)
        self.s = s
        self.f = s.makefile("rw")
        self.lock = threading.Lock()
        self.f.readline()
        self.call("qmp_capabilities")

    def call(self, cmd, **args):
        with self.lock:
            msg = {"execute": cmd}
            if args:
                msg["arguments"] = args
            self.f.write(json.dumps(msg) + "\n")
            self.f.flush()
            while True:
                line = self.f.readline()
                if not line:
                    raise EOFError
                m = json.loads(line)
                if "return" in m or "error" in m:
                    return m


# ---------------------------------------------------------------- keys

LOWER = {c: c for c in "abcdefghijklmnopqrstuvwxyz0123456789"}
LOWER.update({" ": "spc", "-": "minus", "=": "equal", "[": "bracket_left", "]": "bracket_right",
              "\\": "backslash", ";": "semicolon", "'": "apostrophe", "`": "grave_accent",
              ",": "comma", ".": "dot", "/": "slash"})
SHIFT = {"!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9",
         ")": "0", "_": "minus", "+": "equal", "{": "bracket_left", "}": "bracket_right", "|": "backslash",
         ":": "semicolon", '"': "apostrophe", "~": "grave_accent", "<": "comma", ">": "dot", "?": "slash"}
NAMED = {"ret": "ret", "esc": "esc", "up": "up", "down": "down", "left": "left", "right": "right",
         "tab": "tab", "bksp": "backspace", "spc": "spc", "super": "meta_l", "ctrl": "ctrl",
         "shift": "shift", "alt": "alt"}


def chords(spec):
    """'ls -l{ret}{super+shift+2}' -> list of qcode chords (US layout)."""
    out, i = [], 0
    while i < len(spec):
        if spec[i] == "{" and "}" in spec[i:]:
            j = spec.index("}", i)
            out.append([NAMED.get(p, LOWER.get(p, p)) for p in spec[i + 1 : j].split("+")])
            i = j + 1
            continue
        c = spec[i]
        if c.isalpha() and c.isupper():
            out.append(["shift", c.lower()])
        elif c in SHIFT:
            out.append(["shift", SHIFT[c]])
        elif c in LOWER:
            out.append([LOWER[c]])
        i += 1
    return out


# ---------------------------------------------------------------- recorder


def font(size):
    for p in ("/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"):
        if os.path.exists(p):
            return ImageFont.truetype(p, size)
    return ImageFont.load_default()


class Recorder(threading.Thread):
    def __init__(self, sock, work, vm):
        super().__init__(daemon=True)
        self.sock, self.work, self.vm = sock, work, vm
        self.label = ""
        self.ff = None
        self.seg = None
        self.seg_t0 = 0.0
        self.seg_frames = 0
        self.stop = False
        self.lock = threading.Lock()
        self.latest = None  # (w, h, rgb)
        self.kind = "none"
        self.last_change = now()
        self.last_hash = None
        self.size = None
        self.frames = open(os.path.join(work, "frames.tsv"), "a")
        self.font = font(18)
        self.tmp = f"/dev/shm/probe-{vm}.ppm"
        self.dead = False

    def segment(self, name):
        with self.lock:
            self._close()
            if name is None:
                return
            path = os.path.join(self.work, name)
            self.ff = subprocess.Popen(
                ["ffmpeg", "-loglevel", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}",
                 "-r", str(FPS), "-i", "-", "-c:v", "libx264", "-preset", "veryfast", "-crf", "30",
                 "-pix_fmt", "yuv420p", "-movflags", "+faststart", path],
                stdin=subprocess.PIPE)
            self.seg, self.seg_t0, self.seg_frames = name, time.time(), 0

    def seg_time(self):
        return time.time() - self.seg_t0 if self.seg else 0.0

    def _close(self):
        if self.ff:
            try:
                self.ff.stdin.close()
            except OSError:
                pass
            self.ff.wait()
            self.ff = None

    def compose(self, w, h, rgb):
        img = Image.frombytes("RGB", (w, h), bytes(rgb[: w * h * 3]))
        scale = min(W / w, (H - BAR) / h)
        nw, nh = max(1, int(w * scale)), max(1, int(h * scale))
        img = img.resize((nw, nh), Image.BILINEAR)
        canvas = Image.new("RGB", (W, H), (0, 0, 0))
        canvas.paste(img, ((W - nw) // 2, (H - BAR - nh) // 2))
        d = ImageDraw.Draw(canvas)
        d.rectangle([0, H - BAR, W, H], fill=(20, 20, 20))
        t = self.seg_time()
        txt = f"{int(t // 60):02d}:{t % 60:05.2f}  [{self.vm}] {self.label}  ({w}x{h}, {self.kind})"
        d.text((8, H - BAR + 5), txt, fill=(230, 230, 230), font=self.font)
        return canvas.tobytes()

    def run(self):
        try:
            q = QMP(self.sock)
        except OSError:
            self.dead = True
            return
        interval = 1.0 / FPS
        frame = None
        try:
            while not self.stop:
                t = time.time()
                r = q.call("screendump", filename=self.tmp)
                if "return" in r and os.path.exists(self.tmp):
                    data = open(self.tmp, "rb").read()
                    try:
                        w, h, rgb = read_ppm(data)
                    except (ValueError, IndexError):
                        w = None
                    if w:
                        hsh = hashlib.md5(rgb[:: 61]).hexdigest()
                        if hsh != self.last_hash:
                            kind = kind_of(w, h, rgb)[0]
                            self.last_hash = hsh
                            self.last_change = now()
                            if kind != self.kind or (w, h) != self.size:
                                self.frames.write(f"{now():.2f}\t{self.vm}\t{self.seg}\t{self.seg_time():.2f}\t{kind}\t{w}x{h}\t{self.label}\n")
                                self.frames.flush()
                            self.kind, self.size = kind, (w, h)
                        self.latest = (w, h, rgb)
                        frame = None  # recompose (the bar's time moves)
                with self.lock:
                    if self.ff and self.latest:
                        due = int((time.time() - self.seg_t0) * FPS) + 1 - self.seg_frames
                        if due > 0:
                            frame = self.compose(*self.latest)
                            for _ in range(min(due, int(FPS * 5))):
                                self.ff.stdin.write(frame)
                                self.seg_frames += 1
                            self.seg_frames += max(0, due - int(FPS * 5))
                dt = time.time() - t
                time.sleep(max(0.0, interval - dt))
        except (EOFError, OSError, BrokenPipeError):
            pass
        self.dead = True

    def snap(self, name):
        if not self.latest:
            return
        w, h, rgb = self.latest
        Image.frombytes("RGB", (w, h), bytes(rgb[: w * h * 3])).save(os.path.join(self.work, "shots", f"{name}.png"))


# ---------------------------------------------------------------- VM


class VM:
    def __init__(self, work, name, args):
        self.work, self.name = work, name
        self.qsock = os.path.join(work, f"qmp-{name}.sock")
        self.rsock = os.path.join(work, f"rec-{name}.sock")
        for s in (self.qsock, self.rsock):
            if os.path.exists(s):
                os.unlink(s)
        cmd = ["qemu-system-x86_64", "-machine", "q35", "-accel", "kvm", "-cpu", cpu(), "-smp", SMP, "-m", MEM,
               "-qmp", f"unix:{self.qsock},server,nowait", "-qmp", f"unix:{self.rsock},server,nowait",
               "-display", "none", "-serial", f"file:{os.path.join(work, 'serial-' + name + '.log')}",
               "-no-reboot"] + args
        log(f"qemu: {' '.join(cmd)}")
        self.p = subprocess.Popen(cmd)
        self.q = QMP(self.qsock)
        self.rec = Recorder(self.rsock, work, name)
        self.rec.start()

    def alive(self):
        return self.p.poll() is None

    def keys(self, spec, gap=0.09):
        for ch in chords(spec):
            if not self.alive():
                return
            self.q.call("send-key", keys=[{"type": "qcode", "data": k} for k in ch])
            time.sleep(gap)

    def wait_exit(self, timeout):
        try:
            self.p.wait(timeout)
            return True
        except subprocess.TimeoutExpired:
            return False

    def end(self):
        if self.alive():
            try:
                self.q.call("quit")
            except (EOFError, OSError):
                pass
            self.wait_exit(30)
        self.rec.stop = True
        self.rec.join(10)
        self.rec.segment(None)


def cpu():
    c = "host"
    if "amx_tile" in open("/proc/cpuinfo").read():
        c += ",-amx-tile,-amx-int8,-amx-bf16"
    return c


STEPS = None


def log(msg):
    print(f"[{now():8.2f}] {msg}", flush=True)


def step(vm, label, snap=None):
    vm.rec.label = label
    STEPS.write(f"{now():.2f}\t{vm.name}\t{vm.rec.seg}\t{vm.rec.seg_time():.2f}\t{vm.rec.kind}\t{label}\n")
    STEPS.flush()
    log(f"STEP [{vm.name} {vm.rec.seg} @{vm.rec.seg_time():.1f}s kind={vm.rec.kind}] {label}")
    if snap:
        time.sleep(0.3)
        vm.rec.snap(snap)


def wait_for(vm, pred, timeout, what):
    end = time.time() + timeout
    while time.time() < end:
        if not vm.alive():
            log(f"VM gone while waiting for {what}")
            return False
        if pred():
            return True
        time.sleep(0.2)
    log(f"TIMEOUT after {timeout}s waiting for {what} (kind={vm.rec.kind})")
    return False


def stable(vm, secs):
    return lambda: now() - vm.rec.last_change >= secs


# ---------------------------------------------------------------- the install


def install(work, iso, code, nvram, disk):
    vm = VM(work, "install", [
        "-drive", f"if=pflash,format=raw,readonly=on,file={code}",
        "-drive", f"if=pflash,format=raw,file={nvram}",
        "-drive", f"file={disk},if=virtio,format=qcow2",
        "-cdrom", iso, "-boot", "d",
        "-netdev", "user,id=n0", "-device", "virtio-net-pci,netdev=n0,romfile=",
        "-device", "virtio-serial-pci", "-chardev", f"file,id=ev,path={os.path.join(work, 'events.jsonl')}",
        "-device", "virtserialport,chardev=ev,name=org.simurvan.install.0",
    ])
    vm.rec.segment("installer.mp4")
    step(vm, "power on: firmware, Limine, boot screen")
    seen_splash = lambda: vm.rec.kind == "splash"  # noqa: E731
    wait_for(vm, seen_splash, 120, "the boot screen (splash)")
    step(vm, "boot screen shown", "i01-splash")
    wait_for(vm, lambda: vm.rec.kind not in ("splash", "black", "none"), 300, "the installer's first frame")
    step(vm, "installer's first frame (splash gone)", "i02-first-frame")
    time.sleep(8)
    step(vm, "Welcome", "i03-welcome")
    time.sleep(2)
    vm.keys("{ret}")
    time.sleep(3)
    step(vm, "Keyboard", "i04-keyboard")
    vm.keys("us", gap=0.3)
    time.sleep(2)
    step(vm, "Keyboard: typed 'us'", "i05-keyboard-us")
    vm.keys("{ret}")
    time.sleep(4)
    step(vm, "Disk", "i06-disk")
    vm.keys("{ret}")
    time.sleep(3)
    step(vm, "How (whole disk)", "i07-how")
    vm.keys("{ret}")
    time.sleep(3)
    step(vm, "Encryption question", "i08-encrypt")
    vm.keys("{up}")
    time.sleep(1.5)
    step(vm, "Encryption: No selected", "i09-encrypt-no")
    vm.keys("{ret}")
    time.sleep(3)
    step(vm, "You: name", "i10-you")
    vm.keys("Saman Shirdel", gap=0.15)
    time.sleep(1)
    vm.keys("{ret}")
    time.sleep(1.5)
    step(vm, "You: user name suggested", "i11-you-user")
    vm.keys("{ret}")
    time.sleep(1)
    vm.keys(PASSWORD, gap=0.15)
    vm.keys("{ret}")
    time.sleep(1)
    vm.keys(PASSWORD, gap=0.15)
    time.sleep(1)
    step(vm, "You: password confirmed (typed)", "i12-you-pw")
    vm.keys("{ret}")
    time.sleep(1.5)
    step(vm, "You: host name suggested", "i13-you-host")
    vm.keys("{ret}")
    time.sleep(3)
    step(vm, "Region (guessed)", "i14-region")
    vm.keys("tehran", gap=0.2)
    time.sleep(2)
    step(vm, "Region: typed 'tehran'", "i15-region-tehran")
    vm.keys("{ret}")
    time.sleep(4)
    step(vm, "Summary", "i16-summary")
    time.sleep(3)
    vm.keys("{right}")
    time.sleep(1)
    vm.keys("{ret}")
    time.sleep(2.5)
    step(vm, "Are you sure? (starts on Go back)", "i17-are-you-sure")
    vm.keys("{right}")
    time.sleep(1.5)
    step(vm, "Are you sure? Install selected", "i18-are-you-sure-install")
    vm.keys("{ret}")
    t_install = now()
    step(vm, "install begins")
    ev = os.path.join(work, "events.jsonl")

    def events():
        try:
            raw = open(ev, errors="replace").read()
        except OSError:
            return []
        out = []
        for line in raw.splitlines():
            try:
                out.append(json.loads(line.strip().strip("\x00")))
            except json.JSONDecodeError:
                pass
        return out

    n = 0
    detail_shown = False
    last_step_name = None
    while vm.alive() and now() - t_install < 1800:
        evs = events()
        if any(e.get("event") in ("installed", "failed") for e in evs):
            break
        # name the current step on the bar
        for e in reversed(evs):
            if e.get("event") == "start":
                nm = f"installing: step {e.get('step')} {e.get('name', '')}"
                if nm != last_step_name:
                    last_step_name = nm
                    step(vm, nm, f"i20-step-{e.get('step'):02d}" if isinstance(e.get("step"), int) else None)
                break
        if not detail_shown and now() - t_install > 60:
            detail_shown = True
            step(vm, "Enter: show the details", None)
            vm.keys("{ret}")
            time.sleep(4)
            vm.rec.snap("i19-details")
            time.sleep(15)
            vm.keys("{ret}")
            step(vm, "Enter: hide the details", "i19b-details-hidden")
        n += 1
        time.sleep(2)
    ok = any(e.get("event") == "installed" for e in events())
    log(f"install {'finished' if ok else 'DID NOT finish'} after {now() - t_install:.0f}s")
    STEPS.write(f"{now():.2f}\tinstall\t-\t-\t-\tINSTALL-SECONDS {now() - t_install:.0f} ok={ok}\n")
    time.sleep(6)
    step(vm, "Done screen" if ok else "install stopped/failed", "i30-done" if ok else "i30-failed")
    time.sleep(6)
    vm.rec.snap("i31-done-later")
    if ok:
        vm.keys("{ret}")
        time.sleep(2.5)
        step(vm, "Enter on Done (skip animation / restart)", "i32-done-enter")
        vm.keys("{ret}")
        step(vm, "Enter again: restart")
        if not vm.wait_exit(120):
            step(vm, "machine did NOT restart within 120 s of Enter", "i33-no-restart")
        else:
            step(vm, "machine restarted (QEMU exited, -no-reboot)")
    else:
        time.sleep(20)
    time.sleep(1)
    vm.end()
    return ok


# ---------------------------------------------------------------- first boot, login, desktop


def first_boot(work, code, nvram, disk):
    vm = VM(work, "boot1", [
        "-drive", f"if=pflash,format=raw,readonly=on,file={code}",
        "-drive", f"if=pflash,format=raw,file={nvram}",
        "-drive", f"file={disk},if=virtio,format=qcow2",
        "-netdev", "user,id=n0", "-device", "virtio-net-pci,netdev=n0,romfile=",
    ])
    vm.rec.segment("login.mp4")
    step(vm, "power on the installed system")
    wait_for(vm, lambda: vm.rec.kind == "splash", 120, "the boot screen")
    step(vm, "boot screen", "l01-splash")
    ok = wait_for(vm, lambda: vm.rec.kind == "field" and now() - vm.rec.last_change >= 2, 400, "the login screen (field)")
    if not ok:
        # whatever it is, wait for a still screen and go on
        wait_for(vm, stable(vm, 5), 120, "a still screen")
    step(vm, "login screen up" if ok else "login screen NOT recognised (field); still screen", "l02-greeter")
    STEPS.write(f"{now():.2f}\tboot1\t-\t-\t-\tGREETER-SECONDS {now():.0f}\n")
    time.sleep(4)
    step(vm, "typing a wrong password")
    vm.keys("wrongpass", gap=0.25)
    time.sleep(1)
    vm.rec.snap("l03-wrong-typed")
    vm.keys("{ret}")
    time.sleep(1.5)
    step(vm, "Return with the wrong password", "l04-wrong-1s")
    time.sleep(4)
    vm.rec.snap("l05-wrong-5s")
    step(vm, "Esc: empty the field")
    vm.keys("{esc}")
    time.sleep(2)
    vm.rec.snap("l06-esc")
    step(vm, "typing the real password")
    vm.keys(PASSWORD, gap=0.25)
    time.sleep(1)
    step(vm, "password typed (hidden)", "l07-typed")
    vm.keys("{tab}")
    time.sleep(2)
    step(vm, "Tab: password shown", "l08-tab-shown")
    vm.keys("{tab}")
    time.sleep(2)
    step(vm, "Tab again: hidden", "l09-tab-hidden")
    vm.keys("{ret}")
    t_ret = now()
    step(vm, "Return: log in")
    seen = []

    def at_desktop():
        k = vm.rec.kind
        if not seen or seen[-1] != k:
            seen.append(k)
        return k in ("light", "other") and now() - vm.rec.last_change >= 3 and now() - t_ret > 2

    ok2 = wait_for(vm, at_desktop, 240, "the desktop (light/other, still 3s)")
    d = now() - t_ret
    step(vm, f"desktop up {d:.1f}s after Return (kinds: {'>'.join(seen)})" if ok2 else "desktop NOT recognised", "l10-desktop")
    STEPS.write(f"{now():.2f}\tboot1\t-\t-\t-\tLOGIN-TO-DESKTOP-SECONDS {d:.1f} kinds={'>'.join(seen)}\n")
    time.sleep(8)
    vm.rec.snap("l11-desktop-8s")
    vm.rec.segment("desktop.mp4")
    desktop(vm)
    step(vm, "ACPI power button (system_powerdown)")
    t_off = now()
    try:
        vm.q.call("system_powerdown")
    except (EOFError, OSError):
        pass
    time.sleep(3)
    vm.rec.snap("d99-shutdown")
    if vm.wait_exit(120):
        STEPS.write(f"{now():.2f}\tboot1\t-\t-\t-\tSHUTDOWN-SECONDS {now() - t_off:.1f}\n")
        log(f"powered off in {now() - t_off:.1f}s")
    else:
        step(vm, "did NOT power off within 120 s", "d99-no-poweroff")
    vm.end()


def desktop(vm):
    k = vm.keys
    step(vm, "desktop, nothing open", "d01-desktop")
    time.sleep(3)
    step(vm, "Super+Return: terminal")
    k("{super+ret}")
    time.sleep(5)
    vm.rec.snap("d02-terminal")
    for cmd, wait, shot in (
        ("simurvan status", 8, "d03-status"),
        ("simurvan doctor", 20, "d04-doctor"),
        ("clear; simurvan update --dry-run", 60, "d05-update-dry"),
    ):
        step(vm, f"$ {cmd}")
        k(cmd, gap=0.07)
        k("{ret}")
        time.sleep(wait)
        vm.rec.snap(shot)
    step(vm, "$ sudo simurvan rollback --list")
    k("clear; sudo simurvan rollback --list", gap=0.07)
    k("{ret}")
    time.sleep(3)
    vm.rec.snap("d06-sudo-prompt")
    k(PASSWORD, gap=0.1)
    k("{ret}")
    time.sleep(10)
    step(vm, "rollback --list output", "d07-rollback-list")
    step(vm, "$ simurvan --help")
    k("clear; simurvan --help", gap=0.07)
    k("{ret}")
    time.sleep(4)
    vm.rec.snap("d08-help")
    for chord, label, wait, shot, close in (
        ("{super+spc}", "Super+Space: palette", 3, "d10-palette", None),
        ("files", "palette: typed 'files'", 2, "d11-palette-files", "{esc}"),
        ("{super+slash}", "Super+/: keybinding sheet", 3, "d12-keysheet", "{esc}"),
        ("{super+e}", "Super+E: files (Nautilus)", 8, "d13-files", None),
        ("{super+t}", "Super+T: float", 2, "d14-float", None),
        ("{super+t}", "Super+T: tile again", 2, "d15-tile", None),
        ("{super+shift+2}", "Super+Shift+2: send to workspace 2", 2, "d16-send2", None),
        ("{super+2}", "Super+2: workspace 2", 2, "d17-ws2", None),
        ("{super+1}", "Super+1: workspace 1", 2, "d18-ws1", None),
        ("{super+2}", "Super+2", 2, None, None),
        ("{super+q}", "Super+Q: close files", 2, "d19-closed", None),
        ("{super+1}", "Super+1", 2, None, None),
        ("{super+p}", "Super+P: project switcher", 3, "d20-projects", "{esc}"),
        ("{super+m}", "Super+M: focus mode", 3, "d21-focus", "{esc}"),
        ("{super+comma}", "Super+comma: settings", 6, "d22-settings", "{esc}"),
        ("{super+ctrl+esc}", "Super+Ctrl+Esc: power menu", 3, "d23-power", "{esc}"),
        ("{super+n}", "Super+N: editor (Neovim in foot)", 5, "d24-editor", None),
        ("{super+q}", "Super+Q: close editor", 2, None, None),
        ("{super+b}", "Super+B: browser (Chromium)", 25, "d25-browser", None),
        ("{super+q}", "Super+Q: close browser", 3, "d26-browser-closed", None),
        ("{super+shift+s}", "Super+Shift+S: screenshot region", 3, "d27-shot-region", "{esc}"),
        ("{super+ctrl+l}", "Super+Ctrl+L: lock", 5, "d28-lock", None),
    ):
        step(vm, label)
        k(chord, gap=0.15)
        time.sleep(wait)
        if shot:
            vm.rec.snap(shot)
        if close:
            k(close)
            time.sleep(2)
    step(vm, "unlock: typing the password")
    k(PASSWORD, gap=0.2)
    k("{ret}")
    time.sleep(5)
    step(vm, "after unlock", "d29-unlocked")
    # what the screens showed, as text too, for the report
    step(vm, "collect outputs into ~/probe-out.txt")
    k("{super+ret}")
    time.sleep(4)
    k("(set -x; simurvan status; simurvan doctor; simurvan update --dry-run; simurvan rollback --list; "
      "hyprctl clients; hyprctl layers; hyprctl monitors; systemctl --failed; uptime) >~/probe-out.txt 2>&1; sync; echo DONE",
      gap=0.03)
    k("{ret}")
    time.sleep(70)
    vm.rec.snap("d30-collected")


def main():
    global STEPS
    iso, work = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
    os.makedirs(os.path.join(work, "shots"), exist_ok=True)
    STEPS = open(os.path.join(work, "steps.tsv"), "a")
    code = next(c for c in ("/usr/share/OVMF/OVMF_CODE_4M.fd", "/usr/share/OVMF/OVMF_CODE.fd") if os.path.exists(c))
    vars_ = code.replace("CODE", "VARS")
    nvram, disk = os.path.join(work, "vars.fd"), os.path.join(work, "disk.qcow2")
    subprocess.run(["cp", vars_, nvram], check=True)
    subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", disk, "30G"], check=True)
    ok = install(work, iso, code, nvram, disk)
    if not ok and os.environ.get("PROBE_BOOT_ANYWAY") != "1":
        log("install failed: no first boot")
        return 1
    first_boot(work, code, nvram, disk)
    return 0


if __name__ == "__main__":
    sys.exit(main())
