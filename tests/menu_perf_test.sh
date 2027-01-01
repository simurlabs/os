#!/usr/bin/env bash
# simurvan:exclusive
# shellcheck disable=SC2016  # literal $ in the bash -c checks, node and python
# The Simurvan menu's speed budget (ADR 0245), in three parts.
#
#  1. The code (always): what makes a frame cost script or layout is not
#     in the menu or the shell's kit of parts: animations are render-thread
#     animators (opacity, scale, x, y) or colour fades only, no animated
#     width, height or custom property, no fast timer, no clock read in a
#     binding, no blur, no monospace and no capitals; the card is square;
#     a key walks the search index and never rebuilds it.
#  2. The search (always, needs node): MenuText.rank over a 500-entry
#     index, 30 rounds of 20 queries typed letter by letter; the 95th
#     percentile of one key's search must be within the budget (4 ms) and
#     within 15% of the stored baseline scaled by this machine's own speed
#     (a fixed loop timed first, so a slower runner is not a regression).
#  3. The menu itself (MENU_PERF_LIVE=1, needs sway, grim and quickshell;
#     CI's headless-compositor job): the real shell in headless sway with
#     software rendering, the menu opened and closed 20 times through IPC:
#     the time from the call to the menu's first drawn frame (the shell
#     logs it with SIMURVAN_PERF=1); the median within a fixed budget
#     (100 ms, the menu, the Wi-Fi panel, the Themes room and the
#     wallpaper changer alike; ADR 0266, 0404, 0407), the 95th
#     percentile said, not gated; and the shell's memory growth over the 20
#     cycles (at most 12 MiB). Software rendering is not a GPU: these are
#     gates against regressions, not the design targets of ADR 0245.
#  4. No process on open (MENU_PERF_EXEC=1, the same compositor; needs
#     strace; ADR 0312): the same shell run twice under
#     `strace -f -e trace=execve`, every program it starts timed from the
#     shell's own start: once with the menu opened and closed 50 times
#     (each open drawn), once left alone for the same span. The shell's
#     timers keep one clock in both runs, so a program the opens run
#     starts more often than the control run, even once, fails.
#
#   tests/menu_perf_test.sh [SIMURVAN_BINARY]
#
# MENU_PERF_RECORD=1 writes the measured numbers as the new baseline.
# MENU_PERF_TIMED=0 leaves out the timed search (2.): a caller that gates
# on counts and orders alone (shell_live_test.sh, which runs beside other
# files) must not fail on a busy machine's times.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
BASE=$ROOT/tests/fixtures/menu_perf_baseline.json
PASS=0 FAIL=0
ok() { # ok NAME CONDITION-EXIT-STATUS
    if [[ $2 == 0 ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; fi
}
check() { # check NAME CMD...
    local name=$1
    shift
    "$@" >/dev/null 2>&1
    ok "$name" $?
}

# opens_stats FILE: "N P50 P95" of the open times in FILE, by the rule of
# the menu's and Wi-Fi's check below: the median is the upper middle
# sample (sorted[n // 2]), the tail the nearest rank (the 19th of 20).
opens_stats() {
    python3 - "$1" <<'PY'
import math, sys
o = sorted(int(x) for x in open(sys.argv[1]).read().split() if x.lstrip("-").isdigit())
print(len(o), o[len(o) // 2] if o else -1, o[max(0, math.ceil(len(o) * 0.95) - 1)] if o else -1)
PY
}

LA=$ROOT/shell/launcher/Launcher.qml
KIT=("$ROOT/shell/components/Surface.qml" "$ROOT/shell/components/MenuTab.qml" "$ROOT/shell/components/AppTile.qml" "$ROOT/shell/components/LiveTile.qml" "$ROOT/shell/components/LineSlider.qml")
MENU=("$LA" "${KIT[@]}")

# ---- 1. The code
check "the menu and its parts exist" test -s "$LA" -a -s "${KIT[0]}" -a -s "${KIT[1]}" -a -s "${KIT[2]}" -a -s "${KIT[3]}" -a -s "${KIT[4]}"
check "no animation runs script per frame (NumberAnimation, PropertyAnimation, Smoothed, Spring)" \
    bash -c '! grep -nE "\b(NumberAnimation|PropertyAnimation|SmoothedAnimation|SpringAnimation|AnchorAnimation|ParentAnimation)\b" "$@"' _ "${MENU[@]}"
check "nothing animates a size or a place by layout (Behavior on width, height, x, y, implicit*)" \
    bash -c '! grep -nE "Behavior on (width|height|x|y|implicitWidth|implicitHeight|contentY|anchors)" "$@"' _ "${MENU[@]}"
check "every Behavior is a render-thread animator or a colour fade" \
    python3 - "${MENU[@]}" <<'PY'
import re, sys
bad = []
for f in sys.argv[1:]:
    s = open(f).read()
    # An `enabled:` line may come first (ADR 0345); the animation follows it.
    for m in re.finditer(r"Behavior on (\w+)\s*\{\s*(?:enabled:[^\n]*\n\s*)?(\w+)", s):
        prop, anim = m.group(1), m.group(2)
        if anim not in ("OpacityAnimator", "ScaleAnimator", "XAnimator", "YAnimator", "RotationAnimator", "ColorAnimation"):
            bad.append(f"{f}: Behavior on {prop} uses {anim}")
        if anim == "ColorAnimation" and prop not in ("color",):
            bad.append(f"{f}: ColorAnimation on {prop}")
sys.exit(1 if bad else print("\n".join(bad)) or 0)
PY
# ADR 0345 (Saman, 2026-12-27): the menu opens at once. No reveal: the card
# and the dim are whole on the first frame after the key, and Hyprland does
# not fade the menu's layer in either (no_anim, as the island and rail).
check "ADR 0345: the menu has no open animation" python3 - "$LA" <<'PY'
import sys
s = open(sys.argv[1]).read()
bad = [w for w in ("id: reveal", "reveal.restart()", "OpacityAnimator {\n            target: card", "ScaleAnimator {\n            target: card", "dim.opacity") if w in s]
sys.exit(1 if bad else 0)
PY
# Opening resets the body to home (after a search, or from All apps): that
# switch is set at once, never faded, so the first frame is the settled menu
# (Greptile on #404). The views still fade when you move between them.
check "ADR 0345: opening switches the body's view at once, with no fade" python3 - "$LA" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
behaviours = re.findall(r"Behavior on opacity \{\s*enabled: !win\.opening\s*OpacityAnimator \{\s*duration: Theme\.motionFast", s)
handler = re.search(r"onOpenChanged: if \(open\) \{\s*win\.opening = true;(.*?)\n    \}\n", s, re.S)
ok = len(behaviours) == 3 and "property bool opening: false" in s and handler and "Qt.callLater(() => win.opening = false)" in handler.group(1)
sys.exit(0 if ok else 1)
PY
check "ADR 0345: Hyprland never fades the menu's layer in" \
    grep -qF 'hl.layer_rule({ name = "simurvan-menu", match = { namespace = "^simurvan-menu$" }, no_anim = true })' "$ROOT/system/usr/share/simurvan/hypr/look.lua"
check "ADR 0345: the record is written and indexed" bash -c '[[ -f "$1/docs/adr/0345-the-menu-opens-at-once.md" ]] && grep -qF "0345-the-menu-opens-at-once.md" "$1/docs/adr/README.md"' _ "$ROOT"
check "no timer faster than 100 ms in the menu" \
    python3 - "${MENU[@]}" <<'PY'
import re, sys
for f in sys.argv[1:]:
    for m in re.finditer(r"Timer\s*\{[^}]*interval:\s*(\d+)", open(f).read(), re.S):
        if int(m.group(1)) < 100:
            sys.exit(1)
PY
check "no clock read in a binding (Date.now only in handlers)" \
    bash -c '! grep -nE "^\s*(readonly )?(required )?property [^:]+:.*Date\.now" "$@"' _ "${MENU[@]}"
check "no blur anywhere in the menu" bash -c '! grep -nE "MultiEffect|FastBlur|GaussianBlur|blurEnabled|ShaderEffect" "$@"' _ "${MENU[@]}"
check "no monospace and no capitals in the menu" \
    bash -c '! grep -nE "fontMono|JetBrains|toUpperCase\(|Font\.AllUppercase|SmallCaps" "$@"' _ "${MENU[@]}"
check "numbers in tabular figures" bash -c 'grep -qF "\"tnum\": 1" "$1"' _ "$LA"
check "the card is the shell's surface: square on every theme unless Rounded corners is on (ADR 0371), edged by the theme's hairline (ADR 0248) or, when chosen, like the windows (ADR 0249)" \
    bash -c 'grep -qF "Surface {" "$1" && ! grep -qF "Card {" "$1" && [[ $(grep -cF "radius: Theme.radiusOuter" "$2") == 2 ]] && grep -qF "border.color: Appearance.edgeLikeWindows ? Theme.accent : Theme.border" "$2" && grep -qF "border.width: Appearance.edgeLikeWindows ? Theme.windowBorder : Theme.borderWidth" "$2" && grep -qF "readonly property int radiusOuter: radiusWindow" "$3" && grep -qF "readonly property bool rounded: radiusWindow > 0" "$3"' _ "$LA" "${KIT[0]}" "$ROOT/shell/services/Theme.qml"
check "the shadow is one pre-blurred picture in nine pieces" \
    bash -c 'grep -qF "BorderImage {" "$1" && grep -qF "art/shadow.png" "$1" && test -s "$2"' _ "${KIT[0]}" "$ROOT/shell/components/art/shadow.png"
check "the desktop only lightly dimmed (at most 25%)" \
    bash -c 'grep -qE "Theme\.dark \? 0\.(1|2)[0-9]? : 0\.[01][0-9]?\)" "$1"' _ "$LA"
check "a key searches the index, built when the list changes" \
    bash -c 'grep -qF "readonly property var index: MenuText.indexed(root.items, root.keys.apps)" "$1" && grep -qF "MenuText.rank(root.index, query" "$1" && ! grep -qE "function search[^}]*root\.items" "$1"' _ "$ROOT/shell/services/Menu.qml"
check "the window is made once per screen and never unmapped: closed, clear, under every window, with no input and no keys" \
    bash -c 'grep -qF "visible: true" "$1" && ! grep -qF "visible: open" "$1" && grep -qF "layer: open ? WlrLayer.Overlay : WlrLayer.Background" "$1" && grep -qF "visible: win.open" "$1" && grep -qF "mask: open ? null : closedMask" "$1" && grep -qF "keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None" "$1" && grep -qE "Variants \{\s*$" "$2" && grep -qF "Launcher {}" "$2"' _ "$LA" "$ROOT/shell/shell.qml"
check "views built only while open (Appearance, Keyboard, Install)" \
    bash -c '[[ $(grep -c "active: Ui.menuPage" "$1") -ge 3 ]]' _ "$LA"
check "the lists reuse their rows" bash -c '[[ $(grep -c "reuseItems: true" "$1") -ge 2 ]]' _ "$LA"
# ADR 0258: the Install tab's page finds any package without costing the
# menu a frame: its motion is render-thread animators (the job's moving
# line too), its rows are built as they come into view and reused, a key
# never waits on a search (the words are searched once the typing rests,
# the newest only, by `simurvan apps search` from its own index), and
# nothing on the page runs a command.
IV=$ROOT/shell/launcher/install/InstallView.qml
INS=$ROOT/shell/services/Installs.qml
check "the Install page animates by animators only" \
    bash -c 'test -s "$1" && ! grep -nE "\b(NumberAnimation|PropertyAnimation|SmoothedAnimation|SpringAnimation)\b|Behavior on (width|height|x|y|implicitWidth|implicitHeight)" "$1" && grep -qF "XAnimator on x" "$1"' _ "$IV"
check "every Behavior on the Install page is an animator or a colour fade" \
    python3 - "$IV" <<'PY'
import re, sys
for m in re.finditer(r"Behavior on (\w+)\s*\{\s*(\w+)", open(sys.argv[1]).read()):
    if not (m.group(2).endswith("Animator") or (m.group(2) == "ColorAnimation" and m.group(1) == "color")):
        sys.exit(1)
PY
check "the Install page's rows are built as they come into view and reused" \
    bash -c 'grep -qF "reuseItems: true" "$1" && grep -qF "sourceComponent: row.modelData.kind" "$1" && ! grep -qE "Repeater \{\s*$" <(grep -A1 "id: list" "$1")' _ "$IV"
check "a key never waits on the repositories' search (searched once typing rests, newest words only)" \
    bash -c 'grep -qE "interval: 1[0-9]{2}" "$1" && grep -qF "finder.again = true" "$1" && grep -qF "\"simurvan\", \"apps\", \"search\", \"--json\"" "$1" && ! grep -qE "Process\s*\{|FileView|pacman" "$2"' _ "$INS" "$IV"
check "no blur, monospace or blur effect on the Install page; figures tabular" \
    bash -c '! grep -nE "MultiEffect|FastBlur|GaussianBlur|ShaderEffect|fontMono|JetBrains|Font\.AllUppercase" "$1" && grep -qF "\"tnum\": 1" "$1"' _ "$IV"

# ADR 0259: Default apps costs the menu nothing while closed and no frame
# while open: built only while open, no animation of its own (its rows
# answer as the kit's), the list read once when it opens by `simurvan
# defaults list --json` (no poll, no file read by the page), each call
# stopped after a few seconds.
DV=$ROOT/shell/launcher/defaults/DefaultsView.qml
DS=$ROOT/shell/services/Defaults.qml
check "Default apps is built only while open" \
    bash -c 'grep -qF "active: Ui.menuPage === \"defaults\" && win.onThisScreen" "$1"' _ "$LA"
check "Default apps has no animation of its own, and no timer on the page" \
    bash -c 'test -s "$1" && test -s "$2" && ! grep -nE "\b(NumberAnimation|PropertyAnimation|SmoothedAnimation|SpringAnimation|ColorAnimation|Behavior)\b" "$1" "$2" && ! grep -qF "Timer" "$1"' _ "$DV" "$ROOT/shell/components/AppRow.qml"
check "Default apps reads its list once when it opens, and never waits on it" \
    bash -c 'grep -qF "Defaults.load();" "$1" && ! grep -qE "Process|FileView|execDetached" "$1" && grep -qF "interval: 5000" "$2" && ! grep -qE "repeat: true|running: true" "$2"' _ "$DV" "$DS"

# ADR 0246: every panel is one family with the menu: the same surface, the
# same corners, the same type (the bar keeps its own until its turn).
PANEL=$ROOT/shell/panels/Panel.qml
FAMILY=$(find "$ROOT/shell/components" "$ROOT/shell/panels" "$ROOT/shell/launcher" -name '*.qml' ! -name 'BarCell.qml' ! -name 'BarTip.qml' ! -name 'Card.qml')
mapfile -t FAMILY_FILES <<<"$FAMILY"
check "the panels are the shell's surface: square, no frame, never unmapped" \
    bash -c 'grep -qF "Surface {" "$1" && ! grep -qF "Card {" "$1" && ! grep -qF "frame: true" "$1" && grep -qF "visible: true" "$1" && grep -qF "layer: open ? WlrLayer.Overlay : WlrLayer.Background" "$1" && grep -qF "keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None" "$1" && grep -qF "mask: open ? openMask : closedMask" "$1" && grep -qF "intersection: Intersection.Subtract" "$1"' _ "$PANEL"
check "the VM tests find an open panel on the overlay level, not just its layer" bash -c 'grep -qF "[[ \$1 == simurvan-panel || \$1 == simurvan-menu ]] && q=" "$1" && grep -qF ".levels[\"3\"]" "$1"' _ "$ROOT/tests/e2e/panels-guest.sh"
check "a panel clips at the card's edge, not its padding, so focus rings stay whole" python3 - "$PANEL" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
room = re.search(r"Item \{\s*id: room\s*anchors\.fill: parent\s*clip: true", s)
scope = re.search(r"FocusScope \{\s*id: scope\s*anchors\.fill: parent\s*anchors\.margins: 18\s*(\w+)", s)
sys.exit(0 if room and scope and room.start() < scope.start() and scope.group(1) != "clip" else 1)
PY
# ADR 0256: the bar's cells answer at almost no cost on every machine,
# software rendering included: their states are a few rectangles whose
# opacity and scale move by render-thread animators started from change
# handlers; nothing animates by script, colour or layout, nothing is a
# layer or a shader, and no binding reads a value that moves.
BAR_KIT=("$ROOT/shell/components/CellFace.qml" "$ROOT/shell/components/BarCell.qml" "$ROOT/shell/components/BarTip.qml" "$ROOT/shell/bar/Bar.qml" "$ROOT/shell/bar/Tray.qml")
check "the bar's cells answer through CellFace (cells, the launcher, the tray)" \
    bash -c 'grep -qF "CellFace {" "$1" && [[ $(grep -c "CellFace {" "$2") -ge 1 ]] && grep -qF "CellFace {" "$3"' _ "${BAR_KIT[1]}" "${BAR_KIT[3]}" "${BAR_KIT[4]}"
check "the bar animates by render-thread animators only: no script, colour or layout animation" \
    bash -c 'for f; do test -s "$f" || exit 1; done; ! grep -nE "\b(NumberAnimation|PropertyAnimation|ColorAnimation|SmoothedAnimation|SpringAnimation|AnchorAnimation|ParentAnimation)\b|Behavior on (width|height|x |implicitWidth|implicitHeight|color|anchors)" "$@"' _ "${BAR_KIT[@]}"
check "every Behavior in the bar is an animator" \
    python3 - "${BAR_KIT[@]}" <<'PY'
import re, sys
for f in sys.argv[1:]:
    for m in re.finditer(r"Behavior on (\w+)\s*\{\s*(\w+)", open(f).read()):
        if not m.group(2).endswith("Animator"):
            sys.exit(1)
PY
check "no layer, shader, effect or blur in the bar's cells" \
    bash -c 'for f; do test -s "$f" || exit 1; done; ! grep -nE "layer\.enabled|ShaderEffect|MultiEffect|FastBlur|GaussianBlur|OpacityMask|DropShadow" "$@"' _ "${BAR_KIT[@]}"
check "a cell's moving values are never read by a binding (opacity and scale are set in handlers)" \
    bash -c 'test -s "$1" && ! grep -nE "^\s*[a-zA-Z.]+:\s*[^/]*(wash|tickLine|threadLine|plate|tick|thread)\.(opacity|scale)" "$1"' _ "${BAR_KIT[0]}"
check "a cell answers at once: in by assignment, out by an OpacityAnimator in motionFast" \
    bash -c 'grep -qF "if (lifted || Theme.reducedMotion || !visible) wash.opacity = lifted ? 1 : 0;" "$1" && grep -qF "OpacityAnimator { id: fade; target: wash; to: 0; duration: Theme.motionFast" "$1"' _ "${BAR_KIT[0]}"
check "a cell never changes size by itself: no animated width, bar mode unfolds in one frame" \
    bash -c '! grep -qE "Behavior on implicitWidth" "$1" && grep -qF "implicitWidth: vertical ? Ui.barThickness : Math.ceil(row.implicitWidth + horizontalPadding * 2" "$1"' _ "${BAR_KIT[1]}"
check "a hover is one plain fill and an open cell its tint: no line on the cell (Saman, ADR 0367), none on the panel" \
    bash -c '! grep -qE "^\s*color: Theme.accent$|threadLine|border\." "$1" && ! grep -qE "spanFor|Ui\.spans" "$2" "$3"' _ "${BAR_KIT[0]}" "$PANEL" "$ROOT/shell/services/Ui.qml"
check "only the bar of the panel's screen marks its cell" \
    bash -c 'grep -qF "Ui.panelScreen === screenName" "$1" && grep -qF "Ui.panelScreen = win.modelData ? win.modelData.name : \"\";" "$2"' _ "${BAR_KIT[1]}" "$PANEL"
check "hover follows a hovering pointer only (no touch), on whole pixels" \
    bash -c 'grep -qF "acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad" "$1" && ! grep -qF "hoverEnabled: true" "$1" && grep -qF ": Math.ceil(row.implicitWidth" "$1" && grep -qF "implicitHeight: vertical ? Math.ceil(" "$1"' _ "${BAR_KIT[1]}"
check "the panels open with render-thread animators" bash -c 'grep -qF "OpacityAnimator {" "$1" && grep -qF "ScaleAnimator {" "$1" && ! grep -qE "NumberAnimation" "$1"' _ "$PANEL"
check "no monospace and no capitals in the menu, the panels or their parts" \
    bash -c '! grep -nE "fontMono|JetBrains|text\.toUpperCase\(\)|Font\.AllUppercase|letterSpacing: [0-9]" "$@"' _ "${FAMILY_FILES[@]}"
check "no monospace in the bar, its popups and the notifications either (ADR 0247)" bash -c '! grep -rnF "Theme.fontMono" "$1"' _ "$ROOT/shell/bar"
check "the tray's menu leaves room for its shadow and keeps its place by the bar" bash -c 'grep -qF "readonly property int room: 28" "$1" && grep -qF "anchor.margins.top: Ui.barGapY(8 - room)" "$1" && grep -qF "anchor.margins.left: Ui.barGapX(8 - room)" "$1" && grep -qF "implicitWidth: 240 + room * 2" "$1" && grep -qF "anchors.margins: root.room" "$1" && grep -qF "mask: Region { item: card }" "$1"' _ "$ROOT/shell/bar/TrayMenu.qml"
# ADR 0335 amends ADR 0247 for the notification cards: they wear the
# windows' border (the inactive window colour at its width; the accent
# under the pointer; danger when critical). The other popups keep no line.
check "the bar's popups wear no line around them, only danger's when it warns; the notification cards wear the windows' border, lit by the pointer with the soft glass, never the accent, see-through with Glass (ADR 0335, 0367, 0371)" bash -c 'grep -qF "border.width: win.alert ? 2 : 0" "$1" && grep -qF "border.color: critical ? Theme.danger : Theme.border" "$2" && grep -qF "color: Appearance.glassy(card.pointed ? Qt.tint(Theme.surface, Theme.glassHover) : Theme.surface)" "$2" && grep -qF "border.width: Theme.windowBorder" "$2" && grep -qF "Surface {" "$3"' _ "$ROOT/shell/bar/Osd.qml" "$ROOT/shell/bar/Toasts.qml" "$ROOT/shell/bar/TrayMenu.qml"
check "inner parts share the shell's corners, never the theme's control radius" bash -c '! grep -nF "Theme.radiusControl" "$@"' _ "${FAMILY_FILES[@]}"
check "one switch: a pill with a round knob that slides on the render thread" \
    bash -c 'grep -qF "radius: height / 2" "$1" && grep -qF "XAnimator {" "$1" && ! grep -qF "NumberAnimation" "$1"' _ "$ROOT/shell/components/Toggle.qml"
check "section names in sentence case" bash -c '! grep -qF "toUpperCase" "$1" && ! grep -qF "letterSpacing" "$1"' _ "$ROOT/shell/components/SectionTitle.qml"

printf '%s\n' 90 130 90 130 90 130 90 130 90 130 >"${TMPDIR:-/tmp}/opens-stats-$$"
check "ADR 0313 (Greptile): a panel's median is the menu's rule, the upper middle: five at 90 and five at 130 ms is 130" bash -c '[[ $1 == "10 130 130" ]]' _ "$(opens_stats "${TMPDIR:-/tmp}/opens-stats-$$")"
seq 1 20 >"${TMPDIR:-/tmp}/opens-stats-$$"
check "ADR 0313 (Greptile): a panel's tail is the menu's rule, the 19th of 20" bash -c '[[ $1 == "20 11 19" ]]' _ "$(opens_stats "${TMPDIR:-/tmp}/opens-stats-$$")"
rm -f "${TMPDIR:-/tmp}/opens-stats-$$"
check "ADR 0313 (Greptile): the menu and Wi-Fi use the same rule" bash -c 'grep -qF "p50 = opens[len(opens) // 2] if opens else -1" "$1" && grep -qF "p95 = opens[max(0, math.ceil(len(opens) * 0.95) - 1)] if opens else -1" "$1"' _ "$ROOT/tests/menu_perf_test.sh"
check "ADR 0313 (Greptile): every panel says its tail" grep -qF 'read -r n p50 p95 < <(opens_stats "$work/opens-page-$page")' "$ROOT/tests/menu_perf_test.sh"
check "ADR 0313: the live check reads the panels from the shell's own list (Ui.pages, one line)" bash -c '[[ $(sed -n "s/.*readonly property var pages: \\[\\(.*\\)\\]\$/\\1/p" "$1" | tr "," "\\n" | tr -d "\" " | grep -c .) -ge 16 ]]' _ "$ROOT/shell/services/Ui.qml"
check "ADR 0313: the record is written and indexed" bash -c '[[ -f "$1/docs/adr/0313-every-panel-opens-within-the-budget.md" ]] && grep -qF "0313-every-panel-opens-within-the-budget.md" "$1/docs/adr/README.md"' _ "$ROOT"
check "ADR 0312: CI counts the programs 50 opens start, in shell_live_test.sh, which fails a pull request too" grep -qF 'env MENU_PERF_EXEC=1 MENU_PERF_TIMED=0 bash "$ROOT/tests/menu_perf_test.sh" "$BIN"' "$ROOT/tests/shell_live_test.sh"
# shell_live_test.sh counts, it does not time: it runs beside other files,
# and its menu_perf run timed the search against the baseline too, which a
# busy runner failed (CI test (arch-5), 2026-12-31). Times are gated only
# here, alone (# simurvan:exclusive), and warned in shell_live_speed_test.sh.
# The check runs this file again, its static parts alone: never the live
# shell or the traced runs a caller asked of this run (Greptile on #467:
# inherited MENU_PERF_LIVE/EXEC ran them twice), and only from the static
# run itself.
static_run() { MENU_PERF_INNER=1 MENU_PERF_TIMED=0 MENU_PERF_LIVE=0 MENU_PERF_EXEC=0 bash "$ROOT/tests/menu_perf_test.sh" 2>&1; }
if [[ -z ${MENU_PERF_INNER:-} && ${MENU_PERF_LIVE:-0} != 1 && ${MENU_PERF_EXEC:-0} != 1 ]]; then
    check "MENU_PERF_TIMED=0 times nothing: no search p95, no baseline" bash -c '
! grep -qE "search p95|search: \{" <<<"$1" && grep -q "the timed search is left out" <<<"$1"' _ "$(static_run)"
    stub=$(mktemp -d)
    printf '#!/bin/sh\ntouch "%s/ran"\nexit 1\n' "$stub" >"$stub/simurvan" && chmod +x "$stub/simurvan"
    inner=$(MENU_PERF_LIVE=1 MENU_PERF_EXEC=1 SIMURVAN_BIN=$stub/simurvan static_run)
    check "... and starts no shell, even when its caller asked this run for the live ones" bash -c '
[[ ! -e $1/ran ]] && ! grep -qE "^missing: |theme render failed|sway did not start" <<<"$2"' _ "$stub" "$inner"
    rm -rf -- "$stub"
fi
check "ADR 0312: the record is written and indexed" bash -c '[[ -f "$1/docs/adr/0312-the-menu-starts-no-program-on-open.md" ]] && grep -qF "0312-the-menu-starts-no-program-on-open.md" "$1/docs/adr/README.md"' _ "$ROOT"
# The speed step (ADR 0265; the bar's start beside it since ADR 0333):
# node is installed (tests/ci/arch-packages.txt) where the timed search runs:
# shell_live_speed_test.sh, an Arch file.
check "CI's live run has node for the timed search" bash -c '
grep -qw nodejs "$1/tests/ci/arch-packages.txt" &&
[[ $(bash "$1/tests/run" --lanes-of tests/shell_live_speed_test.sh) == *arch* ]] &&
grep -qF "MENU_PERF_LIVE=1 bash \"\$ROOT/tests/menu_perf_test.sh\" \"\$BIN\"" "$1/tests/shell_live_speed_test.sh"' _ "$ROOT"

# ---- 2. The search, timed
if [[ ${MENU_PERF_TIMED:-1} == 0 ]]; then
    echo "info: the timed search is left out (MENU_PERF_TIMED=0): counts and orders only"
elif command -v node >/dev/null; then
    out=$(node - "$ROOT/shell/services/MenuText.js" "$BASE" "${MENU_PERF_RECORD:-0}" <<'JS'
const fs = require("fs");
const [file, basePath, record] = process.argv.slice(2);
const src = fs.readFileSync(file, "utf8").replace(/^\.pragma library\s*$/m, "");
const M = new Function(src + "; return { indexed, rank, fold };")();
// A machine's own speed: a fixed loop, timed, so the budget scales with it.
function calib() {
    const t0 = process.hrtime.bigint();
    let x = 0;
    for (let i = 0; i < 3e6; i++) x = (x + i * 7) % 1000003;
    return [Number(process.hrtime.bigint() - t0) / 1e6, x];
}
const words = ["files", "terminal", "browser", "editor", "music", "photos", "settings", "wifi", "bluetooth", "sound", "display", "keyboard", "update", "power", "lock", "theme", "night light", "screenshot", "record", "calculator", "persian", "فارسی", "کیبورد", "تنظیمات"];
const items = [];
for (let i = 0; i < 500; i++)
    items.push({ id: "app:" + i, title: words[i % words.length] + " " + (i % 37 ? "tool " + i : "suite"), words: words[(i * 7) % words.length] + " " + words[(i * 11) % words.length] + " app program " + i, kind: "App" });
const index = M.indexed(items);
const used = {};
for (let i = 0; i < 40; i++) used["app:" + (i * 13)] = [i + 1, 1e9 - i * 3600];
const typed = ["t", "te", "ter", "term", "f", "fi", "fil", "file", "w", "wi", "wif", "wifi", "ک", "کی", "کیب", "sc", "scr", "zz", "night l", "ph"];
const times = [];
for (let round = 0; round < 30; round++)
    for (const q of typed) {
        const t0 = process.hrtime.bigint();
        M.rank(index, q, used, 1e9, 40);
        times.push(Number(process.hrtime.bigint() - t0) / 1e6);
    }
times.sort((a, b) => a - b);
const p50 = times[Math.floor(times.length * 0.5)], p95 = times[Math.floor(times.length * 0.95)];
const cal = Math.min(calib()[0], calib()[0], calib()[0]);
let base = {};
try { base = JSON.parse(fs.readFileSync(basePath, "utf8")); } catch (e) {}
const right = M.rank(index, "term", used, 1e9, 1)[0];
const fa = M.rank(M.indexed([{ id: "a", title: "كيبورد", words: "" }]), "کیب", {}, 1e9, 5).length;
if (record === "1") {
    base.search_p95_ms = +p95.toFixed(4);
    base.search_calibration_ms = +cal.toFixed(3);
    base.search_budget_ms = 4;
    fs.writeFileSync(basePath, JSON.stringify(base, null, 2) + "\n");
}
const scaled = base.search_p95_ms && base.search_calibration_ms ? base.search_p95_ms * (cal / base.search_calibration_ms) : null;
console.log(JSON.stringify({ p50, p95, cal, scaled, budget: base.search_budget_ms || 4, right: right ? right.title : "", fa }));
JS
)
    echo "search: $out"
    if ! parsed=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["p95"], d["budget"], d["scaled"] if d["scaled"] is not None else "none", d["right"].split()[0] if d["right"] else "-", d["fa"])' "$out" 2>/dev/null); then
        ok "the search ran (MenuText.indexed, MenuText.rank)" 1
    else
        read -r p95 budget scaled right fa <<<"$parsed"
        check "one key's search on 500 entries: p95 ${p95} ms within the ${budget} ms budget" python3 -c "import sys; sys.exit(0 if $p95 <= $budget else 1)"
        if [[ $scaled == none ]]; then
            ok "a stored search baseline (tests/fixtures/menu_perf_baseline.json)" 1
        else
            # Within 15% of the baseline, at this machine's speed; under 0.5 ms
            # the timer's own noise is larger than that, so it always passes.
            check "search p95 ${p95} ms within 15% of the baseline (${scaled} ms here)" python3 -c "import sys; sys.exit(0 if $p95 <= max($scaled * 1.15, 0.5) else 1)"
        fi
        check "the top hit for a common word is right (term: terminal)" test "$right" = terminal
        check "Arabic and Persian letters find each other (كيبورد by کیب)" test "$fa" = 1
    fi
else
    ok "node to time the search" 1
fi

# The live p95 is the nearest rank (the 19th of 20 opens), never the
# slowest: the slowest is the one open the shared runner kept waiting.
check "ADR 0266: the live opens are held to one fixed budget, not a stored run plus a margin" python3 -c 'import sys; t = open(sys.argv[1]).read(); live = t[t.rindex("# ---- 3."):]; sys.exit(0 if "-le \"$budget\"" in live and "1.15 +" not in live and "\"open_budget_p50_ms\": 100" in open(sys.argv[2]).read() else 1)' "$0" "$BASE"
check "the live p95 of 20 opens is the 19th, not the slowest" bash -c 'grep "^p95 = opens\\[" "$1" | grep -qF "math.ceil("' _ "$0"

# ---- 3. The menu itself, in a headless compositor
if [[ ${MENU_PERF_LIVE:-0} == 1 || ${MENU_PERF_EXEC:-0} == 1 ]]; then
    BIN=${SIMURVAN_BIN:-${1:?MENU_PERF_LIVE and MENU_PERF_EXEC need the simurvan binary (SIMURVAN_BIN)}}
    for t in sway grim qs; do command -v "$t" >/dev/null || { echo "missing: $t"; exit 1; }; done
    work=$(mktemp -d)
    export XDG_RUNTIME_DIR=$work/run HOME=$work/home XDG_STATE_HOME=$work/state
    install -d -m700 "$XDG_RUNTIME_DIR"
    mkdir -p "$HOME/.config/simurvan" "$XDG_STATE_HOME"
    "$BIN" theme render quickshell --theme sunset --output "$HOME/.config/simurvan/theme.json" || { echo "theme render failed"; exit 1; }
    printf 'output HEADLESS-1 resolution 1920x1080\n' >"$work/sway.conf"
    install -m755 "$(command -v sway)" "$work/sway"
    WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 \
        "$work/sway" --unsupported-gpu -c "$work/sway.conf" >"$work/sway.log" 2>&1 &
    sway=$!
    qs=
    trap 'kill "$qs" "$sway" 2>/dev/null; rm -rf -- "$work"' EXIT
    for _ in $(seq 1 50); do
        sock=$(find "$XDG_RUNTIME_DIR" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print -quit)
        [[ -n $sock ]] && break
        sleep 0.2
    done
    [[ -n ${sock:-} ]] || { cat "$work/sway.log"; echo "sway did not start"; exit 1; }
    export WAYLAND_DISPLAY=${sock##*/}
    ipc() { qs -p "${MENU_PERF_SHELL:-$ROOT/shell}" ipc call shell "$@" >/dev/null 2>&1; }
fi

if [[ ${MENU_PERF_LIVE:-0} == 1 ]]; then
    SIMURVAN_PERF=1 QT_QPA_PLATFORM=wayland qs -p "${MENU_PERF_SHELL:-$ROOT/shell}" --no-duplicate >"$work/qs.log" 2>&1 &
    qs=$!
    sleep "${MENU_PERF_SETTLE:-8}"
    kill -0 "$qs" 2>/dev/null || { cat "$work/qs.log"; echo "the shell exited"; exit 1; }
    pid=$qs
    rss() { awk '/^VmRSS:/ { print $2 }' "/proc/$1/status"; }
    # measure TAG PROBE COUNT IPC-ARGS...: one open and close to warm the
    # caches, then COUNT measured; each call's own time, then, once all are
    # done, the frame times the shell logged as PROBE (its log is written in
    # blocks, so it is read at the end; each line carries the time the
    # frame was on the screen). The opens go to $work/opens-TAG.
    measure() {
        local name=$1 probe=$2 count=$3
        shift 3
        ipc "$@"; sleep 0.6; ipc "$@"; sleep 0.4
        sleep 1
        # Only the frames this run logs count: the lines already there are
        # skipped, and a frame older than its call is no sample at all.
        local seen
        seen=$(grep -c "simurvan-$probe: drawn" "$work/qs.log")
        : >"$work/calls-$name"
        for _ in $(seq 1 "$count"); do
            date +%s%3N >>"$work/calls-$name"
            ipc "$@"
            sleep 0.5
            ipc "$@"
            sleep 0.3
        done
        sleep 1
        grep -o "simurvan-$probe: drawn [0-9]*" "$work/qs.log" | awk '{ print $3 }' | tail -n "+$((seen + 1))" | head -n "$count" >"$work/drawn-$name"
        paste -d' ' "$work/calls-$name" "$work/drawn-$name" | awk 'NF == 2 && $2 >= $1 { print $2 - $1 }' >"$work/opens-$name"
    }
    measure menu menu 20 launcher
    before=$(rss "$pid")
    measure menu menu 20 launcher
    mid=$(rss "$pid")
    ipc toggle wifi; sleep 0.6; ipc toggle wifi; sleep 0.4
    mid2=$(rss "$pid")
    measure panel panel 20 toggle wifi
    after=$(rss "$pid")
    # ADR 0313: every other panel, 10 opens each, held to the same budget
    # (one budget for the menu and every panel, ADR 0266). The pages are
    # the shell's own list (Ui.pages), so a new panel is measured the day
    # it is added.
    pages=$(sed -n 's/.*readonly property var pages: \[\(.*\)\]$/\1/p' "${MENU_PERF_SHELL:-$ROOT/shell}/services/Ui.qml" | tr ',' '\n' | tr -d '" ')
    for page in $pages; do
        [[ $page == wifi ]] && continue
        measure "page-$page" panel 10 toggle "$page"
    done
    # ADR 0404: the Themes room, 10 opens, by the same rule and budget.
    measure themes themes 10 themes
    # ADR 0407: the wallpaper changer (ADR 0405), the same row for
    # pictures, by the same rule and budget.
    measure wallpapers wallpapers 10 wallpapers
    grim -o HEADLESS-1 "$work/last.png" 2>/dev/null || true
    for name in menu panel; do
        live=$(python3 - "$work/opens-$name" "$before" "$after" "$BASE" "${MENU_PERF_RECORD:-0}" "$name" <<'PY'
import json, math, sys
opens = sorted(int(x) for x in open(sys.argv[1]).read().split() if x.lstrip("-").isdigit())
before, after = int(sys.argv[2]), int(sys.argv[3])
base_path, record, name = sys.argv[4], sys.argv[5], sys.argv[6]
key = "open" if name == "menu" else "open_" + name
try:
    base = json.load(open(base_path))
except Exception:
    base = {}
p50 = opens[len(opens) // 2] if opens else -1
# The nearest rank: the 19th of 20, not the slowest. int(n * 0.95) was the
# 20th, the one open in twenty that waited on the shared runner.
p95 = opens[max(0, math.ceil(len(opens) * 0.95) - 1)] if opens else -1
grow = (after - before) / 1024
if record == "1" and opens:
    base[key + "_p50_ms_software"] = p50
    base[key + "_p95_ms_software"] = p95
    json.dump(base, open(base_path, "w"), indent=2)
    open(base_path, "a").write("\n")
print(json.dumps({"n": len(opens), "p50": p50, "p95": p95, "grow_mib": round(grow, 2), "base50": base.get(key + "_p50_ms_software"), "base95": base.get(key + "_p95_ms_software"), "budget": base.get("open_budget_p50_ms", 100)}))
PY
)
        echo "$name: $live"
        read -r n p50 p95 b50 b95 budget < <(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["n"], d["p50"], d["p95"], d["base50"], d["base95"], d["budget"])' "$live")
        check "the $name drew on all 20 opens ($n)" test "$n" = 20
        # ADR 0266: one fixed budget for the median, the same for the
        # menu and every panel, never a stored run plus a margin. The
        # same runner measured the Wi-Fi panel from 34 to 49 ms with no
        # change to it, and its speed did not follow a timed CPU loop
        # (12.1 ms: 45; 11.4 ms: 49), so a margin over one run fails on
        # noise. 100 ms is twice what the runner measures and half what
        # the regression this guards cost (hiding the window: some
        # 200 ms on every open). The tail is said, not gated: one open
        # in twenty waits on the shared runner (44 to 135 ms in a day).
        check "$name: open to first frame p50 ${p50} ms within the budget ${budget} ms" test "$p50" -le "$budget"
        echo "info: $name p95 ${p95} ms (not gated; stored run ${b50}/${b95} ms)"
    done
    # ADR 0313: every other panel's median, against the same budget, by
    # the same rule as the menu and Wi-Fi (opens_stats), its tail said.
    budget=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("open_budget_p50_ms", 100))' "$BASE" 2>/dev/null || echo 100)
    npages=0
    for page in $pages; do
        [[ $page == wifi ]] && continue
        npages=$((npages + 1))
        read -r n p50 p95 < <(opens_stats "$work/opens-page-$page")
        echo "info: panel $page: p50 ${p50} ms, p95 ${p95} ms (not gated) over $n opens"
        check "the $page panel drew on all 10 opens ($n)" test "$n" = 10
        check "$page panel: open to first frame p50 ${p50} ms within the budget ${budget} ms" test "$p50" -le "$budget"
    done
    check "every panel the shell has is measured ($npages besides Wi-Fi)" test "$npages" -ge 15
    read -r n p50 p95 < <(opens_stats "$work/opens-themes")
    echo "info: the Themes room: p50 ${p50} ms, p95 ${p95} ms (not gated) over $n opens"
    check "the Themes room drew on all 10 opens ($n)" test "$n" = 10
    check "the Themes room: open to first frame p50 ${p50} ms within the budget ${budget} ms (ADR 0404)" test "$p50" -le "$budget"
    read -r n p50 p95 < <(opens_stats "$work/opens-wallpapers")
    echo "info: the wallpaper changer: p50 ${p50} ms, p95 ${p95} ms (not gated) over $n opens"
    check "the wallpaper changer drew on all 10 opens ($n)" test "$n" = 10
    check "the wallpaper changer: open to first frame p50 ${p50} ms within the budget ${budget} ms (ADR 0407)" test "$p50" -le "$budget"
    # ADR 0407: each room's "NAME N P50 P95" (opens_stats), for
    # shell_live_speed_test.sh to say on a pass too.
    if [[ -n ${MENU_PERF_ROOMS:-} ]]; then
        for room in menu themes wallpapers; do
            printf '%s %s\n' "$room" "$(opens_stats "$work/opens-$room")"
        done >"$MENU_PERF_ROOMS"
    fi
    # The menu is built once: 20 opens add next to nothing. A panel builds
    # its page on every open and lets it go on close (ADR 0246); what the
    # engine keeps of a page it let go is bounded here, far under what
    # hiding the window cost (~25 MB an open).
    grow_menu=$(( (mid - before) / 1024 ))
    grow_panel=$(( (after - mid2) / 1024 ))
    check "memory growth over 20 menu opens ${grow_menu} MiB, at most 12" test "$grow_menu" -le 12
    check "memory growth over 20 Wi-Fi panel opens ${grow_panel} MiB, at most 120" test "$grow_panel" -le 120
    # ADR 0359: an error is a fact, not a time. MENU_PERF_QML_ERRORS names a
    # file that gets what was seen (empty when nothing was), so CI holds it
    # in a step of its own that fails a pull request too; this timing step
    # may not (a missing Wi-Fi widget rode in here to main, unseen).
    qml_errors=$(grep -Ei 'is not a type|not installed|ReferenceError|TypeError|SyntaxError|Cannot assign|Unable to assign' "$work/qs.log" | grep -E "launcher/|panels/|components/")
    [[ -n ${MENU_PERF_QML_ERRORS:-} ]] && printf '%s' "$qml_errors" >"$MENU_PERF_QML_ERRORS"
    if [[ -n $qml_errors ]]; then
        printf '%s\n' "$qml_errors"
        ok "the menu and the panels run without QML errors" 1
    else
        ok "the menu and the panels run without QML errors" 0
    fi
    kill "$qs" 2>/dev/null
    wait "$qs" 2>/dev/null
fi

# 4. No process on open (ADR 0312): the same shell twice under strace,
# every program it starts written down with the time since the shell
# started. Run "opens" opens and closes the menu 50 times; run "control"
# does nothing in the same span. The shell's own timers (a status read,
# an agent retried with a growing wait, the update check two minutes
# after start) keep the same clock in both, so whatever the opens start
# is what run "opens" has over run "control". Its own CI step, which
# fails on a pull request too: a count is not noise.
if [[ ${MENU_PERF_EXEC:-0} == 1 ]]; then
    if ! command -v strace >/dev/null; then
        ok "strace is there to see what the shell starts" 1
    else
        # traced NAME: the shell under strace into $work/exec-NAME.log;
        # sets $qs (strace) and $shell (the shell it runs).
        traced() {
            SIMURVAN_PERF=1 QT_QPA_PLATFORM=wayland strace -f -qq -ttt -e trace=execve -e signal=none -o "$work/exec-$1.log" \
                qs -p "${MENU_PERF_SHELL:-$ROOT/shell}" --no-duplicate >"$work/qs-$1.log" 2>&1 &
            qs=$!
            shell=
            for _ in $(seq 1 50); do
                shell=$(pgrep -P "$qs" | head -1)
                [[ -n $shell ]] && break
                sleep 0.1
            done
            sleep "${MENU_PERF_SETTLE:-8}"
            ipc launcher; sleep 0.6; ipc launcher; sleep 0.4
            # When the warm open is over: what it starts is in neither count.
            warm=$(date +%s.%N)
            # A gap, wider than the two runs' drift, so the control's window
            # (widened by it) still begins after its own warm open.
            sleep 3
        }
        stop() { kill "$shell" 2>/dev/null; wait "$qs" 2>/dev/null; }
        traced opens
        warm_opens=$warm
        t1=$(date +%s.%N)
        drawn0=$(grep -c "simurvan-menu: drawn" "$work/qs-opens.log")
        calls=0
        for _ in $(seq 1 50); do
            ipc launcher && calls=$((calls + 1))
            sleep 0.5
            ipc launcher && calls=$((calls + 1))
            sleep 0.3
        done
        t2=$(date +%s.%N)
        sleep 3
        # The opens must have happened (Greptile on #369): every call
        # answered, the shell still running, and 50 menus drawn, so an
        # empty count is a measurement and never a shell that was not there.
        drawn=$(($(grep -c "simurvan-menu: drawn" "$work/qs-opens.log") - drawn0))
        check "the shell ran through the 50 opens under strace" kill -0 "${shell:-0}"
        check "all 100 calls to open and close answered ($calls)" test "$calls" = 100
        check "the menu drew on all 50 opens under strace ($drawn)" test "$drawn" -ge 50
        stop
        # The control run, as long as the opens run lasted after its start.
        start=$(awk 'NR == 1 { print $2; exit }' "$work/exec-opens.log")
        span=$(python3 -c 'import sys; print(round(float(sys.argv[2]) - float(sys.argv[1]) + 3, 1))' "${start:-0}" "$t2")
        traced control
        sleep "$(python3 -c 'import sys; print(max(0, float(sys.argv[1]) - 12))' "$span")"
        stop
        verdict=$(python3 - "$work/exec-opens.log" "$work/exec-control.log" "$t1" "$t2" "$warm_opens" "$warm" <<'PY'
import collections, re, sys
opens_log, control_log = sys.argv[1], sys.argv[2]
t1, t2, warm_opens, warm_control = map(float, sys.argv[3:7])
# One line per execve: "PID SECONDS execve("/path", ["argv0", "arg1", ...], ...".
# A program is its file and first two arguments ("simurvan dnd status").
line = re.compile(r'^\d+\s+(\d+\.\d+)\s+execve\("([^"]*)", \[(.*?)\]')
def programs(log):
    """(seconds since the shell started, program) for every program it ran."""
    out, start = [], None
    for l in open(log, errors="replace"):
        m = line.match(l)
        if not m:
            continue
        t, path = float(m.group(1)), m.group(2)
        if start is None:
            start = t  # the shell itself: the trace works
            continue
        args = re.findall(r'"((?:[^"\\]|\\.)*)"', m.group(3))[1:3]
        out.append((t - start, " ".join([path.rsplit("/", 1)[-1]] + args)))
    return start, out
start, ran = programs(opens_log)
cstart, cran = programs(control_log)
if start is None or cstart is None:
    print("bad 0 the trace saw not even the shell start")
    sys.exit()
a, b = t1 - start, t2 - start
during = collections.Counter(w for t, w in ran if a <= t < b)
# The control run's span is 2 s wider each side: two runs of one shell
# keep their timers within that of each other. It never reaches back into
# its own warm open (Greptile on #369): a program started by opening the
# menu, warm, must not stand for one a later open starts.
low = max(a - 2, warm_control - cstart)
if low > a:
    print(f"bad 0 the control run warmed up {low - a:.1f} s after the opens run began measuring")
    sys.exit()
control = collections.Counter(w for t, w in cran if low <= t < b + 2)
bad = [f"{w} x{n} (control x{control[w]})" for w, n in sorted(during.items()) if n > control[w]]
print(("ok " if not bad else "bad ") + f"{sum(during.values())} (control {sum(control.values())}) " + "; ".join(bad))
PY
)
        echo "info: programs started in 50 opens: ${verdict#* }"
        [[ $verdict == ok* ]]
        ok "the menu starts no program on open: 50 opens run nothing the same shell left alone does not" $?
    fi
fi

echo "menu perf: $PASS passed, $FAIL failed"
((FAIL == 0))
