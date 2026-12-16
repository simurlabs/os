pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Services.Mpris

// What is playing (ADR 0190): the player the bar and the Media panel
// follow. The one playing now, else the last one that played, else the
// first. MPRIS, so any player that speaks it (a browser tab, a music app,
// a video) is here without asking it anything.
Singleton {
    id: root
    readonly property var players: Mpris.players.values
    property string chosen: ""      // a player's identity, picked in the panel
    readonly property var player: {
        const list = root.players;
        if (list.length === 0) return null;
        const picked = list.find(p => p.identity === root.chosen);
        if (picked) return picked;
        return list.find(p => p.isPlaying) || list[0];
    }
    readonly property bool playing: player !== null && player.isPlaying
    readonly property string title: player ? (player.trackTitle || player.identity) : ""
    readonly property string artist: player ? (player.trackArtist || "") : ""
    function toggle() { if (player && player.canTogglePlaying) player.togglePlaying(); }
    function next() { if (player && player.canGoNext) player.next(); }
    function previous() { if (player && player.canGoPrevious) player.previous(); }

    // m:ss, or h:mm:ss for an hour or more.
    function time(s) {
        s = Math.max(0, Math.floor(s));
        const h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), r = String(s % 60).padStart(2, "0");
        return h > 0 ? h + ":" + String(m).padStart(2, "0") + ":" + r : m + ":" + r;
    }
}
