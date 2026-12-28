# shellcheck shell=bash
# shellcheck disable=SC2015  # `A && ok || bad` is intended: ok never fails
# Every panel of the Simurvan desktop shell at work on the installed system
# (ADR 0228): sourced by iso-guest.sh, run on boot 1 of the canary chain in
# saman's real Hyprland session with the real shell, after the desktop's
# own keys (desktop_actions). Each panel gets the devices it needs made
# here, virtual but driven through the kernel and the daemons a real one
# goes through, and is driven through the path the shell itself takes:
#
#   - opened by its own key (actions.json, typed by the runner through
#     QEMU: E2E-KEYS {super-ctrl-w}), its page read back from the shell
#     (`qs ipc call shell page`), its screen taken (shots/panel-NAME.png),
#     closed with Escape;
#   - where the panel acts by keys, those keys typed into it (Wi-Fi:
#     1, the password, Enter; Delete twice forgets; Sound: 4, M, Right;
#     Media: Space, Right, Up, 5; Notifications: M; Keyboard: Right, Enter;
#     New project: a git folder's name, Enter)
#     and the system's state read back;
#   - the commands its service runs (simurvan wifi ..., simurvan keyboard
#     set, hyprctl switchxkblayout, simurvan monitors try|revert, simurvan
#     dnd, ...) run from inside the Hyprland session as the shell runs them
#     (in_session: polkit sees the person's session), and the state read
#     back from the daemons (NetworkManager, PipeWire, UPower, MPRIS,
#     Hyprland, logind).
#
# Devices: Wi-Fi is two mac80211_hwsim radios, the second an access point
# (wpa_supplicant in AP mode, systemd-networkd's DHCP server, both already
# on every machine), the first NetworkManager's; sound is PipeWire null
# sinks and a null source; a battery is the kernel's test_power; media is
# mpris_player.py on the session bus. Bluetooth has no controller: the
# installed packages carry no controller emulator for hci_vhci, so the
# panel is checked against BlueZ with no adapter (what it says then), and
# power, scan and pairing are not proven here.
#
# Lines (serial, grep-able in the job's log; the runner also prints the
# PANEL lines while the VM runs):
#   E2E: PANELS: system up ...                      once the desktop answers
#   E2E: PASS|FAIL panel NAME: <check>              each check
#   E2E: PANEL NAME: PASS n/n | FAIL k/n <reason>   each panel, when done
#   E2E: PANELS: k of 16 panels passed ...          the total
# A failed check is a FAIL of iso-guest.sh (FAILS), so the chain and the
# job fail. Everything made is undone before the boot goes on.

PANELS_SRC=$(dirname -- "${BASH_SOURCE[0]}")
PANELS_DIR=/tmp/e2e-panels
PANELS_SHELL=/usr/share/simurvan/shell
PANELS_SSID=Simurvan-Panels
PANELS_PASS=panelspass42
PANELS_WRONG=wrongpass42
declare -A PANEL_OK=() PANEL_ALL=() PANEL_WHY=()
PANEL_NAME=''
PANELS_TIMEDOUT=0

pok() { # pok CHECK: one check of PANEL_NAME passed
    PANEL_OK[$PANEL_NAME]=$((${PANEL_OK[$PANEL_NAME]:-0} + 1))
    PANEL_ALL[$PANEL_NAME]=$((${PANEL_ALL[$PANEL_NAME]:-0} + 1))
    pass "panel $PANEL_NAME: $1"
}
pbad() { # pbad CHECK [DETAIL]: one check of PANEL_NAME failed
    PANEL_ALL[$PANEL_NAME]=$((${PANEL_ALL[$PANEL_NAME]:-0} + 1))
    [[ -n ${PANEL_WHY[$PANEL_NAME]:-} ]] || PANEL_WHY[$PANEL_NAME]=$1
    fail "panel $PANEL_NAME: $1" "${2:-}"
}
panel_begin() { PANEL_NAME=$1; }
panel_end() { # panel_end NAME: its one line
    local n=$1 ok=${PANEL_OK[$1]:-0} all=${PANEL_ALL[$1]:-0}
    if ((all > 0 && ok == all)); then
        say "PANEL $n: PASS $ok/$all"
    else
        say "PANEL $n: FAIL $ok/$all ${PANEL_WHY[$n]:-no check ran}"
    fi
}

# saman's session (iso-guest.sh: saman_env), found once before the panels:
# every as_saman below (qs ipc, hyprctl, playerctl, wpctl, simurvan status)
# reaches the shell, Hyprland and the session bus through it.
panels_session() {
    if saman_env; then
        say "PANELS: saman's session: ${SAMAN_ENV[*]}"
    else
        say "PANELS: saman's session is missing ${SAMAN_ENV_MISSING}: commands run as saman cannot reach the shell, Hyprland or the session bus"
        return 1
    fi
}

# The shell's IPC, as the keys run it (keys.lua: qs -p ... ipc call shell).
qs_ipc() { as_saman qs -p "$PANELS_SHELL" ipc call shell "$@" 2>/dev/null; }
page_is() { # page_is PAGE: the shell answers and PAGE is open ("" none)
    local now
    now=$(qs_ipc page) || return 1
    [[ ${now//[[:space:]]/} == "$1" ]]
}
layer_up() { # layer_up NAMESPACE: a layer of that namespace is on the screen
    # The menu's and the panels' layers are always there (ADR 0245, 0246):
    # closed on the background level ("0"), open on the overlay ("3").
    # shellcheck disable=SC2016  # $n is jq's, not the shell's
    local q='[.. | objects | select(.namespace? == $n)] | length > 0'
    # shellcheck disable=SC2016
    [[ $1 == simurvan-panel || $1 == simurvan-menu ]] && q='[.[]?.levels["3"]?[]? | select(.namespace? == $n)] | length > 0'
    as_saman hyprctl -j layers 2>/dev/null | jq -e --arg n "$1" "$q" >/dev/null 2>&1
}
layer_gone() { ! layer_up "$1"; }
keys() { # keys SPEC [PAUSE]: the runner types SPEC (qmp_shots.py), then a pause
    say "E2E-KEYS $1"
    sleep "${2:-1.5}"
}

# in_session SECONDS [--stdin FILE] CMD...: CMD run by Hyprland (inside
# saman's logind session, as the shell and the keys run commands), its
# exit code returned, its output in $PANELS_DIR/out and /err. Each job has
# a file name of its own (mktemp): a counter would not be shared by the
# subshells that run one ($(kb_get), kb_get | jq), and a later job of the
# same number took the earlier one's .rc and output, its script rewritten
# while Hyprland's bash still read it. A job not done in SECONDS is
# stopped with what it started, PANELS_TIMEDOUT=1 and exit 124. Hyprland
# answers the dispatch before it runs the job, and wait_until counts whole
# seconds, so a job can still be unstarted when its time is up: the .stop
# mark is made before the .pid is read, and the job writes its .pid before
# it reads the mark, so either the job is found and stopped here or it
# ends unrun when Hyprland starts it later (before, such a job ran on after
# its check had failed it, unstopped).
tree_kill() { # tree_kill PID: PID and everything it started, each held
    # (SIGSTOP) before its children are read, so none starts one unseen
    local c
    kill -STOP "$1" 2>/dev/null || return 0
    for c in $(pgrep -P "$1" 2>/dev/null); do tree_kill "$c"; done
    kill "$1" 2>/dev/null
    kill -CONT "$1" 2>/dev/null
}
in_session() {
    local limit=$1 input=/dev/null n rc sh
    shift
    if [[ $1 == --stdin ]]; then input=$2; shift 2; fi
    PANELS_TIMEDOUT=0
    sh=$(mktemp --suffix=.sh "$PANELS_DIR/job-XXXXXXXX") || return 125
    n=${sh%.sh}
    rm -f -- "$n.rc" "$n.out" "$n.err" "$n.pid" "$n.stop"
    {
        printf '#!/bin/bash\n'
        printf 'echo "$$" >%q\n' "$n.pid"
        printf '[[ -e %q ]] && exit 0\n' "$n.stop"
        printf '%q ' "$@"
        printf '<%q >%q 2>%q\n' "$input" "$n.out" "$n.err"
        printf 'echo $? >%q && mv %q %q\n' "$n.tmp" "$n.tmp" "$n.rc"
    } >"$n.sh"
    chown saman "$n.sh"
    chmod 700 "$n.sh"
    as_saman hyprctl dispatch "hl.dsp.exec_cmd(\"$n.sh\")" >"$n.dispatch" 2>&1
    if ! wait_until "$limit" test -e "$n.rc"; then
        PANELS_TIMEDOUT=1
        : >"$n.stop"
        [[ -s $n.pid ]] && tree_kill "$(cat "$n.pid")"
        printf 'not done in %s s, stopped (hyprctl dispatch said: %s): %s\n' "$limit" "$(tr '\n' ' ' <"$n.dispatch")" "$*" >>"$n.err"
    fi
    cp -f -- "$n.out" "$PANELS_DIR/out" 2>/dev/null || : >"$PANELS_DIR/out"
    cp -f -- "$n.err" "$PANELS_DIR/err" 2>/dev/null || : >"$PANELS_DIR/err"
    rc=$(cat "$n.rc" 2>/dev/null || echo 124)
    ((PANELS_TIMEDOUT)) && rc=124
    {
        echo "--- panels: in session: $* (exit $rc)"
        head -c 2000 "$PANELS_DIR/out"
        head -c 2000 "$PANELS_DIR/err"
    } >>"$STATE/log"
    return "$rc"
}
out() { cat "$PANELS_DIR/out"; }
err() { tr '\n' ' ' <"$PANELS_DIR/err" | sed 's/^error: //; s/ *$//'; }

# The key actions.json binds to a panel ("CTRL + W"), as the runner's
# keys: {super-ctrl-w}; empty for one the runner cannot type on this
# keyboard (SUPER+/ is Shift+7 on the German keyboard this VM installs).
panel_bind() { jq -r --arg id "panel:$1" 'first(.actions[] | select(.id == $id) | .bind) // empty' /usr/share/simurvan/actions.json 2>/dev/null; }
chord_of() {
    local b=${1// /} k mods='' m
    local -a parts
    IFS=+ read -ra parts <<<"$b"
    ((${#parts[@]})) || return 0
    k=${parts[-1]}
    for m in "${parts[@]:0:${#parts[@]}-1}"; do mods+="${m,,}-"; done
    case $k in
        Escape) k=esc ;;
        Return) k=ret ;;
        [A-Za-z0-9]) k=${k,,} ;;
        *) return 0 ;;
    esac
    printf '{super-%s%s}' "$mods" "$k"
}
# panel_open PAGE: opened as a person opens it, its page read back.
panel_open() {
    local bind chord
    bind=$(panel_bind "$1")
    chord=$(chord_of "$bind")
    if [[ -n $chord ]]; then
        keys "$chord" 0.5
        PANEL_HOW="by its key SUPER + $bind"
    else
        qs_ipc toggle "$1" >/dev/null
        PANEL_HOW="by the command its key SUPER + ${bind:-?} runs (qs ipc call shell toggle $1)"
    fi
    wait_until 10 page_is "$1" && wait_until 5 layer_up simurvan-panel
}
panel_close() { # Escape closes it; else the shell's close, and false
    keys "{esc}" 0.3
    wait_until 6 page_is "" && return 0
    qs_ipc close >/dev/null
    return 1
}
# panel_sweep PAGE [SHOT]: opens by its key, shows, closes by Escape.
panel_sweep() {
    local shotname=${2:-panel-$1}
    if panel_open "$1"; then
        sleep 1
        shot "$shotname"
        pok "opens $PANEL_HOW: the shell shows page $1 on its layer simurvan-panel (screen shots/$shotname.png)"
        panel_close && pok "Escape closes it (no page open)" ||
            pbad "Escape closes it" "page still: $(qs_ipc page)"
    else
        pbad "opens $PANEL_HOW" "page: '$(qs_ipc page)'; layers: $(as_saman hyprctl -j layers 2>&1 | jq -c '[.. | objects | select(.namespace?) | .namespace]' 2>&1)"
        qs_ipc close >/dev/null
    fi
}

# ------------------------------------------------------------ the desktop is up
# Printed once the login is through and the shell answers (stage 1).
panels_up() {
    local hv
    wait_until 20 saman_env >/dev/null
    panels_session || :
    hv=$(as_saman hyprctl version -j 2>/dev/null | jq -r '.tag // .version // empty' 2>/dev/null)
    if wait_until 30 page_is ""; then
        say "PANELS: system up: the installed desktop answers (Hyprland ${hv:-?}, the shell's IPC at $PANELS_SHELL)"
    else
        say "PANELS: system up, but the shell does not answer its IPC (qs ipc call shell page)"
    fi
}

# ------------------------------------------------------------ Notifications
# The shell is the notification daemon (Notifications.qml); what it got is
# kept in ~/.local/state/simurvan/notifications.json (history, muted).
NOTES=/home/saman/.local/state/simurvan/notifications.json
note_kept() { jq -e --arg s "$1" '[.history[]? | select(.summary == $s)] | length > 0' "$NOTES" >/dev/null 2>&1; }
app_muted() { jq -e --arg a "$1" '(.muted // []) | index($a) != null' "$NOTES" >/dev/null 2>&1; }
app_unmuted() { ! app_muted "$1"; }
toast_never() { # toast_never SECONDS: no card rises meanwhile
    local end=$((SECONDS + $1))
    while ((SECONDS < end)); do
        layer_up simurvan-notifications && return 1
        sleep 0.3
    done
}
panel_notifications_a() {
    panel_begin notifications
    local note_id=""
    in_session 20 notify-send --print-id -a "E2E Panels" -t 6000 "Panels note one" "from the panels test" &&
        note_id=$(out) && wait_until 6 layer_up simurvan-notifications && wait_until 10 note_kept "Panels note one" &&
        pok "notify-send reaches the shell's daemon: a card rose (layer simurvan-notifications) and the centre keeps it" ||
        pbad "a notification reaches the shell" "notify-send: $(err); kept: $(jq -c '[.history[]?.summary]' "$NOTES" 2>&1)"
    # ADR 0335: a card stays until it is closed, whatever time its sender
    # asked for (Notify.timeoutFor: 0 unless transient), so a message is
    # never gone before it was read (ADR 0360: the check follows it).
    sleep 8
    layer_up simurvan-notifications &&
        pok "a plain card stays past its sender's time until it is closed (asked 6 s, still up at 8 s)" ||
        pbad "a plain card stays past its sender's time until it is closed" "the card went by itself"
    # Its sender closes it (CloseNotification, as an app does): the card
    # goes, the centre keeps the words.
    [[ $note_id =~ ^[0-9]+$ ]] &&
        in_session 10 gdbus call --session --dest org.freedesktop.Notifications \
            --object-path /org/freedesktop/Notifications \
            --method org.freedesktop.Notifications.CloseNotification "$note_id" &&
        wait_until 5 layer_gone simurvan-notifications && note_kept "Panels note one" &&
        pok "its sender closes it (CloseNotification): the card goes, the centre keeps it" ||
        pbad "its sender closes the card" "id '$note_id'; $(err); layers: $(layer_up simurvan-notifications && echo up || echo gone)"
    # Only a card its sender marks transient goes by itself, after its time.
    in_session 20 notify-send --transient -a "E2E Panels" -t 3000 "Panels note passing" "a passing note" &&
        wait_until 6 layer_up simurvan-notifications && wait_until 15 layer_gone simurvan-notifications &&
        pok "a transient card goes when its time is up (3 s)" ||
        pbad "a transient card goes when its time is up (3 s)" "notify-send: $(err); the card is still up after 15 s"
    panel_sweep notifications
    # M on the newest card's row mutes its app (ADR 0225), kept on disk.
    if panel_open notifications; then
        sleep 1.5
        keys "m" 1
        wait_until 5 app_muted "E2E Panels" &&
            pok "M in the centre mutes the app: 'E2E Panels' is in the kept muted list" ||
            pbad "M mutes the app" "muted: $(jq -c '.muted' "$NOTES" 2>&1)"
        panel_close >/dev/null
    else
        pbad "the centre opens for M"
    fi
    in_session 20 notify-send -a "E2E Panels" "Panels note muted" &&
        toast_never 4 && wait_until 5 note_kept "Panels note muted" &&
        pok "a muted app's notification goes straight to the centre: no card, still kept" ||
        pbad "a muted app shows no card" "kept: $(note_kept "Panels note muted" && echo yes || echo no)"
    if panel_open notifications; then
        sleep 1.5
        keys "m" 1
        wait_until 5 app_unmuted "E2E Panels" &&
            pok "M again unmutes it, kept on disk" || pbad "M again unmutes" "muted: $(jq -c '.muted' "$NOTES" 2>&1)"
        panel_close >/dev/null
    fi
    # Do not disturb, as the panel's switch sets it (Status.setDnd: simurvan
    # dnd on). The shell reads it with its other status (up to 30 s): the
    # card check waits for it after the sound and battery panels.
    in_session 20 simurvan dnd on && [[ $(simurvan_status_as_saman | jq -r '.dnd') == true ]] &&
        pok "simurvan dnd on: do not disturb is on (simurvan status)" || pbad "simurvan dnd on" "$(err)"
    DND_AT=$SECONDS
}
simurvan_status_as_saman() { as_saman simurvan status 2>/dev/null; }
panel_notifications_b() {
    PANEL_NAME=notifications
    local left=$((DND_AT + 36 - SECONDS))
    ((left > 0)) && sleep "$left"
    in_session 20 notify-send -a "E2E Panels Two" "Panels note quiet" &&
        toast_never 4 && wait_until 5 note_kept "Panels note quiet" &&
        pok "with do not disturb on, a notification shows no card and the centre keeps it" ||
        pbad "do not disturb holds the cards" "kept: $(note_kept "Panels note quiet" && echo yes || echo no)"
    in_session 20 simurvan dnd off && [[ $(simurvan_status_as_saman | jq -r '.dnd') == false ]] &&
        pok "simurvan dnd off: do not disturb is off again" || pbad "simurvan dnd off" "$(err)"
    panel_end notifications
}

# ------------------------------------------------------------ Media
mpris() { as_saman playerctl -p simurvan_e2e "$@" 2>/dev/null; }
title_is() { [[ $(mpris metadata xesam:title) == "$1" ]]; }
status_is() { [[ $(mpris status) == "$1" ]]; }
panel_media() {
    panel_begin media
    local pid vol
    install -m644 "$PANELS_SRC/mpris_player.py" "$PANELS_DIR/mpris_player.py"
    : >"$PANELS_DIR/media.log"
    chown saman "$PANELS_DIR/media.log"
    as_saman python3 "$PANELS_DIR/mpris_player.py" "$PANELS_DIR/media.log" >>"$STATE/log" 2>&1 &
    pid=$!
    if wait_until 10 status_is Playing && title_is "Panels Track One" && [[ $(mpris metadata xesam:artist) == "Simurvan E2E" ]]; then
        pok "a player on the session bus (MPRIS) plays 'Panels Track One' by 'Simurvan E2E' (playerctl)"
    else
        pbad "the stand-in player is on the bus" "$(mpris -l status 2>&1); $(tail -n 5 "$PANELS_DIR/media.log")"
    fi
    panel_sweep media
    if panel_open media; then
        sleep 1.5
        keys "{space}"
        # Media.toggle is Quickshell's togglePlaying: on a playing player
        # that is MPRIS Pause (PlayPause where a player has only that).
        wait_until 5 status_is Paused && grep -qxE 'Pause|PlayPause' "$PANELS_DIR/media.log" &&
            pok "Space in the panel pauses it (MPRIS $(grep -xE 'Pause|PlayPause' "$PANELS_DIR/media.log" | tail -n1); the player says Paused)" ||
            pbad "Space pauses" "$(mpris status); $(tail -n 3 "$PANELS_DIR/media.log")"
        keys "{right}"
        wait_until 5 title_is "Panels Track Two" && grep -qx Next "$PANELS_DIR/media.log" &&
            pok "Right plays the next track ('Panels Track Two', MPRIS Next)" ||
            pbad "Right goes to the next track" "$(mpris metadata xesam:title); $(tail -n 3 "$PANELS_DIR/media.log")"
        keys "{up}"
        vol=$(mpris volume)
        awk -v v="$vol" 'BEGIN { exit !(v > 0.5) }' && grep -q '^Volume ' "$PANELS_DIR/media.log" &&
            pok "Up raises the player's volume (0.5 to $vol, set over MPRIS)" ||
            pbad "Up raises the volume" "volume $vol; $(tail -n 3 "$PANELS_DIR/media.log")"
        keys "5"
        # 50% of the second track (240 s) is 120 s: SetPosition 120000000.
        wait_until 5 grep -qE '^SetPosition 1(19|20)[0-9]{6}$' "$PANELS_DIR/media.log" &&
            pok "5 jumps to half the track (MPRIS SetPosition at 120 s of 240)" ||
            pbad "5 jumps to 50%" "$(tail -n 3 "$PANELS_DIR/media.log")"
        shot panel-media-driven
        panel_close >/dev/null
    else
        pbad "the panel opens for its keys"
    fi
    # The hardware keys' commands (keys.lua): playerctl play-pause, and a seek.
    in_session 20 playerctl play-pause && wait_until 5 status_is Playing &&
        pok "the play key's command (playerctl play-pause) plays it again" || pbad "playerctl play-pause" "$(err)"
    in_session 20 playerctl -p simurvan_e2e position 30 && wait_until 5 grep -qE '^SetPosition 30000000$' "$PANELS_DIR/media.log" &&
        pok "a seek to 30 s reaches the player (MPRIS SetPosition)" || pbad "seek" "$(tail -n 3 "$PANELS_DIR/media.log")"
    kill "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    pkill -u saman -f "$PANELS_DIR/mpris_player.py" 2>/dev/null
    panel_end media
}

# ------------------------------------------------------------ Sound
node_id() { as_saman pw-dump 2>/dev/null | jq -r --arg n "$1" 'first(.[] | select(.type == "PipeWire:Interface:Node" and .info.props["node.name"] == $n) | .id) // empty'; }
default_name() { as_saman wpctl inspect "$1" 2>/dev/null | sed -n 's/^.*node\.name = "\(.*\)".*$/\1/p' | head -n1; }
sink_is() { [[ $(default_name @DEFAULT_AUDIO_SINK@) == "$1" ]]; }
volume_of() { as_saman wpctl get-volume "$1" 2>/dev/null; }
vol_is() { [[ $(volume_of "$1") == "Volume: $2" ]]; }
# vol_near ID TARGET [MUTED]: the panel's percent, read by wpctl, which says
# a cubic volume; the panel's slider may set either scale, so either reads.
vol_near() {
    local v
    v=$(volume_of "$1")
    [[ ${3:-} == muted ]] && { [[ $v == *MUTED* ]] || return 1; }
    [[ ${3:-} != muted && $v == *MUTED* ]] && return 1
    v=$(awk '{print $2}' <<<"$v")
    awk -v v="$v" -v t="$2" 'BEGIN { d = v - t; c = v * v * v - t; exit !((d < 0.011 && d > -0.011) || (c < 0.011 && c > -0.011)) }'
}
panel_sound() {
    panel_begin sound
    local a b src n old_sink old_src
    old_sink=$(default_name @DEFAULT_AUDIO_SINK@)
    old_src=$(default_name @DEFAULT_AUDIO_SOURCE@)
    for n in "e2e-panels-a:E2E Speakers A:Audio/Sink" "e2e-panels-b:E2E Speakers B:Audio/Sink" "e2e-panels-mic:E2E Microphone:Audio/Source"; do
        as_saman pw-cli create-node adapter "{ factory.name=support.null-audio-sink node.name=${n%%:*} node.description=\"$(cut -d: -f2 <<<"$n")\" media.class=${n##*:} object.linger=true audio.position=[ FL FR ] }" >>"$STATE/log" 2>&1
    done
    wait_until 10 test -n "$(node_id e2e-panels-mic)" >/dev/null
    a=$(node_id e2e-panels-a) b=$(node_id e2e-panels-b) src=$(node_id e2e-panels-mic)
    if [[ -n $a && -n $b && -n $src ]]; then
        pok "PipeWire has two virtual outputs and a virtual microphone (null sinks $a, $b; source $src)"
    else
        pbad "virtual sound devices" "ids: '$a' '$b' '$src'; $(as_saman wpctl status 2>&1 | head -c 1500)"
        panel_end sound
        return
    fi
    in_session 20 wpctl set-default "$a" && in_session 20 wpctl set-default "$src" &&
        wait_until 5 sink_is e2e-panels-a &&
        in_session 20 wpctl set-volume "$a" 0.7 &&
        pok "E2E Speakers A is where the sound plays (the default output)" || pbad "default output A" "$(default_name @DEFAULT_AUDIO_SINK@)"
    panel_sweep sound
    # The first row is where the sound plays (VolumeRow): 4 sets 40%, M
    # mutes and unmutes, Right is 5% more.
    if panel_open sound; then
        sleep 1.5
        keys "4"
        wait_until 5 vol_near "$a" 0.40 && pok "4 in the panel sets the output to 40% (wpctl get-volume: $(volume_of "$a"))" ||
            pbad "4 sets 40%" "$(volume_of "$a")"
        keys "m"
        wait_until 5 vol_near "$a" 0.40 muted && pok "M mutes it" || pbad "M mutes" "$(volume_of "$a")"
        keys "m"
        wait_until 5 vol_near "$a" 0.40 && pok "M again unmutes it" || pbad "M unmutes" "$(volume_of "$a")"
        keys "{right}"
        wait_until 5 vol_near "$a" 0.45 && pok "Right raises it by 5% (45%: $(volume_of "$a"))" || pbad "Right raises 5%" "$(volume_of "$a")"
        shot panel-sound-driven
        panel_close >/dev/null
    else
        pbad "the panel opens for its keys"
    fi
    # Another output chosen (the device chips set the same default), and
    # the keys' commands (keys.lua) on it and on the microphone.
    in_session 20 wpctl set-default "$b" && wait_until 5 sink_is e2e-panels-b &&
        pok "the default output switches to E2E Speakers B" || pbad "switch the output" "$(default_name @DEFAULT_AUDIO_SINK@)"
    in_session 20 wpctl set-volume "$b" 0.5 && in_session 20 wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+ && vol_is "$b" 0.55 &&
        pok "the volume key's command raises the new output (0.50 to 0.55)" || pbad "volume up key" "$(volume_of "$b")"
    in_session 20 wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%- && vol_is "$b" 0.50 &&
        pok "the volume-down key's command lowers it (0.50)" || pbad "volume down key" "$(volume_of "$b")"
    in_session 20 wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle && vol_is "$b" "0.50 [MUTED]" &&
        in_session 20 wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle && vol_is "$b" 0.50 &&
        pok "the mute key's command mutes and unmutes it" || pbad "mute key" "$(volume_of "$b")"
    in_session 20 wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle && [[ $(volume_of "$src") == *MUTED* ]] &&
        in_session 20 wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle && [[ $(volume_of "$src") != *MUTED* ]] &&
        pok "the mic-mute key's command mutes and unmutes the microphone" || pbad "mic mute" "$(volume_of "$src")"
    for n in "$a" "$b" "$src"; do as_saman pw-cli destroy "$n" >/dev/null 2>&1; done
    [[ -n $old_sink ]] && n=$(node_id "$old_sink") && [[ -n $n ]] && as_saman wpctl set-default "$n" >/dev/null 2>&1
    [[ -n $old_src ]] && n=$(node_id "$old_src") && [[ -n $n ]] && as_saman wpctl set-default "$n" >/dev/null 2>&1
    wait_until 5 test -z "$(node_id e2e-panels-a)" >/dev/null || pbad "the virtual devices are gone again"
    panel_end sound
}

# ------------------------------------------------------------ Battery
# UPower says discharging, whatever the kernel's status, while current_now
# is below 0 and the battery is not full (up-device-supply-battery.c);
# test_power's current is -1600 by default. So the current goes with the
# status: into the battery while charging or full, out of it on battery.
TP=/sys/module/test_power/parameters
battery() { # battery PERCENT STATUS AC
    local current=-1600
    [[ $2 == charging || $2 == full ]] && current=1600
    echo "$current" >"$TP/battery_current"
    echo "$1" >"$TP/battery_capacity"
    echo "$3" >"$TP/ac_online"
    echo "$2" >"$TP/battery_status"
}
tp_now() { local p; for p in battery_capacity battery_status battery_current ac_online; do printf '%s=%s ' "$p" "$(cat "$TP/$p" 2>&1)"; done; }
upower_dev() { upower -i /org/freedesktop/UPower/devices/battery_test_battery 2>/dev/null; }
ac_is() { # ac_is yes|no: UPower's test AC (test_power's test_ac) online or not
    upower -i /org/freedesktop/UPower/devices/line_power_test_ac 2>/dev/null | grep -qE "online: +$1"
}
status_battery() { as_saman simurvan status 2>/dev/null | jq -c '.battery'; }
no_battery() { [[ $(status_battery) == null ]]; }
upower_low() { upower -i /org/freedesktop/UPower/devices/DisplayDevice 2>/dev/null | grep -qE 'warning-level: +low'; }
bat_is() { # bat_is PERCENT STATE LOW: simurvan status and UPower agree
    local s
    s=$(status_battery)
    jq -e --argjson p "$1" --arg st "$2" --argjson low "$3" '.percent == $p and .state == $st and .low == $low' <<<"$s" >/dev/null 2>&1 &&
        upower_dev | grep -qE "percentage: +$1%" && upower_dev | grep -qE "state: +$2"
}
panel_battery() {
    panel_begin battery
    if ! modprobe test_power; then
        pbad "the kernel's test battery (test_power)" "$(modprobe test_power 2>&1)"
        panel_sweep battery
        panel_end battery
        return
    fi
    battery 60 discharging off
    wait_until 15 bat_is 60 discharging false &&
        pok "a battery at 60%, discharging: simurvan status (the shell's status) and UPower say so" ||
        pbad "60% discharging" "$(status_battery); $(upower_dev | tr -s ' ' | tr '\n' ';' | head -c 600)"
    battery 70 charging on
    wait_until 15 bat_is 70 charging false && wait_until 5 ac_is yes &&
        pok "plugged in at 70%: charging, the AC online (simurvan status and UPower)" ||
        pbad "70% charging" "$(status_battery); test_power: $(tp_now); $(upower_dev | tr -s ' ' | tr '\n' ';' | head -c 600)"
    battery 12 discharging off
    wait_until 15 bat_is 12 discharging true && wait_until 5 ac_is no &&
        pok "at 12% on battery, the AC offline: low (the island warns at 15% or less)" ||
        pbad "12% low" "$(status_battery); test_power: $(tp_now)"
    wait_until 10 upower_low &&
        pok "UPower's warning level is low too" ||
        pbad "UPower warning level" "$(upower -i /org/freedesktop/UPower/devices/DisplayDevice 2>&1 | tr -s ' ' | tr '\n' ';' | head -c 600)"
    panel_sweep battery panel-battery-low
    battery 100 full on
    wait_until 15 bat_is 100 full false && pok "full on the charger: full" || pbad "100% full" "$(status_battery)"
    modprobe -r test_power 2>/dev/null
    wait_until 10 no_battery && pok "the test battery is gone again (no battery)" ||
        pbad "test battery removed" "$(status_battery)"
    panel_end battery
}

# ------------------------------------------------------------ Wi-Fi
wifi_conn() { nmcli -g GENERAL.CONNECTION device show "$WSTA" 2>/dev/null; }
wifi_up() { [[ $(wifi_conn) == "$PANELS_SSID" ]] && ip -4 -o addr show dev "$WSTA" | grep -q 'inet 10\.77\.0\.'; }
wifi_down() { [[ $(wifi_conn) != "$PANELS_SSID" ]]; }
ap_unmanaged() { nmcli -t -f DEVICE,STATE device 2>/dev/null | grep -qx "$WAP:unmanaged"; }
ap_addressed() { ip -4 -o addr show dev "$WAP" 2>/dev/null | grep -q 'inet 10\.77\.0\.1/'; }
forgotten() { ! saved && wifi_down; }
not_saved() { ! saved; }
saved() { nmcli -t -f NAME,TYPE connection show 2>/dev/null | grep -qx "$PANELS_SSID:802-11-wireless"; }
listed() { in_session 40 simurvan wifi list --rescan && jq -e --arg s "$PANELS_SSID" 'any(.[]; .ssid == $s)' "$PANELS_DIR/out" >/dev/null 2>&1; }
connect_with() { # connect_with PASSWORD: the panel's command for a new network (WifiArgs.connect)
    printf '%s\n' "$1" >"$PANELS_DIR/pw"
    chown saman "$PANELS_DIR/pw"
    chmod 600 "$PANELS_DIR/pw"
    in_session 120 --stdin "$PANELS_DIR/pw" simurvan wifi connect --password-stdin -- "$PANELS_SSID"
}
wifi_setup() {
    local -a wifs=()
    modprobe mac80211_hwsim radios=2 || return 1
    for _ in $(seq 1 30); do
        mapfile -t wifs < <(for d in /sys/class/net/*/phy80211; do [[ -e $d ]] && basename "$(dirname "$d")"; done | sort)
        ((${#wifs[@]} >= 2)) && break
        sleep 0.5
    done
    ((${#wifs[@]} >= 2)) || return 1
    WSTA=${wifs[0]} WAP=${wifs[1]}
    # The access point's radio is not NetworkManager's: wpa_supplicant in
    # AP mode on it, and systemd-networkd's DHCP server (only that link).
    nmcli device set "$WAP" managed no || return 1
    wait_until 10 ap_unmanaged || return 1
    mkdir -p /run/systemd/network /run/systemd/networkd.conf.d
    printf '[Network]\nManageForeignRoutes=no\nManageForeignRoutingPolicyRules=no\nManageForeignNextHops=no\n' \
        >/run/systemd/networkd.conf.d/90-e2e-panels.conf
    printf '[Match]\nName=%s\n\n[Network]\nAddress=10.77.0.1/24\nDHCPServer=yes\nConfigureWithoutCarrier=yes\nLinkLocalAddressing=no\nIPv6AcceptRA=no\n\n[DHCPServer]\nPoolOffset=10\nPoolSize=40\nEmitRouter=no\nEmitDNS=no\n' \
        "$WAP" >/run/systemd/network/10-e2e-panels-ap.network
    systemctl start systemd-networkd.service || return 1
    cat >"$PANELS_DIR/ap.conf" <<AP
ctrl_interface=$PANELS_DIR/wpa
network={
    ssid="$PANELS_SSID"
    mode=2
    frequency=2412
    key_mgmt=WPA-PSK
    proto=RSN
    pairwise=CCMP
    group=CCMP
    psk="$PANELS_PASS"
}
AP
    wpa_supplicant -B -i "$WAP" -D nl80211 -c "$PANELS_DIR/ap.conf" -P "$PANELS_DIR/ap.pid" >>"$STATE/log" 2>&1 || return 1
    wait_until 20 ap_addressed
}
wifi_teardown() {
    nmcli connection delete id "$PANELS_SSID" >/dev/null 2>&1
    [[ -s $PANELS_DIR/ap.pid ]] && kill "$(cat "$PANELS_DIR/ap.pid")" 2>/dev/null
    systemctl stop systemd-networkd.service systemd-networkd.socket >/dev/null 2>&1
    rm -f /run/systemd/network/10-e2e-panels-ap.network /run/systemd/networkd.conf.d/90-e2e-panels.conf
    sleep 1
    modprobe -r mac80211_hwsim 2>/dev/null
    nmcli radio wifi on >/dev/null 2>&1
}
# No `simurvan wifi list` of the shell's (Status.scan) is running.
wifi_scan_done() { ! pgrep -u saman -f 'simurvan wifi list' >/dev/null; }
panel_wifi() {
    panel_begin wifi
    WSTA='' WAP=''
    if ! wifi_setup; then
        pbad "two simulated radios, the second an access point" "$(find /sys/class/net -mindepth 1 -maxdepth 1 -printf '%f ' 2>&1); $(nmcli device 2>&1 | tr -s ' ' | tr '\n' ';'); $(journalctl -b --no-pager -q -u systemd-networkd 2>&1 | tail -n 5)"
        panel_sweep wifi
        wifi_teardown
        panel_end wifi
        return
    fi
    pok "two simulated radios (mac80211_hwsim): $WSTA is NetworkManager's, $WAP an access point '$PANELS_SSID' with DHCP"
    wait_until 40 listed && pok "the panel's list (simurvan wifi list --rescan) shows '$PANELS_SSID'" ||
        pbad "the network is listed" "$(head -c 800 "$PANELS_DIR/out") $(err)"
    panel_sweep wifi
    # Join by the panel's keys: 1 picks the first row (the only network),
    # its password asked right there, Enter joins.
    if panel_open wifi; then
        sleep 3
        keys "1"
        keys "$PANELS_PASS{ret}" 1
        wait_until 90 wifi_up && pok "1, the password and Enter in the panel joined '$PANELS_SSID': connected, address $(ip -4 -o addr show dev "$WSTA" | awk '{print $4}') from its DHCP" ||
            pbad "joining by the panel's keys" "connection '$(wifi_conn)'; $(nmcli -t device 2>&1 | tr '\n' ' ')"
        sleep 2
        shot panel-wifi-joined
        panel_close >/dev/null
    else
        pbad "the panel opens for its keys"
    fi
    if wifi_up; then
        in_session 30 simurvan wifi list &&
            jq -e --arg s "$PANELS_SSID" 'any(.[]; .ssid == $s and .active and .known and .security == "psk" and .signal > 0)' "$PANELS_DIR/out" >/dev/null &&
            pok "the list says it is in use, saved, WPA, signal $(jq -r --arg s "$PANELS_SSID" 'first(.[] | select(.ssid == $s) | .signal)' "$PANELS_DIR/out")%" ||
            pbad "the list's row for it" "$(head -c 600 "$PANELS_DIR/out")"
        simurvan_status_as_saman | jq -e --arg s "$PANELS_SSID" '.wifi.enabled and .wifi.ssid == $s and (.wifi.signal | type) == "number"' >/dev/null &&
            pok "the bar's status (simurvan status) names it with its signal" || pbad "status names the network" "$(simurvan_status_as_saman | jq -c .wifi)"
        in_session 30 simurvan net link && jq -e 'type == "object" and length > 0' "$PANELS_DIR/out" >/dev/null &&
            pok "the link the panel's readout and verdict are made from (simurvan net link): $(jq -c . "$PANELS_DIR/out" | head -c 300)" ||
            pbad "simurvan net link" "$(out) $(err)"
        # Forget by the panel's keys: 1 focuses the row in use (the first
        # under Saved, WifiRows.rows), Delete twice forgets it (WifiRow:
        # armed, then Status.forget). Keys only once the page's own scan
        # (Status.scan on open) has ended: a scan makes the rows again, and
        # a row made again is not armed.
        if panel_open wifi; then
            sleep 1
            wait_until 30 wifi_scan_done
            keys "1" 1
            keys "{del}" 0.5
            keys "{del}" 1
            wait_until 20 forgotten && pok "1 then Delete twice in the panel forgot it: not saved, not connected" ||
                pbad "forget by the panel's keys" "saved: $(saved && echo yes || echo no); connection '$(wifi_conn)'"
            panel_close >/dev/null
        fi
    fi
    in_session 30 simurvan wifi forget -- "$PANELS_SSID" >/dev/null || true
    wait_until 10 wifi_down >/dev/null
    # A wrong password: refused, in the words the panel shows, nothing kept.
    if connect_with "$PANELS_WRONG"; then
        pbad "a wrong password is refused" "simurvan wifi connect said yes"
    else
        local words
        words=$(err)
        [[ -n $words ]] && ! saved && wifi_down &&
            pok "a wrong password is refused, nothing saved; the panel says: \"$words\"" ||
            pbad "a wrong password is refused with words" "words '$words'; saved: $(saved && echo yes || echo no)"
    fi
    connect_with "$PANELS_PASS" && wait_until 30 wifi_up && saved &&
        pok "the right password joins and saves it (simurvan wifi connect --password-stdin)" || pbad "join with the password" "$(err)"
    in_session 30 simurvan wifi disconnect && wait_until 15 wifi_down && pok "simurvan wifi disconnect leaves it" || pbad "disconnect" "$(err)"
    in_session 60 simurvan wifi connect -- "$PANELS_SSID" && wait_until 30 wifi_up &&
        pok "a saved network joins again with no password (the row's Enter)" || pbad "reconnect a saved network" "$(err)"
    in_session 30 simurvan wifi off && [[ $(nmcli radio wifi) == disabled ]] && wifi_down &&
        pok "the switch's off (simurvan wifi off): the radio is off" || pbad "wifi off" "$(nmcli radio wifi) $(err)"
    in_session 30 simurvan wifi on && [[ $(nmcli radio wifi) == enabled ]] && wait_until 45 wifi_up &&
        pok "on again (simurvan wifi on): it joins the saved network by itself" || pbad "wifi on, joins by itself" "$(nmcli radio wifi) '$(wifi_conn)' $(err)"
    in_session 30 simurvan wifi forget -- "$PANELS_SSID" && wait_until 10 not_saved &&
        pok "simurvan wifi forget removes it" || pbad "forget" "$(err)"
    wifi_teardown
    panel_end wifi
}

# ------------------------------------------------------------ Display
mon_now() { as_saman hyprctl -j monitors 2>/dev/null | jq -c --arg n "$1" 'first(.[] | select(.name == $n)) | {w: .width, h: .height, scale}'; }
same_mon() { # same_mon A B: two {w, h, scale}, the scale to 0.01 (jq keeps 1.00 as written)
    jq -en --argjson a "${1:-null}" --argjson b "${2:-null}" '$a != null and $b != null and $a.w == $b.w and $a.h == $b.h and ($a.scale - $b.scale | fabs) < 0.01' >/dev/null 2>&1
}
is_want() { same_mon "$(mon_now "$DISP_NAME")" "$DISP_WANT"; }
is_back() { same_mon "$(mon_now "$DISP_NAME")" "$DISP_BACK"; }
panel_display() {
    panel_begin display
    local scr name want back mode scale
    if in_session 20 simurvan monitors list && scr=$(jq -c 'first(.[] | select(.disabled | not)) // empty' "$PANELS_DIR/out") && [[ -n $scr ]]; then
        cp -- "$PANELS_DIR/out" "$PANELS_DIR/list.json"
        name=$(jq -r .name <<<"$scr")
        back=$(jq -c '{w: .width, h: .height, scale: (.scale / 120)}' <<<"$scr")
        same_mon "$(mon_now "$name")" "$back" &&
            pok "the screen as the panel reads it (simurvan monitors list): $name $(jq -r '"\(.width)x\(.height)@\(.refresh) scale \(.scale / 120)"' <<<"$scr"), as Hyprland has it" ||
            pbad "the panel reads the screen as Hyprland has it" "$scr vs $(mon_now "$name")"
    else
        pbad "simurvan monitors list" "$(out) $(err)"
        panel_sweep display
        panel_end display
        return
    fi
    panel_sweep display
    # What the panel's A tries (DisplayPage.apply): another scale of this
    # mode when it has one, else another mode at 1x.
    want=$(jq -c '. as $s | ([.modes[] | select(.width == $s.width and .height == $s.height and .refresh == $s.refresh) | .scales[] | select(. != $s.scale)
        | {mode: "\($s.width)x\($s.height)@\($s.refresh)", step: ., w: $s.width, h: $s.height}]
        + [.modes[] | select((.width != $s.width or .height != $s.height) and (.scales | index(120)) != null)
        | {mode: "\(.width)x\(.height)@\(.refresh)", step: 120, w: .width, h: .height}]) | first // empty' <<<"$scr")
    if [[ -z $want ]]; then
        pbad "another mode or scale to try" "$scr"
        panel_end display
        return
    fi
    mode=$(jq -r .mode <<<"$want")
    scale=$(jq -r '.step / 120' <<<"$want")
    DISP_NAME=$name DISP_WANT=$(jq -c --argjson s "$scale" '{w, h, scale: $s}' <<<"$want") DISP_BACK=$back
    in_session 20 simurvan monitors try "$name" --mode "$mode" --scale "$scale" --transform "$(jq -r .transform <<<"$scr")" && wait_until 10 is_want &&
        pok "the panel's try (simurvan monitors try $name --mode $mode --scale $scale) changes the screen" ||
        pbad "monitors try" "$(err); now $(mon_now "$name")"
    in_session 20 simurvan monitors revert && wait_until 10 is_back &&
        pok "its Escape (simurvan monitors revert) puts it back ($back)" || pbad "monitors revert" "$(err); now $(mon_now "$name")"
    # ADR 0254: the panel tries the whole layout at once (--layout), and
    # never one that leaves no screen on.
    local lay
    lay=$(jq -c --arg m "$mode" --argjson s "$scale" '{screens: [{output: .name, mode: $m, scale: $s, transform: .transform, x: .x, y: .y}]}' <<<"$scr")
    in_session 20 simurvan monitors try --layout "$lay" && wait_until 10 is_want &&
        pok "the panel's layout try (simurvan monitors try --layout) changes the screen" ||
        pbad "monitors try --layout" "$(err); now $(mon_now "$name")"
    in_session 20 simurvan monitors revert && wait_until 10 is_back &&
        pok "... and its Escape puts it back" || pbad "monitors revert after --layout" "$(err); now $(mon_now "$name")"
    lay=$(jq -c '{screens: [.[] | {output: .name, mode: "\(.width)x\(.height)@\(.refresh)", scale: (.scale / 120), transform: .transform, x: .x, y: .y, enabled: false}]}' "$PANELS_DIR/list.json" 2>/dev/null)
    if [[ -n $lay ]] && ! in_session 20 simurvan monitors try --layout "$lay" && is_back; then
        pok "a layout with every screen off is refused, and nothing changes"
    else
        pbad "every screen off refused" "$(err); now $(mon_now "$name")"
        is_back || in_session 20 simurvan monitors revert
    fi
    in_session 20 simurvan monitors try "$name" --mode "$mode" --scale "$scale" --seconds 4 && wait_until 10 is_want &&
        wait_until 20 is_back && pok "a change nobody keeps is put back by itself after its seconds" ||
        pbad "a trial puts itself back" "now $(mon_now "$name")"
    is_back || in_session 20 simurvan monitors revert
    panel_end display
}

# ------------------------------------------------------------ Bluetooth
# This VM has no controller, so the kernel makes no /sys/class/bluetooth
# and bluetooth.service does not start (its ConditionPathIsDirectory): no
# BlueZ on the bus, no adapter for the shell, and the page says "No
# Bluetooth adapter found." (screen shots/panel-bluetooth.png). Its
# restart must end at once and say so in the same words, asking no
# bluetoothctl (which would wait for BlueZ); one that does not end in its
# time is a product bug, said as one, and stopped.
BT_LIMIT=15 BT_SYS=/sys/class/bluetooth
panel_bluetooth() {
    panel_begin bluetooth
    local active cond
    # Units on disk may have changed since the boot (the first boot's
    # update); systemctl then reads stale ones and warns.
    systemctl daemon-reload >>"$STATE/log" 2>&1
    active=$(systemctl show -p ActiveState --value bluetooth.service 2>/dev/null)
    cond=$(systemctl show -p ConditionResult --value bluetooth.service 2>/dev/null)
    if compgen -G "$BT_SYS/hci*" >/dev/null; then
        pbad "this VM has no Bluetooth adapter" "an adapter appeared ($(ls "$BT_SYS")): the panel's adapter checks belong here now"
    elif [[ $active == active ]]; then
        busctl --system call org.bluez / org.freedesktop.DBus.ObjectManager GetManagedObjects >"$PANELS_DIR/bluez" 2>&1 &&
            ! grep -q 'org.bluez.Adapter1' "$PANELS_DIR/bluez" &&
            pok "BlueZ runs with no adapter (GetManagedObjects names no org.bluez.Adapter1)" ||
            pbad "BlueZ runs with no adapter" "$(head -c 400 "$PANELS_DIR/bluez")"
    else
        [[ ! -d $BT_SYS && $cond == no ]] &&
            pok "no adapter: BlueZ is not running (bluetooth.service $active, its condition on /sys/class/bluetooth not met), so the shell has no adapter" ||
            pbad "no adapter, so BlueZ is not running" "bluetooth.service ActiveState=$active ConditionResult=$cond; $BT_SYS: $(ls "$BT_SYS" 2>&1)"
    fi
    if ! compgen -G "$BT_SYS/hci*" >/dev/null; then
        if in_session "$BT_LIMIT" simurvan system bluetooth-restart; then
            pbad "with no adapter, its restart says so" "it said it restarted: $(out)"
        elif ((PANELS_TIMEDOUT)); then
            pbad "with no adapter, its restart ends and says so" "product bug: simurvan system bluetooth-restart did not end in $BT_LIMIT s with no adapter (bluetooth.service $active; bluetoothctl waits for bluetoothd with no time limit), stopped"
        elif grep -q 'No Bluetooth adapter found' "$PANELS_DIR/err"; then
            pok "with no adapter, its restart says so: \"$(err)\""
        else
            pbad "no adapter, in words" "$(out) $(err)"
        fi
    fi
    panel_sweep bluetooth
    panel_end bluetooth
}

# ------------------------------------------------------------ the rest
panel_time() {
    panel_begin time
    in_session 20 simurvan system time && [[ $(jq -r .timezone "$PANELS_DIR/out") == "$(timedatectl show -p Timezone --value)" ]] &&
        pok "the panel's time (simurvan system time): zone $(jq -r .timezone "$PANELS_DIR/out"), as timedated has it" ||
        pbad "simurvan system time" "$(head -c 400 "$PANELS_DIR/out") $(err)"
    local was
    was=$(timedatectl show -p Timezone --value)
    # As root: from the session timedated asks polkit, whose agent would
    # open a dialog on this screen. The same command the panel runs.
    simurvan system timezone Asia/Tehran >/dev/null 2>&1 && [[ $(timedatectl show -p Timezone --value) == Asia/Tehran ]] &&
        simurvan system timezone "$was" >/dev/null 2>&1 && [[ $(timedatectl show -p Timezone --value) == "$was" ]] &&
        pok "a zone chosen (simurvan system timezone Asia/Tehran) is the system's, and back to $was" ||
        pbad "simurvan system timezone" "$(timedatectl show -p Timezone --value)"
    ! simurvan system timezone Not/AZone >/dev/null 2>&1 && pok "an unknown zone is refused" || pbad "unknown zone refused"
    panel_sweep time
    panel_end time
}
panel_about() {
    panel_begin about
    in_session 20 simurvan system about && jq -e 'type == "object" and length >= 3' "$PANELS_DIR/out" >/dev/null &&
        pok "the panel's facts (simurvan system about): $(jq -r 'keys | join(", ")' "$PANELS_DIR/out" | head -c 200)" ||
        pbad "simurvan system about" "$(head -c 400 "$PANELS_DIR/out") $(err)"
    panel_sweep about
    panel_end about
}
panel_updates() {
    panel_begin updates
    in_session 150 simurvan update --dry-run --json && jq -e . "$PANELS_DIR/out" >/dev/null &&
        pok "the panel's check (simurvan update --dry-run --json) answers: $(jq -c . "$PANELS_DIR/out" | head -c 200)" ||
        pbad "simurvan update --dry-run --json" "$(head -c 400 "$PANELS_DIR/out") $(err)"
    panel_sweep updates
    panel_end updates
}
panel_firmware() {
    panel_begin firmware
    in_session 60 simurvan firmware status && jq -e 'type == "object"' "$PANELS_DIR/out" >/dev/null &&
        pok "the panel's status (simurvan firmware status) answers: $(jq -c . "$PANELS_DIR/out" | head -c 200)" ||
        pbad "simurvan firmware status" "$(head -c 400 "$PANELS_DIR/out") $(err)"
    panel_sweep firmware
    panel_end firmware
}
# New project (ADR 0230): a git folder made in saman's home is suggested
# (simurvan project suggest), its name typed in the panel and Enter add it
# (simurvan project add) and open it on its workspace p:<name> with a
# terminal in its folder. system.toml is put back, the folder removed.
PROJ_NAME=panelsdemo
PROJ_DIR=/home/saman/code/$PROJ_NAME
PROJ_CONF=/home/saman/.config/simurvan/system.toml
project_listed() { as_saman simurvan project list 2>/dev/null | jq -e --arg n "$1" 'any(.[]; .name == $n)' >/dev/null 2>&1; }
workspace_is() { as_saman hyprctl -j activeworkspace 2>/dev/null | jq -e --arg n "$1" '.name == $n' >/dev/null 2>&1; }
terminal_on() { as_saman hyprctl -j clients 2>/dev/null | jq -e --arg n "$1" 'any(.[]; .class == "foot" and .workspace.name == $n)' >/dev/null 2>&1; }
panel_project() {
    panel_begin project
    local had=0
    in_session 20 simurvan project list && jq -e 'type == "array"' "$PANELS_DIR/out" >/dev/null &&
        pok "the panel's projects (simurvan project list): $(jq length "$PANELS_DIR/out")" ||
        pbad "simurvan project list" "$(out) $(err)"
    panel_sweep project
    [[ -e $PROJ_CONF ]] && { had=1; cp -a -- "$PROJ_CONF" "$PANELS_DIR/system.toml"; }
    as_saman mkdir -p "$PROJ_DIR" && as_saman git -C "$PROJ_DIR" init -q -b main >/dev/null 2>&1
    in_session 20 simurvan project suggest &&
        jq -e --arg p "$PROJ_DIR" 'any(.[]; .path == $p and .git and .branch == "main" and .project == null)' "$PANELS_DIR/out" >/dev/null &&
        pok "a git folder in the home is suggested (simurvan project suggest): $PROJ_DIR on main, of $(jq length "$PANELS_DIR/out")" ||
        pbad "simurvan project suggest has $PROJ_DIR" "$(head -c 400 "$PANELS_DIR/out") $(err)"
    if panel_open project; then
        sleep 1.5
        keys "$PROJ_NAME" 1
        keys "{ret}" 2
        wait_until 10 project_listed "$PROJ_NAME" &&
            pok "its name and Enter add it (simurvan project add): $PROJ_NAME is in simurvan project list" ||
            pbad "the name and Enter add the project" "$(as_saman simurvan project list 2>&1 | head -c 300); page: '$(qs_ipc page)'"
        wait_until 10 workspace_is "p:$PROJ_NAME" && wait_until 15 terminal_on "p:$PROJ_NAME" &&
            pok "and open it at once on its workspace p:$PROJ_NAME, a terminal in its folder" ||
            pbad "the project opens on p:$PROJ_NAME with a terminal" "workspace: $(as_saman hyprctl -j activeworkspace 2>&1 | jq -c '{name}' 2>&1)"
        qs_ipc close >/dev/null
    else
        pbad "opens $PANEL_HOW (to add a folder)" "page: '$(qs_ipc page)'"
    fi
    pkill -u saman -f -- "--working-directory=$PROJ_DIR" 2>/dev/null || :
    as_saman hyprctl dispatch 'hl.dsp.focus({ workspace = 1 })' >/dev/null 2>&1 || :
    if ((had)); then cp -a -- "$PANELS_DIR/system.toml" "$PROJ_CONF"; else rm -f -- "$PROJ_CONF"; fi
    rm -rf -- "$PROJ_DIR"
    panel_end project
}
panel_calendar() {
    panel_begin calendar
    panel_sweep calendar
    panel_end calendar
}
# Keys: every key the panel lists (actions.json) is a key Hyprland binds.
panel_keys() {
    panel_begin keys
    local binds missing
    binds=$(as_saman hyprctl -j binds 2>/dev/null)
    missing=$(jq -r --argjson b "${binds:-[]}" '
        def mask(m): reduce (m | ascii_upcase | split(" + ")[:-1][]) as $x (64;
            . + ({"SHIFT": 1, "CTRL": 4, "ALT": 8}[$x] // 0));
        [.actions[] | select(.bind) | . as $a | ($a.bind | split(" + ") | last | ascii_downcase) as $k
         | select([$b[] | select((.key | ascii_downcase) == $k and .modmask == mask($a.bind))] | length == 0) | .bind]
        | join("; ")' /usr/share/simurvan/actions.json 2>&1)
    [[ -n $binds && -z $missing ]] &&
        pok "every key the panel lists ($(jq '[.actions[] | select(.bind)] | length' /usr/share/simurvan/actions.json)) is bound in Hyprland (hyprctl -j binds)" ||
        pbad "every listed key is bound" "not bound: ${missing:-no binds read}"
    panel_sweep keys
    # ADR 0229: a word finds a key and Enter runs it, as its key does (a
    # shell call: qs ipc call shell toggle battery).
    if panel_open keys; then
        keys "battery" 1
        keys "{ret}" 1.5
        wait_until 10 page_is battery &&
            pok "a word finds its key, Enter runs it: battery, Enter opened the Battery panel" ||
            pbad "a word finds its key, Enter runs it" "page: '$(qs_ipc page)'"
        qs_ipc close >/dev/null
    else
        pbad "opens $PANEL_HOW (to type a word)" "page: '$(qs_ipc page)'"
    fi
    # A chord the panel sees is looked up with SUPER: Ctrl+D is SUPER+Ctrl+D,
    # and Enter opens the Display panel.
    if panel_open keys; then
        keys "{ctrl-d}" 1
        keys "{ret}" 1.5
        wait_until 10 page_is display &&
            pok "a chord is looked up: Ctrl+D found SUPER+Ctrl+D, Enter opened the Display panel" ||
            pbad "a chord is looked up (Ctrl+D, Enter)" "page: '$(qs_ipc page)'"
        qs_ipc close >/dev/null
    else
        pbad "opens $PANEL_HOW (to press a chord)" "page: '$(qs_ipc page)'"
    fi
    # Enter on a key Hyprland runs (not a shell call) asks Hyprland for that
    # key's own dispatcher (keys.lua: simurvan.action): the terminal opens.
    local before
    before=$(keys_terminals)
    if panel_open keys; then
        keys "terminal" 1
        keys "{ret}" 1.5
        wait_until 15 terminals_above "$before" &&
            pok "Enter runs a key's own dispatcher: Terminal, Enter opened a terminal (simurvan.action)" ||
            pbad "Enter runs a key's own dispatcher (Terminal)" "terminals: $before then $(keys_terminals); page: '$(qs_ipc page)'"
        qs_ipc close >/dev/null
        pkill -n -u saman -x foot 2>/dev/null || :
    else
        pbad "opens $PANEL_HOW (to run Terminal)" "page: '$(qs_ipc page)'"
    fi
    panel_end keys
}
keys_terminals() { as_saman hyprctl -j clients 2>/dev/null | jq '[.[] | select(.class == "foot")] | length' 2>/dev/null || echo 0; }
terminals_above() { (($(keys_terminals) > $1)); }
# Power: never pressed here (the job reboots on its own); its keys open
# and close it, and logind lets this session do what its rows ask.
panel_power() {
    panel_begin power
    local m
    for m in CanPowerOff CanReboot; do
        in_session 20 busctl --system call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager "$m" &&
            grep -q '"yes"' "$PANELS_DIR/out" && pok "logind lets this session $m (what its rows run: systemctl poweroff, reboot)" ||
            pbad "logind $m" "$(out) $(err)"
    done
    panel_sweep power
    in_session 10 true && pok "the session is still up after the panel closed without a choice" || pbad "the session after the power panel"
    panel_end power
}

# ------------------------------------------------------------ Keyboard
kb_get() { in_session 20 simurvan keyboard get && cat "$PANELS_DIR/out"; }
kb_active() { kb_get | jq -r .active; }
kb_layout() { as_saman hyprctl -j devices 2>/dev/null | jq -r 'first(.keyboards[] | select(.main)) // first(.keyboards[]) | .layout'; }
kb_args() { jq -r '.layouts[] | "--layout=" + .[0] + (if .[1] != "" then ":" + .[1] else "" end)' <<<"$1"; }
panel_keyboard() {
    panel_begin keyboard
    local before file=/home/saman/.config/simurvan/input.lua had=0 sw rate delay list now
    local -a args
    before=$(kb_get)
    if ! jq -e '.layouts | length >= 1' <<<"$before" >/dev/null 2>&1; then
        pbad "simurvan keyboard get" "$before $(err)"
        panel_end keyboard
        return
    fi
    pok "the setting now (simurvan keyboard get): $(jq -c '{layouts, switch, repeat_rate, repeat_delay, active}' <<<"$before")"
    [[ -e $file ]] && { had=1; cp -a -- "$file" "$PANELS_DIR/input.lua"; }
    panel_sweep keyboard
    # Add Persian (Keyboard.add: the layouts there are, then ir).
    mapfile -t args < <(kb_args "$before")
    in_session 20 simurvan keyboard set "${args[@]}" --layout=ir && [[ $(kb_layout) == *,ir ]] &&
        kb_get | jq -e '(.layouts | last) == ["ir", ""] and .switch != ""' >/dev/null && grep -q ',ir' "$file" &&
        pok "Persian added (simurvan keyboard set ... --layout=ir): Hyprland types with $(kb_layout), a switch key set, kept in input.lua" ||
        pbad "add Persian" "$(err); layout $(kb_layout)"
    # Use it by the panel's keys: Right, Enter (Keyboard.use: hyprctl switchxkblayout all 1).
    if panel_open keyboard; then
        sleep 1.5
        keys "{right}" 0.5
        keys "{ret}" 1.5
        [[ $(kb_active) == 1 ]] && pok "Right and Enter in the panel type with Persian now (layout 1 active)" ||
            pbad "the panel's chip switches the layout" "active $(kb_active)"
        keys "{left}" 0.5
        keys "{ret}" 1.5
        [[ $(kb_active) == 0 ]] && pok "Left and Enter go back to the first layout" || pbad "back to the first layout" "active $(kb_active)"
        panel_close >/dev/null
    else
        pbad "the panel opens for its keys"
    fi
    as_saman hyprctl switchxkblayout all 0 >/dev/null 2>&1
    in_session 20 hyprctl switchxkblayout all 1 && [[ $(kb_active) == 1 ]] &&
        in_session 20 hyprctl switchxkblayout all 0 && [[ $(kb_active) == 0 ]] &&
        pok "the chip's command (hyprctl switchxkblayout all 1, then 0) switches" || pbad "hyprctl switchxkblayout" "active $(kb_active)"
    in_session 20 simurvan keyboard next && [[ $(kb_active) == 1 ]] && in_session 20 simurvan keyboard next && [[ $(kb_active) == 0 ]] &&
        pok "simurvan keyboard next goes round the layouts" || pbad "keyboard next" "active $(kb_active)"
    # Order (Keyboard.move), switch key, repeat, remove.
    in_session 20 simurvan keyboard set --layout=ir "${args[@]}" && [[ $(kb_layout) == ir,* ]] &&
        pok "the order changed: Persian first ($(kb_layout))" || pbad "order" "$(err); $(kb_layout)"
    as_saman hyprctl switchxkblayout all 0 >/dev/null 2>&1
    # The list read before kb_get: kb_get's own job writes $PANELS_DIR/out.
    in_session 20 simurvan keyboard list && list=$(cat "$PANELS_DIR/out") && now=$(kb_get | jq -r .switch) &&
        sw=$(jq -r --arg now "$now" 'first(.switches[].option | select(. != $now and (test("win_space") | not))) // empty' <<<"$list") &&
        [[ -n $sw ]] && in_session 20 simurvan keyboard set --layout=ir "${args[@]}" "--switch=$sw" && [[ $(kb_get | jq -r .switch) == "$sw" ]] &&
        pok "the switch key changed to $sw" || pbad "switch key" "${sw:-none offered}; $(err)"
    in_session 20 simurvan keyboard set --layout=ir "${args[@]}" --repeat-rate=40 --repeat-delay=300 &&
        kb_get | jq -e '.repeat_rate == 40 and .repeat_delay == 300' >/dev/null &&
        pok "key repeat set to 40 per second after 300 ms" || pbad "repeat" "$(err)"
    in_session 20 simurvan keyboard set "${args[@]}" && kb_get | jq -e --argjson l "$(jq -c .layouts <<<"$before")" '.layouts == $l' >/dev/null &&
        pok "Persian removed: the layouts are as before" || pbad "remove Persian" "$(err); $(kb_layout)"
    # As it was: the setting, the file, the first layout.
    sw=$(jq -r .switch <<<"$before")
    rate=$(jq -r .repeat_rate <<<"$before")
    delay=$(jq -r .repeat_delay <<<"$before")
    in_session 20 simurvan keyboard set "${args[@]}" "--switch=$sw" "--repeat-rate=$rate" "--repeat-delay=$delay" >/dev/null
    if ((had)); then cp -a -- "$PANELS_DIR/input.lua" "$file"; else rm -f -- "$file"; fi
    as_saman hyprctl switchxkblayout all 0 >/dev/null 2>&1
    [[ $(kb_get | jq -c '{layouts, repeat_rate, repeat_delay, active}') == "$(jq -c '{layouts, repeat_rate, repeat_delay, active}' <<<"$before")" ]] &&
        pok "the keyboard is as it was before the test" || pbad "the keyboard put back" "$(kb_get) vs $before"
    panel_end keyboard
}

# ------------------------------------------------------------ all of them
panels_e2e() {
    local t0=$SECONDS p n passed=0 all=0 checks=0 ok=0
    local -a pages
    rm -rf -- "$PANELS_DIR"
    install -d -m700 -o saman "$PANELS_DIR"
    say "PANELS: testing every panel of the desktop shell (ADR 0228)"
    panels_session || fail "panels: saman's session" "missing: $SAMAN_ENV_MISSING"
    # Every page the installed shell has (Ui.pages): each has its run here.
    mapfile -t pages < <(sed -n 's/^ *readonly property var pages: \[\(.*\)\].*$/\1/p' "$PANELS_SHELL/services/Ui.qml" | tr -d '" ' | tr ',' '\n')
    for p in "${pages[@]}"; do
        declare -F "panel_$p" >/dev/null || declare -F "panel_${p}_a" >/dev/null || fail "panel $p" "the shell has page $p and panels-guest.sh has no run for it"
    done
    panel_notifications_a
    panel_media
    panel_sound
    panel_battery
    panel_notifications_b
    panel_wifi
    panel_display
    panel_bluetooth
    panel_calendar
    panel_time
    panel_about
    panel_updates
    panel_firmware
    panel_keys
    panel_power
    panel_project
    panel_keyboard   # last: it changes the keyboard the runner types with
    qs_ipc close >/dev/null
    for p in "${pages[@]}"; do
        all=$((all + 1))
        n=${PANEL_ALL[$p]:-0}
        checks=$((checks + n))
        ok=$((ok + ${PANEL_OK[$p]:-0}))
        ((n > 0 && ${PANEL_OK[$p]:-0} == n)) && passed=$((passed + 1))
    done
    say "PANELS: $passed of $all panels passed ($ok of $checks checks), in $((SECONDS - t0)) s"
    ((passed == all && all > 0)) && pass "every panel works on the installed system ($passed of $all)" ||
        fail "panels" "$((all - passed)) of $all panels failed (PANEL lines above)"
}
