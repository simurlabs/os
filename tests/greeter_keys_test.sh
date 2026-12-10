#!/usr/bin/env bash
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
# person never start with it on the screen (audit LOGIN-TAB).
#
#   tests/greeter_keys_test.sh
#
# Needs Qt 6's qmltestrunner with the QtTest and QtQuick QML modules (Arch:
# qt6-declarative; Debian: qt6-declarative-dev-tools, qml6-module-qttest,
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

    Hairline {
        id: field
        anchors.fill: parent
        layout: Z.layout(screen.width, screen.height)
        motion: 0
        focus: true
        person: screen.users[screen.userIndex]
        onSubmitted: password => screen.given = screen.given.concat([password])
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
((rc == 0 && fail == 0 && pass >= 9))
