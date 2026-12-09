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
