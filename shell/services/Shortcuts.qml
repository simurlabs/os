pragma Singleton

import QtQuick
import Quickshell

// The keys the shell shows (ADR 0187): the chip in each panel's header and
// the keys panel (SUPER+/). Hyprland binds them in
// /usr/share/simurvan/hypr/keys.lua; tests/shell_bar_test.sh holds the two
// lists to each other, so a key shown is always a key that works.
Singleton {
    // Each panel and the key that opens and closes it.
    readonly property var panels: ({
        "wifi": ["SUPER", "CTRL", "W"],
        "bluetooth": ["SUPER", "CTRL", "B"],
        "sound": ["SUPER", "CTRL", "A"],
        "display": ["SUPER", "CTRL", "D"],
        "battery": ["SUPER", "CTRL", "P"],
        "calendar": ["SUPER", "CTRL", "C"],
        "power": ["SUPER", "CTRL", "Esc"],
        "keys": ["SUPER", "/"],
        "project": ["SUPER", "CTRL", "N"],
        "keyboard": ["SUPER", "CTRL", "K"],
        "media": ["SUPER", "CTRL", "U"],
        "notifications": ["SUPER", "CTRL", "I"]
    })

    // The keys panel, in the order a person learns them.
    readonly property var groups: [
        { title: "Open", keys: [
            [["SUPER", "Space"], "Launcher"],
            [["SUPER", "Return"], "Terminal"],
            [["SUPER", "E"], "Files"],
            [["SUPER", "B"], "Browser"],
            [["SUPER", "N"], "Editor"],
            [["SUPER", "P"], "Projects"],
            [["SUPER", "CTRL", "N"], "New project"]
        ] },
        { title: "Window", keys: [
            [["SUPER", "Q"], "Close"],
            [["SUPER", "F"], "Full screen"],
            [["SUPER", "T"], "Float"],
            [["SUPER", "←↑↓→"], "Focus"],
            [["SUPER", "SHIFT", "←↑↓→"], "Move"],
            [["SUPER", "1–9"], "Workspace"],
            [["SUPER", "SHIFT", "1–9"], "Send to workspace"]
        ] },
        { title: "System", keys: [
            [["SUPER", "X"], "Bar mode: every part by its letter"],
            [["SUPER", "CTRL", "W"], "Wi-Fi"],
            [["SUPER", "CTRL", "B"], "Bluetooth"],
            [["SUPER", "CTRL", "A"], "Sound"],
            [["SUPER", "CTRL", "D"], "Display"],
            [["SUPER", "CTRL", "P"], "Battery"],
            [["SUPER", "CTRL", "C"], "Calendar"],
            [["SUPER", "CTRL", "L"], "Lock"],
            [["SUPER", "CTRL", "K"], "Keyboard"],
            [["SUPER", "CTRL", "U"], "Media"],
            [["SUPER", "CTRL", "I"], "Notifications"],
            [["SUPER", "CTRL", "Esc"], "Power"]
        ] },
        { title: "Tools", keys: [
            [["SUPER", "M"], "Focus timer"],
            [["SUPER", "SHIFT", "S"], "Screenshot of an area"],
            [["SUPER", "/"], "These keys"]
        ] }
    ]

    function of(page) {
        return panels[page] || [];
    }
}
