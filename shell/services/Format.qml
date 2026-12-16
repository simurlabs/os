pragma Singleton

import QtQuick
import Quickshell

// Words for status values, in one place.
Singleton {
    readonly property var profiles: [
        { id: "power-saver", label: "Power saver", icon: "leaf" },
        { id: "balanced", label: "Balanced", icon: "gauge" },
        { id: "performance", label: "Performance", icon: "rocket" }
    ]

    function duration(minutes) {
        if (minutes === null || minutes === undefined) return "";
        const h = Math.floor(minutes / 60);
        const m = minutes % 60;
        return h > 0 ? (h + "h " + m + "m") : (m + "m");
    }
    function batteryNote(b) {
        if (!b || b.minutes === null) return "";
        if (b.state === "charging") return "Full in " + duration(b.minutes);
        if (b.state === "discharging") return duration(b.minutes) + " left";
        return "";
    }
    function batteryState(b) {
        switch (b.state) {
        case "charging": return "Charging";
        case "discharging": return "On battery";
        case "full": return "Fully charged";
        case "not-charging": return "Plugged in, not charging";
        default: return "";
        }
    }
    function security(n) {
        switch (n.security) {
        case "open": return "Open";
        case "enterprise": return "Work or school sign-in";
        case "wep": return "WEP, not supported";
        default: return "";
        }
    }
}
