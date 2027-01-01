#!/usr/bin/env bash
# No other operating system or distribution is named in the tree (Saman,
# 2026-12-14): every tracked file's text and every tracked path is searched
# for the names below, case-insensitively (Windows by its capital, since
# "windows" is also the desktop's own word and Rust's slice method). A hit
# fails unless it is one of the few identifiers something reads verbatim,
# listed in ALLOW with the reason; anything else on the same line still
# fails, so an allowed identifier never carries prose with it.
#
# The third-party distro, the other desktop and its maker are in the
# list only as hex, assembled at run time, so this file does not name
# them either. This file is the one place the
# other names are written, and the only file the search skips.
#
# Each line is read as a reader sees it (NFKC, format characters such as
# zero-width spaces taken out), a UTF-16 file with its byte order mark is
# read as text, and the names are matched as words, so an identifier that
# only contains one (a constant ending in the capital word) is not a hit
# (audit RV-CI-8).
#
# Needs bash, git and python3.
set -euo pipefail
cd "$(dirname "$0")/.."

python3 - <<'PY'
import fnmatch, re, subprocess, sys, unicodedata

SELF = "tests/no_foreign_os_names_test.sh"

def ci(p):
    return re.compile(p, re.IGNORECASE)

DENY = [
    ("the third-party distro", ci(re.escape(bytes.fromhex("6f6d6172636879").decode()))),
    ("the other desktop", ci(re.escape(bytes.fromhex("636f736d6963").decode()))),
    ("its maker", ci(re.escape(bytes.fromhex("53797374656d3736").decode()))),
    ("Windows", re.compile(r"\bWindows|\bWINDOWS\b|ویندوز")),
    ("Windows", ci(r"\bwin(?:dows)? ?1[01]\b")),
    ("macOS", ci(r"\bmac ?os\b|\bos ?x\b|\bdarwin\b")),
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
    ("Alpine", ci(r"\balpine\b")),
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
    ("crates/simurvan-system/src/limine.rs", r'pub const MICROSOFT_TITLE: &str = "Windows";'),  # the title Limine's menu shows for Microsoft's boot manager, asked by Saman (ADR 0178)
    ("packaging/yaru-icon-theme/PKGBUILD", r"^url='https://github\.com/ubuntu/yaru'$"),  # the Yaru icon theme's upstream project, where its release tarball is fetched from (ADR 0236)
]
# ADR 0420: themes from the public theme registry of another desktop's
# community are imported. The registry is named in three verbatim forms
# only, each its real address or a citation of it: the catalog's address
# (one line of the one import module), the repositories the import test
# fixtures cite for their licences, and one credit in the docs. The name is
# assembled from hex as above; anything else on those lines still fails.
_REG = bytes.fromhex("6f6d6172636879").decode()
ALLOW += [
    ("crates/simurvan-theme/src/import/source.rs",
     r'^pub const CATALOG_BASE: &str = "https://cdn\.themes\.' + _REG + r'\.org/v1";$'),  # the catalog's address, read verbatim
    ("crates/simurvan-theme/tests/fixtures/import/README.md",
     r"https://github\.com/[A-Za-z0-9_.-]+/" + _REG + r"-[a-z0-9-]+-theme\b"),  # a fixture's source repository, cited for its licence
    ("docs/THEMES.md", "the " + _REG.capitalize() + r" community \(themes\." + _REG + r"\.org\)"),  # the registry credited by name
    ("docs/adr/0420-*.md", "the " + _REG.capitalize() + r" community \(themes\." + _REG + r"\.org\)"),
]
ALLOW_PATHS = {
    "packaging/broadcom-wl-dkms/005-debian-fix-kernel-warnings.patch",  # Arch's file name, as above
}

def allowed_rest(path, line):
    for glob, pat in ALLOW:
        if fnmatch.fnmatchcase(path, glob):
            line = re.sub(pat, " ", line)
    return line

def norm(text):
    # What a reader sees (audit RV-CI-8): compatibility forms folded
    # (fullwidth letters, ligatures) and format characters (category Cf:
    # zero-width spaces and joiners, soft hyphens) taken out, so a name
    # split by one or written in other forms is still the name.
    return "".join(c for c in unicodedata.normalize("NFKC", text) if unicodedata.category(c) != "Cf")

def hits(text):
    text = norm(text)
    return list(dict.fromkeys(label for label, rx in DENY if rx.search(text)))

def decode(raw):
    # UTF-16 with its byte order mark is text too (its NULs are not a
    # binary file's); anything else with a NUL early is binary.
    if raw[:2] in (b"\xff\xfe", b"\xfe\xff"):
        return raw.decode("utf-16", "replace")
    if b"\0" in raw[:8192]:
        return None
    return raw.decode("utf-8", "replace")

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
    text = decode(raw)
    if text is None:
        continue
    for n, line in enumerate(text.splitlines(), 1):
        if not hits(line):
            continue
        for label in hits(allowed_rest(path, norm(line))):
            bad.append(f"{path}:{n}: names {label}")

assert hits(allowed_rest("crates/simurvan-theme/src/import/source.rs", 'pub const LABEL: &str = "From ' + _REG + '";')) == ["the third-party distro"]
assert not hits(allowed_rest("docs/THEMES.md", "made in the " + _REG.capitalize() + " community (themes." + _REG + ".org) by its authors"))
assert hits(allowed_rest("docs/THEMES.md", "an " + _REG.capitalize() + " theme")) == ["the third-party distro"]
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
# Forms the first version let through or flagged (audit RV-CI-8): each
# (text, the names it must give) is checked, and every miss is listed.
missed = [(t, want, hits(t)) for t, want in [
    ("OSX", ["macOS"]), ("built on the Darwin kernel", ["macOS"]), ("an os x machine", ["macOS"]),
    ("Win11 dual boot", ["Windows"]), ("windows 11 dual boot", ["Windows"]), ("win 10", ["Windows"]),
    ("Ubun\u200btu", ["Ubuntu"]), ("Fe\u00addora", ["Fedora"]), ("Win\u200ddows", ["Windows"]),
    ("\uff35\uff42\uff55\uff4e\uff54\uff55", ["Ubuntu"]),
    ("an Alpine image, alpine:3.20", ["Alpine"]),
    ("MAX_WINDOWS=4", []), ("let n_windows = WINDOWS_MAX;", []), ("WINDOWS", ["Windows"]),
    ("two windows, 10 workspaces", []), ("window 1 and window 10", []), ("darwinian", []),
] if hits(t) != want]
assert not missed, "\n".join(f"{t!r}: {got}, want {want}" for t, want, got in missed)
assert decode("Ubuntu".encode("utf-16")) == "Ubuntu" and hits(decode("Ubuntu".encode("utf-16"))) == ["Ubuntu"]
assert decode(b"\x89PNG\r\n\x00\x00") is None
# A tree this size is read whole: a listing that came back short (no git,
# the wrong directory) would pass for a clean one.
assert len([f for f in files if f]) > 500, f"only {len([f for f in files if f])} tracked files read"

for b in bad:
    print("FAIL:", b)
if bad:
    print(f"FAIL: {len(bad)} name(s) of other operating systems in the tree")
    sys.exit(1)
print(f"PASS: no other operating system named in {len([f for f in files if f])} tracked files ({len(ALLOW)} allowed identifiers)")
PY
