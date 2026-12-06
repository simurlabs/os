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
