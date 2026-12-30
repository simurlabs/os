#!/usr/bin/env bash
# Drives plugged in (ADR 0316), read from the files; the decision is
# tested in crates/simurvan-cli/src/drives.rs and the whole watcher
# against a stand-in UDisks2 in crates/simurvan-cli/tests/drives_bus.rs:
#  - udisks2 is in the base set (BASE_TOOLS, until the aarch64 lock
#    carries it);
#  - the shell runs `simurvan drives watch` from its start and starts it
#    again when it ends;
#  - a passphrase goes to the watcher on stdin only, a line whole, and is
#    never kept, logged or put on a command line;
#  - the watcher mounts only what UDisks2 marks HintAuto, never a
#    HintIgnore or HintSystem block, asks once per drive, and listens
#    before it looks;
#  - the record and the index have it, CI runs this test.
set -uo pipefail
ROOT=${DRIVES_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import os, re, sys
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

tools = rd("crates/simurvan-system/src/baseline.rs").split("pub const BASE_TOOLS")[1].split("];")[0] if "pub const BASE_TOOLS" in rd("crates/simurvan-system/src/baseline.rs") else ""
ok("udisks2 is in the base set (BASE_TOOLS)", '"udisks2"' in tools)

main = rd("crates/simurvan-cli/src/main.rs")
ok("simurvan drives watch", "Drives(DrivesCmd)" in main and "Command::Drives(DrivesCmd::Watch) => drives::run()" in main)

rs = rd("crates/simurvan-cli/src/drives.rs")
dec = rs.split("pub fn decide")[1].split("\n}\n")[0] if "pub fn decide" in rs else ""
ok("only HintAuto, never HintIgnore or HintSystem", "!hints.auto || hints.ignore || hints.system || own_system" in dec)
ok("a cleartext device by its encrypted drive's hints", 'get_path(b, "CryptoBackingDevice")' in rs and "Some(b) => read_block(conn, b)" in rs)
ok("mounted and unlocked without a polkit prompt of their own", rs.count('opts.insert("auth.no_user_interaction", true.into());') == 2)
ok("a refusal that could be granted is tried again, 25 times 200 ms", "NotAuthorizedCanObtain" in rs and "for i in 0..25" in rs and "Duration::from_millis(200)" in rs)
run = rs.split("pub fn run()")[1] if "pub fn run()" in rs else ""
ok("it listens before it looks: the stream first, then the scan", 0 <= run.find("MessageIterator::for_match_rule(") < run.find("tx.send(Work::Scan(now))"))
ok("one worker calls UDisks2; the threads that read signals, owners and answers only hand them on", "for w in rx {" in rs and "event(conn, &msg, &mut qs);" in rs.split("Work::Signal(msg) => {")[1][:400] and "Work::Answer(a) => answer(conn, a, &mut qs)" in rs and "tx.send(Work::Signal(msg))" in run)
ok("a call UDisks2 never answers ends (method timeout)", run.count(".method_timeout(timeout)") == 2)
ok("the bus closing ends the watcher, so the shell starts it again", run.count("let _ = tx.send(Work::Closed);") == 2 and "Work::Closed => {" in run and "return ExitCode::from(3);" in run.split("Work::Closed => {")[1][:200])
ok("a drive is asked about once until answered, nor once opened here", "if self.opened.contains(path) || self.open.values().any(|(p, _)| p == path)" in rs)
ok("a drive pulled out takes its questions (InterfacesRemoved), UDisks2 coming back is looked at whole", 'Some("InterfacesRemoved")' in rs and 'Some("InterfacesAdded")' in rs and "qs.forget(path.as_str())" in rs and '.interface("org.freedesktop.DBus.ObjectManager")' in rs and "receive_name_owner_changed_with_args(&[(0, DEST)])" in rs and "scan(conn, &mut qs);" in rs.split("Work::Scan(o) => {")[1][:220] and "qs.reset();" in rs)
ok("Mount and Unlock both tried again while UDisks2 could allow", rs.split("#[cfg(test)]")[0].count("with_retry(") == 2)
ok("a cleartext device's own system mark does not count, its drive's does", "let own_system = block.system && block.backing.is_none();" in rs)
# No json! sent out carries the passphrase, however the call is laid out
# (CodeRabbit on #373): the check is tried on a compact and a multiline
# line that would print it, and on lines that do not.
leak = re.compile(r"out\(\s*&\s*json!\s*\([^;]*?\bpass(?:phrase)?\b")
ok("  … the check catches a passphrase printed, compact or laid out",
   all(leak.search(x) for x in ['out(&json!({"p": pass}));', 'out(\n    &json!({\n        "passphrase": pass,\n    }),\n);', 'out( & json! ( {"x": passphrase} ) );'])
   and not any(leak.search(x) for x in ['out(&json!({"device": block.device}));\nlet pass = 1;', 'out(&json!({"passes": 1}));']))
ok("the passphrase is never printed: no out() line carries it", rs != "" and not leak.search(rs))
ok("the passphrase is dropped after the call that uses it", "drop(pass);" in rs)

qml = rd("shell/services/Drives.qml")
timer = re.search(r"Timer \{\s*id: again\b(.*?)\n    \}", qml, re.S)
trig = re.search(r"onTriggered: \{(.*?)\}", timer.group(1), re.S) if timer else None
ok("the shell runs the watcher, again when it ends (the timer's handler starts it)", 'command: ["simurvan", "drives", "watch"]' in qml and "stdinEnabled: true" in qml and re.search(r"onExited: \{[^}]*again\.start\(\);", qml) is not None and trig is not None and "proc.running = true;" in trig.group(1))
ok("  … from the shell's start", "Drives.ready;" in rd("shell/shell.qml"))
ok("a passphrase goes on stdin as `<id> unlock <passphrase>`, refused with a line's end in it", 'proc.write(id + " unlock " + p + "\\n");' in qml and 'p.indexOf("\\n") >= 0' in qml)
ok("a question taken away takes its prompt away (cancel, 0 for all)", "m.cancel !== undefined" in qml and "root.asks.filter(a => a.id !== m.cancel)" in qml)
ok("  … and is not kept: asks hold id, device, label, name, size and again only (ADR 0318)", re.search(r"asks = root\.asks\.concat\(\[\{\s*id: m\.id,\s*device: m\.device,\s*label: m\.label,\s*name: m\.name \|\| \"\",\s*size: Number\(m\.size\) \|\| 0,\s*again: m\.again === true\s*\}\]\)", qml) is not None and "passphrase" not in qml.split("function take")[1])
ok("  … nor logged", "console." not in qml)

ok("the stand-in UDisks2 test is there", "fn drives_are_mounted_and_unlocked_through_the_person" in rd("crates/simurvan-cli/tests/drives_bus.rs"))
ok("CLI.md has the command and its answers", "`simurvan drives watch`" in rd("docs/CLI.md") and "`<id> unlock <passphrase>`" in rd("docs/CLI.md"))
adr = rd("docs/adr/0316-drives-plugged-in-are-mounted.md")
ok("ADR 0316 is there, proposed", "Status: proposed" in adr)
ok("the ADR index has it", "0316-drives-plugged-in-are-mounted.md" in rd("docs/adr/README.md"))
ok("the changelog has it", "ADR 0316)" in rd("CHANGELOG.md"))
ok("only the owner's signals count (from_owner, the owner set by each scan)", "h.sender().map(zbus::names::UniqueName::as_str)" in rs and "owner.as_deref()" in rs and "new_owner(&mut owner, o, &mut qs)" in rs and "owner = None;" in rs)
# Greptile and CodeRabbit on #373: the first scan is queued before the
# owner changes are forwarded, so it never overwrites a newer owner.
ok("the first scan is queued before any owner change is forwarded", 0 <= run.find("tx.send(Work::Scan(now))") < run.find("for change in owners {"))
ok("an answer, a mount retry and an unlock retry go only to the drive meant (same_drive)", "if !same_drive(&block, read_block(conn, &path).as_ref())" in rs and rs.count("let still = || same_drive(block, read_block(conn, path).as_ref());") == 2)
ok("CI runs this test (a host file of tests/run)", "\n# simurvan:lane " not in rd("tests/drives_test.sh"))

# ADR 0318: the card a locked drive asks on.
card = rd("shell/bar/DriveAsk.qml")
shellq = rd("shell/shell.qml")
ok("ADR 0318: the shell draws the card on every screen, the one in use shows it", "DriveAsk {}" in shellq and "Hyprland.focusedMonitor.name === modelData.name" in card and "Drives.asks[0]" in card)
ok("ADR 0318: the card takes the keyboard only once it is clicked", "WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand" in card and "Exclusive" not in card)
ok("ADR 0318: the passphrase field is emptied when sent and when the question changes", card.count('pass.text = "";') >= 3 and "onAskChanged:" in card)
ok("ADR 0318: answers go through Drives, Enter and Esc", "Drives.unlock(id, p)" in card and "Drives.leave(id)" in card and "onAccepted: win.unlock(-1)" in card and "Keys.onEscapePressed: win.leave(-1)" in card)
ok("ADR 0318: the ask's name, size and again are kept", "name: m.name" in rd("shell/services/Drives.qml") and "size: Number(m.size)" in rd("shell/services/Drives.qml") and "again: m.again === true" in rd("shell/services/Drives.qml"))
ok("ADR 0318: the watcher says them, read from the one look", '"name": block.name, "size": block.size, "again": again' in rs and "with_drive(b, ifaces, &all)" in rs and "Tried::Refused => handle(conn, &path, qs, Some(&block))" in rs and "let again = asks_again(refused_by, &block);" in rs and "zbus::Error::MethodError(name, _, _) if name.as_str() == REFUSED" in rs)

print(f"drives: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
