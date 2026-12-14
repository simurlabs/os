.pragma library

// The login screen's side of greetd's PAM conversation (Greeter.qml).
// Plain functions over one object per login attempt, so
// tests/shell_logic_test.sh runs them without Quickshell.
//
// The screen asks for one thing, the password. It answers PAM's first
// prompt with it and keeps everything PAM says, so a failed login shows
// PAM's own words ("The account is locked due to 3 failed logins.") rather
// than "Wrong password" for a right password. A second prompt (a new
// password for an expired one, a second factor) is never answered with an
// empty string, which failed the login and said "Wrong password": the
// login is given up and the person sent to the text login, which can hold
// that conversation (audit SH-M1).

// A login attempt with this password.
function start(password) {
    return { password: password, answered: false, said: [] };
}

// What to do with one PAM message (Greetd's authMessage):
//   { respond: value }  send it (the password, to the first prompt only)
//   { cancel: text }    give the login up and show text: this screen
//                       cannot answer a second prompt
//   { show: text }      show it (an error or information), send nothing
function message(conv, text, error, responseRequired) {
    const words = String(text || "").trim();
    if (responseRequired) {
        if (!conv.answered) {
            const password = conv.password;
            conv.answered = true;
            conv.password = "";
            return { respond: password };
        }
        const why = conv.said.concat(words ? [words] : []).join(" ");
        return { cancel: "This account needs the text login (Ctrl+Alt+F2)" + (why ? ": " + why : "") };
    }
    if (words)
        conv.said.push(words);
    return { show: words };
}

// The words for a failed login (Greetd's authFailure): what PAM said
// during it, else "Wrong password". greetd's own failure text
// ("pam_authenticate: AUTH_ERR") is never shown.
function failure(conv) {
    return conv && conv.said.length ? conv.said.join(" ") : "Wrong password";
}

// The words for any error greetd reports (Greetd's error: "unable to start
// session: ...", a broken connection): never greetd's own, which name its
// internals and can tell one account's failure from another's; those go
// to the journal (Greeter.qml, audit RX-UI-16).
function greetdError() {
    return "Could not log in";
}

// A login greetd says nothing about for this long (a PAM module waiting on
// a network or a device that never answers) is given up (audit RX-UI-7).
// Every message PAM sends starts it again, so a prompt that talks (a
// fingerprint reader's "Place your finger") is never cut short.
function silenceMs() {
    return 90000;
}
// The words for a login given up because greetd stayed silent.
function silent() {
    return "The login service did not answer";
}
