#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the node checks
# Notifications in the shell (ADR 0194), read from the files themselves:
#  - shell/services/Notify.js, run with node: what a card may draw from a
#    sender (only <b> <i> <u> <br> and safe links), the codes it offers to
#    copy (only next to a word that says "code"), when a card waits (do not
#    disturb, quiet hours, full screen; critical never waits), how long it
#    stays, the same message twice, groups, what is kept on disk;
#  - the shell owns the notification service and mako is only the fallback
#    D-Bus starts when the shell is not running;
#  - the centre is a panel with its key, its bar cell and its menu entry;
#  - the centre answers like every panel (ADR 0200, 0207).
# Needs node and python3; no display, no Quickshell.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
command -v node >/dev/null || { echo "missing: node"; exit 1; }
PASS=0 FAIL=0
tally() {
    local line
    while IFS= read -r line; do
        case $line in
            "PASS "*) PASS=$((PASS + 1)) ;;
            "FAIL "*) FAIL=$((FAIL + 1)); echo "$line" ;;
            *) echo "$line" ;;
        esac
    done
}

N=$ROOT/shell/services/Notify.js
tally < <(NOTIFY=$N node - <<'JS'
const fs = require("fs"), vm = require("vm");
const ok = (name, cond) => console.log((cond ? "PASS " : "FAIL ") + name);
let src;
try { src = fs.readFileSync(process.env.NOTIFY, "utf8"); }
catch (e) { console.log("FAIL 0194: shell/services/Notify.js exists"); process.exit(0); }
const ctx = {};
vm.createContext(ctx);
vm.runInContext(src.replace(/^\.pragma library\s*$/m, ""), ctx);
const N = ctx;

// What a card draws.
ok("0194: bold, italic and line breaks are kept", N.bodyHtml("<b>Build</b> <i>done</i><br/>ok") === "<b>Build</b> <i>done</i><br>ok");
ok("0194: a script tag is shown as text", N.bodyHtml("<script>x()</script>") === "&lt;script&gt;x()&lt;/script&gt;");
ok("0194: an image tag is shown as text", N.bodyHtml('<img src="file:///etc/passwd">').indexOf("<img") < 0);
ok("0194: a heart stays a heart", N.bodyHtml("I <3 it") === "I &lt;3 it");
ok("0194: escaped twice is decoded twice", N.bodyHtml("Tom &amp;amp; Jerry") === "Tom &amp; Jerry");
ok("0194: an https link is a link", N.bodyHtml('<a href="https://example.org/a?b=1&amp;c=2">see</a>') === '<a href="https://example.org/a?b=1&amp;c=2">see</a>');
ok("0194: a file link is only its label", N.bodyHtml('<a href="file:///home/x">open</a>') === "open");
ok("0194: a javascript link is only its label", N.bodyHtml('<a href="javascript:alert(1)">x</a>') === "x");
ok("0194: a link with a user name in it is refused", N.safeUrl("https://user@evil.example/") === "");
ok("0194: a link with a quote is refused", N.safeUrl('https://a.example/"onmouseover') === "");
ok("0194: a plain https link passes", N.safeUrl("https://a.example:8443/x#y") === "https://a.example:8443/x#y");
ok("0194: an open bold is closed", N.bodyHtml("<b>loud") === "<b>loud</b>");
ok("0194: new lines become breaks", N.bodyHtml("a\nb") === "a<br>b");
ok("0194: the plain words drop the tags", N.plain("<b>Hi</b> there<br>you") === "Hi there\nyou");

// Codes.
const c = (s, b) => JSON.stringify(N.codes(s, b));
ok("0194: a verification code is offered", c("Sign in", "Your verification code is 482913") === '["482913"]');
ok("0194: a spaced code is offered as digits", c("Bank", "Use code 482 913 to sign in") === '["482913"]');
ok("0194: a G- code is offered without its prefix", c("", "G-482913 is your Google verification code") === '["482913"]');
ok("0194: a mixed code is offered", c("Security code", "A9F3K2") === '["A9F3K2"]');
ok("0194: a number with no code word is not offered", c("Tests", "412 passed, 3 failed") === "[]");
ok("0194: an order number is not a code", c("Shop", "Order 48291301 has shipped") === "[]");
ok("0194: VS Code's build number is not a code", c("VS Code", "Update 104512 is ready") === "[]");
ok("0194: a year next to the word is not a code", c("", "Your code of conduct for 2026") === "[]");
ok("0194: a PIN is offered", c("", "Your PIN: 7731") === '["7731"]');
ok("0194: at most two codes", N.codes("", "code 111111 code 222222 code 333333").length === 2);

// When a card waits.
const st = (o) => Object.assign({ dnd: false, scheduleOn: false, from: "22:00", to: "07:00", now: 12 * 60, fullscreen: false }, o);
ok("0194: a normal card shows", N.quietReason({ urgency: 1 }, st({})) === "");
ok("0194: do not disturb holds a card", N.quietReason({ urgency: 1 }, st({ dnd: true })) === "dnd");
ok("0194: critical shows through do not disturb", N.quietReason({ urgency: 2 }, st({ dnd: true })) === "");
ok("0194: quiet hours hold a card at 23:30", N.quietReason({ urgency: 1 }, st({ scheduleOn: true, now: 23 * 60 + 30 })) === "quiet hours");
ok("0194: quiet hours hold a card at 06:59", N.quietReason({ urgency: 1 }, st({ scheduleOn: true, now: 6 * 60 + 59 })) === "quiet hours");
ok("0194: quiet hours end at 07:00", N.quietReason({ urgency: 1 }, st({ scheduleOn: true, now: 7 * 60 })) === "");
ok("0194: quiet hours off do nothing", N.quietReason({ urgency: 1 }, st({ scheduleOn: false, now: 23 * 60 })) === "");
ok("0194: a window in one day works (13:00 to 14:00)", N.inWindow(13 * 60 + 5, 13 * 60, 14 * 60) && !N.inWindow(14 * 60, 13 * 60, 14 * 60));
ok("0194: from == to is no window", !N.inWindow(600, 600, 600));
ok("0194: a bad time is no window", N.minutesOf("25:00") === -1 && N.minutesOf("7:5") === -1 && N.minutesOf("07:05") === 425);
ok("0194: a full-screen app holds a card", N.quietReason({ urgency: 1 }, st({ fullscreen: true })) === "full screen");
ok("0194: critical shows over a full-screen app", N.quietReason({ urgency: 2 }, st({ fullscreen: true })) === "");

// How long a card stays.
ok("0194: critical stays until dismissed", N.timeoutFor({ urgency: 2, summary: "", body: "", expire: 3000 }) === 0);
ok("0194: a short card stays 5 s", N.timeoutFor({ urgency: 1, summary: "Hi", body: "", expire: -1 }) === 5000);
ok("0194: a long card stays longer, at most 12 s", N.timeoutFor({ urgency: 1, summary: "", body: "x".repeat(500), expire: -1 }) === 12000);
ok("0194: a sender's timeout is kept between 2 and 30 s", N.timeoutFor({ urgency: 1, summary: "", body: "", expire: 500 }) === 2000 && N.timeoutFor({ urgency: 1, summary: "", body: "", expire: 90000 }) === 30000);

// The centre.
const r = (k, app, t, extra) => Object.assign({ key: k, app, summary: "s", body: "b", urgency: 1, time: t, read: false }, extra || {});
ok("0194: the same message from two tabs is one", N.sameAs(r(1, "Mail", 1000), r(2, "Mail", 2500)));
ok("0194: the same message later is two", !N.sameAs(r(1, "Mail", 1000), r(2, "Mail", 9000)));
ok("0194: the same words from another app are two", !N.sameAs(r(1, "Mail", 1000), r(2, "Chat", 1000)));
const g = N.groups([r(1, "Chat", 9), r(2, "Mail", 8), r(3, "Chat", 7, { read: true })]);
ok("0194: rows group by app, newest group first", g.length === 2 && g[0].app === "Chat" && g[0].rows.length === 2 && g[1].app === "Mail");
ok("0194: a group counts its unread", g[0].unread === 1 && g[1].unread === 1);
const kept = N.keep([r(1, "A", 9, { transient: true }), r(2, "B", 8, { codes: ["482913"] }), r(3, "C", 7), r(4, "D", 6), r(5, "E", 5)], 2);
ok("0194: transient rows and codes are never kept on disk", kept.length === 2 && kept[0].key === 3 && kept[1].key === 4);
ok("0194: what is kept holds no actions", kept[0].actions === undefined);
const now = new Date(2026, 11, 16, 15, 0, 0).getTime();
ok("0194: just now says now", N.ago(now - 20000, now) === "now");
ok("0194: minutes ago", N.ago(now - 5 * 60000, now) === "5m");
ok("0194: hours ago today", N.ago(now - 2 * 3600000, now) === "2h");
ok("0194: yesterday", N.ago(new Date(2026, 11, 15, 20, 0).getTime(), now) === "Yesterday");
ok("0194: older says the day", N.ago(new Date(2026, 11, 14, 9, 0).getTime(), now) === "Dec 14");
ok("0194: the bar's count stops at 9+", N.countLabel(3) === "3" && N.countLabel(12) === "9+");
JS
)

tally < <(python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
def ok(name, cond): print(("PASS " if cond else "FAIL ") + name)
def read(p):
    try: return open(os.path.join(root, p)).read()
    except OSError: return ""

svc = read("shell/services/Notifications.qml")
ok("0194: the shell has a notification service", "NotificationServer" in svc)
ok("0194: the service imports Notify.js", 'import "Notify.js" as Notify' in svc)
ok("0194: it takes the service from mako, only once mako shows nothing", "makoctl list" in svc and "pkill -x mako" in svc and "if (code === 0) server.active = true;" in svc and "retake.start()" in svc)
ok("0194: it supports actions, links, images and replies", all(p + ": true" in svc for p in ("actionsSupported", "bodyMarkupSupported", "bodyHyperlinksSupported", "imageSupported", "inlineReplySupported", "persistenceSupported")))
ok("0194: its history lives in the state directory", "/simurvan/notifications.json" in svc and "Notify.keep(" in svc)
ok("0194: do not disturb is read from Status (one switch for the shell and mako)", "Status.dnd" in svc)
auto = read("system/usr/share/simurvan/hypr/autostart.lua")
ok("0194: the desktop no longer starts mako itself (D-Bus starts it when the shell is not there)",
   auto != "" and re.search(r'exec_cmd\([^)]*"mako"\)', auto) is None)
shell = read("shell/shell.qml")
ok("0194: the cards are made on every screen", re.search(r'Variants \{\s*model: shellRoot\.drawNothing \? \[\] : Quickshell\.screens\s*Toasts \{\}', shell) is not None)
ok("0194: the shell answers `notifications`", "function notifications(): void" in shell)
ui = read("shell/services/Ui.qml")
ok("0194: the centre is a panel", '"notifications"' in re.search(r'readonly property var pages: \[([^\]]*)\]', ui).group(1) if ui else False)
ok("0194: the centre has its page", os.path.isfile(os.path.join(root, "shell/panels/pages/NotificationsPage.qml")))
sc = read("shell/services/Shortcuts.qml")
# Since ADR 0196 the key, the chip and the menu entry are one action.
import json as _json
_acts = {a["id"]: a for a in _json.loads(read("system/usr/share/simurvan/actions.json"))["actions"]}
_n = _acts.get("panel:notifications", {})
ok("0194: SUPER+CTRL+I opens the centre (shown)", _n.get("key") == ["SUPER", "CTRL", "I"])
ok("0194: SUPER+CTRL+I opens the centre (bound)", _n.get("bind") == "CTRL + I" and _n.get("do") == "shell:toggle notifications")
bar = read("shell/bar/Bar.qml")
ok("0194: the bar's bell opens the centre, with I in bar mode", re.search(r'letter: "I"\s*\n\s*page: "notifications"', bar) is not None)
ok("0194: the bar's bell shows only while something is unread (or unfolded)", "Notifications.unread > 0" in bar)
menu = read("shell/services/Menu.qml")
ok("0194: the menu reaches the centre", _n.get("group") == "setup")
doc = read("docs/KEYBINDINGS.md")
ok("0194: the keys document lists SUPER+CTRL+I", "SUPER+CTRL+I" in doc)
toasts = read("shell/bar/Toasts.qml")
ok("0194: cards draw the body as StyledText (no images, no HTML beyond Notify.js)", "Text.StyledText" in toasts and "Notify.bodyHtml" in svc)
ok("0194: a card's link goes through the safe check", "Notify.safeUrl(" in toasts)
ok("0194: no corner is rounded in the cards or the centre", not re.search(r'radius:\s*[1-9]', toasts + read("shell/panels/pages/NotificationsPage.qml")))
page = read("shell/panels/pages/NotificationsPage.qml")
ok("0207: the answer first: how many are new, large, and from how many apps", '" new"' in page and "22 * Appearance.textScale" in page and '" from " + root.appCount' in page)
ok("0207: the summary says why cards wait (do not disturb, quiet hours, full screen)", '"dnd": "Do not disturb is on' in page and '"quiet hours":' in page and '"full screen":' in page)
ok("0207: an empty centre says what lands here", '"Cards from apps land here when they leave the corner"' in page)
ok("0207: do not disturb and quiet hours are plain rows that Enter and Left/Right turn", page.count("ToggleRow {") >= 2 and "component ToggleRow: PanelRow" in page)
ok("0207: the hours show only while quiet hours are on", page.count("visible: Notifications.scheduleOn") >= 2)
ok("0207: notifications are quiet rows with no box (a Feel fill, no border)", "component NoteRow: FocusScope" in page and "Feel {" in page and "border." not in page)
ok("0207: no accent edge or ring on a chosen notification", "border.color: item.activeFocus ? Theme.accent" not in page)
ok("0207: Delete closes one, Shift+Delete the app's, 1 to 3 its actions", "root.close(note, note.modelData.key)" in page and "root.closeApp(note, note.modelData.app)" in page and "note.offer(k - Qt.Key_1)" in page)
ok("0207: actions and codes to copy are words, not buttons", "readonly property var offers:" in page and '"Copy " + c' in page and re.search(r'(?<![A-Za-z])Button \{', page) is None)
ok("0207: C twice within 3 s clears all, the rows go red, Esc keeps them", "root.clearArmed = true" in page and "interval: 3000" in page and "armed: root.clearArmed" in page and '"Press C again to clear all"' in page)
ok("0207: what just happened is said on the summary", 'summary.say("Closed")' in page and 'summary.say("Cleared " + n)' in page)
ok("0207: the keyboard never falls off the panel when a row goes", "function refind()" in page and "Qt.callLater(" in page and "root.refind();" in page)
ok("0207: the keys at the foot name the chosen row's effect", "readonly property var hints:" in page and "hints: root.hints" in page and '["Del", "Close"]' in page)
ok("0207: nothing moves sideways from a notification", "Keys.onLeftPressed: event => event.accepted = true" in page)
PY
)

echo "shell notifications: $PASS passed, $FAIL failed"
((FAIL == 0))
