#!/usr/bin/env bash
# simurvan:lane arch
# The login screen's password field (shell/greeter/Hairline.qml, ADR 0072)
# driven by real key presses: Qt's own qmltestrunner on the offscreen
# platform (no compositor, no screen) loads the field as the login screen
# does and types into it (QtTest keyClick). A stand-in plays Greeter.qml's
# part: the people who can log in, Up and Down choosing another one, and
# greetd refusing a password (Greeter.qml's onRejected: field.wrong = true).
#
# Tab shows the password in gilt and hides it again. A password shown with
# Tab is hidden again on Return (it was given in), on a wrong password and
# when Up or Down chose another person, so the next attempt and the next
# person never start with it on the screen (audit LOGIN-TAB). Nor does it
# stay while nobody is there: 15 s after the last key (the field's
# revealIdle) it is hidden again, and every key counts that time again
# (audit UI-9).
#
# What the field says that it did not make (PAM's words, a person's full
# name from /etc/passwd, a keyboard layout's name) is drawn as the plain
# characters it is, never read as markup: a name such as "<b>x</b>" or
# "<img src=...>" is shown as typed, at the size of its letters (audit UI-8).
#
# A username (audit UI-5): while the login screen asks for one (no one
# listed, or Ctrl+U), the field shows it as typed, Tab and Up/Down do
# nothing, Return gives it in; Ctrl+U asks for a username at any time; and
# nothing typed for the name is kept for the password, or back.
#
# Esc (ADR 0162): while greetd checks a password (the field closed), Esc
# gives that login up (the field's cancel); then the field has the keyboard
# again. Otherwise it only empties the field, and a login greetd accepted
# is never given up.
#
# A screen reader (audit UI-6) hears an editable text named "Password for
# <person>" (or "Username"), a password edit while hidden, whose
# description is the words under the line ("Wrong password").
#
#   tests/greeter_keys_test.sh
#
# Needs Qt 6's qmltestrunner with the QtTest and QtQuick QML modules (Arch:
# qt6-declarative; apt: qt6-declarative-dev-tools, qml6-module-qttest,
# qml6-module-qtquick). CI: the Arch job, with the login screen's shot.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "greeter_keys_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/greeter-keys.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

cat >"$work/tst_field.qml" <<EOF
import QtQuick
import QtTest
import "file://$ROOT/shell/greeter"
import "file://$ROOT/shell/greeter/Zafaran.js" as Z

Item {
    id: screen
    width: 1280
    height: 800

    // Greeter.qml's part: who can log in, the one chosen, what was given in.
    property var users: ["saman", "dana"]
    property int userIndex: 0
    property var given: []
    property int asked: 0
    property int cancelled: 0

    Hairline {
        id: field
        anchors.fill: parent
        layout: Z.layout(screen.width, screen.height)
        motion: 0
        focus: true
        person: screen.users[screen.userIndex]
        onSubmitted: password => screen.given = screen.given.concat([password])
        onAskName: screen.asked += 1
        onCancel: screen.cancelled += 1
        onChooseUser: step => {
            // Greeter.qml's choose(): only with more than one person.
            if (screen.users.length < 2)
                return;
            const n = screen.users.length;
            screen.userIndex = (screen.userIndex + step + n) % n;
        }
    }

    TestCase {
        name: "PasswordField"
        when: windowShown

        // The field's real input: the one child with an echo mode.
        function input() {
            for (const c of field.children)
                if (c.echoMode !== undefined)
                    return c;
            return null;
        }
        // Shown: in gilt, as typed. Hidden: masked and not drawn at all.
        function shown() {
            const i = input();
            return field.revealed && i.echoMode === TextInput.Normal && i.opacity === 1;
        }
        function hidden() {
            const i = input();
            return !field.revealed && i.echoMode === TextInput.Password && i.opacity === 0;
        }
        function type(text) {
            for (const ch of text)
                keyClick(ch);
        }

        function init() {
            screen.users = ["saman", "dana"];
            screen.userIndex = 0;
            screen.given = [];
            field.wrong = false;
            field.clear();
            if (field.revealed)
                keyClick(Qt.Key_Tab);
            field.takeFocus();
            verify(input().activeFocus, "the field has the keyboard");
            verify(hidden(), "the field starts hidden");
        }

        function test_1_tab_shows_and_hides() {
            type("hunter2");
            compare(field.text, "hunter2");
            verify(hidden(), "typed, not asked to show: hidden");
            keyClick(Qt.Key_Tab);
            verify(shown(), "Tab shows the password");
            keyClick(Qt.Key_Tab);
            verify(hidden(), "Tab again hides it");
            keyClick(Qt.Key_Backtab);
            verify(shown(), "Shift+Tab shows it too");
        }

        function test_2_return_hides() {
            type("hunter2");
            keyClick(Qt.Key_Tab);
            verify(shown());
            keyClick(Qt.Key_Return);
            compare(screen.given, ["hunter2"], "Return gave the password in");
            compare(field.text, "");
            verify(hidden(), "LOGIN-TAB: a password shown with Tab is hidden again on Return");
            type("next");
            verify(hidden(), "LOGIN-TAB: ... and the next one is typed hidden");
        }

        function test_3_enter_hides() {
            type("hunter2");
            keyClick(Qt.Key_Tab);
            keyClick(Qt.Key_Enter);
            compare(screen.given, ["hunter2"], "Enter (keypad) gave the password in");
            verify(hidden(), "LOGIN-TAB: ... hidden again on Enter too");
        }

        function test_4_return_on_an_empty_field_hides() {
            keyClick(Qt.Key_Tab);
            verify(shown());
            keyClick(Qt.Key_Return);
            compare(screen.given, [], "nothing to give in");
            verify(hidden(), "LOGIN-TAB: Return hides even an empty field shown with Tab");
        }

        function test_5_wrong_password_hides() {
            type("wrong");
            keyClick(Qt.Key_Return);
            // Shown again while greetd still checked, then refused
            // (Greeter.qml onRejected sets wrong).
            keyClick(Qt.Key_Tab);
            verify(shown());
            field.wrong = true;
            verify(hidden(), "LOGIN-TAB: a wrong password hides a password shown with Tab");
            type("again");
            verify(!field.wrong, "the next key ends the ember line");
            verify(hidden(), "LOGIN-TAB: ... and the next attempt is typed hidden");
        }

        function test_6_another_person_hides() {
            type("hunter2");
            keyClick(Qt.Key_Tab);
            verify(shown());
            keyClick(Qt.Key_Down);
            compare(screen.userIndex, 1, "Down chose the next person");
            verify(hidden(), "LOGIN-TAB: choosing another person hides the password shown with Tab");
            keyClick(Qt.Key_Tab);
            verify(shown());
            keyClick(Qt.Key_Up);
            compare(screen.userIndex, 0, "Up chose the one before");
            verify(hidden(), "LOGIN-TAB: ... with Up too");
        }

        function test_7_tab_after_a_reset_shows_again() {
            type("hunter2");
            keyClick(Qt.Key_Tab);
            keyClick(Qt.Key_Down);
            verify(hidden());
            keyClick(Qt.Key_Tab);
            verify(shown(), "one Tab shows it again after it was hidden for the person");
        }

        // UI-9, at the field's own time: shown, nobody there, then hidden
        // with the password still typed (only hidden, nothing lost).
        function test_8_shown_and_left_is_hidden_again() {
            type("hunter2");
            keyClick(Qt.Key_Tab);
            verify(shown());
            wait(15000 - 1500);
            verify(shown(), "UI-9: still shown just before the time is up");
            tryVerify(() => hidden(), 3000, "UI-9: a password shown with Tab and left is hidden again");
            compare(field.text, "hunter2", "UI-9: hidden, not emptied: the person types on");
            keyClick(Qt.Key_Tab);
            verify(shown(), "UI-9: one Tab shows it again");
            compare(field.revealIdle, 15000, "UI-9: a password shown with Tab is hidden 15 s after the last key");
        }

        // UI-9: every key counts the time again, so it is never hidden
        // under the hands of someone typing or reading it back.
        function test_9_keys_keep_it_shown() {
            field.revealIdle = 800;
            field.motion = 160;
            type("hunter2");
            keyClick(Qt.Key_Tab);
            tryVerify(() => shown(), 1000);
            for (let i = 0; i < 6; i++) {
                wait(400);
                keyClick(i % 2 ? Qt.Key_Backspace : Qt.Key_X);
                verify(shown(), "UI-9: a key keeps the password shown (" + (i + 1) * 400 + " ms)");
            }
            tryVerify(() => hidden(), 3000, "UI-9: hidden again once the keys stop");
            // With motion reduced (the field still) it is hidden all the same.
            field.motion = 0;
            keyClick(Qt.Key_Tab);
            verify(shown());
            tryVerify(() => hidden(), 3000, "UI-9: hidden again with motion reduced too");
        }

        // Audit UI-6: what a screen reader is told about the field. Qt
        // gives no name for a password edit (its role and state say
        // "password"); shown with Tab, or asking for a username, it is named.
        function test_f_a_screen_reader_hears_the_field() {
            const i = input();
            compare(i.Accessible.role, Accessible.EditableText, "UI-6: an editable text");
            verify(i.Accessible.passwordEdit, "UI-6: a hidden password is a password edit");
            type("hunter2");
            keyClick(Qt.Key_Tab);
            verify(shown());
            verify(!i.Accessible.passwordEdit, "UI-6: shown with Tab, it is read as typed");
            compare(i.Accessible.name, "Password for saman", "UI-6: named for whose password it is");
            keyClick(Qt.Key_Down);
            verify(hidden());
            type("x");
            keyClick(Qt.Key_Tab);
            compare(i.Accessible.name, "Password for dana", "UI-6: another person, another name");
            field.words = "Wrong password";
            compare(i.Accessible.description, "Wrong password", "UI-6: the words under the line are its description");
            field.words = "";
            field.askingName = true;
            verify(!i.Accessible.passwordEdit, "UI-6: a username is no password");
            compare(i.Accessible.name, "Username", "UI-6: asking for a username, it says so");
            field.askingName = false;
        }

        // ADR 0162: Esc while greetd checks the password gives that login
        // up; at any other time it only empties the field (ADR 0072).
        function test_g_esc_gives_up_a_login_being_checked() {
            screen.cancelled = 0;
            type("hunter2");
            keyClick(Qt.Key_Return);
            compare(screen.given, ["hunter2"]);
            // Greeter.qml's part: greetd checks it, the field takes no keys.
            field.phase = "auth";
            field.open = false;
            verify(!input().enabled, "while greetd checks, nothing can be typed");
            keyClick(Qt.Key_Escape);
            compare(screen.cancelled, 1, "ADR 0162: Esc gives the login being checked up");
            // Greeter.qml's giveUp: back to idle, the field open again.
            field.phase = "idle";
            field.open = true;
            tryVerify(() => input().activeFocus, 1000, "ADR 0162: ... and the field has the keyboard again");
            type("again");
            compare(field.text, "again", "ADR 0162: ... and the next attempt is typed");
            keyClick(Qt.Key_Escape);
            compare(field.text, "", "ADR 0072: Esc with nothing being checked empties the field");
            compare(screen.cancelled, 1, "ADR 0072: ... and gives nothing up");
            field.phase = "launching";
            field.open = false;
            keyClick(Qt.Key_Escape);
            compare(screen.cancelled, 1, "ADR 0162: a login greetd accepted is never given up");
        }

        function cleanup() {
            field.motion = 0;
            field.phase = "idle";
            field.open = true;
            if (field.revealIdle !== undefined)
                field.revealIdle = 15000;
        }
    }

    TestCase {
        name: "UsernameField"
        when: windowShown

        function input() {
            for (const c of field.children)
                if (c.echoMode !== undefined)
                    return c;
            return null;
        }
        function type(text) {
            for (const ch of text)
                keyClick(ch);
        }
        function init() {
            screen.given = [];
            screen.asked = 0;
            screen.userIndex = 0;
            field.askingName = false;
            field.clear();
            field.takeFocus();
        }
        function cleanup() {
            field.askingName = false;
            field.clear();
        }

        function test_a_a_username_is_shown_as_typed() {
            field.askingName = true;
            type("dana");
            compare(field.text, "dana");
            compare(input().echoMode, TextInput.Normal, "UI-5: a username is not masked");
            compare(input().opacity, 1, "UI-5: ... and drawn, in gilt");
            verify(!field.revealed, "UI-5: it is not a password shown with Tab");
        }

        function test_b_tab_and_up_down_do_nothing_for_a_username() {
            field.askingName = true;
            type("dana");
            keyClick(Qt.Key_Tab);
            verify(!field.revealed, "UI-5: Tab shows no password while a username is typed");
            compare(input().echoMode, TextInput.Normal);
            keyClick(Qt.Key_Down);
            compare(screen.userIndex, 0, "UI-5: Down chooses no one while a username is typed");
        }

        function test_c_return_gives_the_username_in() {
            field.askingName = true;
            type("dana");
            keyClick(Qt.Key_Return);
            compare(screen.given, ["dana"], "UI-5: Return gave the username in");
            compare(field.text, "");
        }

        function test_d_ctrl_u_asks_for_a_username() {
            keyClick(Qt.Key_U, Qt.ControlModifier);
            compare(screen.asked, 1, "UI-5: Ctrl+U asks for a username");
            compare(field.text, "", "UI-5: ... and types no u");
            field.askingName = true;
            keyClick(Qt.Key_U, Qt.ControlModifier);
            compare(screen.asked, 2, "UI-5: ... at any time");
        }

        function test_e_nothing_typed_is_kept_across() {
            field.askingName = true;
            type("dana");
            field.askingName = false;
            compare(field.text, "", "UI-5: a username typed is not kept for the password");
            compare(input().echoMode, TextInput.Password, "UI-5: the password is masked again");
            compare(input().opacity, 0, "UI-5: ... and not drawn");
            type("secret");
            field.askingName = true;
            compare(field.text, "", "UI-5: a password typed is never shown as a username");
        }
    }

    // UI-8: the words under the line and the hint, as Hairline.qml draws
    // them, against the same characters drawn as plain text.
    Text {
        id: plain
        visible: false
        textFormat: Text.PlainText
        font.family: "Inter"
    }

    TestCase {
        name: "UntrustedWords"
        when: windowShown

        // The words under the line: the field's Text that wraps.
        function wordsItem() {
            for (const c of field.children)
                if (c.wrapMode !== undefined && c.objectName !== "hint" && c.echoMode === undefined)
                    return c;
            return null;
        }
        function hintItem() {
            for (const c of field.children)
                if (c.objectName === "hint")
                    return c;
            return null;
        }
        // Drawn as the plain characters: the same size as a plain Text of
        // the same font, one line, and the characters it holds are those.
        function asPlain(item, what) {
            plain.font.pixelSize = item.font.pixelSize;
            plain.font.letterSpacing = item.font.letterSpacing;
            plain.text = item.text;
            compare(Math.round(item.implicitWidth), Math.round(plain.implicitWidth), "UI-8: " + what + " is as wide as its characters");
            compare(Math.round(item.implicitHeight), Math.round(plain.implicitHeight), "UI-8: " + what + " is one line of its letters");
            compare(item.textFormat, Text.PlainText, "UI-8: " + what + " is plain text");
        }

        function init() {
            field.words = "";
            field.keymap = "";
            field.capsLock = false;
        }
        function cleanup() {
            init();
        }

        function test_a_markup_in_a_name_is_shown_as_typed() {
            const w = wordsItem();
            verify(w !== null, "the words under the line");
            for (const name of ["<b>Saman</b>", "<font size=7 color=red>System update required</font>", "<table><tr><td>a</td><td>b</td></tr></table>", "<h1>Root</h1>"]) {
                field.words = name;
                compare(w.text, name);
                asPlain(w, JSON.stringify(name));
            }
        }

        function test_b_an_image_in_pam_words_is_never_loaded() {
            const w = wordsItem();
            const img = "<img src=\"file:///usr/share/simurvan/greeter/art/simurgh.svg\" width=\"600\" height=\"600\">";
            field.words = img;
            verify(w.implicitHeight < 100, "UI-8: no 600 px picture under the line (" + w.implicitHeight + " px high)");
            asPlain(w, "an <img> in PAM's words");
        }

        function test_c_a_layout_name_is_plain_too() {
            const h = hintItem();
            verify(h !== null, "the hint under the line");
            field.keymap = "<font size=7>Persian</font>";
            compare(h.text, "<font size=7>Persian</font>");
            asPlain(h, "the layout's name in the hint");
        }
    }
}
EOF

out=$(QT_QPA_PLATFORM=offscreen QT_FORCE_STDERR_LOGGING=1 "$RUNNER" -input "$work/tst_field.qml" 2>&1)
rc=$?
printf '%s\n' "$out"
pass=$(grep -c '^PASS   :' <<<"$out")
fail=$(grep -c '^FAIL!  :' <<<"$out")
# initTestCase and cleanupTestCase are counted by Qt too; a test that never
# ran (a QML error) leaves no PASS line and a non-zero exit.
echo "greeter_keys: $pass passed, $fail failed (qmltestrunner exit $rc)"
((rc == 0 && fail == 0 && pass >= 24))
