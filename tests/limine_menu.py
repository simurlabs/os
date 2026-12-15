#!/usr/bin/env python3
"""Limine's menu in Zafaran night (ADR 0176), checked from the committed
files alone: no PIL (CI's Shell job runs the runner's python3), no Limine.

    limine_menu.py ROOT night|veil|border|clear|contrast

night     the menu's backdrop is the boot screen's night (simurvan.script)
veil      term_background is the backdrop's colour, fully transparent: the
          wallpaper is shown as drawn and its night stays the backdrop
border    every pixel on the wallpaper's edge is the backdrop, exactly, so
          the picture centered on it has no edge at any screen size
clear     the Simurgh and its halo (every pixel that is not the backdrop)
          stay on the screen and clear of every line of text Limine draws,
          on the common screens, with the ISO's two entries and with up to
          seven on an installed system
contrast  every colour the menu sets text in is at least 4.5:1 against the
          night (WCAG AA), the selected entry's night on its bar too

The layout is Limine 12.11.1's (common/menu.c, common/lib/gterm.c, its
flanterm's fb.c): a 64 px margin once a wallpaper is set; the builtin 8x16
font with one column of spacing, doubled from 2560x1440 and quadrupled from
5120x2880; the branding on row 1 when it is not empty; the entries centered
vertically, never above row 4 plus the header (2 for the branding, 2 for
the editor's help line, which an unenrolled or an editor_enabled config
has); the entry's comment and the timeout on the last rows but one and two.
"""
import re
import struct
import sys
import zlib

ROOT = sys.argv[1]
LIMINE_RS = ROOT + "/crates/simurvan-system/src/limine.rs"
WALLPAPER = ROOT + "/system/usr/share/simurvan/boot/limine.png"
SCRIPT = ROOT + "/system/usr/share/simurvan/boot/plymouth/simurvan.script"

# Screens the menu is drawn on: the common laptop and desktop panels, a
# 16:10 VM (QEMU's EDID), 4K.
SCREENS = ((1280, 720), (1366, 768), (1280, 800), (1440, 900), (1600, 900),
           (1920, 1080), (1920, 1200), (2560, 1440), (2560, 1600), (3840, 2160))
# The ISO's two entries; an installed system's five of Simurvan's own
# (current, previous a and b, the fallback initramfs, a trial) and two
# other systems.
ENTRIES = (2, 3, 4, 5, 6, 7)
# Room kept between the art and a line of text, in pixels.
CLEAR = 8
MARGIN = 64


def look() -> dict:
    s = open(LIMINE_RS).read()
    block = s[s.index("pub const LOOK"):]
    block = block[:block.index("];")]
    return dict(re.findall(r'\(\s*"([a-z_]+)",\s*"([^"]*)",?\s*\)', block))


def rgb(h: str) -> tuple:
    h = h[-6:]
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def png(path: str):
    """(width, height, rows of (r, g, b)) of an 8-bit PNG: greyscale,
    RGB, palette or RGBA, not interlaced."""
    data = open(path, "rb").read()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", path
    i, idat, plte = 8, b"", None
    while i < len(data):
        n, kind = struct.unpack(">I4s", data[i:i + 8])
        body = data[i + 8:i + 8 + n]
        if kind == b"IHDR":
            w, h, depth, ctype, _, _, interlace = struct.unpack(">IIBBBBB", body)
        elif kind == b"PLTE":
            plte = [tuple(body[j:j + 3]) for j in range(0, len(body), 3)]
        elif kind == b"IDAT":
            idat += body
        i += 12 + n
    assert depth == 8 and interlace == 0, (depth, interlace)
    bpp = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[ctype]
    raw = zlib.decompress(idat)
    stride = w * bpp
    prev = bytearray(stride)
    out = []
    for y in range(h):
        f = raw[y * (stride + 1)]
        line = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for x in range(stride):
            a = line[x - bpp] if x >= bpp else 0
            b = prev[x]
            c = prev[x - bpp] if x >= bpp else 0
            if f == 1:
                line[x] = (line[x] + a) & 255
            elif f == 2:
                line[x] = (line[x] + b) & 255
            elif f == 3:
                line[x] = (line[x] + (a + b) // 2) & 255
            elif f == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[x] = (line[x] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        prev = line
        if ctype == 3:
            out.append([plte[v] for v in line])
        elif ctype in (0, 4):
            out.append([(line[x],) * 3 for x in range(0, stride, bpp)])
        else:
            out.append([tuple(line[x:x + 3]) for x in range(0, stride, bpp)])
    if ctype in (4, 6):
        sys.exit(f"{path}: has an alpha channel; Limine blends it with nothing it promises")
    return w, h, out


def contrast(a, b) -> float:
    def lum(c):
        v = [x / 255 for x in c]
        v = [x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4 for x in v]
        return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]
    la, lb = lum(a), lum(b)
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)


def text_rows(W: int, H: int, entries: int, branding: bool):
    """The pixel rows (top, bottom) Limine draws text in."""
    s = 4 if W >= 3840 + 1280 and H >= 2160 + 720 else 2 if W >= 1920 + 640 and H >= 1080 + 360 else 1
    gh = 16 * s
    rows = (H - 2 * MARGIN) // gh
    oy = MARGIN + ((H - 2 * MARGIN) % gh) // 2
    header = (2 if branding else 0) + 2
    used = []
    if branding:
        used.append(1)
    start = max((rows - entries) // 2, 4 + header)
    used += list(range(start, start + entries))
    used += [rows - 3, rows - 2]
    return [(oy + r * gh, oy + (r + 1) * gh) for r in used]


def main() -> None:
    what = sys.argv[2]
    lk = look()
    back = rgb(lk["backdrop"])
    if what == "night":
        script = open(SCRIPT).read()
        top = re.search(r"Window\.SetBackgroundTopColor\(([\d.]+), ([\d.]+), ([\d.]+)\);", script)
        night = tuple(float(v) for v in top.groups())
        assert tuple(round(c / 255, 3) for c in back) == night, (lk["backdrop"], night)
        assert lk["backdrop"] == "1A1D24", lk["backdrop"]
    elif what == "veil":
        tb = lk["term_background"]
        assert len(tb) == 8 and tb[2:] == lk["backdrop"], tb
        assert tb[:2] == "FF", f"{tb}: Limine veils the wallpaper with this much of the night"
    elif what == "border":
        w, h, px = png(WALLPAPER)
        edge = px[0] + px[-1] + [r[0] for r in px] + [r[-1] for r in px]
        wrong = [c for c in edge if c != back]
        assert not wrong, f"{len(wrong)} edge pixels are not {lk['backdrop']}: {sorted(set(wrong))[:5]}"
    elif what == "clear":
        w, h, px = png(WALLPAPER)
        ys = [y for y in range(h) if any(c != back for c in px[y])]
        xs = [x for x in range(w) if any(px[y][x] != back for y in ys)]
        assert ys and xs, "the wallpaper is only the night"
        branding = lk["interface_branding"].strip() != ""
        problems = []
        for W, H in SCREENS:
            dx, dy = W // 2 - w // 2, H // 2 - h // 2
            top, bottom = dy + ys[0], dy + ys[-1] + 1
            left, right = dx + xs[0], dx + xs[-1] + 1
            if top < 0 or left < 0 or bottom > H or right > W:
                problems.append(f"{W}x{H}: the art leaves the screen ({left},{top})-({right},{bottom})")
            for n in ENTRIES:
                for a, b in text_rows(W, H, n, branding):
                    if top < b + CLEAR and a < bottom + CLEAR:
                        problems.append(f"{W}x{H}, {n} entries: text at y {a}-{b} meets the art at y {top}-{bottom}")
        assert not problems, "\n".join(problems)
    elif what == "contrast":
        named = {"term_foreground": lk["term_foreground"],
                 "interface_branding_colour": lk["interface_branding_colour"],
                 "interface_help_colour": lk["interface_help_colour"],
                 "interface_help_colour_bright": lk["interface_help_colour_bright"]}
        for i, c in enumerate(lk["term_palette"].split(";")[1:], 1):
            named[f"term_palette {i}"] = c
        for i, c in enumerate(lk["term_palette_bright"].split(";")):
            named[f"term_palette_bright {i}"] = c
        low = [f"{k} {v} {contrast(rgb(v), back):.2f}:1" for k, v in named.items() if contrast(rgb(v), back) < 4.5]
        assert not low, "below 4.5:1 on the night: " + ", ".join(low)
        assert lk["term_palette"].split(";")[0] == lk["backdrop"], "palette 0 (black) is the night"
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
