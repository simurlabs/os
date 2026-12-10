pragma Singleton

import QtQuick
import Quickshell

// Which panel is open. One panel at a time; the rail's switcher is separate
// so MOD+P works while a panel is closed.
Singleton {
    id: root

    // "" (closed) | "quick" | "wifi" | "bluetooth" | "sound" | "display" | "power"
    property string page: ""
    // The page a sub-page returns to with Esc, or "" to close.
    property string parentPage: ""
    property bool switcher: false
    // A network to connect to when the Wi-Fi page opens (password prompt).
    property string wifiTarget: ""

    readonly property var pages: ["quick", "wifi", "bluetooth", "sound", "display", "power"]

    function open(name, from) {
        if (pages.indexOf(name) < 0) return;
        root.switcher = false;
        root.parentPage = from || "";
        root.page = name;
    }
    function toggle(name) {
        if (root.page === name) close();
        else open(name);
    }
    function back() {
        if (root.parentPage !== "") {
            root.page = root.parentPage;
            root.parentPage = "";
        } else {
            close();
        }
    }
    function close() {
        root.page = "";
        root.parentPage = "";
    }
    function toggleSwitcher() {
        root.page = "";
        root.switcher = !root.switcher;
    }

    // ADR 0074: the steps of the desktop's start the shell has seen
    // (Handoff.js), each with when it was seen (ms since the epoch). The
    // desktop's cover (greeter/HandoffCover.qml) fills its line with them
    // and leaves once every one is seen. A step of every screen (the
    // wallpaper, the island, the rail) is seen when each screen has it.
    property var handoffSeen: ({})
    property var handoffAt: ({})
    property var handoffScreens: ({})
    function handoffStep(step) {
        if (root.handoffSeen[step])
            return;
        const seen = Object.assign({}, root.handoffSeen);
        const at = Object.assign({}, root.handoffAt);
        seen[step] = true;
        at[step] = Date.now();
        root.handoffAt = at;
        root.handoffSeen = seen;
    }
    function handoffScreen(step) {
        const n = Object.assign({}, root.handoffScreens);
        n[step] = (n[step] || 0) + 1;
        root.handoffScreens = n;
        if (n[step] >= Quickshell.screens.length)
            handoffStep(step);
    }
    // ADR 0074 (amended 2026-12-09): nothing lighter than the cover before
    // it. In a session greetd started (SIMURVAN_HANDOFF=1) the desktop is
    // held until the cover has drawn its first frame on every screen: the
    // wallpaper keeps its colour back, so what shows before the cover is
    // the compositor's night, never the theme's base (ISO E2E dual-boot run
    // 48300568058: the wallpaper's light came 0.6 s before the cover).
    // HandoffCover.qml lets go: at once when it shows no cover, per screen
    // as its window swaps its first frame, and when it leaves its first
    // phase (its limit, or the reveal).
    property bool desktopHeld: Quickshell.env("SIMURVAN_HANDOFF") === "1"
    // When the cover's first frame is on every screen, the desktop's first
    // frame, handoffAt.drawn is when (the speed line's first=,
    // HandoffCover.qml; not a step of the line).
    property var coverDrawnOn: ({})
    function coverDrawn(screenName) {
        if (!root.desktopHeld || root.coverDrawnOn[screenName])
            return;
        const n = Object.assign({}, root.coverDrawnOn);
        n[screenName] = true;
        root.coverDrawnOn = n;
        if (Object.keys(n).length >= Quickshell.screens.length) {
            root.handoffAt = Object.assign({}, root.handoffAt, { drawn: Date.now() });
            root.desktopHeld = false;
        }
    }
    function releaseDesktop() {
        root.desktopHeld = false;
    }
    // Log out (the power page): the cover comes back over the desktop, and
    // once it covers every screen, Hyprland exits leaving it on the screen
    // for the login screen (HandoffCover.qml).
    property bool leaving: false
    function logout() {
        root.page = "";
        root.switcher = false;
        root.leaving = true;
    }
}
