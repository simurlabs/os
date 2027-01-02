#!/usr/bin/env python3
"""A theme's pictures, made and checked sharp (ADR 0422).

A wallpaper goes wrong in four ways: it was made larger by plain
resizing (soft, smeared), it was saved with too little quality or with
its colour at half resolution (blocks, fringes on coloured edges), its
smooth skies were cut to 8 bits with nothing to hide the steps (bands),
or a screenshot was taken at a fractional scale (every letter resampled).
This tool closes each of them.

  tools/pictures.py check [FILE...]
      Every picture holds the rules all pictures hold: a JPEG of 8 bits
      and three colour channels, 16:9, at least 3840 x 2160 and at most
      6144 wide, at most 4 MiB, named <n>-<name>.jpg. Without FILE: every
      entry of every themes/*/wallpapers/, each also held to the bar
      below unless it is one of the pictures from before it, byte for
      byte (BEFORE_BAR).
  tools/pictures.py check --new FILE...
  tools/pictures.py check --changed BASE
      Also the bar for a picture that is new or changed: quality 92 or
      more and its colour at full resolution (4:4:4).
      --changed BASE holds every wallpaper changed since BASE to it.
  tools/pictures.py make SOURCE OUT.jpg [--size WxH] [--gravity G]
                         [--grain L] [--detail P] [--upscaler PROGRAM]
                         [--model NAME]
      Makes a wallpaper from SOURCE: larger only through an upscaler
      (Real-ESRGAN's `realesrgan-ncnn-vulkan` at 4x, found on PATH or
      named; --model realesrgan-x4plus-anime for flat illustration),
      never by plain resizing, and never more than 4 times; --detail P
      keeps the upscaler's own texture to P percent (100, all of it, by
      default; lower looks less "painted"); scaled in linear light with Lanczos at 16
      bits; a fine grain of L levels (default 0.6) laid over before the
      cut to 8 bits, so a smooth sky keeps no steps; saved at quality 94,
      4:4:4, progressive; then checked against the bar.
  tools/pictures.py shot OUT.png [--output NAME]
      A screenshot of one screen at its own pixels (grim), refused when
      the screen is at a fractional scale; the pointer is left out.

`check` needs only Python's standard library: it reads each JPEG's
headers. `make` needs ImageMagick 7 (`magick`), `shot` Hyprland and
grim.
"""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

MIN_W, MIN_H = 3840, 2160
MAX_LONG = 6144
NEW_QUALITY = 92
# The repository's one size for a wallpaper (tests/repo_hygiene_test.sh
# lets themes/*/wallpapers/*.jpg past its 1 MiB because this holds them).
MAX_BYTES = 4 * 1024 * 1024
MAKE_QUALITY = 94
# The built-in wallpapers from before the bar (ADR 0422), each tied to the
# SHA-256 of the file it was: held to the rules, not yet to the bar. A
# file at one of these paths with other bytes is a new picture and is
# held to the bar. Each leaves this list when it is made again from its
# source with `make`; none is ever added.
BEFORE_BAR = {
    "themes/calm/wallpapers/1-calm.jpg": "0fdac3ed10112c1a13f0a30286d17a0dafeab5899007747feee2505a79e28bb2",
    "themes/dawn/wallpapers/1-dawn.jpg": "0cc0fae179be373e882c10a96d8b3ee3f9265a76834bbb029f9898978f5e1bb8",
    "themes/lagoon/wallpapers/1-lagoon.jpg": "ab42edb91886ad00318eacc84388a1c70ca13b1928baa2ed65af3e405ff33055",
    "themes/soar/wallpapers/1-soar.jpg": "7bf3f21d86c7d93f1dc489eff45541e7cc5c2c763930966175dfbfd370d0f039",
    "themes/sunrise/wallpapers/1-sunrise.jpg": "9117f6446878f896a68c11f2c117336e73bb19a3582e74597b41fe67380e9724",
    "themes/sunset/wallpapers/1-sunset.jpg": "8256614d08f9dbbf65e145f3dd69581fda3efa57f554720c92ac2a622a34693a",
    "themes/valley/wallpapers/1-valley.jpg": "98fdcdd081dd06eec4ce69427a07ee44140a4a6bdf7a4795990c7516de767f24",
}


def before_bar(path):
    """Whether `path` is one of the pictures from before the bar, unchanged."""
    want = BEFORE_BAR.get(os.path.relpath(os.path.abspath(path), ROOT))
    if want is None:
        return False
    try:
        with open(path, "rb") as f:
            return hashlib.sha256(f.read()).hexdigest() == want
    except OSError:
        return False


NAME = re.compile(r"[0-9]+-[a-z0-9]+(?:-[a-z0-9]+)*\.jpg")

# The IJG's luminance table at quality 50 (JPEG Annex K, zig-zag order as
# stored in a DQT segment).
STD_LUMA = (
    16, 11, 12, 14, 12, 10, 16, 14, 13, 14, 18, 17, 16, 19, 24, 40,
    26, 24, 22, 22, 24, 49, 35, 37, 29, 40, 58, 51, 61, 60, 57, 51,
    56, 55, 64, 72, 92, 78, 64, 68, 87, 69, 55, 56, 80, 109, 81, 87,
    95, 98, 103, 104, 103, 62, 77, 113, 121, 112, 100, 120, 92, 101, 103, 99,
)


class PictureError(Exception):
    """A picture that cannot be read as a JPEG."""


def ijg_table(quality):
    """The luminance table libjpeg writes at `quality` (1-100)."""
    scale = 5000 // quality if quality < 50 else 200 - quality * 2
    return tuple(min(255, max(1, (v * scale + 50) // 100)) for v in STD_LUMA)


def estimate_quality(table):
    """The libjpeg quality whose luminance table is nearest `table`."""
    best, best_q = None, 0
    for q in range(1, 101):
        d = sum(abs(a - b) for a, b in zip(ijg_table(q), table))
        if best is None or d < best:
            best, best_q = d, q
    return best_q


def read_jpeg(data):
    """What a JPEG's headers say, read up to its first scan.

    Returns a dict: width, height, precision, components (a list of
    (h, v) sampling factors), progressive, quality (estimated from the
    luminance table, None without one), adobe_transform (None when there
    is no Adobe segment).
    """
    if data[:2] != b"\xff\xd8":
        raise PictureError("not a JPEG (no start-of-image marker)")
    info = {"quality": None, "adobe_transform": None}
    tables = {}
    i = 2
    while i + 4 <= len(data):
        if data[i] != 0xFF:
            raise PictureError(f"a marker was expected at byte {i}")
        marker = data[i + 1]
        if marker == 0xFF:
            i += 1
            continue
        if marker in (0xD8, 0x01) or 0xD0 <= marker <= 0xD7:
            i += 2
            continue
        length = int.from_bytes(data[i + 2:i + 4], "big")
        seg = data[i + 4:i + 2 + length]
        if len(seg) != length - 2:
            raise PictureError("a segment runs past the end of the file")
        if marker == 0xDB:
            j = 0
            while j < len(seg):
                pq, tq = seg[j] >> 4, seg[j] & 15
                size = 128 if pq else 64
                raw = seg[j + 1:j + 1 + size]
                if len(raw) != size:
                    raise PictureError("a quantization table is cut short")
                if pq:
                    vals = tuple(int.from_bytes(raw[k:k + 2], "big") for k in range(0, 128, 2))
                else:
                    vals = tuple(raw)
                tables[tq] = vals
                j += 1 + size
        elif marker == 0xEE and seg[:5] == b"Adobe" and len(seg) >= 12:
            info["adobe_transform"] = seg[11]
        elif 0xC0 <= marker <= 0xCF and marker not in (0xC4, 0xC8, 0xCC):
            if len(seg) < 6 or len(seg) < 6 + 3 * seg[5] or seg[5] == 0:
                raise PictureError("its frame header is cut short")
            info["precision"] = seg[0]
            info["height"] = int.from_bytes(seg[1:3], "big")
            info["width"] = int.from_bytes(seg[3:5], "big")
            n = seg[5]
            info["components"] = [(seg[6 + 3 * k + 1] >> 4, seg[6 + 3 * k + 1] & 15) for k in range(n)]
            info["progressive"] = marker in (0xC2, 0xC6, 0xCA, 0xCE)
            info["luma_table"] = seg[6 + 2]
        elif marker == 0xDA:
            break
        i += 2 + length
    if "width" not in info:
        raise PictureError("no frame header before the first scan")
    table = tables.get(info.get("luma_table", 0))
    if table is not None:
        info["quality"] = estimate_quality(table)
    return info


def faults(path, new=False):
    """Every rule `path` breaks, in words; an empty list when it holds."""
    name = os.path.basename(path)
    try:
        with open(path, "rb") as f:
            data = f.read()
        info = read_jpeg(data)
    except (OSError, PictureError) as e:
        return [f"cannot be read: {e}"]
    out = []
    if not NAME.fullmatch(name):
        out.append("its name is not <n>-<name>.jpg in lower case (like 1-dawn.jpg)")
    w, h = info["width"], info["height"]
    if info["precision"] != 8:
        out.append(f"{info['precision']} bits a sample, not 8")
    if len(info["components"]) != 3 or info["adobe_transform"] == 0:
        out.append("not three colour channels in YCbCr (grey, RGB or CMYK)")
    if w * 9 != h * 16:
        out.append(f"{w} x {h} is not 16:9")
    if w < MIN_W or h < MIN_H:
        out.append(f"{w} x {h} is smaller than {MIN_W} x {MIN_H}")
    if max(w, h) > MAX_LONG:
        out.append(f"{w} x {h} is wider than {MAX_LONG}")
    if len(data) > MAX_BYTES:
        out.append(f"{len(data) / 1048576:.1f} MiB, a picture is at most {MAX_BYTES // 1048576} MiB")
    if new:
        q = info["quality"]
        if q is None or q < NEW_QUALITY:
            out.append(f"saved at quality {q}, a new picture wants {NEW_QUALITY} or more")
        if len(info["components"]) == 3 and any(c != info["components"][0] for c in info["components"]):
            out.append("its colour is at half resolution (4:2:0 or 4:2:2), a new picture wants 4:4:4")
    return out


def wallpapers():
    base = os.path.join(ROOT, "themes")
    found = []
    if os.path.isdir(base):
        for theme in sorted(os.listdir(base)):
            d = os.path.join(base, theme, "wallpapers")
            if os.path.isdir(d):
                # Every entry, hidden ones and folders too: each is held to
                # the rules (a folder or a hidden file fails its name), so
                # nothing in a wallpapers folder escapes the size rule.
                found += [os.path.join(d, n) for n in sorted(os.listdir(d))]
    return found


def changed_since(base):
    """The wallpapers added or changed since `base` (deleted ones are gone)."""
    out = subprocess.run(
        ["git", "-C", ROOT, "diff", "--name-only", "-z", "--diff-filter=AMR", f"{base}...HEAD", "--", "themes/"],
        capture_output=True, text=True, check=False)
    if out.returncode != 0:
        raise SystemExit(f"pictures: cannot diff against {base}: {out.stderr.strip()}")
    # -z: every name as it is, NUL between them, so a name git would quote
    # (a tab, a quote) or one with a space is checked, and fails its name.
    return [os.path.join(ROOT, p) for p in out.stdout.split("\0")
            if re.fullmatch(r"themes/[^/]+/wallpapers/[^/]+", p)]


def cmd_check(args):
    new = False
    files = []
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--new":
            new = True
        elif a == "--changed":
            if i + 1 >= len(args):
                raise SystemExit("pictures: --changed wants a base, like origin/main")
            new = True
            files += changed_since(args[i + 1])
            i += 1
        else:
            files.append(a)
        i += 1
    builtin = not files and not any(a == "--changed" for a in args)
    if builtin:
        files = wallpapers()
    bad = 0
    for path in files:
        problems = faults(path, new=new or (builtin and not before_bar(path)))
        rel = os.path.relpath(path, ROOT) if os.path.isabs(path) else path
        if problems:
            bad += 1
            for p in problems:
                print(f"FAIL {rel}: {p}")
        else:
            print(f"ok   {rel}")
    if bad:
        print(f"pictures: {bad} of {len(files)} break a rule (docs/THEMES.md, Pictures)")
        return 1
    return 0


def run(cmd):
    r = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if r.returncode != 0:
        raise SystemExit(f"pictures: {cmd[0]} failed: {(r.stderr or r.stdout).strip()}")
    return r.stdout


def parse_size(s):
    m = re.fullmatch(r"([1-9][0-9]*)x([1-9][0-9]*)", s)
    if not m:
        raise SystemExit(f"pictures: --size wants WxH, not {s!r}")
    w, h = int(m.group(1)), int(m.group(2))
    if w * 9 != h * 16 or w < MIN_W or max(w, h) > MAX_LONG:
        raise SystemExit(f"pictures: --size must be 16:9, from {MIN_W}x{MIN_H} to {MAX_LONG} wide")
    return w, h


def cmd_make(args):
    opts = {"--size": f"{MIN_W}x{MIN_H}", "--gravity": "center", "--grain": "0.6",
            "--detail": "100", "--upscaler": "", "--model": "realesrgan-x4plus"}
    pos = []
    i = 0
    while i < len(args):
        if args[i] in opts:
            if i + 1 >= len(args):
                raise SystemExit(f"pictures: {args[i]} wants a value")
            opts[args[i]] = args[i + 1]
            i += 2
        else:
            pos.append(args[i])
            i += 1
    if len(pos) != 2:
        raise SystemExit("usage: tools/pictures.py make SOURCE OUT.jpg [--size WxH] [--gravity G] "
                         "[--grain L] [--detail P] [--upscaler PROGRAM] [--model NAME]")
    src, out = pos
    if not NAME.fullmatch(os.path.basename(out)):
        raise SystemExit("pictures: OUT must be named <n>-<name>.jpg, like 2-dusk.jpg")
    w, h = parse_size(opts["--size"])
    gravity = opts["--gravity"].lower()
    if gravity not in ("center", "north", "south", "east", "west",
                       "northeast", "northwest", "southeast", "southwest"):
        raise SystemExit("pictures: --gravity is center, north, south, east, west or a corner")
    try:
        grain = float(opts["--grain"])
        detail = int(opts["--detail"])
    except ValueError:
        raise SystemExit("pictures: --grain wants a number of levels, --detail a whole percent") from None
    if not 0 <= grain <= 4:
        raise SystemExit("pictures: --grain is 0 (none) to 4 levels")
    if not 0 <= detail <= 100:
        raise SystemExit("pictures: --detail is 0 to 100")
    magick = shutil.which("magick")
    if not magick:
        raise SystemExit("pictures: make needs ImageMagick 7 (magick)")
    if not os.path.isfile(src):
        raise SystemExit(f"pictures: no such file: {src}")

    icc = run([magick, "identify", "-format", "%[profile:icc]\n", src]).splitlines()
    icc = icc[0].strip() if icc else ""
    if icc and "srgb" not in icc.lower().replace(" ", ""):
        raise SystemExit(f"pictures: {src} carries the colour profile {icc!r}; convert it to sRGB first "
                         "(it would look different once its profile is dropped)")

    with tempfile.TemporaryDirectory(prefix="pictures-") as tmp:
        base = os.path.join(tmp, "source.png")
        run([magick, src, "-auto-orient", "-colorspace", "sRGB", "-depth", "16", base])
        # Measured as it will be drawn: after its orientation is applied,
        # so a portrait photo stored sideways is seen as portrait.
        sw, sh = (int(v) for v in run([magick, "identify", "-format", "%w %h", base]).split())
        need = max(w / sw, h / sh)
        if need > 1:
            up = opts["--upscaler"] or shutil.which("realesrgan-ncnn-vulkan") or ""
            if not up:
                raise SystemExit(
                    f"pictures: {src} is {sw} x {sh}, {need:.2f} times too small for {w} x {h}. "
                    "It is never made larger by plain resizing (that is what makes a picture soft): "
                    "install realesrgan-ncnn-vulkan, or name an upscaler with --upscaler, "
                    "or start from a larger source")
            if need > 4:
                raise SystemExit(f"pictures: {src} is {sw} x {sh}, more than 4 times too small for "
                                 f"{w} x {h}; start from a larger source")
            big = os.path.join(tmp, "upscaled.png")
            run([up, "-i", base, "-o", big, "-s", "4", "-n", opts["--model"]])
            if not os.path.isfile(big):
                raise SystemExit(f"pictures: {up} wrote no picture")
            if detail < 100:
                # Part plain, part upscaled, both at the upscaled size: the
                # upscaler's invented texture kept to `detail` percent.
                soft = os.path.join(tmp, "soft.png")
                bw, bh = (int(v) for v in run([magick, "identify", "-format", "%w %h", big]).split())
                run([magick, base, "-colorspace", "RGB", "-filter", "Lanczos", "-resize", f"{bw}x{bh}!",
                     "-colorspace", "sRGB", "-depth", "16", soft])
                mixed = os.path.join(tmp, "mixed.png")
                run([magick, soft, big, "-compose", "blend", "-define", f"compose:args={detail}",
                     "-composite", "-depth", "16", mixed])
                big = mixed
            base = big
        final = [magick, base, "-depth", "16",
                 # Scaled in linear light, so a thin bright line does not
                 # go dark and edges keep their weight.
                 "-colorspace", "RGB", "-filter", "Lanczos", "-resize", f"{w}x{h}^",
                 "-gravity", gravity, "-extent", f"{w}x{h}", "+repage", "-colorspace", "sRGB"]
        if grain > 0:
            # ImageMagick's Gaussian noise: attenuate 1 is 19.87 levels
            # (of 255) of deviation, the same at every brightness, mean
            # kept. Fixed seed: the same source makes the same picture.
            final += ["-seed", "1", "-attenuate", f"{grain / 19.87:.5f}", "+noise", "Gaussian"]
        final += ["-depth", "8", "-strip", "-sampling-factor", "1x1,1x1,1x1",
                  "-interlace", "Plane", "-quality", str(MAKE_QUALITY), f"jpeg:{out}.tmp"]
        run(final)
        os.replace(f"{out}.tmp", out)
    problems = faults(out, new=True)
    for p in problems:
        print(f"FAIL {out}: {p}")
    if problems:
        return 1
    print(f"ok   {out}: {w} x {h}, quality {MAKE_QUALITY}, 4:4:4"
          + (f", grain {grain:g}" if grain else "") + (", upscaled" if need > 1 else ""))
    return 0


def cmd_shot(args):
    output = None
    pos = []
    i = 0
    while i < len(args):
        if args[i] == "--output" and i + 1 < len(args):
            output = args[i + 1]
            i += 2
        else:
            pos.append(args[i])
            i += 1
    if len(pos) != 1 or not pos[0].endswith(".png"):
        raise SystemExit("usage: tools/pictures.py shot OUT.png [--output NAME]")
    for tool in ("hyprctl", "grim"):
        if not shutil.which(tool):
            raise SystemExit(f"pictures: shot needs {tool}")
    try:
        monitors = json.loads(run(["hyprctl", "-j", "monitors"]))
    except ValueError:
        raise SystemExit("pictures: hyprctl gave no list of screens") from None
    if output:
        mon = next((m for m in monitors if m.get("name") == output), None)
        if mon is None:
            raise SystemExit(f"pictures: no screen named {output} (" +
                             ", ".join(m.get("name", "?") for m in monitors) + ")")
    else:
        mon = next((m for m in monitors if m.get("focused")), monitors[0] if monitors else None)
        if mon is None:
            raise SystemExit("pictures: no screen")
    scale = float(mon.get("scale", 1))
    if abs(scale - round(scale)) > 0.001:
        raise SystemExit(
            f"pictures: {mon['name']} is at scale {scale:g}; at a fractional scale every letter is "
            "resampled and the shot is soft. Set it to 1, 2 or 3 for the shot (hyprctl keyword monitor).")
    run(["grim", "-o", mon["name"], "-t", "png", "-l", "6", pos[0]])
    print(f"ok   {pos[0]}: {mon['name']} at {mon.get('width')} x {mon.get('height')}, scale {scale:g}")
    return 0


def main(argv):
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__.strip())
        return 0 if argv else 2
    cmd, rest = argv[0], argv[1:]
    if cmd == "check":
        return cmd_check(rest)
    if cmd == "make":
        return cmd_make(rest)
    if cmd == "shot":
        return cmd_shot(rest)
    print(f"pictures: unknown command {cmd!r} (check, make, shot)", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
