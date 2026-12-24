#!/usr/bin/env bash
# shellcheck disable=SC2016  # the greps below look for the scripts' literal text
# ADR 0041, ADR 0048: the ISO E2E's proof that the boot screen's frame is
# handed on to the desktop (tests/e2e/handoff-lib.sh, check_handoff.py
# --held), checked here before it runs in a VM:
#   - each hop's probe (e2e_handoff_hops) against fake roots: the repo's
#     own system/ tree as Simurvan ships it today, over Arch's builds and
#     over Simurvan's own (the strings its patches add, ADR 0049), and each
#     hop built or broken by hand;
#   - the runner's verdict (e2e_handoff_verdict): PASS when the screen held
#     the frame, MEASURE (never red) while a hop is missing, FAIL only when
#     every hop is built and a console frame still showed;
#   - the wiring: both guests say their hops and when the desktop is up,
#     both runners serve the file, watch boot 1 to the desktop and judge it;
#     iso-guest.sh writes nothing on tty1 while boot 1 is watched;
#   - the judge's night is the colour ADR 0040 paints.
# Needs bash, python3, coreutils; no root, no VM.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
E2E=$ROOT/tests/e2e
PASSED=0 FAILED=0
ok() { PASSED=$((PASSED + 1)); }
bad() { FAILED=$((FAILED + 1)); printf 'FAIL %s\n' "$1"; [[ -n ${2:-} ]] && printf '  %s\n' "$2"; }
check() { # check NAME CMD...
    local name=$1
    shift
    if "$@"; then ok; else bad "$name"; fi
}
same() { # same NAME GOT WANT
    if [[ $2 == "$3" ]]; then ok; else bad "$1" "got '$2', wanted '$3'"; fi
}

W=$(mktemp -d)
trap 'rm -rf -- "$W"' EXIT
# shellcheck source=tests/e2e/handoff-lib.sh
source "$E2E/handoff-lib.sh"
# The journal of the boot, as the hop splash_hold reads it (ADR 0181):
# what $W/journal holds, never the journal of the machine running this.
: >"$W/journal"
fake_journal() { cat -- "$W/journal"; }
HANDOFF_JOURNAL=fake_journal

# --- the hops on a fake root ------------------------------------------------
# A root as an install has it: Arch's own units for Plymouth's quit and
# greetd (as their packages ship them), then the repo's system/ tree over
# them (greetd's drop-in and configuration, Plymouth's drop-in, the
# greeter and the session).
fresh() { # fresh DIR: a root as Simurvan ships it today
    local r=$1
    rm -rf -- "$r"
    mkdir -p -- "$r/usr/lib/systemd/system" "$r/proc" "$r/usr/bin" "$r/usr/lib/plymouth/renderers"
    printf '%s\n' '[Unit]' 'Description=Terminate Plymouth Boot Screen' '[Service]' 'ExecStart=-/usr/bin/plymouth quit' 'Type=oneshot' \
        >"$r/usr/lib/systemd/system/plymouth-quit.service"
    printf '%s\n' '[Unit]' 'Description=Greeter daemon' '[Service]' 'ExecStart=/usr/bin/greetd' >"$r/usr/lib/systemd/system/greetd.service"
    cp -a -- "$ROOT/system/." "$r/"
    printf 'greetd 0.10 [terminal] vt switch\n' >"$r/usr/bin/greetd"
    printf 'plymouth drm renderer RMFB\n' >"$r/usr/lib/plymouth/renderers/drm.so"
    printf 'aquamarine\n' >"$r/usr/lib/libaquamarine.so.9"
    printf 'quiet splash loglevel=3\n' >"$r/proc/cmdline"
}
hop() { # hop ROOT NAME: yes or no
    local line
    line=$(e2e_handoff_hops "$1")
    sed -n "s/.*\\b$2=\\([a-z]*\\).*/\\1/p" <<<"$line"
}
R=$W/root
fresh "$R"
same "Simurvan's system/ over Arch's Plymouth and greetd: it quits retaining, the rest needs Simurvan's builds" "$(e2e_handoff_hops "$R")" \
    "retain=yes closefb=no vt_graphics=no same_vt=yes adopt=no leave=no splash_hold=no"
# Simurvan's Plymouth and greetd (ADR 0049): the renderer and the binary
# carry what their patches add (packaging/plymouth, packaging/greetd; their
# PKGBUILDs check the built files for it, tests/handoff_patches_test.sh the
# patches): the strings, taken from the patches themselves.
own=$R.own
fresh "$own"
grep '^+' "$ROOT/packaging/plymouth/closefb-retain-splash.patch" | grep -o '\[simurvan\] CLOSEFB[^"]*' >"$own/usr/lib/plymouth/renderers/drm.so"
grep '^+' "$ROOT/packaging/greetd/keep-graphics-mode.patch" | grep -o '"keep_graphics_mode"' >"$own/usr/bin/greetd"
same "its system/ and its Plymouth and greetd, Arch's Hyprland: adopt and leave are missing" "$(e2e_handoff_hops "$own")" \
    "retain=yes closefb=yes vt_graphics=yes same_vt=yes adopt=no leave=no splash_hold=no"
# ADR 0074: Simurvan's Hyprland carries what leave-frame.patch adds.
mkdir -p -- "$own/usr/bin"
grep '^+' "$ROOT/packaging/hyprland/leave-frame.patch" | grep -o 'SIMURVAN_LEAVE_FRAME' | head -n1 >"$own/usr/bin/Hyprland"
same "Simurvan's Hyprland without adopt-frame.patch: adopt is missing" "$(e2e_handoff_hops "$own")" \
    "retain=yes closefb=yes vt_graphics=yes same_vt=yes adopt=no leave=yes splash_hold=no"
# ADR 0076: its Hyprland adopts the boot screen's frame for the greeter
# (adopt-frame.patch); ADR 0181: the session asks it too, for the login
# screen's last frame. Every hop the files carry is built; the boot's own
# hold (splash_hold) is a fact of the running boot.
grep '^+' "$ROOT/packaging/hyprland/adopt-frame.patch" | grep -o 'SIMURVAN_ADOPT_FRAME' | head -n1 >>"$own/usr/bin/Hyprland"
same "0181: a Hyprland that adopts but still zooms its first frames: adopt is missing" "$(hop "$own" adopt)" no
grep '^+' "$ROOT/packaging/hyprland/adopt-frame.patch" | grep -o 'no start-up zoom' | head -n1 >>"$own/usr/bin/Hyprland"
check "the greeter asks its Hyprland to adopt the frame" grep -q 'export SIMURVAN_ADOPT_FRAME=simurvan-greeter' "$own/usr/share/simurvan/bin/greeter"
check "0181: the session asks its Hyprland to adopt the frame until the cover" grep -q 'export SIMURVAN_ADOPT_FRAME=simurvan-cover' "$own/usr/share/simurvan/bin/session"
same "Simurvan with ADR 0181: every hop of the files built, the boot's hold not seen" "$(e2e_handoff_hops "$own")" \
    "retain=yes closefb=yes vt_graphics=yes same_vt=yes adopt=yes leave=yes splash_hold=no"
printf 'simurvan: holding 1 display device(s) for the login screen (at most 30 s)\n' >"$W/journal"
same "0181: the boot's hold said it held a device: splash_hold" "$(hop "$own" splash_hold)" yes
printf 'simurvan: no display device to hold: the boot screen'"'"'s frame is not held\n' >"$W/journal"
same "0181: the boot's hold held nothing (CI: Plymouth on /dev/fb0): no" "$(hop "$own" splash_hold)" no
: >"$W/journal"
sed -i 's/SIMURVAN_ADOPT_FRAME/SIMURVAN_NOTHING/g' "$own/usr/share/simurvan/bin/session"
same "0181: a session that does not ask: adopt is missing" "$(hop "$own" adopt)" no
cp -- "$ROOT/system/usr/share/simurvan/bin/session" "$own/usr/share/simurvan/bin/session"
rm -f -- "$own/usr/lib/systemd/system/plymouth-quit.service.d/simurvan-retain.conf"
same "without Simurvan's retain drop-in Plymouth quits as Arch's unit says" "$(hop "$own" retain)" no
same "the line names every hop the verdict asks for" "$(e2e_handoff_hops "$R" | sed 's/=[a-z]*//g')" "${E2E_HANDOFF_HOPS[*]}"
same "a trailing slash on the root is the same root" "$(e2e_handoff_hops "$R/")" "$(e2e_handoff_hops "$R")"

# retain: plymouth quit --retain-splash, drop-ins in systemd's order.
rm -f -- "$R/usr/lib/systemd/system/plymouth-quit.service.d/simurvan-retain.conf"
same "Arch's unit alone: no" "$(hop "$R" retain)" no
mkdir -p -- "$R/usr/lib/systemd/system/plymouth-quit.service.d"
printf '%s\n' '[Service]' 'ExecStart=' 'ExecStart=-/usr/bin/plymouth quit --retain-splash' \
    >"$R/usr/lib/systemd/system/plymouth-quit.service.d/50-retain.conf"
same "a drop-in that quits with --retain-splash: retain" "$(hop "$R" retain)" yes
mkdir -p -- "$R/etc/systemd/system/plymouth-quit.service.d"
printf '%s\n' '[Service]' 'ExecStart=' 'ExecStart=-/usr/bin/plymouth quit' >"$R/etc/systemd/system/plymouth-quit.service.d/50-retain.conf"
same "the admin's drop-in of the same name in /etc wins" "$(hop "$R" retain)" no
rm -f -- "$R/etc/systemd/system/plymouth-quit.service.d/50-retain.conf"
printf '%s\n' '[Service]' 'ExecStart=' 'ExecStart=-/usr/bin/plymouth quit' >"$R/usr/lib/systemd/system/plymouth-quit.service.d/90-later.conf"
same "a later drop-in that resets ExecStart takes it away" "$(hop "$R" retain)" no
rm -f -- "$R/usr/lib/systemd/system/plymouth-quit.service.d/90-later.conf"
printf '%s\n' '[Service]' 'ExecStart=' 'ExecStart=-/usr/bin/plymouth --retain-splash' >"$R/usr/lib/systemd/system/plymouth-quit.service.d/50-retain.conf"
same "--retain-splash without quit is not a quit" "$(hop "$R" retain)" no

# closefb: Plymouth's DRM renderer.
fresh "$R"
printf 'drm renderer CLOSEFB\n' >"$R/usr/lib/plymouth/renderers/drm.so"
same "Plymouth's renderer with CLOSEFB: closefb" "$(hop "$R" closefb)" yes
same "and only that hop" "$(e2e_handoff_hops "$R")" "retain=yes closefb=yes vt_graphics=no same_vt=yes adopt=no leave=no splash_hold=no"

# vt_graphics: the configuration greetd.service really runs with, and a
# greetd that knows the key.
fresh "$R"
conf=$R/usr/share/simurvan/config/greetd.toml
check "Simurvan's configuration has the key" grep -qx 'keep_graphics_mode = true' "$conf"
same "the key without a greetd that knows it: no" "$(hop "$R" vt_graphics)" no
printf 'greetd keep_graphics_mode\n' >"$R/usr/bin/greetd"
same "the key and a greetd that knows it: vt_graphics" "$(hop "$R" vt_graphics)" yes
printf '%s\n' '[terminal]' 'vt = 1' '' '[default_session]' 'keep_graphics_mode = true' >"$conf"
same "the key outside [terminal]: no" "$(hop "$R" vt_graphics)" no
printf '%s\n' '[terminal]' 'vt = 1' '# keep_graphics_mode = true' >"$conf"
same "a key commented out: no" "$(hop "$R" vt_graphics)" no
printf '%s\n' '[terminal]' 'vt = 1' 'keep_graphics_mode = false' >"$conf"
same "the key false: no" "$(hop "$R" vt_graphics)" no
mkdir -p -- "$R/etc/greetd"
printf '%s\n' '[terminal]' 'vt = 1' 'keep_graphics_mode = true' >"$R/etc/greetd/config.toml"
same "a config.toml greetd is not started with does not count" "$(hop "$R" vt_graphics)" no
rm -f -- "$R/usr/lib/systemd/system/greetd.service.d/simurvan.conf"
same "without Simurvan's drop-in greetd reads /etc/greetd/config.toml" "$(hop "$R" vt_graphics)" yes

# same_vt: greetd's VT is Plymouth's, and the active one.
fresh "$R"
mkdir -p -- "$R/sys/class/tty/tty0"
echo tty1 >"$R/sys/class/tty/tty0/active"
same "greetd on tty1, Plymouth on tty1, tty1 active: same_vt" "$(hop "$R" same_vt)" yes
echo tty2 >"$R/sys/class/tty/tty0/active"
same "another VT active once the login screen is up: no" "$(hop "$R" same_vt)" no
echo tty1 >"$R/sys/class/tty/tty0/active"
printf 'quiet splash plymouth.tty=tty2\n' >"$R/proc/cmdline"
same "Plymouth asked for tty2 on the command line: no" "$(hop "$R" same_vt)" no
printf 'quiet splash plymouth.tty=/dev/tty1\n' >"$R/proc/cmdline"
same "plymouth.tty=/dev/tty1 is tty1" "$(hop "$R" same_vt)" yes
sed -i 's/^vt = 1$/vt = "next"/' "$R/usr/share/simurvan/config/greetd.toml"
same "greetd on the next free VT: no" "$(hop "$R" same_vt)" no

# adopt and leave: aquamarine, the greeter and the session.
fresh "$R"
same "neither Hyprland nor aquamarine adopts: no adoption" "$(hop "$R" adopt)" no
printf 'aquamarine SIMURVAN_ADOPT_FRAME\n' >"$R/usr/lib/libaquamarine.so.9"
same "aquamarine, but a Hyprland that zooms its first frames: no" "$(hop "$R" adopt)" no
mkdir -p -- "$R/usr/bin"
printf 'Hyprland no start-up zoom\n' >"$R/usr/bin/Hyprland"
same "aquamarine, a Hyprland without the zoom, the greeter and the session: adopt" "$(hop "$R" adopt)" yes
sed -i 's/SIMURVAN_ADOPT_FRAME/SIMURVAN_NOTHING/g' "$R/usr/share/simurvan/bin/session"
same "the greeter alone, not the session: no" "$(hop "$R" adopt)" no
same "adopting is not leaving" "$(hop "$R" leave)" no
mkdir -p -- "$R/usr/bin"
printf 'Hyprland SIMURVAN_LEAVE_FRAME\n' >"$R/usr/bin/Hyprland"
same "Hyprland that leaves its frame, the greeter and the session ask it: leave" "$(hop "$R" leave)" yes
sed -i 's/SIMURVAN_LEAVE_FRAME/SIMURVAN_NOTHING/g' "$R/usr/share/simurvan/bin/session"
same "a session that does not ask: no" "$(hop "$R" leave)" no

# --- the runner's verdict ---------------------------------------------------
tsv() { # tsv FILE ROWS...: a watch TSV ("seconds kind", "#mark seconds")
    local f=$1 r
    shift
    printf 'seconds\tkind\tblack\tmean\tpng\n' >"$f"
    for r in "$@"; do
        if [[ $r == '#'* ]]; then
            printf '# %s at %s\n' "$(cut -d' ' -f1 <<<"${r#\#}")" "$(cut -d' ' -f2 <<<"$r")" >>"$f"
        else
            printf '%s\t%s\t0\t0,0,0\t-\n' "${r% *}" "${r#* }" >>"$f"
        fi
    done
}
held_rows=('1.0 splash' '1.1 splash' '1.2 dark' '1.3 light' '#E2E-GREETER-READY 1.35' '#typed 3.0' '3.1 light' '3.2 light' '#E2E-DESKTOP-SHOWN 3.25' '3.3 light')
night_rows=('1.0 splash' '1.1 splash' '1.2 night' '1.3 light' '#E2E-GREETER-READY 1.35' '#typed 3.0' '3.1 night' '3.2 light' '#E2E-DESKTOP-SHOWN 3.25' '3.3 light')
tsv "$W/held.tsv" "${held_rows[@]}"
tsv "$W/night.tsv" "${night_rows[@]}"
all="retain=yes closefb=yes vt_graphics=yes same_vt=yes adopt=yes leave=yes splash_hold=yes"
today="retain=yes closefb=yes vt_graphics=yes same_vt=yes adopt=no leave=no splash_hold=no"  # ADR 0049
printf 'E2E: PASS ...\r\nE2E: E2E-HANDOFF-HOPS %s\r\n' "$today" >"$W/today.log"
printf 'E2E: E2E-HANDOFF-HOPS %s\n' "$all" >"$W/all.log"
printf 'E2E: PASS ...\n' >"$W/silent.log"
verdict() { # verdict CODE START TSV LOG
    local out rc
    out=$(e2e_handoff_verdict "$3" "$4")
    rc=$?
    if [[ $rc == "$1" && $out == "$2"* ]]; then ok; else bad "verdict $3 $4" "exit $rc: $out"; fi
}
verdict 0 PASS "$W/held.tsv" "$W/today.log"
verdict 0 PASS "$W/held.tsv" "$W/all.log"
verdict 0 MEASURE "$W/night.tsv" "$W/today.log"
verdict 0 MEASURE "$W/night.tsv" "$W/silent.log"
verdict 1 FAIL "$W/night.tsv" "$W/all.log"
verdict 0 MEASURE "$W/none.tsv" "$W/today.log"
verdict 1 FAIL "$W/none.tsv" "$W/all.log"
out=$(e2e_handoff_verdict "$W/night.tsv" "$W/today.log")
check "a measurement names the hops still missing" grep -q 'missing: adopt leave splash_hold;' <<<"$out"
check "and the frames not held, in both spans" grep -q 'boot screen -> login screen: night x1 (1.20-1.20 s); password -> desktop: night x1 (3.10-3.10 s)' <<<"$out"
out=$(e2e_handoff_verdict "$W/night.tsv" "$W/all.log")
check "a failure says every hop was built" grep -q "though every hop of ADR 0041 is built ($all)" <<<"$out"
printf 'E2E: E2E-HANDOFF-HOPS %s\nE2E: E2E-HANDOFF-HOPS %s\n' "$all" "${all/leave=yes/leave=no}" >"$W/last.log"
verdict 0 MEASURE "$W/night.tsv" "$W/last.log"
# ADR 0180: a boot with no boot screen: the password to the desktop alone.
nosplash_rows=('1.0 night' '1.1 night' '1.3 light' '#E2E-GREETER-READY 1.35' '#typed 3.0' '3.1 light' '3.2 light' '#E2E-DESKTOP-SHOWN 3.25' '3.3 light')
tsv "$W/nosplash.tsv" "${nosplash_rows[@]}"
out=$(e2e_handoff_verdict "$W/nosplash.tsv" "$W/all.log" nosplash)
check "0180: with nosplash only the password to the desktop is judged" bash -c '[[ $1 == PASS* && $1 == *"no boot screen (ADR 0180)"* ]]' _ "$out"
out=$(e2e_handoff_verdict "$W/nosplash.tsv" "$W/all.log")
check "0180: without it the boot screen is still wanted" bash -c '[[ $1 == FAIL* && $1 == *"the boot screen was never seen"* ]]' _ "$out"

# --- ADR 0074: the login, one fast picture ----------------------------------
tsvm() { # tsvm FILE ROWS...: "seconds kind r,g,b" rows and "#mark seconds" marks
    local f=$1 r
    shift
    printf 'seconds\tkind\tblack\tmean\tpng\n' >"$f"
    for r in "$@"; do
        if [[ $r == '#'* ]]; then
            printf '# %s at %s\n' "$(cut -d' ' -f1 <<<"${r#\#}")" "$(cut -d' ' -f2 <<<"$r")" >>"$f"
        else
            read -r t k m <<<"$r"
            printf '%s\t%s\t0\t%s\t-\n' "$t" "$k" "$m" >>"$f"
        fi
    done
}
# These fixtures end on a light desktop (Porcelain's base); the default theme's
# dark desktop (Night) is judged after them.
export HANDOFF_DESKTOP_BASE='#F5F2EB'
# The greeter with the bird (night, a little lighter), the frame it left
# held between the compositors (ADR 0181), the cover, a cross-fade, the
# desktop.
good=('1.0 greeter 30,32,38' '#E2E-GREETER-READY 1.05' '#typed 2.0' '2.1 splash 30,32,38' '2.2 greeter 30,32,38' '2.3 greeter 30,32,38'
    '2.4 splash 30,32,38' '2.5 splash 30,32,38' '2.6 other 120,118,112' '2.7 light 244,241,234' '#E2E-DESKTOP-SHOWN 2.75' '2.8 light 245,242,235')
tsvm "$W/login-good.tsv" "${good[@]}"
login() { python3 "$E2E/check_handoff.py" --login "$1"; }
check "0074: the login as designed is one picture" bash -c 'python3 "$1" --login "$2" >/dev/null' _ "$E2E/check_handoff.py" "$W/login-good.tsv"
tsvm "$W/login-black.tsv" "${good[@]/2.2 greeter 30,32,38/2.2 black 0,0,0}"
check "0074: a black frame is refused" bash -c '! python3 "$1" --login "$2" >/dev/null' _ "$E2E/check_handoff.py" "$W/login-black.tsv"
tsvm "$W/login-dark.tsv" "${good[@]/2.3 greeter 30,32,38/2.3 blank 10,16,39}"
out=$(login "$W/login-dark.tsv")
check "0074: a frame darker than the login screen's background is refused" grep -q "darker than the login screen's background" <<<"$out"
tsvm "$W/login-flash.tsv" "${good[@]/2.2 greeter 30,32,38/2.2 light 246,243,236}"
out=$(login "$W/login-flash.tsv")
check "0074: a light flash between the login screen and the cover is refused" grep -q 'a light screen before the last dark one' <<<"$out"
tsvm "$W/login-back.tsv" '1.0 greeter 30,32,38' '#typed 2.0' '2.1 splash 30,32,38' '2.2 other 140,140,140' '2.3 other 100,100,100' '2.4 light 245,242,235' '#E2E-DESKTOP-SHOWN 2.45' '2.5 light 245,242,235'
out=$(login "$W/login-back.tsv")
check "0074: a cross-fade that darkens again is refused" grep -q 'not monotonic' <<<"$out"
tsvm "$W/login-text.tsv" "${good[@]/2.2 greeter 30,32,38/2.2 text 26,29,36}"
check "0074: the console with text is refused" bash -c '! python3 "$1" --login "$2" >/dev/null' _ "$E2E/check_handoff.py" "$W/login-text.tsv"
tsvm "$W/login-gap.tsv" '1.0 greeter 30,32,38' '#typed 2.0' '2.1 splash 30,32,38' '3.0 light 245,242,235' '#E2E-DESKTOP-SHOWN 3.05' '3.1 light 245,242,235'
check "0074: a watch too sparse to tell is refused" bash -c '! python3 "$1" --login "$2" >/dev/null' _ "$E2E/check_handoff.py" "$W/login-gap.tsv"
# The default theme's desktop is dark (Night, #14171D, luminance 22): the
# login handed on to it, as ISO E2E run on 506fa94 saw it (the darkest
# screen 22, the last screen the desktop), is one picture.
dark=('1.0 greeter 30,32,38' '#E2E-GREETER-READY 1.05' '#typed 2.0' '2.1 splash 30,32,38' '2.2 greeter 30,32,38' '2.3 splash 30,32,38'
    '2.4 other 25,28,33' '2.5 night 21,24,30' '#E2E-DESKTOP-SHOWN 2.55' '2.6 night 20,23,29')
tsvm "$W/login-night.tsv" "${dark[@]}"
check "0074: the login handed on to the default dark desktop is one picture" env -u HANDOFF_DESKTOP_BASE python3 "$E2E/check_handoff.py" --login "$W/login-night.tsv"
tsvm "$W/login-night-black.tsv" "${dark[@]/2.5 night 21,24,30/2.5 black 0,0,0}"
check "0074: a black frame before the dark desktop is still refused" bash -c '! env -u HANDOFF_DESKTOP_BASE python3 "$1" --login "$2" >/dev/null' _ "$E2E/check_handoff.py" "$W/login-night-black.tsv"
tsvm "$W/login-night-short.tsv" '1.0 greeter 30,32,38' '#typed 2.0' '2.1 splash 30,32,38' '2.2 greeter 30,32,38' '#E2E-DESKTOP-SHOWN 2.25' '2.3 greeter 30,32,38'
out=$(env -u HANDOFF_DESKTOP_BASE python3 "$E2E/check_handoff.py" --login "$W/login-night-short.tsv")
check "0074: the login screen left standing is not the dark desktop" grep -q 'the last screen is not the desktop' <<<"$out"
# ADR 0231: the default theme (Sunset) names its picture: the desktop's
# colour first, then its picture over it, lighter than the login screen
# with its bird. The login handed on to it is one picture; the same end
# where the desktop has no picture is not the desktop.
pic=('1.0 greeter 30,32,38' '#E2E-GREETER-READY 1.05' '#typed 2.0' '2.1 splash 30,32,38' '2.2 greeter 30,32,38' '2.3 splash 30,32,38'
    '2.4 other 27,20,24' '2.5 blank 26,18,22' '#E2E-DESKTOP-SHOWN 2.55' '2.6 other 70,58,66' '2.7 other 98,80,86' '2.8 other 98,80,86')
tsvm "$W/login-picture.tsv" "${pic[@]}"
check "0231: the login handed on to the default desktop's picture is one picture" env -u HANDOFF_DESKTOP_BASE python3 "$E2E/check_handoff.py" --login "$W/login-picture.tsv"
out=$(env -u HANDOFF_DESKTOP_BASE HANDOFF_DESKTOP_PICTURE=0 python3 "$E2E/check_handoff.py" --login "$W/login-picture.tsv")
check "0231: ... and where the desktop has no picture, that end is not the desktop" grep -q 'the last screen is not the desktop' <<<"$out"
tsvm "$W/login-picture-back.tsv" "${pic[@]/2.7 other 98,80,86/2.7 blank 26,18,22}"
out=$(env -u HANDOFF_DESKTOP_BASE python3 "$E2E/check_handoff.py" --login "$W/login-picture-back.tsv")
check "0231: the picture gone again (the colour back) is still refused" grep -q 'a light screen before the last dark one' <<<"$out"
# Main before ADR 0074 (ISO E2E run 47513772777, its handoff.tsv's span
# after the password): the old login screen's light, the console's night
# and its text, then the desktop.
tsvm "$W/login-main.tsv" '#typed 42.689' '42.689 light 218,223,225' '42.942 light 219,224,226' '43.204 night 10,16,39' '43.355 text 10,16,39' \
    '43.485 night 10,16,39' '44.411 light 246,243,236' '#E2E-DESKTOP-SHOWN 46.314' '46.445 light 245,242,236'
check "0074: main's login before this is refused" bash -c '! python3 "$1" --login "$2" >/dev/null' _ "$E2E/check_handoff.py" "$W/login-main.tsv"
# ADR 0181: the picture held from Return to the cover. The night alone
# between the two compositors (ADR 0074's "gap left", passed until now)
# is the bird gone: refused, with how many screens and for how long.
tsvm "$W/login-night.tsv" "${good[@]/2.[23] greeter 30,32,38/2.25 night 26,29,36}"
out=$(login "$W/login-night.tsv")
check "0181: the night alone between the compositors is refused" grep -q 'the picture is gone before the desktop: 2 screen(s) without the Simurgh, 2 of them black or near-black (night x2 (2.25-2.25 s)); the bird gone at 2.25 s, back 0.15 s later' <<<"$out"
# The desktop's pieces on the night before the cover (the island and the
# rail drawn first: a dark screen without the bird) are not the picture.
tsvm "$W/login-pieces.tsv" "${good[@]/2.3 greeter 30,32,38/2.3 dark 29,32,39}"
out=$(login "$W/login-pieces.tsv")
check "0181: the desktop's pieces before the cover are refused" grep -q 'the picture is gone before the desktop: 1 screen(s) without the Simurgh, 0 of them black or near-black (dark x1 (2.30-2.30 s))' <<<"$out"
tsvm "$W/login-nobird.tsv" '1.0 greeter 30,32,38' '#E2E-GREETER-READY 1.05' '#typed 2.0' '2.1 dark 29,32,39' '2.2 other 120,118,112' '2.3 light 244,241,234' '#E2E-DESKTOP-SHOWN 2.35' '2.4 light 245,242,235'
out=$(login "$W/login-nobird.tsv")
check "0181: no bird at all after the password is refused" grep -q 'the Simurgh is never on the screen after the password' <<<"$out"
# Main before ADR 0181 (ISO E2E run 49616659684, 45d3768e, install job,
# boot 1, its handoff.tsv from the password to the desktop): 15 screens of
# the night alone (1.99 s), the island and the rail on it, then the cover.
tsvm "$W/login-main-0181.tsv" '1.0 greeter 30,31,37' '#E2E-GREETER-READY 1.05' '#typed 39.461' '39.461 greeter 30,31,37' \
    '39.636 night 26,29,36' '39.773 night 26,29,36' '39.906 night 26,29,36' '40.032 night 26,29,36' '40.158 night 26,29,36' \
    '40.284 night 26,29,36' '40.408 night 26,29,36' '40.549 night 26,29,36' '40.708 night 26,29,36' '40.838 night 26,29,36' \
    '40.963 night 26,29,36' '41.090 night 26,29,36' '41.220 night 26,29,36' '41.350 night 26,29,36' '41.494 night 26,29,36' \
    '41.622 dark 29,32,39' '41.786 splash 30,33,38' '41.921 dark 36,39,43' '42.051 dark 53,55,59' '42.172 other 65,66,70' \
    '42.326 light 199,197,193' '42.455 light 245,242,236' '#E2E-DESKTOP-SHOWN 42.592' '42.592 light 245,242,236' '42.721 light 245,242,236'
out=$(login "$W/login-main-0181.tsv")
check "0181: main's login before this is refused, the night named" grep -q 'NOT one picture: the picture is gone before the desktop: 16 screen(s) without the Simurgh, 15 of them black or near-black (night x15 (39.64-41.49 s), dark x1 (41.62-41.62 s)); the bird gone at 39.64 s, back 2.15 s later' <<<"$out"
printf 'E2E: E2E-TIME enter-to-desktop 1830\n' >"$W/fast.log"
printf 'E2E: E2E-TIME enter-to-desktop 6100\n' >"$W/slow.log"
lverdict() { # lverdict CODE START TSV LOG
    local out rc
    out=$(e2e_login_verdict "$3" "$4")
    rc=$?
    if [[ $rc == "$1" && $out == "$2"* ]]; then ok; else bad "login verdict $3 $4" "exit $rc: $out"; fi
}
lverdict 0 PASS "$W/login-good.tsv" "$W/fast.log"
lverdict 1 FAIL "$W/login-good.tsv" "$W/slow.log"
lverdict 1 FAIL "$W/login-good.tsv" "$W/silent.log"
lverdict 1 FAIL "$W/login-dark.tsv" "$W/fast.log"
lverdict 1 FAIL "$W/none.tsv" "$W/fast.log"
out=$(e2e_login_verdict "$W/login-good.tsv" "$W/slow.log")
check "0074: a slow login says how slow, and the gate" grep -q 'took 6100 ms, over the gate of 4500 ms' <<<"$out"
out=$(e2e_login_verdict "$W/login-good.tsv" "$W/fast.log")
check "0074: a pass says how fast" grep -q 'in 1830 ms (gate 4500 ms' <<<"$out"
check "0074: the gate is well under the third-party distro's 7.5 s" test "$E2E_ENTER_GATE_MS" -lt 7500
# The gate per runner CPU class (ADR 0074, amendment "a gate per runner
# CPU class"; ADR 0051): the run's timings.tsv's cpu row picks it.
for c in "${!E2E_ENTER_GATES_MS[@]}"; do
    check "0074: the gate of $c is well under the third-party distro's 7.5 s" test "${E2E_ENTER_GATES_MS[$c]}" -lt 7500
    check "0074: the gate of $c is a class host-cpu.sh can name (lower case, no marks)" bash -c '[[ $1 == "${1,,}" && $1 != *"("* && $1 != *" @ "* ]]' _ "$c"
done
printf 'cpu\tAMD EPYC 7763\t4\tAMD EPYC 7763 64-Core Processor\ninstall\t300\tended\n' >"$W/t-7763.tsv"
printf 'cpu\tAMD EPYC 9V45\t4\tAMD EPYC 9V45 96-Core Processor\n' >"$W/t-9v45.tsv"
printf 'cpu\tIntel Xeon 9999Z\t4\tIntel(R) Xeon(R) 9999Z\n' >"$W/t-other.tsv"
printf 'install\t300\tended\n' >"$W/t-none.tsv"
printf 'E2E: E2E-TIME enter-to-desktop 5284\n' >"$W/run-7763.log"   # ISO E2E run 48349861918, AMD EPYC 7763
printf 'E2E: E2E-TIME enter-to-desktop 4300\n' >"$W/mid.log"
printf 'E2E: E2E-TIME enter-to-desktop 7000\n' >"$W/slower.log"
check "0074: e2e_enter_gate reads the class from the cpu row" test "$(e2e_enter_gate "$W/t-7763.tsv")" = "${E2E_ENTER_GATES_MS["amd epyc 7763"]}"$'\t'"AMD EPYC 7763"
lverdict3() { # lverdict3 CODE START TSV LOG TIMINGS
    local out rc
    out=$(e2e_login_verdict "$3" "$4" "$5")
    rc=$?
    if [[ $rc == "$1" && $out == "$2"* ]]; then ok; else bad "login verdict $3 $4 $5" "exit $rc: $out"; fi
}
lverdict3 0 PASS "$W/login-good.tsv" "$W/run-7763.log" "$W/t-7763.tsv"
lverdict3 1 FAIL "$W/login-good.tsv" "$W/slower.log" "$W/t-7763.tsv"
lverdict3 1 FAIL "$W/login-good.tsv" "$W/run-7763.log" "$W/t-9v45.tsv"
# ADR 0305: the AMD EPYC 9V74's first run of this tree (ISO E2E run
# 51566237201, attempt 2) passes on its own gate; 6100 ms does not.
printf 'cpu\tAMD EPYC 9V74\t4\tAMD EPYC 9V74 96-Core Processor\n' >"$W/t-9v74.tsv"
printf 'E2E: E2E-TIME enter-to-desktop 4636\n' >"$W/run-9v74.log"
printf 'E2E: E2E-TIME enter-to-desktop 6100\n' >"$W/over-9v74.log"
check "0305: the AMD EPYC 9V74 has the gate ADR 0074's rule gives its first run (4636 ms + 25 %, up to 250 ms)" test "${E2E_ENTER_GATES_MS["amd epyc 9v74"]:-}" = "$(( (4636 * 125 / 100 + 249) / 250 * 250 ))"
lverdict3 0 PASS "$W/login-good.tsv" "$W/run-9v74.log" "$W/t-9v74.tsv"
lverdict3 1 FAIL "$W/login-good.tsv" "$W/over-9v74.log" "$W/t-9v74.tsv"
lverdict3 1 FAIL "$W/login-good.tsv" "$W/mid.log" "$W/t-9v45.tsv"
lverdict3 1 FAIL "$W/login-good.tsv" "$W/run-7763.log" "$W/t-other.tsv"
lverdict3 1 FAIL "$W/login-good.tsv" "$W/run-7763.log" "$W/t-none.tsv"
lverdict3 1 FAIL "$W/login-good.tsv" "$W/run-7763.log" ""
lverdict3 0 PASS "$W/login-good.tsv" "$W/fast.log" "$W/t-9v45.tsv"
lverdict3 1 FAIL "$W/login-dark.tsv" "$W/fast.log" "$W/t-7763.tsv"
out=$(e2e_login_verdict "$W/login-good.tsv" "$W/slower.log" "$W/t-7763.tsv")
check "0074: a slow login names the gate and its class" grep -q "took 7000 ms, over the gate of ${E2E_ENTER_GATES_MS["amd epyc 7763"]} ms (AMD EPYC 7763)" <<<"$out"
out=$(e2e_login_verdict "$W/login-good.tsv" "$W/run-7763.log" "$W/t-other.tsv")
check "0074: a class with no gate of its own is held to E2E_ENTER_GATE_MS, and says so" grep -q "over the gate of $E2E_ENTER_GATE_MS ms (Intel Xeon 9999Z, a class with no gate of its own)" <<<"$out"
check "0074: no class has a gate over E2E_ENTER_GATE_MS without a run behind it in the ADR" bash -c '
    for c in "$@"; do grep -qiF "$c" "$0" || exit 1; done' "$ROOT/docs/adr/0074-from-the-password-to-the-desktop-one-fast-picture.md" "${!E2E_ENTER_GATES_MS[@]}"

# --- the desktop complete: the cover gone by its own word (ADR 0074) --------
not() { ! "$@"; }
# hyprctl layers as Hyprland prints it, and as -j prints it.
lay_plain() { # lay_plain NAMESPACE...
    local n
    echo 'Monitor Virtual-1:'
    for n in "$@"; do printf '    Layer 5a3c: xywh: 0 0 1280 800, namespace: %s, pid: 812\n' "$n"; done
}
lay_json() { # lay_json NAMESPACE...
    local n
    printf '{"Virtual-1": {"levels": {"2": ['
    for n in "$@"; do printf '{"address": "0x5a3c", "namespace": "%s", "pid": 812},' "$n"; done
    printf ']}}}\n'
}
RD=$W/run-user; mkdir -p "$RD"
for fmt in lay_plain lay_json; do
    rm -f "$RD/simurvan-handoff-done"
    # Run 48349861918: the island and the rail listed, the cover not yet
    # (its first frame still being drawn): not the desktop complete.
    check "0074 ($fmt): island and rail listed before the cover's first frame is not the desktop complete" \
        not e2e_desktop_complete "$($fmt simurvan-wallpaper simurvan-island simurvan-rail)" "$RD"
    check "0074 ($fmt): the cover up is not the desktop complete" \
        not e2e_desktop_complete "$($fmt simurvan-wallpaper simurvan-island simurvan-rail simurvan-cover)" "$RD"
    check "0074 ($fmt): the shell's layers are listed all the same (login-to-shell-layers)" \
        e2e_shell_layers_listed "$($fmt simurvan-wallpaper simurvan-island simurvan-rail)"
    touch "$RD/simurvan-handoff-done"
    check "0074 ($fmt): the cover's mark with its layer still listed is not yet complete" \
        not e2e_desktop_complete "$($fmt simurvan-island simurvan-rail simurvan-cover)" "$RD"
    check "0074 ($fmt): the cover gone by its mark, island and rail listed: complete" \
        e2e_desktop_complete "$($fmt simurvan-wallpaper simurvan-island simurvan-rail)" "$RD"
    check "0074 ($fmt): no rail is never complete" \
        not e2e_desktop_complete "$($fmt simurvan-wallpaper simurvan-island)" "$RD"
done

# --- the wiring in the real scripts ----------------------------------------
G=$E2E/iso-guest.sh D=$E2E/dual-guest.sh X=$E2E/iso-x86_64.sh B=$E2E/dualboot-x86_64.sh L=$E2E/dual-live.sh
flat() { tr '\n' ' ' <"$1" | tr -s ' '; }
body() { sed -n "/^$2() {/,/^}/p" "$1" | tr '\n' ' ' | tr -s ' '; }
for f in "$G" "$D"; do
    n=$(basename "$f")
    check "$n sources handoff-lib.sh" grep -q '^source "$(dirname -- "${BASH_SOURCE\[0\]}")/handoff-lib.sh"' "$f"
    check "$n says its hops" grep -q 'say "E2E-HANDOFF-HOPS $(e2e_handoff_hops /)"' "$f"
    check "$n says when the desktop is up" grep -q 'say "E2E-DESKTOP-SHOWN"' "$f"
done
check "iso-guest.sh says its hops before the password is asked" grep -q 'E2E-HANDOFF-HOPS .* say "E2E-GREETER-READY"' <<<"$(body "$G" login_screen)"
check "iso-guest.sh says the desktop is up once both layers are seen, after the password" \
    grep -q 'say "E2E-GREETER-READY".*e2e_shell_layers_listed.*e2e_desktop_complete.*shown=.*if \[\[ -n $shown \]\]; then say "E2E-DESKTOP-SHOWN"' <<<"$(body "$G" login_screen)"
check "dual-guest.sh says its hops before the password is asked, the desktop after" \
    grep -q 'E2E-HANDOFF-HOPS .* say "E2E-GREETER-READY" .* e2e_desktop_layers saman.* say "E2E-DESKTOP-SHOWN"' <<<"$(body "$D" greeter_login)"
check "iso-guest.sh writes on tty1 only through E2E_TTY1" test "$(grep -c '/dev/tty1' "$G")" -eq 1
check "say writes on tty1 only while E2E_TTY1 is set" grep -q 'if ((E2E_TTY1)); then printf .* >/dev/tty1' <<<"$(body "$G" say)"
check "boot 1 of the canary chain starts with tty1 quiet, before any stage" \
    grep -q 'if \[\[ $chain == canary && $stage == 1 \]\]; then E2E_TTY1=0 fi .*e2e_boot_screen_quit 5000.* case $stage in' <<<"$(flat "$G")"
check "tty1 is the test's again once the desktop is up" grep -q 'say "E2E-DESKTOP-SHOWN" fi E2E_TTY1=1' <<<"$(body "$G" login_screen)"
check "iso-x86_64.sh serves handoff-lib.sh to the guest" grep -q 'install -m644 "$HERE/handoff-lib.sh" "$WORK/www/guest/handoff-lib.sh"' "$X"
check "dualboot-x86_64.sh serves handoff-lib.sh" grep -q 'install -m644 "$HERE/handoff-lib.sh" "$WORK/www/handoff-lib.sh"' "$B"
check "dual-live.sh fetches it and puts it beside dual-guest.sh" bash -c \
    "grep -q 'e2e_fetch \"\$B/handoff-lib.sh\" /root/handoff-lib.sh' '$L' && grep -q 'install -m644 /root/handoff-lib.sh /mnt/root/e2e/handoff-lib.sh' '$L'"
for f in "$X" "$B"; do
    n=$(basename "$f")
    check "$n sources handoff-lib.sh" grep -q '^source "$HERE/handoff-lib.sh"' "$f"
    check "$n watches boot 1 on to the desktop" grep -q 'QMP_WATCH=$watch QMP_WATCH_UNTIL=E2E-DESKTOP-SHOWN QMP_WATCH_MARKS=E2E-GREETER-READY QMP_WATCH_TAIL=2 QMP_WATCH_LIMIT=180' "$f"
    check "$n types the password on the watched boot (the typed mark)" grep -qF '"$log" E2E-GREETER-READY "$' <<<"$(flat "$f")"
done
check "dualboot-x86_64.sh judges boot 1's handoff to the desktop" grep -q 'if verdict=$(e2e_handoff_verdict "$WORK/handoff.tsv" "$WORK/boot1.log"); then' "$B"
check "dualboot-x86_64.sh still judges ADR 0040's part (its passphrase's boot screen)" grep -q 'verdict=$(python3 "$HERE/check_handoff.py" "$WORK/handoff.tsv")' "$B"
check "0180: iso-x86_64.sh judges boot 1's password to the desktop alone" grep -q 'if verdict=$(e2e_handoff_verdict "$WORK/handoff.tsv" "$WORK/boot1.log" nosplash); then' "$X"
check "0180: iso-x86_64.sh judges boot 1 straight to the login screen" grep -q 'elif verdict=$(python3 "$HERE/check_handoff.py" --nosplash "$WORK/handoff.tsv"); then' "$X"
check "iso-x86_64.sh fails the run on a FAIL verdict" grep -q 'e2e_handoff_verdict .* else say "$verdict (handoff.tsv, shots/boot1-handoff-\*.png)" ok=0 fi' <<<"$(flat "$X")"
check "dualboot-x86_64.sh's FAIL verdict reaches host.log as E2E: FAIL" grep -q 'e2e_handoff_verdict .* echo "E2E: $verdict' <<<"$(flat "$B")"
for f in "$X" "$B"; do
    check "0074: $(basename "$f") judges the login as one fast picture" grep -q 'if verdict=$(e2e_login_verdict "$WORK/handoff.tsv" "$WORK/boot1.log"\( "$WORK/timings.tsv"\)\?); then' "$f"
done
check "0074: iso-x86_64.sh fails the run on it" grep -q 'e2e_login_verdict .* else say "$verdict (handoff.tsv, shots/boot1-handoff-\*.png)" ok=0 fi' <<<"$(flat "$X")"
for f in "$G" "$D"; do
    check "0074: $(basename "$f") says Return to the desktop's time" grep -q 'say "E2E-TIME enter-to-desktop ${BASH_REMATCH\[1\]}"' "$f"
done
check "0074: iso-guest.sh says the desktop is up only once the cover is gone by its own word" grep -q 'if e2e_desktop_complete "$lay" "/run/user/$(id -u saman)"; then shown=.*say "E2E-DESKTOP-SHOWN"' <<<"$(body "$G" login_screen)"
check "0074: iso-guest.sh times login-to-shell-layers to the layers, not to the cover's going" grep -q 'e2e_shell_layers_listed "$lay" && layers_at=.*-v b="$layers_at"' <<<"$(body "$G" login_screen)"
check "0074: gpu-guest.sh's desktop is complete only once the cover is gone by its own word" grep -q '"simurvan-cover".*\[\[ -e $urun/simurvan-handoff-done \]\]' <<<"$(body "$E2E/gpu-guest.sh" shell_drawn)"
check "0074: the mark the tests wait for is the one the cover leaves" bash -c 'grep -qF "root.runDir + \"/simurvan-handoff-done\"" "$1" && grep -qF "doneMark.running = true" "$1"' _ "$ROOT/shell/greeter/HandoffCover.qml"
check "0074: iso-x86_64.sh gates the login on its runner's CPU class" grep -q 'e2e_login_verdict "$WORK/handoff.tsv" "$WORK/boot1.log" "$WORK/timings.tsv"' "$X"
check "0074: iso-x86_64.sh writes the cpu row first, into the timings the gate reads" grep -q 'bash "$HERE/../ci/host-cpu.sh" >"$WORK/timings.tsv"' "$X"
check "0074: the speed line the guests read is the one the cover writes" bash -c 'grep -qF "\"SIMURVAN-HANDOFF enter-to-desktop=\"" "$1" && grep -qF "simurvan-handoff" "$2"' _ "$ROOT/shell/greeter/HandoffCover.qml" "$E2E/handoff-lib.sh"
check "qmp_shots.py writes the typed mark after the keys" grep -q 'typed = True .* watcher.note("typed", time.time() - t0)' <<<"$(flat "$E2E/qmp_shots.py")"

# --- the judge's colours -----------------------------------------------------
night=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import check_handoff as c; print("%02x%02x%02x" % c.NIGHT, " ".join(c.NOT_HELD))' "$E2E")
check "the judge's night is the greeter's background (ADR 0040)" grep -q "background_color = \"rgb(${night%% *})\"" "$ROOT/system/usr/share/simurvan/greeter/hyprland.lua"
same "a frame not held is black, night, text or blank" "${night#* }" "black night text blank"

printf '%s passed, %s failed\n' "$PASSED" "$FAILED"
((FAILED == 0))
