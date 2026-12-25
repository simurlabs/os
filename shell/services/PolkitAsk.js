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

// Where their picture may be, in the order looked: the one the system
// keeps for the account (AccountsService), then ~/.face when the account
// is the person at the seat (`me`, with home `home`). A group, or no
// account name, has none: the person glyph stands in.
function pictures(identity, me, home) {
    if (!identity || identity.isGroup)
        return [];
    const n = String(identity.string || "").trim();
    if (n === "" || n.indexOf("/") >= 0)
        return [];
    const out = ["/var/lib/AccountsService/icons/" + n];
    if (home && n === me)
        out.push(String(home).replace(/\/+$/, "") + "/.face");
    return out;
}

// The line under the field: a wrong password said plainly; else what
// polkit's PAM conversation said (a fingerprint reader asking for a finger),
// else nothing.
function note(failed, message, isError) {
    if (failed)
        return "That password did not work. Try again.";
    return String(message || "").trim();
}
