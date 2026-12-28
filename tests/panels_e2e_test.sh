#!/usr/bin/env bash
# shellcheck disable=SC2016  # the checks are code in single quotes, expanded by the inner shell
# The installed system's test of every panel of the desktop shell (ADR
# 0228: tests/e2e/panels-guest.sh, run by iso-guest.sh on boot 1 in the
# ISO E2E's x86_64 VM), checked here without a VM:
#   - every page the shell has (Ui.pages) has its run there, ends with its
#     own PANEL line and is opened by its key (actions.json) through keys
#     the runner can type (qmp_shots.py), or by the very command its key
#     runs (keys.lua) where the VM's keyboard cannot type it;
#   - each check calls what the shell's service calls: the same simurvan
#     subcommands and options, the same keys the page answers to, the same
#     hardware keys' commands (keys.lua), the same files and layers. A
#     service or page that changes its command or key fails here until
#     the guest follows it (drift);
#   - the shell answers `qs ipc call shell page`, the guest is wired into
#     boot 1 and the runner (files served, PANEL lines shown live, a boot 1
#     without the panels' total fails the job);
#   - the summary lines' form, from the guest's own functions;
#   - the stand-in media player answers MPRIS on a private session bus
#     (when dbus-run-session and gdbus are here; said when not).
# Needs bash, jq, python3, grep, sed.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
G=$ROOT/tests/e2e/panels-guest.sh
S=$ROOT/shell
PASS=0 FAIL=0
check() { # check NAME CMD...
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1))
        printf 'FAIL %s\n' "$name"
        [[ -n $out ]] && printf '%s\n' "$out" | tail -n 15
    fi
}
has() { grep -qF -- "$2" "$1"; }      # has FILE TEXT
both() { has "$1" "$2" && has "$G" "$3"; } # both SERVICE-FILE ITS-TEXT GUEST-TEXT

check "the guest script is there" test -f "$G"
[[ -f $G ]] || { printf 'panels_e2e_test: %d passed, %d failed\n' "$PASS" "$FAIL"; exit 1; }
check "it parses" bash -n "$G"

# ---------------------------------------------------------------- every panel
mapfile -t PAGES < <(sed -n 's/^ *readonly property var pages: \[\(.*\)\].*$/\1/p' "$S/services/Ui.qml" | tr -d '" ' | tr ',' '\n')
check "the shell lists its pages (Ui.pages)" test "${#PAGES[@]}" -ge 16
for p in "${PAGES[@]}"; do
    check "$p: the page has its file" test -f "$S/panels/$p/${p^}Page.qml"
    check "$p: the guest has its run" grep -qE "^panel_${p}(_a)?\(\) \{" "$G"
    check "$p: panels_e2e runs it" grep -qE "^    panel_${p}(_a)?( |$)" "$G"
    check "$p: opened by its key and closed by Escape (panel_sweep)" grep -qE "panel_sweep $p( |$)" "$G"
    check "$p: its own PANEL line (panel_end)" grep -qE "panel_end $p$" "$G"
    bind=$(jq -r --arg id "panel:$p" 'first(.actions[] | select(.id == $id) | .bind) // empty' "$ROOT/system/usr/share/simurvan/actions.json")
    check "$p: actions.json binds it to a key" test -n "$bind"
    check "$p: its key runs the shell's toggle of it" test "$(jq -r --arg id "panel:$p" 'first(.actions[] | select(.id == $id) | .do)' "$ROOT/system/usr/share/simurvan/actions.json")" = "shell:toggle $p"
    chord=$(bash -c 'say() { :; }; source "$1"; chord_of "$2"' _ "$G" "$bind")
    if [[ -n $chord ]]; then
        check "$p: the runner types its key $bind as $chord" python3 -c '
import sys; sys.path.insert(0, sys.argv[1]); import qmp_shots
k = qmp_shots.keys_of(sys.argv[2], "de")
want = ["meta_l"] + [m.lower() for m in sys.argv[3].replace(" ", "").split("+")[:-1]]
assert len(k) == 1 and k[0][:-1] == want, k' "$ROOT/tests/e2e" "$chord" "$bind"
    else
        check "$p: a key the VM's keyboard cannot type ($bind) is opened by its key's own command" \
            bash -c 'grep -qF "local panel = \"qs -p /usr/share/simurvan/shell ipc call shell\"" "$1" && grep -qF "as_saman qs -p \"\$PANELS_SHELL\" ipc call shell" "$2" && grep -qF "qs_ipc toggle \"\$1\"" "$2" && grep -qxF "PANELS_SHELL=/usr/share/simurvan/shell" "$2"' _ "$ROOT/system/usr/share/simurvan/hypr/keys.lua" "$G"
    fi
done
check "the guest checks at run time that it has a run for every page of the installed shell" \
    grep -qF 'the shell has page $p and panels-guest.sh has no run for it' "$G"
check "the shell says which page is open (qs ipc call shell page)" has "$S/shell.qml" 'function page(): string { return Ui.page; }'
check "a panel is the layer simurvan-panel, Escape goes back" bash -c 'grep -qF "WlrLayershell.namespace: \"simurvan-panel\"" "$1" && grep -qF "if (k === Qt.Key_Escape) Ui.back();" "$1" && grep -qF "layer_up simurvan-panel" "$2" && grep -qF "keys \"{esc}\"" "$2"' _ "$S/panels/Panel.qml" "$G"

# ---------------------------------------------------------------- the services' commands
check "wifi: joins as the panel does (WifiArgs.connect)" bash -c 'grep -qF "[\"wifi\", \"connect\"].concat(withPassword ? [\"--password-stdin\"] : [], sign, [\"--\", ssid])" "$1" && grep -qF "simurvan wifi connect --password-stdin -- \"\$PANELS_SSID\"" "$2"' _ "$S/services/WifiArgs.js" "$G"
check "wifi: a saved network joins with no password (Status.connect with none)" both "$S/services/WifiArgs.js" '["wifi", "connect"]' 'simurvan wifi connect -- "$PANELS_SSID"'
check "wifi: forgets as the panel does (WifiArgs.forget)" both "$S/services/WifiArgs.js" '["wifi", "forget", "--", ssid]' 'simurvan wifi forget -- "$PANELS_SSID"'
check "wifi: lists as the panel does" both "$S/services/Status.qml" '["simurvan", "wifi", "list"].concat(rescan ? ["--rescan"] : [])' 'simurvan wifi list --rescan'
check "wifi: the switch (Status.setWifi)" bash -c 'grep -qF "run([\"wifi\", on ? \"on\" : \"off\"]" "$1" && grep -qF "simurvan wifi off" "$2" && grep -qF "simurvan wifi on" "$2"' _ "$S/services/Status.qml" "$G"
check "wifi: disconnect (Status.disconnect)" both "$S/services/Status.qml" 'run(["wifi", "disconnect"]' 'simurvan wifi disconnect'
check "wifi: 1 to 9 pick a row, its password field submits on Enter" bash -c 'grep -qF "event.key >= Qt.Key_1 && event.key <= Qt.Key_9 && !root.typing" "$1" && grep -qF "onAccepted: root.submit()" "$1" && grep -qF "keys \"1\"" "$2" && grep -qF "keys \"\$PANELS_PASS{ret}\"" "$2"' _ "$S/panels/wifi/WifiPage.qml" "$G"
check "wifi: Delete twice on a saved row forgets it (WifiRow)" bash -c 'grep -qF "(event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) && net.known" "$1" && grep -qF "Status.forget(net.ssid)" "$1" && [[ $(grep -cF "keys \"{del}\"" "$2") -ge 2 ]]' _ "$S/panels/wifi/WifiRow.qml" "$G"
# changed (ADR 0294): the rows are made from the list with the live network in use (root.nets).
check "wifi: 1 is the row in use (WifiRows.rows), so the panel's keys forget it (job b6: saved: yes)" bash -c 'grep -qF "readonly property var listed: WifiRows.rows(root.nets)" "$1" && grep -qF "model: root.listed" "$1" && grep -qF "1 focuses the row in use (the first" "$2"' _ "$S/panels/wifi/WifiPage.qml" "$G"
check "wifi: the forget keys wait for the page's own scan (a scan makes the rows again, unarmed)" bash -c 'grep -qF "wifi_scan_done() { ! pgrep -u saman -f '"'"'simurvan wifi list'"'"' >/dev/null; }" "$1" && sed -n "/# Forget by the panel/,/keys \"{del}\" 1/p" "$1" | grep -qF "wait_until 30 wifi_scan_done"' _ "$G"
check "wifi: the link the readout is made from" both "$S/services/Net.qml" '["simurvan", "net", "link"]' 'simurvan net link'

check "keyboard: set, layouts as --layout=L[:V] (Keyboard.arg)" bash -c 'grep -qF "[\"simurvan\", \"keyboard\", \"set\"]" "$1" && grep -qF "\"--layout=\" + l.layout + (l.variant ? \":\" + l.variant : \"\")" "$1" && grep -qF "\"--layout=\" + .[0] + (if .[1] != \"\" then \":\" + .[1] else \"\" end)" "$2" && grep -qF "simurvan keyboard set" "$2"' _ "$S/services/Keyboard.qml" "$G"
check "keyboard: the switch key and repeat (setSwitch, setRepeat)" bash -c 'grep -qF "\"--switch=\" + option" "$1" && grep -qF "\"--repeat-rate=\" + rate, \"--repeat-delay=\" + delay" "$1" && grep -qF "\"--switch=\$sw\"" "$2" && grep -qF -- "--repeat-rate=40 --repeat-delay=300" "$2"' _ "$S/services/Keyboard.qml" "$G"
check "keyboard: use a layout (Keyboard.use)" both "$S/services/Keyboard.qml" '["hyprctl", "switchxkblayout", "all", String(i)]' 'in_session 20 hyprctl switchxkblayout all 1'
check "keyboard: next and get" bash -c 'grep -qF "[\"simurvan\", \"keyboard\", \"next\"]" "$1" && grep -qF "[\"simurvan\", \"keyboard\", \"get\"]" "$1" && grep -qF "simurvan keyboard next" "$2" && grep -qF "simurvan keyboard get" "$2"' _ "$S/services/Keyboard.qml" "$G"
check "keyboard: the bar's panel picks a chip with Right/Left and Enter" bash -c 'grep -qF "k === Qt.Key_Right || k === Qt.Key_L" "$1" && grep -qF "root.pick(chips.at)" "$1" && grep -qF "keys \"{right}\" 0.5" "$2" && grep -qF "keys \"{ret}\" 1.5" "$2"' _ "$S/panels/keyboard/KeyboardPage.qml" "$G"
check "keyboard: no line reads \$PANELS_DIR/out after a \$(kb_get) on it (kb_get's job writes out; job b6: switch key: none offered)" bash -c '! grep -nE "\\\$\(kb_get.*PANELS_DIR/out" "$1"' _ "$G"
check "keyboard: it runs last (the runner types with the keyboard it changes)" bash -c 'sed -n "/^panels_e2e() {/,/^}/p" "$1" | grep -E "^    panel_[a-z_]+( |$)" | tail -n1 | grep -q "panel_keyboard"' _ "$G"

check "display: list, set the layout at once and keep it (ADR 0254, 0337; DisplayPage); the guest tries a mode/scale/transform and a layout" bash -c 'grep -qF "[\"simurvan\", \"monitors\", \"list\"]" "$1" && grep -qF "setter.command = [\"simurvan\", \"monitors\", \"set\", \"--layout\", Display.layoutJson(root.screens, root.drafts, root.main)]" "$1" && grep -qF "simurvan monitors try --layout \"\$lay\"" "$2" && grep -qF "id: setter" "$1" && grep -qF "simurvan monitors try \"\$name\" --mode \"\$mode\" --scale \"\$scale\" --transform" "$2" && grep -qF "simurvan monitors revert" "$2" && grep -qF "simurvan monitors list" "$2" && grep -qF "{mode: \"\\(\$s.width)x\\(\$s.height)@\\(\$s.refresh)\"" "$2"' _ "$S/panels/display/DisplayPage.qml" "$G"

check "sound: a volume row takes 4 (40%), M (mute), Right (+5%)" bash -c 'grep -qF "set((k - Qt.Key_0) * 10)" "$1" && grep -qF "k === Qt.Key_M) { root.muteToggled()" "$1" && grep -qF "? 1 : 5;" "$1" && grep -qF "keys \"4\"" "$2" && grep -qF "vol_near \"\$a\" 0.40" "$2" && grep -qF "vol_near \"\$a\" 0.45" "$2"' _ "$S/components/VolumeRow.qml" "$G"
for c in 'wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+' 'wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-' 'wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle' 'wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle' 'playerctl play-pause'; do
    check "the hardware key's command, as keys.lua runs it: $c" both "$ROOT/system/usr/share/simurvan/hypr/keys.lua" "run(\"$c\")" "in_session 20 $c"
done

check "media: Space toggles, Right next, Up volume, digits jump (MediaPage, Media)" bash -c 'grep -qF "if (key === Qt.Key_Space) {" "$1" && grep -qF "Media.next();" "$1" && grep -qF "Media.stepVolume(key === Qt.Key_Up ? 1 : -1)" "$1" && grep -qF "Media.jump(key - Qt.Key_0)" "$1" && grep -qF "return length * d / 10;" "$3" && grep -qF "keys \"{space}\"" "$2" && grep -qF "keys \"{right}\"" "$2" && grep -qF "keys \"{up}\"" "$2" && grep -qF "keys \"5\"" "$2"' _ "$S/panels/media/MediaPage.qml" "$G" "$S/services/MediaLogic.js"

check "media: Space is checked by the call Media.toggle makes (togglePlaying: Pause on a playing player; job b6: Paused; started Pause)" bash -c 'grep -qF "player.togglePlaying();" "$1" && grep -qF "wait_until 5 status_is Paused && grep -qxE '"'"'Pause|PlayPause'"'"' \"\$PANELS_DIR/media.log\"" "$2"' _ "$S/services/Media.qml" "$G"
check "notifications: the centre is kept in notifications.json with the muted apps" bash -c 'grep -qF "\"/.local/state\")) + \"/simurvan/notifications.json\"" "$1" && grep -qF "muted: root.muted," "$1" && grep -qF "NOTES=/home/saman/.local/state/simurvan/notifications.json" "$2" && grep -qF "(.muted // [])" "$2"' _ "$S/services/Notifications.qml" "$G"
check "notifications: M on a card's row mutes its app" bash -c 'grep -qF "k === Qt.Key_M && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier))" "$1" && grep -qF "keys \"m\" 1" "$2"' _ "$S/panels/notifications/NotificationsPage.qml" "$G"
# ADR 0335/0360: a card stays until it is closed; only a card its sender
# marks transient goes by itself. The guest checks both, and closes the
# card that stays as its sender would (CloseNotification), never by
# waiting for a time a plain card no longer has.
check "notifications: only a transient card times out; a plain card stays until closed (ADR 0335, 0360)" bash -c '
    grep -qF "if (!row.transient || row.urgency === 2) return 0;" "$1" &&
    grep -qF "n.closed.connect(reason => root.closedBySender(k, n));" "$2" &&
    grep -qF "notify-send --transient" "$3" &&
    grep -qF "a plain card stays past its sender'"'"'s time until it is closed" "$3" &&
    grep -qF "org.freedesktop.Notifications.CloseNotification" "$3" &&
    grep -qF "a transient card goes when its time is up" "$3" &&
    ! grep -qF "\"the card goes when its time is up (6 s)\"" "$3"
' _ "$S/services/Notify.js" "$S/services/Notifications.qml" "$G"
# Greptile on #419: the timing behind those messages is run, not read.
# panel_notifications_a runs here against stand-ins: a virtual clock (sleep
# and wait_until move it, nothing waits) and a card daemon of one of three
# kinds. The daemon of ADR 0335 passes both timing checks; a daemon that
# lets plain cards time out, or one that never lets a transient card go,
# fails the one that proves it. Drop the guest's `sleep 8` or its wait for
# the transient card to go, and one of these fails.
notes_run() { # notes_run good|old|stuck: the guest's pok/pbad lines
    bash -c '
        model=$1
        eval "$(sed -n "/^panel_notifications_a() {/,/^}/p" "$2")"
        T=0 N=0 OUT="" cards=()
        tick() { T=$((T + $1)); }
        tenths() { awk -v s="$1" "BEGIN { printf \"%d\", s * 10 + 0.5 }"; }
        sleep() { tick "$(tenths "$1")"; }
        up() { # a card is on the screen at time T
            local c id tr to at closed
            for c in "${cards[@]}"; do
                read -r id tr to at closed <<<"$c"
                ((closed)) && continue
                case $model in
                    good) ((tr == 0 || T < at + to)) && return 0 ;;
                    old) ((T < at + to)) && return 0 ;;
                    stuck) return 0 ;;
                esac
            done
            return 1
        }
        layer_up() { up; }
        layer_gone() { ! up; }
        wait_until() {
            local left=$(( $(tenths "$1") ))
            shift
            while :; do
                "$@" && return 0
                ((left <= 0)) && return 1
                tick 3
                left=$((left - 3))
            done
        }
        in_session() {
            shift
            case $1 in
                notify-send)
                    shift
                    local tr=0 to=50
                    while (($#)); do
                        case $1 in
                            --transient) tr=1 ;;
                            -t) to=$(($2 / 100)); shift ;;
                        esac
                        shift
                    done
                    N=$((N + 1)) OUT=$N
                    cards+=("$N $tr $to $T 0")
                    ;;
                gdbus)
                    local id=${!#} i c
                    for i in "${!cards[@]}"; do
                        c=${cards[$i]}
                        [[ ${c%% *} == "$id" ]] && cards[i]="${c% *} 1"
                    done
                    ;;
            esac
            return 0
        }
        out() { printf "%s\n" "$OUT"; }
        err() { :; }
        note_kept() { :; }
        toast_never() { :; }
        panel_begin() { :; }
        panel_sweep() { :; }
        panel_open() { return 1; }
        simurvan_status_as_saman() { printf "{\"dnd\": true}\n"; }
        pok() { printf "ok %s\n" "$1"; }
        pbad() { printf "bad %s\n" "$1"; }
        NOTES=/nonexistent
        panel_notifications_a
    ' _ "$1" "$G" 2>/dev/null
}
good=$(notes_run good) old=$(notes_run old) stuck=$(notes_run stuck)
check "notifications, run with stand-ins: ADR 0335's daemon passes both timing checks (Greptile on #419)" bash -c '
    grep -qx "ok a plain card stays past its sender'"'"'s time until it is closed (asked 6 s, still up at 8 s)" <<<"$1" &&
    grep -qx "ok its sender closes it (CloseNotification): the card goes, the centre keeps it" <<<"$1" &&
    grep -qx "ok a transient card goes when its time is up (3 s)" <<<"$1"' _ "$good"
check "... a daemon that times out a plain card fails the guest's check that it stays" \
    grep -qx "bad a plain card stays past its sender's time until it is closed" <<<"$old"
check "... a daemon that never lets a transient card go fails the guest's check that it goes" \
    grep -qx "bad a transient card goes when its time is up (3 s)" <<<"$stuck"
check "notifications: cards are the layer simurvan-notifications" both "$S/bar/Toasts.qml" 'WlrLayershell.namespace: "simurvan-notifications"' 'layer_up simurvan-notifications'
check "notifications: do not disturb as the switch sets it (Status.setDnd)" bash -c 'grep -qF "run([\"dnd\", on ? \"on\" : \"off\"])" "$1" && grep -qF "simurvan dnd on" "$2" && grep -qF "simurvan dnd off" "$2"' _ "$S/services/Status.qml" "$G"
check "notifications: what the shell reads of it comes every 30 s (the guest waits 36)" bash -c 'grep -A1 "long, default_value_t = 30" "$1" | grep -q helper_interval && grep -qF "DND_AT + 36" "$2"' _ "$ROOT/crates/simurvan-cli/src/main.rs" "$G"

check "battery: low is 15% or less, the status' fields" bash -c 'grep -qF "pub const LOW_PERCENT: u8 = 15;" "$1" && grep -qF "pub percent: u8," "$1" && grep -qF "pub low: bool," "$1" && grep -qF "battery 12 discharging off" "$2" && grep -qF ".percent == \$p and .state == \$st and .low == \$low" "$2"' _ "$ROOT/crates/simurvan-status/src/battery.rs" "$G"

check "time, about: the panels' commands" bash -c 'grep -qF "[\"simurvan\", \"system\", \"time\"]" "$1" && grep -qF "[\"simurvan\", \"system\", \"about\"]" "$1" && grep -qF "\"timezone\"" "$1" && grep -qF "simurvan system time" "$2" && grep -qF "simurvan system about" "$2" && grep -qF "simurvan system timezone" "$2"' _ "$S/services/System.qml" "$G"
check "bluetooth: its restart's words with no adapter, said before any bluetoothctl" bash -c 'grep -qF "if !root.lists(BT_CLASS, \"hci\")" "$1" && grep -qF "\"No Bluetooth adapter found.\"," "$1" && grep -qF "\"bluetooth-restart\"" "$3" && grep -qF "simurvan system bluetooth-restart" "$2" && grep -qF "No Bluetooth adapter found" "$2"' _ "$ROOT/crates/simurvan-cli/src/system_panel.rs" "$G" "$S/services/System.qml"
check "updates: the check" both "$S/services/Updates.qml" '["simurvan", "update", "--dry-run", "--json"]' 'simurvan update --dry-run --json'
check "firmware: the status" both "$S/services/Firmware.qml" '["simurvan", "firmware", "status"]' 'simurvan firmware status'
check "project: the list" both "$S/services/Projects.qml" '["simurvan", "project", "list"]' 'simurvan project list'
# ADR 0230: the git folders the panel suggests, its name typed and Enter add and open the project.
check "project: the suggestions" both "$S/panels/project/ProjectPage.qml" '["simurvan", "project", "suggest"]' 'in_session 20 simurvan project suggest'
check "project: the suggestion's fields, as the page reads them" bash -c 'grep -qF "pub path: String," "$1" && grep -qF "pub git: bool," "$1" && grep -qF "pub branch: Option<String>," "$1" && grep -qF "pub project: Option<String>," "$1" && grep -qF ".path == \$p and .git and .branch == \"main\" and .project == null" "$2"' _ "$ROOT/crates/simurvan-cli/src/project_panel.rs" "$G"
check "project: words find the folder, Enter adds it with simurvan project add and opens it on p:<name>" bash -c 'grep -qF "ProjectLogic.rows(root.found, root.q, root.home)" "$1" && grep -qF "[\"simurvan\", \"project\", \"add\", \"--name=\" + e.name, \"--\", e.path]" "$1" && grep -qF "Projects.openProject({ name: adder.name, path: adder.path })" "$1" && grep -qF "return \"p:\" + p.name;" "$3" && grep -qF "keys \"\$PROJ_NAME\" 1" "$2" && grep -qF "wait_until 10 project_listed \"\$PROJ_NAME\"" "$2" && grep -qF "wait_until 10 workspace_is \"p:\$PROJ_NAME\" && wait_until 15 terminal_on \"p:\$PROJ_NAME\"" "$2"' _ "$S/panels/project/ProjectPage.qml" "$G" "$S/services/Projects.qml"
check "project: the name typed is one the panel finds by words (no digit, which picks a row)" bash -c 'n=$(sed -n "s/^PROJ_NAME=//p" "$1"); [[ $n =~ ^[a-z]+$ ]]' _ "$G"
check "project: system.toml is put back and the folder removed" bash -c 'grep -qF "cp -a -- \"\$PANELS_DIR/system.toml\" \"\$PROJ_CONF\"" "$1" && grep -qF "rm -rf -- \"\$PROJ_DIR\"" "$1"' _ "$G"
check "power: what its rows run is what logind is asked about" bash -c 'grep -qF "reboot: [\"systemctl\", \"reboot\"]" "$1" && grep -qF "poweroff: [\"systemctl\", \"poweroff\"]" "$1" && grep -qF "for m in CanPowerOff CanReboot" "$2" && ! grep -qE "systemctl (--dry-run )?(reboot|poweroff)\b" <(grep -v "^ *#" "$2" | grep -v "rows run")' _ "$S/panels/power/PowerPage.qml" "$G"
check "keys: the list the panel shows is actions.json, compared with hyprctl -j binds" bash -c 'grep -qF "actions.json" "$1" && grep -qF "hyprctl -j binds" "$2" && grep -qF "/usr/share/simurvan/actions.json" "$2"' _ "$ROOT/system/usr/share/simurvan/hypr/keys.lua" "$G"
# ADR 0229: the Keys panel runs a key with Enter, found by a word or a chord.
check "keys: a word, then Enter, runs its key's shell call (KeysPage, Actions.run)" bash -c 'grep -qF "root.run(root.selAction)" "$1" && grep -qF "[\"qs\", \"-p\", Quickshell.shellDir, \"ipc\", \"call\", \"shell\"].concat(plan.args)" "$2" && grep -qF "keys \"battery\" 1" "$3" && grep -qF "wait_until 10 page_is battery" "$3"' _ "$S/panels/keys/KeysPage.qml" "$S/services/Actions.qml" "$G"
check "keys: Ctrl+D is looked up as SUPER+Ctrl+D, the runner types Ctrl alone" bash -c 'grep -qF "KeysLogic.chordOf(k, event.text, mods, true)" "$1" && grep -qF "keys \"{ctrl-d}\" 1" "$2" && grep -qF "wait_until 10 page_is display" "$2"' _ "$S/panels/keys/KeysPage.qml" "$G"
check "the runner types Ctrl with a key, no Super" python3 -c '
import sys; sys.path.insert(0, sys.argv[1]); import qmp_shots
assert qmp_shots.keys_of("{ctrl-d}", "de") == [["ctrl", "d"]]' "$ROOT/tests/e2e"
check "keys: Enter on Terminal asks Hyprland for keys.lua's own dispatcher" bash -c 'grep -qF "simurvan.action = function(id) return bound[id] end" "$1" && grep -qF "\"simurvan.action(\" + luaString(a.id) + \")\"" "$2" && grep -qF "keys \"terminal\" 1" "$3" && grep -qF "terminals_above \"\$before\"" "$3"' _ "$ROOT/system/usr/share/simurvan/hypr/keys.lua" "$S/services/KeysLogic.js" "$G"
check "commands that ask polkit run inside the session (Hyprland's exec), as the shell's do" grep -qF 'hyprctl dispatch "hl.dsp.exec_cmd(\"$n.sh\")"' "$G"

# ---------------------------------------------------------------- wiring
check "iso-guest.sh sources it, says the desktop is up and runs it on boot 1" bash -c 'grep -qF "source \"\$(dirname -- \"\${BASH_SOURCE[0]}\")/panels-guest.sh\"" "$1" && sed -n "/^stage1() {/,/^}/p" "$1" | grep -qx "    panels_up" && sed -n "/^stage1() {/,/^}/p" "$1" | grep -qx "    panels_e2e"' _ "$ROOT/tests/e2e/iso-guest.sh"
check "the runner serves it and the media player" bash -c 'grep -qF "install -m644 \"\$HERE/panels-guest.sh\" \"\$WORK/www/guest/panels-guest.sh\"" "$1" && grep -qF "install -m755 \"\$HERE/mpris_player.py\" \"\$WORK/www/guest/mpris_player.py\"" "$1"' _ "$ROOT/tests/e2e/iso-x86_64.sh"
check "the runner shows the PANEL lines while the VM runs" bash -c 'grep -qF "tail -n +1 -F --pid=\"\$qpid\" -- \"\$log\"" "$1" && grep -qF "E2E: (PANELS:|PANEL )" "$1"' _ "$ROOT/tests/e2e/iso-x86_64.sh"
check "a boot 1 without the panels' total, or with a failed panel, fails the job" bash -c 'grep -qF "the panels of the desktop shell were not tested on boot 1" "$1" && grep -qF "E2E: PANEL [a-z]*: FAIL" "$1"' _ "$ROOT/tests/e2e/iso-x86_64.sh"
check "the runner types Delete and Super+Ctrl chords" python3 -c '
import sys; sys.path.insert(0, sys.argv[1]); import qmp_shots
assert qmp_shots.keys_of("{del}", "de") == [["delete"]]
assert qmp_shots.keys_of("{super-ctrl-esc}", "de") == [["meta_l", "ctrl", "esc"]]
assert qmp_shots.keys_of("{super-ctrl-}", "us") == []' "$ROOT/tests/e2e"

# ---------------------------------------------------------------- the harness reaches the real shell
# (each of these failed on the first CI run of ADR 0228, job 39)
IG=$ROOT/tests/e2e/iso-guest.sh
check "as saman: the session env has the runtime dir, Hyprland's instance, the Wayland socket and the bus" bash -c '
f=$(sed -n "/^saman_env() {/,/^}/p" "$1")
for k in "XDG_RUNTIME_DIR=\"\$run\"" "HYPRLAND_INSTANCE_SIGNATURE=\"\$sig\"" "WAYLAND_DISPLAY=\"\$wl\"" "DBUS_SESSION_BUS_ADDRESS=\"unix:path=\$run/bus\"" "-type s -name '"'"'wayland-*'"'"'" "SAMAN_ENV_MISSING="; do
    grep -qF -- "$k" <<<"$f" || { echo "saman_env lacks $k"; exit 1; }
done
sed -n "/^as_saman() {/,/^}/p" "$1" | grep -qF "runuser -u saman -- env \"\${SAMAN_ENV[@]}\" \"\$@\""' _ "$IG"
check "the panels find saman's session once, say it, and fail when a part is missing" bash -c '
grep -qF "say \"PANELS: saman'"'"'s session: \${SAMAN_ENV[*]}\"" "$1" && grep -qF "say \"PANELS: saman'"'"'s session is missing \${SAMAN_ENV_MISSING}" "$1" &&
sed -n "/^panels_e2e() {/,/^}/p" "$1" | grep -qF "panels_session || fail \"panels: saman'"'"'s session\"" && grep -qF "qs_ipc() { as_saman qs -p" "$1"' _ "$G"

# The guest's own functions, with Hyprland's exec a bash started 0.3 s
# later (as it is: the dispatch answers before the job runs). E2E_EXEC
# picks the start for the timeout checks, so they race nothing against
# the 0.3 s (a 1 s limit ends anywhere in 0-1 s, as wait_until counts
# whole seconds): "running" answers once a process E2E_RUNNING names
# runs (the job started before its time began), "late" only writes the
# job's script to $W2/late for the check to start it after in_session
# gave up.
W2=$(mktemp -d)
mkdir -p "$W2/bin"
guest() { # guest CODE: CODE run with the guest sourced
    env PATH="$W2/bin:$PATH" bash -c '
set -u
STATE=$1/state; mkdir -p "$STATE"; E2E_W=$1
say() { printf "E2E: %s\n" "$*"; }; pass() { say "PASS $1"; }; fail() { say "FAIL $1: ${2:-}"; }
wait_until() { local end=$((SECONDS + $1)); shift; while ((SECONDS < end)); do "$@" && return 0; sleep 0.1; done; "$@"; }
chown() { :; }; shot() { :; }
as_saman() {
    [[ $1 == hyprctl && $2 == dispatch ]] || return 1
    local f=${3#hl.dsp.exec_cmd(\"} i; f=${f%\")}
    case ${E2E_EXEC:-} in
    running)
        (exec bash "$f") </dev/null >/dev/null 2>&1 &
        for ((i = 0; i < 300; i++)); do pgrep -fx "$E2E_RUNNING" >/dev/null && { : >"$E2E_W/ran"; break; }; sleep 0.1; done ;;
    late) printf "%s" "$f" >"$E2E_W/late" ;;
    *) (sleep 0.3; exec bash "$f") </dev/null >/dev/null 2>&1 & ;;
    esac
    echo ok
}
source "$2"
PANELS_DIR=$1/p; rm -rf "$PANELS_DIR"; mkdir -p "$PANELS_DIR"
eval "$3"' _ "$W2" "$G" "$1"
}
export -f guest
export W2 G
check "in_session: a job run in a subshell (\$(kb_get)) is not taken for the next one (job 39: keyboard)" bash -c '
r=$("$@" "a=\$(in_session 5 echo one); in_session 5 echo two; printf \"%s|%s\" \"\$a\" \"\$(out)\"" 2>&1); [[ $r == "|two" ]] || { echo "got: $r"; exit 1; }' _ guest
check "in_session: no job script is written twice (job 39: \"line 3: b-45.out: command not found\")" bash -c '
r=$("$@" "x=\$(in_session 5 echo a); y=\$(in_session 5 echo b); in_session 5 echo c; ls \"\$PANELS_DIR\" | grep -c \"^job-.*\.sh\$\"" 2>&1); [[ $r == 3 ]] || { echo "got: $r"; exit 1; }' _ guest
export E2E_SLEEP=37.25
check "in_session: a job not done in its time is stopped with what it started, 124, PANELS_TIMEDOUT" bash -c '
w=$1; shift; rm -f "$w/ran"
t=$SECONDS
r=$(E2E_EXEC=running E2E_RUNNING="sleep $E2E_SLEEP" "$@" "in_session 1 sleep \"\$E2E_SLEEP\"; echo \"rc=\$? timedout=\$PANELS_TIMEDOUT\"; sleep 0.5" 2>&1)
left=$(pgrep -fx "sleep $E2E_SLEEP"); pkill -fx "sleep $E2E_SLEEP"
[[ -e $w/ran ]] || { echo "the job never started: $r"; exit 1; }
[[ $r == *"rc=124 timedout=1"* && -z $left && $((SECONDS - t)) -lt 10 ]] || { echo "got: $r; still running: ${left:-none}"; exit 1; }' _ "$W2" guest
check "in_session: a job Hyprland starts only after its time is up ends unrun, 124, PANELS_TIMEDOUT" bash -c '
w=$1; shift; rm -f "$w/late"
r=$(E2E_EXEC=late "$@" "in_session 1 sleep \"\$E2E_SLEEP\"; echo \"rc=\$? timedout=\$PANELS_TIMEDOUT\"" 2>&1)
[[ -s $w/late ]] || { echo "no job was dispatched: $r"; exit 1; }
f=$(cat "$w/late")
timeout 10 bash "$f"; late=$?
left=$(pgrep -fx "sleep $E2E_SLEEP"); pkill -fx "sleep $E2E_SLEEP"
[[ $r == *"rc=124 timedout=1"* && $late == 0 && -z $left && ! -e ${f%.sh}.rc ]] || { echo "got: $r; the late job: exit $late; still running: ${left:-none}"; exit 1; }' _ "$W2" guest

check "battery: charging draws current in, so UPower says charging; on battery it flows out (job 39: 70% charging)" bash -c '
r=$("$@" "TP=\$PANELS_DIR/tp; mkdir -p \"\$TP\"; for a in \"70 charging on\" \"12 discharging off\" \"100 full on\"; do battery \$a; tp_now; echo; done" 2>&1)
want="battery_capacity=70 battery_status=charging battery_current=1600 ac_online=on 
battery_capacity=12 battery_status=discharging battery_current=-1600 ac_online=off 
battery_capacity=100 battery_status=full battery_current=1600 ac_online=on "
[[ $r == "$want" ]] || { echo "got: $r"; exit 1; }' _ guest
check "battery: the charging and low checks read UPower's AC too" bash -c 'grep -qF "wait_until 15 bat_is 70 charging false && wait_until 5 ac_is yes" "$1" && grep -qF "wait_until 15 bat_is 12 discharging true && wait_until 5 ac_is no" "$1" && grep -qF "line_power_test_ac" "$1"' _ "$G"

cat >"$W2/sd" <<'SD'
systemctl() { echo "systemctl $*" >>"$PANELS_DIR/systemctl"; case $* in *ActiveState*) echo inactive ;; *ConditionResult*) echo no ;; esac; }
busctl() { echo "busctl asked with BlueZ not running" >&2; return 1; }
panel_sweep() { :; }
BT_SYS=$PANELS_DIR/no-such-class BT_LIMIT=2
SD
printf '#!/bin/bash\n[[ $E2E_BT == hang ]] && exec sleep 37.5\necho "error: Bluetooth was not restarted: No Bluetooth adapter found." >&2\nexit 1\n' >"$W2/bin/simurvan"
chmod +x "$W2/bin/simurvan"
check "bluetooth: no adapter is BlueZ not running and the restart's words; units reloaded first (job 39)" bash -c '
w=$1; shift
r=$(E2E_BT=words "$@" "source \"$w/sd\"; panel_bluetooth; head -n1 \"\$PANELS_DIR/systemctl\"" 2>&1)
grep -qx "E2E: PASS panel bluetooth: no adapter: BlueZ is not running (bluetooth.service inactive, its condition on /sys/class/bluetooth not met), so the shell has no adapter" <<<"$r" &&
grep -qx "E2E: PASS panel bluetooth: with no adapter, its restart says so: \"Bluetooth was not restarted: No Bluetooth adapter found.\"" <<<"$r" &&
grep -qx "systemctl daemon-reload" <<<"$r" && ! grep -q FAIL <<<"$r" || { echo "got: $r"; exit 1; }' _ "$W2" guest
check "bluetooth: a restart that does not end is said as a product bug, in its time, and stopped" bash -c '
w=$1; shift
t=$SECONDS
r=$(E2E_BT=hang "$@" "source \"$w/sd\"; panel_bluetooth; sleep 0.5" 2>&1)
left=$(pgrep -fx "sleep 37.5"); pkill -fx "sleep 37.5"
grep -q "^E2E: FAIL panel bluetooth: with no adapter, its restart ends and says so: product bug: simurvan system bluetooth-restart did not end in 2 s" <<<"$r" &&
[[ -z $left && $((SECONDS - t)) -lt 12 ]] || { echo "got: $r; still running: ${left:-none}"; exit 1; }' _ "$W2" guest
check "the panel says no adapter in words when the shell has none (BluetoothPage)" bash -c 'grep -qF "visible: root.adapter === null" "$1" && grep -qF "text: \"No Bluetooth adapter found.\"" "$1" && grep -qF "the page says \"No" "$2"' _ "$S/panels/bluetooth/BluetoothPage.qml" "$G"
rm -rf -- "$W2"

# ---------------------------------------------------------------- its lines
lines=$(bash -c 'say() { printf "E2E: %s\n" "$*"; }; pass() { say "PASS $1"; }; fail() { say "FAIL $1: $2"; }
source "$1"; PANEL_NAME=wifi; pok "a"; pok "b"; panel_end wifi
PANEL_NAME=sound; pok "a"; pbad "it went wrong" "detail"; pbad "second"; panel_end sound; panel_end calendar' _ "$G" 2>&1)
check "a panel that passed: PANEL wifi: PASS 2/2" grep -qx 'E2E: PANEL wifi: PASS 2/2' <<<"$lines"
check "a panel that failed: PANEL sound: FAIL 1/3 and its first reason" grep -qx 'E2E: PANEL sound: FAIL 1/3 it went wrong' <<<"$lines"
check "a panel with no check is a failure" grep -qx 'E2E: PANEL calendar: FAIL 0/0 no check ran' <<<"$lines"
check "each check is a PASS/FAIL line of iso-guest.sh, named by its panel" grep -qx 'E2E: FAIL panel sound: it went wrong: detail' <<<"$lines"
check "the desktop up and the total are said" bash -c 'grep -qF "say \"PANELS: system up" "$1" && grep -qF "say \"PANELS: \$passed of \$all panels passed" "$1"' _ "$G"

# ---------------------------------------------------------------- the media player
if command -v dbus-run-session >/dev/null && command -v gdbus >/dev/null && python3 -c 'import ctypes; ctypes.CDLL("libgio-2.0.so.0")' 2>/dev/null; then
    W=$(mktemp -d)
    trap 'rm -rf -- "$W"' EXIT
    cat >"$W/run.sh" <<'EOF'
python3 "$1" "$2/log" &
pid=$!
D=(gdbus call --session -d org.mpris.MediaPlayer2.simurvan_e2e -o /org/mpris/MediaPlayer2)
for _ in $(seq 1 50); do "${D[@]}" -m org.freedesktop.DBus.Properties.Get org.mpris.MediaPlayer2.Player PlaybackStatus >/dev/null 2>&1 && break; sleep 0.1; done
{
    "${D[@]}" -m org.freedesktop.DBus.Properties.Get org.mpris.MediaPlayer2.Player PlaybackStatus
    "${D[@]}" -m org.mpris.MediaPlayer2.Player.PlayPause
    "${D[@]}" -m org.freedesktop.DBus.Properties.Get org.mpris.MediaPlayer2.Player PlaybackStatus
    "${D[@]}" -m org.mpris.MediaPlayer2.Player.Next
    "${D[@]}" -m org.freedesktop.DBus.Properties.Get org.mpris.MediaPlayer2.Player Metadata
    "${D[@]}" -m org.mpris.MediaPlayer2.Player.SetPosition /org/simurvan/e2e/track/2 120000000
    "${D[@]}" -m org.freedesktop.DBus.Properties.Set org.mpris.MediaPlayer2.Player Volume '<0.55>'
    "${D[@]}" -m org.freedesktop.DBus.Properties.Get org.mpris.MediaPlayer2.Player Volume
} >"$2/out" 2>&1
kill "$pid"
EOF
    timeout 60 dbus-run-session -- bash "$W/run.sh" "$ROOT/tests/e2e/mpris_player.py" "$W" >/dev/null 2>&1
    check "the media player plays, then PlayPause pauses it" bash -c 'grep -qF "(<'"'"'Playing'"'"'>,)" "$1" && grep -qF "(<'"'"'Paused'"'"'>,)" "$1"' _ "$W/out"
    check "Next is the second track, with its length and trackid" grep -qF "'xesam:title': <'Panels Track Two'>" "$W/out"
    check "every call is in its log, as the guest reads it" bash -c 'printf "started\nPlayPause\nNext\nSetPosition 120000000\nVolume 0.55\n" | cmp -s - "$1"' _ "$W/log"
else
    printf 'note: no dbus-run-session, gdbus or GIO here: the media player is not run (its MPRIS is checked in the VM only)\n'
fi

printf 'panels_e2e_test: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
