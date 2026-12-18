.pragma library

// Media (ADR 0226): what the panel says and where its keys go. Pure
// functions: services/Media.qml and panels/pages/MediaPage.qml hand them
// plain values, and tests/shell_media_test.sh runs them with node.

// m:ss, or h:mm:ss for an hour or more.
function time(s) {
    s = Math.max(0, Math.floor(Number(s) || 0));
    var h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), r = String(s % 60);
    if (r.length < 2) r = "0" + r;
    if (h > 0) return h + ":" + (m < 10 ? "0" + m : m) + ":" + r;
    return m + ":" + r;
}

// The time left, said with a true minus: "−3:47".
function timeLeft(position, length) {
    return "\u2212" + time(Math.max(0, (Number(length) || 0) - (Number(position) || 0)));
}

// The large line: the track itself, else the app, else nothing playing.
function headline(hasPlayer, title, app) {
    if (!hasPlayer) return "Nothing playing";
    return title || app || "Media";
}

// The line under it: "Miles Davis · Music", or whichever of the two there is.
function subline(artist, app) {
    var parts = [];
    if (artist) parts.push(artist);
    if (app && app !== artist) parts.push(app);
    return parts.join(" · ");
}

// 0 to 9 go to 0% to 90% of the track; anything else goes nowhere (-1).
function jump(digit, length) {
    var d = Math.floor(Number(digit));
    if (!(d >= 0 && d <= 9) || !(length > 0)) return -1;
    return length * d / 10;
}

// MPRIS volume is 0..1; one step is 5%, kept inside 0..1 and on the grid.
function stepVolume(volume, steps) {
    var v = Math.round(((Number(volume) || 0) + 0.05 * steps) * 100) / 100;
    return Math.max(0, Math.min(1, v));
}

function percent(volume) {
    return Math.round(Math.max(0, Math.min(1, Number(volume) || 0)) * 100) + "%";
}

// Repeat turns None -> Playlist -> Track -> None. The three values are the
// player's own (MprisLoopState), passed in so this stays plain.
function nextLoop(current, none, playlist, track) {
    if (current === none) return playlist;
    if (current === playlist) return track;
    return none;
}

// Where on the line a press or drag lands, as a part of the track (0..1).
function fraction(x, width) {
    if (!(width > 0)) return 0;
    return Math.max(0, Math.min(1, x / width));
}

// Players are chips only when there is a choice.
function showChips(count) {
    return count > 1;
}

// The keys at the foot: only what this player can do now.
// can: { player, playing, prevNext, seek, volume, shuffle, loop, back }
function hints(can) {
    var esc = ["Esc", can.back ? "Back" : "Close"];
    if (!can.player) return [esc];
    var h = [["Space", can.playing ? "Pause" : "Play"]];
    if (can.prevNext) h.push(["←→", "Back, on"]);
    if (can.seek) {
        h.push(["Shift+←→", "Seek"]);
        h.push(["0–9", "Jump"]);
    }
    if (can.volume) h.push(["↑↓", "Volume"]);
    if (can.shuffle) h.push(["S", "Shuffle"]);
    if (can.loop) h.push(["R", "Repeat"]);
    h.push(esc);
    return h;
}
