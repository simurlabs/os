#!/usr/bin/env bash
# simurvan:lane arch
# The Themes room's row of cards by the keys (ADR 0404), driven by real key
# presses and clicks in the real PickerStage and CardRow
# (shell/components), the parts the Themes room and the wallpaper room
# share:
#  - Left and Right (H and L while nothing is typed) turn the endless row
#    and try the chosen card on; Home and End; Enter keeps; a click
#    chooses and tries, a double click keeps;
#  - there is no search field: letters keep the cards whose names hold
#    them, at once, the best chosen and tried, and show above the row only
#    while something is typed; Backspace edits; Esc clears the letters
#    first, then a second Esc leaves;
#  - a list read again (a theme folder added or removed) keeps the card
#    chosen, by its key;
#  - the chosen card is about half the screen and ringed, the others
#    smaller, dimmer and in order by distance; only the chosen one says
#    its name; each card has its palette strip, and its picture decoded
#    at the card's size;
#  - a closed room (the stage hidden) keeps only what its next first
#    frame draws, resting on the one in use; opened again, every card on
#    the screen has its picture on that first frame (ADR 0410, 0412);
#  - the pointer moved over a card chooses it and tries it on, as a key
#    does, one chosen card for both; a still pointer never chooses: not
#    when the keys turn the row or letters drop cards under it, not when
#    the room opens under it; where the room says so (the wallpaper
#    changer), a click keeps a card, once (ADR 0419);
#  - pointer moves of less than a pixel add up, and the pointer moved
#    while cards slide chooses the card under it once they are in place,
#    never a card by where it stood before the slide (ADR 0419).
#
#   tests/theme_switcher_keys_test.sh
#
# THEME_SWITCHER_SHOTS=DIR also saves what the row looks like there (for
# a person to look at; never a check).
#
# Needs Qt 6's qmltestrunner with the QtTest and QtQuick QML modules.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "theme_switcher_keys_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/theme-switcher.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
shots=${THEME_SWITCHER_SHOTS:-}

mkdir -p "$work/imports/qs/services" "$work/imports/qs/components" "$work/pictures"
cp -R "$ROOT/shell/components/." "$work/imports/qs/components/"
cp "$ROOT/shell/services/CardsLogic.js" "$ROOT/shell/services/MenuText.js" "$work/imports/qs/services/"
{
    echo "module qs.components"
    for f in "$work"/imports/qs/components/*.qml; do
        b=$(basename "$f" .qml)
        echo "$b 1.0 $b.qml"
    done
} >"$work/imports/qs/components/qmldir"
cat >"$work/imports/qs/services/qmldir" <<'EOF'
module qs.services
singleton Theme 1.0 Theme.qml
singleton Appearance 1.0 Appearance.qml
singleton Ui 1.0 Ui.qml
EOF
cat >"$work/imports/qs/services/Theme.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property color accent: "#7aa2f7"
    property color base: "#1a1b26"
    property color surface: "#1f2335"
    property color raised: "#292e42"
    property color border: "#3b4261"
    property color text: "#c0caf5"
    property color subtext: "#a9b1d6"
    property color muted: "#8a94c2"
    property bool dark: true
    property bool reducedMotion: true
    property int motionFast: 0
    property int motionSlow: 0
    property int curve: Easing.OutQuint
    property string font: "Inter"
}
EOF
cat >"$work/imports/qs/services/Appearance.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property real textScale: 1 }
EOF
cat >"$work/imports/qs/services/Ui.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property bool keysShown: false; function key(event, letters) { keysShown = true; } }
EOF

# A picture for each theme, in its own colour, so a card's picture is seen
# decoded (and at what size).
python3 - "$work/pictures" <<'PY'
import struct, sys, zlib
def png(path, rgb, w=64, h=36):
    raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
for i, rgb in enumerate([(40, 60, 120), (120, 60, 90), (60, 110, 80), (140, 110, 60), (90, 90, 140), (170, 150, 120)]):
    png(f"{sys.argv[1]}/{i}.png", rgb)
    # The same pictures under other names: a card whose picture is new
    # has no copy of it yet, whatever the tests before did.
    png(f"{sys.argv[1]}/new-{i}.png", rgb)
    png(f"{sys.argv[1]}/fade-{i}.png", rgb)
PY

cat >"$work/tst_theme_switcher.qml" <<EOF
import QtQuick
import QtTest
import qs.components
import qs.services

Item {
    id: host
    width: 1920
    height: 1080
    readonly property string pics: "$work/pictures"
    readonly property string shots: "$shots"
    function theme(name, title, i) {
        return { name: name, display_name: title, wallpaper: host.pics + "/" + i + ".png", preview: null,
            colors: { base: "#101010", surface: "#202020", accent: "#7aa2f7", turquoise: "#7dcfff", success: "#9ece6a", warning: "#e0af68", danger: "#ff869b" } };
    }
    property var themes: [theme("tokyo-night", "Tokyo Night", 0), theme("rose-pine", "Ros\u00e9 Pine", 1), theme("nord", "Nord", 2),
        theme("gruvbox", "Gruvbox", 3), theme("everforest", "Everforest", 4), theme("catppuccin-latte", "Catppuccin Latte", 5)]
    // The one in use: where a closed room rests (ADR 0412).
    property string inUse: "tokyo-night"
    property var tried: []
    property var kept: []
    property int lefts: 0

    Rectangle { anchors.fill: parent; color: "#1a1b26" }
    PickerStage {
        id: stage
        anchors.fill: parent
        items: host.themes
        restKey: host.inUse
        keyOf: t => t.name
        words: t => [t.display_name, t.name]
        nameOf: t => t.display_name
        pictureOf: t => t.preview || t.wallpaper || ""
        paletteOf: t => { const c = t.colors || {}; return [c.base, c.surface, c.accent, c.turquoise, c.success, c.warning, c.danger].filter(x => !!x); }
        onTried: i => host.tried = host.tried.concat([host.themes[i].name])
        onKept: i => host.kept = host.kept.concat([host.themes[i].name])
        onPutBack: host.lefts++
    }

    TestCase {
        name: "ThemeSwitcher"
        when: windowShown

        function chosen() { return stage.chosen ? stage.chosen.name : ""; }
        function typedLabel() { return findChild(stage, "typed"); }
        // The card of the theme named, and the row it sits in.
        function rowItem() { return findChild(stage, "cardRow"); }
        function cardOf(name) {
            for (const c of rowItem().children)
                if (c.modelData && c.modelData.name === name)
                    return c;
            return null;
        }
        function open(key) {
            host.tried = [];
            host.kept = [];
            host.lefts = 0;
            stage.begin(key);
            tryVerify(() => stage.activeFocus, 2000, "the stage takes the keys");
        }
        function shot(name) {
            if (host.shots === "")
                return;
            waitForRendering(stage);
            grabImage(host).save(host.shots + "/" + name + ".png");
        }

        function test_1_arrows_turn_the_row_and_try_each_theme_on() {
            open("tokyo-night");
            compare(chosen(), "tokyo-night", "it opens on the theme in use");
            compare(host.tried, [], "and tries nothing until the person moves");
            keyClick(Qt.Key_Right);
            compare(chosen(), "rose-pine", "Right: the next theme");
            keyClick(Qt.Key_L);
            compare(chosen(), "nord", "L: the next one too");
            keyClick(Qt.Key_Left);
            keyClick(Qt.Key_H);
            keyClick(Qt.Key_Left);
            compare(chosen(), "catppuccin-latte", "Left from the first: round to the last (an endless row)");
            keyClick(Qt.Key_Right);
            compare(chosen(), "tokyo-night", "Right from the last: round to the first");
            keyClick(Qt.Key_End);
            compare(chosen(), "catppuccin-latte", "End");
            keyClick(Qt.Key_Home);
            compare(chosen(), "tokyo-night", "Home");
            compare(host.tried, ["rose-pine", "nord", "rose-pine", "tokyo-night", "catppuccin-latte", "tokyo-night", "catppuccin-latte", "tokyo-night"], "each theme moved to is tried on");
            keyClick(Qt.Key_Right);
            keyClick(Qt.Key_Return);
            compare(host.kept, ["rose-pine"], "Enter keeps the one chosen");
        }

        function test_2_letters_find_a_theme_and_esc_clears_them_first() {
            open("tokyo-night");
            verify(!typedLabel().visible, "nothing typed: nothing above the row");
            keyClick(Qt.Key_R);
            keyClick(Qt.Key_O);
            compare(stage.typed, "ro");
            verify(typedLabel().visible && typedLabel().text === "ro", "the letters show above the row while typed");
            compare(chosen(), "rose-pine", "the best match is chosen");
            compare(host.tried, ["rose-pine"], "and tried on at once");
            compare(stage.order.length, 1, "only the themes whose names hold the letters are kept");
            shot("typed");
            keyClick(Qt.Key_S);
            keyClick(Qt.Key_E);
            compare(chosen(), "rose-pine", "rose finds Ros\u00e9 Pine (folded as the menu folds)");
            keyClick(Qt.Key_Backspace);
            keyClick(Qt.Key_Backspace);
            keyClick(Qt.Key_Backspace);
            compare(stage.typed, "r", "Backspace takes the last letter");
            verify(stage.order.length > 1, "fewer letters keep more themes");
            keyClick(Qt.Key_Escape);
            compare(stage.typed, "", "Esc clears the letters first");
            compare(host.lefts, 0, "and does not leave");
            verify(!typedLabel().visible, "nothing typed: nothing above the row again");
            compare(stage.order.length, 6, "every theme is back");
            compare(chosen(), "rose-pine", "the theme chosen stays chosen");
            keyClick(Qt.Key_Escape);
            compare(host.lefts, 1, "a second Esc leaves (the room puts the theme in use back)");
        }

        function test_3_h_and_l_are_letters_once_something_is_typed() {
            open("tokyo-night");
            keyClick(Qt.Key_N);
            keyClick(Qt.Key_O);
            compare(chosen(), "nord");
            keyClick(Qt.Key_R);
            keyClick(Qt.Key_D);
            compare(stage.typed, "nord");
            open("tokyo-night");
            keyClick(Qt.Key_T);
            keyClick(Qt.Key_L);
            compare(stage.typed, "tl", "L after a letter is a letter");
            keyClick(Qt.Key_Escape);
            keyClick(Qt.Key_T);
            keyClick(Qt.Key_K);
            keyClick(Qt.Key_N);
            compare(chosen(), "tokyo-night", "letters in order find a theme when none holds them together (tkn: Tokyo Night)");
            keyClick(Qt.Key_Escape);
            keyClick(Qt.Key_Z);
            keyClick(Qt.Key_Z);
            compare(stage.order.length, 0, "letters no theme has keep none");
            const was = host.kept.length;
            keyClick(Qt.Key_Return);
            compare(host.kept.length, was, "Enter with nothing found keeps nothing");
            keyClick(Qt.Key_Escape);
            compare(stage.order.length, 6);
        }

        function test_4_a_click_chooses_a_double_click_keeps() {
            open("tokyo-night");
            const next = cardOf("rose-pine");
            verify(next !== null && next.visible, "the next theme's card is on the screen");
            mouseClick(next);
            compare(chosen(), "rose-pine", "a click chooses");
            compare(host.tried, ["rose-pine"], "and tries it on");
            mouseDoubleClickSequence(cardOf("nord"));
            compare(chosen(), "nord");
            compare(host.kept, ["nord"], "a double click keeps");
        }

        function test_5_the_row_as_drawn() {
            open("tokyo-night");
            keyClick(Qt.Key_Right);
            const row = rowItem();
            const c0 = cardOf("rose-pine"), c1 = cardOf("nord"), cb = cardOf("tokyo-night"), c2 = cardOf("gruvbox");
            tryCompare(c0, "opacity", 1, 2000);
            fuzzyCompare(row.cardWidth, 880, 1, "the chosen card is about half the screen: 880 wide at 1920");
            fuzzyCompare(row.cardHeight, 550, 1, "and 550 tall");
            compare(c0.scale, 1);
            fuzzyCompare(c1.scale, 0.56, 0.001, "the next ones smaller");
            fuzzyCompare(cb.scale, 0.56, 0.001, "on both sides");
            fuzzyCompare(c2.scale, 0.44, 0.001, "and smaller again farther out");
            verify(c1.opacity < 1 && c2.opacity < c1.opacity, "and dimmer the farther they are");
            verify(cb.x < c0.x && c0.x < c1.x && c1.x < c2.x, "in order along the row");
            const name = findChild(row, "cardName");
            verify(name.visible && name.text === "Ros\u00e9 Pine", "the chosen card says its name, and only it: one name on the row");
            const img = findChild(c0, "picture");
            tryCompare(img, "status", Image.Ready, 2000, "a card's picture is decoded");
            compare(img.sourceSize.width, 880, "at the card's size, never the picture's own");
            compare(img.sourceSize.height, 550);
            compare(img.cache, false, "and not kept twice in the engine's cache");
            const strip = findChild(c0, "strip");
            verify(strip.visible && strip.height > 0 && strip.height < 20, "a thin palette strip along the bottom");
            compare(strip.children.filter(c => c.color !== undefined).length, 7, "of the theme's seven colours");
            shot("row");
        }

        // Greptile on #498: closing on letters that found nothing and
        // opening again opens on the theme in use, and tries nothing.
        function test_7_reopening_after_letters_that_found_nothing_tries_nothing() {
            open("tokyo-night");
            keyClick("z");
            keyClick("q");
            compare(stage.order.length, 0, "letters that find nothing keep no card");
            open("nord");
            compare(chosen(), "nord", "opened again: on the theme in use");
            compare(host.tried, [], "and nothing tried, so the card and the desktop agree");
        }

        // Greptile on #498: a list that comes after the room opened still
        // opens on the theme in use, until the person moves.
        function test_8_a_list_that_comes_late_opens_on_the_one_in_use() {
            const all = host.themes;
            host.themes = [];
            open("gruvbox");
            compare(stage.order.length, 0);
            host.themes = all;
            compare(chosen(), "gruvbox", "the list came: the theme in use is chosen");
            compare(host.tried, [], "untried");
            keyClick(Qt.Key_Right);
            compare(chosen(), "everforest");
            host.themes = all.slice();
            compare(chosen(), "everforest", "once moved, a list read again keeps the card moved to");
        }

        // Greptile on #498: with motion on, quick keys and letters typed
        // mid-slide end in the same row as with none; a card the letters
        // drop keeps its picture through its fade and comes back decoded.
        function test_9_with_motion_the_row_ends_where_it_should() {
            Theme.reducedMotion = false;
            Theme.motionFast = 120;
            Theme.motionSlow = 180;
            open("tokyo-night");
            const row = rowItem();
            const gone = cardOf("rose-pine");
            tryCompare(findChild(gone, "picture"), "status", Image.Ready, 2000, "the next card's picture is decoded");
            keyClick(Qt.Key_Right);
            keyClick(Qt.Key_Right);
            keyClick(Qt.Key_Left);
            keyClick("n");
            keyClick("o");
            compare(chosen(), "nord", "letters typed mid-slide choose the theme they find");
            verify(!gone.shown, "the card the letters dropped");
            compare(findChild(gone, "picture").status, Image.Ready, "keeps its picture while it fades");
            tryCompare(gone, "visible", false, 2000, "and is gone once faded");
            keyClick(Qt.Key_Backspace);
            keyClick(Qt.Key_Backspace);
            verify(gone.shown, "letters cleared: it is back");
            compare(findChild(gone, "picture").status, Image.Ready, "with its picture, not decoded again");
            const c0 = cardOf("nord"), cl = cardOf("rose-pine"), cr = cardOf("gruvbox");
            tryCompare(c0, "scale", 1, 2000, "the chosen card ends whole");
            tryCompare(c0, "opacity", 1, 2000);
            tryCompare(cl, "scale", 0.56, 2000, "its neighbours smaller");
            tryCompare(cr, "scale", 0.56, 2000);
            const left = Math.round(row.width / 2 - row.cardWidth / 2);
            tryCompare(c0, "x", left, 2000, "centred");
            verify(cl.x < c0.x && c0.x < cr.x, "in order along the row");
            verify(cl.opacity < 1 && cl.opacity > 0, "and dimmer");
        }
        // ADR 0410, 0412: a closed room keeps only what its next first
        // frame draws: the chosen card's picture, and a small copy of each
        // other card on the screen. Every other picture is let go.
        function test_10_a_closed_room_keeps_only_its_first_frame() {
            open("tokyo-night");
            const near = [cardOf("tokyo-night"), cardOf("rose-pine"), cardOf("catppuccin-latte")];
            for (const c of near)
                tryCompare(findChild(c, "picture"), "status", Image.Ready, 2000, "open: a card near the chosen one has its picture");
            stage.visible = false;
            for (const c of rowItem().children) {
                if (!c.modelData)
                    continue;
                const full = findChild(c, "picture"), small = findChild(c, "glimpse");
                if (c.d === 0) {
                    compare(full.status, Image.Ready, "closed: the chosen card keeps its picture");
                    compare(small.source.toString(), "", "and no copy of it");
                } else {
                    if (Math.abs(c.d) === 1) {
                        tryCompare(small, "status", Image.Ready, 2000, "closed: a small copy of " + c.modelData.name + ", on the screen when it opens");
                        compare(small.sourceSize.width, Math.round(880 * 0.56), "at the size it is drawn");
                        compare(full.status, Image.Null, "closed: " + c.modelData.name + "'s picture is let go once its copy is ready");
                    } else {
                        compare(full.status, Image.Null, "closed: " + c.modelData.name + "'s picture is let go");
                        compare(small.source.toString(), "", "closed: no copy of " + c.modelData.name + ", off the screen when it opens");
                    }
                }
            }
            stage.visible = true;
            for (const c of near)
                tryCompare(findChild(c, "picture"), "status", Image.Ready, 2000, "open again: decoded again");
        }
        // What a card shows on the frame drawn now: its picture, or the
        // small copy a closed room keeps (ADR 0412); "" for neither.
        function shows(c) {
            const full = findChild(c, "picture");
            if (full.status === Image.Ready && full.visible && full.opacity === 1)
                return "picture";
            const small = findChild(c, "glimpse");
            if (small !== null && small.status === Image.Ready && small.visible)
                return "glimpse";
            return "";
        }
        // The cards some of which is on the screen.
        function onScreen() {
            return rowItem().children.filter(c => {
                if (!c.modelData || !c.shown || Math.abs(c.d) > 3)
                    return false;
                const a = c.mapToItem(host, 0, 0), b = c.mapToItem(host, c.width, c.height);
                return b.x > 0 && a.x < host.width;
            });
        }
        // The card's colour on the frame drawn now, at its centre.
        function centre(img, c) {
            const p = c.mapToItem(host, c.width / 2, c.height / 2);
            return img.pixel(Math.round(p.x), Math.round(p.y));
        }
        // ADR 0412 (Saman: never a flash, a stale picture or an empty
        // card): a room opened again draws every card it shows with its
        // picture on its very first frame. The frame is grabbed at once,
        // before the engine runs again, so a picture decoded after the
        // room came on the screen is not in it.
        function test_11_a_room_opened_again_draws_its_pictures_on_the_first_frame() {
            open("tokyo-night");
            const drawn = onScreen();
            compare(drawn.map(c => c.modelData.name).sort().join(), "catppuccin-latte,rose-pine,tokyo-night", "three cards are on the screen");
            for (const c of drawn)
                tryCompare(findChild(c, "picture"), "status", Image.Ready, 2000, "open: " + c.modelData.name + " decoded");
            stage.visible = false;
            stage.visible = true;
            stage.begin("tokyo-night");
            for (const c of drawn)
                verify(c.d === 0 ? shows(c) === "picture" : shows(c) !== "", "first frame: " + c.modelData.name + " shows its picture (" + shows(c) + "), never an empty card");
            const img = grabImage(host);
            const mid = centre(img, cardOf("tokyo-night"));
            compare([Math.round(mid.r * 255), Math.round(mid.g * 255), Math.round(mid.b * 255)], [40, 60, 120], "first frame: the chosen card is its picture, at its centre");
            const next = centre(img, cardOf("rose-pine"));
            verify(next.r * 255 > 60, "first frame: the next card is its picture too, not its bare colour (red " + Math.round(next.r * 255) + ")");
        }
        // ADR 0412: the list read again as a room opens (the same themes,
        // parsed anew) keeps every card and its picture: nothing is made
        // or decoded again, so nothing blinks.
        function test_12_the_same_list_read_again_keeps_every_picture() {
            open("tokyo-night");
            const before = cardOf("tokyo-night");
            tryCompare(findChild(before, "picture"), "status", Image.Ready, 2000);
            host.themes = JSON.parse(JSON.stringify(host.themes));
            const after = cardOf("tokyo-night");
            verify(after === before, "the same card, not made again");
            compare(shows(after), "picture", "and its picture on the frame drawn at once");
            const mid = centre(grabImage(host), after);
            compare([Math.round(mid.r * 255), Math.round(mid.g * 255), Math.round(mid.b * 255)], [40, 60, 120]);
        }
        // ADR 0412: moved along the row and left (Esc or a click
        // elsewhere), the room opens again on the one in use: its closed
        // row rests there, so that is the first frame it kept.
        // Closed, the cards that will be on the screen when it opens (the
        // chosen one and one each side at 1920 wide).
        function onScreenAtRest() {
            return rowItem().children.filter(c => c.modelData && c.shown && Math.abs(c.d) <= 1);
        }
        function firstFrameOn(name, rgb) {
            for (const c of onScreenAtRest()) {
                tryCompare(c.d === 0 ? findChild(c, "picture") : findChild(c, "glimpse"), "status", Image.Ready, 2000, "closed: ready for the next first frame");
            }
            stage.visible = true;
            stage.begin(name);
            compare(chosen(), name);
            const drawn = onScreen();
            compare(drawn.length, 3, "three cards on the screen");
            for (const c of drawn)
                verify(c.d === 0 ? shows(c) === "picture" : shows(c) !== "", "first frame: " + c.modelData.name + " shows its picture");
            const mid = centre(grabImage(host), cardOf(name));
            compare([Math.round(mid.r * 255), Math.round(mid.g * 255), Math.round(mid.b * 255)], rgb, "first frame: " + name + "'s picture in the chosen card");
        }
        function test_13_left_after_moving_it_opens_again_on_the_one_in_use() {
            open("tokyo-night");
            keyClick(Qt.Key_Right);
            keyClick(Qt.Key_Right);
            keyClick("g");
            compare(chosen(), "gruvbox");
            stage.visible = false;
            compare(stage.typed, "", "closed: the letters are gone");
            compare(chosen(), "tokyo-night", "closed: the row rests on the one in use");
            firstFrameOn("tokyo-night", [40, 60, 120]);
        }
        // With motion on: a neighbour's picture that arrives after the
        // first frame takes its copy's place at once, with no fade over
        // a bare card.
        function test_14_the_one_in_use_changed_while_closed() {
            Theme.reducedMotion = false;
            Theme.motionFast = 120;
            Theme.motionSlow = 180;
            open("tokyo-night");
            stage.visible = false;
            host.inUse = "everforest";
            compare(chosen(), "everforest", "closed: the row rests on the new one in use");
            firstFrameOn("everforest", [90, 90, 140]);
            const next = cardOf("catppuccin-latte"), full = findChild(next, "picture");
            tryCompare(full, "status", Image.Ready, 2000, "open: the next card's picture arrives");
            compare(full.opacity, 1, "and is whole at once, over its copy");
            verify(!findChild(next, "glimpse").visible, "the copy no longer drawn");
            host.inUse = "tokyo-night";
        }
        // Opened at once, before anything decoded while closed could be
        // ready (Greptile on #506): every card on the screen still has a
        // picture on the first frame.
        function openAtOnce(name) {
            stage.visible = true;
            stage.begin(name);
            const drawn = onScreen();
            compare(drawn.length, 3, "three cards on the screen");
            for (const c of drawn)
                verify(shows(c) !== "", "first frame, opened at once: " + c.modelData.name + " shows its picture");
            const mid = centre(grabImage(host), cardOf(name));
            verify(mid.r * 255 > 60 || mid.b * 255 > 100, "first frame: the chosen card is a picture, not its bare colour");
        }
        function test_15_kept_another_and_opened_again_at_once() {
            open("tokyo-night");
            // New pictures while it is open: no copy of them is made.
            const all = host.themes;
            host.themes = all.map((t, i) => Object.assign({}, t, { wallpaper: host.pics + "/new-" + i + ".png" }));
            keyClick(Qt.Key_Right);
            keyClick(Qt.Key_Right);
            for (const c of onScreen())
                tryCompare(findChild(c, "picture"), "status", Image.Ready, 2000, "open: " + c.modelData.name + " decoded");
            host.inUse = "nord";
            stage.visible = false;
            // Its pictures are new, so no copy of them is ready yet.
            const uncopied = onScreenAtRest().filter(c => c.d !== 0);
            for (const c of uncopied)
                verify(!findChild(c, "glimpse").current, c.modelData.name + ": no copy ready as it closes");
            openAtOnce("nord");
            for (const c of uncopied)
                compare(shows(c), "picture", c.modelData.name + ": its picture kept until its copy was ready, so nothing is decoded as it opens");
            host.inUse = "tokyo-night";
            host.themes = all;
        }
        function test_16_changed_while_closed_and_opened_at_once() {
            open("tokyo-night");
            stage.visible = false;
            for (const c of onScreenAtRest())
                tryCompare(c.d === 0 ? findChild(c, "picture") : findChild(c, "glimpse"), "status", Image.Ready, 2000);
            host.inUse = "gruvbox";
            openAtOnce("gruvbox");
            host.inUse = "tokyo-night";
        }
        // A picture's fade cut short by the room closing is put whole: a
        // room opened again never shows a picture at the start of a fade
        // (an animator on a hidden row never lands). The fade is made
        // longer than the test, so it cannot land by itself meanwhile.
        function test_17_a_fade_cut_short_by_closing_is_put_whole() {
            Theme.reducedMotion = false;
            Theme.motionFast = 600000;
            Theme.motionSlow = 600000;
            open("tokyo-night");
            const all = host.themes;
            host.themes = all.map((t, i) => Object.assign({}, t, { wallpaper: host.pics + "/fade-" + i + ".png" }));
            const next = cardOf("rose-pine"), full = findChild(next, "picture");
            tryCompare(full, "status", Image.Ready, 2000, "a new picture decoded while open");
            verify(full.opacity < 1, "and fading in");
            stage.visible = false;
            stage.visible = true;
            stage.begin("tokyo-night");
            compare(full.opacity, 1, "opened again: the picture whole, not at the start of a fade");
            compare(shows(next), "picture");
            host.themes = all;
        }
        function cleanup() {
            Theme.reducedMotion = true;
            Theme.motionFast = 0;
            Theme.motionSlow = 0;
        }

        // The place on the host of the middle of the card of the theme named.
        function middleOf(name) {
            const c = cardOf(name);
            return c.mapToItem(host, c.width / 2, c.height / 2);
        }
        // The room closed and opened again on the one given, the pointer where it is.
        function reopen(key) {
            stage.visible = false;
            stage.visible = true;
            open(key);
        }

        // ADR 0419: the pointer moved over a card chooses it, as a key
        // would, and the room tries it on; a key moves on from it.
        function test_18_the_pointer_chooses_the_card_under_it() {
            Theme.reducedMotion = true;
            reopen("tokyo-night");
            mouseMove(host, 20, 20);
            mouseMove(host, 30, 24);
            compare(chosen(), "tokyo-night", "the pointer over the room around the cards chooses nothing");
            compare(host.tried, []);
            const p = middleOf("rose-pine");
            mouseMove(host, p.x, p.y);
            compare(chosen(), "rose-pine", "moved over a card: it is chosen");
            compare(host.tried, ["rose-pine"], "and tried on, as a key tries it");
            const q = middleOf("rose-pine");
            mouseMove(host, q.x + 5, q.y);
            compare(host.tried, ["rose-pine"], "moving over the chosen card tries nothing again");
            keyClick(Qt.Key_Right);
            compare(chosen(), "nord", "a key moves on from the card the pointer chose: one chosen card");
            const r = middleOf("gruvbox");
            mouseMove(host, r.x, r.y);
            compare(chosen(), "gruvbox", "and the pointer moves on from the card a key chose");
            keyClick(Qt.Key_Return);
            compare(host.kept, ["gruvbox"], "Enter keeps the card the pointer chose");
        }

        // ADR 0419: only the pointer's own moves choose. The keys turning
        // the row, or letters dropping cards, under a still pointer choose
        // nothing; nor does the room opening under it.
        function test_19_a_still_pointer_never_chooses() {
            Theme.reducedMotion = true;
            reopen("tokyo-night");
            const p = middleOf("rose-pine");
            mouseMove(host, p.x - 4, p.y);
            mouseMove(host, p.x, p.y);
            compare(chosen(), "rose-pine");
            keyClick(Qt.Key_Right);
            keyClick(Qt.Key_Right);
            compare(chosen(), "gruvbox");
            mouseMove(host, p.x, p.y);
            compare(chosen(), "gruvbox", "cards turned under a still pointer: nothing chosen");
            keyClick(Qt.Key_N);
            const chosenTyped = chosen();
            mouseMove(host, p.x, p.y);
            compare(chosen(), chosenTyped, "letters dropped cards under a still pointer: nothing chosen");
            keyClick(Qt.Key_Escape);
            reopen("everforest");
            mouseMove(host, p.x, p.y);
            compare(chosen(), "everforest", "opened under a still pointer: on the one in use");
            compare(host.tried, [], "and nothing tried");
            mouseMove(host, p.x + 6, p.y);
            compare(chosen(), "catppuccin-latte", "the pointer moved: the card under it is chosen");
            compare(host.tried, ["catppuccin-latte"]);
        }

        // ADR 0419: where the room says so (the wallpaper changer), one
        // click keeps a card, and a double click keeps it once.
        function test_20_a_click_keeps_where_the_room_says_so() {
            Theme.reducedMotion = true;
            stage.keepOnClick = true;
            reopen("tokyo-night");
            mouseClick(cardOf("nord"));
            compare(chosen(), "nord");
            compare(host.kept, ["nord"], "one click keeps the card clicked");
            reopen("tokyo-night");
            mouseDoubleClickSequence(cardOf("rose-pine"));
            compare(host.kept, ["rose-pine"], "a double click keeps it once");
            stage.keepOnClick = false;
        }

        // ADR 0419 (Greptile on #514): slow pointer moves add up. Moves of
        // less than a pixel each (a scaled screen, a touchpad) are held
        // against where the pointer was last counted, not the last event,
        // so a pointer crossing onto a card by them chooses it.
        function test_21_slow_pointer_moves_add_up() {
            Theme.reducedMotion = true;
            reopen("tokyo-night");
            const row = rowItem(), c = cardOf("rose-pine");
            const edge = c.mapToItem(row, 0, c.height / 2);
            row.pointed(Qt.point(edge.x - 0.6, edge.y));
            row.pointed(Qt.point(edge.x - 0.2, edge.y));
            row.pointed(Qt.point(edge.x + 0.2, edge.y));
            compare(chosen(), "tokyo-night", "less than a pixel in all: no move yet");
            row.pointed(Qt.point(edge.x + 0.6, edge.y));
            compare(chosen(), "rose-pine", "a pixel and more in all, over the card: it is chosen");
            compare(host.tried, ["rose-pine"]);
        }

        // ADR 0419 (Greptile on #514): while cards slide, where they are
        // drawn is not where they stand, so the pointer moved then chooses
        // nothing; once they are in place the card under where the pointer
        // went is chosen. The slide is made longer than the test, and the
        // row is put in place by settle(), so nothing waits on a clock.
        function test_22_the_pointer_during_a_slide_chooses_where_cards_land() {
            Theme.reducedMotion = false;
            Theme.motionSlow = 600000;
            open("tokyo-night");
            const row = rowItem();
            const p = middleOf("rose-pine");
            mouseMove(host, p.x - 4, p.y);
            mouseMove(host, p.x, p.y);
            compare(chosen(), "rose-pine", "moved over a card: it is chosen, and the row slides");
            verify(row.sliding > 0, "the cards are sliding");
            mouseMove(host, host.width / 2, host.height / 2);
            compare(chosen(), "rose-pine", "moved toward it while it slides: no jump back to the card it left");
            mouseMove(host, p.x + 3, p.y);
            compare(chosen(), "rose-pine", "still sliding: nothing chosen yet");
            row.settle();
            compare(chosen(), "nord", "in place: the card now under where the pointer went is chosen");
            compare(host.tried, ["rose-pine", "nord"]);
            verify(row.sliding > 0, "and the row slides to it");
            keyClick(Qt.Key_Right);
            row.settle();
            compare(chosen(), "gruvbox", "a key after: the key's card, nothing left over from the pointer");
            compare(host.tried, ["rose-pine", "nord", "gruvbox"]);
        }

        function test_6_a_list_read_again_keeps_the_card_chosen() {
            open("tokyo-night");
            keyClick(Qt.Key_Right);
            keyClick(Qt.Key_Right);
            compare(chosen(), "nord");
            host.themes = [host.theme("moss", "Moss", 2)].concat(host.themes);
            compare(chosen(), "nord", "a theme added before it: the same theme stays chosen");
            compare(stage.order.length, 7);
            host.themes = host.themes.filter(t => t.name !== "rose-pine");
            compare(chosen(), "nord", "a theme removed: the same theme stays chosen");
            const was = host.tried.length;
            host.themes = host.themes.filter(t => t.name !== "nord");
            compare(stage.order.length, 5);
            verify(chosen() !== "", "the chosen theme removed: its place goes to the card now there");
            compare(host.tried.length, was, "untried (the room ends the trying of a theme that went)");
            host.themes = [theme("tokyo-night", "Tokyo Night", 0), theme("rose-pine", "Ros\u00e9 Pine", 1), theme("nord", "Nord", 2),
                theme("gruvbox", "Gruvbox", 3), theme("everforest", "Everforest", 4), theme("catppuccin-latte", "Catppuccin Latte", 5)];
        }
    }
}
EOF
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -import "$work/imports" -input "$work/tst_theme_switcher.qml" >"$work/out" 2>&1
rc=$?
grep -E '^(PASS|FAIL!|QWARN|Totals)|Loc:|Actual|Expected|error|Error|[Ww]arning' "$work/out"
if ((rc != 0)); then
    echo "theme_switcher_keys_test: failed (qmltestrunner exit $rc); its whole output:"
    cat "$work/out"
    exit 1
fi
echo "theme switcher keys: passed"
