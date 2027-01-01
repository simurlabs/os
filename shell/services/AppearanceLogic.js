.pragma library

// By hour (ADR 0195), decided in the shell so that a minute where nothing
// changes starts nothing (ADR 0332). The same rule as `theme_at` in
// crates/simurvan-cli/src/appearance_panel.rs: Porcelain from the day's
// time, Night from the night's, across midnight either way. Tested under
// node by tests/shell_idle_test.sh (the picture rule, ADR 0415, by
// tests/theme_switch_picture_test.sh).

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

// The choice with a change on it at `now` (minutes after midnight), as
// `changed` in appearance_panel.rs makes it (ADR 0415): choosing a theme
// other than the one showing at `now` (By hour's, when it is on) lets go
// of the picture chosen before, so the new theme's own picture (and its
// moving wallpaper) shows; a picture chosen in the same change is kept,
// and the theme showing chosen again keeps the picture. A new object;
// `choice` is left as it is.
function changed(choice, change, now) {
    var c = choice || {};
    var ch = change || {};
    var next = Object.assign({}, c, ch);
    if (typeof ch.theme === "string" && ch.theme !== themeAt(c, now) && !Object.prototype.hasOwnProperty.call(ch, "wallpaper"))
        next.wallpaper = "";
    return next;
}

// The theme whose folder a picture is in (`.../simurvan/themes/<name>/
// wallpapers/<file>`, one's own themes' or the built-in ones'), or ""
// for a picture of one's own.
function themeOf(path) {
    var m = /\/simurvan\/themes\/([^\/]+)\/wallpapers\/[^\/]+$/.exec(String(path || ""));
    return m ? m[1] : "";
}

// The picture the desktop shows (ADR 0415): the one chosen, unless it is
// another theme's picture (a file kept from before a switch, or from a
// By hour swap), else the theme's own (`themePicture`, "" for its
// colour). A theme tried in the Themes room (`themeTried`) shows its own
// picture, the one it will show once kept.
function picture(kept, theme, themePicture, themeTried) {
    var k = String(kept || "");
    if (themeTried || k === "")
        return themePicture || "";
    var of = themeOf(k);
    return of !== "" && of !== theme ? themePicture || "" : k;
}
