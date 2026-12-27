import QtQuick
import qs.services
import "../services/MenuText.js" as MenuText

// Tab and Shift+Tab between the pickers (ADR 0342), with or without Ctrl.
// Window shortcuts, so they are the window's before any part of a page
// sees the key: a search field holding the keys would take Tab for its
// own focus chain and the key would never reach the card.
Item {
    id: root
    // On while a picker is open alone on this window.
    property bool active: false
    function go(step) {
        const to = MenuText.nextPicker(Ui.menuPage, step);
        if (to === "")
            return;
        Ui.keysShown = true;
        Ui.menuPage = to;
    }
    Shortcut {
        sequences: ["Tab", "Ctrl+Tab"]
        context: Qt.WindowShortcut
        enabled: root.active
        onActivated: root.go(1)
    }
    Shortcut {
        sequences: ["Shift+Tab", "Backtab", "Ctrl+Shift+Tab", "Ctrl+Backtab"]
        context: Qt.WindowShortcut
        enabled: root.active
        onActivated: root.go(-1)
    }
}
