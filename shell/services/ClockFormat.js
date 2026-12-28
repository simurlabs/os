.pragma library

// The bar's clock (ADR 0353): two choices, whether the date shows beside
// the time and whether the hours run to 24 or to 12 with AM or PM. Plain
// functions, so tests/shell_bar_clock_test.sh runs them without Quickshell.
// English whatever the system's locale (ADR 0138).

const weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

function pad(n) {
    return n < 10 ? "0" + n : String(n);
}

// The choice the bar section (ADR 0028 layers, merged) makes. The keys
// this ADR adds win: "clock_date" (true or false) and "clock_hours" (24 or
// 12). Without them the older keys still speak: "date": "none" hides the
// date, a "clock" format with AP shows 12 hours. Nothing set: the date
// and 24 hours, the bar as it always was.
function choice(section) {
    const s = section || {};
    const date = s.clock_date !== undefined ? s.clock_date === true : s.date !== "none";
    const legacy = typeof s.clock === "string" ? s.clock : "";
    const hours = s.clock_hours !== undefined ? (Number(s.clock_hours) === 12 ? 12 : 24) : (/ap/i.test(legacy) ? 12 : 24);
    return { date: date, hours: hours };
}

// The choice shown: one made but not yet written (a click while the
// user's file is still being read waits for it, ADR 0353) wins over the
// layers', so a second click moves on from the first.
function current(wanted, fromLayers) {
    return wanted ? { date: !!wanted.date, hours: wanted.hours === 12 ? 12 : 24 } : fromLayers;
}

// The waiting choice after the layers changed: let go (null) once the
// layers show it (its write landed); kept through any other change, such
// as the system or machine layer finishing its own read first.
function settle(wanted, fromLayers) {
    if (!wanted) return null;
    return fromLayers && fromLayers.date === !!wanted.date && fromLayers.hours === (wanted.hours === 12 ? 12 : 24) ? null : wanted;
}

// The older "clock" key as a Qt time format, only while "clock_hours" is
// not set and it is not one of the two this file draws: a format someone
// wrote by hand keeps working. "" when this file draws the time.
function customFormat(section) {
    const s = section || {};
    if (s.clock_hours !== undefined || typeof s.clock !== "string") return "";
    return s.clock === "HH:mm" || s.clock === "h:mm AP" || s.clock === "" ? "" : s.clock;
}

// The time: 14:05, or 2:05 PM. Midnight is 00:00 or 12:00 AM, noon 12:00
// or 12:00 PM.
function time(d, c) {
    const h = d.getHours();
    const m = pad(d.getMinutes());
    if (c && c.hours === 12) return ((h % 12) || 12) + ":" + m + (h < 12 ? " AM" : " PM");
    return pad(h) + ":" + m;
}

// The date the bar shows beside the time: Mon 28 Dec.
function date(d) {
    return weekdays[d.getDay()] + " " + d.getDate() + " " + months[d.getMonth()];
}

// A format by its example, as Saman named the four: 14:05,
// Mon 28 Dec 14:05, 2:05 PM or Mon 28 Dec 2:05 PM. The bar itself draws
// the time and then the date, as it always has.
function line(d, c) {
    return (c && c.date ? date(d) + " " : "") + time(d, c);
}

// What a middle click on the clock moves to. Each click changes one
// thing, and four clicks come back: date and 24 hours, 24 hours alone,
// 12 hours alone, date and 12 hours.
const cycle = [
    { date: true, hours: 24 },
    { date: false, hours: 24 },
    { date: false, hours: 12 },
    { date: true, hours: 12 }
];
function next(c) {
    const i = cycle.findIndex(x => x.date === !!(c && c.date) && x.hours === (c && c.hours === 12 ? 12 : 24));
    const n = cycle[(i + 1) % cycle.length];
    return { date: n.date, hours: n.hours };
}

// The user's own layer of the bar section with the choice in it: every
// other key the user wrote is kept as it was.
function saved(userLayer, c) {
    const out = {};
    const u = userLayer && typeof userLayer === "object" && !Array.isArray(userLayer) ? userLayer : {};
    for (const k in u) out[k] = u[k];
    out.clock_date = !!c.date;
    out.clock_hours = c.hours === 12 ? 12 : 24;
    return out;
}

// The widest the time can be in a choice, for the label's room: the
// digits are tabular, so only AM against PM differs. The time never
// changes its width from one minute to the next, so the date beside it
// never moves.
function widest(c) {
    return c && c.hours === 12 ? ["00:00 AM", "00:00 PM"] : ["00:00"];
}
