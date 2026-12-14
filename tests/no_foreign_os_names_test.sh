#!/usr/bin/env bash
# No other operating system or distribution is named in the tree (Saman,
# 2026-12-14): every tracked file's text and every tracked path is searched
# for the names below, case-insensitively (Windows by its capital, since
# "windows" is also the desktop's own word and Rust's slice method). A hit
# fails unless it is one of the few identifiers something reads verbatim,
# listed in ALLOW with the reason; anything else on the same line still
# fails, so an allowed identifier never carries prose with it.
#
# The third-party distro is in the list only as hex, assembled at run time,
# so this file does not name it either. This file is the one place the
# other names are written, and the only file the search skips.
#
# Needs bash, git and python3.
set -euo pipefail
cd "$(dirname "$0")/.."

python3 - <<'PY'
import fnmatch, re, subprocess, sys

SELF = "tests/no_foreign_os_names_test.sh"

def ci(p):
    return re.compile(p, re.IGNORECASE)

DENY = [
    ("the third-party distro", ci(re.escape(bytes.fromhex("6f6d6172636879").decode()))),
    ("Windows", re.compile(r"\bWindows|WINDOWS|ویندوز")),
    ("macOS", ci(r"\bmac ?os\b|\bos x\b")),
    ("iOS", re.compile(r"\b(iOS|iPadOS)\b")),
    ("Android", ci(r"\bandroid\b")),
    ("ChromeOS", ci(r"\bchrome ?os\b")),
    ("Debian", ci(r"debian|دبیان")),
    ("Ubuntu", ci(r"ubuntu|اوبونتو")),
    ("Fedora", ci(r"fedora|فدورا")),
    ("Red Hat", ci(r"red ?hat|\brhel\b|\bcentos\b|\brocky linux\b|\balmalinux\b")),
    ("SUSE", ci(r"opensuse|\bsuse\b|\bsles\b")),
    ("NixOS", ci(r"\bnixos\b")),
    ("Arch derivatives", ci(r"cachyos|endeavou?r ?os|manjaro|garuda|artix|\barcolinux\b|\bbluefin\b|bazzite")),
    ("Pop!_OS", ci(r"\bpop!?_os\b")),
    ("Linux Mint", ci(r"linux mint")),
    ("elementary OS", ci(r"elementary ?os")),
    ("Zorin", ci(r"\bzorin")),
    ("Gentoo", ci(r"\bgentoo\b")),
    ("Slackware", ci(r"slackware")),
    ("Alpine", ci(r"alpine linux")),
    ("Void", ci(r"void linux")),
    ("Solus", ci(r"\bsolus\b")),
    ("Kali", ci(r"\bkali linux\b")),
    ("Qubes", ci(r"\bqubes\b")),
    ("Deepin", ci(r"\bdeepin\b")),
    ("Clear Linux", ci(r"clear linux")),
    ("SteamOS", ci(r"\bsteam ?os\b")),
    ("postmarketOS", ci(r"postmarketos")),
    ("Raspberry Pi OS", ci(r"raspbian|raspberry pi os")),
    ("Asahi", ci(r"\basahi\b")),
    ("BSD systems", ci(r"\b(free|open|net)bsd\b")),
]

# (path glob, the exact text something reads verbatim): why it stays.
ALLOW = [
    (".github/workflows/*.yml", r"runs-on: ubuntu-(?:latest|24\.04-arm)\b"),  # GitHub-hosted runner labels
    ("tests/ci/actionlint.sh", r"runs-on: ubuntu-latest\b"),  # the actionlint canary workflow needs a real runner label
    (".github/workflows/*.yml", r"image: debian:trixie-[0-9]+@sha256:[0-9a-f]{64}"),  # the arm64 jobs' digest-pinned container image
    ("docs/RELEASING.md", r"`debian:trixie`"),  # the image name a maintainer re-pins
    ("tests/repo_audit_test.sh", r'\{"archlinux", "debian"\}'),  # the set of pinned container images
    (".github/workflows/*.yml", r"\bDEBIAN_FRONTEND\b"),  # apt's own environment variable
    ("tests/ci/apt-install.sh", r"\bDEBIAN_FRONTEND\b"),
    ("tests/apt_install_test.sh", r"\bDEBIAN_FRONTEND\b"),
    (".github/workflows/*.yml", r"/usr/local/lib/android\b|/runner-free/android\b"),  # the runner's preinstalled SDK dir, removed or hidden for disk space
    ("packaging/broadcom-wl-dkms/*.patch", r".*"),  # Arch's patches, pinned to Arch's b2sums byte for byte
    ("packaging/broadcom-wl-dkms/PKGBUILD", r"005-debian-fix-kernel-warnings\.patch"),  # Arch's file name for its patch
    ("tests/broadcom_wl_test.sh", r"005-debian-fix-kernel-warnings\.patch"),
    ("packaging/hyprland/leave-frame.patch", r"__OpenBSD__"),  # Hyprland's own source lines the patch applies against
    ("packaging/linux-t2/PKGBUILD", r"4001-asahi-trackpad\.patch"),  # the t2linux patch's upstream file name
]
ALLOW_PATHS = {
    "packaging/broadcom-wl-dkms/005-debian-fix-kernel-warnings.patch",  # Arch's file name, as above
}

def allowed_rest(path, line):
    for glob, pat in ALLOW:
        if fnmatch.fnmatchcase(path, glob):
            line = re.sub(pat, " ", line)
    return line

def hits(text):
    return [label for label, rx in DENY if rx.search(text)]

files = subprocess.run(["git", "ls-files", "-z"], check=True, capture_output=True).stdout.decode().split("\0")
bad = []
for path in filter(None, files):
    if path not in ALLOW_PATHS:
        for label in hits(path):
            bad.append(f"{path}: the path names {label}")
    if path == SELF:
        continue
    try:
        raw = open(path, "rb").read()
    except (IsADirectoryError, FileNotFoundError):
        continue
    if b"\0" in raw[:8192]:
        continue
    for n, line in enumerate(raw.decode("utf-8", "replace").splitlines(), 1):
        if not hits(line):
            continue
        for label in hits(allowed_rest(path, line)):
            bad.append(f"{path}:{n}: names {label}")

# The guard itself: a planted name fails, an allowed identifier passes,
# and prose beside an allowed identifier still fails.
planted = bytes.fromhex("6f6d6172636879").decode().capitalize() + "-like"
assert hits(planted) == ["the third-party distro"], hits(planted)
assert hits("next to Windows") == ["Windows"]
assert not hits("two windows on workspace 1; parts.windows(2); windows-sys")
assert not hits(allowed_rest(".github/workflows/ci.yml", "    runs-on: ubuntu-latest"))
assert hits(allowed_rest(".github/workflows/ci.yml", "    runs-on: ubuntu-latest # an Ubuntu runner")) == ["Ubuntu"]
assert hits(allowed_rest("docs/ISO.md", "    runs-on: ubuntu-latest")) == ["Ubuntu"]
assert not hits("Masahiro Yamada; dos partition table; BIOS boot")

for b in bad:
    print("FAIL:", b)
if bad:
    print(f"FAIL: {len(bad)} name(s) of other operating systems in the tree")
    sys.exit(1)
print(f"PASS: no other operating system named in {len([f for f in files if f])} tracked files ({len(ALLOW)} allowed identifiers)")
PY
