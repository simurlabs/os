#!/usr/bin/env python3
"""The boot screen's passphrase ask (ADR 0328) as Plymouth itself draws it.

    tests/boot_passphrase.py OUT_DIR CAPS_X11_SO WIDTHxHEIGHT...

For each size: Xvfb and plymouthd with the real simurvan.script and its
images, as tests/boot_dots.py and tests/boot_caps.py run them (CAPS_X11_SO
answers Caps Lock), the theme copied with its keymap written in as the
initramfs hook writes it (system/etc/initcpio/install/simurvan-boot-keymap,
run here on the copy).

What it holds, at every size:
  - asked, nothing typed: "Disk passphrase" under the line, pixel for pixel
    in the hint's place, gilt and quieter than Caps Lock; the keymap's
    letters ("de-latin1": DE) past the line's right end, centred on it,
    pixel for pixel; nothing else under the line;
  - a key: the words go, the letters stay; Caps Lock on with nothing typed:
    Caps Lock in the row, not the ask's words;
  - a wrong passphrase: the ember line and "Wrong passphrase" in the
    words' row, parchment, pixel for pixel; under Caps Lock while it shows;
    the next key: gone;
  - given in: no dot, "Opening" in the hint's row, the letters gone, a light
    moving along the line (two pictures differ on the line's band, nothing
    else changes but the words staying the same); the root mounted: the
    field gone, the night under the bird;
  - another ask while a disk opens: the light stops at once;
  - another disk: its name, centred, not "Disk passphrase";
  - no keymap written (the theme as packaged): no letters.
"""
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

from PIL import Image, ImageChops

sys.path.insert(0, str(Path(__file__).resolve().parent))
import boot_caps as bc  # noqa: E402 (the words' expectations)
import boot_dots as bw  # noqa: E402 (the same Plymouth, theme and helpers)

art = bw.art
ROOT = bw.ROOT
NIGHT = bc.NIGHT
TOLERANCE = bc.TOLERANCE
ROOT_PROMPT = "Please enter passphrase for disk QEMU HARDDISK (simurvan):"
OTHER_PROMPT = "Please enter passphrase for disk Elements 2TB (data):"
THIRD_PROMPT = "Please enter passphrase for disk Archive (backup):"
HOOK = ROOT / "system/etc/initcpio/install/simurvan-boot-keymap"
# The theme as packaged, whatever bw.PLY points at for a run.
THEME = bw.PLY

failures = []
passes = 0


def check(name, ok, detail=""):
    global passes
    if ok:
        passes += 1
    else:
        failures.append(name)
        print(f"FAIL {name}" + (f": {detail}" if detail else ""), flush=True)


def theme_with(keymap, out, open_max=None):
    """The theme as an initramfs built with /etc/vconsole.conf's KEYMAP=
    `keymap` carries it: copied, the hook run on the copy; `open_max`, the
    opening's limit made that short in the copy (to see it reached)."""
    build = out / f"buildroot-{keymap or 'none'}"
    shutil.rmtree(build, ignore_errors=True)
    theme = build / "usr/share/plymouth/themes/simurvan"
    shutil.copytree(THEME, theme)
    vconsole = out / f"vconsole-{keymap or 'none'}.conf"
    vconsole.write_text(f"KEYMAP={keymap}\nFONT=simurvan\n" if keymap else "FONT=simurvan\n")
    subprocess.run(["bash", "-c", f'. "{HOOK}"; build'], check=True,
                   env=dict(os.environ, BUILDROOT=str(build), SIMURVAN_VCONSOLE=str(vconsole)))
    if open_max is not None:
        script = theme / "simurvan.script"
        text = script.read_text()
        assert text.count("\nOPEN_MAX = 60;\n") == 1
        script.write_text(text.replace("\nOPEN_MAX = 60;\n", f"\nOPEN_MAX = {open_max};\n"))
    return theme


def name_width(name, width, height):
    """How wide Plymouth's own font sets a disk's name at the hint's size
    ("Sans <px>px"), measured with the same font file fontconfig gives
    Plymouth (fc-match Sans): its ink."""
    from PIL import ImageFont
    font = subprocess.run(["fc-match", "-f", "%{file}", "Sans"], capture_output=True, text=True).stdout
    px = art.hint_geometry(width, height)["px"]
    left, _, right, _ = ImageFont.truetype(font, px).getbbox(name)
    return right - left


def under(img, width, height):
    """The ink under the line, the screen's width, below the keymap's
    letters (centred on the line, less than a dot tall either side)."""
    f = art.boot_field(width, height)
    return img.crop((0, f["lineY"] + f["dot"], width, height)).getchannel("R").point(
        lambda v: 255 if v > NIGHT[0] + 6 else 0).getbbox()


def tag_expected(width, height, letters):
    """The keymap's letters as the script places them: past the line's end
    by a dot, each capital's cell from tag-<px>-<letter>.png at its pen, centred on
    the line, over the night at TAG_OPACITY."""
    g = art.hint_geometry(width, height)
    f = art.boot_field(width, height)
    sheet, cell, pad, adv = art.tag_sheet(bc.INTER, g["px"], g["k"] * art.HINT_TRACK)
    th = Image.open(THEME / f"tag-{g['px']}-A.png").height
    pen = f["lineX"] + f["lineW"] + f["dot"]
    top = f["lineY"] + f["k"] // 2 - th // 2
    canvas = Image.new("RGBA", (pen + sum(adv) + 4 * cell, top + th + 2), (0, 0, 0, 0))
    for c in letters:
        i = art.TAG_LETTERS.index(c)
        canvas.alpha_composite(Image.open(THEME / f"tag-{g['px']}-{c}.png").convert("RGBA"), (pen - pad, top))
        pen += adv[i]
    box = canvas.getbbox()
    alpha = canvas.getchannel("A").crop(box)
    mix = Image.new("RGB", alpha.size, NIGHT)
    px, al = mix.load(), alpha.load()
    for j in range(alpha.height):
        for i in range(alpha.width):
            a = al[i, j] / 255 * art.TAG_OPACITY
            px[i, j] = tuple(round(NIGHT[c] + (art.GILT[c] - NIGHT[c]) * a) for c in range(3))
    return {"x": box[0], "y": box[1], "w": alpha.width, "h": alpha.height, "mix": mix}


def field_box(width, height):
    """Under the line, left of where the letters begin."""
    f = art.boot_field(width, height)
    return (0, f["lineY"] + f["thick"], f["lineX"] + f["lineW"] + f["dot"] - 1, height)


def night(img, box):
    c = img.crop(box)
    return c.getcolors(1) == [(c.width * c.height, NIGHT)]


def line_band(width, height):
    f = art.boot_field(width, height)
    r = f["dot"] * 2
    return (f["lineX"] - r, f["lineY"] - r, f["lineX"] + f["lineW"] + r, f["lineY"] + f["thick"] + r)


def run(width, height, out, preload):
    tag = f"{width}x{height}"
    f = art.boot_field(width, height)
    ask = bc.expected(width, height, "ask")
    opening = bc.expected(width, height, "opening")
    wrong = bc.expected(width, height, "wrong")
    wrong_caps = bc.expected(width, height, "wrong", below_hint=True)
    caps = bc.expected(width, height, "caps")
    letters = tag_expected(width, height, "DE")
    check(f"{tag}: the ask's words are drawn for this size", ask["exact"] and opening["exact"] and wrong["exact"])
    check(f"{tag}: the script's tables are make-boot-art.py's (script_tables)",
          art.script_tables(bc.INTER) in (THEME / "simurvan.script").read_text())
    fresh = out / "fresh-art" / "simurvan.script"
    art.write_script_tables(fresh, bc.INTER)
    check(f"{tag}: art drawn where there is no script: the images alone, nothing written", not fresh.exists())
    check(f"{tag}: the letters are whole on the screen and clear of the line's end",
          letters["x"] + letters["w"] <= width and letters["x"] > f["lineX"] + f["lineW"])
    bw.PLY = theme_with("de-latin1", out)
    os.environ["CAPS_X11_LOG"] = str(out / f"asks-{tag}.log")
    with bw.Plymouth(width, height, out, preload=preload) as ply:
        ply.ask(ROOT_PROMPT)
        rest = ply.shot("p1-rest")
        ok, worst = bc.words_match(rest, ask)
        check(f"{tag}: asked: \"Disk passphrase\" under the line, pixel for pixel", ok, f"worst {worst}")
        ok, worst = bc.words_match(rest, letters)
        check(f"{tag}: asked: the keymap's letters (DE) past the line's end, pixel for pixel", ok, f"worst {worst}")
        rest_box = rest.copy()
        rest_box.paste(Image.new("RGB", (ask["w"], ask["h"]), NIGHT), (ask["x"], ask["y"]))
        check(f"{tag}: asked: nothing else under the line", night(rest_box, field_box(width, height)))
        ply.type(3)
        typed = ply.shot("p2-typed")
        check(f"{tag}: a key: the ask's words go", night(typed, field_box(width, height)))
        check(f"{tag}: a key: the letters stay", bc.words_match(typed, letters)[0])
        for _ in range(3):
            ply.key("BackSpace")
        ply.key("Caps_Lock")
        capsed = ply.shot("p3-caps")
        check(f"{tag}: Caps Lock on, nothing typed: Caps Lock in the row", bc.words_match(capsed, caps)[0])
        check(f"{tag}: ... not the ask's words", not bc.words_match(capsed, ask)[0])
        ply.key("Caps_Lock")
        check(f"{tag}: Caps Lock off again: the ask's words back", bc.words_match(ply.shot("p3-caps-off"), ask)[0])
        # Wrong.
        ply.type(4)
        ply.key("Return")
        time.sleep(0.3)
        ply.ask(ROOT_PROMPT)
        bad = ply.shot("p4-wrong")
        ok, worst = bc.words_match(bad, wrong)
        check(f"{tag}: wrong: \"Wrong passphrase\" in the words' row, pixel for pixel", ok, f"worst {worst}")
        check(f"{tag}: wrong: the ember line, no dot",
              bw.line_extent(bad, f, ember=True) is not None and bw.dot_boxes(bad, f) == [])
        check(f"{tag}: wrong: not the ask's words", not bc.words_match(bad, ask)[0])
        ply.key("Caps_Lock")
        bad_caps = ply.shot("p4-wrong-caps")
        ok, worst = bc.words_match(bad_caps, wrong_caps)
        check(f"{tag}: wrong, Caps Lock on: the words under Caps Lock, pixel for pixel", ok, f"worst {worst}")
        ply.key("Caps_Lock")
        ply.type(1)
        after = ply.shot("p5-next-key")
        check(f"{tag}: the next key: the words gone, the line saffron",
              night(after, field_box(width, height)) and bw.line_extent(after, f) is not None)
        # Given in: the disk opens.
        ply.key("Return")
        time.sleep(0.35)
        a = ply.shot("p6-opening")
        time.sleep(0.27)
        b = ply.shot("p6-opening-later")
        ok, worst = bc.words_match(a, opening)
        check(f"{tag}: given in: \"Opening\" in the hint's row, pixel for pixel", ok, f"worst {worst}")
        check(f"{tag}: given in: no dot, the letters gone",
              bw.dot_boxes(a, f) == [] and not bc.words_match(a, letters)[0])
        band = line_band(width, height)
        moved = ImageChops.difference(a.crop(band), b.crop(band)).getbbox()
        check(f"{tag}: given in: a light moves along the line", moved is not None)
        changed = ImageChops.difference(a, b).getbbox()
        check(f"{tag}: ... and nothing but the line's band changes",
              changed is not None and changed[0] >= band[0] and changed[2] <= band[2]
              and changed[1] >= band[1] and changed[3] <= band[3], f"{changed} band {band}")
        # Another ask while it opens: the light stops at once.
        ply.ask(ROOT_PROMPT)
        s1 = ply.shot("p7-asked-again")
        time.sleep(0.3)
        s2 = ply.shot("p7-asked-again-later")
        check(f"{tag}: another ask: the light stops at once", ImageChops.difference(s1, s2).getbbox() is None)
        ply.type(2)
        ply.key("Return")
        time.sleep(0.4)
        subprocess.run(["plymouth", "update-root-fs", "--new-root-dir=/"], env=ply.env)
        time.sleep(0.8)
        mounted = ply.shot("p8-mounted")
        check(f"{tag}: root mounted: the field gone, the night under the bird",
              night(mounted, (0, f["lineY"] - f["dot"] * 2, width, height)))
        # Another disk: named, by its own name (two names, two widths).
        ply.ask(OTHER_PROMPT)
        other = ply.shot("p9-other")
        check(f"{tag}: another disk: not \"Disk passphrase\"", not bc.words_match(other, ask)[0])
        ink = under(other, width, height)
        want = name_width("Elements 2TB", width, height)
        check(f"{tag}: another disk: its name under the line, centred, as wide as Plymouth's font sets it",
              ink is not None and abs(ink[0] + ink[2] - width) <= 3 and abs((ink[2] - ink[0]) - want) <= max(3, want * 0.12),
              f"{ink} want width {want}")
        # Queued: systemd asks every disk at once, and Plymouth shows the
        # next ask right after an answer, with no normal screen between.
        ply.type(2)
        ply.ask(THIRD_PROMPT)
        ply.key("Return")
        time.sleep(0.4)
        third = ply.shot("p9-queued")
        ink = under(third, width, height)
        want = name_width("Archive", width, height)
        check(f"{tag}: the next disk's ask right after an answer: its own name, no ember",
              ink is not None and abs((ink[2] - ink[0]) - want) <= max(3, want * 0.12)
              and bw.line_extent(third, f, ember=True) is None and bw.line_extent(third, f) is not None,
              f"{ink} want width {want}")
    # The opening's limit, made 2 s in a copy: reached, the field fades out.
    bw.PLY = theme_with("us", out, open_max=2)
    with bw.Plymouth(width, height, out, preload=preload) as ply:
        ply.ask(ROOT_PROMPT)
        ply.type(3)
        ply.key("Return")
        time.sleep(0.6)
        check(f"{tag}: opening, before its limit: the light on the line",
              bc.words_match(ply.shot("p11-before-limit"), opening)[0])
        time.sleep(2.2)
        ended = ply.shot("p11-limit")
        check(f"{tag}: the opening's limit reached: the field gone, the night under the bird",
              night(ended, (0, f["lineY"] - f["dot"] * 2, width, height)))
    # The theme as packaged: no keymap, no letters.
    bw.PLY = theme_with("", out)
    with bw.Plymouth(width, height, out, preload=preload) as ply:
        ply.ask(ROOT_PROMPT)
        plain = ply.shot("p10-no-keymap")
        right = (f["lineX"] + f["lineW"] + 1, f["lineY"] - f["dot"] * 2, width, f["lineY"] + f["dot"] * 2)
        check(f"{tag}: no keymap written: no letters", night(plain, right))
        check(f"{tag}: no keymap written: the ask's words", bc.words_match(plain, ask)[0])


def main():
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    preload = sys.argv[2]
    plymouth_dir = bw.PLY
    for size in sys.argv[3:]:
        w, h = (int(v) for v in size.split("x"))
        run(w, h, out, preload)
        bw.PLY = plymouth_dir
    print(f"{passes} passed, {len(failures)} failed")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
