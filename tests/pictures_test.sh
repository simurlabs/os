#!/usr/bin/env bash
# simurvan:lane arch
# A theme's pictures, made and checked sharp (ADR 0422), tools/pictures.py:
#  - every built-in wallpaper holds the rules all pictures hold (a JPEG
#    of 8 bits in YCbCr, 16:9, 3840 x 2160 to 6144 wide, at most 4 MiB,
#    <n>-<name>.jpg; tests/repo_hygiene_test.sh lets wallpapers past its
#    1 MiB for that),
#    and every one but the seven from before the bar, unchanged byte for
#    byte (BEFORE_BAR, by SHA-256), the bar: a new picture at one of their
#    paths is held to it; every entry of a wallpapers folder is checked,
#    hidden files and folders too; a damaged header is a fault, not a
#    crash, and the check goes on;
#  - the quality read from a JPEG's luminance table is libjpeg's own, at
#    every quality;
#  - a new or changed picture is held to the bar: quality 92 or more,
#    4:4:4; --changed BASE holds exactly the wallpapers
#    added or changed since BASE to it, a name git quotes or with a space too;
#  - `make` measures a source after its orientation is applied, and never
#    makes a picture larger by plain resizing: too small and
#    no upscaler is a refusal; through an upscaler, 4x with Real-ESRGAN's
#    model; what it writes passes the bar, and its grain is there;
#  - `shot` refuses a screen at a fractional scale and leaves the pointer
#    out.
#
#   tests/pictures_test.sh
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import os, shutil, stat, subprocess, sys, tempfile
root = sys.argv[1]
sys.path.insert(0, os.path.join(root, "tools"))
import pictures as P

fails = []
passed = [0]
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)

def header(w=3840, h=2160, q=94, sampling=(0x11, 0x11, 0x11), precision=8, adobe=None, sof=0xC2):
    """A JPEG's headers up to its first scan: all the check reads."""
    def seg(marker, body):
        return bytes([0xFF, marker]) + (len(body) + 2).to_bytes(2, "big") + body
    out = b"\xff\xd8" + seg(0xE0, b"JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00")
    if adobe is not None:
        out += seg(0xEE, b"Adobe" + bytes([0, 100, 0, 0, 0, 0, adobe]))
    out += seg(0xDB, bytes([0]) + bytes(P.ijg_table(q)))
    comps = b"".join(bytes([k + 1, s, 0]) for k, s in enumerate(sampling))
    out += seg(sof, bytes([precision]) + h.to_bytes(2, "big") + w.to_bytes(2, "big") + bytes([len(sampling)]) + comps)
    out += seg(0xDA, bytes([1, 1, 0, 0, 63, 0]))
    return out + b"\x00" * 16 + b"\xff\xd9"

tmp = tempfile.mkdtemp(prefix="pictures-test-")
def write(name, data):
    p = os.path.join(tmp, name)
    with open(p, "wb") as f:
        f.write(data)
    return p

# ---- the rules every picture holds
walls = P.wallpapers()
ok("every built-in wallpaper holds the rules all pictures hold", bool(walls) and all(P.faults(w) == [] for w in walls))
ok("every built-in wallpaper but the unchanged ones from before passes the bar",
   all(P.faults(w, new=True) == [] for w in walls if not P.before_bar(w)))
ok("every BEFORE_BAR entry is its file byte for byte (a picture made again leaves the list), and none is added",
   all(P.before_bar(os.path.join(root, p)) for p in P.BEFORE_BAR) and len(P.BEFORE_BAR) <= 7)
ok("tools/pictures.py check passes on the built-in wallpapers",
   subprocess.run([sys.executable, os.path.join(root, "tools/pictures.py"), "check"], capture_output=True).returncode == 0)
ok("the quality read from a luminance table is libjpeg's, at every quality 1-100",
   all(P.estimate_quality(P.ijg_table(q)) == q for q in range(1, 101)))
good = write("1-good.jpg", header())
ok("a 4K 16:9 JPEG at quality 94, 4:4:4, passes as a new picture", P.faults(good, new=True) == [])
ok("the largest, 6144 x 3456, passes", P.faults(write("1-six.jpg", header(6144, 3456))) == [])
def says(path, words, new=False):
    return any(words in f for f in P.faults(path, new=new))
ok("smaller than 3840 x 2160 fails", says(write("1-small.jpg", header(1920, 1080)), "smaller than"))
ok("not 16:9 fails", says(write("1-wide.jpg", header(5120, 2160)), "not 16:9"))
ok("wider than 6144 fails", says(write("1-huge.jpg", header(7680, 4320)), "wider than"))
ok("12 bits a sample fails", says(write("1-deep.jpg", header(precision=12)), "12 bits"))
ok("CMYK fails", says(write("1-cmyk.jpg", header(sampling=(0x11,) * 4, adobe=2)), "three colour channels"))
ok("RGB stored without YCbCr fails", says(write("1-rgb.jpg", header(adobe=0)), "three colour channels"))
ok("a name not <n>-<name>.jpg fails", says(write("Dawn.jpg", header()), "its name"))
ok("a PNG is not read as a JPEG", says(write("1-png.jpg", b"\x89PNG\r\n\x1a\n" + b"\x00" * 64), "cannot be read"))
cut = write("1-cut.jpg", bytes.fromhex("ffd8ffc200040800"))
ok("a frame header cut short is a fault, not a crash", says(cut, "cut short"))
dqt = write("1-dqt.jpg", bytes.fromhex("ffd8ffdb0014") + b"\x00" * 18 + bytes.fromhex("ffd9"))
ok("a quantization table cut short is a fault, not a crash", says(dqt, "cut short"))
r = subprocess.run([sys.executable, os.path.join(root, "tools/pictures.py"), "check", cut, good], capture_output=True, text=True)
ok("one damaged file does not stop the check: the next one is still read", r.returncode == 1 and "ok   " in r.stdout and "1-good.jpg" in r.stdout)

# ---- the bar for a new picture
low = write("1-low.jpg", header(q=86))
ok("quality 86 passes the rules but not the bar", P.faults(low) == [] and says(low, "quality 86", new=True))
half = write("1-half.jpg", header(sampling=(0x22, 0x11, 0x11)))
ok("4:2:0 passes the rules but not the bar", P.faults(half) == [] and says(half, "half resolution", new=True))
fat = write("1-fat.jpg", header() + b"\x00" * (5 * 1024 * 1024))
ok("more than 4 MiB fails, for every picture", says(fat, "MiB"))

# ---- --changed BASE: exactly what was added or changed
repo = os.path.join(tmp, "repo")
os.makedirs(os.path.join(repo, "tools"))
shutil.copy(os.path.join(root, "tools/pictures.py"), os.path.join(repo, "tools/pictures.py"))
os.makedirs(os.path.join(repo, "themes/old/wallpapers"))
os.makedirs(os.path.join(repo, "themes/new/wallpapers"))
shutil.copy(low, os.path.join(repo, "themes/old/wallpapers/1-old.jpg"))
git = ["git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"]
subprocess.run(git + ["init", "-q"], check=True)
subprocess.run(git + ["add", "-A"], check=True)
subprocess.run(git + ["commit", "-qm", "base"], check=True)
chk = [sys.executable, os.path.join(repo, "tools/pictures.py"), "check", "--changed", "HEAD"]
r = subprocess.run(chk, capture_output=True, text=True)
ok("--changed with nothing changed passes, an old quality-86 picture left alone", r.returncode == 0)
shutil.copy(good, os.path.join(repo, "themes/new/wallpapers/1-new.jpg"))
subprocess.run(git + ["add", "-A"], check=True)
subprocess.run(git + ["commit", "-qm", "good"], check=True)
chk[-1] = "HEAD~1"
r = subprocess.run(chk, capture_output=True, text=True)
ok("--changed holds a new picture at the bar, and it passes", r.returncode == 0 and "1-new.jpg" in r.stdout and "1-old.jpg" not in r.stdout)
shutil.copy(half, os.path.join(repo, "themes/new/wallpapers/2-half.jpg"))
subprocess.run(git + ["add", "-A"], check=True)
subprocess.run(git + ["commit", "-qm", "half"], check=True)
r = subprocess.run(chk[:-1] + ["HEAD~1"], capture_output=True, text=True)
ok("--changed fails a new 4:2:0 picture", r.returncode != 0 and "2-half.jpg" in r.stdout)
for odd in ("3-tab\there.jpg", "4-two words.jpg"):
    shutil.copy(good, os.path.join(repo, "themes/new/wallpapers", odd))
subprocess.run(git + ["add", "-A"], check=True)
subprocess.run(git + ["commit", "-qm", "odd names"], check=True)
r = subprocess.run(chk[:-1] + ["HEAD~1"], capture_output=True, text=True)
ok("--changed checks a picture whose name git quotes (a tab) or that has a space, and fails its name",
   r.returncode != 0 and "3-tab\there.jpg: its name" in r.stdout and "4-two words.jpg: its name" in r.stdout)
for odd in ("3-tab\there.jpg", "4-two words.jpg"):
    os.remove(os.path.join(repo, "themes/new/wallpapers", odd))
plain = [sys.executable, os.path.join(repo, "tools/pictures.py"), "check"]
os.remove(os.path.join(repo, "themes/old/wallpapers/1-old.jpg"))
calm = os.path.join(repo, "themes/calm/wallpapers/1-calm.jpg")
os.makedirs(os.path.dirname(calm))
shutil.copy(os.path.join(root, "themes/calm/wallpapers/1-calm.jpg"), calm)
os.remove(os.path.join(repo, "themes/new/wallpapers/2-half.jpg"))
r = subprocess.run(plain, capture_output=True, text=True)
ok("check keeps a picture from before the bar, unchanged, to the rules only", r.returncode == 0 and "1-calm.jpg" in r.stdout)
shutil.copy(half, calm)
r = subprocess.run(plain, capture_output=True, text=True)
ok("check holds a new picture put at a BEFORE_BAR path to the bar, and fails a 4:2:0 one there",
   r.returncode != 0 and "FAIL themes/calm/wallpapers/1-calm.jpg" in r.stdout and "half resolution" in r.stdout)
shutil.copy(os.path.join(root, "themes/calm/wallpapers/1-calm.jpg"), calm)
shutil.copy(good, os.path.join(repo, "themes/new/wallpapers/.backup.jpg"))
r = subprocess.run(plain, capture_output=True, text=True)
ok("check holds a hidden file in a wallpapers folder too, and fails its name", r.returncode != 0 and ".backup.jpg: its name" in r.stdout)
os.remove(os.path.join(repo, "themes/new/wallpapers/.backup.jpg"))
os.makedirs(os.path.join(repo, "themes/new/wallpapers/more"))
r = subprocess.run(plain, capture_output=True, text=True)
ok("check fails a folder inside a wallpapers folder", r.returncode != 0 and "more: cannot be read" in r.stdout)
os.rmdir(os.path.join(repo, "themes/new/wallpapers/more"))

# ---- make
magick = shutil.which("magick")
tool = os.path.join(root, "tools/pictures.py")
if magick:
    src = os.path.join(tmp, "sky.png")
    subprocess.run([magick, "-size", "4000x2250", "gradient:#0b1020-#2a3550", "-depth", "16", src], check=True)
    out = os.path.join(tmp, "1-sky.jpg")
    r = subprocess.run([sys.executable, tool, "make", src, out], capture_output=True, text=True)
    ok("make writes a wallpaper that passes the bar", r.returncode == 0 and os.path.isfile(out) and P.faults(out, new=True) == [])
    info = P.read_jpeg(open(out, "rb").read())
    ok("make's picture is 3840 x 2160, quality 94, 4:4:4, progressive",
       (info["width"], info["height"], info["quality"], info["progressive"]) == (3840, 2160, 94, True)
       and all(c == (1, 1) for c in info["components"]))
    flat = os.path.join(tmp, "1-flat.jpg")
    subprocess.run([sys.executable, tool, "make", src, flat, "--grain", "0"], capture_output=True, check=True)
    sd = subprocess.run([magick, out, flat, "-compose", "difference", "-composite", "-colorspace", "gray",
                         "-format", "%[fx:standard_deviation*255]", "info:"], capture_output=True, text=True).stdout
    ok("make lays its grain over the smooth sky (0.6 levels by default), none with --grain 0", 0.2 < float(sd or 0) < 1.5)
    small = os.path.join(tmp, "small.png")
    subprocess.run([magick, "-size", "1920x1080", "gradient:", small], check=True)
    env = dict(os.environ, PATH=os.path.dirname(magick))
    r = subprocess.run([sys.executable, tool, "make", small, os.path.join(tmp, "1-s.jpg")], capture_output=True, text=True, env=env)
    ok("make refuses a source too small when there is no upscaler, and writes nothing",
       r.returncode != 0 and "never made larger by plain resizing" in (r.stderr + r.stdout) and not os.path.exists(os.path.join(tmp, "1-s.jpg")))
    fake = os.path.join(tmp, "fake-upscaler")
    with open(fake, "w") as f:
        f.write(f'#!/bin/sh\necho "$@" > "{tmp}/up.args"\nexec "{magick}" "$2" -filter Lanczos -resize 400% "$4"\n')
    os.chmod(fake, os.stat(fake).st_mode | stat.S_IEXEC)
    up = os.path.join(tmp, "2-up.jpg")
    r = subprocess.run([sys.executable, tool, "make", small, up, "--upscaler", fake, "--detail", "60"], capture_output=True, text=True)
    args = open(os.path.join(tmp, "up.args")).read().split() if os.path.exists(os.path.join(tmp, "up.args")) else []
    ok("make enlarges through the upscaler at 4x with realesrgan-x4plus, and the result passes the bar",
       r.returncode == 0 and args[-4:] == ["-s", "4", "-n", "realesrgan-x4plus"] and P.faults(up, new=True) == [])
    turned = os.path.join(tmp, "turned.jpg")
    subprocess.run([magick, "-size", "4032x3024", "gradient:", "-quality", "90", turned], check=True)
    # Its EXIF orientation: 6, turn 90 degrees clockwise to draw (one IFD entry).
    tiff = b"MM\x00\x2a" + (8).to_bytes(4, "big") + (1).to_bytes(2, "big") + bytes.fromhex("0112000300000001") + bytes.fromhex("00060000") + bytes(4)
    app1 = b"Exif\x00\x00" + tiff
    body = open(turned, "rb").read()
    open(turned, "wb").write(body[:2] + b"\xff\xe1" + (len(app1) + 2).to_bytes(2, "big") + app1 + body[2:])
    r = subprocess.run([sys.executable, tool, "make", turned, os.path.join(tmp, "3-turned.jpg")], capture_output=True, text=True, env=env)
    ok("make measures a photo as it is drawn: 4032 x 3024 stored sideways is 3024 x 4032, too small, refused without an upscaler",
       r.returncode != 0 and "3024 x 4032" in (r.stderr + r.stdout) and not os.path.exists(os.path.join(tmp, "3-turned.jpg")))
    r = subprocess.run([sys.executable, tool, "make", src, os.path.join(tmp, "Sky.jpg")], capture_output=True, text=True)
    ok("make refuses an output not named <n>-<name>.jpg", r.returncode != 0)
else:
    print("skip make: no magick")

# ---- shot
bin_dir = os.path.join(tmp, "bin")
os.makedirs(bin_dir)
def fake_tools(scale):
    with open(os.path.join(bin_dir, "hyprctl"), "w") as f:
        f.write('#!/bin/sh\necho \'[{"name":"eDP-1","width":2880,"height":1800,"scale":%s,"focused":true}]\'\n' % scale)
    with open(os.path.join(bin_dir, "grim"), "w") as f:
        f.write(f'#!/bin/sh\necho "$@" > "{tmp}/grim.args"\n')
    for n in ("hyprctl", "grim"):
        p = os.path.join(bin_dir, n)
        os.chmod(p, os.stat(p).st_mode | stat.S_IEXEC)
env = dict(os.environ, PATH=bin_dir + os.pathsep + os.environ.get("PATH", ""))
grim_args = os.path.join(tmp, "grim.args")
fake_tools("1.5")
r = subprocess.run([sys.executable, tool, "shot", os.path.join(tmp, "s.png")], capture_output=True, text=True, env=env)
ok("shot refuses a screen at scale 1.5, and takes nothing", r.returncode != 0 and "fractional" in (r.stderr + r.stdout) and not os.path.exists(grim_args))
fake_tools("2")
r = subprocess.run([sys.executable, tool, "shot", os.path.join(tmp, "s.png")], capture_output=True, text=True, env=env)
g = open(grim_args).read().split() if os.path.exists(grim_args) else []
ok("shot at scale 2 takes the focused screen at its own pixels, without the pointer",
   r.returncode == 0 and g[:2] == ["-o", "eDP-1"] and "-c" not in g)

shutil.rmtree(tmp, ignore_errors=True)
print(f"{passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
