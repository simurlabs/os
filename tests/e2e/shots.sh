#!/bin/sh
# Run inside the Hyprland session of the screenshot VM (started from
# user.lua). Takes real screenshots of the simurvan desktop with grim.
D=/tmp/simurvan-shots
mkdir -p "$D"
IPC="qs -p /usr/share/simurvan/shell ipc call shell"
step() { sleep "$1"; grim "$D/$2.png" 2>>"$D/shots.log"; echo "shot $2" >>"$D/shots.log"; }

step "${SHOT_WAIT:-300}" 1-desktop
foot -e sh -c 'simurvan doctor; echo; simurvan status; exec sleep 3600' &
step 90 2-terminal
$IPC barmode; step 60 3-bar-mode; $IPC barmode
$IPC toggle power; step 60 4-power; $IPC close
$IPC projects; step 60 5-projects; $IPC close
SIMURVAN_THEME=lajvard /usr/share/simurvan/bin/setup-user >/dev/null 2>&1
step 90 6-lajvard
$IPC barmode; step 60 7-lajvard-bar-mode; $IPC barmode
qs log -p /usr/share/simurvan/shell >"$D/quickshell.log" 2>&1
touch "$D/done"
