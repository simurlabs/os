#!/usr/bin/env bash
# An external screen's brightness over DDC/CI (ADR 0314), read from the
# files (the protocol and the bus lookup are tested in
# crates/simurvan-status/src/ddc.rs):
#  - ddcutil is in the base set (BASE_TOOLS, until the aarch64 lock carries
#    it);
#  - i2c-dev is loaded at boot, so a screen's bus has its /dev/i2c-N;
#  - the person at the seat gets a display controller's I2C buses only
#    (uaccess on a PCI device of class 03), never a SMBus;
#  - `simurvan monitors brightness` asks the connector's own bus, never
#    `--display` or a scan (`detect`);
#  - the record and the index have it, CI runs this test.
set -uo pipefail
ROOT=${DDC_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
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
def lines(text):
    return [l.strip() for l in text.splitlines() if l.strip() and not l.strip().startswith("#")]

tools = rd("crates/simurvan-system/src/baseline.rs").split("pub const BASE_TOOLS")[1].split("];")[0]
ok("ddcutil is in the base set (BASE_TOOLS)", '"ddcutil"' in tools)
ok("  … and not in base.txt until the aarch64 lock carries it", "ddcutil" not in lines(rd("installer/packages/base.txt")))

ok("i2c-dev is loaded at boot", lines(rd("system/usr/lib/modules-load.d/simurvan-ddc.conf")) == ["i2c-dev"])

rules = lines(rd("system/usr/lib/udev/rules.d/70-simurvan-ddc.rules"))
ok("one udev rule", len(rules) == 1)
rule = rules[0] if rules else ""
keys = dict(re.findall(r'([A-Z]+(?:\{[a-z]+\})?)(?:==|\+=)"([^"]*)"', rule))
ok("it is for I2C character devices only", keys.get("SUBSYSTEM") == "i2c-dev" and keys.get("KERNEL") == "i2c-[0-9]*")
ok("only under a display controller (PCI class 03)", keys.get("SUBSYSTEMS") == "pci" and keys.get("ATTRS{class}") == "0x03*")
ok("it hands the bus to the seat (uaccess), nothing wider", keys.get("TAG") == "uaccess" and "MODE" not in rule and "GROUP" not in rule and "OWNER" not in rule)
ok("it is ordered before the seat's ACLs (73-seat-late)", os.path.basename("70-simurvan-ddc.rules") < "73-seat-late.rules")
# The class match is a glob udev compares with fnmatch: a SMBus (0x0c0500)
# and the Thunderbolt or USB controllers never match it.
import fnmatch
ok("a GPU's class matches, a SMBus never does",
   all(fnmatch.fnmatchcase(c, "0x03*") for c in ("0x030000", "0x030200", "0x038000"))
   and not any(fnmatch.fnmatchcase(c, "0x03*") for c in ("0x0c0500", "0x0c0330", "0x088000", "0x060400")))

src = rd("crates/simurvan-status/src/ddc.rs")
ok("ddcutil is asked on one bus, by number", '"--bus", &bus, "--brief"' in src)
ok("  … never by display number, model or a scan", not re.search(r'"(--display|--model|--mfg|--sn|detect|--edid)"', src))
ok("  … and with a deadline", "host.runner.run(\"ddcutil\", &all, None, DDC_TIMEOUT)" in src)
ok("the bus is the connector's own ddc link", '.join("ddc")' in src and 'strip_prefix("i2c-")' in src)
main = rd("crates/simurvan-cli/src/main.rs")
ok("simurvan monitors brightness OUTPUT [VALUE]", "MonitorsCmd::Brightness { output, value }" in main and "shell_cmds::screen_brightness(&output, value.as_deref())" in main)

ok("the package ships the rule and the module list",
   "/usr/lib/udev/rules.d/70-simurvan-ddc.rules" in rd("tests/package_test.sh")
   and "/usr/lib/modules-load.d/simurvan-ddc.conf" in rd("tests/package_test.sh"))
adr = rd("docs/adr/0314-an-external-screens-brightness-over-ddc.md")
ok("ADR 0314 is there, proposed", "Status: proposed" in adr)
ok("the ADR index has it", "0314-an-external-screens-brightness-over-ddc.md" in rd("docs/adr/README.md"))
ok("the changelog has it", "ADR 0314)" in rd("CHANGELOG.md"))
ok("CI runs this test (a host file of tests/run)", "\n# simurvan:lane " not in rd("tests/ddc_test.sh"))

print(f"ddc: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
