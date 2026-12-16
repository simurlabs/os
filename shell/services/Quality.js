.pragma library

// How good the connection is, in words a person acts on (ADR 0211): the
// Wi-Fi page says "Excellent: ready for calls and games" before any number.
// ping is `simurvan net ping` (avg_ms, loss, jitter_ms) or null while the
// first one runs; signal is the network's strength in percent. A weak
// signal costs one step, since it is the next thing to drop. Plain
// functions, so tests/shell_logic_test.sh runs them without Quickshell.

function verdict(ping, signal) {
    if (!ping)
        return { level: "wait", word: "Checking", note: "" };
    if (ping.avg_ms === null || ping.avg_ms === undefined || (ping.loss || 0) >= 100)
        return { level: "bad", word: "No internet", note: "Connected, but the internet does not answer" };
    const ms = ping.avg_ms, loss = ping.loss || 0, jitter = ping.jitter_ms || 0;
    let score = (ms < 40 && loss < 1 && jitter < 10) ? 3
              : (ms < 100 && loss < 3 && jitter < 30) ? 2 : 1;
    if (typeof signal === "number" && signal < 35 && score > 1)
        score -= 1;
    return [null,
        { level: "poor", word: "Unsteady", note: "Pages load slowly, calls may stutter" },
        { level: "good", word: "Good", note: "Fine for browsing and video" },
        { level: "great", word: "Excellent", note: "Ready for calls and games" }][score];
}
