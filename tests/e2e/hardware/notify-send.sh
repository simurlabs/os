#!/bin/sh
# A stand-in notify-send for the hardware harness (ADR 0068 decision 7):
# hardware-guest.sh and the harness's cargo test put it in front of the
# real one, as `notify-send`, and run the desktop's notice
# (system/usr/share/simurvan/bin/hardware-notice) once. Each notification
# is one line appended to $HW_NOTICE_OUT, `[URGENCY] TITLE: BODY`, and it
# prints an id, as notify-send -p does. Never on a real desktop.
u=normal
while [ $# -gt 0 ]; do
    case $1 in
        -u) u=$2; shift 2 ;;
        -a | -i | -r | -t | -c | -h) shift 2 ;;
        --) shift; break ;;
        -*) shift ;;
        *) break ;;
    esac
done
printf '[%s] %s: %s\n' "$u" "${1-}" "${2-}" >>"${HW_NOTICE_OUT:?}"
echo 1
