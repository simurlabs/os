#!/usr/bin/env python3
"""Simurvan Symbols (ADR 0326): the shell's icons a program outside the
shell draws as text. The lock screen (hyprlock) draws only text and
pictures, and a picture cannot take the theme's colour; a glyph can, so the
fingerprint is a glyph here, drawn from the very path the shell draws
(shell/components/Icons.js), its 1.75 stroke on the 24 grid made an
outline.

    python3 packaging/art/make-symbols-font.py [OUT]

OUT defaults to system/usr/share/simurvan/fonts/simurvan-symbols.ttf. The
font is written the same byte for byte from the same icons (its dates are
fixed), and names the SHA-256 of the paths it was drawn from in its
version string, which tests/lock_fingerprint_test.sh holds to Icons.js.

Needs fontTools and skia-pathops (pip install fonttools skia-pathops), only
here: the font is committed.

Glyphs (Private Use Area):
    U+E000  fingerprint
"""
import hashlib
import os
import re
import sys

import pathops
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.cu2quPen import Cu2QuPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.svgLib.path import parse_path

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
ICONS = os.path.join(ROOT, "shell/components/Icons.js")
OUT = os.path.join(ROOT, "system/usr/share/simurvan/fonts/simurvan-symbols.ttf")

# The glyphs: (name, code point, icon name in Icons.js).
GLYPHS = [("fingerprint", 0xE000, "fingerprint")]
STROKE = 1.75          # the shell's icon stroke (components/Icon.qml weight)
UPM = 1200             # 50 units per icon unit: the 24 grid is one em
SCALE = UPM / 24
ASCENT = 960           # the em box, with the icon's centre on the text's
DESCENT = 240          # middle line at 0.3 em above the baseline
# head created/modified: a fixed date, so the bytes repeat.
FIXED_TIME = __import__("fontTools.misc.timeTools", fromlist=["x"]).timestampFromString("Fri Dec 25 00:00:00 2026")


def icon_paths():
    text = open(ICONS, encoding="utf-8").read()
    out = {}
    for name, _, icon in GLYPHS:
        m = re.search(r'"%s":\s*"([^"]+)"' % re.escape(icon), text)
        if not m:
            sys.exit("no icon %r in %s" % (icon, ICONS))
        out[name] = m.group(1)
    return out


def source_hash(paths):
    h = hashlib.sha256()
    for name, _, _ in GLYPHS:
        h.update(("%s=%s\n" % (name, paths[name])).encode())
    return h.hexdigest()


def outline(d):
    """The stroke of path d, round caps and joins, as one filled outline."""
    path = pathops.Path()
    parse_path(d, path.getPen())
    stroked = pathops.Path(path)
    stroked.stroke(STROKE, pathops.LineCap.ROUND_CAP, pathops.LineJoin.ROUND_JOIN, 4)
    stroked.convertConicsToQuads()
    return pathops.simplify(stroked, fix_winding=True, keep_starting_points=False)


def glyph(d):
    pen = TTGlyphPen(None)
    # Icon units, y down, to font units, y up: x * S, (24 - y) * S - DESCENT.
    flip = TransformPen(Cu2QuPen(pen, max_err=1.0, reverse_direction=True), (SCALE, 0, 0, -SCALE, 0, 24 * SCALE - DESCENT))
    outline(d).draw(flip)
    return pen.glyph()


def build(out):
    paths = icon_paths()
    fb = FontBuilder(UPM, isTTF=True)
    order = [".notdef", "space"] + [g[0] for g in GLYPHS]
    fb.setupGlyphOrder(order)
    fb.setupCharacterMap({0x20: "space", **{cp: name for name, cp, _ in GLYPHS}})
    empty = TTGlyphPen(None).glyph()
    glyphs = {".notdef": empty, "space": empty}
    for name, _, _ in GLYPHS:
        glyphs[name] = glyph(paths[name])
    fb.setupGlyf(glyphs)
    fb.setupHorizontalMetrics({n: (UPM if n not in (".notdef", "space") else UPM // 2, 0) for n in order})
    fb.setupHorizontalHeader(ascent=ASCENT, descent=-DESCENT)
    version = "Version 1.000; icons sha256:" + source_hash(paths)
    fb.setupNameTable({
        "familyName": "Simurvan Symbols",
        "styleName": "Regular",
        "uniqueFontIdentifier": "Simurvan Symbols Regular",
        "fullName": "Simurvan Symbols",
        "psName": "SimurvanSymbols-Regular",
        "version": version,
        "copyright": "Simurvan; drawn from the shell's icons",
    })
    fb.setupOS2(sTypoAscender=ASCENT, sTypoDescender=-DESCENT, usWinAscent=ASCENT, usWinDescent=DESCENT, achVendID="SMRV")
    fb.setupPost()
    fb.setupHead(unitsPerEm=UPM, created=FIXED_TIME, modified=FIXED_TIME)
    for g in fb.font["glyf"].glyphs.values():
        g.recalcBounds(fb.font["glyf"])
    fb.font["head"].created = FIXED_TIME
    fb.font["head"].modified = FIXED_TIME
    # A bare file name is in the current directory (CodeRabbit on #383).
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
    fb.font.save(out, reorderTables=True)
    # fontTools writes the modified date at save time when asked to
    # recalc it; set it again and write once more to keep it fixed.
    from fontTools.ttLib import TTFont
    f = TTFont(out, recalcTimestamp=False)
    f["head"].modified = FIXED_TIME
    f.save(out)
    print("%s: %d glyphs, icons sha256:%s" % (os.path.relpath(out, ROOT), len(GLYPHS), source_hash(paths)))


if __name__ == "__main__":
    build(sys.argv[1] if len(sys.argv) > 1 else OUT)
