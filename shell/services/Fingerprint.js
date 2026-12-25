.pragma library

// The Fingerprint room's logic (ADR 0325), pure: what fprintd-enroll said,
// which part of the finger to lay next, and the words for it.

// The parts of the finger, in the order the room asks for them; the print
// (components/FingerprintPrint.js) is cut into the same five.
var zones = ["middle", "tip", "right", "lower", "left"];

// What a line of `fprintd-enroll` says: "passed" (one more stage read),
// "retry" (this touch was not used; why says what to change), "done" (the
// print is saved), "failed" (it cannot go on; why says why), or null for a
// line that is none of these.
function event(line) {
    const m = /Enroll result:\s*(enroll-[a-z-]+)/.exec(String(line || ""));
    if (!m)
        return null;
    const r = m[1];
    if (r === "enroll-stage-passed")
        return { kind: "passed", why: "" };
    if (r === "enroll-completed")
        return { kind: "done", why: "" };
    if (r === "enroll-retry-scan" || r === "enroll-swipe-too-short" || r === "enroll-finger-not-centered" || r === "enroll-remove-and-retry")
        return { kind: "retry", why: r.slice(7) };
    return { kind: "failed", why: r.slice(7) };
}

// How many of the five parts are read after `done` of the reader's
// `stages`: the stages are shared out over the parts, the last part ends
// with the last stage.
function read(done, stages) {
    const n = Math.max(1, stages | 0);
    const d = Math.max(0, Math.min(n, done | 0));
    return d >= n ? zones.length : Math.floor(d * zones.length / n);
}

// The part to lay next (0 to 4), or -1 once the whole print is read.
function next(done, stages) {
    const r = read(done, stages);
    return r >= zones.length ? -1 : r;
}

// The room, as one state and the steps between them. Every change goes
// through step(), so no two actions can cross (a Set while a print is
// being taken away, a Read again after the room has closed): the service
// only runs what step() returns.
//
// fprintd's own rules it keeps: enrolling a finger first deletes the print
// that finger has (fprintd 1.94.5, fprint_device_enroll_start), so the
// finger is chosen only from a list read just now, never one already set;
// and a print can be saved before its last line reaches us, so whenever a
// reading ends or is stopped without "completed", the list is read again
// and a print found there is dealt with like any other.
//
// state:
//   ""          closed
//   "checking"  fprintd-list runs; then says why: "open" (to choose the
//               finger), "ended" (the reading ended without completed),
//               "leave" or "hidden" (it was stopped by Esc or by another
//               surface)
//   "unlisted"  the list could not be read on opening; nothing started
//   "full"      every finger is set; nothing started
//   "starting"  fprintd-enroll started, the reader not yet waiting
//   "reading"   the reader waits for the next touch
//   "retry"     the last touch was not used (why says why)
//   "stopping"  fprintd-enroll is being stopped; then: "leave" or "hidden"
//   "read"      the print is complete and saved by fprintd, not yet set
//   "removing"  fprintd-delete runs for that finger; then: "again" (read it
//               again), "leave" (close once it is gone), "hidden" (the room
//               was closed by another surface) or "ended" (a reading that
//               ended unsure; the room says it stopped)
//   "kept"      taking the print away failed: it is still saved
//   "failed"    the reading ended and no print is saved
// A state is { state, then, done, why, finger }.
var closed = { state: "", then: "", done: 0, why: "", finger: "" };

function running(state) {
    return state === "starting" || state === "reading" || state === "retry";
}

// step(s, ev, stages): the next state and the actions to run, in order:
// "show" (open the room), "close" (close it; only ever with state ""),
// "list" (run fprintd-list; its result comes back as "listed"), "enrol"
// (start fprintd-enroll for s.finger), "stop" (stop it; its end comes back
// as "enrolEnded"), "remove" (fprintd-delete for s.finger; "removed"),
// "warn" (say a print could not be taken away, the room being closed).
// ev: { kind: "open" | "listed" | "line" | "enrolEnded" | "set" | "again"
//       | "leave" | "hidden" | "removed", fingers, line, ok }
function step(s, ev, stages) {
    const n = Math.max(1, stages | 0);
    const st = s.state;
    const k = ev.kind;
    const to = (state, extra) => Object.assign({ state: state, then: "", done: s.done, why: "", finger: s.finger }, extra || {});
    const out = (next, actions) => ({ next: next, actions: actions || [] });
    const shut = k === "leave" ? ["close"] : [];
    // The way out of a state where nothing is saved and nothing runs.
    const leaveNow = () => out(closed, shut);

    if (k === "open")
        return st === "" ? out(to("checking", { then: "open", done: 0, finger: "" }), ["show", "list"]) : out(s);

    if (k === "listed") {
        if (st !== "checking")
            return out(s);
        const ok = ev.ok === true;
        const has = ok && (ev.fingers || []).indexOf(s.finger) >= 0;
        if (s.then === "open") {
            if (!ok)
                return out(to("unlisted"));
            const f = nextFinger(ev.fingers);
            if (f === "")
                return out(to("full"));
            return out(to("starting", { done: 0, finger: f }), ["enrol"]);
        }
        if (s.then === "ended") {
            if (has)
                return out(to("read", { done: n }));
            if (ok)
                return out(to("failed", { why: s.why }));
            // Unsure: take away whatever may be there, then say it stopped.
            return out(to("removing", { then: "ended", why: s.why }), ["remove"]);
        }
        // Stopped by Esc or another surface: nothing may stay.
        if (ok && !has)
            return out(closed, s.then === "leave" ? ["close"] : []);
        return out(to("removing", { then: s.then }), ["remove"]);
    }

    if (k === "line") {
        if (!running(st))
            return out(s);
        if (/^Enrolling /.test(String(ev.line || "")) && st === "starting")
            return out(to("reading"));
        const e = event(ev.line);
        if (!e)
            return out(s);
        if (e.kind === "passed")
            return out(to("reading", { done: Math.min(s.done + 1, n - 1) }));
        if (e.kind === "retry")
            return out(to("retry", { why: e.why }));
        if (e.kind === "done")
            return out(to("read", { done: n }));
        // fprintd says it failed; whether a print stayed is read once the
        // reading has ended.
        return out(to(st, { why: e.why }));
    }

    if (k === "enrolEnded") {
        if (running(st))
            return out(to("checking", { then: "ended", why: s.why }), ["list"]);
        if (st === "stopping")
            return out(to("checking", { then: s.then }), ["list"]);
        return out(s);
    }

    if (k === "set")
        return st === "read" || st === "kept" ? out(closed, ["close", "list"]) : out(s);

    if (k === "again") {
        if (st === "read" || st === "kept")
            return out(to("removing", { then: "again" }), ["remove"]);
        if (st === "failed")
            return out(to("starting", { done: 0 }), ["enrol"]);
        if (st === "unlisted")
            return out(to("checking", { then: "open", finger: "" }), ["list"]);
        return out(s);
    }

    if (k === "leave" || k === "hidden") {
        const then = k === "leave" ? "leave" : "hidden";
        if (running(st))
            return out(to("stopping", { then: then }), ["stop"]);
        if (st === "read" || st === "kept")
            return out(to("removing", { then: then }), ["remove"]);
        if (st === "checking" && s.then === "open")
            return leaveNow();
        // Already on the way out, or waiting on a check or a removal: Esc
        // waits; another surface only means the room will not come back.
        if (st === "checking" || st === "stopping" || st === "removing")
            return k === "hidden" ? out(to(st, { then: s.then === "again" || s.then === "ended" || s.then === "leave" ? "hidden" : s.then, why: s.why })) : out(s);
        if (st === "failed" || st === "full" || st === "unlisted")
            return leaveNow();
        return out(s);
    }

    if (k === "removed") {
        if (st !== "removing")
            return out(s);
        if (!ev.ok)
            return s.then === "hidden" ? out(closed, ["warn", "list"]) : out(to("kept", { done: n }), ["list"]);
        if (s.then === "again")
            return out(to("starting", { done: 0 }), ["list", "enrol"]);
        if (s.then === "ended")
            return out(to("failed", { why: s.why }), ["list"]);
        return out(closed, s.then === "leave" ? ["close", "list"] : ["list"]);
    }
    return out(s);
}

// The room's two lines for where it is: [heading, the line under it].
function words(state, done, stages, why, finger) {
    const name = fingerName(finger);
    if (state === "starting" || state === "checking" && name === "")
        return ["Getting the reader ready", name];
    if (state === "checking" || state === "stopping")
        return ["Stopping the reader", name];
    if (state === "unlisted")
        return ["The prints set could not be read", "Nothing was started. Read again to ask once more"];
    if (state === "full")
        return ["Every finger is set", "All ten prints are kept"];
    if (state === "read")
        return ["Your whole print is read", name];
    if (state === "removing")
        return ["Taking the print away", name];
    if (state === "kept")
        return ["The print is still kept", "It could not be taken away. Read again, or set it"];
    if (state === "failed")
        return ["The reader stopped", failedWords(why)];
    const z = next(done, stages);
    if (state === "retry")
        return ["Not read, try again", retryWords(why, z)];
    if (z <= 0)
        return ["Lay your finger on the reader", name + ", the middle of it, flat"];
    return ["Now " + ["", "its tip", "its right side", "its lower half", "its left side"][z], ["", "Tilt your finger forward and press its tip", "Roll your finger a little and press its right side", "Press the lower half of your finger, near the crease", "Roll your finger a little and press its left side"][z] + " on the reader"];
}

function retryWords(why, z) {
    const part = ["the middle of your finger", "its tip", "its right side", "its lower half", "its left side"][Math.max(0, z)];
    if (why === "finger-not-centered")
        return "Lay " + part + " in the middle of the reader";
    if (why === "swipe-too-short")
        return "Hold " + part + " on the reader a moment longer";
    if (why === "remove-and-retry")
        return "Lift your finger, then lay " + part + " again";
    return "Press " + part + " flat, and hold it still";
}

function failedWords(why) {
    if (why === "duplicate")
        return "This finger is already set";
    if (why === "data-full")
        return "The reader holds no more prints";
    if (why === "disconnected")
        return "The reader is gone";
    return "Nothing was kept. Try again in a moment";
}

// fprintd's finger names, the way a person says them.
var fingers = ["right-index-finger", "left-index-finger", "right-thumb", "left-thumb", "right-middle-finger", "left-middle-finger", "right-ring-finger", "left-ring-finger", "right-little-finger", "left-little-finger"];
function fingerName(f) {
    const s = String(f || "");
    if (fingers.indexOf(s) < 0)
        return "";
    const w = s.replace(/-finger$/, "").split("-");
    return w[0].charAt(0).toUpperCase() + w[0].slice(1) + " " + w.slice(1).join(" ") + (s.endsWith("-finger") ? " finger" : "");
}

// The fingers `fprintd-list USER` says are set, in its order.
function enrolled(text) {
    const out = [];
    const re = /^\s*-\s*#\d+:\s*([a-z-]+)\s*$/gm;
    let m;
    while ((m = re.exec(String(text || ""))) !== null) {
        if (fingers.indexOf(m[1]) >= 0 && out.indexOf(m[1]) < 0)
            out.push(m[1]);
    }
    return out;
}

// The finger to set next: the first in fingers that is not set yet, or ""
// when all ten are.
function nextFinger(set) {
    for (const f of fingers) {
        if ((set || []).indexOf(f) < 0)
            return f;
    }
    return "";
}

// `busctl` answers: GetDefaultDevice's `o "/net/reactivated/Fprint/Device/0"`
// and num-enroll-stages' `i 12`.
function devicePath(text) {
    const m = /^o\s+"(\/net\/reactivated\/Fprint\/Device\/\d+)"/.exec(String(text || "").trim());
    return m ? m[1] : "";
}
function stagesOf(text) {
    const m = /^i\s+(\d+)/.exec(String(text || "").trim());
    const n = m ? parseInt(m[1], 10) : 0;
    return n > 0 && n <= 64 ? n : 0;
}
