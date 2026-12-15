#!/usr/bin/env python3
"""Draw Simurvan's boot art from the Simurgh and the Zafaran night palette.

    python3 packaging/art/make-boot-art.py SIMURGH_SVG OUT_DIR

    python3 packaging/art/make-boot-art.py SIMURGH_SVG OUT_DIR PLYMOUTH_DIR GREETER_DIR INTER_TTC

SIMURGH_SVG is docs/assets/simurgh/simurgh.svg, Saman's artwork. Writes
OUT_DIR/limine.png (system/usr/share/simurvan/boot): Limine's wallpaper, the
Simurgh in a soft halo on Zafaran night, centered on the same night
(`backdrop: 1A1D24`) above the menu's entries (ADR 0176, limine_wallpaper).
With PLYMOUTH_DIR, also the boot screen's images (ADR 0070): the Simurgh in
saffron and in gilt, its halo, a mote of light, and the passphrase field
(ADR 0072, 0083: the saffron hairline and its ember, and the login screen's
wing of 13 feathers drawn at each size of the bird's ladder; ADR 0091: its
Caps Lock hint, in Inter from INTER_TTC, Inter 4.1's Inter.ttc as Arch's
inter-font installs it); with GREETER_DIR (shell/greeter/art), the login
screen's images, the same bird and field (ADR 0072; no lock and no eye
since 2026-12-10) and the bird and its halo in the light of each hour (ADR
0082); and packaging/art/boot-art.sha256, which tests/boot_screen_test.sh
holds the committed images to. Neither Limine's menu nor the boot screen
sets a word of Simurvan's name: the bird is the name, so neither needs a
font in the initramfs. The PNGs are committed under system/ and
shell/greeter/art; run this again only to change the art. Needs Pillow
(with libraqm for the hint) and rsvg-convert (librsvg).
"""
from __future__ import annotations

import hashlib
import io
import math
import re
import subprocess
import sys
from pathlib import Path

# Drawing needs Pillow; the wing's geometry (wing_geometry and the ladder it
# reads) does not, and tests/boot_screen_test.sh reads it where Pillow is not
# installed (CI's Shell job), so Pillow is asked for only when drawing.
try:
    import PIL
    from PIL import Image, ImageDraw, ImageFilter, ImageFont
except ImportError:
    PIL = None

# The boot screen's palette, Zafaran night (the installer's console slots,
# crates/simurvan-installer): the Simurgh in exactly its artwork's saffron.
SAFFRON = (0xD9, 0xB6, 0x6C)
GILT = (0xF0, 0xD7, 0x9C)       # saffron's light, the high end of its shimmer
# A wrong password on the login screen: the hairline turns this soft ember
# (ADR 0072), never the theme's danger red.
EMBER = (0xD9, 0x83, 0x64)
# The login screen's light of the hour (ADR 0082, shell/greeter/Zafaran.js
# `hours`): the bird and its halo in the light of dawn, dusk and night
# (day is SAFFRON, the bird as it is). Night's bird is #CC8758 at 0.88 over
# Zafaran night, baked so the bird stays opaque.
HOURS = {
    "dawn": ((0xF1, 0xD6, 0x9C), (0xEF, 0xC9, 0x8A)),
    "dusk": ((0xE0, 0x99, 0x5A), (0xE2, 0x8A, 0x48)),
    "night": ((0xB7, 0x7A, 0x52), (0xC2, 0x62, 0x3A)),
}

# The Simurgh's height in the theme's images. The script scales it to the
# screen once at start (a third of its height), so this is the largest it
# is drawn without upscaling: a 4K screen's third, rounded up.
BIRD_H = 720
# The halo is drawn at a quarter of that and scaled up by the script: it is
# all blur, so it loses nothing, and it stays a few kilobytes.
HALO_SCALE = 4


# The Simurgh is also drawn at the height the script gives it on each common
# screen (simurvan.script, `ladder`): a third of the screen's height, 0.34
# of it, rounded down as Plymouth's Math.Int does. A screen of one of these
# heights shows the bird rendered from the SVG at exactly its own pixels,
# never a bitmap resampled at boot (Plymouth's scaler is bilinear: shrunk a
# third, the 720-pixel bird came out jagged; grown, soft). Any other screen
# shrinks the next larger one by a few pixels. With DeviceScale=1 on the
# live ISO a HiDPI screen is laid out in its own pixels too.
SCREEN_HEIGHTS = (480, 600, 720, 768, 800, 864, 900, 960, 1024, 1050, 1080,
                  1200, 1280, 1440, 1600, 1800, 2000, 2160, 2400, 2880)
BIRD_SHARE = 0.34


def ladder() -> list[int]:
    return sorted({int(h * BIRD_SHARE) for h in SCREEN_HEIGHTS})


def exact_height(svg: Path, colour, height: int) -> Image.Image:
    """simurgh() at exactly `height` rows: the outline's crop can come out a
    row off after rounding, so the drawing size is nudged until it does
    not (the gilt and saffron birds are drawn the same way and line up)."""
    for nudge in (0, 0.4, -0.4, 0.8, -0.8):
        bird = simurgh(svg, colour, height, nudge)
        if bird.height == height:
            return bird
    sys.exit(f"the Simurgh cannot be drawn exactly {height} pixels tall")


def one_colour(img: Image.Image, colour) -> Image.Image:
    """A one-colour RGBA drawing as a palette PNG: the index is the alpha,
    every entry the colour (tRNS gives each its alpha). The same pixels
    Plymouth reads (libpng expands palette and tRNS), a quarter the bytes."""
    alpha = img.getchannel("A")
    p = alpha.convert("P")
    p.putpalette(list(colour) * 256)
    p.info["transparency"] = bytes(range(256))
    return p


def simurgh_svg(svg: Path, colour) -> str:
    """The bird alone (no plate) in one colour as an SVG of its own, its
    viewBox the bird's outline: the login screen has Qt draw it at the
    screen's own pixels (ADR 0072), so it is sharp at any size and scale."""
    src = svg.read_text()
    group = re.search(r"<g\b.*</g>", src, re.S)
    view = [float(v) for v in re.search(r'viewBox="([^"]+)"', src).group(1).split()]
    bird = re.sub(r'fill="#[0-9A-Fa-f]{6}"', 'fill="#{:02X}{:02X}{:02X}"'.format(*colour), group.group(0))
    doc = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{view[0]:g} {view[1]:g} {view[2]:g} {view[3]:g}">{bird}</svg>'
    # The outline, measured at 4 px a unit, in the artwork's units.
    k = 4
    png = subprocess.run(["rsvg-convert", "-w", str(round(view[2] * k)), "-h", str(round(view[3] * k))], input=doc.encode(), capture_output=True, check=True).stdout
    box = Image.open(io.BytesIO(png)).convert("RGBA").getbbox()
    x, y = view[0] + box[0] / k, view[1] + box[1] / k
    w, h = (box[2] - box[0]) / k, (box[3] - box[1]) / k
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{x:g} {y:g} {w:g} {h:g}" width="{w:g}" height="{h:g}">'
        f"{bird}</svg>\n"
    )


def blurred(alpha: Image.Image, radius: int) -> list:
    """A Gaussian blur of an L image, as floats 0..1 (three box blurs each
    way, in plain Python): Pillow's own blur rounds to 8 bits, which a halo
    shown large turns into rings."""
    w, h = alpha.size
    data = [v / 255 for v in alpha.tobytes()]
    box = max(1, round(radius * 0.86))  # three boxes of this width ~ the Gaussian

    def run(line, n):
        out = [0.0] * n
        acc = sum(line[0 : box + 1]) + line[0] * box
        for i in range(n):
            out[i] = acc / (2 * box + 1)
            lo, hi = i - box, i + box + 1
            acc += line[min(hi, n - 1)] - line[max(lo, 0)]
        return out

    for _ in range(3):
        for y in range(h):
            data[y * w : (y + 1) * w] = run(data[y * w : (y + 1) * w], w)
        for x in range(w):
            col = run(data[x::w], h)
            data[x::w] = col
    return data


def dithered(values: list, size, scale: float) -> Image.Image:
    """Floats 0..1 times scale to an L image, each pixel rounded with a
    fixed noise of under one step: no rings, the same bytes every run."""
    seed = 0x5A1F
    out = bytearray(len(values))
    for i, v in enumerate(values):
        seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF
        out[i] = max(0, min(255, int(v * scale * 255 + seed / 0x80000000)))
    return Image.frombytes("L", size, bytes(out))


def simurgh(svg: Path, colour, height: int, nudge: float = 0) -> Image.Image:
    """The bird of Saman's artwork alone (its slate plate left out), in one
    colour, cropped to its own outline, `height` pixels tall. rsvg-convert
    draws it: Pillow reads no SVG."""
    src = svg.read_text()
    group = re.search(r"<g\b.*</g>", src, re.S)
    if group is None or "<rect" not in src:
        sys.exit(f"{svg}: not the Simurgh artwork (a plate and one group)")
    view = re.search(r'viewBox="([^"]+)"', src).group(1)
    bird = re.sub(r'fill="#[0-9A-Fa-f]{6}"', 'fill="#{:02X}{:02X}{:02X}"'.format(*colour), group.group(0))
    doc = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{view}">{bird}</svg>'

    def draw(h: int) -> Image.Image:
        png = subprocess.run(["rsvg-convert", "-h", str(h)], input=doc.encode(), capture_output=True, check=True).stdout
        return Image.open(io.BytesIO(png)).convert("RGBA")

    # Measured once at the artwork's own size, then drawn so the bird
    # itself, not the canvas around it, is `height` tall.
    probe = draw(1024)
    box = probe.getbbox()
    whole = draw(round(1024 * (height + nudge) / (box[3] - box[1])))
    return whole.crop(whole.getbbox())


def ordered_dither(alpha: Image.Image, gain: float) -> Image.Image:
    """alpha * gain, rounded to 8 bits through an ordered (Bayer 4x4)
    dither of one step instead of truncated: no run of pixels rounds the
    same way, so the glow's fall-off shows no steps."""
    bayer = (0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5)
    w, h = alpha.size
    src = alpha.tobytes()
    out = bytearray(w * h)
    for y in range(h):
        row = y * w
        for x in range(w):
            v = src[row + x] * gain + (bayer[(y % 4) * 4 + x % 4] + 0.5) / 16 - 0.5
            out[row + x] = max(0, min(255, int(v + 0.5)))
    return Image.frombytes("L", (w, h), bytes(out))


# Limine's menu (ADR 0176): its wallpaper, centered on the backdrop
# Zafaran night (`backdrop: 1A1D24`, the boot screen's night). Limine
# shows a centered picture at its own pixels on every screen and sets the
# menu's entries in the middle of the screen, so the Simurgh sits a fixed
# MENU_RISE above the middle, small enough to clear the entries of a 4K
# screen (Limine doubles its font from 2560x1440) and the top of a
# 1366x768 one (tests/limine_menu.py holds it to that on the common
# screens). Everything around the bird and its halo is the night exactly,
# so the picture has no edge on any screen.
NIGHT = (0x1A, 0x1D, 0x24)
# Saffron's shadow (the installer's ember, crates/simurvan-installer
# theme.rs slot 0xC), toward which the bird's tail cools.
SHADOW = (0xA8, 0x89, 0x4A)
MENU_W, MENU_H = 320, 720
MENU_BIRD_H = 144
MENU_RISE = 244
MENU_HALO_BLUR = 14
MENU_HALO = 0.55


def mix(a, b, t: float) -> tuple:
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def limine_wallpaper(svg: Path) -> Image.Image:
    """The menu's wallpaper: the Simurgh MENU_BIRD_H pixels tall, lit as
    the boot screen lights it (gilt where the light comes from, at the head
    and the wings, saffron through the body, cooling toward SHADOW at the
    tail), in a soft saffron halo blurred in floats and dithered (no rings
    on the night), on Zafaran night. No word: the bird is the name."""
    shape = exact_height(svg, SAFFRON, MENU_BIRD_H)
    w, h = shape.size
    bird = Image.new("RGBA", shape.size)
    px = bird.load()
    for y in range(h):
        for x in range(w):
            t = 0.75 * y / (h - 1) + 0.25 * (1 - x / (w - 1))
            px[x, y] = (mix(GILT, SAFFRON, t / 0.5) if t < 0.5 else mix(SAFFRON, SHADOW, 0.4 * (t - 0.5) / 0.5)) + (255,)
    bird.putalpha(shape.getchannel("A"))
    img = Image.new("RGB", (MENU_W, MENU_H), NIGHT)
    x0, y0 = (MENU_W - w) // 2, MENU_H // 2 - MENU_RISE - h // 2
    pad = 4 * MENU_HALO_BLUR  # three box blurs reach 2.6 radii; the rest stays night
    alpha = Image.new("L", (w + 2 * pad, h + 2 * pad), 0)
    alpha.paste(shape.getchannel("A"), (pad, pad))
    glow = dithered(blurred(alpha, MENU_HALO_BLUR), alpha.size, MENU_HALO)
    img.paste(Image.new("RGB", alpha.size, SAFFRON), (x0 - pad, y0 - pad), glow)
    img.paste(bird, (x0, y0), bird)
    return img


def plymouth(svg: Path, out: Path, inter: str) -> dict:
    """The boot screen's images (simurvan.script): the Simurgh in saffron
    (its fill) and in gilt (the light at the edge of the fill and the sheen),
    one size and one outline so the script's crops of the two line up; its
    halo; a mote of light; the passphrase field's hairline, its ember, and
    its wing (ADR 0083); the Caps Lock hint at each of its sizes (ADR
    0091). Returns the bird's images, for the login screen."""
    out.mkdir(parents=True, exist_ok=True)
    saffron = simurgh(svg, SAFFRON, BIRD_H)
    gilt = simurgh(svg, GILT, BIRD_H)
    if saffron.size != gilt.size:
        sys.exit("the saffron and gilt Simurgh differ in size; the script's crops would not line up")
    saffron.save(out / "simurgh.png", optimize=True)
    gilt.save(out / "gilt.png", optimize=True)
    for h in ladder():
        s_h = exact_height(svg, SAFFRON, h)
        g_h = exact_height(svg, GILT, h)
        if s_h.size != g_h.size:
            sys.exit(f"the saffron and gilt Simurgh {h} pixels tall differ in size")
        one_colour(s_h, SAFFRON).save(out / f"simurgh-{h}.png", optimize=True)
        one_colour(g_h, GILT).save(out / f"gilt-{h}.png", optimize=True)
    # The halo: the bird's own outline, blurred far, on a canvas with room
    # for the blur, at a quarter size. Its alpha is dimmed through an
    # ordered dither (a fixed pattern, the same bytes every run) rather
    # than truncated: the glow falls off over hundreds of pixels on a dark
    # night, where truncation leaves visible rings.
    small = saffron.resize((saffron.width // HALO_SCALE, saffron.height // HALO_SCALE), Image.LANCZOS)
    pad = 48
    alpha = Image.new("L", (small.width + 2 * pad, small.height + 2 * pad), 0)
    alpha.paste(small.getchannel("A"), (pad, pad))
    glow = alpha.filter(ImageFilter.GaussianBlur(16))
    halo = Image.new("RGBA", alpha.size, SAFFRON + (0,))
    halo.putalpha(ordered_dither(glow, 0.6))
    halo.save(out / "halo.png", optimize=True)
    # A mote of light, drawn large and soft so the script only ever shrinks
    # it.
    mote = Image.new("L", (48, 48), 0)
    ImageDraw.Draw(mote).ellipse((15, 15, 32, 32), fill=255)
    mote_img = Image.new("RGBA", mote.size, GILT + (0,))
    mote_img.putalpha(mote.filter(ImageFilter.GaussianBlur(6)))
    mote_img.save(out / "mote.png", optimize=True)
    for name, img in field_art().items():
        if name in PLYMOUTH_FIELD:
            img.save(out / name, optimize=True)
    for height in SCREEN_HEIGHTS:
        sheet, _ = wing_sheet(height)
        sheet.save(out / f"wing-{int(height * BIRD_SHARE)}.png", optimize=True)
    for px, k in hint_ladder():
        words, _, _, _ = hint_words(inter, px, k * HINT_TRACK)
        one_colour(words, GILT).save(out / f"caps-{px}.png", optimize=True)
    return {"simurgh.png": saffron, "gilt.png": gilt, "halo.png": halo, "mote.png": mote_img}


# The field's art (ADR 0072): the passphrase on the boot screen and the
# password on the login screen are one field. Plymouth shows the hairline,
# its ember for a wrong passphrase and the wing (wing_sheet, ADR 0083); the
# login screen the same hairlines, its wing turned at run time from the
# feather and the ember feather (ADR 0081), and the glint a key sends along
# the line. No lock and no eye (2026-12-10): the Simurgh and one quiet
# field.
PLYMOUTH_FIELD = ("line.png", "line-ember.png")


def line(colour) -> Image.Image:
    """The hairline: one colour, whole in the middle, fading out over the
    outer third at each end; stretched to its length where it is drawn."""
    w, h = 1024, 4
    img = Image.new("RGBA", (w, h), colour + (0,))
    alpha = Image.new("L", (w, h), 0)
    for x in range(w):
        t = min(x, w - 1 - x) / (w / 3)
        t = min(1.0, t)
        a = round(255 * t * t * (3 - 2 * t))
        for y in range(h):
            alpha.putpixel((x, y), a)
    img.putalpha(alpha)
    return img


def feather(vane_colour=SAFFRON) -> Image.Image:
    """One feather of the field: a small saffron feather, its quill in gilt,
    leaning a little, drawn eight times larger and brought down. The login
    screen's wing (ADR 0081) also sheds it in ember after a wrong password."""
    import math

    k = 8
    w, h = 24, 48
    big = Image.new("RGBA", (w * k, h * k), (0, 0, 0, 0))
    d = ImageDraw.Draw(big)
    cx, top, bottom = w * k / 2, 3 * k, (h - 4) * k
    lean = math.radians(14)

    def at(x, y):  # leaned about the quill's foot
        dx, dy = x - cx, y - bottom
        return (cx + dx * math.cos(lean) - dy * math.sin(lean), bottom + dx * math.sin(lean) + dy * math.cos(lean))

    vane = []
    steps = 48
    for i in range(steps + 1):  # one side, tip to foot
        t = i / steps
        y = top + t * (bottom - top - 6 * k)
        half = math.sin(math.pi * min(1.0, t * 1.08)) ** 0.8 * 7.2 * k
        vane.append(at(cx + half, y))
    for i in range(steps, -1, -1):  # the other side, a touch narrower
        t = i / steps
        y = top + t * (bottom - top - 6 * k)
        half = math.sin(math.pi * min(1.0, t * 1.08)) ** 0.8 * 6.0 * k
        vane.append(at(cx - half, y))
    d.polygon(vane, fill=vane_colour + (255,))
    d.line([at(cx, top + 2 * k), at(cx, bottom)], fill=GILT + (255,), width=round(1.3 * k))
    return big.resize((w, h), Image.LANCZOS)


def glint() -> Image.Image:
    """The light a key sends along the login screen's hairline (ADR 0081):
    saffron, two soft points of light near the ends of a faint thread, soft
    above and below. Drawn from the line's centre outward, stretched as it
    goes, so the two points run from the centre to the ends."""
    import math

    w, h = 512, 16
    img = Image.new("RGBA", (w, h), SAFFRON + (0,))
    alpha = Image.new("L", (w, h), 0)
    for x in range(w):
        u = x / (w - 1)
        spot = max(math.exp(-(((u - 0.14) / 0.06) ** 2)), math.exp(-(((u - 0.86) / 0.06) ** 2)))
        edge = min(1.0, min(u, 1 - u) / 0.1)
        along = max(spot, 0.22 * edge)
        for y in range(h):
            across = math.exp(-(((y - (h - 1) / 2) / 2.4) ** 2))
            alpha.putpixel((x, y), round(255 * along * across))
    img.putalpha(alpha)
    return img


# The boot screen's wing (ADR 0083): the login screen's wing (ADR 0081,
# shell/greeter/Zafaran.js `layout` and `wingPlaces`, Hairline.qml) in the
# same places, sizes and turns, to the pixel, drawn here from the feather's
# own shape at the size each common screen shows it, never a bitmap turned
# at boot (Plymouth's rotation and scaling are bilinear and its script has
# no mirror). One sheet per screen height of the bird's ladder: 26 layers
# stacked, each the whole wing's width with one feather in its place, the
# 13 saffron feathers (layer i is feather i, left to right) then the same
# 13 in ember for a wrong passphrase. The script crops a layer and puts it
# at the wing's place, so each feather's light is its own opacity. Layer
# row WING_BASE (wing_sheet's second value) is the feathers' baseline, the
# login screen's featherY + featherH; the sheet's middle column is the
# screen's centre.
GREETER_BIRD = (747, 719)    # Zafaran.js birdW, birdH
WING = 13                    # Zafaran.js wing
WING_SPREAD = 32             # Zafaran.js wingSpread
FEATHER_LEAN = 14            # Zafaran.js featherLean, feather()'s lean
WING_K = 32                  # the feather's shape is drawn this much larger
WING_SS = 8                  # and each layer this much larger, then reduced


def js_round(x: float) -> int:
    """JavaScript's Math.round: halves go up."""
    return math.floor(x + 0.5)


def greeter_layout(width: int, height: int) -> dict:
    """Zafaran.js layout(), the parts the wing is placed by."""
    s = min(height * 0.34 / GREETER_BIRD[1], width * 0.5 / GREETER_BIRD[0])
    w = max(1, math.floor(GREETER_BIRD[0] * s))
    h = max(1, math.floor(GREETER_BIRD[1] * s))
    y = math.floor(height / 2 - h / 2 - height * 0.03)
    gap = math.floor(w * 0.05)
    line_y = math.floor(y + h + height * 0.06)
    fh = math.floor(max(12, w * 0.06))
    fw = math.floor(max(6, fh / 2))
    return {"w": w, "fh": fh, "fw": fw, "step": fw + math.floor(max(3, w * 0.012)), "gap": gap,
            "lineY": line_y, "featherY": math.floor(line_y - gap * 0.6 - fh), "lift": js_round(fh * 0.6)}


def wing_places(lay: dict) -> list:
    """Zafaran.js wingPlaces(), with each feather's drawn size (Hairline.qml:
    Math.round of featherW and featherH times its size)."""
    half = (WING - 1) / 2
    out = []
    for i in range(WING):
        t = (i - half) / half
        mirror = t < 0
        tilt = t * WING_SPREAD
        size = 0.88 + 0.3 * abs(t)
        out.append({
            "x": (1 if t > 0 else -1 if t < 0 else 0) * js_round(abs(t) * half * lay["step"] * 1.05),
            "lift": js_round(lay["lift"] * t * t),
            "w": js_round(lay["fw"] * size),
            "h": js_round(lay["fh"] * size),
            "turn": tilt + FEATHER_LEAN if mirror else tilt - FEATHER_LEAN,
            "mirror": mirror,
        })
    return out


def feather_shape(vane_colour, k: int) -> Image.Image:
    """feather()'s drawing at k times its 24x48 size, not brought down."""
    w, h = 24, 48
    big = Image.new("RGBA", (w * k, h * k), (0, 0, 0, 0))
    d = ImageDraw.Draw(big)
    cx, top, bottom = w * k / 2, 3 * k, (h - 4) * k
    lean = math.radians(FEATHER_LEAN)

    def at(x, y):
        dx, dy = x - cx, y - bottom
        return (cx + dx * math.cos(lean) - dy * math.sin(lean), bottom + dx * math.sin(lean) + dy * math.cos(lean))

    vane = []
    steps = 48
    for i in range(steps + 1):
        t = i / steps
        y = top + t * (bottom - top - 6 * k)
        vane.append(at(cx + math.sin(math.pi * min(1.0, t * 1.08)) ** 0.8 * 7.2 * k, y))
    for i in range(steps, -1, -1):
        t = i / steps
        y = top + t * (bottom - top - 6 * k)
        vane.append(at(cx - math.sin(math.pi * min(1.0, t * 1.08)) ** 0.8 * 6.0 * k, y))
    d.polygon(vane, fill=vane_colour + (255,))
    d.line([at(cx, top + 2 * k), at(cx, bottom)], fill=GILT + (255,), width=round(1.3 * k))
    return big


def wing_foot(p: dict) -> tuple:
    """A feather's foot from the screen's centre and the feathers' baseline:
    Hairline.qml puts the feather's left edge at Math.round(centre + x -
    width / 2), so a feather of odd width stands half a pixel right."""
    return js_round(p["x"] - p["w"] / 2) + p["w"] / 2, -p["lift"]


def wing_geometry(height: int, width: int = 0) -> dict:
    """The wing on a screen `height` tall (and `width` wide; by default wide
    enough not to matter): the login screen's layout and places, and the
    sheet's size: `half` (its middle column, the screen's centre), `rows`
    (a layer's height) and `base` (the baseline's row in a layer), with
    two pixels of night around the feathers' turned outlines."""
    lay = greeter_layout(width or height * 4, height)
    places = wing_places(lay)
    xs, ys = [], []
    for p in places:
        ox, oy = wing_foot(p)
        th = math.radians(p["turn"])
        for dx, dy in ((-p["w"] / 2, 0), (p["w"] / 2, 0), (-p["w"] / 2, -p["h"]), (p["w"] / 2, -p["h"])):
            xs.append(ox + dx * math.cos(th) - dy * math.sin(th))
            ys.append(oy + dx * math.sin(th) + dy * math.cos(th))
    half = math.ceil(max(-min(xs), max(xs))) + 2
    top, bottom = math.floor(min(ys)) - 2, math.ceil(max(ys)) + 2
    return {"lay": lay, "places": places, "w": lay["w"], "half": half, "rows": bottom - top, "base": -top}


def wing_sheet(height: int, width: int = 0) -> tuple:
    """The wing's sheet for a screen `height` tall, and its geometry
    (wing_geometry). A feather is the login screen's: feather.png's 24x48
    stretched to its size, mirrored on the left, turned about its foot (the
    middle of its bottom edge), the foot at its place; drawn from the
    feather's shape, never from feather.png's pixels."""
    geo = wing_geometry(height, width)
    half, lh, base = geo["half"], geo["rows"], geo["base"]
    sw = 2 * half
    sheet = Image.new("RGBA", (sw, lh * 2 * WING), (0, 0, 0, 0))
    n = 0
    for colour in (SAFFRON, EMBER):
        shape = feather_shape(colour, WING_K).convert("RGBa")
        for p in geo["places"]:
            ox, oy = wing_foot(p)
            ox, oy = ox + half, oy + base
            th = math.radians(p["turn"])
            c, s = math.cos(th), math.sin(th)

            def source(x, y, p=p, ox=ox, oy=oy, c=c, s=s):
                x, y = x / WING_SS, y / WING_SS
                dx = (x - ox) * c + (y - oy) * s
                dy = -(x - ox) * s + (y - oy) * c
                u, v = dx + p["w"] / 2, dy + p["h"]
                if p["mirror"]:
                    u = p["w"] - u
                return u * 24 / p["w"] * WING_K, v * 48 / p["h"] * WING_K

            x0, y0 = source(0, 0)
            x1, y1 = source(1, 0)
            x2, y2 = source(0, 1)
            layer = shape.transform((sw * WING_SS, lh * WING_SS), Image.AFFINE,
                                    (x1 - x0, x2 - x0, x0, y1 - y0, y2 - y0, y0), resample=Image.BICUBIC)
            sheet.paste(layer.reduce(WING_SS).convert("RGBA"), (0, n * lh))
            n += 1
    return sheet, geo


# The boot screen's Caps Lock hint (ADR 0091), the login screen's (ADR 0081
# decision 6, Hairline.qml `hint`): the words Zafaran.js hint() says for
# Caps Lock, in English as the login screen says them in every locale, in
# Inter Regular, gilt at 0.85, centred under the hairline. Plymouth's
# Image.Text would set them in the one font file the initramfs carries,
# hinted to whole pixels, without letter spacing, so they are drawn here:
# one image for each size the bird's ladder gives them. A screen of a
# ladder size shows the drawn pixels, any other the next larger brought
# down a few percent, as the bird and the wing are.
HINT_WORDS = "Caps Lock"     # Zafaran.js hint(caps, ""): never a layout's name at boot
HINT_SHARE = 0.6             # Hairline.qml: font.pixelSize Math.max(10, Math.round(featherH * 0.6))
HINT_MIN = 10
HINT_DROP = 0.3              # Hairline.qml: y lineY + Math.max(3, Math.round(gap * 0.3))
HINT_DROP_MIN = 3
HINT_TRACK = 1               # Hairline.qml: font.letterSpacing 1
HINT_OPACITY = 0.85          # Hairline.qml: opacity 0.85 (the script's, not the image's)
HINT_SS = 8                  # the words are drawn this much larger, then reduced
# Inter 4.1's Inter.ttc, from github.com/rsms/inter/releases (Inter-4.1.zip,
# SHA-256 9883fdd4...b11e, the file Arch's inter-font 4.1 installs; OFL-1.1):
# another file may draw other words.
INTER_TTC_SHA256 = "ea4e3d9970b9b6b566110a1b0e13635fe235280b83dd2443dcb3faca1e2456ef"


def hint_scale(height: int) -> int:
    """The scale the login screen's words are drawn at on a screen `height`
    tall: the one whose logical pixel is the hairline's thickness at boot
    (ADR 0083, Max(1, height / 900)), the scale Hyprland picks by itself
    for such a screen."""
    return max(1, height // 900)


def hint_geometry(width: int, height: int) -> dict:
    """The words on a screen `width` x `height`, in its pixels: the login
    screen laid out at hint_scale (`k`), its font size (`px`), its
    tracking (`track`) and how far under the hairline its text box's top
    stands (`drop`)."""
    k = hint_scale(height)
    lay = greeter_layout(width / k, height / k)
    return {"k": k, "px": k * max(HINT_MIN, js_round(lay["fh"] * HINT_SHARE)), "track": k * HINT_TRACK,
            "drop": k * max(HINT_DROP_MIN, js_round(lay["gap"] * HINT_DROP))}


def hint_ladder() -> list:
    """One entry for each size the words take on a screen of the bird's
    ladder, in the order of their size: (px, k), each drawn once."""
    sizes = sorted({(g["px"], g["k"]) for g in (hint_geometry(h * 4, h) for h in SCREEN_HEIGHTS)})
    if len({px for px, _ in sizes}) != len(sizes):
        sys.exit("two of the hint's sizes share a font size; caps-<px>.png would not name one image")
    return sizes


def hint_words(font_path: str, px: int, track: int) -> tuple:
    """The words as the login screen sets them: Inter Regular (`font_path`,
    Inter 4.1's Inter.ttc as Arch's inter-font installs it) at `px` pixels,
    shaped with HarfBuzz (Pillow's raqm layout, as Qt shapes: kerning), each
    character's advance widened by `track` (Qt's letterSpacing: every
    character, the last too), the baseline the font's ascent under the text
    box's top. Drawn HINT_SS times larger and reduced by area, so every
    character stands at its own fraction of a pixel, as the login screen's
    renderer places it. Returns the gilt words cropped to their ink, the
    text box's width (the login screen centres the box) and the ink's
    offset from the box's top left corner."""
    from PIL import features

    if hashlib.sha256(Path(font_path).read_bytes()).hexdigest() != INTER_TTC_SHA256:
        sys.exit(f"{font_path}: not Inter 4.1's Inter.ttc (INTER_TTC_SHA256)")
    if not features.check("raqm"):
        sys.exit("make-boot-art.py: the Caps Lock hint needs Pillow with libraqm (HarfBuzz), to shape as Qt does")
    big = ImageFont.truetype(font_path, px * HINT_SS, index=0, layout_engine=ImageFont.Layout.RAQM)
    if big.getname() != ("Inter", "Regular"):
        sys.exit(f"{font_path}: its first face is {big.getname()}, not Inter Regular (Inter 4.1's Inter.ttc)")
    # The ascent as the login screen has it: the font's, at this size,
    # rounded to a whole pixel (read at 2048 pixels, Inter's units per em,
    # where FreeType's rounding loses nothing).
    ascent = js_round(ImageFont.truetype(font_path, 2048, index=0).getmetrics()[0] * px / 2048)
    pens = [big.getlength(HINT_WORDS[:i]) + i * track * HINT_SS for i in range(len(HINT_WORDS) + 1)]
    box_w = pens[-1] / HINT_SS
    pad = 2 * px
    canvas = Image.new("L", ((math.ceil(box_w) + 2 * pad) * HINT_SS, (2 * px + 2 * pad) * HINT_SS), 0)
    d = ImageDraw.Draw(canvas)
    for i, c in enumerate(HINT_WORDS):
        if c != " ":
            d.text((pad * HINT_SS + pens[i], (pad + ascent) * HINT_SS), c, font=big, fill=255, anchor="ls")
    alpha = canvas.reduce(HINT_SS)
    left, top, right, bottom = alpha.getbbox()
    img = Image.new("RGBA", (right - left, bottom - top), GILT + (0,))
    img.putalpha(alpha.crop((left, top, right, bottom)))
    return img, box_w, left - pad, top - pad


def field_art() -> dict:
    return {
        "line.png": line(SAFFRON),
        "line-ember.png": line(EMBER),
        "feather.png": feather(),
        "feather-ember.png": feather(EMBER),
        "glint.png": glint(),
    }


# The login screen's entrance (ADR 0077): light drawn along the Simurgh's
# own lines, from its beak through its body to the tips of its wings and
# its tail, over the bird the boot screen left on the screen. Each pixel's
# turn is its distance from the beak walked inside the bird (a geodesic,
# not a straight line), so the light follows each feather to its end the
# way a pen would. The light is cut in TRACE_BANDS images, each lit where
# the turn is near its own (a triangle: the bands sum to the whole bird),
# at half the bird's size (light needs no fine edge); Simurgh.qml fades
# each in and out as the front passes, so the sum is one front moving
# smoothly, with only images and opacity (any GPU, and software too).
TRACE_BANDS = 16
TRACE_SCALE = 2
TRACE_GAP = 4
# The front's light: gilt brought towards white, so it reads as light on
# the saffron bird and not as another gold.
TRACE_LIGHT = (0xFF, 0xF3, 0xD6)


def trace_turns(alpha: Image.Image) -> list:
    """Each inside pixel's turn, 0 at the beak (the bird's rightmost point)
    to 1 at the farthest tip; None outside the bird. The bird is drawn in
    separate strokes (each wing, each plume of the tail), so the walk may
    cross the night between them at TRACE_GAP times the cost: the light
    leaps to the nearest next stroke and runs along it."""
    import heapq

    w, h = alpha.size
    px = alpha.load()
    inside = [[px[x, y] > 32 for x in range(w)] for y in range(h)]
    seed = max(((x, y) for y in range(h) for x in range(w) if inside[y][x]), key=lambda p: (p[0], -p[1]))
    dist = [[None] * w for _ in range(h)]
    dist[seed[1]][seed[0]] = 0.0
    todo = [(0.0, seed)]
    steps = [(dx, dy, (dx * dx + dy * dy) ** 0.5) for dx in (-1, 0, 1) for dy in (-1, 0, 1) if dx or dy]
    while todo:
        d, (x, y) = heapq.heappop(todo)
        if d > dist[y][x]:
            continue
        for dx, dy, c in steps:
            nx, ny = x + dx, y + dy
            if 0 <= nx < w and 0 <= ny < h:
                nd = d + (c if inside[ny][nx] else c * TRACE_GAP)
                if dist[ny][nx] is None or nd < dist[ny][nx]:
                    dist[ny][nx] = nd
                    heapq.heappush(todo, (nd, (nx, ny)))
    far = max(dist[y][x] for y in range(h) for x in range(w) if inside[y][x]) or 1.0
    return [[dist[y][x] / far if inside[y][x] else None for x in range(w)] for y in range(h)]


def trace_art(bird: Image.Image) -> dict:
    """The entrance's bands, trace-00.png .. trace-15.png (TRACE_LIGHT, half the
    bird's size): band i lit where a pixel's turn is near i / (bands - 1)."""
    small = bird.getchannel("A").resize((bird.width // TRACE_SCALE, bird.height // TRACE_SCALE), Image.LANCZOS)
    turns = trace_turns(small)
    spacing = 1 / (TRACE_BANDS - 1)
    src = small.load()
    out = {}
    for i in range(TRACE_BANDS):
        centre = i * spacing
        alpha = Image.new("L", small.size, 0)
        a = alpha.load()
        for y in range(small.height):
            row = turns[y]
            for x in range(small.width):
                t = row[x]
                if t is None:
                    continue
                lit = 1 - abs(t - centre) / spacing
                if lit > 0:
                    a[x, y] = round(src[x, y] * lit)
        img = Image.new("RGBA", small.size, TRACE_LIGHT + (0,))
        img.putalpha(alpha)
        out[f"trace-{i:02d}.png"] = img
    return out


def greeter(svg: Path, bird: dict, out: Path) -> None:
    """The login screen's images (shell/greeter/art, ADR 0072): the boot
    screen's mote, byte for byte, the bird and its gilt as SVG (what the login
    screen draws, at the screen's own pixels), its halo at the bird's
    full size, blurred in floats and dithered (no rings when it is large
    on a 4K screen), and the whole field."""
    out.mkdir(parents=True, exist_ok=True)
    bird["mote.png"].save(out / "mote.png", optimize=True)
    (out / "simurgh.svg").write_text(simurgh_svg(svg, SAFFRON))
    (out / "gilt.svg").write_text(simurgh_svg(svg, GILT))
    a = bird["simurgh.png"].getchannel("A")
    pad = 48 * HALO_SCALE
    alpha = Image.new("L", (a.width + 2 * pad, a.height + 2 * pad), 0)
    alpha.paste(a, (pad, pad))
    soft = dithered(blurred(alpha, 16 * HALO_SCALE), alpha.size, 3 / 5)
    halo = Image.new("RGBA", alpha.size, SAFFRON + (0,))
    halo.putalpha(soft)
    halo.save(out / "halo-hd.png", optimize=True)
    # The light of the hour (ADR 0082): the same bird and the same blur,
    # only their colour changed.
    for hour, (bird_colour, halo_colour) in HOURS.items():
        (out / f"simurgh-{hour}.svg").write_text(simurgh_svg(svg, bird_colour))
        tinted = Image.new("RGBA", alpha.size, halo_colour + (0,))
        tinted.putalpha(soft)
        tinted.save(out / f"halo-{hour}.png", optimize=True)
    for name, img in field_art().items():
        img.save(out / name, optimize=True)
    for name, img in trace_art(bird["simurgh.png"]).items():
        img.save(out / name, optimize=True)


def sums(places, record: Path) -> None:
    """The images' SHA-256 (each image file named, or every one in each
    directory named) as `sha256sum -c` reads them from the repository's
    root, with the tools that drew them: another librsvg or Pillow may draw
    other bytes, so a changed sum after a run here says which one did."""
    root = Path(__file__).resolve().parents[2]
    rsvg = subprocess.run(["rsvg-convert", "--version"], capture_output=True, text=True, check=True).stdout.strip()
    lines = [f"# Written by packaging/art/make-boot-art.py with {rsvg} and Pillow {PIL.__version__}."]
    files = []
    for d in places:
        files += [d.resolve()] if d.is_file() else [p for g in ("*.png", "*.svg") for p in d.resolve().glob(g)]
    for f in sorted(files):
        lines.append(f"{hashlib.sha256(f.read_bytes()).hexdigest()}  {f.relative_to(root)}")
    record.write_text("\n".join(lines) + "\n")


def main() -> None:
    if PIL is None:
        sys.exit("make-boot-art.py: drawing needs Pillow (python3-pil / python-pillow)")
    if len(sys.argv) not in (3, 6):
        sys.exit(__doc__)
    svg, out = Path(sys.argv[1]), Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    limine_wallpaper(svg).save(out / "limine.png", optimize=True)
    if len(sys.argv) == 6:
        bird = plymouth(svg, Path(sys.argv[3]), sys.argv[5])
        greeter(svg, bird, Path(sys.argv[4]))
        sums([out / "limine.png", Path(sys.argv[3]), Path(sys.argv[4])], Path(__file__).with_name("boot-art.sha256"))


if __name__ == "__main__":
    main()
