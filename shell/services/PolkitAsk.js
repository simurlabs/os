.pragma library

// What the dialog for an administrator's password says (ADR 0323), as
// plain functions so tests/shell_logic_test.sh runs them without
// Quickshell or polkit.

const LEADS = [/^authentication is (required|needed) (to|for) /i, /^system policy prevents /i, /^administrative privileges are required (to|for) /i];

// polkit's message as the thing being done: "Authentication is required to
// update the system." reads "Update the system". A message that says
// something else is kept, only trimmed.
function what(message) {
    let m = String(message || "").trim().replace(/\s+/g, " ");
    for (const re of LEADS) {
        if (re.test(m)) {
            m = m.replace(re, "");
            break;
        }
    }
    m = m.replace(/[.!]+$/, "");
    return m === "" ? "Make a change to the system" : m.charAt(0).toUpperCase() + m.slice(1);
}

// Who answers: a person by the name they go by, else their account.
function who(identity) {
    if (!identity)
        return "";
    const d = String(identity.displayName || "").trim();
    return d !== "" ? d : String(identity.string || "");
}

// The line under the field: PAM's refusal when it refused before asking
// anything; a wrong password said plainly; else what polkit's PAM
// conversation said, else nothing.
function note(failed, message, isError, refused) {
    const m = String(message || "").trim();
    // PAM refused before asking (a locked account, ADR 0327): its words,
    // never an old wrong password's "Try again" (Greptile on #384).
    if (refused)
        return m !== "" ? m : "This account cannot allow changes right now.";
    if (failed)
        return "That password did not work. Try again.";
    return m;
}

// The fingerprint reader beside the password (ADR 0327). The agent reads a
// finger in a conversation of its own while the password is asked for
// (Quickshell's AuthFlow, patched: readerActive, readerMessage,
// readerIsError, readerStopped); pam_fprintd (fprintd 1.94.5,
// pam/fingerprint-strings.h and pam/pam_fprintd.c) says what it wants in
// its own words. Here, in ours, as { glyph, wrong, words }: glyph while a
// finger can be read, wrong after a finger not known, words for the line
// under the field ("" for none of the reader's).
const READER = [
    // The retries first: "Place your finger on the reader again" also
    // reads as a request for a finger.
    [/^Place your finger on the reader again$/, false, "Touch the reader again, or type your password"],
    [/^Swipe your finger again$/, false, "Swipe your finger again, or type your password"],
    [/^Place your .+ on .+$/, false, "Type your password, or touch the reader"],
    [/^Swipe your .+ across .+$/, false, "Type your password, or swipe your finger across the reader"],
    [/^Swipe was too (short|fast), try again$/, false, "Too quick. Touch the reader again, or type your password"],
    [/^Finger scan was too fast, try again$/, false, "Too quick. Touch the reader again, or type your password"],
    [/^Your finger was not centered, /, false, "Place your finger in the middle of the reader, or type your password"],
    [/^Remove your finger, and try /, false, "Lift your finger, then touch the reader again, or type your password"],
    [/^Failed to match fingerprint$/, true, "Not recognised. Touch the reader again, or type your password"]
];
function reader(active, message, isError, stopped) {
    if (stopped && !active)
        return { glyph: false, wrong: false, words: "The reader stopped. Type your password" };
    const m = String(message || "").trim();
    if (!active || m === "")
        return { glyph: false, wrong: false, words: "" };
    for (const [re, wrong, words] of READER) {
        if (re.test(m))
            return { glyph: true, wrong: wrong, words: words };
    }
    // A reader's word we do not know: the glyph, and its words as they are
    // (an error in the danger colour).
    return { glyph: true, wrong: !!isError, words: m };
}
