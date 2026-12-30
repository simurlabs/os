#!/usr/bin/env bash
# simurvan:lane arch
# Every QML file of the shell parses (qmlformat). qmllint alone is not
# enough: it cannot resolve the qs.* imports, and still exits 0 when they
# fail. Then the shell is started with no display and its log printed, for
# information only: it fails nothing until the expected offscreen messages
# are known.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
QF=/usr/lib/qt6/bin/qmlformat
[[ -x $QF ]] || { echo "FAIL no qmlformat at $QF (qt6-declarative)"; exit 1; }
fail=0 n=0
while IFS= read -r -d '' f; do
    n=$((n + 1))
    "$QF" "$f" >/dev/null || { echo "FAIL parse error: ${f#"$ROOT"/}"; fail=1; }
done < <(find "$ROOT/shell" -name '*.qml' -print0)
((n > 50)) || { echo "FAIL only $n QML files found"; fail=1; }
((fail)) || echo "ok   all $n QML files parse"
if command -v qs >/dev/null; then
    log=$(mktemp)
    (cd "$ROOT" && QT_QPA_PLATFORM=offscreen timeout 10 qs -p shell --no-duplicate >"$log" 2>&1) || true
    echo "--- the shell started offscreen (information only) ---"
    cat "$log"
    if grep -Eiq 'failed to load|is not a type|not installed|ReferenceError|TypeError' "$log"; then
        echo "note: the offscreen start logged load errors (not a failure yet)"
    fi
    rm -f -- "$log"
fi
exit "$fail"
