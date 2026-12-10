#!/usr/bin/env python3
"""Draw Simurvan's boot art from Libron, the Chini palette and the Simurgh.

    python3 packaging/art/make-boot-art.py LIBRON_TTF OUT_DIR

    python3 packaging/art/make-boot-art.py LIBRON_TTF OUT_DIR PLYMOUTH_DIR SIMURGH_SVG GREETER_DIR

Writes OUT_DIR/limine.png: Limine's wallpaper, shown centered on the milk
glaze backdrop (`backdrop: F6F3EC`). The menu's text sits in the upper part
of the screen, so the name sits below the middle (ADR 0023). With
PLYMOUTH_DIR and SIMURGH_SVG (docs/assets/simurgh/simurgh.svg, Saman's artwork),
also the boot screen's images (ADR 0070): the Simurgh in saffron and in
gilt, its halo, a mote of light, and the passphrase field (ADR 0072: a
saffron hairline, a feather for each character typed); with
GREETER_DIR (shell/greeter/art), the login screen's images, the same bird
and field (ADR 0072; no lock and no eye since 2026-12-10) and the bird and
its halo in the light of each hour (ADR 0082); and
packaging/art/boot-art.sha256, which tests/boot_screen_test.sh holds the
committed images to. The boot screen draws no text, so it needs no font in
the initramfs. The PNGs are committed under
system/; run this again (with the Libron release iso/fetch-fonts.sh pins)
only to change the art. Needs Pillow and rsvg-convert (librsvg).
"""
import hashlib
import io
import re
import subprocess
import sys
from pathlib import Path

import PIL
from PIL import Image, ImageDraw, ImageFilter, ImageFont

BASE = (0xF6, 0xF3, 0xEC)       # milk glaze
INK = (0x13, 0x20, 0x3F)        # cobalt ink
COBALT = (0x1D, 0x44, 0xC2)
TURQUOISE = (0x0A, 0x6E, 0x6D)  # firuze
MUTED = (0x5D, 0x67, 0x85)

W, H = 1600, 900

# The name is set in capitals with open tracking, like letters cut into a
# tile frieze: SIMURVAN, never Simurvan, on every boot screen.
NAME = "SIMURVAN"
TRACKING = 0.14  # extra space between letters, as a fraction of the size


def tracked_box(draw, text: str, font, size: int):
    """(left, top, width, height) of text drawn with TRACKING."""
    gap = round(size * TRACKING)
    first = draw.textbbox((0, 0), text[0], font=font)
    last_x = sum(draw.textlength(c, font=font) + gap for c in text[:-1])
    last = draw.textbbox((last_x, 0), text[-1], font=font)
    whole = draw.textbbox((0, 0), text, font=font)
    return round(first[0]), round(whole[1]), round(last[2] - first[0]), round(whole[3] - whole[1])


def draw_tracked(draw, xy, text: str, font, size: int, fill) -> None:
    gap = round(size * TRACKING)
    x, y = xy
    for c in text:
        draw.text((x, y), c, font=font, fill=fill)
        x += draw.textlength(c, font=font) + gap


def wallpaper(font_path: str) -> Image.Image:
    img = Image.new("RGB", (W, H), BASE)
    # A faint cobalt glow behind the name, like glaze pooling in a bowl.
    glow = Image.new("L", (W, H), 0)
    ImageDraw.Draw(glow).ellipse((W // 2 - 520, 470, W // 2 + 520, 790), fill=46)
    glow = glow.filter(ImageFilter.GaussianBlur(90))
    img.paste(Image.new("RGB", (W, H), (0xDC, 0xE6, 0xFB)), (0, 0), glow)

    d = ImageDraw.Draw(img)
    size = 150
    name = ImageFont.truetype(font_path, size)
    left, top, tw, th = tracked_box(d, NAME, name, size)
    x = (W - tw) // 2 - left
    y = 560
    draw_tracked(d, (x, y), NAME, name, size, INK)
    box = (left, top, left + tw, top + th)
    # The thread of turquoise under the name, fading out at both ends.
    line = Image.new("L", (tw, 4), 0)
    for i in range(tw):
        t = i / max(tw - 1, 1)
        a = int(255 * min(1.0, 4 * t, 4 * (1 - t)))
        for j in range(4):
            line.putpixel((i, j), a)
    ty = y + (box[3] - box[1]) + 46
    img.paste(Image.new("RGB", (tw, 4), TURQUOISE), (x + box[0], ty), line)
    # Four cobalt dots, like the rim of a chini plate.
    for k in range(4):
        cx = W // 2 - 33 + k * 22
        d.ellipse((cx - 3, ty + 26, cx + 3, ty + 32), fill=COBALT if k % 3 == 0 else MUTED)
    return img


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


def plymouth(svg: Path, out: Path) -> dict:
    """The boot screen's images (simurvan.script): the Simurgh in saffron
    (its fill) and in gilt (the light at the edge of the fill and the sheen),
    one size and one outline so the script's crops of the two line up; its
    halo; a mote of light; the passphrase field's lock, hairline and
    feather. Returns the bird's images, for the login screen."""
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
    return {"simurgh.png": saffron, "gilt.png": gilt, "halo.png": halo, "mote.png": mote_img}


# The field's art (ADR 0072): the passphrase on the boot screen and the
# password on the login screen are one field. Plymouth shows the hairline
# and the feathers; the login screen also the ember hairline of a wrong
# password, and for its wing (ADR 0081) the ember feather a wrong password
# sheds and the glint a key sends along the line. No lock and no eye
# (2026-12-10): the Simurgh and one quiet field.
PLYMOUTH_FIELD = ("line.png", "feather.png")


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


def sums(dirs, record: Path) -> None:
    """The images' SHA-256 as `sha256sum -c` reads them from the repository's
    root, with the tools that drew them: another librsvg or Pillow may draw
    other bytes, so a changed sum after a run here says which one did."""
    root = Path(__file__).resolve().parents[2]
    rsvg = subprocess.run(["rsvg-convert", "--version"], capture_output=True, text=True, check=True).stdout.strip()
    lines = [f"# Written by packaging/art/make-boot-art.py with {rsvg} and Pillow {PIL.__version__}."]
    for f in sorted(p for d in dirs for g in ("*.png", "*.svg") for p in d.resolve().glob(g)):
        lines.append(f"{hashlib.sha256(f.read_bytes()).hexdigest()}  {f.relative_to(root)}")
    record.write_text("\n".join(lines) + "\n")


def main() -> None:
    font, out = sys.argv[1], Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    wallpaper(font).save(out / "limine.png", optimize=True)
    if len(sys.argv) not in (3, 6):
        sys.exit(__doc__)
    if len(sys.argv) == 6:
        bird = plymouth(Path(sys.argv[4]), Path(sys.argv[3]))
        greeter(Path(sys.argv[4]), bird, Path(sys.argv[5]))
        sums([Path(sys.argv[3]), Path(sys.argv[5])], Path(__file__).with_name("boot-art.sha256"))


if __name__ == "__main__":
    main()
