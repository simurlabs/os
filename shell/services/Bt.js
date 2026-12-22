.pragma library

// What the Bluetooth panel says (ADR 0212), as plain functions so
// tests/shell_logic_test.sh runs them without Quickshell or BlueZ.

// A device's kind, from the icon name BlueZ gives it.
function kindOf(icon) {
    const i = icon || "";
    if (i.indexOf("headphone") >= 0 || i.indexOf("headset") >= 0)
        return "headphones";
    if (i.indexOf("audio") >= 0)
        return "speaker";
    if (i.indexOf("mouse") >= 0)
        return "mouse";
    if (i.indexOf("keyboard") >= 0)
        return "keyboard";
    if (i.indexOf("phone") >= 0)
        return "phone";
    return "bluetooth";
}

// The word under a device's name on its card: what it is.
function kindWord(kind) {
    return ({ "headphones": "Headphones", "speaker": "Speaker", "mouse": "Mouse", "keyboard": "Keyboard", "phone": "Phone" })[kind] || "Device";
}

// "5C:1F:8A:22:90:1B" or "5C-1F-…" is an address, not a name.
function addressLike(s) {
    return /^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$/.test(String(s || "").trim());
}

// A device a person can recognise: it says its own name, and that name is
// not its address. The rest are counted, not listed.
function named(name, deviceName) {
    const own = String(deviceName || "").trim();
    return own !== "" && !addressLike(own) && !addressLike(name);
}

function percent(battery) {
    return Math.round(Math.max(0, Math.min(1, battery)) * 100);
}

// How many of n cells a battery lights: any charge lights one.
function cells(battery, n) {
    if (!(battery > 0))
        return 0;
    return Math.max(1, Math.min(n, Math.ceil(battery * n - 1e-9)));
}

function low(battery) {
    return battery >= 0 && battery <= 0.2;
}

// The answer at the top of the panel.
function headline(on, count) {
    if (!on)
        return "Bluetooth is off";
    if (count === 0)
        return "Nothing connected";
    return count + " connected";
}

// The one line under it that matters most now: a battery running out
// (the lowest, when several), else where the sound plays.
// batteries: [{ name, battery }] of connected devices that report one.
function note(batteries, soundName) {
    let worst = null;
    for (const b of batteries || [])
        if (low(b.battery) && (worst === null || b.battery < worst.battery))
            worst = b;
    if (worst !== null)
        return { text: worst.name + " is at " + percent(worst.battery) + "%. Charge it soon.", warn: true };
    if (soundName)
        return { text: "Sound plays on " + soundName, warn: false };
    return { text: "", warn: false };
}

// Is this PipeWire sink the device? BlueZ sinks carry the device's
// address; failing that, the sink's description is the device's name.
function isSound(sinkProps, sinkDescription, address, name) {
    const a = sinkProps ? String(sinkProps["api.bluez5.address"] || "") : "";
    if (a !== "")
        return a.toUpperCase() === String(address || "").toUpperCase();
    return !!name && sinkDescription === name;
}

// Seconds left of a look that started at `started` (ms) and lasts span ms.
function secondsLeft(started, now, span) {
    return Math.max(0, Math.ceil((span - (now - started)) / 1000));
}

// The rest of the Nearby list, in words.
function unnamedNote(n) {
    if (n <= 0)
        return "";
    return n === 1 ? "and 1 device without a name" : "and " + n + " devices without a name";
}

// ADR 0264: what a pairing question says. `q` is one line of
// `simurvan bluetooth agent`: { ask | show, name, passkey, pin, uuid }.
function askTitle(q) {
    if (!q)
        return "";
    const n = q.name || "A device";
    if (q.show === "passkey" || q.show === "pin")
        return "Type this code on " + n;
    switch (q.ask) {
    case "confirm":
        return "Pair with " + n + "?";
    case "authorize":
        return n + " wants to pair";
    case "service":
        return n + " wants to connect";
    case "pin":
        return "PIN for " + n;
    case "passkey":
        return "Code for " + n;
    }
    return "";
}

function askNote(q) {
    if (!q)
        return "";
    if (q.show)
        return "Then press Enter on it.";
    switch (q.ask) {
    case "confirm":
        return "Pair only if " + (q.name || "the device") + " shows the same code.";
    case "authorize":
    case "service":
        return "Allow it only if you are pairing it now.";
    case "pin":
        return "Often 0000 or 1234, or the PIN in its manual.";
    case "passkey":
        return "The 6-digit code it shows.";
    }
    return "";
}

// The code as two groups of three, as a phone shows it ("123 456").
function spacedCode(code) {
    const c = String(code || "");
    return c.length === 6 ? c.slice(0, 3) + " " + c.slice(3) : c;
}

// Whether the question needs something typed here.
function asksText(q) {
    return !!q && (q.ask === "pin" || q.ask === "passkey");
}

// What is typed is fit to send: a PIN of 1 to 16 characters, a code of 1 to 6 digits.
function typedOk(q, text) {
    const t = String(text || "").trim();
    if (!q || t === "")
        return false;
    if (q.ask === "passkey")
        return /^[0-9]{1,6}$/.test(t);
    if (q.ask === "pin")
        return t.length <= 16 && /^[\x21-\x7e]+$/.test(t);
    return true;
}
