#!/usr/bin/env python3
"""The boot screen's passphrase field (ADR 0179) as Plymouth itself draws it.

    tests/boot_dots.py OUT_DIR WIDTHxHEIGHT...

For each size: an X server of that size (Xvfb), plymouthd with its X11
renderer and the theme in system/usr/share/simurvan/boot/plymouth (the real
simurvan.script, the real images), the passphrase asked as systemd asks it
(`plymouth ask-for-password`), keys typed into Plymouth's window
(xdotool), the screen read back (ImageMagick's import). Needs root (plymouthd),
Xvfb, xdotool, ImageMagick, util-linux's script and Pillow. The pictures are
left in OUT_DIR.

What it holds, at every size:
  - the field stands where the login screen's stands, to the pixel
    (packaging/art/make-boot-art.py: boot_field, from
    shell/greeter/Zafaran.js layout and dots): well clear of the bird (more
    than a third of its height), centred, whole on the screen;
  - nothing typed: no dot, the line drawn, still;
  - n typed: n dots (as many as the line holds, no more), each the dot of
    dots.png at its place, a centred row; every pixel a key changed above
    the line is inside a dot's place (under it the ask's words go with the
    first key, ADR 0328);
  - once a passphrase is asked nothing moves: two pictures 0.5 s apart are
    the same, the bird whole and its halo steady, no light across it at a
    key (the bird's pixels are the same before and after keys);
  - a wrong passphrase (the same prompt asked again after an answer): no
    dot, the line ember; the next key: saffron again; another prompt after
    an answer: no ember.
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
# BOOT_DOTS_THEME=DIR.
PLY = Path(os.environ.get("BOOT_DOTS_THEME") or ROOT / "system/usr/share/simurvan/boot/plymouth")
_spec = importlib.util.spec_from_file_location("make_boot_art", ROOT / "packaging/art/make-boot-art.py")
art = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(art)

NIGHT = (0x1A, 0x1D, 0x24)
LENGTHS = (1, 2, 5, 6, 8, 13, 24, 40)
# As systemd-cryptsetup asks for Simurvan's root (the volume simurvan).
PROMPT = "Please enter passphrase for disk QEMU HARDDISK (simurvan):"
THEME = "simurvan-dots-test"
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


def xvfb_args(width, height):
    """Xvfb's arguments for one screen of exactly width x height.

    From 26.1, Xvfb gives its RandR output a CRTC of its own size, 1280x1024
    whatever -screen says (its -help says the screen's size): xdotool, GTK
    and so plymouthd's X11 renderer see a 1280x1024 monitor on a smaller or
    larger screen. `-crtcs 1@WxH` makes the one monitor the screen. An
    older Xvfb has no -crtcs (it refuses an unknown option) and its one
    output is the screen already."""
    args = ["Xvfb", DISPLAY, "-screen", "0", f"{width}x{height}x24", "-nolisten", "tcp"]
    help_text = subprocess.run(["Xvfb", "-help"], capture_output=True, text=True)
    if "-crtcs" in help_text.stdout + help_text.stderr:
        args += ["-crtcs", f"1@{width}x{height}"]
    return args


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
            "[Plymouth Theme]\nName=dots test\nModuleName=script\n\n[script]\n"
            f"ImageDir={PLY}\nScriptFile={PLY}/simurvan.script\n")
        # Nothing left from an earlier run on this display or in Plymouth.
        gone()
        self.procs.append(subprocess.Popen(
            xvfb_args(self.w, self.h), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
        seen = ""
        for _ in range(200):
            geo = subprocess.run(["xdotool", "getdisplaygeometry"], env=self.env, capture_output=True, text=True)
            seen = (geo.stdout or geo.stderr).strip()
            if geo.stdout.split() == [str(self.w), str(self.h)]:
                break
            time.sleep(0.05)
        else:
            sys.exit(f"boot_dots: no X server of {self.w}x{self.h} on {DISPLAY} (xdotool saw: {seen or 'nothing'})")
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
            sys.exit(f"boot_dots: plymouthd did not answer within 20 s (log: {log.name})")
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
            sys.exit(f"boot_dots: the screen read back is {img.size}, not {self.w}x{self.h}")
        return img


def expected(width, height):
    """Where the login screen puts the field at this size, as the script
    lays it out (boot_field), and the bird's place."""
    f = art.boot_field(width, height)
    bh = int(max(1, min(height * art.BIRD_SHARE, width * 0.5 * 719 / 747)))
    bird_y = int(height / 2 - bh / 2 - height * 0.03)
    f["bird"] = (bird_y, bird_y + bh)
    return f


def ask_box(width, height):
    """Where "Disk passphrase" stands (ADR 0328): its image's place as the
    script gives it (ASK_W, ASK_DX, ASK_DY at the hint's size), from the
    script's own table and the image's size, as (left, top, right, bottom)."""
    import re
    import struct
    g = art.hint_geometry(width, height)
    ladder = [px for px, _ in art.hint_ladder()]
    # As the script picks: the size's own image, else the next larger one
    # brought down (the last one when none is larger).
    i = ladder.index(g["px"]) if g["px"] in ladder else next(
        (j for j, px in enumerate(ladder) if px >= g["px"]), len(ladder) - 1)
    f = 1 if ladder[i] == g["px"] else g["px"] / ladder[i]
    script = (PLY / "simurvan.script").read_text()
    w, dx, dy = re.search(rf"ASK_W\[{i}\] = ([0-9.]+); ASK_DX\[{i}\] = (\d+); ASK_DY\[{i}\] = (\d+);", script).groups()
    iw, ih = struct.unpack(">II", (PLY / f"ask-{ladder[i]}.png").read_bytes()[16:24])
    iw, ih = art.js_round(iw * f), art.js_round(ih * f)
    x = art.js_round(width / 2 - float(w) * f / 2) + art.js_round(int(dx) * f)
    y = art.boot_field(width, height)["lineY"] + g["drop"] + art.js_round(int(dy) * f)
    # A brought-down image may land a pixel either way: one pixel of room.
    return (x - 1, y - 1, x + iw + 1, y + ih + 1)


def lit(p):
    """A pixel of saffron light over the night."""
    return p[0] - NIGHT[0] > 60 and p[0] - p[2] > 40


def dot_boxes(img, f):
    """The lit runs on the dots' middle row: (first column, last column)."""
    px = img.load()
    y = f["dotTop"] + f["dot"] // 2
    runs, start = [], None
    for x in range(img.width):
        on = lit(px[x, y])
        if on and start is None:
            start = x
        if not on and start is not None:
            runs.append((start, x - 1))
            start = None
    if start is not None:
        runs.append((start, img.width - 1))
    return runs


def line_extent(img, f, ember=False):
    """The line's first and last lit column on its row, in saffron or (ember)
    in ember: told apart by how much more red than green each lights over
    the night (saffron 191:153, ember 191:102)."""
    px = img.load()
    y = f["lineY"]

    def ratio(p):
        return (p[0] - NIGHT[0]) / max(1, p[1] - NIGHT[1])

    xs = [x for x in range(img.width) if px[x, y][0] - NIGHT[0] > 40 and (ratio(px[x, y]) > 1.55) == ember]
    return (xs[0], xs[-1]) if xs else None


def band(img, f):
    """The field: from above the dots to under the line, the screen's width."""
    return img.crop((0, f["dotTop"] - 4, img.width, f["lineY"] + f["thick"] + 3))


def run(width, height, out):
    tag = f"{width}x{height}"
    f = expected(width, height)
    bird_top, bird_bottom = f["bird"]
    bird_h = bird_bottom - bird_top
    check(f"{tag}: the field stands clear of the bird (more than a third of its height)",
          f["dotTop"] - bird_bottom >= bird_h / 3, f"dots {f['dotTop']} bird {bird_top}..{bird_bottom}")
    check(f"{tag}: the field is whole on the screen", f["lineX"] >= 0 and f["lineX"] + f["lineW"] <= width
          and f["lineY"] + f["thick"] < height)
    sheet = Image.open(PLY / "dots.png").convert("RGBA")
    d = f["dot"]
    with Plymouth(width, height, out) as ply:
        ply.ask()
        idle = ply.shot("1-idle")
        check(f"{tag}: nothing typed: no dot", dot_boxes(idle, f) == [], str(dot_boxes(idle, f)))
        ext = line_extent(idle, f)
        check(f"{tag}: nothing typed: the line drawn, centred, its length the login screen's",
              ext is not None and abs(ext[0] + ext[1] + 1 - width) <= 2 and ext[1] - ext[0] + 1 >= f["lineW"] * 0.5
              and ext[1] - ext[0] + 1 <= f["lineW"], f"{ext} line {f['lineX']}+{f['lineW']}")
        bird_idle = idle.crop((0, max(0, bird_top - 40), width, bird_bottom + 20))
        time.sleep(0.5)
        check(f"{tag}: asked, nothing moves (the bird whole, its halo steady)",
              ImageChops.difference(ply.shot("1-idle-again"), idle).getbbox() is None)
        typed = 0
        for n in LENGTHS:
            ply.type(n - typed)
            typed = n
            img = ply.shot(f"2-typed-{n:03d}")
            runs = dot_boxes(img, f)
            want = f["dots"](n)
            check(f"{tag}: {n} typed: {min(n, f['dotsMax'])} dots", len(runs) == len(want), f"{runs} want {want}")
            check(f"{tag}: {n} typed: each dot at its place (a centred row)",
                  len(runs) == len(want) and all(abs(r[0] - x) <= 1 and abs(r[1] - (x + d - 1)) <= 1 for r, x in zip(runs, want)),
                  f"{runs} want {want} d {d}")
            if n == 6:
                # Every pixel a key changed is a dot's, drawn as dots.png
                # draws it: the dots are where they should be, to the pixel.
                # Under the line the ask's words go with the first key (ADR
                # 0328, tests/boot_caps.py and boot_passphrase.py).
                diff = ImageChops.difference(img, idle).convert("L").point(lambda v: 255 if v > 6 else 0)
                boxes = [(x, f["dotTop"], x + d, f["dotTop"] + d) for x in want]
                boxes.append(ask_box(width, height))
                dp = diff.load()
                stray = [(x, y) for y in range(height) for x in range(width)
                         if dp[x, y] and not any(b[0] <= x < b[2] and b[1] <= y < b[3] for b in boxes)]
                check(f"{tag}: a key changes nothing but the dots", not stray, str(stray[:8]))
                one = sheet.crop(((d - art.DOT_MIN) * art.DOT_MAX, 0, (d - art.DOT_MIN) * art.DOT_MAX + d, d)) if d <= art.DOT_MAX else None
                if one is not None:
                    # Its whole pixels are saffron, its edge between the
                    # night and saffron: the dot dots.png draws at this size.
                    got = img.crop((want[0], f["dotTop"], want[0] + d, f["dotTop"] + d)).load()
                    a = one.getchannel("A").load()
                    core = [got[x, y] for y in range(d) for x in range(d) if a[x, y] == 255]
                    edge = [got[x, y] for y in range(d) for x in range(d) if 0 < a[x, y] < 255]
                    check(f"{tag}: a dot is the one dots.png draws at its size",
                          core and all(max(abs(p[c] - art.SAFFRON[c]) for c in range(3)) <= 3 for p in core)
                          and all(NIGHT[0] - 2 <= p[0] <= art.SAFFRON[0] for p in edge), f"{len(core)} core, {len(edge)} edge")
                check(f"{tag}: no light crosses the bird at a key",
                      ImageChops.difference(img.crop((0, max(0, bird_top - 40), width, bird_bottom + 20)), bird_idle).getbbox() is None)
                time.sleep(0.5)
                check(f"{tag}: nothing in the field moves between keys",
                      ImageChops.difference(band(ply.shot("2-typed-006-again"), f), band(img, f)).getbbox() is None)
        e = line_extent(img, f)
        check(f"{tag}: the line is one length whatever is typed", e == ext, f"{e} vs {ext}")
        # A wrong passphrase.
        ply.key("Return")
        time.sleep(0.3)
        ply.ask()
        wrong = ply.shot("3-wrong")
        check(f"{tag}: wrong: no dot", dot_boxes(wrong, f) == [])
        check(f"{tag}: wrong: the line ember", line_extent(wrong, f, ember=True) is not None and line_extent(wrong, f) is None)
        ply.type(1)
        after = ply.shot("4-after-wrong")
        check(f"{tag}: the next key: one dot, the line saffron again",
              len(dot_boxes(after, f)) == 1 and line_extent(after, f) is not None)
        ply.key("Return")
        time.sleep(0.3)
        ply.ask("Please enter passphrase for disk home (crypthome):")
        other = ply.shot("5-other-disk")
        check(f"{tag}: another disk asked after an answer: no ember", line_extent(other, f) is not None)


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
