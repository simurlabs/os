pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Bluetooth

// Looking for Bluetooth devices (ADR 0349). The Bluetooth page holds the
// search while it is open and lets go when it closes; nothing else needs a
// button. Holding twice is one search, and a search is started only when
// the adapter is not already looking. It waits while the adapter is off,
// while a pairing question is open and while a device pairs (looking
// beside a pairing makes many adapters time out, ADR 0264), and starts by
// itself when any of these ends. A search BlueZ ends on its own is started
// again after a pause, waiting longer each time; one left open a long
// while rests, to save power, until the page opens again.
Singleton {
    id: root

    readonly property var adapter: Bluetooth.defaultAdapter
    // Who holds the search: each open Bluetooth page, once.
    property var holders: []
    // A device pairing from the panel (set by the page).
    property bool pairing: false
    // Set when a long search rests; cleared when the last holder lets go.
    property bool rested: false
    readonly property bool wanted: root.holders.length > 0 && root.adapter !== null && root.adapter.enabled && BtAgent.question === null && !root.pairing && !root.rested
    // What the page and the bar show: the adapter's own word.
    readonly property bool searching: root.adapter !== null && root.adapter.discovering
    // This service started the adapter's current search.
    property bool ours: false

    // How long one opening searches before it rests: ten minutes.
    readonly property int restAfter: 600000
    // How long a pairing may hold the search before it starts again.
    readonly property int pairingLimit: 60000

    function hold(owner) {
        if (root.holders.indexOf(owner) < 0)
            root.holders = root.holders.concat([owner]);
    }
    function release(owner) {
        root.holders = root.holders.filter(h => h !== owner);
        if (root.holders.length === 0)
            root.rested = false;
    }

    function apply() {
        if (root.wanted) {
            if (!root.adapter.discovering) {
                root.adapter.discovering = true;
                root.ours = true;
            }
            if (!rest.running)
                rest.start();
        } else {
            retry.stop();
            if (root.holders.length === 0)
                rest.stop();
            if (root.ours && root.adapter && root.adapter.discovering)
                root.adapter.discovering = false;
            root.ours = false;
        }
    }
    onWantedChanged: root.apply()
    onPairingChanged: if (root.pairing) pairingCap.restart(); else pairingCap.stop()

    Connections {
        target: root.adapter
        ignoreUnknownSignals: true
        function onEnabledChanged() { root.apply(); }
        // BlueZ ended the search (a timeout, a reset, another client): start
        // it again a moment later while the page still wants it.
        function onDiscoveringChanged() {
            if (root.adapter.discovering) {
                root.wait = 2000;
                return;
            }
            root.ours = false;
            if (root.wanted)
                retry.restart();
        }
    }

    property int wait: 2000
    Timer {
        id: retry
        interval: root.wait
        onTriggered: {
            root.wait = Math.min(root.wait * 2, 30000);
            root.apply();
        }
    }
    Timer {
        id: rest
        interval: root.restAfter
        onTriggered: root.rested = true
    }
    Timer {
        id: pairingCap
        interval: root.pairingLimit
        onTriggered: root.pairing = false
    }
}
