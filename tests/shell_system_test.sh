#!/usr/bin/env bash
# The Update and System groups of the Simurvan menu, About, Time zone, the
# power panel and the bar (ADR 0218), read from the files.
#  - the menu's groups are Update and System; the session is part of System;
#  - every action runs `simurvan system ...` (Rust) or bin/lock; no new
#    script, no shell string built from what a person typed;
#  - Hibernate shows only where logind says so, the firmware setup only on
#    UEFI where the firmware allows it, in the menu and on the power panel;
#  - Power is in the menu and on its key, not on the bar; the bar's Updates
#    cell shows only while updates wait;
#  - updates are checked on their own, quietly, only while online;
#  - the menu has no key-hint footer.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import json, os, re, sys
root = sys.argv[1]
def rd(p):
    try:
        return open(os.path.join(root, p), encoding="utf-8").read()
    except OSError:
        return ""
fails, passed = [], [0]
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)

try:
    doc = json.loads(rd("system/usr/share/simurvan/actions.json"))
except ValueError:
    doc = {"groups": [], "actions": []}
acts = doc.get("actions", [])
by = {a["id"]: a for a in acts}
def group(g):
    return [a["id"] for a in acts if a.get("group") == g]

ok("Update and System are groups; Session is not", [g["id"] for g in doc.get("groups", [])][-2:] == ["update", "system"] and "session" not in [g["id"] for g in doc.get("groups", [])])
ok("Update holds the update, the channel (ADR 0374), earlier systems, firmware, time, password and the restarts, in that order",
   group("update") == ["panel:updates", "menu:channel", "shell:earlier", "panel:firmware", "sys:time-sync", "panel:time", "sys:password",
                       "sys:wifi-restart", "sys:bluetooth-restart", "sys:sound-restart", "sys:shell-restart"])
# ADR 0325: Fingerprint after the health check, shown only with a reader.
ok("System holds About, the health check, Fingerprint and the session, Shut down last",
   group("system") == ["panel:about", "sys:doctor", "shell:fingerprint", "power:lock", "power:suspend", "power:hibernate",
                       "power:logout", "power:reboot", "power:firmware", "power:poweroff"])
ok("the Power panel is not in the menu, only on its key", "group" not in by.get("panel:power", {}) and by.get("panel:power", {}).get("key") == ["SUPER", "CTRL", "Esc"])
ok("Hibernate and the firmware setup say when they show", by.get("power:hibernate", {}).get("when") == "hibernate" and by.get("power:firmware", {}).get("when") == "firmware")
ok("the update is named Simurvan update", by.get("panel:updates", {}).get("title") == "Simurvan update")
ok("Power keeps its key", by.get("panel:power", {}).get("bind") == "CTRL + Escape")

menu = rd("shell/services/Menu.qml")
sysq = rd("shell/services/System.qml")
ok("the menu runs sys: entries through System", 'else if (kind === "sys") System.run(name);' in menu)
ok("Earlier systems opens Updates on its list", 'name === "earlier") { Ui.open("updates"); Updates.loadSnapshots(); }' in menu)
ok("Hibernate locks first, through bin/lock", '["/usr/share/simurvan/bin/lock", "--hibernate"]' in menu)
ok("log out, restart, firmware setup and shut down open the power panel ready", "Ui.powerAsk = name; Ui.open(\"power\");" in menu)
ok("System runs only simurvan system, its words as arguments",
   'actProc.command = arg !== undefined ? ["simurvan", "system", name, String(arg)] : ["simurvan", "system", name];' in sysq
   and "sh -c" not in sysq and "bash" not in sysq and "root.actions.indexOf(name) < 0" in sysq)
ok("the shell's restart is not the shell's own child", 'Quickshell.execDetached(["simurvan", "system", "shell-restart"])' in sysq)
ok("what happened is said in a notification", '"notify-send", "--app-name=Simurvan"' in sysq)
ok("no new script: system-do is gone", not os.path.exists(os.path.join(root, "system/usr/share/simurvan/bin/system-do")))

lock = rd("system/usr/share/simurvan/bin/lock")
ok("bin/lock hibernates once the lock screen is up", "--hibernate)" in lock and 'exec systemctl "$sleep_how"' in lock)

power = rd("shell/panels/power/PowerPage.qml")
ok("the power panel shows Hibernate only where it can", "visible: System.canHibernate" in power and 'k === Qt.Key_H && System.canHibernate' in power)
ok("the power panel shows the firmware setup only where it can, and asks once more",
   "visible: System.canFirmwareSetup" in power and '"Press again to restart into firmware setup"' in power and 'System.run("firmware-setup")' in power)
ok("the power panel opens with the menu's choice ready", "Ui.powerAsk" in power and "disarm.restart()" in power)

ui = rd("shell/services/Ui.qml")
ok("About and Time zone are panels", '"about", "time"' in ui
   and os.path.isfile(os.path.join(root, "shell/panels/about/AboutPage.qml"))
   and os.path.isfile(os.path.join(root, "shell/panels/time/TimePage.qml")))
about = rd("shell/panels/about/AboutPage.qml")
ok("About reads simurvan system about and copies it all", '["simurvan", "system", "about"]' in sysq and '"wl-copy", "--", AboutText.text(root.a)' in about)
tp = rd("shell/panels/time/TimePage.qml")
ok("Time zone sets a zone and the time through simurvan system", 'System.run("timezone", zone)' in tp and 'System.run("time-sync")' in tp and '["simurvan", "system", "time"]' in sysq)

bar = rd("shell/bar/Bar.qml")
ok("Power is not on the bar", 'page: "power"' not in bar)
ok("the bar's Updates cell shows only while updates wait", "visible: Updates.packages.length > 0" in bar and 'page: "updates"' in bar)

up = rd("shell/services/Updates.qml")
ok("updates are checked two minutes after start, then every six hours", "interval: 2 * 60 * 1000" in up and "interval: 6 * 60 * 60 * 1000" in up)
ok("only while the network reaches the internet", '["simurvan", "system", "online"]' in up and "fn online(" in rd("crates/simurvan-cli/src/system_panel.rs"))
ok("a check on its own that fails says nothing", "if (!root.quiet)" in up)

la = rd("shell/launcher/Launcher.qml")
ok("the menu has no key-hint footer", "KeyHints" not in la)

rs = rd("crates/simurvan-cli/src/system_panel.rs")
ok("simurvan system is Rust, tested", "#[cfg(test)]" in rs and rs.count("#[test]") >= 15)
ok("a time zone is set only from the system's own list", 'known.lines().any(|l| l.trim() == zone)' in rs)

print(f"shell system: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
