#!/usr/bin/env python3
"""The boot screen's Caps Lock hint (ADR 0091) as Plymouth itself draws it.

    tests/boot_caps.py OUT_DIR CAPS_X11_SO WIDTHxHEIGHT...

For each size: Xvfb, plymouthd with its X11 renderer and the theme in
system/usr/share/simurvan/boot/plymouth (the real simurvan.script, the real
images), as tests/boot_dots.py runs them, with CAPS_X11_SO
(tests/plymouth/caps_x11.c) preloaded into plymouthd: Plymouth's X11
renderer does not answer the script's Plymouth.GetCapslockState(), the
library answers it from the X server's Caps Lock and counts the asks. Caps
Lock is turned with its key (xdotool), as a person turns it.

What it holds, at every size:
  - before any passphrase is asked, Caps Lock on: nothing under the line,
    and Caps Lock never asked;
  - a passphrase asked with Caps Lock off: nothing under the line;
  - Caps Lock turned on: the words, pixel for pixel as make-boot-art.py
    places them (hint_geometry, hint_words: the login screen's place),
    centred, whole on the screen, under the line and clear of the dots; the
    dots and the line the same pixels as without them, nothing else on the
    screen changed; nothing moves between keys;
  - typing with Caps Lock on: a dot for each character as always, the
    words stay; turned off: gone, the screen as before they came;
  - a wrong passphrase with Caps Lock on: no dot, the ember line and the
    words;
  - the passphrase given in: the words gone, Caps Lock no longer asked.

The words are drawn from Inter 4.1's Inter.ttc (make-boot-art.py
INTER_TTC_SHA256): BOOT_CAPS_INTER=FILE, else Arch's inter-font's.
"""
import os
import subprocess
import sys
import time
from pathlib import Path

from PIL import Image, ImageChops

sys.path.insert(0, str(Path(__file__).resolve().parent))
import boot_dots as bw  # noqa: E402 (the same Plymouth, theme and helpers)

art = bw.art
ROOT = bw.ROOT
INTER = os.environ.get("BOOT_CAPS_INTER") or "/usr/share/fonts/inter/Inter.ttc"
# The night as Plymouth paints it (simurvan.script's 0.102, 0.114, 0.141 of
# 255, rounded down): Zafaran night, #1A1D24, a level under in blue.
NIGHT = (0x1A, 0x1D, 0x23)
# Plymouth blends each pixel in 8 bits (its opacity times the image's
# alpha): a level or two off the exact mix.
TOLERANCE = 3

failures = []
passes = 0


def check(name, ok, detail=""):
    global passes
    if ok:
        passes += 1
    else:
        failures.append(name)
        print(f"FAIL {name}" + (f": {detail}" if detail else ""), flush=True)


# Each of the boot screen's words (ADR 0091, 0328): its image's name, its
# text, its opacity, its colour and its row (the hint's, or the words'
# under it).
KINDS = {
    "caps": ("caps", art.HINT_WORDS, art.HINT_OPACITY, art.GILT, "hint"),
    "ask": ("ask", art.ASK_WORDS, art.ASK_OPACITY, art.GILT, "hint"),
    "opening": ("opening", art.OPEN_WORDS, art.ASK_OPACITY, art.GILT, "hint"),
    "wrong": ("wrong", art.WRONG_WORDS, art.WORDS_OPACITY, art.PARCHMENT, "words"),
}


def expected(width, height, kind="caps", below_hint=False):
    """The words as the login screen places them on this screen, drawn as
    the boot screen draws them: the image the script picks, at the place
    it puts it, mixed over the night at its opacity. `below_hint`: the
    words' row while the hint shows, under it (Hairline.qml)."""
    name, text, opacity, colour, row = KINDS[kind]
    hint_g = art.hint_geometry(width, height)
    g = hint_g if row == "hint" else art.words_geometry(width, height)
    # The field as the script lays it out: the login screen's at scale k,
    # every length k pixels a unit (boot_field).
    field = art.boot_field(width, height)
    ladder = art.hint_ladder() if row == "hint" else art.words_ladder()
    track = art.HINT_TRACK if row == "hint" else art.WORDS_TRACK
    pick = next((i for i, s in enumerate(ladder) if s == (g["px"], g["k"])), None)
    exact = pick is not None
    if not exact:
        pick = next((i for i, (px, _) in enumerate(ladder) if px >= g["px"]), len(ladder) - 1)
    px, k = ladder[pick]
    _, box_w, dx, dy = art.hint_words(INTER, px, k * track, text, colour)
    words = Image.open(ROOT / f"system/usr/share/simurvan/boot/plymouth/{name}-{px}.png").convert("RGBA")
    if not exact:
        f = g["px"] / px
        words = words.resize((art.js_round(words.width * f), art.js_round(words.height * f)), Image.BILINEAR)
        box_w, dx, dy = box_w * f, art.js_round(dx * f), art.js_round(dy * f)
    thick = field["thick"]
    x = art.js_round(width / 2 - box_w / 2) + dx
    y = field["lineY"] + g["drop"] + dy
    if below_hint:
        y += art.line_height(INTER, hint_g["px"]) + g["gap"]
    alpha = words.getchannel("A").load()
    mix = Image.new("RGB", words.size, NIGHT)
    px_ = mix.load()
    for j in range(words.height):
        for i in range(words.width):
            a = alpha[i, j] / 255 * opacity
            px_[i, j] = tuple(round(NIGHT[c] + (colour[c] - NIGHT[c]) * a) for c in range(3))
    return {"x": x, "y": y, "w": words.width, "h": words.height, "mix": mix, "exact": exact,
            "line_y": field["lineY"], "thick": thick, "g": g}


def under_line(img, e):
    """Everything under the line, the screen's width, to the screen's foot."""
    return img.crop((0, e["line_y"] + e["thick"], img.width, img.height))


def is_night(img):
    return img.getcolors(1) == [(img.width * img.height, NIGHT)]


def ink_box(img, e):
    """The lit pixels under the line: (left, top, right, bottom), exclusive."""
    return under_line(img, e).getchannel("R").point(lambda v: 255 if v > NIGHT[0] + 6 else 0).getbbox()


def words_match(img, e):
    """The words where they belong, each pixel within TOLERANCE of the mix,
    and a band of night two pixels wide all around them."""
    x, y = e["x"], e["y"]
    got = img.crop((x - 2, y - 2, x + e["w"] + 2, y + e["h"] + 2))
    want = Image.new("RGB", got.size, NIGHT)
    want.paste(e["mix"], (2, 2))
    diff = ImageChops.difference(got, want)
    worst = max(hi for _, hi in diff.getextrema())
    return worst <= TOLERANCE, worst


def asks(log):
    try:
        return len(Path(log).read_text().splitlines())
    except FileNotFoundError:
        return 0


def run(width, height, out, preload):
    tag = f"{width}x{height}"
    e = expected(width, height)
    f = bw.expected(width, height)
    band_box = (0, f["dotTop"] - 4, width, e["line_y"] + e["thick"])
    check(f"{tag}: the words are drawn for this size ({e['g']['px']} px)", e["exact"])
    check(f"{tag}: the words are whole on the screen",
          e["x"] >= 0 and e["x"] + e["w"] <= width and e["y"] + e["h"] <= height)
    check(f"{tag}: the words are as tall and as far under the line as the login screen's (1.35 and 1.2 dots)",
          e["g"]["px"] == f["k"] * max(art.HINT_MIN, art.js_round(f["lay"]["dot"] * 1.35))
          and e["g"]["drop"] == f["k"] * art.js_round(f["lay"]["dot"] * 1.2), str(e["g"]))
    check(f"{tag}: the words are under the line, clear of it",
          e["y"] > e["line_y"] + e["thick"], f"{e['y']} line {e['line_y']}+{e['thick']}")
    log = out / f"asks-{tag}.log"
    log.unlink(missing_ok=True)
    os.environ["CAPS_X11_LOG"] = str(log)
    with bw.Plymouth(width, height, out, preload=preload) as ply:
        # Caps Lock on before any passphrase is asked: nothing, never asked.
        ply.key("Caps_Lock")
        time.sleep(0.5)
        before = ply.shot("c0-caps-before-ask")
        check(f"{tag}: Caps Lock on before an ask: nothing under the line", is_night(under_line(before, e)))
        check(f"{tag}: Caps Lock is not asked while no passphrase is asked", asks(log) == 0, f"{asks(log)} asks")
        ply.key("Caps_Lock")
        ply.ask()
        off = ply.shot("c1-off")
        ask = expected(width, height, "ask")
        # ADR 0328: what is asked, while nothing is typed and Caps Lock is off.
        check(f"{tag}: asked, Caps Lock off: the ask's words under the line, pixel for pixel",
              words_match(off, ask)[0], f"worst {words_match(off, ask)[1]}")
        check(f"{tag}: Caps Lock is asked while a passphrase is asked", asks(log) > 0)
        ply.key("Caps_Lock")
        on = ply.shot("c2-on")
        ok, worst = words_match(on, e)
        check(f"{tag}: Caps Lock on: the words, pixel for pixel in the login screen's place", ok,
              f"worst {worst} at {e['x']},{e['y']} {e['w']}x{e['h']}")
        box = ink_box(on, e)
        if box:
            left, right = box[0], box[2]
            check(f"{tag}: the words are centred (their ink within a pixel of the middle)",
                  abs((left + right) - width) <= 2, f"{left}..{right} of {width}")
        else:
            check(f"{tag}: the words are centred (their ink within a pixel of the middle)", False, "no ink")
        changed = ImageChops.difference(on, off).getbbox()
        # Caps Lock takes the hint's row from the ask's words (ADR 0328).
        left, top = min(e["x"], ask["x"]), min(e["y"], ask["y"])
        right, bottom = max(e["x"] + e["w"], ask["x"] + ask["w"]), max(e["y"] + e["h"], ask["y"] + ask["h"])
        inside = changed is not None and changed[0] >= left and changed[2] <= right \
            and changed[1] >= top and changed[3] <= bottom
        check(f"{tag}: nothing but the words changed (the dots, the line, the bird)", inside, str(changed))
        check(f"{tag}: Caps Lock on: the ask's words give way to it", not words_match(on, ask)[0])
        check(f"{tag}: the dots and the line are the same pixels",
              ImageChops.difference(on.crop(band_box), off.crop(band_box)).getbbox() is None)
        time.sleep(1.2)
        still = ply.shot("c2-on-still")
        time.sleep(0.5)
        check(f"{tag}: nothing on the screen moves with the words shown",
              ImageChops.difference(still, ply.shot("c2-on-still-again")).getbbox() is None)
        # Typing with Caps Lock on.
        ply.type(5)
        typed = ply.shot("c3-typed-on")
        runs = bw.dot_boxes(typed, f)
        check(f"{tag}: typed with Caps Lock on: 5 dots", len(runs) == 5, str(runs))
        check(f"{tag}: typed with Caps Lock on: the words stay, the same pixels", words_match(typed, e)[0])
        time.sleep(1.2)
        ply.key("Caps_Lock")
        typed_off = ply.shot("c4-typed-off")
        check(f"{tag}: Caps Lock off: the words gone",
              is_night(under_line(typed_off, e).crop((0, 0, e["x"] + e["w"] + 1, under_line(typed_off, e).height))))
        changed = ImageChops.difference(typed_off, ply.shot("c4-typed-off-again")).getbbox()
        check(f"{tag}: Caps Lock's key changes nothing else (no character, no dot)", changed is None, str(changed))
        check(f"{tag}: the dots as they were with them shown",
              ImageChops.difference(typed.crop(band_box), typed_off.crop(band_box)).getbbox() is None)
        # A wrong passphrase with Caps Lock on: the ember and the words.
        ply.key("Caps_Lock")
        check(f"{tag}: Caps Lock on again, still 5 dots", len(bw.dot_boxes(ply.shot("c5-before-return"), f)) == 5)
        ply.key("Return")
        time.sleep(0.3)
        ply.ask()
        wrong = ply.shot("c5-wrong-on")
        check(f"{tag}: wrong, Caps Lock on: no dot, the line ember",
              bw.dot_boxes(wrong, f) == [] and bw.line_extent(wrong, f, ember=True) is not None)
        check(f"{tag}: wrong, Caps Lock on: the words", words_match(wrong, e)[0])
        below = expected(width, height, "wrong", below_hint=True)
        check(f"{tag}: wrong, Caps Lock on: \"Wrong passphrase\" under them (ADR 0328)", words_match(wrong, below)[0],
              f"worst {words_match(wrong, below)[1]}")
        # Given in: gone, and no longer asked.
        ply.type(1)
        ply.key("Return")
        time.sleep(0.4)
        gone = ply.shot("c6-answered")
        check(f"{tag}: answered: the Caps Lock words gone, Caps Lock still on", not words_match(gone, e)[0])
        # The root mounted (ADR 0328): the opening fades and nothing stays.
        subprocess.run(["plymouth", "update-root-fs", "--new-root-dir=/"], env=ply.env)
        time.sleep(0.8)
        check(f"{tag}: root mounted: nothing under the line", is_night(under_line(ply.shot("c6-mounted"), e)))
        n = asks(log)
        time.sleep(0.5)
        check(f"{tag}: answered: Caps Lock no longer asked", asks(log) == n, f"{n} then {asks(log)}")
        ply.key("Caps_Lock")


def main():
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    preload = sys.argv[2]
    for size in sys.argv[3:]:
        w, h = (int(v) for v in size.split("x"))
        run(w, h, out, preload)
    print(f"{passes} passed, {len(failures)} failed")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
