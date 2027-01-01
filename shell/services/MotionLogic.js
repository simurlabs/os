.pragma library

// The moving wallpaper's decisions (ADR 0354, 0355), plain JavaScript so
// node can run them. decide() is the same function as the Rust
// `simurvan_theme::motion::decide`: both are held to one table,
// tests/data/motion_decide.json (crates/simurvan-theme/tests/
// motion_background.rs and tests/theme_motion_test.sh). Change a rule
// there, then here and in motion.rs.

// prefs: the theme's `motion` ({ fps, scale, battery_fps, battery_scale,
// still_below_percent }); input: plain facts, snake_case as in Rust.
// Returns { mode: "moving", fps, scale } | { mode: "frozen" | "still" | "stopped" }.
function decide(prefs, input) {
    const p = prefs || {};
    const i = input || {};
    if (i.locked_or_idle)
        return { mode: "stopped" };
    if (i.reduced_motion || i.still_chosen || i.power_saver)
        return { mode: "still" };
    const batteryRules = !!i.on_battery && !i.battery_full_motion;
    const pct = i.battery_percent;
    if (batteryRules && typeof pct === "number" && pct < p.still_below_percent)
        return { mode: "still" };
    if (i.covered)
        return { mode: "frozen" };
    if (batteryRules)
        return { mode: "moving", fps: p.battery_fps, scale: p.battery_scale };
    return { mode: "moving", fps: p.fps, scale: p.scale };
}

// The theme's motion numbers with Simurvan's defaults for any missing,
// the fps held to 1–30 (30 at most, Saman 2026-12-28).
function prefs(m) {
    const d = { fps: 15, scale: 0.5, battery_fps: 5, battery_scale: 1 / 3, still_below_percent: 20 };
    const o = Object.assign({}, d, m || {});
    o.fps = Math.max(1, Math.min(30, o.fps));
    o.battery_fps = Math.max(1, Math.min(15, o.battery_fps));
    o.scale = Math.max(0.25, Math.min(1, o.scale));
    o.battery_scale = Math.max(0.25, Math.min(1, o.battery_scale));
    return o;
}

// A film cannot be decoded at 5 frames a second for less: where the
// battery rules make a shader slow down, a film shows its still instead.
function forFilm(decision, input) {
    const i = input || {};
    if (decision.mode === "moving" && i.on_battery && !i.battery_full_motion)
        return { mode: "still" };
    return decision;
}

// Share of a w×h screen the rectangles ({x, y, w, h}, screen-relative)
// cover, clipped to the screen; 0–1. Their union: windows on top of each
// other (grouped tabs share one rectangle) count once (CodeRabbit on #421).
// Column by column between the rectangles' edges, the rows they cover
// merged; a screen holds a handful of windows.
function coverage(rects, w, h) {
    if (!(w > 0) || !(h > 0) || !rects)
        return 0;
    const boxes = [];
    for (const r of rects) {
        const x0 = Math.max(0, r.x), y0 = Math.max(0, r.y);
        const x1 = Math.min(w, r.x + r.w), y1 = Math.min(h, r.y + r.h);
        if (x1 > x0 && y1 > y0)
            boxes.push([x0, y0, x1, y1]);
    }
    const xs = [];
    for (const q of boxes)
        xs.push(q[0], q[2]);
    xs.sort((p, q) => p - q);
    let sum = 0;
    for (let i = 0; i + 1 < xs.length; i++) {
        const a = xs[i], b = xs[i + 1];
        if (b <= a)
            continue;
        const rows = boxes.filter(q => q[0] <= a && q[2] >= b).map(q => [q[1], q[3]]).sort((p, q) => p[0] - q[0]);
        let covered = 0, top = -1, bottom = -1;
        for (const [y0, y1] of rows) {
            if (y0 > bottom) {
                covered += bottom - top;
                top = y0;
                bottom = y1;
            } else if (y1 > bottom) {
                bottom = y1;
            }
        }
        covered += bottom - top;
        sum += covered * (b - a);
    }
    return Math.min(1, sum / (w * h));
}

// Covered: a fullscreen window, or windows over at least 97 % of it
// (ADR 0355). ADR 0363 tried 85 % (one tiled window under the bar covers
// about 92 %), but that freezes the wallpaper in the bar's strip and the
// gaps, a visible change, and Saman's measurement found the moving
// wallpaper within noise of the still: so 97 % stays.
var COVERED_AT = 0.97;
function covered(fullscreen, rects, w, h) {
    return !!fullscreen || coverage(rects, w, h) >= COVERED_AT;
}

// Frames a second for the Timer (ADR 0363): a loop at its own fps (the
// decision's), the intro at 15 at least, since it moves fast (Chini's ink
// draws out at about 560 px a second) while its loop barely moves. On
// battery (slowed) the battery fps holds in the intro too.
function paceFps(fps, introDone, slowed) {
    const f = fps > 0 ? fps : 15;
    return introDone || slowed ? f : Math.max(f, 15);
}

// A layer drawn at the screen's own size only adds a pass (the shader
// draws straight into the window then).
function useLayer(scale) {
    return scale < 1;
}

// The still's grab is tried this many times, then given up: a cache that
// cannot be written must not keep a full-size shader under the live one.
var STILL_TRIES = 5;

// A picture's stem as films are named for it (background.rs
// picture_stem): "/x/wallpapers/1-forest.jpg" and "/x/forest.jpg" are "forest".
function stem(path) {
    if (!path)
        return "";
    let f = String(path).split("/").pop();
    const dot = f.lastIndexOf(".");
    if (dot > 0)
        f = f.slice(0, dot);
    const m = /^([0-9]+)-(.+)$/.exec(f);
    return m ? m[2] : f;
}

// The picture shown is the theme's own (ADR 0414): the plan's `picture`
// (the theme's, "" for its colour), or none named. Only over it does the
// theme's own film or shader play; a picture chosen on the Appearance page
// or tried in the wallpaper changer is shown still, never covered. A theme
// file written before the plan named its picture has none: the theme's
// picture the shell already has (`themePicture`, Theme.wallpaper) stands
// in until the theme is applied again (Greptile on #508).
function ownPicture(background, picture, themePicture) {
    const b = background || {};
    const own = typeof b.picture === "string" ? b.picture : themePicture || "";
    return !picture || picture === own;
}

// The films for the picture shown: that picture's own, else the theme's
// own over the theme's own picture alone (ADR 0414); { intro, loop } with
// "" for none, or null when there is no film.
function films(background, picture, themePicture) {
    const b = background || {};
    if (b.kind !== "video")
        return null;
    const by = b.films_by_stem || {};
    const s = stem(picture);
    // Only the stem's own entry: a picture named constructor or __proto__
    // is no film of its own (as background::Plan::films_for chooses).
    const own = s !== "" && Object.prototype.hasOwnProperty.call(by, s) ? by[s] : null;
    const pick = own || (ownPicture(b, picture, themePicture) ? b.films || {} : {});
    const intro = pick.intro || "", loop = pick.loop || "";
    return intro === "" && loop === "" ? null : { intro: intro, loop: loop };
}

// What a film does when its player reaches the end (CodeRabbit on #421):
// an intro with a loop goes on to the loop ("loop"); an intro with no loop
// has ended ("ended"): Qt clears the video then, so the film steps aside
// and the picture under it, the theme's still, shows again. A loop plays
// over and over and goes on ("").
function filmEnd(inIntro, loop) {
    if (!inIntro)
        return "";
    return loop ? "loop" : "ended";
}

// What the layer draws: "shader", "video" or "still".
function kind(background, picture, themePicture) {
    const b = background || {};
    if (b.kind === "video")
        return films(b, picture, themePicture) ? "video" : "still";
    if (b.kind === "shader" && typeof b.shader === "string" && b.shader !== "" && ownPicture(b, picture, themePicture))
        return "shader";
    return "still";
}

// The intro's progress, 0–1, after `elapsed` seconds of an intro of
// `seconds` (none, or 0 s: done at once).
function introAt(elapsed, seconds) {
    if (!(seconds > 0))
        return 1;
    return Math.max(0, Math.min(1, elapsed / seconds));
}

// The intro's length for a plan: its seconds, none for style "none",
// 2.4 s when the plan does not say.
function introSeconds(background) {
    const b = background || {};
    if (b.intro_style === "none")
        return 0;
    return b.intro_seconds >= 0 ? b.intro_seconds : 2.4;
}

// The next shader time: `dt` seconds of the wall clock later at `speed`;
// once the intro is over it wraps at the loop's period (every motion is a
// function of time / period, so the wrap is seamless). A long gap (a
// suspend) moves at most one frame.
function advance(time, dt, speed, period, introDone, fps) {
    const step = Math.min(Math.max(0, dt), 2 / Math.max(1, fps)) * (speed > 0 ? speed : 1);
    let t = time + step;
    if (introDone && period > 0)
        t = t % period;
    return t;
}

// The cached still's file: <dir>/<theme>-<W>x<H>.png.
function stillFile(dir, theme, w, h) {
    return dir + "/" + theme + "-" + Math.round(w) + "x" + Math.round(h) + ".png";
}

// The lock's guard's word (bin/lock, ADR 0357): locked only when the file
// says exactly that; anything else, or nothing, is open.
function lockedFrom(text) {
    return String(text || "").trim() === "locked";
}
