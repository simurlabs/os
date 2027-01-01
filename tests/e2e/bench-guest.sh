#!/usr/bin/env bash
# The login bench's guest (bench-x86_64.sh): runs on every boot of the
# installed system (bench-e2e.service). It never polls the session while a
# login is timed: it only follows the journal (journalctl -f), so the bench
# itself takes nothing from the CPU the login runs on (the ISO E2E's guest
# asks hyprctl through runuser while the desktop starts, five sessions in
# 4 s on run 48369392699).
#
# Each boot:
#   1. waits for the login screen's record ("the login screen is on the
#      screen", bin/greeter) and says E2E-GREETER-READY on the serial
#      console; the runner types the password and Return (qmp_shots.py);
#   2. waits for the desktop's speed line (SIMURVAN-HANDOFF, ADR 0074: the
#      cover gone, the desktop complete), says E2E-DESKTOP-SHOWN;
#   3. reads the times of this boot's login path from the journal and from
#      systemd's own timestamps, all on the kernel's monotonic clock, and
#      says them as one line: "E2E-BENCH boot=N key=value ...";
#   4. puts the desktop under memory pressure (pressure.sh, ADR 0394),
#      after the timed login, and says its line: "E2E-PRESSURE ...";
#   5. powers the machine off (the runner's QEMU has -no-reboot).
#
# Keys (ms; "-" when the line or the unit is not there on this system):
#   k_initrd       kernel start -> the initramfs' systemd started (the
#                  kernel's own start, unpacking the boot image among it;
#                  ADR 0408)
#   k_root         kernel start -> the installed system's systemd started
#                  (the initramfs done)
#   initramfs_kb   the boot image's size (KB, /boot/initramfs-linux.img)
#   k_users        kernel start -> systemd-user-sessions active
#   users_to_quit  systemd-user-sessions active -> plymouth-quit started
#                  (what waits between them on the way to the login screen)
#   k_quit         kernel start -> plymouth-quit done
#   k_greetd       kernel start -> greetd active
#   k_greeter      kernel start -> the login screen's record (bin/greeter;
#                  it looked every 0.5 s before ADR 0076: the runner's
#                  screens are the fair measure, bench-x86_64.sh)
#   e_session      Return -> pam_unix opened the person's session (greetd)
#   e_manager      Return -> user@UID.service active (the user manager up)
#   e_hyprland     Return -> the desktop's Hyprland said Welcome
#   e_first        Return -> the desktop's first frame on every screen (the
#                  speed line's first=; "-" where the line has none)
#   e_desktop      Return -> the desktop complete (enter-to-desktop=)
#   e_STEP         Return -> each step of the speed line (compositor,
#                  shell, wallpaper, island, rail)
#   e_shell_watch  Return -> shell-watch's "the shell is on the screen"
#   limit          the speed line's limit= (yes: the cover gave up waiting)
#
# Never run this on a real machine: it powers it off.
set -uo pipefail

STATE=/var/log/e2e
mkdir -p -- "$STATE"
n=$(($(cat -- "$STATE/boots" 2>/dev/null || echo 0) + 1))
echo "$n" >"$STATE/boots"
sync

say() { printf 'E2E: %s\n' "$*"; printf '%s\n' "$*" >>"$STATE/log"; }
bye() { sync; systemctl poweroff; exit 0; }

# follow TAG REGEX SECONDS: 0 once a line of TAG matching REGEX is in this
# boot's journal (already there, or written within SECONDS).
follow() {
    timeout "$3" journalctl -b -f -n all -q --no-pager -o cat -t "$1" 2>/dev/null | grep -m1 -qE -- "$2"
}

say "bench boot $n"
if ! follow simurvan-greeter 'is on the screen' 180; then
    say "E2E-BENCH boot=$n error=no-greeter"
    bye
fi
say "E2E-GREETER-READY"
if ! follow simurvan-handoff '^SIMURVAN-HANDOFF ' 120; then
    say "E2E-BENCH boot=$n error=no-handoff-line"
    bye
fi
say "E2E-DESKTOP-SHOWN"

# A unit's timestamp property, in µs on the monotonic clock (0: never).
prop() { systemctl show -P "$2" -- "$1" 2>/dev/null; }
# The first line of TAG matching REGEX this boot, as
# "MONO_US<TAB>REALTIME_US<TAB>MESSAGE". The JSON's fields come in any
# order: MESSAGE is read up to its own closing quote (an escaped quote
# inside it kept as written), never to the last quote of the line.
jline() {
    journalctl -b -q --no-pager -o json -t "$1" --output-fields=__MONOTONIC_TIMESTAMP,__REALTIME_TIMESTAMP,MESSAGE 2>/dev/null |
        while IFS= read -r l; do
            m=$(sed -n 's/.*"MESSAGE":"\(\([^"\\]\|\\.\)*\)".*/\1/p' <<<"$l")
            grep -qE -- "$2" <<<"$m" || continue
            printf '%s\t%s\t%s\n' "$(sed -n 's/.*"__MONOTONIC_TIMESTAMP":"\([0-9]*\)".*/\1/p' <<<"$l")" \
                "$(sed -n 's/.*"__REALTIME_TIMESTAMP":"\([0-9]*\)".*/\1/p' <<<"$l")" "$m"
            break
        done
}
ms() { [[ -n ${1:-} && ${1:-0} != 0 ]] && echo $(($1 / 1000)) || echo -; }
diff_ms() { [[ -n ${1:-} && -n ${2:-} && ${1:-0} != 0 && ${2:-0} != 0 ]] && echo $((($2 - $1) / 1000)) || echo -; }

initrd=$(systemctl show -P InitRDTimestampMonotonic 2>/dev/null)
root=$(systemctl show -P UserspaceTimestampMonotonic 2>/dev/null)
image_b=$(stat -c %s /boot/initramfs-linux.img 2>/dev/null)
image_kb=-
[[ $image_b =~ ^[0-9]+$ ]] && image_kb=$((image_b / 1024))
users=$(prop systemd-user-sessions.service ActiveEnterTimestampMonotonic)
quit_start=$(prop plymouth-quit.service InactiveExitTimestampMonotonic)
quit_done=$(prop plymouth-quit.service InactiveEnterTimestampMonotonic)
greetd=$(prop greetd.service ActiveEnterTimestampMonotonic)
greeter=$(jline simurvan-greeter 'is on the screen' | cut -f1)

# Return, on the monotonic clock: SIMURVAN_ENTER_AT (ms since the epoch,
# the login screen's Date.now() at Return, in greetd's start_session as the
# greeter's Quickshell logged it), less the journal's own realtime minus
# monotonic of the speed line.
handoff=$(jline simurvan-handoff '^SIMURVAN-HANDOFF ')
h_mono=$(cut -f1 <<<"$handoff")
h_real=$(cut -f2 <<<"$handoff")
line=$(cut -f3- <<<"$handoff")
enter_at=$(journalctl -b -q --no-pager -o cat -t simurvan-greeter-qs 2>/dev/null | grep -oE 'SIMURVAN_ENTER_AT=[0-9]+' | tail -n1 | cut -d= -f2)
enter=''
[[ -n $enter_at && -n $h_mono && -n $h_real ]] && enter=$((enter_at * 1000 - (h_real - h_mono)))

uid=$(id -u saman 2>/dev/null)
session=$(jline greetd 'session opened for user saman' | cut -f1)
manager=$(prop "user@$uid.service" ActiveEnterTimestampMonotonic)
hyprland=$(jline simurvan-session 'Welcome to Hyprland' | cut -f1)
watch=$(jline simurvan-shell-watch 'the shell is on the screen' | cut -f1)

field() { sed -n "s/.*[ ]$1=\([^ ]*\).*/\1/p" <<<" $line"; }
out="boot=$n k_initrd=$(ms "$initrd") k_root=$(ms "$root") initramfs_kb=$image_kb k_users=$(ms "$users") users_to_quit=$(diff_ms "$users" "$quit_start") k_quit=$(ms "$quit_done")"
out+=" k_greetd=$(ms "$greetd") k_greeter=$(ms "$greeter")"
out+=" e_session=$(diff_ms "$enter" "$session") e_manager=$(diff_ms "$enter" "$manager") e_hyprland=$(diff_ms "$enter" "$hyprland")"
first=$(field first)
[[ $first =~ ^[0-9]+$ ]] || first=-
desktop=$(field enter-to-desktop)
[[ $desktop =~ ^[0-9]+$ ]] || desktop=-
out+=" e_first=$first e_desktop=$desktop"
IFS=, read -r -a steps <<<"$(field steps)"
for st in "${steps[@]}"; do
    [[ $st =~ ^([a-z]+):([0-9]+)$ ]] && out+=" e_${BASH_REMATCH[1]}=${BASH_REMATCH[2]}"
done
out+=" e_shell_watch=$(diff_ms "$enter" "$watch") limit=$(field limit)"
say "E2E-BENCH $out"
say "NOTE speed line: $line"
# ADR 0394: after the timed login (never while it is timed), memory
# pressure on this desktop: an app in app.slice that takes memory zram
# cannot shrink, the desktop asked the whole time; at most 120 s.
if [[ -x /root/e2e/pressure.sh ]]; then
    say "E2E-PRESSURE $(/root/e2e/pressure.sh saman 120 2>&1 | tail -n 1)"
fi
bye
