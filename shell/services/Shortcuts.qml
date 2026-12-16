pragma Singleton

import QtQuick
import Quickshell

// The keys the shell shows (ADR 0187): the chip in each panel's header and
// the keys panel (SUPER+/). Since ADR 0196 both come from actions.json, the
// file Hyprland binds the keys from (hypr/keys.lua), so a key shown is
// always the key that works.
Singleton {
    // Each panel and the key that opens and closes it.
    readonly property var panels: Actions.panelKeys
    // The keys panel, in the order a person learns them.
    readonly property var groups: Actions.keySheet

    function of(page) {
        return panels[page] || [];
    }
}
