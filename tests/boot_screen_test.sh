#!/usr/bin/env bash
# From power-on to the installer, and to the installed system's login, the
# screen shows the Simurgh on Zafaran night and nothing of Arch (ADR 0070).
# Checks the committed files; the ISO E2E checks the screens themselves
# (tests/e2e/check_splash.py). No root, no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PLY=$ROOT/system/usr/share/simurvan/boot/plymouth
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$*"; }
check() { local name=$1; shift; if "$@" >/dev/null 2>&1; then ok; else bad "$name"; fi; }
refuse() { local name=$1; shift; if "$@" >/dev/null 2>&1; then bad "$name (was accepted)"; else ok; fi; }

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

# --- the boot screen -----------------------------------------------------------
check "the theme draws the Simurgh" grep -q 'Image("simurgh.png")' "$PLY/simurvan.script"
check "its images are the ones make-boot-art.py drew (boot-art.sha256)" \
    bash -c "cd '$ROOT' && grep -v '^#' packaging/art/boot-art.sha256 | sha256sum -c --strict --quiet"
check "the Simurgh is drawn at each height the script lays it out at" python3 - "$PLY" <<'PY'
import re, struct, sys
# The PNG's own header (IHDR), not PIL: CI's Shell job runs on the
# runner's python3, which has no PIL.
def height(path):
    with open(path, "rb") as f:
        head = f.read(24)
    assert head[:8] == b"\x89PNG\r\n\x1a\n" and head[12:16] == b"IHDR", path
    return struct.unpack(">I", head[20:24])[0]
d = sys.argv[1]
script = open(d + "/simurvan.script").read()
ladder = [int(h) for h in re.findall(r"LADDER\[\d+\] = (\d+);", script)]
heights = (480, 600, 720, 768, 800, 864, 900, 960, 1024, 1050, 1080, 1200, 1280, 1440, 1600, 1800, 2000, 2160, 2400, 2880)
want = sorted({int(h * 0.34) for h in heights})
assert ladder == want, (ladder, want)
assert f"LADDER_N = {len(ladder)};" in script
for i, h in enumerate(ladder):
    for name in (f"simurgh-{h}.png", f"gilt-{h}.png"):
        assert f'"{name}"' in script, name
        got = height(f"{d}/{name}")
        assert got == h, (name, got)
PY
check "every image of the theme and of the login screen has its sum" bash -c "
    diff <(cd '$ROOT' && ls shell/greeter/art/*.png shell/greeter/art/*.svg system/usr/share/simurvan/boot/plymouth/*.png) \
         <(grep -v '^#' '$ROOT/packaging/art/boot-art.sha256' | awk '{print \$2}')"
# ADR 0072: the login screen's bird is the boot screen's artwork, drawn
# from its SVG at the screen's pixels; the passphrase field is the login
# field's own art, byte for byte.
check "the login screen draws the bird from the artwork's own paths" bash -c "
    p=\$(grep -o 'd=\"M[^\"]*\"' '$ROOT/docs/assets/simurgh/simurgh.svg' | head -n1)
    grep -qF \"\$p\" '$ROOT/shell/greeter/art/simurgh.svg' && grep -qF \"\$p\" '$ROOT/shell/greeter/art/gilt.svg'"
check "in saffron and in gilt" bash -c "grep -q 'fill=\"#D9B66C\"' '$ROOT/shell/greeter/art/simurgh.svg' && grep -q 'fill=\"#F0D79C\"' '$ROOT/shell/greeter/art/gilt.svg'"
for f in mote lock line feather; do
    check "the login screen's $f.png is the boot screen's" cmp -s "$ROOT/shell/greeter/art/$f.png" "$PLY/$f.png"
done
refuse "the passphrase is asked with no word (no prompt text, no dots)" \
    grep -nE 'Image\("(prompt|bullet)\.png"\)' "$PLY/simurvan.script"
check "the passphrase field: the lock, the hairline, a feather for each character" bash -c "
    grep -q 'Image(\"lock.png\")' '$PLY/simurvan.script' && grep -q 'Image(\"line.png\")' '$PLY/simurvan.script' &&
    grep -q 'Image(\"feather.png\")' '$PLY/simurvan.script'"
check "each character typed sends a glint across the bird" grep -q 'glint_from = t;' "$PLY/simurvan.script"
# The field where the login screen has it (shell/greeter/Zafaran.js).
field_matches() {
    local f=$PLY/simurvan.script z=$ROOT/shell/greeter/Zafaran.js
    grep -qF 'local.icon = Math.Int(Math.Max(14, bird_w * 0.055));' "$f" && grep -qF 'const icon = Math.floor(Math.max(14, w * 0.055));' "$z" &&
        grep -qF 'local.gap = Math.Int(bird_w * 0.05);' "$f" && grep -qF 'const gap = Math.floor(w * 0.05);' "$z" &&
        grep -qF 'local.max = bird_w * 1.1;' "$f" && grep -qF 'const lineMax = w * 1.1;' "$z" &&
        grep -qF 'local.ly = Math.Int(bird_y + bird_h + screen_h * 0.06);' "$f" && grep -qF 'const lineY = Math.floor(y + h + height * 0.06);' "$z" &&
        grep -qF 'bird_w * 0.36 + Math.Min(count, 32) * bird_w * 0.03' "$f" && grep -qF 'lineRest: w * 0.36,' "$z" && grep -qF 'lineStep: w * 0.03,' "$z"
}
check "the passphrase field is laid out as the login field" field_matches
refuse "the theme draws no name, bar or text" \
    grep -nE 'wordmark|Image\.Text|SetBootProgress.*bar|Image\("(light|thread)\.png"\)' "$PLY/simurvan.script"
check "the screen is Zafaran night, rgb(26, 29, 36)" bash -c "
    grep -qx 'Window.SetBackgroundTopColor(0.102, 0.114, 0.141);' '$PLY/simurvan.script' &&
    grep -qx 'Window.SetBackgroundBottomColor(0.102, 0.114, 0.141);' '$PLY/simurvan.script'"
check "the art's licence is docs/assets/simurgh/LICENSE, the same bytes" \
    cmp -s "$ROOT/docs/assets/simurgh/LICENSE" "$PLY/LICENSE"
check "the art is drawn from docs/assets/simurgh/simurgh.svg" \
    grep -q 'docs/assets/simurgh/simurgh.svg' "$ROOT/packaging/art/make-boot-art.py"
SPLASH=$ROOT/tests/e2e/check_splash.py
SHOTS=$ROOT/tests/fixtures/shots
check "the E2E knows the Simurgh on the night (a 1920x1080 VM)" python3 "$SPLASH" "$SHOTS/boot-screen-simurgh.png"
for s in boot-screen-name boot-screen text-login-night black greeter-gpu; do
    refuse "the E2E does not take $s for the boot screen" python3 "$SPLASH" "$SHOTS/$s.png"
done

# --- one night from the Simurgh to the installer and the login -------------------
night='vt.default_red=26 vt.default_grn=29 vt.default_blu=36'
check "the installed system's console black is Zafaran night (steps.rs QUIET)" \
    grep -q "^pub const QUIET: &str = \".* $night\";" "$ROOT/crates/simurvan-install-core/src/steps.rs"
check "console-night paints Zafaran night" \
    test "$(bash "$ROOT/system/usr/share/simurvan/bin/console-night" --pixel)" = 241d1a0a
check "the greeter rises out of Zafaran night" \
    grep -q 'background_color = "rgb(1a1d24)"' "$ROOT/system/usr/share/simurvan/greeter/hyprland.lua"

# --- the ISO's loaders ---------------------------------------------------------
quiet="quiet splash loglevel=3 udev.log_level=3 systemd.show_status=auto vt.global_cursor_default=0 $night"
check "the UEFI main entry: quiet, no cursor, the night" \
    grep -qF " $quiet " "$ROOT/iso/profile/efiboot/loader/entries/01-simurvan.conf"
check "the BIOS main entry: quiet, no cursor, the night" bash -c "
    awk '/^LABEL simurvan\$/{f=1;next} /^LABEL/{f=0} f' '$ROOT/iso/profile/syslinux/syslinux.cfg' | grep -qF ' $quiet '"
check "iso/build.sh refuses an ISO whose main entries lack it" grep -qF "quiet_set='$quiet'" "$ROOT/iso/build.sh"
# The GPU driver's arrival under the Simurgh mode-sets nothing (ADR 0070):
# the main entries leave fbcon's take-over deferred; the speech entries
# bind it early as before.
refuse "the UEFI main entry binds fbcon early (fbcon=nodefer)" \
    grep -qw 'fbcon=nodefer' "$ROOT/iso/profile/efiboot/loader/entries/01-simurvan.conf"
refuse "the BIOS main entry binds fbcon early (fbcon=nodefer)" bash -c "
    awk '/^LABEL simurvan\$/{f=1;next} /^LABEL/{f=0} f' '$ROOT/iso/profile/syslinux/syslinux.cfg' | grep -qw 'fbcon=nodefer'"
check "the speech entries bind it early" bash -c "
    grep -qw 'fbcon=nodefer' '$ROOT/iso/profile/efiboot/loader/entries/02-simurvan-speech.conf' &&
    awk '/^LABEL speech\$/{f=1;next} /^LABEL/{f=0} f' '$ROOT/iso/profile/syslinux/syslinux.cfg' | grep -qw 'fbcon=nodefer'"
check "iso/build.sh refuses a main entry with it" grep -qF 'a main entry binds fbcon early' "$ROOT/iso/build.sh"
refuse "the speech entries keep their cursor and text" bash -c "
    cat '$ROOT'/iso/profile/efiboot/loader/entries/*.conf | grep accessibility=on | grep -qE 'quiet|cursor_default'"
refuse "no loader names Arch" grep -rniE 'arch ?linux' "$ROOT/iso/profile/efiboot" "$ROOT/iso/profile/syslinux" "$ROOT/iso/limine-iso.sh"
check "the live system paints the night when Plymouth quits" bash -c "
    grep -q 'bin/console-night' '$ROOT/iso/build.sh' &&
    grep -q 'plymouth-quit.service.d/simurvan-night.conf' '$ROOT/iso/build.sh'"
check "a shell after the installer gets its cursor back" grep -qF "printf '\\e[?25h'" "$ROOT/iso/profile/airootfs/root/.zlogin"

LI=$ROOT/iso/profile/airootfs/usr/local/lib/simurvan/live-identity
check "the live boot screen draws on the firmware's framebuffer at once, at any size (UseSimpledrm=2)" \
    grep -qF 'UseSimpledrm=2' "$LI"
refuse "not only above 1024x768 (UseSimpledrm=1 skips 640x480, 800x600, 1024x768)" grep -qF 'UseSimpledrm=1\n' "$LI"
check "in the screen's own pixels (DeviceScale=1)" grep -qF 'DeviceScale=1' "$LI"
check "iso/build.sh refuses a live initramfs without it" grep -qF "grep -qx 'UseSimpledrm=2'" "$ROOT/iso/build.sh"

# --- the Simurgh until the installer's first frame ------------------------------
ETC=$ROOT/iso/profile/airootfs/etc/systemd/system
BS=$ROOT/iso/profile/airootfs/usr/local/lib/simurvan/boot-screen
for u in plymouth-quit plymouth-quit-wait; do
    check "a splash boot skips $u.service (the installer quits Plymouth)" \
        grep -qx 'ConditionKernelCommandLine=!splash' "$ETC/$u.service.d/simurvan-installer.conf"
done
check "getty leaves tty1 to Plymouth (no reset, no hangup)" bash -c "
    grep -qx 'TTYReset=no' '$ETC/getty@tty1.service.d/autologin.conf' &&
    grep -qx 'TTYVHangup=no' '$ETC/getty@tty1.service.d/autologin.conf'"
check "the installer hands the screen over right before its first frame" bash -c "
    grep -q 'hand_over_boot_screen(&m);' '$ROOT/crates/simurvan-installer/src/tui.rs' &&
    grep -q '/usr/local/lib/simurvan/boot-screen' '$ROOT/crates/simurvan-installer/src/tui.rs'"
check "simurvan-install and the login shell hand it over every other way" bash -c "
    grep -q 'boot-screen handover' '$ROOT/iso/profile/airootfs/usr/local/bin/simurvan-install' &&
    grep -q 'boot-screen handover' '$ROOT/iso/profile/airootfs/root/.zlogin'"
check "the watch unit gives the console the screen if nothing does" \
    grep -qx 'ExecStart=/usr/local/lib/simurvan/boot-screen watch' "$ETC/simurvan-boot-screen.service"
check "iso/build.sh enables it" grep -qF 'multi-user.target.wants/simurvan-boot-screen.service' "$ROOT/iso/build.sh"
check "the live system's file permissions make it a program" \
    grep -qF '["/usr/local/lib/simurvan/boot-screen"]="0:0:755"' "$ROOT/iso/profile/profiledef.sh"

# boot-screen handover with stand-ins: Plymouth showing until asked to quit;
# the night painted first; the console bound while Plymouth still holds it
# (the quit sees it bound); the font after both, told the console is UTF-8
# even when called with LC_ALL=C, as the installer calls it.
bs=$tmp/bs
mkdir -p "$bs/sys/class/vtconsole/vtcon0" "$bs/sys/class/vtconsole/vtcon1" "$bs/bin"
echo '(S) dummy device' >"$bs/sys/class/vtconsole/vtcon0/name"
echo 1 >"$bs/sys/class/vtconsole/vtcon0/bind"
echo '(M) frame buffer device' >"$bs/sys/class/vtconsole/vtcon1/name"
echo 0 >"$bs/sys/class/vtconsole/vtcon1/bind"
# shellcheck disable=SC2016 # expanded by the stand-in, not here
printf '#!/bin/bash\ncase $1 in\n    --ping) [[ ! -e %s/quit ]] ;;\n    quit) echo "quit $(cat %s/sys/class/vtconsole/vtcon1/bind)" >>%s/log; touch %s/quit ;;\nesac\n' "$bs" "$bs" "$bs" "$bs" >"$bs/bin/plymouth"
printf '#!/bin/bash\necho night >>%s/log\n' "$bs" >"$bs/bin/night"
# shellcheck disable=SC2016 # expanded by the stand-in, not here
printf '#!/bin/bash\necho "font $(cat %s/sys/class/vtconsole/vtcon1/bind) utf8=${SYSTEMD_UTF8:-unset}" >>%s/log\n' "$bs" "$bs" >"$bs/bin/font"
chmod +x "$bs/bin/plymouth" "$bs/bin/night" "$bs/bin/font"
: >"$bs/tty"
# The kernel binds fbcon at the first text written to the console, and a
# space in the current colours is no text to it (dummycon_putcs ignores
# erases): only what is left once plain spaces and line controls are taken
# out binds it.
cat >"$bs/binder" <<'SH'
#!/bin/bash
for _ in $(seq 150); do
    if [[ -n $(tr -d ' \r\n' <"$1/tty") ]]; then echo 1 >"$1/sys/class/vtconsole/vtcon1/bind"; exit 0; fi
    sleep 0.02
done
SH
bash "$bs/binder" "$bs" &
binder=$!
bs_env=(LC_ALL=C SIMURVAN_PLYMOUTH="$bs/bin/plymouth" SIMURVAN_NIGHT="$bs/bin/night" SIMURVAN_FONT="$bs/bin/font"
    SIMURVAN_SYS="$bs/sys" SIMURVAN_TTY="$bs/tty")
check "boot-screen handover runs" env "${bs_env[@]}" bash "$BS" handover
wait "$binder"
check "night, the console bound before Plymouth quits, then the font in UTF-8 on it" \
    test "$(paste -sd, "$bs/log")" = 'night,quit 1,font 1 utf8=1'
rm -f -- "$bs/log"
check "a second handover only sets the font" env "${bs_env[@]}" bash "$BS" handover
check "and quits nothing" test "$(paste -sd, "$bs/log")" = 'font 1 utf8=1'
# A plain space binds nothing (the handover's old write): the stand-in
# kernel holds to that, so the test above means what it says.
: >"$bs/tty2"
printf ' \r' >"$bs/tty2"
check "a plain space is no text to the console (dummycon ignores erases)" test -z "$(tr -d ' \r\n' <"$bs/tty2")"
rm -f -- "$bs/log" "$bs/quit"
check "boot-screen watch hands over when nothing has within its limit" \
    env "${bs_env[@]}" SIMURVAN_BOOT_SCREEN_LIMIT=0 bash "$BS" watch
check "the watch's handover quit Plymouth" grep -qE '^quit [01]$' "$bs/log"

# --- no Arch on the live system --------------------------------------------------
refuse "the live banner has no kernel release (…-arch1-1)" grep -qF '\\r' "$ROOT/iso/profile/airootfs/usr/local/lib/simurvan/live-identity"
refuse "Arch's Installation_guide is not listed" grep -q Installation_guide "$ROOT/iso/profile/profiledef.sh"
check "and is removed from releng's tree" grep -qF "rm -f -- \"\$P/airootfs/usr/local/bin/Installation_guide\"" "$ROOT/iso/build.sh"

# --- Plymouth's own themes -------------------------------------------------------
PB=$ROOT/packaging/plymouth/PKGBUILD
refuse "Plymouth is built without Arch's logo" grep -n 'archlinux-logo' "$PB"
check "its built-in logo is the Simurgh the theme installs" bash -c "
    grep -q -- '-D logo=/usr/share/plymouth/themes/simurvan/simurgh.png' '$PB' && test -f '$PLY/simurgh.png'"
refuse "the spinner theme gets no Arch watermark" grep -n 'watermark\.png' "$PB"

# --- the installed system's name -------------------------------------------------
ID=$ROOT/system/usr/share/simurvan/bin/identity
HOOK=$ROOT/system/usr/share/libalpm/hooks/40-simurvan-identity.hook
fake=$tmp/root
mkdir -p "$fake/etc" "$fake/usr/lib"
printf 'NAME="Arch Linux"\nPRETTY_NAME="Arch Linux"\nID=arch\nLOGO=archlinux-logo\n' >"$fake/usr/lib/os-release"
ln -s ../usr/lib/os-release "$fake/etc/os-release"
printf 'Arch Linux \\r (\\l)\n\n' >"$fake/etc/issue"
check "identity runs on a filesystem package's /etc" bash "$ID" "$fake"
check "os-release says Simurvan, Arch-based" bash -c "
    grep -qx 'PRETTY_NAME=\"Simurvan\"' '$fake/etc/os-release' &&
    grep -qx 'ID=simurvan' '$fake/etc/os-release' && grep -qx 'ID_LIKE=arch' '$fake/etc/os-release'"
refuse "os-release names no Arch logo or name" grep -qiE 'arch ?linux|LOGO=' "$fake/etc/os-release"
check "the package's own file is left to pacman" grep -qx 'ID=arch' "$fake/usr/lib/os-release"
check "the console banner is Simurvan, without the kernel release" test "$(head -n1 "$fake/etc/issue")" = 'Simurvan (\l)'
check "the hook runs it after filesystem and simurvan change" bash -c "
    grep -qx 'Target = usr/lib/os-release' '$HOOK' && grep -qx 'Target = usr/share/simurvan/bin/identity' '$HOOK' &&
    grep -qx 'Operation = Install' '$HOOK' && grep -qx 'Operation = Upgrade' '$HOOK' &&
    grep -qx 'When = PostTransaction' '$HOOK' && grep -qx 'Exec = /usr/share/simurvan/bin/identity' '$HOOK'"
check "before mkinitcpio's hook copies os-release into the initramfs" \
    test "$(printf '%s\n' "${HOOK##*/}" 90-mkinitcpio-install.hook | LC_ALL=C sort | head -n1)" = "${HOOK##*/}"
check "the installer's preflight resumes on a system so named" grep -q 'id == simurvan' "$ROOT/installer/lib/preflight.sh"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]]
