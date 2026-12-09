#!/usr/bin/env python3
"""Draw Simurvan's boot art from Libron, the Chini palette and the Simurgh.

    python3 packaging/art/make-boot-art.py LIBRON_TTF OUT_DIR

    python3 packaging/art/make-boot-art.py LIBRON_TTF OUT_DIR PLYMOUTH_DIR SIMURGH_SVG

Writes OUT_DIR/limine.png: Limine's wallpaper, shown centered on the milk
glaze backdrop (`backdrop: F6F3EC`). The menu's text sits in the upper part
of the screen, so the name sits below the middle (ADR 0023). With
PLYMOUTH_DIR and SIMURGH_SVG (docs/assets/simurgh/simurgh.svg, Saman's artwork),
also the boot screen's images (ADR 0070): the Simurgh in saffron and in
gilt, its halo, a mote of light, the passphrase prompt and its dots, and
packaging/art/boot-art.sha256, which tests/boot_screen_test.sh holds the
committed images to. Text is drawn here, not by Plymouth, so the boot
screen needs no font in the initramfs. The PNGs are committed under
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
IVORY = (0xE9, 0xE4, 0xDA)
PARCHMENT = (0xB4, 0xAF, 0xA5)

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


def text_image(font_path: str, size: int, text: str, colour, tracked: bool = False) -> Image.Image:
    font = ImageFont.truetype(font_path, size)
    probe = ImageDraw.Draw(Image.new("L", (1, 1)))
    if tracked:
        left, top, tw, th = tracked_box(probe, text, font, size)
    else:
        b = probe.textbbox((0, 0), text, font=font)
        left, top, tw, th = b[0], b[1], b[2] - b[0], b[3] - b[1]
    img = Image.new("RGBA", (tw + 8, th + 8), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    if tracked:
        draw_tracked(d, (4 - left, 4 - top), text, font, size, colour + (255,))
    else:
        d.text((4 - left, 4 - top), text, font=font, fill=colour + (255,))
    return img


def dithered(alpha: Image.Image, gain: float) -> Image.Image:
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


def plymouth(font_path: str, svg: Path, out: Path) -> None:
    """The boot screen's images (simurvan.script): the Simurgh in saffron
    (its fill) and in gilt (the light at the edge of the fill and the sheen),
    one size and one outline so the script's crops of the two line up; its
    halo; a mote of light; the passphrase prompt and its dots."""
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
    blurred = alpha.filter(ImageFilter.GaussianBlur(16))
    halo = Image.new("RGBA", alpha.size, SAFFRON + (0,))
    halo.putalpha(dithered(blurred, 0.6))
    halo.save(out / "halo.png", optimize=True)
    # A mote of light, drawn large and soft so the script only ever shrinks
    # it.
    mote = Image.new("L", (48, 48), 0)
    ImageDraw.Draw(mote).ellipse((15, 15, 32, 32), fill=255)
    mote_img = Image.new("RGBA", mote.size, GILT + (0,))
    mote_img.putalpha(mote.filter(ImageFilter.GaussianBlur(6)))
    mote_img.save(out / "mote.png", optimize=True)
    text_image(font_path, 26, "Passphrase", PARCHMENT).save(out / "prompt.png", optimize=True)
    dot = Image.new("RGBA", (14, 14), (0, 0, 0, 0))
    ImageDraw.Draw(dot).ellipse((2, 2, 11, 11), fill=IVORY + (255,))
    dot.save(out / "bullet.png", optimize=True)


def sums(plymouth_dir: Path, record: Path) -> None:
    """The images' SHA-256 as `sha256sum -c` reads them from the repository's
    root, with the tools that drew them: another librsvg or Pillow may draw
    other bytes, so a changed sum after a run here says which one did."""
    root = Path(__file__).resolve().parents[2]
    rsvg = subprocess.run(["rsvg-convert", "--version"], capture_output=True, text=True, check=True).stdout.strip()
    lines = [f"# Written by packaging/art/make-boot-art.py with {rsvg} and Pillow {PIL.__version__}."]
    for f in sorted(plymouth_dir.resolve().glob("*.png")):
        lines.append(f"{hashlib.sha256(f.read_bytes()).hexdigest()}  {f.relative_to(root)}")
    record.write_text("\n".join(lines) + "\n")


def main() -> None:
    font, out = sys.argv[1], Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    wallpaper(font).save(out / "limine.png", optimize=True)
    if len(sys.argv) not in (3, 5):
        sys.exit(__doc__)
    if len(sys.argv) == 5:
        plymouth(font, Path(sys.argv[4]), Path(sys.argv[3]))
        sums(Path(sys.argv[3]), Path(__file__).with_name("boot-art.sha256"))


if __name__ == "__main__":
    main()
