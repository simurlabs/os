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
      For an app that draws in the terminal's own colours (by number), also
      `border fg N|default` for each colour a box's line is drawn in and
      `line bg N|reverse` for each background text is drawn on (N is the
      colour's number, 0 to 15).

  apps_check.py imv EXPECT.json -- COMMAND...
      Under a display of 24-bit colour: start imv (COMMAND, its overlay
      shown), take a picture of the screen and compare the background
      around a picture, the overlay's background and that its text colour
      is drawn with EXPECT ({"background": "#RRGGBB", "overlay":
      "#RRGGBB", "overlay_text": "#RRGGBB"}); imv saying an error fails.

  apps_check.py qt EXPECT.json
      Start a Qt application (PyQt6, QT_QPA_PLATFORMTHEME as given) and
      compare its palette with EXPECT ({"Window": "#RRGGBB", ...},
      the active colours by role).

  apps_check.py zed SCHEMA.json FILE...
      Each FILE against Zed's theme schema (jsonschema), and every style
      key one of the schema's own (the schema takes others silently).

  apps_check.py qute QUTEBROWSER_DIR CONFIG.py
      Run CONFIG.py as qutebrowser runs a config.py (`config` and `c`, its
      config.source() and config.load_autoconfig()), then check every
      setting it made against qutebrowser's own option list and types
      (configdata, from QUTEBROWSER_DIR); an unknown option or a value its
      type refuses fails.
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


def ansi_states(data):
    """The terminal colours (by number) a box's lines and text are drawn
    in: `border fg N|default` and `line bg N|reverse` lines."""
    out = set()
    fg, bg, rev = "default", None, False
    text = data.decode("utf-8", "replace")
    i = 0
    seq = re.compile(r"\x1b\[([0-9;:]*)m|\x1b\[[0-9;:?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[()][0-9A-Za-z]|\x1b[=>78]")
    while i < len(text):
        m = seq.match(text, i)
        if m:
            if m.group(1) is not None:
                codes = re.split("[;:]", m.group(1)) if m.group(1) else ["0"]
                for c in codes:
                    if c == "" or c == "0":
                        fg, bg, rev = "default", None, False
                    elif c == "7":
                        rev = True
                    elif c == "27":
                        rev = False
                    elif c == "39":
                        fg = "default"
                    elif c == "49":
                        bg = None
                    elif c.isdigit() and 30 <= int(c) <= 37:
                        fg = str(int(c) - 30)
                    elif c.isdigit() and 90 <= int(c) <= 97:
                        fg = str(int(c) - 90 + 8)
                    elif c.isdigit() and 40 <= int(c) <= 47:
                        bg = str(int(c) - 40)
                    elif c.isdigit() and 100 <= int(c) <= 107:
                        bg = str(int(c) - 100 + 8)
            i = m.end()
            continue
        ch = text[i]
        if ch in "─│┌┐└┘╭╮╰╯":
            out.add(f"border fg {fg}")
        elif not ch.isspace() and ch.isprintable():
            if rev:
                out.add("line bg reverse")
            elif bg is not None:
                out.add(f"line bg {bg}")
        i += 1
    return sorted(out)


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
            # The pty as the controlling terminal. Not fatal: in a container
            # this can be refused (EPERM), and the app still runs on the
            # pty, its size already set above.
            try:
                fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
            except OSError as e:
                os.write(slave, f"apps_check: TIOCSCTTY: {e} (going on)\r\n".encode())
            for n in (0, 1, 2):
                os.dup2(slave, n)
            if slave > 2:
                os.close(slave)
            os.environ.setdefault("TERM", "xterm-256color")
            os.environ["COLORTERM"] = "truecolor"
            os.execvp(cmd[0], cmd)
        except BaseException as e:
            # Said on the pty (fd 2 once dup2 ran, else the pty itself), so
            # the parent's `text` line shows why the command never ran.
            import traceback

            last = " | ".join(traceback.format_exc().strip().splitlines()[-3:])
            msg = f"apps_check: {type(e).__name__}: {e} [{last}]\r\n".encode("utf-8", "replace")
            for out in (2, slave):
                try:
                    os.write(out, msg)
                    break
                except OSError:
                    continue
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
    for c in ansi_states(data):
        print(c)
    # What it wrote, without its escapes, for a failing check to show.
    text = re.sub(rb"\x1b\[[0-9;:?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(\x07|\x1b\\)|\x1b[()][0-9A-Za-z]|\x1b[=>78]", b" ", data)
    text = re.sub(rb"\s+", b" ", text).decode("utf-8", "replace").strip()
    print(f"text {text[:300]}")
    return 0


def screen_pixels(points):
    """The colour of each (x, y) on the X display, as #RRGGBB."""
    import subprocess

    out = []
    for x, y in points:
        r = subprocess.run(
            ["import", "-window", "root", "-crop", f"1x1+{x}+{y}", "-depth", "8", "txt:-"],
            capture_output=True,
            text=True,
            check=True,
        )
        m = re.search(r"#([0-9A-Fa-f]{6})", r.stdout)
        out.append("#" + m.group(1).upper() if m else None)
    return out


def screen_colours(w, h):
    """The colours of the display's top-left WxH, as {#RRGGBB: pixels}."""
    import subprocess

    r = subprocess.run(
        ["import", "-window", "root", "-crop", f"{w}x{h}+0+0", "-depth", "8", "-format", "%c", "histogram:info:-"],
        capture_output=True,
        text=True,
        check=True,
    )
    out = {}
    for line in r.stdout.splitlines():
        m = re.match(r"\s*(\d+):.*#([0-9A-Fa-f]{6})", line)
        if m:
            out["#" + m.group(2).upper()] = int(m.group(1))
    return out


def imv(expect_file, cmd):
    import subprocess

    expect = {k: v.upper() for k, v in json.load(open(expect_file)).items()}
    # imv opens a window of 1280x720 at the screen's corner; a square
    # picture scaled to fit leaves the background either side of it. The
    # overlay is a box at the top left, its text on its background.
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    got = None
    try:
        end = time.monotonic() + 15
        while time.monotonic() < end and p.poll() is None:
            time.sleep(0.5)
            background = screen_pixels([(40, 400)])[0]
            top = screen_colours(1280, 40)
            # The overlay's background: the top strip's most common colour
            # that is not the window's background.
            box = sorted((n, c) for c, n in top.items() if c != background)
            got = {
                "background": background,
                "overlay": box[-1][1] if box else None,
                "overlay_text": expect.get("overlay_text") if expect.get("overlay_text") in top else None,
            }
            if all(got.get(k) == v for k, v in expect.items()):
                break
    finally:
        p.terminate()
        try:
            _, err = p.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            p.kill()
            _, err = p.communicate()
    err = err.decode("utf-8", "replace")
    print(json.dumps({"got": got, "stderr": err[-400:]}))
    bad = got is None or any(got.get(k) != v for k, v in expect.items())
    if re.search(r"(?i)error|invalid|unknown", err):
        print(f"imv said: {err}", file=sys.stderr)
        bad = True
    return 1 if bad else 0


QT_ROLES = [
    "WindowText", "Button", "Light", "Midlight", "Dark", "Mid", "Text",
    "BrightText", "ButtonText", "Base", "Window", "Shadow", "Highlight",
    "HighlightedText", "Link", "LinkVisited", "AlternateBase", "NoRole",
    "ToolTipBase", "ToolTipText", "PlaceholderText", "Accent",
]


def qt(expect_file):
    from PyQt6.QtGui import QPalette
    from PyQt6.QtWidgets import QApplication

    expect = json.load(open(expect_file))
    app = QApplication(["apps_check"])
    pal = app.palette()
    got = {}
    for n in expect:
        role = getattr(QPalette.ColorRole, n)
        got[n] = pal.color(QPalette.ColorGroup.Active, role).name().upper()
    print(json.dumps({"style": app.style().objectName(), "palette": got}, sort_keys=True))
    bad = False
    for n, want in expect.items():
        if got[n] != want.upper():
            print(f"{n}: got {got[n]}, want {want}", file=sys.stderr)
            bad = True
    return 1 if bad else 0


def zed(schema_file, files):
    import jsonschema

    schema = json.load(open(schema_file))
    known = set(schema["definitions"]["ThemeStyleContent"]["properties"])
    bad = 0
    for f in files:
        doc = json.load(open(f))
        errors = [e.message for e in jsonschema.Draft7Validator(schema).iter_errors(doc)]
        for t in doc.get("themes", []):
            for k in t.get("style", {}):
                if k not in known:
                    errors.append(f"style key {k!r} is not in the schema")
        for e in errors:
            print(f"{f}: {e}")
        bad += bool(errors)
    return 1 if bad else 0


class _Settings:
    """qutebrowser's `c`: dotted names to the values set."""

    def __init__(self, store, prefix=""):
        object.__setattr__(self, "_store", store)
        object.__setattr__(self, "_prefix", prefix)

    def __getattr__(self, name):
        return _Settings(self._store, f"{self._prefix}{name}.")

    def __setattr__(self, name, value):
        self._store[f"{self._prefix}{name}"] = value


def qute(qute_dir, config_py):
    import pathlib

    sys.path.insert(0, qute_dir)
    import qutebrowser.config.config  # noqa: F401  (configdata needs it loaded first)
    from qutebrowser.config import configdata

    configdata.init()
    store = {}
    c = _Settings(store)
    confdir = pathlib.Path(config_py).parent
    seen = {"autoconfig": 0, "sourced": []}

    class Config:
        configdir = confdir

        @staticmethod
        def load_autoconfig(value=True):
            seen["autoconfig"] += 1

        @staticmethod
        def source(filename):
            path = confdir / filename
            seen["sourced"].append(str(path))
            run(path)

    def run(path):
        code = compile(open(path).read(), str(path), "exec")
        exec(code, {"c": c, "config": Config})

    run(pathlib.Path(config_py))
    bad = False
    for k, v in sorted(store.items()):
        opt = configdata.DATA.get(k)
        if opt is None:
            print(f"{k}: not one of qutebrowser's options", file=sys.stderr)
            bad = True
            continue
        try:
            opt.typ.to_py(v)
        except Exception as e:  # its own type refuses the value
            print(f"{k} = {v!r}: {e}", file=sys.stderr)
            bad = True
    print(json.dumps({"settings": len(store), "autoconfig": seen["autoconfig"], "sourced": seen["sourced"]}))
    return 1 if bad else 0


def main(argv):
    if len(argv) >= 3 and argv[0] == "css":
        return css(argv[1], argv[2:])
    if len(argv) == 2 and argv[0] == "adw":
        return adw(argv[1])
    if len(argv) >= 5 and argv[0] == "term" and argv[3] == "--":
        return term(argv[1], argv[2], argv[4:])
    if len(argv) >= 4 and argv[0] == "imv" and argv[2] == "--":
        return imv(argv[1], argv[3:])
    if len(argv) == 2 and argv[0] == "qt":
        return qt(argv[1])
    if len(argv) >= 3 and argv[0] == "zed":
        return zed(argv[1], argv[2:])
    if len(argv) == 3 and argv[0] == "qute":
        return qute(argv[1], argv[2])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
