.pragma library

// Who can log in on the login screen (Greeter.qml), as plain functions, so
// tests/shell_logic_test.sh runs them without Quickshell (audit UI-5).
//
// The people are read from systemd's user database (`userdbctl
// --output=classic user`: the accounts in /etc/passwd, systemd-homed's and,
// through NSS, LDAP's or SSSD's) once the first frame is on the screen;
// /etc/passwd alone until then, or when userdbctl is not there. A person
// is a regular account with a login shell. Anyone the list does not show
// (or a machine where it is empty) is typed by name: the field asks for a
// username when no one is listed, and Ctrl+U asks for one at any time.

// A person's uid: a regular account (systemd's UID ranges: 1000-59999,
// and 60001-60513 for systemd-homed's), never a system, dynamic, container
// or nobody's account.
function regularUid(uid) {
    return (uid >= 1000 && uid <= 59999) || (uid >= 60001 && uid <= 60513);
}

// A login shell: not nologin or false, as a whole file name (a shell named
// /opt/x/notfalse is a shell).
function loginShell(shell) {
    return !/(^|\/)(nologin|false)$/.test(String(shell || ""));
}

// The people in passwd-format text (/etc/passwd, or userdbctl's classic
// output): [{ name, display }] in the text's order, each name once; the
// display is the first part of the full name (GECOS), else the name.
function parse(text) {
    const out = [];
    const seen = {};
    for (const line of String(text || "").split("\n")) {
        const f = line.split(":");
        if (f.length < 7 || f[0] === "" || seen[f[0]])
            continue;
        const uid = Number(f[2]);
        if (!/^[0-9]+$/.test(f[2]) || !regularUid(uid) || !loginShell(f[6]))
            continue;
        seen[f[0]] = true;
        const gecos = (f[4] || "").split(",")[0];
        out.push({ name: f[0], display: gecos || f[0] });
    }
    return out;
}

// A typed username greetd can be asked for: no spaces or control
// characters, no ':' or '/', at most 256 characters (what LDAP, SSSD's
// user@domain and systemd-homed accept all fit). "" when it cannot be one.
function typedName(text) {
    const name = String(text || "").trim();
    if (name.length === 0 || name.length > 256 || /[\s\x00-\x1f\x7f:\/]/.test(name))
        return "";
    return name;
}

// The words under the field while it asks for a username: with no one
// listed, what to do; after Ctrl+U, also how to go back to the list.
function nameWords(listed) {
    return listed > 0 ? "Type a username (Ctrl+U: back to the list)" : "Type your username";
}
