pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Services.Mpris
import "MediaLogic.js" as MediaLogic

// What is playing (ADR 0190): the player the bar and the Media panel
// follow. The one playing now, else the last one that played, else the
// first. MPRIS, so any player that speaks it (a browser tab, a music app,
// a video) is here without asking it anything.
// ADR 0226: this player's own volume, shuffle and repeat, each only where
// the player says it has them (`*Supported`) and lets itself be driven
// (`canControl`); every call is guarded, so a player without them is never
// asked.
Singleton {
    id: root
    readonly property var players: Mpris.players.values
    property string chosen: ""      // a player's identity, picked in the panel
    readonly property var player: {
        const list = root.players;
        if (list.length === 0)
            return null;
        const picked = list.find(p => p.identity === root.chosen);
        if (picked)
            return picked;
        return list.find(p => p.isPlaying) || list[0];
    }
    readonly property bool playing: player !== null && player.isPlaying
    readonly property string title: player ? (player.trackTitle || player.identity) : ""
    readonly property string artist: player ? (player.trackArtist || "") : ""
    // The app playing, as it names itself ("Firefox", "Spotify").
    readonly property string appName: player ? (player.identity || "") : ""
    readonly property bool canSeek: player !== null && player.canSeek && player.lengthSupported && player.length > 0
    function toggle() {
        if (player && player.canTogglePlaying)
            player.togglePlaying();
    }
    function next() {
        if (player && player.canGoNext)
            player.next();
    }
    function previous() {
        if (player && player.canGoPrevious)
            player.previous();
    }
    // Move by `s` seconds (ADR 0209), kept inside the track.
    function seek(s) {
        if (!root.canSeek)
            return false;
        player.position = Math.max(0, Math.min(player.length - 1, player.position + s));
        return true;
    }
    // Go to `s` seconds from the start (ADR 0226): a drag on the line, 0-9.
    function seekTo(s) {
        if (!root.canSeek)
            return false;
        player.position = Math.max(0, Math.min(player.length - 1, s));
        return true;
    }
    // 0 to 9: 0% to 90% of the track.
    function jump(digit) {
        const to = root.canSeek ? MediaLogic.jump(digit, player.length) : -1;
        return to >= 0 && root.seekTo(to);
    }

    readonly property bool canVolume: player !== null && player.canControl && player.volumeSupported
    readonly property bool canShuffle: player !== null && player.canControl && player.shuffleSupported
    readonly property bool canLoop: player !== null && player.canControl && player.loopSupported
    readonly property real volume: canVolume ? player.volume : 0
    // ±5% a step, kept inside 0..1.
    function stepVolume(steps) {
        if (!root.canVolume)
            return false;
        player.volume = MediaLogic.stepVolume(player.volume, steps);
        return true;
    }
    function setVolume(v) {
        if (!root.canVolume)
            return false;
        player.volume = Math.max(0, Math.min(1, v));
        return true;
    }
    function toggleShuffle() {
        if (!root.canShuffle)
            return false;
        player.shuffle = !player.shuffle;
        return true;
    }
    // None -> Playlist -> Track -> None.
    function cycleLoop() {
        if (!root.canLoop)
            return false;
        player.loopState = MediaLogic.nextLoop(player.loopState, MprisLoopState.None, MprisLoopState.Playlist, MprisLoopState.Track);
        return true;
    }

    // m:ss, or h:mm:ss for an hour or more.
    function time(s) {
        return MediaLogic.time(s);
    }
}
