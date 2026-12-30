pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// Design tokens. Colors come only from the theme JSON written by
// `simurvan theme render quickshell`; QML never holds a color of its own.
// The user's file wins; the system copy is the fallback.
Singleton {
    id: root

    readonly property string userFile: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/simurvan/theme.json"
    // The default theme (ADR 0186); the user's file is the one that counts.
    readonly property string systemFile: "/usr/share/simurvan/themes/sunset.json"

    property var data: ({})
    readonly property var c: data.colors || ({})
    readonly property bool ready: c.accent !== undefined
    readonly property bool dark: data.variant === "dark"
    // How opaque a surface is under Glass (ADR 0378): the backend's number
    // (glass_opacity in the theme crate), the one its check reads words
    // on; whole where a file predates it.
    readonly property real glassOpacity: data.glass_opacity ?? 1
    // The theme's own picture, a full path, or "" for its base colour
    // (ADR 0231); the desktop shows it when no picture was chosen.
    readonly property string wallpaper: data.wallpaper || ""

    // Colors
    readonly property color base: c.base || "transparent"
    readonly property color surface: c.surface || "transparent"
    readonly property color raised: c.raised || "transparent"
    readonly property color border: c.border || "transparent"
    readonly property color text: c.text || "transparent"
    readonly property color subtext: c.subtext || "transparent"
    readonly property color muted: c.muted || "transparent"
    readonly property color accent: c.accent || "transparent"
    readonly property color accentSoft: c.accent_soft || "transparent"
    readonly property color accentInk: c.on_accent || "transparent"
    readonly property color turquoise: c.turquoise || "transparent"
    readonly property color turquoiseSoft: c.turquoise_soft || "transparent"
    readonly property color success: c.success || "transparent"
    readonly property color warning: c.warning || "transparent"
    readonly property color danger: c.danger || "transparent"
    readonly property color dangerSoft: c.danger_soft || "transparent"
    // Shadow ink: the theme's text color, faint. Used only for shadows.
    readonly property color shadow: Qt.rgba(text.r, text.g, text.b, dark ? 0.45 : 0.12)

    // Shape
    // ADR 0185: a theme's 0 is square, never "unset": `??`, not `||`,
    // which took 0 for missing and drew 14 and 10. Missing means square.
    readonly property int radiusWindow: (data.shape && data.shape.radius_window) ?? 0
    readonly property int radiusControl: (data.shape && data.shape.radius_control) ?? 0
    readonly property int borderWidth: (data.shape && data.shape.border_width) ?? 1
    // The windows' frame (Hyprland's border_size), worn by the panels too
    // (ADR 0202); Appearance's Border knob sets it for both.
    readonly property int windowBorder: (data.shape && data.shape.window_border) ?? 2

    // The shell's own shape (ADR 0245, ADR 0371): flat and square, the
    // menu, a panel, a tile, a field, a hover's light alike, on every
    // built-in theme; with Appearance's Rounded corners on the theme file
    // carries the windows' radius (radius_window 12) and then every part
    // of the shell is round: the card at it, what sits inside softly.
    readonly property bool rounded: radiusWindow > 0
    readonly property int radiusOuter: radiusWindow
    readonly property int radiusInner: rounded ? Math.min(12, radiusWindow) : 0
    readonly property int radiusSmall: rounded ? Math.min(8, radiusWindow) : 0
    // A panel row's light (Feel) reaches past its content by rowBleed at
    // the sides and rowBleedY above and below (ADR 0200).
    readonly property int rowBleed: 8
    readonly property int rowBleedY: 2
    // The room a list leaves each side for that light (ADR 0372): its
    // bleed and a pixel more, so the light's edge never falls on the
    // list's clip, where a fractional scale would cut it.
    readonly property int rowRoom: rowBleed + 1
    // A panel slider's knob (ADR 0350): at rest, chosen, the halo round
    // it, and the even gap kept between the lit knob and the row's light.
    readonly property int sliderKnob: 16
    readonly property int sliderKnobLit: 18
    readonly property int sliderHalo: 4
    readonly property int sliderInset: 6

    // The bar's icons at its end (ADR 0284): one size for all of them,
    // each drawn to the same ink box, so none stands out. 16 is whole
    // pixels at scales 1, 1.25, 1.5 and 2.
    readonly property int barIcon: 16
    // A tall, narrow glyph among them (the Bluetooth rune) is matched by
    // eye, not by the wide icons' row (ADR 0347): its ink is this share of
    // the icon box tall, 15 of 16 px, so it weighs as the line icons do.
    readonly property real barGlyphTall: 15 / 16
    // A bar cell's hover and open wash (ADR 0347), a field, a chip: a
    // capsule with Rounded corners, its corner as round as the cell
    // allows, drawn as min(half the cell's height, this); square without.
    readonly property int radiusPill: rounded ? 999 : 0

    // Type
    // The interface font the Fonts room keeps (ADR 0339): the shell writes
    // in it as soon as it is chosen (review on #401).
    readonly property string font: Fonts.sans || "Inter"
    readonly property string fontFa: "Vazirmatn"
    readonly property string fontMono: "JetBrains Mono"

    // Motion: 160 ms, none when the user asks for reduced motion.
    readonly property bool reducedMotion: Quickshell.env("SIMURVAN_REDUCED_MOTION") === "1"
    readonly property int motion: reducedMotion ? 0 : 160
    // ADR 0245: one set of durations for the shell's own look: a press or
    // a hover answers in motionFast, a view arrives in motionSlow, and
    // leaving is quicker than arriving. One curve for all of them.
    readonly property int motionFast: reducedMotion ? 0 : 110
    readonly property int motionSlow: reducedMotion ? 0 : 200
    readonly property int curve: Easing.OutQuint

    // ADR 0298: one language for how anything answers the pointer and the
    // keys, our own: glass tinted by the text's colour, lit from above, with
    // a soft light that follows the pointer; the keyboard's cursor the same
    // glass, shown only while the pointer is still (ADR 0346).
    readonly property color glassHover: Qt.alpha(text, 0.07)
    readonly property color glassEdge: Qt.alpha(text, 0.20)
    readonly property color glassSheen: Qt.alpha(text, 0.12)
    readonly property color glassLight: Qt.alpha(text, 0.10)
    readonly property color glassPressed: Qt.alpha(text, 0.13)
    // ADR 0346: the keys' light is the pointer's light, the same glass;
    // one light at a time tells them apart, not a colour.
    readonly property color cursorFill: glassHover
    readonly property color cursorEdge: glassEdge
    // Arriving is quick, leaving is soft (ADR 0298).
    readonly property int glassIn: reducedMotion ? 0 : 90
    readonly property int glassOut: reducedMotion ? 0 : 240
    // ADR 0299: the list's glass glides to the next row in this.
    readonly property int glide: reducedMotion ? 0 : 180
    // ADR 0300: a changed digit rolls to its new value in this.
    readonly property int roll: reducedMotion ? 0 : 240

    // The Themes room (ADR 0251) tries a theme on: the whole shell wears
    // it until it is kept or put back. The theme in use waits in `worn`;
    // a change to the theme file meanwhile updates what is put back.
    property var worn: null
    readonly property bool trying: worn !== null
    function tryOn(d) {
        if (!d || !d.colors || !d.colors.accent) return;
        if (root.worn === null) root.worn = root.data;
        root.data = d;
    }
    function putBack() {
        if (root.worn === null) return;
        root.data = root.worn;
        root.worn = null;
    }
    // Kept: what is worn now stays until the theme file says otherwise.
    function keepWearing() { root.worn = null; }

    function load(text) {
        try {
            const d = JSON.parse(text);
            if (d && d.colors && d.colors.accent) {
                if (root.worn !== null) root.worn = d;
                else root.data = d;
                return true;
            }
        } catch (e) {
            console.warn("simurvan: theme file is not valid JSON:", e);
        }
        return false;
    }

    // A theme file that did not exist when the shell started is not
    // watched yet; whoever writes it first (the Appearance page) asks here.
    function reread() { userView.reload(); }

    FileView {
        id: userView
        path: root.userFile
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            if (!root.load(text()))
                systemView.reload();
        }
        onLoadFailed: systemView.reload()
    }

    FileView {
        id: systemView
        path: root.systemFile
        blockLoading: true
        onLoaded: {
            if (!root.ready)
                root.load(text());
        }
    }
}
