#!/usr/bin/env bash
# Firmware updates on every machine (ADR 0221, ADR 0068 decision 5), read
# from the files:
#  - fwupd is in the base set (passim comes with it as its dependency);
#  - fwupd's settings share nothing on the local network (P2pPolicy=nothing,
#    read from fwupd 2.1.10's fwupd.conf(5) in the 2026-11-29 snapshot) and
#    install only trusted firmware (OnlyTrusted=true);
#  - the LVFS remote is off until consent, sends no report automatically
#    (AutomaticReports=false, AutomaticSecurityReports=false) and has no
#    ReportURI at all;
#  - both installs copy them into place and mask fwupd-refresh.timer and
#    passim.service; nothing enables either;
#  - `simurvan firmware` reads devices with no network and asks the LVFS
#    only with consent; an update takes a snapshot first and says what
#    cannot be undone;
#  - the Firmware entry is in the Update group, with its panel and key;
#  - doctor says updates are off and how to turn them on.
set -uo pipefail
ROOT=${FIRMWARE_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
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
def lines(text):
    return [l.strip() for l in text.splitlines() if l.strip() and not l.strip().startswith("#")]
def section(text, name):
    out, inside = [], False
    for l in lines(text):
        if l.startswith("["):
            inside = l == "[" + name + "]"
        elif inside:
            out.append(l)
    return out

base = lines(rd("installer/packages/base.txt"))
tools = rd("crates/simurvan-system/src/baseline.rs").split("pub const BASE_TOOLS")[1].split("];")[0]
ok("fwupd is in the base set (BASE_TOOLS)", '"fwupd"' in tools)
ok("fwupd is not an aarch64 root until the lock carries it (ADR 0224)", "fwupd" not in base)
ok("passim is not added on its own: it comes with fwupd, and is masked", "passim" not in base)

conf = rd("system/usr/share/simurvan/fwupd/fwupd.conf")
fw = section(conf, "fwupd")
ok("fwupd shares nothing with the local network (P2pPolicy=nothing)", "P2pPolicy=nothing" in fw)
ok("fwupd installs only firmware signed with a trusted key (OnlyTrusted=true)", "OnlyTrusted=true" in fw)
ok("fwupd.conf names the fwupd it was read from", "fwupd 2.1.10" in conf and "2026-11-29" in conf)

lvfs = rd("system/usr/share/simurvan/fwupd/lvfs.conf")
remote = section(lvfs, "fwupd Remote")
ok("the LVFS remote is off until consent (Enabled=false)", "Enabled=false" in remote and "Enabled=true" not in remote)
ok("no report is sent automatically (AutomaticReports=false)", "AutomaticReports=false" in remote)
ok("no security report is sent automatically (AutomaticSecurityReports=false)", "AutomaticSecurityReports=false" in remote)
ok("the remote has nowhere to send a report (no ReportURI)", not any(l.startswith("ReportURI") for l in remote))
ok("the remote still reads the LVFS's signed list once on",
   "MetadataURI=https://cdn.fwupd.org/downloads/firmware.xml.zst" in remote and "FirmwareBaseURI=https://fwupd.org/downloads" in remote)

inst = rd("installer/install.sh")
steps = rd("crates/simurvan-install-core/src/steps.rs")
# ADR 0222: both installs (and `simurvan update`) apply baseline.conf;
# tests/baseline_test.sh holds install.sh and steps.rs to it.
bl = [l.split("#")[0].split() for l in rd("system/usr/share/simurvan/baseline.conf").splitlines()]
bl = [l for l in bl if l]
ok("fwupd.conf is copied into place, readable by root only",
   ["config", "0640", "/usr/share/simurvan/fwupd/fwupd.conf", "/etc/fwupd/fwupd.conf"] in bl)
ok("the LVFS remote is copied into place",
   ["config", "0644", "/usr/share/simurvan/fwupd/lvfs.conf", "/etc/fwupd/remotes.d/lvfs.conf"] in bl)
ok("fwupd-refresh.timer is masked until consent, passim.service always",
   ["mask-until-consent", "fwupd-refresh.timer"] in bl and ["mask", "passim.service"] in bl)
ok("install.sh applies them", "apply_baseline" in inst and "baseline_lines config" in inst and "baseline_lines mask" in inst)
ok("the ISO's installer applies them",
   "baseline::configs(&baseline)" in steps and "baseline::masked(&baseline, false)" in steps)
ok("nothing enables fwupd-refresh.timer or passim", not any(l[0] == "enable" and l[1] in ("fwupd-refresh.timer", "passim.service") for l in bl))
lib = rd("crates/simurvan-system/src/firmware.rs")
ok("the names the installer uses are fwupd's own",
   'pub const REFRESH_TIMER: &str = "fwupd-refresh.timer";' in lib and 'pub const PASSIM: &str = "passim.service";' in lib
   and 'pub const FWUPD_CONF: &str = "/etc/fwupd/fwupd.conf";' in lib and 'pub const LVFS_CONF: &str = "/etc/fwupd/remotes.d/lvfs.conf";' in lib)
everything = inst + steps + rd("packaging/simurvan/simurvan.install")
ok("nothing enables fwupd-refresh.timer or passim at install",
   not re.search(r"enable[^\n]*(fwupd-refresh|passim)", everything) and '"fwupd-refresh.timer",' not in steps)

ok("reading the devices never refreshes: get-devices, and get-updates only from the metadata fwupd has",
   '"get-devices", "--json", "--no-unreported-check"' in lib and '"--no-metadata-check"' in lib)
ok("the LVFS is asked only with consent", "consent != Consent::Yes || !on" in lib and 'Some("yes") => Consent::Yes' in lib)
ok("consent on enables the timer, off disables and masks it",
   '&["enable", "--now", REFRESH_TIMER]' in lib and '&["disable", "--now", REFRESH_TIMER]' in lib and '&["mask", REFRESH_TIMER]' in lib)
ok("an update takes a snapshot before fwupd writes anything", lib.find("snapper::create_pre") < lib.find('"update",\n            id,') and lib.find("snapper::create_pre") > 0)
ok("an update never restarts the computer by itself and asks nothing", '"--no-reboot-check"' in lib and '"--json",' in lib and "--assume-yes" not in lib)
ok("what cannot be undone is said", "cannot be undone" in lib and "CANNOT_UNDO" in rd("crates/simurvan-cli/src/firmware_panel.rs"))
ok("the consent is asked in words: what is sent, what comes back, and how to turn it off",
   all(w in lib for w in ["asks the LVFS", "What comes back", "turn this off again"]))
for why in ["legacy BIOS", "EFI system partition is not mounted", "Secure Boot is on", "On battery", "Arm computer",
            "fwupd is not installed", "did not answer"]:
    ok(f"a machine that cannot is told why: {why}", why in lib)
ok("simurvan-system's firmware module is tested", lib.count("#[test]") >= 15)
for f in ["laptop-devices", "laptop-updates", "desktop-devices", "bios-devices", "vm-devices", "no-esp-devices"]:
    ok(f"fixture {f}.json is fwupd's JSON", "Devices" in rd(f"crates/simurvan-system/fixtures/fwupd/{f}.json"))

main = rd("crates/simurvan-cli/src/main.rs")
ok("simurvan firmware has status, devices, consent, refresh and update",
   all(x in main for x in ["Firmware(FirmwareCmd)", "FirmwareCmd::Status", "FirmwareCmd::Devices",
                           "FirmwareCmd::Consent", "FirmwareCmd::Refresh", "FirmwareCmd::Update"]))

try:
    acts = json.loads(rd("system/usr/share/simurvan/actions.json")).get("actions", [])
except ValueError:
    acts = []
by = {a["id"]: a for a in acts}
fwa = by.get("panel:firmware", {})
ok("Firmware is in the Update group, after the channel (ADR 0374) and Earlier systems",
   fwa.get("group") == "update" and [a["id"] for a in acts if a.get("group") == "update"][:4] == ["panel:updates", "menu:channel", "shell:earlier", "panel:firmware"])
ok("Firmware has its key", fwa.get("bind") == "CTRL + F" and fwa.get("do") == "shell:toggle firmware")
ui = rd("shell/services/Ui.qml")
ok("Firmware is a panel", '"firmware"' in re.search(r"readonly property var pages: \[([^\]]*)\]", ui).group(1) if ui else False)
svc = rd("shell/services/Firmware.qml")
page = rd("shell/panels/firmware/FirmwarePage.qml")
ok("the shell reads simurvan firmware status", '["simurvan", "firmware", "status"]' in svc)
ok("consent and updates go through pkexec; reading does not",
   '["pkexec", "simurvan", "firmware", "consent", yes ? "on" : "off"]' in svc
   and '["pkexec", "simurvan", "firmware", "update", String(id), "--yes"]' in svc
   and '["simurvan", "firmware", "refresh"]' in svc)
ok("only a device id reaches the update", "/^[0-9a-fA-F]{40}$/.test(String(id))" in svc)
ok("no shell string is built", "sh -c" not in svc and "bash" not in svc)
ok("the panel shows the consent words, devices, versions and why",
   "root.s.consent_words" in page and "Firmware.devices" in page and "modelData.version" in page and "modelData.why" in page)
ok("an update asks once more and says what cannot be undone", "Press again to update" in page and "root.s.cannot_undo" in page)

doc = rd("crates/simurvan-doctor/src/lib.rs")
ok("doctor says updates are off and how to turn them on",
   "firmware updates are off" in doc and "pkexec simurvan firmware consent on" in doc and "check_firmware(host)" in doc)

adr = rd("docs/adr/0221-firmware-updates-on-every-machine.md")
ok("ADR 0221 is there, proposed", "Status: proposed" in adr or "**Status:** proposed" in adr or "Status**: proposed" in adr)
ok("the ADR index has it", "0221-firmware-updates-on-every-machine.md" in rd("docs/adr/README.md"))
ok("the changelog has it", "### Added (Firmware updates; ADR 0221)" in rd("CHANGELOG.md"))
ok("CI runs this test (a host file of tests/run)", "\n# simurvan:lane " not in rd("tests/firmware_test.sh"))

print(f"firmware: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
