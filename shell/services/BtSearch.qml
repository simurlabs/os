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
// again after a pause, waiting longer each time, and so is a start BlueZ
// refuses (an adapter just turned on is not ready yet): the search is ours
// only once the adapter says it is looking. An ask BlueZ never answers is
// forgotten after a few seconds, so a later search by another program is
// never taken for ours. A new default adapter (a USB one plugged in or
// pulled) starts afresh: our search on the old one is stopped and the new
// one is searched on. One left open a long while rests, to save power,
// until the page opens again; the last holder letting go stops every
// timer, so the next opening starts afresh.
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
    // This service asked for a search the adapter has not begun yet.
    property bool asked: false
    // The adapter `ours` and `asked` describe.
    property var searchedOn: null

    // How long one opening searches before it rests: ten minutes.
    readonly property int restAfter: 600000
    // How long a pairing may hold the search before it starts again.
    readonly property int pairingLimit: 60000
    // The pause before searching again, doubled each time up to the most.
    readonly property int firstWait: 2000
    readonly property int maxWait: 30000
    // How long an ask may go unanswered before it is forgotten.
    readonly property int askLimit: 5000

    function hold(owner) {
        if (root.holders.indexOf(owner) < 0)
            root.holders = root.holders.concat([owner]);
    }
    function release(owner) {
        root.holders = root.holders.filter(h => h !== owner);
        if (root.holders.length === 0) {
            rest.stop();
            retry.stop();
            root.wait = root.firstWait;
            root.rested = false;
        }
    }

    function apply() {
        if (root.wanted) {
            if (!root.adapter.discovering) {
                root.asked = true;
                root.searchedOn = root.adapter;
                askCap.restart();
                root.adapter.discovering = true;
                // BlueZ may refuse without a word: ask again a moment later.
                if (!root.adapter.discovering && !retry.running)
                    retry.start();
            }
            if (!rest.running)
                rest.start();
        } else {
            retry.stop();
            if (root.holders.length === 0)
                rest.stop();
            // A start still on its way keeps `asked`, so it is stopped
            // when it lands.
            if ((root.ours || root.asked) && root.adapter && root.adapter.discovering) {
                root.adapter.discovering = false;
                root.asked = false;
                askCap.stop();
            }
            root.ours = false;
        }
    }
    onWantedChanged: root.apply()
    // A new default adapter: what `ours` and `asked` said belongs to the old
    // one. Stop our search there if it still runs, then start afresh here.
    onAdapterChanged: {
        const old = root.searchedOn;
        if (old && old !== root.adapter && root.ours && old.discovering)
            old.discovering = false;
        root.ours = false;
        root.asked = false;
        root.searchedOn = null;
        askCap.stop();
        retry.stop();
        root.wait = root.firstWait;
        root.apply();
    }
    onPairingChanged: if (root.pairing) pairingCap.restart(); else pairingCap.stop()

    Connections {
        target: root.adapter
        ignoreUnknownSignals: true
        function onEnabledChanged() { root.apply(); }
        // BlueZ ended the search (a timeout, a reset, another client): start
        // it again a moment later while the page still wants it.
        function onDiscoveringChanged() {
            if (root.adapter.discovering) {
                retry.stop();
                root.wait = root.firstWait;
                if (root.asked) {
                    root.asked = false;
                    askCap.stop();
                    root.ours = true;
                    if (!root.wanted)
                        root.apply();
                }
                return;
            }
            root.ours = false;
            root.asked = false;
            askCap.stop();
            if (root.wanted)
                retry.restart();
        }
    }

    property int wait: root.firstWait
    Timer {
        id: retry
        interval: root.wait
        onTriggered: {
            root.wait = Math.min(root.wait * 2, root.maxWait);
            root.apply();
        }
    }
    Timer {
        id: askCap
        interval: root.askLimit
        onTriggered: root.asked = false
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
