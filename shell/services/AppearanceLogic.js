.pragma library

// By hour (ADR 0195), decided in the shell so that a minute where nothing
// changes starts nothing (ADR 0332). The same rule as `theme_at` in
// crates/simurvan-cli/src/appearance_panel.rs: Porcelain from the day's
// time, Night from the night's, across midnight either way. Tested under
// node by tests/shell_idle_test.sh.

var DAY_THEME = "porcelain";
var NIGHT_THEME = "night";

// "HH:MM" as minutes after midnight, or -1 when it is not one.
function minutes(hhmm) {
    var m = /^([0-9]{2}):([0-9]{2})$/.exec(String(hhmm || ""));
    if (!m)
        return -1;
    var h = Number(m[1]), mm = Number(m[2]);
    return h < 24 && mm < 60 ? h * 60 + mm : -1;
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

// Whether to ask the backend to swap now: By hour on, the theme due now
// is not the one applied (the theme file's), and it was not already asked
// for (a swap that did not take is not asked again every minute).
function tickDue(choice, applied, now, askedFor) {
    if (!choice || !choice.by_hour)
        return false;
    var want = themeAt(choice, now);
    return want !== applied && want !== askedFor;
}
