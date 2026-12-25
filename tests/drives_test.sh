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
ok("only HintAuto, never HintIgnore or HintSystem", "!hints.auto || hints.ignore || hints.system || block.system" in dec)
ok("a cleartext device by its encrypted drive's hints", 'get_path(b, "CryptoBackingDevice")' in rs and "Some(b) => read_block(conn, b)" in rs)
ok("mounted and unlocked without a polkit prompt of their own", rs.count('opts.insert("auth.no_user_interaction", true.into());') == 2)
ok("a refusal that could be granted is tried again, 25 times 200 ms", "NotAuthorizedCanObtain" in rs and "for _ in 0..25" in rs and "Duration::from_millis(200)" in rs)
run = rs.split("pub fn run()")[1] if "pub fn run()" in rs else ""
ok("it listens before it looks: the stream first, then the scan", 0 <= run.find("receive_interfaces_added()") < run.find("get_managed_objects()"))
ok("a drive is asked about once until answered", "if self.open.values().any(|(p, _)| p == path)" in rs)
ok("the passphrase is never printed: no out() line carries it", not re.search(r'out\(&json!\([^;]*pass', rs))
ok("the passphrase is dropped after the call that uses it", "drop(pass);" in rs)

qml = rd("shell/services/Drives.qml")
ok("the shell runs the watcher, again when it ends", 'command: ["simurvan", "drives", "watch"]' in qml and "stdinEnabled: true" in qml and "again.start();" in qml)
ok("  … from the shell's start", "Drives.ready;" in rd("shell/shell.qml"))
ok("a passphrase goes on stdin, refused with a line's end in it", 'proc.write(id + " " + p + "\\n");' in qml and 'p.indexOf("\\n") >= 0' in qml)
ok("  … and is not kept: asks hold id, device and label only", re.search(r"asks = root\.asks\.concat\(\[\{\s*id: m\.id,\s*device: m\.device,\s*label: m\.label\s*\}\]\)", qml) is not None and "passphrase" not in qml.split("function take")[1])
ok("  … nor logged", "console." not in qml)

ok("the stand-in UDisks2 test is there", "fn drives_are_mounted_and_unlocked_through_the_person" in rd("crates/simurvan-cli/tests/drives_bus.rs"))
ok("CLI.md has the command", "`simurvan drives watch`" in rd("docs/CLI.md"))
adr = rd("docs/adr/0316-drives-plugged-in-are-mounted.md")
ok("ADR 0316 is there, proposed", "Status: proposed" in adr)
ok("the ADR index has it", "0316-drives-plugged-in-are-mounted.md" in rd("docs/adr/README.md"))
ok("the changelog has it", "ADR 0316)" in rd("CHANGELOG.md"))
ok("CI runs this test", "bash tests/drives_test.sh" in rd(".github/workflows/ci.yml"))

print(f"drives: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
