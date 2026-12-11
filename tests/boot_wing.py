#!/usr/bin/env python3
"""The boot screen's passphrase field (ADR 0083) as Plymouth itself draws it.

    tests/boot_wing.py OUT_DIR WIDTHxHEIGHT...

For each size: an X server of that size (Xvfb), plymouthd with its X11
renderer and the theme in system/usr/share/simurvan/boot/plymouth (the real
simurvan.script, the real images), the passphrase asked as systemd asks it
(`plymouth ask-for-password`), keys typed into Plymouth's window
(xdotool), the screen read back (ImageMagick's import). Needs root (plymouthd),
Xvfb, xdotool, ImageMagick, util-linux's script and Pillow. The pictures are
left in OUT_DIR.

What it holds, at every size:
  - the wing stands where the login screen's stands, to the pixel
    (packaging/art/make-boot-art.py: greeter_layout, wing_places,
    wing_sheet, from shell/greeter/Zafaran.js): each of its 13 feathers is
    drawn at its place, whole on the screen, between the bird and the line,
    the wing centred on the screen;
  - the length is not on the screen: with nothing typed none is lit and the
    line is at rest; with 1 to 100 characters typed, always 7 of the 13 are
    lit, in the pattern (i * 5 + turn) mod 13 < 7, the turn moving on by 3
    at each key, the line one length (the login screen's lineOpen); a
    passphrase typed to any length in 1..100 is the same picture as every
    other one 13 keys apart from it (the picture says nothing but the
    pattern's turn), and the field is the same picture whatever the length
    for one turn;
  - nothing in the field moves between keys (two pictures 0.5 s apart are
    the same);
  - a wrong passphrase (the same prompt asked again after an answer): the
    feathers it lit are ember, the line ember and at rest, nothing lit;
    the next key: no ember; another prompt after an answer: no ember.
"""
import importlib.util
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

from PIL import Image, ImageChops

ROOT = Path(__file__).resolve().parents[1]
# The theme under test; another (an older one, to show what it drew) with
# BOOT_WING_THEME=DIR.
PLY = Path(os.environ.get("BOOT_WING_THEME") or ROOT / "system/usr/share/simurvan/boot/plymouth")
_spec = importlib.util.spec_from_file_location("make_boot_art", ROOT / "packaging/art/make-boot-art.py")
art = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(art)

NIGHT = (0x1A, 0x1D, 0x24)
LENGTHS = (1, 2, 5, 8, 13, 14, 24, 27, 32, 33, 40, 53, 64, 66, 79, 92, 100)
PROMPT = "Please enter passphrase for disk root (cryptroot):"
THEME = "simurvan-wing-test"
DISPLAY = ":73"

failures = []
passes = 0


def check(name, ok, detail=""):
    global passes
    if ok:
        passes += 1
    else:
        failures.append(name)
        print(f"FAIL {name}" + (f": {detail}" if detail else ""), flush=True)


def gone():
    """No plymouthd and no X server on DISPLAY are left, from this run or an
    earlier one."""
    subprocess.run(["pkill", "-x", "plymouthd"])
    subprocess.run(["pkill", "-f", f"^Xvfb {DISPLAY} "])
    for _ in range(100):
        if subprocess.run(["pgrep", "-f", f"^(plymouthd|Xvfb {DISPLAY} )"], capture_output=True).returncode != 0:
            break
        time.sleep(0.05)
    else:
        subprocess.run(["pkill", "-9", "-x", "plymouthd"])
        subprocess.run(["pkill", "-9", "-f", f"^Xvfb {DISPLAY} "])
        time.sleep(0.3)
    for f in (f"/tmp/.X{DISPLAY[1:]}-lock", f"/tmp/.X11-unix/X{DISPLAY[1:]}"):
        Path(f).unlink(missing_ok=True)


class Plymouth:
    """Xvfb and plymouthd at one size, the theme from the repository;
    `preload`, a library preloaded into plymouthd alone (tests/boot_caps.py)."""

    def __init__(self, width, height, out, preload=None):
        self.w, self.h, self.out = width, height, out
        self.preload = preload
        self.env = dict(os.environ, DISPLAY=DISPLAY)
        self.procs = []
        self.asks = []

    def __enter__(self):
        themes = Path("/run/plymouth/themes") / THEME
        themes.mkdir(parents=True, exist_ok=True)
        (themes / f"{THEME}.plymouth").write_text(
            "[Plymouth Theme]\nName=wing test\nModuleName=script\n\n[script]\n"
            f"ImageDir={PLY}\nScriptFile={PLY}/simurvan.script\n")
        # Nothing left from an earlier run on this display or in Plymouth.
        gone()
        self.procs.append(subprocess.Popen(
            ["Xvfb", DISPLAY, "-screen", "0", f"{self.w}x{self.h}x24", "-nolisten", "tcp"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
        for _ in range(200):
            geo = subprocess.run(["xdotool", "getdisplaygeometry"], env=self.env, capture_output=True, text=True)
            if geo.stdout.split() == [str(self.w), str(self.h)]:
                break
            time.sleep(0.05)
        else:
            sys.exit(f"boot_wing: no X server of {self.w}x{self.h} on {DISPLAY}")
        cmdline = f"quiet splash plymouth.ignore-serial-consoles plymouth.splash={THEME}"
        log = open(self.out / f"plymouthd-{self.w}x{self.h}.log", "w")
        preload = f"LD_PRELOAD='{self.preload}' " if self.preload else ""
        self.procs.append(subprocess.Popen(
            ["script", "-qfc", f"{preload}plymouthd --no-daemon --debug --tty=$(tty) --mode=boot "
             f"--kernel-command-line='{cmdline}'", "/dev/null"],
            env=self.env, stdout=log, stderr=log, stdin=subprocess.DEVNULL))
        for _ in range(400):
            if subprocess.run(["plymouth", "--ping"], env=self.env).returncode == 0:
                break
            time.sleep(0.05)
        else:
            sys.exit(f"boot_wing: plymouthd did not answer within 20 s (log: {log.name})")
        subprocess.run(["plymouth", "show-splash"], env=self.env, check=True)
        # The bird's rise (simurvan.script DARK + RISE) is over.
        time.sleep(3.6)
        return self

    def __exit__(self, *exc):
        subprocess.run(["plymouth", "quit"], env=self.env)
        for a in self.asks:
            a.kill()
        for p in reversed(self.procs):
            p.terminate()
            try:
                p.wait(5)
            except subprocess.TimeoutExpired:
                p.kill()
        gone()
        shutil.rmtree(Path("/run/plymouth/themes") / THEME, ignore_errors=True)

    def ask(self, prompt=PROMPT):
        a = subprocess.Popen(["plymouth", "ask-for-password", f"--prompt={prompt}"], env=self.env,
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.asks.append(a)
        time.sleep(0.4)
        # Plymouth's window covers the screen; with no window manager the
        # keyboard goes where the pointer is, and to the window given the
        # focus: the one that is shown.
        subprocess.run(["xdotool", "mousemove", str(self.w // 2), str(self.h // 2)], env=self.env)
        win = subprocess.run(["xdotool", "search", "--onlyvisible", "--name", "."], env=self.env,
                             capture_output=True, text=True).stdout.split()
        if win:
            subprocess.run(["xdotool", "windowfocus", win[0]], env=self.env)
        time.sleep(0.2)
        return a

    def key(self, name):
        subprocess.run(["xdotool", "key", "--delay", "0", name], env=self.env, check=True)

    def type(self, n):
        for _ in range(n):
            self.key("a")
            time.sleep(0.012)

    def shot(self, name):
        time.sleep(0.15)
        path = self.out / f"{name}-{self.w}x{self.h}.png"
        grab = ["import"] if shutil.which("import") else ["magick", "import"]
        subprocess.run(grab + ["-window", "root", str(path)], env=self.env, check=True)
        img = Image.open(path).convert("RGB")
        if img.size != (self.w, self.h):
            sys.exit(f"boot_wing: the screen read back is {img.size}, not {self.w}x{self.h}")
        return img


def expected(width, height):
    """Where the login screen puts the field at this size."""
    lay = art.greeter_layout(width, height)
    places = art.wing_places(lay)
    ladder = [art.greeter_layout(h * 4, h)["w"] for h in art.SCREEN_HEIGHTS]
    pick = next((i for i, w in enumerate(ladder) if w >= lay["w"]), len(ladder) - 1)
    sheet, geo = art.wing_sheet(art.SCREEN_HEIGHTS[pick])
    lh = sheet.height // 26
    exact = geo["w"] == lay["w"]
    f = lay["w"] / geo["w"]
    sw, dh, base = sheet.width, lh, geo["base"]
    layers = [sheet.crop((0, i * lh, sheet.width, (i + 1) * lh)) for i in range(26)]
    if not exact:
        sw, dh, base = art.js_round(sheet.width * f), art.js_round(lh * f), art.js_round(base * f)
        layers = [la.resize((sw, dh), Image.BILINEAR) for la in layers]
    x0 = int(width / 2 - sw / 2)
    y0 = lay["featherY"] + lay["fh"] - base
    masks = []
    for la in layers[:13]:
        a = la.getchannel("A")
        core = [(x0 + x, y0 + y) for y in range(a.height) for x in range(a.width) if a.getpixel((x, y)) >= 250]
        any_ = [(x0 + x, y0 + y) for y in range(a.height) for x in range(a.width) if a.getpixel((x, y)) > 0]
        masks.append((core, any_))
    w = lay["w"]
    open_ = int(min(w * 1.1, w * 0.36 + 13 * w * 0.03))
    return {"lay": lay, "places": places, "masks": masks, "exact": exact, "box": (x0, y0, x0 + sw, y0 + dh),
            "line_y": lay["lineY"], "line_open": open_, "line_rest": int(w * 0.36),
            "thick": max(1, int(height / 900))}


def mean(img, pts):
    px = img.load()
    n = len(pts) or 1
    return tuple(sum(px[p][k] for p in pts) / n for k in range(3))


def lit_set(img, exp):
    """Which feathers are lit: a lit feather's core is saffron or gilt, one at
    rest is 0.16 of saffron over the night (red under 70)."""
    out = []
    for core, _ in exp["masks"]:
        r, g, b = mean(img, core)
        out.append(r > 150 and r - b > 60)
    return out


def ember_set(img, exp):
    out = []
    for core, _ in exp["masks"]:
        r, g, b = mean(img, core)
        out.append(r > 150 and r - g > 55)
    return out


def line_extent(img, exp):
    """The line's first and last lit column on its row (lit: red over the
    night's by 40, the ends fade out)."""
    px = img.load()
    y = exp["line_y"]
    xs = [x for x in range(img.width) if px[x, y][0] - NIGHT[0] > 40]
    return (xs[0], xs[-1]) if xs else None


def pattern(turn):
    return [(i * 5 + turn) % 13 < 7 for i in range(13)]


def band(img, exp):
    """The field: from the wing's top to under the line, the screen's width."""
    return img.crop((0, exp["box"][1], img.width, exp["line_y"] + exp["thick"] + 3))


def run(width, height, out):
    tag = f"{width}x{height}"
    exp = expected(width, height)
    lay = exp["lay"]
    x0, y0, x1, y1 = exp["box"]
    # The geometry is the login screen's, centred and whole on the screen.
    bird_bottom = int(height / 2 - int(719 * min(height * 0.34 / 719, width * 0.5 / 747)) / 2 - height * 0.03) \
        + int(719 * min(height * 0.34 / 719, width * 0.5 / 747))
    pts = [p for _, a in exp["masks"] for p in a]
    left, right = min(p[0] for p in pts), max(p[0] for p in pts)
    top, bottom = min(p[1] for p in pts), max(p[1] for p in pts)
    check(f"{tag}: the wing is whole on the screen", 0 <= left and right < width and 0 <= top and bottom < height)
    check(f"{tag}: the wing is under the bird and over the line", top > bird_bottom and bottom < exp["line_y"],
          f"top {top} bird {bird_bottom} bottom {bottom} line {exp['line_y']}")
    check(f"{tag}: the wing is centred (its ends within a pixel of the middle)",
          abs((left + right + 1) - width) <= 2, f"{left}..{right} of {width}")
    with Plymouth(width, height, out) as ply:
        ply.ask()
        idle = ply.shot("1-idle")
        check(f"{tag}: nothing typed: no feather lit", lit_set(idle, exp) == [False] * 13, str(lit_set(idle, exp)))
        rest = [mean(idle, core) for core, _ in exp["masks"]]
        want = tuple(NIGHT[k] + 0.16 * (art.SAFFRON[k] - NIGHT[k]) for k in range(3))
        check(f"{tag}: nothing typed: all 13 feathers there at rest, each at its place",
              all(abs(r[0] - want[0]) <= 14 and r[0] - r[2] >= 4 for r in rest), str([tuple(round(v) for v in r) for r in rest]))
        ext = line_extent(idle, exp)
        check(f"{tag}: nothing typed: the line at rest, centred",
              ext is not None and abs((ext[1] - ext[0] + 1) - exp["line_rest"]) <= exp["line_rest"] * 0.2 + 2
              and abs(ext[0] + ext[1] + 1 - width) <= 2, f"{ext} rest {exp['line_rest']}")
        shots = {}
        typed = 0
        turns = []
        for n in LENGTHS:
            ply.type(n - typed)
            typed = n
            img = ply.shot(f"2-typed-{n:03d}")
            shots[n] = band(img, exp)
            lit = lit_set(img, exp)
            check(f"{tag}: {n} typed: 7 of 13 feathers lit", sum(lit) == 7, str(lit))
            t = next((t for t in range(13) if pattern(t) == lit), None)
            check(f"{tag}: {n} typed: lit in the wing's pattern", t is not None, str(lit))
            turns.append((n, t))
            e = line_extent(img, exp)
            check(f"{tag}: {n} typed: the line open, one length, centred",
                  e is not None and abs((e[1] - e[0] + 1) - exp["line_open"]) <= exp["line_open"] * 0.2 + 2
                  and abs(e[0] + e[1] + 1 - width) <= 2, f"{e} open {exp['line_open']}")
            if n == 8:
                # Every pixel a key changed is in a lit feather's place, as
                # the login screen draws it: the wing is where it should be,
                # to the pixel.
                d = ImageChops.difference(img, idle).convert("L").point(lambda v: 255 if v > 6 else 0)
                allowed = {p for i, (_, a) in enumerate(exp["masks"]) if lit[i] for p in a}
                dp = d.load()
                y_top, y_bot = exp["box"][1], exp["line_y"] - 1
                stray = [(x, y) for y in range(max(0, y_top - 2), y_bot) for x in range(width)
                         if dp[x, y] and (x, y) not in allowed]
                check(f"{tag}: the lit feathers are drawn exactly at their places", not stray, str(stray[:8]))
                again = band(ply.shot("2-typed-008-again"), exp)
                check(f"{tag}: nothing in the field moves between keys",
                      ImageChops.difference(again, shots[8]).getbbox() is None)
        # The turn moves on by 3 at every key, wherever it started.
        t0 = (turns[0][1] - 3) % 13 if turns[0][1] is not None else None
        check(f"{tag}: the pattern turns by 3 at each key",
              t0 is not None and all(t == (t0 + 3 * n) % 13 for n, t in turns), str(turns))
        # The same picture 13 keys apart, at any length.
        for a, b in ((1, 14), (14, 27), (1, 40), (1, 66), (1, 79), (1, 92), (27, 53), (40, 66), (40, 92)):
            if a in shots and b in shots:
                check(f"{tag}: {a} and {b} typed are the same picture",
                      ImageChops.difference(shots[a], shots[b]).getbbox() is None)
        # One turn, every length: the line and every feather are the same
        # pixels; the picture is the pattern's alone.
        line_rows = [s.crop((0, s.height - exp["thick"] - 4, s.width, s.height)) for s in shots.values()]
        check(f"{tag}: the line is the same pixels at every length 1..100",
              all(ImageChops.difference(line_rows[0], r).getbbox() is None for r in line_rows))
        # A wrong passphrase.
        lit_at_return = lit_set(img, exp)
        ply.key("Return")
        time.sleep(0.3)
        ply.ask()
        wrong = ply.shot("3-wrong")
        check(f"{tag}: wrong: the feathers it lit are ember", ember_set(wrong, exp) == lit_at_return,
              f"{ember_set(wrong, exp)} vs {lit_at_return}")
        check(f"{tag}: wrong: no feather lit in saffron",
              not any(m[0] > 150 and m[0] - m[1] <= 55 for m in (mean(wrong, c) for c, _ in exp["masks"])))
        px = wrong.load()
        e = line_extent(wrong, exp)
        mid = px[width // 2, exp["line_y"]]
        check(f"{tag}: wrong: the line ember, at rest", e is not None and mid[0] - mid[1] > 45
              and abs((e[1] - e[0] + 1) - exp["line_rest"]) <= exp["line_rest"] * 0.2 + 2, f"{mid} {e}")
        ply.type(1)
        after = ply.shot("4-after-wrong")
        check(f"{tag}: the next key: no ember, 7 lit", not any(ember_set(after, exp)) and sum(lit_set(after, exp)) == 7)
        ply.key("Return")
        time.sleep(0.3)
        ply.ask("Please enter passphrase for disk home (crypthome):")
        other = ply.shot("5-other-disk")
        check(f"{tag}: another disk asked after an answer: no ember", not any(ember_set(other, exp)))


def main():
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    for size in sys.argv[2:]:
        w, h = (int(v) for v in size.split("x"))
        run(w, h, out)
    print(f"{passes} passed, {len(failures)} failed")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
