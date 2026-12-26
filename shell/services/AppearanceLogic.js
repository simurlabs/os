.pragma library

// By hour (ADR 0195), decided in the shell so that a minute where nothing
// changes starts nothing (ADR 0332). The same rule as `theme_at` in
// crates/simurvan-cli/src/appearance_panel.rs: Porcelain from the day's
// time, Night from the night's, across midnight either way. Tested under
// node by tests/shell_idle_test.sh.

var DAY_THEME = "porcelain";
var NIGHT_THEME = "night";

// A saved time as minutes after midnight, or -1 when it is not one. The
// backend's own rule (`minutes` in appearance_panel.rs), so both read
// every saved value alike: five characters, hours and minutes on either
// side of the first colon, each a whole number (a "+" allowed, as Rust's
// u32 parse allows it), under 24 and 60. "08:30" and "8:030" are 08:30.
function minutes(hhmm) {
    var t = String(hhmm === undefined || hhmm === null ? "" : hhmm);
    var at = t.indexOf(":");
    if (t.length !== 5 || at < 0)
        return -1;
    var h = t.slice(0, at), m = t.slice(at + 1);
    var whole = /^\+?[0-9]+$/;
    if (!whole.test(h) || !whole.test(m))
        return -1;
    var hn = parseInt(h, 10), mn = parseInt(m, 10);
    return hn < 24 && mn < 60 ? hn * 60 + mn : -1;
}

// The theme to show at `now` (minutes after midnight).
function themeAt(choice, now) {
    if (!choice || !choice.by_hour)
        return choice ? choice.theme : "";
    var d = minutes(choice.day_from), n = minutes(choice.night_from);
    if (d < 0)
        d = 7 * 60;
    if (n < 0)
        n = 19 * 60;
    var day = d < n ? (now >= d && now < n) : (now >= d || now < n);
    return day ? DAY_THEME : NIGHT_THEME;
}

// Whether to ask the backend to swap now: By hour on and the theme due
// now is not the one applied (the theme file's). Once asked for a theme,
// it is asked again only when `retryAt` (ms) has passed: a swap that did
// not take is tried again with a growing wait, never every minute.
function tickDue(choice, applied, now, askedFor, nowMs, retryAt) {
    if (!choice || !choice.by_hour)
        return false;
    var want = themeAt(choice, now);
    if (want === applied)
        return false;
    return want !== askedFor || (retryAt > 0 && nowMs >= retryAt);
}

// The wait before asking again for a swap that did not take: 2 min, then
// twice as long each time, up to an hour.
function retryWait(previousMs) {
    return previousMs > 0 ? Math.min(previousMs * 2, 3600000) : 120000;
}
