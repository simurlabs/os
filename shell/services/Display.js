.pragma library

// What the Display panel says (ADR 0214), as plain functions so
// tests/shell_logic_test.sh runs them without Quickshell or Hyprland.

// A screen's name a person reads: the built-in one is "Built-in screen",
// another by its own name.
function screenTitle(s) {
    if (!s)
        return "";
    return s.internal ? "Built-in screen" : (String(s.title || "").trim() || s.name || "Screen");
}

// The short word on the map and chips.
function screenWord(s) {
    if (!s)
        return "";
    return s.internal ? "Built-in" : (String(s.title || "").trim() || s.name || "Screen");
}

function sizeText(w, h) {
    return w + " × " + h;
}

// A scale step (120 is 1×) as a person writes it.
function scaleText(step) {
    return String(Math.round(step / 120 * 100) / 100) + "×";
}

// The space a mode leaves at a scale, turned when the screen is.
function space(w, h, step, turn) {
    const sw = Math.round(w * 120 / step), sh = Math.round(h * 120 / step);
    return turn % 2 === 1 ? sh + " × " + sw : sw + " × " + sh;
}

// How a refresh rate feels, in a word.
function rateWord(hz) {
    if (hz >= 100)
        return "smooth";
    if (hz >= 70)
        return "smoother";
    return "standard";
}

// The line under the screen's name: size and rate, text size and space.
function summary(w, h, hz, step, turn) {
    const parts = [sizeText(w, h) + " at " + Math.round(hz) + " Hz", "text " + scaleText(step) + ", space of " + space(w, h, step, turn)];
    return parts.join(" · ");
}

// Rotation, as the chips name it.
function turnShort(t) {
    return ["Normal", "Right", "Upside down", "Left"][((t % 4) + 4) % 4];
}

// A pending change, said as what will change ("120 Hz to 60 Hz").
function changeLine(fromHz, toHz, fromSize, toSize, fromStep, toStep, fromTurn, toTurn) {
    const out = [];
    if (fromSize !== toSize)
        out.push(fromSize.replace("x", " × ") + " to " + toSize.replace("x", " × "));
    if (Math.abs(fromHz - toHz) >= 0.01)
        out.push(Math.round(fromHz) + " Hz to " + Math.round(toHz) + " Hz");
    if (fromStep !== toStep)
        out.push("text " + scaleText(fromStep) + " to " + scaleText(toStep));
    if (fromTurn !== toTurn)
        out.push(turnShort(fromTurn) + " to " + turnShort(toTurn));
    return out.join(", ");
}
