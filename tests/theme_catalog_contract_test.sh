#!/usr/bin/env bash
# The catalog contract check (tests/ci/theme-catalog-contract.py, ADR
# 0420) reads the catalog's address as source.rs builds it: the hex name
# in catalog_base()'s format string, the name written nowhere in the
# tree. Offline: nothing is fetched.
set -euo pipefail
cd "$(dirname "$0")/.."
PYTHONDONTWRITEBYTECODE=1 python3 - <<'PY'
import importlib.util, re, sys
spec = importlib.util.spec_from_file_location("contract", "tests/ci/theme-catalog-contract.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
url, schema = m.base()
ok = re.fullmatch(r"https://cdn\.themes\.[a-z]+\.org/v1", url) is not None and schema == 1
print(("ok   " if ok else "FAIL ") + "the check reads the address source.rs builds, and its schema")
src = open("crates/simurvan-theme/src/import/source.rs", encoding="utf-8").read()
name = url.split(".")[2]
ok2 = name not in src.lower()
print(("ok   " if ok2 else "FAIL ") + "the name is not written in source.rs")
try:
    m.address('pub const CATALOG_BASE: &str = "https://example.org/v1";')
    ok3 = False
except SystemExit:
    ok3 = True
print(("ok   " if ok3 else "FAIL ") + "an address written out is not taken")
sys.exit(0 if ok and ok2 and ok3 else 1)
PY
