#!/usr/bin/env python3
"""The apps' own checks for tests/theme_apps_test.sh (ADR 0237).

  apps_check.py css 3|4 FILE...
      Load each file with GTK 3's or GTK 4's own CSS parser; any parsing
      error is printed and fails. GTK 3's file imports adw-gtk3, which
      must be installed (adw-gtk-theme).

  apps_check.py adw EXPECT.json
      Under a display: start libadwaita (Adw.init) and read the colours its
      widgets get, through a probe at a lower priority than the person's
      gtk.css (`color: var(--window-bg-color)` and so on). EXPECT is
      {"dark": bool, "colours": {"window-bg-color": "#RRGGBB", ...}}:
      libadwaita's dark or light and every colour must be as given. Prints
      what it read as JSON.

  apps_check.py term SECONDS KEYS -- COMMAND...
      Run COMMAND in a pseudo-terminal of 120x40 as a person would, type
      KEYS after SECONDS (\\r and \\x1b understood), wait for it to end
      (SECONDS more at most), then print its exit code and every 24-bit
      colour it drew, as `exit N` then `fg #RRGGBB` / `bg #RRGGBB` lines,
      then `text ...`: the start of what it wrote, without its escapes.
"""

import json
import os
import pty
import re
import select
import signal
import struct
import sys
import time


def css(version, files):
    import gi

    gi.require_version("Gtk", f"{version}.0")
    from gi.repository import Gtk  # noqa: E402

    bad = 0
    for f in files:
        errors = []
        p = Gtk.CssProvider()

        def said(_p, section, err, errors=errors):
            where = section.to_string() if hasattr(section, "to_string") else ""
            errors.append(f"{where}: {err.message}")

        p.connect("parsing-error", said)
        try:
            p.load_from_path(f)
        except Exception as e:  # GTK 3 raises as well as signalling
            errors.append(str(e))
        for e in errors:
            print(f"{f}: {e}")
        bad += bool(errors)
    return 1 if bad else 0


PROBES = [
    "window-bg-color",
    "window-fg-color",
    "view-bg-color",
    "headerbar-bg-color",
    "sidebar-bg-color",
    "card-bg-color",
    "popover-bg-color",
    "accent-bg-color",
    "accent-fg-color",
    "destructive-bg-color",
    "success-bg-color",
    "warning-bg-color",
    "error-bg-color",
]


def adw(expect_file):
    import gi

    gi.require_version("Gtk", "4.0")
    gi.require_version("Adw", "1")
    from gi.repository import Adw, Gdk, GLib, Gtk  # noqa: E402

    expect = json.load(open(expect_file))
    Adw.init()
    sm = Adw.StyleManager.get_default()
    # libadwaita reads the scheme (GSettings, or the settings portal) as it
    # starts; let its first answers in.
    ctx = GLib.MainContext.default()
    end = time.monotonic() + 3
    while time.monotonic() < end:
        ctx.iteration(False)
        if sm.get_dark() == expect["dark"]:
            break
        time.sleep(0.05)
    probe = Gtk.CssProvider()
    probe.load_from_string(
        "\n".join(f"label.p-{n} {{ color: var(--{n}); }}" for n in PROBES)
    )
    # Below the person's gtk.css (USER), as an app's own style would be.
    Gtk.StyleContext.add_provider_for_display(
        Gdk.Display.get_default(), probe, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
    )
    box = Gtk.Box()
    labels = {}
    for n in PROBES:
        lab = Gtk.Label(label=n)
        lab.add_css_class(f"p-{n}")
        box.append(lab)
        labels[n] = lab
    win = Gtk.Window()
    win.set_child(box)
    win.present()
    for _ in range(50):
        ctx.iteration(False)
        time.sleep(0.01)

    def hexof(rgba):
        return "#%02X%02X%02X" % tuple(round(x * 255) for x in (rgba.red, rgba.green, rgba.blue))

    got = {n: hexof(labels[n].get_color()) for n in PROBES}
    out = {"dark": sm.get_dark(), "colours": got}
    print(json.dumps(out, sort_keys=True))
    bad = out["dark"] != expect["dark"]
    for n, want in expect["colours"].items():
        if got.get(n, "").upper() != want.upper():
            print(f"{n}: got {got.get(n)}, want {want}", file=sys.stderr)
            bad = True
    if out["dark"] != expect["dark"]:
        print(f"dark: got {out['dark']}, want {expect['dark']}", file=sys.stderr)
    then = expect.get("then")
    if then and not bad:
        # A change while the app runs: GSettings' file is written, and
        # libadwaita must follow within five seconds.
        with open(then["keyfile"], "w") as f:
            f.write(then["write"])
        end = time.monotonic() + 5
        while time.monotonic() < end and sm.get_dark() != then["dark"]:
            ctx.iteration(False)
            time.sleep(0.05)
        print(json.dumps({"then_dark": sm.get_dark()}))
        if sm.get_dark() != then["dark"]:
            print(f"then dark: got {sm.get_dark()}, want {then['dark']}", file=sys.stderr)
            bad = True
    return 1 if bad else 0


SGR = re.compile(rb"\x1b\[([0-9;:]*)m")


def colours(data):
    """Every 24-bit colour in the SGR sequences of `data`."""
    seen = set()
    for m in SGR.finditer(data):
        p = [x for x in re.split(rb"[;:]", m.group(1))]
        i = 0
        while i < len(p):
            if p[i] in (b"38", b"48") and i + 4 < len(p) and p[i + 1] == b"2":
                # 38;2;R;G;B (or 38:2::R:G:B, an empty colour space id)
                rest = [x for x in p[i + 2 : i + 6] if x != b""][:3]
                if len(rest) == 3:
                    kind = "fg" if p[i] == b"38" else "bg"
                    seen.add(f"{kind} #%02X%02X%02X" % tuple(int(x) for x in rest))
                i += 5
            else:
                i += 1
    return sorted(seen)


def term(seconds, keys, cmd):
    seconds = float(seconds)
    keys = keys.encode().decode("unicode_escape").encode("latin-1")
    import fcntl
    import termios

    # The terminal's size is set before the command starts: a size set
    # after it (and a SIGWINCH it has no handler for yet) can be missed, and
    # btop then waits on a terminal too small to draw in.
    fd, slave = os.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 120, 0, 0))
    pid = os.fork()
    if pid == 0:
        try:
            os.close(fd)
            os.setsid()
            fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
            for n in (0, 1, 2):
                os.dup2(slave, n)
            if slave > 2:
                os.close(slave)
            os.environ.setdefault("TERM", "xterm-256color")
            os.environ["COLORTERM"] = "truecolor"
            os.execvp(cmd[0], cmd)
        finally:
            os._exit(127)
    os.close(slave)
    data = b""
    sent = False
    start = time.monotonic()
    code = None
    while True:
        now = time.monotonic() - start
        if not sent and now >= seconds:
            os.write(fd, keys)
            sent = True
        if now >= 2 * seconds + 2:
            os.kill(pid, signal.SIGKILL)
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            try:
                chunk = os.read(fd, 65536)
            except OSError:
                chunk = b""
            if not chunk:
                break
            data += chunk
            # Answer a cursor position query, as a terminal would.
            if b"\x1b[6n" in chunk:
                os.write(fd, b"\x1b[1;1R")
        w, status = os.waitpid(pid, os.WNOHANG)
        if w:
            code = os.waitstatus_to_exitcode(status)
            # What is left to read.
            while select.select([fd], [], [], 0.1)[0]:
                try:
                    chunk = os.read(fd, 65536)
                except OSError:
                    break
                if not chunk:
                    break
                data += chunk
            break
    if code is None:
        _, status = os.waitpid(pid, 0)
        code = os.waitstatus_to_exitcode(status)
    if os.environ.get("APPS_CHECK_RAW"):
        open(os.environ["APPS_CHECK_RAW"], "wb").write(data)
    print(f"exit {code}")
    for c in colours(data):
        print(c)
    # What it wrote, without its escapes, for a failing check to show.
    text = re.sub(rb"\x1b\[[0-9;:?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(\x07|\x1b\\)|\x1b[()][0-9A-Za-z]|\x1b[=>78]", b" ", data)
    text = re.sub(rb"\s+", b" ", text).decode("utf-8", "replace").strip()
    print(f"text {text[:300]}")
    return 0


def main(argv):
    if len(argv) >= 3 and argv[0] == "css":
        return css(argv[1], argv[2:])
    if len(argv) == 2 and argv[0] == "adw":
        return adw(argv[1])
    if len(argv) >= 5 and argv[0] == "term" and argv[3] == "--":
        return term(argv[1], argv[2], argv[4:])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
