#!/usr/bin/env python3
"""From the boot screen to the login screen without a black frame (ADR 0040),
and on to the desktop without a console frame (ADR 0041, ADR 0048).

While the VM boots, qmp_shots.py (QMP_WATCH) asks QEMU for the screen every
QMP_WATCH_EVERY seconds (0.1) as raw PPM, until the guest says
E2E-GREETER-READY. Each screen is sorted here (kind_of) and written as one
line of a TSV: seconds since the VM started, kind, the share of black
pixels, the mean colour and the PNG kept of it, if any. The kinds:

  splash  Simurvan's boot screen (check_splash.py's own test)
  field   the boot screen's picture with a field's hairline under the bird
          (check_splash.login_field): the login screen (ADR 0072) or the
          boot screen asking for the disk's passphrase, which draw the
          same field in the same place. Read back from a TSV (read_tsv),
          each is named by when it was on the screen, not by its pixels
          (name_fields): the field on the screen when the guest said
          E2E-GREETER-READY, and every field after it, is the login screen,
          "greeter"; a field before that ended before it is the passphrase,
          part of the boot screen, "splash". With no E2E-GREETER-READY
          in the TSV a field stays "field", which no judge takes as the
          login screen.
  black   BLACK_SHARE or more of the screen is black (no channel above
          BLACK_MAX): the firmware's screen, a console with nothing on it,
          a display that was let go of
  night   one flat colour, the boot screen's night, Zafaran night
          rgb(26, 29, 36) (ADR 0040, 0070; ADR 0041: the console's colour 0 with nothing on it, or a
          compositor's empty background in that colour; the pixels cannot
          tell the two apart, and neither is the frame handed on)
  text    the console with text on it: one flat dark colour but for a few
          light grey pixels (the console's glyphs)
  blank   one flat dark colour that is not the night (an empty
          compositor, a greeter that has not risen yet)
  light   the mean is light (luminance 170 or more): the desktop is
          drawn, the login screen's light spread into its background, or
          (before ADR 0072) the Porcelain login screen has risen
  dark    the rest of the dark screens: the boot screen before its light,
          the greeter rising out of a picture that is not flat
  modeset the night as QEMU's standard VGA shows it for the moment its
          driver sets the mode (ADR 0183): bochs-drm writes VBE's enable
          0 first, and until it enables the new mode QEMU draws the video
          memory, the console's night, through its legacy VGA path (256
          colours, each pixel doubled, OVMF's RGB332 palette): green
          stripes no real display shows
  other   anything else

Only screens that differ from the one before are kept as PNG (the first of
each new kind, the one before it, and every black one), so the frames of a
handoff can be looked at; the TSV has every screen.

A watch can go on past the login screen (ADR 0041): QMP_WATCH_MARKS names
serial lines written into the TSV as "# LINE at SECONDS" as they come
(E2E-GREETER-READY), qmp_shots.py writes "# typed at SECONDS" once it has
typed the password, and the watch ends at QMP_WATCH_UNTIL
(E2E-DESKTOP-SHOWN) and QMP_WATCH_TAIL seconds after it, or QMP_WATCH_LIMIT
seconds after the last mark when that never comes (no limit before the
first mark).

check_handoff.py --kind PNG... prints the kind of each picture.

check_handoff.py TSV judges the TSV: exit 0 when the boot screen was seen,
the login screen (greeter, or light as before ADR 0072) was seen after it, no screen from the first boot
screen to the end of the watch is black, and the screens were taken close
enough to see a short black frame: no gap over MAX_GAP seconds from the last
boot screen to the first light one. Only the screens up to the
E2E-GREETER-READY mark are judged, when the TSV has one. 1 with what was
found, 2 when the file cannot be read.

check_handoff.py --held TSV judges ADR 0041's handoff: no console frame
from the boot screen to the desktop. Two spans: from the first boot screen
to the login screen (the first greeter or light screen), and from the password typed
(the "typed" mark) to the desktop (the E2E-DESKTOP-SHOWN mark, and its
tail). Exit 0 when no screen in either is black, night, text or blank,
both spans were watched to their end (the last screen light), and no two
screens are more than MAX_GAP apart from the last boot screen to the login
screen, nor from the password to the end; 1 with every frame that was not held, by kind and
time; 2 when the file cannot be read.

check_handoff.py --boot TSV [FIRST_LIGHT [HANDOVER]] judges ADR 0070's boot
from power-on to the installer (tests/e2e/bootframes-x86_64.sh), on the
screens' own times: exit 0 when the boot screen first shows within
FIRST_LIGHT seconds (10) of the watch's start, every screen from it to the
installer's first (the first after the last boot screen that is not night
or black) is the boot screen but for night in the last HANDOVER seconds (1.5) before the
installer, no screen after it is black, no two screens from it to the
installer are more than MAX_GAP apart, and the last screen is the
installer's; 1 with what was found; 2 when the file cannot be read; 3 when
the watch had a wider gap than MAX_GAP and nothing seen failed: it cannot
tell (QEMU's screendump stalled on a busy host), and the boot is watched
again (bootframes-x86_64.sh, ADR 0151).
Standard library only.

check_handoff.py --nosplash TSV judges ADR 0180's boot with no boot screen
(an installed system with nothing to ask before its login screen), from
power-on to the login screen: exit 0 when the login screen (greeter) was
seen, no boot screen (splash, or a field before it: a passphrase) was shown
before it, the kernel's night was seen before it, and from the first night
to the login screen every screen is the night or black but for the login
screen's own rising (a run of dark screens just before it), with no two
screens more than MAX_GAP apart; never a console with text. What the
firmware showed before the first night (its logo, its words on black) is
not the system's and is only reported. 1 with what was found.

check_handoff.py --held-from-login TSV is --held's second span alone (the
password to the desktop), for a boot with no boot screen (ADR 0180), whose
first span --nosplash judges.

check_handoff.py --login TSV judges ADR 0074's login, the span from the
password typed to the desktop complete (E2E-DESKTOP-SHOWN, and its tail):
exit 0 when no screen in it is black or the console with text, none is
darker than the login screen's background (its mean luminance at least
that of Zafaran night, less DARK_TOL), no light screen comes before the
last dark one (no flash of a colour in between), the cross-fade from the
last dark screen to the desktop is monotonic (each screen at least as light
as the one before, less MONO_TOL), the last screen is the desktop (light),
and no two screens are more than MAX_GAP apart; 1 with what was found.
"""

import os
import re
import statistics
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_splash import login_field, shows_boot_screen  # noqa: E402

BLACK_MAX = 12  # the boot screen's night, rgb(26, 29, 36), is not black
BLACK_SHARE = 0.98
# ADR 0041: one flat colour. A screen is flat when FLAT_SHARE of it is
# within FLAT_TOL of its commonest colour. The text login samples at 99.86 %
# its background (tests/fixtures/shots/text-login-night.png: its glyphs are
# thin), so a console with text is flat too, and told apart by its glyphs:
# TEXT_MIN light grey pixels or more off the background.
FLAT_SHARE = 0.98
FLAT_TOL = 2
NIGHT = (26, 29, 36)  # ADR 0040, 0070: the console's colour 0, the greeter's background
NIGHT_TOL = 4
TEXT_MIN = 3
# A console's glyphs are strokes a pixel or two wide, so no sample of the
# STEP grid has light samples on all four sides. A light sample that has is
# inside a drawn panel (the desktop's bar, a pill hundreds of pixels wide),
# and every light sample joined to it is that panel, not text.
# The kinds no frame of ADR 0041's handoff may be: what is on the screen
# when nobody hands the picture on.
NOT_HELD = ("black", "night", "text", "blank")
# The kinds the login screen is: the Simurgh with its field (ADR 0072), or
# a light screen, as the Porcelain login screen was before it.
LOGIN = ("greeter", "light")
# ADR 0181: the screens that are the login screen's picture: the Simurgh
# on the night (the login screen, the frame it leaves, the desktop's cover).
PICTURE = ("greeter", "field", "splash")
# ADR 0180: what may stand on the screen from the kernel's first night to
# the login screen on a boot with no boot screen.
QUIET_KINDS = ("night", "black", "modeset")
READY = "E2E-GREETER-READY"
SHOWN = "E2E-DESKTOP-SHOWN"
TYPED = "typed"
STEP = 8  # every 8th pixel each way: 16,000 of a 1280x800 screen
MAX_GAP = 0.75
# ADR 0074: the login screen's background is Zafaran night; nothing from
# the password to the desktop may be darker (mean luminance), and the
# cross-fade to the desktop only grows lighter.
DARK_TOL = 3
MONO_TOL = 2
DARK = 60  # a mean luminance under this is the night with the bird on it
LIGHT = 170  # the desktop (the theme's base)
HEADER = "seconds\tkind\tblack\tmean\tpng"
# ADR 0211 fix: the desktop is the default theme's base, which may be dark
# (Night, #14171D, luminance 22, darker than the login screen's night). A
# dark desktop is reached when the screen's mean is within DESK_TOL of it.
DESK_TOL = 6
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def _hex(text):
    text = text.strip().strip('"').lstrip("#")
    return tuple(int(text[i : i + 2], 16) for i in (0, 2, 4))


def _default_theme_file():
    with open(os.path.join(ROOT, "config", "system.example.toml"), encoding="utf-8") as f:
        for line in f:
            if line.startswith("theme") and "=" in line:
                theme = line.split("=", 1)[1].split("#")[0].strip().strip('"')
                return os.path.join(ROOT, "themes", theme, "colors.toml")
    return None


def desktop_picture():
    """ADR 0231: does the desktop end on a picture over its colour?

    HANDOFF_DESKTOP_PICTURE (1 or 0), else whether the default theme names
    its wallpaper. The colour is still the desktop's first frame; the
    picture comes over it once decoded, lighter than the login screen
    with its bird (a photograph of the day's sky, not the night)."""
    env = os.environ.get("HANDOFF_DESKTOP_PICTURE")
    if env is not None:
        return env == "1"
    if os.environ.get("HANDOFF_DESKTOP_BASE"):
        return False
    # ADR 0283: a theme's picture is the first in its folder's wallpapers/,
    # else one its colors.toml names.
    try:
        colors = _default_theme_file()
        pictures = os.path.join(os.path.dirname(colors), "wallpapers")
        if os.path.isdir(pictures) and any(n.endswith(".jpg") for n in os.listdir(pictures)):
            return True
        with open(colors, encoding="utf-8") as f:
            return any(re.match(r'\s*wallpaper\s*=\s*"[^"]+"', line) for line in f)
    except (OSError, TypeError):
        return False


def desktop_base():
    """The desktop's colour: HANDOFF_DESKTOP_BASE (#rrggbb), else the default theme's base."""
    env = os.environ.get("HANDOFF_DESKTOP_BASE")
    if env:
        return _hex(env)
    theme = None
    try:
        with open(os.path.join(ROOT, "config", "system.example.toml"), encoding="utf-8") as f:
            for line in f:
                if line.startswith("theme") and "=" in line:
                    theme = line.split("=", 1)[1].split("#")[0].strip().strip('"')
                    break
        with open(os.path.join(ROOT, "themes", theme, "colors.toml"), encoding="utf-8") as f:
            for line in f:
                found = re.match(r'\s*base\s*=\s*"(#[0-9A-Fa-f]{6})"', line)
                if found:
                    return _hex(found.group(1))
    except (OSError, TypeError, ValueError):
        pass
    return (245, 242, 235)


def lum(p):
    return (299 * p[0] + 587 * p[1] + 114 * p[2]) // 1000


def read_ppm(data):
    """QEMU's screendump in PPM (P6, 8 bits): (width, height, rgb bytes)."""
    if data[:2] != b"P6":
        raise ValueError("not a P6 PPM")
    fields, pos = [], 2
    while len(fields) < 3:
        while data[pos : pos + 1].isspace():
            pos += 1
        if data[pos : pos + 1] == b"#":
            pos = data.index(b"\n", pos) + 1
            continue
        start = pos
        while not data[pos : pos + 1].isspace():
            pos += 1
        fields.append(int(data[start:pos]))
    width, height, maxval = fields
    if maxval != 255:
        raise ValueError(f"PPM with maxval {maxval}")
    pixels = data[pos + 1 :]
    if len(pixels) < width * height * 3:
        raise ValueError("PPM shorter than its size")
    return width, height, pixels


def is_glyph(c):
    """A light grey pixel, as a console's glyphs are."""
    return max(c) - min(c) <= 16 and min(c) >= 90


def panels(light):
    """The light samples (grid points) that belong to a solid light area:
    every one joined, side by side, to a sample whose four neighbours are
    all light. A console's text has none."""
    seeds = [p for p in light if all(q in light for q in ((p[0] - 1, p[1]), (p[0] + 1, p[1]), (p[0], p[1] - 1), (p[0], p[1] + 1)))]
    seen = set(seeds)
    todo = list(seeds)
    while todo:
        x, y = todo.pop()
        for q in ((x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)):
            if q in light and q not in seen:
                seen.add(q)
                todo.append(q)
    return seen


def flat_of(colours, n):
    """(commonest colour, light grey pixels off it) when FLAT_SHARE of the
    n pixels counted in colours are within FLAT_TOL of the commonest; None
    when the screen is not one flat colour."""
    top = max(colours, key=colours.get)
    near = glyphs = 0
    for c, k in colours.items():
        if max(abs(c[j] - top[j]) for j in range(3)) <= FLAT_TOL:
            near += k
        elif is_glyph(c):
            glyphs += k
    if near < FLAT_SHARE * n:
        return None
    return top, glyphs


def rgb332(v):
    """The colour of byte v through OVMF's palette for QEMU's standard VGA
    (QemuVideoDxe: red and green in 8 steps, blue in 4)."""
    return ((v >> 5) * 32, ((v >> 2) & 7) * 32, (v & 3) * 64)


# ADR 0183: the night's pixel in video memory (XRGB8888, little-endian),
# byte by byte, as the legacy 256-colour path shows each byte.
NIGHT_BYTES = (NIGHT[2], NIGHT[1], NIGHT[0], 0)
NIGHT_VBE_OFF = tuple(rgb332(v) for v in NIGHT_BYTES)


def night_vbe_off(width, height, rgb):
    """True when the screen is the night's bytes drawn through QEMU's
    legacy VGA path, 256 colours with each pixel doubled: every pixel of
    nine rows across the screen is NIGHT_VBE_OFF[(x + shift) // 2 % 4]
    for one shift per row. What QEMU shows while bochs-drm has VBE off to
    set a mode over the console's night (ADR 0183)."""
    if width < 16 or height < 9:
        return False
    for y in [height * k // 9 for k in range(9)]:
        row = rgb[y * width * 3 : (y + 1) * width * 3]
        px = [tuple(row[x * 3 : x * 3 + 3]) for x in range(width)]
        if not any(all(c == NIGHT_VBE_OFF[(x + shift) // 2 % 4] for x, c in enumerate(px)) for shift in range(8)):
            return False
    return True


def kind_of(width, height, rgb):
    """(kind, black share, mean rgb) of a screen given as rgb bytes."""

    def px(x, y):
        i = (y * width + x) * 3
        return rgb[i : i + 3]

    n = black = 0
    sums = [0, 0, 0]
    colours = {}
    light = set()
    for gy, y in enumerate(range(STEP // 2, height, STEP)):
        row = y * width * 3
        for gx, x in enumerate(range(STEP // 2, width, STEP)):
            i = row + x * 3
            r, g, b = rgb[i], rgb[i + 1], rgb[i + 2]
            if is_glyph((r, g, b)):
                light.add((gx, gy))
            n += 1
            sums[0] += r
            sums[1] += g
            sums[2] += b
            c = (r, g, b)
            colours[c] = colours.get(c, 0) + 1
            if r <= BLACK_MAX and g <= BLACK_MAX and b <= BLACK_MAX:
                black += 1
    if not n:
        return "other", 0.0, (0, 0, 0)
    share = black / n
    mean = tuple(s // n for s in sums)
    flat = flat_of(colours, n)
    if share >= BLACK_SHARE:
        kind = "black"
    elif set(colours) <= set(NIGHT_VBE_OFF) and night_vbe_off(width, height, rgb):
        kind = "modeset"
    elif shows_boot_screen(width, height, px):
        kind = "field" if login_field(width, height, px) == "field" else "splash"
    elif flat is not None and lum(flat[0]) < 60:
        top, glyphs = flat
        if glyphs >= TEXT_MIN:
            glyphs = len(light - panels(light))
        if glyphs >= TEXT_MIN:
            kind = "text"
        elif max(abs(top[k] - NIGHT[k]) for k in range(3)) <= NIGHT_TOL:
            kind = "night"
        else:
            kind = "blank"
    elif lum(mean) >= 170:
        kind = "light"
    elif lum(mean) < 60:
        kind = "dark"
    else:
        kind = "other"
    return kind, share, mean


def write_png(path, width, height, rgb):
    """rgb bytes as an 8-bit RGB PNG (filter 0), standard library only."""
    import struct

    stride = width * 3
    raw = b"".join(b"\x00" + rgb[y * stride : (y + 1) * stride] for y in range(height))

    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body) & 0xFFFFFFFF)

    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n")
        f.write(chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)))
        f.write(chunk(b"IDAT", zlib.compress(raw, 3)))
        f.write(chunk(b"IEND", b""))


class Watcher:
    """The screens of one boot, as qmp_shots.py takes them: tick() asks
    QEMU for one, sorts it and writes its line; keep() decides which are
    kept as PNG. Each line of `marks` seen in the serial log is written as
    "# LINE at SECONDS"; note() writes one the caller saw itself (the
    password typed). Ends `tail` seconds after `until` appears in the
    serial log, or `limit` seconds after the last mark when it never does
    (with no mark yet there is no limit: the boot screen and a passphrase
    asked on it take their time)."""

    MAX_KEPT = 80

    def __init__(self, tsv, shots, prefix, log, until, every, marks=(), tail=0.0, limit=None):
        self.tsv = open(tsv, "w", encoding="ascii")
        self.tsv.write(HEADER + "\n")
        self.tsv.flush()
        self.shots, self.prefix, self.log, self.until = shots, prefix, log, until.encode()
        self.every = every
        self.tmp = os.path.join(shots, f".{prefix}.watch.ppm")
        self.done = False
        self.prev = None  # (seconds, kind, width, height, rgb, kept)
        self.kept = 0
        self.log_pos, self.log_tail = 0, b""
        self.marks = [m.encode() for m in marks if m and m != until]
        self.seen = set()
        self.tail, self.limit = tail, limit
        self.end_at = None  # when `until` was seen: the watch ends `tail` later
        self.last_mark = None

    def _new_lines(self):
        """The marks (and `until`) first seen in the log since the last
        call, in the order they appear there."""
        try:
            with open(self.log, "rb") as f:
                f.seek(self.log_pos)
                new = f.read()
        except OSError:
            return []
        self.log_pos += len(new)
        text = self.log_tail + new
        keep = max(len(m) for m in self.marks + [self.until])
        self.log_tail = text[-keep:]
        found = []
        for m in self.marks + [self.until]:
            if m not in self.seen and m in text:
                found.append((text.index(m), m))
        return [m for _, m in sorted(found)]

    def note(self, what, seconds):
        if self.done:
            return
        # The TSV keeps milliseconds: the mark is the time as written, so
        # the limit below is measured on the same numbers a reader of the
        # TSV sees (an unrounded 0.30005 s can read as 0.29999... s).
        seconds = round(seconds, 3)
        self.tsv.write(f"# {what} at {seconds:.3f}\n")
        self.tsv.flush()
        self.last_mark = seconds

    def _keep(self, seconds, kind, width, height, rgb):
        if self.kept >= self.MAX_KEPT:
            return "-"
        name = f"{self.prefix}-handoff-{seconds:08.3f}s-{kind}.png"
        write_png(os.path.join(self.shots, name), width, height, rgb)
        self.kept += 1
        return name

    def take_marks(self, seconds):
        """Writes the marks that came since the last look; True when the
        watch is over (stopped here)."""
        if self.done:
            return True
        for m in self._new_lines():
            self.seen.add(m)
            self.note(m.decode(), seconds)
            if m == self.until:
                self.end_at = seconds + self.tail
        if self.end_at is not None and seconds >= self.end_at:
            self.stop()
            return True
        if self.end_at is None and self.limit is not None and self.last_mark is not None and round(seconds, 3) - self.last_mark > self.limit:
            self.note(f"watch limit, {self.until.decode()} not seen", seconds)
            self.stop()
            return True
        return False

    def tick(self, call, seconds):
        if self.take_marks(seconds):
            return
        r = call({"execute": "screendump", "arguments": {"filename": self.tmp, "format": "ppm"}})
        if "return" not in r:
            return
        try:
            with open(self.tmp, "rb") as f:
                width, height, rgb = read_ppm(f.read())
        except (OSError, ValueError):
            return
        kind, share, mean = kind_of(width, height, rgb)
        png = "-"
        prev = self.prev
        if prev is None or kind != prev[1] or kind == "black":
            if prev is not None and not prev[5] and kind != prev[1]:
                # The screen just before the change, kept late (its line
                # is already written; the PNG's name says its time).
                self._keep(prev[0], prev[1], prev[2], prev[3], prev[4])
            png = self._keep(seconds, kind, width, height, rgb)
        self.tsv.write(f"{seconds:.3f}\t{kind}\t{share:.4f}\t{mean[0]},{mean[1]},{mean[2]}\t{png}\n")
        self.tsv.flush()
        self.prev = (seconds, kind, width, height, rgb, png != "-")

    def stop(self):
        if not self.done:
            self.done = True
            self.tsv.close()
            try:
                os.remove(self.tmp)
            except OSError:
                pass


def judge(rows, until):
    """rows: [(seconds, kind)], in order. (ok, what was found)."""
    if not rows:
        return False, "no screen was taken"
    splash = [i for i, (_, k) in enumerate(rows) if k == "splash"]
    if not splash:
        return False, f"the boot screen was never seen ({len(rows)} screens)"
    first = splash[0]
    light = [i for i in range(first, len(rows)) if rows[i][1] in LOGIN]
    if not light:
        return False, f"the login screen was never seen after the boot screen ({len(rows) - first} screens after {rows[first][0]:.1f} s)"
    risen = light[0]
    last_splash = max(i for i in splash if i < risen)
    black = [rows[i][0] for i in range(first, len(rows)) if rows[i][1] == "black"]
    gaps = [rows[i + 1][0] - rows[i][0] for i in range(last_splash, risen)]
    widest = max(gaps) if gaps else 0.0
    kinds = []
    for i in range(last_splash, risen + 1):
        if not kinds or kinds[-1] != rows[i][1]:
            kinds.append(rows[i][1])
    found = (
        f"boot screen {rows[first][0]:.2f}-{rows[last_splash][0]:.2f} s, login screen risen {rows[risen][0]:.2f} s; "
        f"between: {' -> '.join(kinds)}; {risen - last_splash - 1} screens, widest gap {widest:.2f} s"
        + (f", median {statistics.median(gaps):.2f} s" if gaps else "")
        + (f"; watched until {until}" if until else "")
    )
    if black:
        shown = ", ".join(f"{t:.2f}" for t in black[:10])
        return False, f"{len(black)} black screen(s) after the boot screen, at {shown} s; {found}"
    if widest > MAX_GAP:
        return False, f"not watched closely enough to tell (a gap of {widest:.2f} s, at most {MAX_GAP} s); {found}"
    return True, found


def read_tsv(path):
    """(rows, marks): rows [(seconds, kind)] in order; marks [(line,
    seconds, rows before it)] from the "# LINE at SECONDS" lines."""
    rows, marks = [], []
    with open(path, encoding="ascii") as f:
        for line in f:
            line = line.rstrip("\n")
            if not line or line == HEADER:
                continue
            if line.startswith("#"):
                text = line[1:].strip()
                name, _, at = text.rpartition(" at ")
                try:
                    marks.append((name, float(at), len(rows)))
                except ValueError:
                    marks.append((text, rows[-1][0] if rows else 0.0, len(rows)))
                continue
            fields = line.split("\t")
            rows.append((float(fields[0]), fields[1]))
    return name_fields(rows, marks), marks


def name_fields(rows, marks):
    """The "field" rows named by when they were on the screen (the kinds'
    list above): rows [(seconds, kind, ...)] with each "field" made
    "greeter" or "splash", in place of the pixels that no longer say which
    (ADR 0072, 2026-12-10: no lock and no eye on either). The guest says
    E2E-GREETER-READY on the serial line once its login screen is up
    (iso-guest.sh, dual-guest.sh, gpu-guest.sh, bench-guest.sh), after the
    disk was opened, so the run of fields on the screen then is the login
    screen, and so is every field after it; the passphrase's field was
    over before the boot reached the guest."""
    ready = mark(marks, READY)
    if ready is None:
        return rows
    first = ready[1]
    while first > 0 and rows[first - 1][1] == "field":
        first -= 1
    out = []
    for i, row in enumerate(rows):
        if row[1] == "field":
            row = (row[0], "greeter" if i >= first else "splash") + tuple(row[2:])
        out.append(row)
    return out


def mark(marks, name):
    """The first mark named `name`: (seconds, rows before it), or None."""
    for m in marks:
        if m[0] == name:
            return m[1], m[2]
    return None


def until_greeter(rows, marks):
    """ADR 0040's part of a watch: the screens up to E2E-GREETER-READY, and
    what ended it, as judge() takes them. A TSV with no such mark (one
    watched up to it only, as before ADR 0041) is all of it."""
    ready = mark(marks, READY)
    if ready is not None:
        return rows[: ready[1]], f"{READY} at {ready[0]:.3f}"
    last = marks[-1] if marks else None
    return rows, (f"{last[0]} at {last[1]:.3f}" if last else "")


def _not_held(span):
    """'night x8 (9.10-9.80 s), blank x2 (9.90-10.00 s)' for the frames of
    span [(seconds, kind)] that are not held; '' when there are none."""
    by = {}
    for t, k in span:
        if k in NOT_HELD:
            by.setdefault(k, []).append(t)
    return ", ".join(f"{k} x{len(ts)} ({min(ts):.2f}-{max(ts):.2f} s)" for k, ts in sorted(by.items(), key=lambda kv: kv[1][0]))


def _kinds(span):
    """'night x15 (39.64-41.49 s), dark x1 (41.62-41.62 s)' for every
    frame of span [(seconds, kind)], by kind in the order first seen."""
    by = {}
    for t, k in span:
        by.setdefault(k, []).append(t)
    return ", ".join(f"{k} x{len(ts)} ({min(ts):.2f}-{max(ts):.2f} s)" for k, ts in by.items())


def _path(span):
    kinds = []
    for _, k in span:
        if not kinds or kinds[-1] != k:
            kinds.append(k)
    return " -> ".join(kinds)


def _widest(times):
    gaps = [b - a for a, b in zip(times, times[1:])]
    return max(gaps) if gaps else 0.0


def judge_nosplash(rows, marks):
    """ADR 0180: (ok, what was found) for a boot with no boot screen."""
    if not rows:
        return False, "no screen was taken"
    # The login screen: the first greeter (a light screen before the
    # kernel's night is the firmware's).
    greeter = [i for i, (_, k) in enumerate(rows) if k == "greeter"]
    night0 = next((i for i, (_, k) in enumerate(rows) if k == "night"), None)
    login = [i for i, (_, k) in enumerate(rows) if k in LOGIN and (night0 is not None and i > night0 or k == "greeter")]
    if not login:
        return False, f"the login screen was never seen ({len(rows)} screens, {_path(rows)})"
    risen = min(login + greeter)
    problems, found = [], []
    shown = [t for t, k in rows[:risen] if k in ("splash", "field")]
    if shown:
        problems.append(f"the boot screen was shown before the login screen: x{len(shown)} ({min(shown):.2f}-{max(shown):.2f} s)")
    nights = [i for i in range(risen) if rows[i][1] == "night"]
    if not nights:
        problems.append(f"the kernel's night was never seen before the login screen ({_path(rows[: risen + 1])})")
        first = 0
    else:
        first = nights[0]
        rise = risen
        while rise > first and rows[rise - 1][1] == "dark":
            rise -= 1
        bad = {}
        for t, k in rows[first:rise]:
            if k not in QUIET_KINDS:
                bad.setdefault(k, []).append(t)
        if bad:
            problems.append(
                "between the night and the login screen: "
                + ", ".join(f"{k} x{len(ts)} ({min(ts):.2f}-{max(ts):.2f} s)" for k, ts in sorted(bad.items(), key=lambda kv: kv[1][0]))
            )
        widest = _widest([t for t, _ in rows[first : risen + 1]])
        if widest > MAX_GAP:
            problems.append(f"not watched closely enough (a gap of {widest:.2f} s, at most {MAX_GAP} s)")
        found.append(
            f"the night from {rows[first][0]:.2f} s, login screen {rows[risen][0]:.2f} s: "
            f"{_path(rows[first : risen + 1])}, widest gap {widest:.2f} s"
        )
    if first > 0:
        found.insert(0, f"firmware 0-{rows[first][0]:.2f} s: {_path(rows[:first])}")
    what = "; ".join(found)
    if problems:
        return False, "; ".join(problems) + (f" | {what}" if what else "")
    return True, what


def judge_held(rows, marks, boot_screen=True):
    """ADR 0041: (held, what was found), both spans; with boot_screen
    False (ADR 0180, a boot with none) the second span alone."""
    problems, found = [], []
    if not rows:
        return False, "no screen was taken"
    # From the boot screen to the login screen.
    splash = [i for i, (_, k) in enumerate(rows) if k == "splash"]
    if not boot_screen:
        found.append("no boot screen (ADR 0180): boot -> login screen is --nosplash's")
    elif not splash:
        return False, f"the boot screen was never seen ({len(rows)} screens)"
    first = splash[0] if splash else 0
    light = [i for i in range(first, len(rows)) if rows[i][1] in LOGIN]
    if boot_screen and not light:
        problems.append("boot screen -> login screen: the login screen was never seen after the boot screen")
    elif boot_screen:
        risen = light[0]
        last_splash = max(i for i in splash if i < risen)
        span = rows[first : risen + 1]
        widest = _widest([t for t, _ in rows[last_splash : risen + 1]])
        bad = _not_held(span)
        found.append(
            f"boot screen {rows[first][0]:.2f}-{rows[last_splash][0]:.2f} s to login screen {rows[risen][0]:.2f} s: "
            f"{_path(rows[last_splash : risen + 1])}, widest gap {widest:.2f} s"
        )
        if bad:
            problems.append(f"boot screen -> login screen: {bad}")
        if widest > MAX_GAP:
            problems.append(f"boot screen -> login screen: not watched closely enough (a gap of {widest:.2f} s, at most {MAX_GAP} s)")
    # From the password to the desktop.
    typed = mark(marks, TYPED)
    shown = mark(marks, SHOWN)
    if typed is None:
        problems.append("password -> desktop: the password was never typed while the screen was watched")
    elif shown is None:
        problems.append(f"password -> desktop: {SHOWN} never came (the watch ended at {rows[-1][0]:.2f} s)")
    else:
        span = [r for r in rows if r[0] >= typed[0]]
        if not span:
            problems.append("password -> desktop: no screen was taken after the password")
        else:
            widest = _widest([typed[0]] + [t for t, _ in span])
            bad = _not_held(span)
            found.append(
                f"password {typed[0]:.2f} s to desktop {shown[0]:.2f} s (watched to {span[-1][0]:.2f} s): "
                f"{_path(span)}, {len(span)} screens, widest gap {widest:.2f} s"
            )
            if bad:
                problems.append(f"password -> desktop: {bad}")
            if span[-1][1] != "light":
                problems.append(f"password -> desktop: the last screen is {span[-1][1]}, not the desktop")
            if widest > MAX_GAP:
                problems.append(f"password -> desktop: not watched closely enough (a gap of {widest:.2f} s, at most {MAX_GAP} s)")
    what = "; ".join(found)
    if problems:
        return False, "; ".join(problems) + (f" | {what}" if what else "")
    return True, what


def judge_boot(rows, first_light_max=10.0, handover_max=1.5, pngs=None):
    """ADR 0070: (ok, what was found) for rows [(seconds, kind)] of a boot
    watched from power-on. Everything seen wrong fails first, gap or no
    gap: no Simurgh, first light late, a black frame, the installer not
    reached, the Simurgh gone more than handover_max before the installer.
    Only then is ok None, when two screens were more than MAX_GAP apart:
    it cannot tell (ADR 0151). pngs, when given, names the PNG kept of
    each row ("-" for none), for the message."""
    if not rows:
        return False, "no screen was taken"

    def at(i):
        name = pngs[i] if pngs and pngs[i] != "-" else ""
        return f"{rows[i][0]:.2f} s" + (f", {name}" if name else "")

    path = []
    for i, (_, k) in enumerate(rows):
        if not path or rows[path[-1]][1] != k:
            path.append(i)
    shown = " -> ".join(f"{rows[i][1]} ({at(i)})" for i in path)
    kinds = [k for _, k in rows]
    if "splash" not in kinds:
        return False, f"the boot screen never showed ({len(rows)} screens): {shown}"
    first = kinds.index("splash")
    if rows[first][0] > first_light_max:
        return False, f"the Simurgh first showed at {rows[first][0]:.2f} s, later than {first_light_max:g} s: {shown}"
    black = [i for i in range(first, len(rows)) if kinds[i] == "black"]
    if black:
        return False, f"black after the boot screen at {', '.join(at(i) for i in black[:10])}; {shown}"
    # The installer's first screen: the first that is not the Simurgh, its
    # night or black once the Simurgh is gone for good. A screen of
    # another kind with the Simurgh back after it (a torn frame as the GPU
    # driver takes the screen) is not the installer.
    last = max(i for i in range(first, len(rows)) if kinds[i] == "splash")
    installer = next((i for i in range(last, len(rows)) if kinds[i] not in ("splash", "night", "black")), None)
    if installer is None:
        return False, f"the installer was not reached (the last screen is {kinds[-1]}): {shown}"
    gaps = [i for i in range(first, installer) if kinds[i] != "splash"]
    early = [i for i in gaps if rows[installer][0] - rows[i][0] > handover_max]
    if early:
        i = early[0]
        return False, (
            f"the Simurgh left the screen at {at(i)} ({kinds[i]}), "
            f"{rows[installer][0] - rows[i][0]:.2f} s before the installer ({at(installer)}); {shown}"
        )
    if kinds[-1] in ("splash", "black"):
        return False, f"the installer was not reached (the last screen is {kinds[-1]}): {shown}"
    widest = _widest([t for t, _ in rows[first : installer + 1]])
    if widest > MAX_GAP:
        # Not a failure and not a pass (ADR 0151): None, falsy for callers
        # that only ask whether it passed.
        return None, f"not watched closely enough to tell (a gap of {widest:.2f} s, at most {MAX_GAP} s); {shown}"
    night = rows[installer][0] - rows[gaps[0]][0] if gaps else 0.0
    return True, (
        f"{len(rows)} screens, widest gap {widest:.2f} s: the Simurgh from {rows[first][0]:.2f} s to "
        f"{rows[installer - 1][0]:.2f} s, the installer at {rows[installer][0]:.2f} s after {night:.2f} s of night; {shown}"
    )


def read_pngs(path):
    """The png column of a watch's TSV, one per row read_tsv() gives."""
    out = []
    with open(path, encoding="ascii") as f:
        for line in f:
            line = line.rstrip("\n")
            if not line or line == HEADER or line.startswith("#"):
                continue
            fields = line.split("\t")
            out.append(fields[4] if len(fields) > 4 else "-")
    return out


def read_tsv_means(path):
    """rows [(seconds, kind, mean rgb)] and marks, as read_tsv."""
    rows, marks = [], []
    with open(path, encoding="ascii") as f:
        for line in f:
            line = line.rstrip("\n")
            if not line or line == HEADER:
                continue
            if line.startswith("#"):
                text = line[1:].strip()
                name, _, at = text.rpartition(" at ")
                try:
                    marks.append((name, float(at), len(rows)))
                except ValueError:
                    marks.append((text, rows[-1][0] if rows else 0.0, len(rows)))
                continue
            fields = line.split("\t")
            mean = tuple(int(v) for v in fields[3].split(",")) if len(fields) > 3 and fields[3].count(",") == 2 else (0, 0, 0)
            rows.append((float(fields[0]), fields[1], mean))
    return name_fields(rows, marks), marks


def judge_login(rows, marks):
    """ADR 0074: (ok, what was found) for the password -> desktop span."""
    typed = mark(marks, TYPED)
    shown = mark(marks, SHOWN)
    if typed is None:
        return False, "the password was never typed while the screen was watched"
    if shown is None:
        return False, f"{SHOWN} never came (the watch ended at {rows[-1][0]:.2f} s)" if rows else "no screen was taken"
    span = [r for r in rows if r[0] >= typed[0]]
    if not span:
        return False, "no screen was taken after the password"
    desk = lum(desktop_base())
    light_desk = desk >= LIGHT
    floor = min(lum(NIGHT), desk) - DARK_TOL
    lums = [lum(m) for _, _, m in span]

    picture = desktop_picture()

    def at_desk(v):
        if picture and v >= DARK:
            return True
        return v >= LIGHT if light_desk else abs(v - desk) <= DESK_TOL

    problems = []
    # ADR 0181: the login screen's picture from Return until the cover's
    # fade begins (the last screen that shows the Simurgh): every screen
    # shows the bird, never the night or black alone, nor the desktop's
    # pieces on the night before the cover.
    birds = [i for i, (_, k, _) in enumerate(span) if k in PICTURE]
    if not birds:
        problems.append("the Simurgh is never on the screen after the password (no login screen's picture, no cover)")
    else:
        gone = [i for i in range(birds[-1] + 1) if span[i][1] not in PICTURE]
        if gone:
            near = [i for i in gone if span[i][1] in NOT_HELD]
            back = next(j for j in birds if j > gone[0])
            problems.append(
                f"the picture is gone before the desktop: {len(gone)} screen(s) without the Simurgh, "
                f"{len(near)} of them black or near-black ({_kinds([(span[i][0], span[i][1]) for i in gone])}); "
                f"the bird gone at {span[gone[0]][0]:.2f} s, back {span[back][0] - span[gone[0]][0]:.2f} s later"
            )
    bad = [(t, k) for t, k, _ in span if k in ("black", "text")]
    if bad:
        problems.append("not the login screen's picture: " + _not_held(bad))
    darker = [(t, lum(m)) for t, _, m in span if lum(m) < floor]
    if darker:
        problems.append(
            f"{len(darker)} screen(s) darker than the login screen's background (luminance under {floor}): "
            + ", ".join(f"{t:.2f} s ({v})" for t, v in darker[:8])
        )
    dark = [i for i, v in enumerate(lums) if v < DARK]
    last_dark = dark[-1] if dark else -1
    flash = [span[i][0] for i in range(0, max(last_dark, 0)) if lums[i] >= DARK]
    if flash:
        problems.append("a light screen before the last dark one (a flash between the login screen and its cover): " + ", ".join(f"{t:.2f} s" for t in flash[:8]))
    back = [span[i + 1][0] for i in range(max(last_dark, 0), len(span) - 1) if lums[i + 1] < lums[i] - MONO_TOL]
    if back:
        problems.append("the cross-fade to the desktop is not monotonic (darker again at " + ", ".join(f"{t:.2f}" for t in back[:8]) + " s)")
    if not at_desk(lums[-1]):
        problems.append(f"the last screen is not the desktop (luminance {lums[-1]}, the desktop's {desk})")
    widest = _widest([typed[0]] + [t for t, _, _ in span])
    if widest > MAX_GAP:
        problems.append(f"not watched closely enough (a gap of {widest:.2f} s, at most {MAX_GAP} s)")
    after = birds[-1] + 1 if birds else 0
    first_light = next((span[i][0] for i, v in enumerate(lums) if i >= after and at_desk(v)), None)
    fade = [lums[i] for i in range(max(last_dark, 0), len(span)) if not at_desk(lums[i])]
    what = (
        f"password {typed[0]:.2f} s, desktop first seen "
        + (f"{first_light - typed[0]:.2f} s later" if first_light is not None else "never")
        + f", complete ({SHOWN}) {shown[0] - typed[0]:.2f} s later; {len(span)} screens, darkest luminance {min(lums)} "
        + f"(floor {floor}), cross-fade {' -> '.join(str(v) for v in fade + [lums[-1]])}, widest gap {widest:.2f} s"
    )
    if problems:
        return False, "; ".join(problems) + " | " + what
    return True, what


def kind_of_png(path):
    """kind_of for a PNG on disk (check_handoff.py --kind PNG...)."""
    from check_shot_edge import read_png

    width, height, bpp, rows = read_png(path)
    rgb = b"".join(bytes(r[x * bpp : x * bpp + 3]) for r in rows for x in range(width)) if bpp == 4 else b"".join(rows)
    return kind_of(width, height, rgb)


def main():
    if len(sys.argv) >= 3 and sys.argv[1] == "--kind":
        for path in sys.argv[2:]:
            try:
                kind, share, mean = kind_of_png(path)
            except (OSError, ValueError, zlib.error) as e:
                print(f"{path}: {e}", file=sys.stderr)
                return 2
            print(f"{os.path.basename(path)}\t{kind}\t{share:.4f}\t{mean[0]},{mean[1]},{mean[2]}")
        return 0
    if 3 <= len(sys.argv) <= 5 and sys.argv[1] == "--boot":
        try:
            rows, _marks = read_tsv(sys.argv[2])
            pngs = read_pngs(sys.argv[2])
            limits = [float(a) for a in sys.argv[3:5]]
        except (OSError, ValueError, IndexError) as e:
            print(f"{sys.argv[2]}: {e}", file=sys.stderr)
            return 2
        ok, what = judge_boot(rows, *limits, pngs=pngs)
        print(what)
        if ok is None:
            return 3
        return 0 if ok else 1
    if len(sys.argv) == 3 and sys.argv[1] == "--nosplash":
        try:
            rows, marks = read_tsv(sys.argv[2])
        except (OSError, ValueError, IndexError) as e:
            print(f"{sys.argv[2]}: {e}", file=sys.stderr)
            return 2
        ok, what = judge_nosplash(rows, marks)
        print(f"{'straight to the login screen' if ok else 'NOT straight to the login screen'}: {what}")
        return 0 if ok else 1
    if len(sys.argv) == 3 and sys.argv[1] in ("--held", "--held-from-login"):
        try:
            rows, marks = read_tsv(sys.argv[2])
        except (OSError, ValueError, IndexError) as e:
            print(f"{sys.argv[2]}: {e}", file=sys.stderr)
            return 2
        held, what = judge_held(rows, marks, boot_screen=sys.argv[1] == "--held")
        print(f"{'held' if held else 'NOT held'}: {what}")
        return 0 if held else 1
    if len(sys.argv) == 3 and sys.argv[1] == "--login":
        try:
            rows, marks = read_tsv_means(sys.argv[2])
        except (OSError, ValueError, IndexError) as e:
            print(f"{sys.argv[2]}: {e}", file=sys.stderr)
            return 2
        ok, what = judge_login(rows, marks)
        print(f"{'one picture' if ok else 'NOT one picture'}: {what}")
        return 0 if ok else 1
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        rows, marks = read_tsv(sys.argv[1])
    except (OSError, ValueError, IndexError) as e:
        print(f"{sys.argv[1]}: {e}", file=sys.stderr)
        return 2
    ok, what = judge(*until_greeter(rows, marks))
    print(f"{'no black frame' if ok else 'NOT as expected'}: {what}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
