#!/usr/bin/env bash
# ADR 0393: when memory runs short, an app is stopped, never the desktop.
#  - systemd-oomd is enabled (baseline.conf) and set: swap 90% used under
#    -.slice, or memory pressure over 50% for 10 s in the person's
#    app.slice, stops the cgroup under most strain;
#  - the login session (Hyprland and the shell) is reclaimed last
#    (memory.low 512 MB, passed down through user.slice and
#    user-UID.slice) and avoided by systemd-oomd;
#  - every app the menu or a key starts runs in a scope of its own under
#    app.slice: the menu through simurvan defaults launch, the keys
#    through bin/open-app (and simurvan defaults open), never twice.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
PASS=0 FAIL=0
ok() { # ok NAME CMD...
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
S=$ROOT/system/usr/lib/systemd
# has FILE SECTION KEY VALUE: FILE's [SECTION] sets KEY=VALUE, once.
has() {
    python3 - "$@" <<'PY'
import configparser, sys
f, sec, key, val = sys.argv[1:]
c = configparser.ConfigParser(interpolation=None, strict=True)
c.optionxform = str
c.read(f)
sys.exit(0 if c.has_section(sec) and c[sec].get(key) == val else 1)
PY
}
ok "systemd-oomd is enabled on every machine" grep -qx 'enable systemd-oomd.service' "$ROOT/system/usr/share/simurvan/baseline.conf"
ok "oomd: swap 90% used" has "$S/oomd.conf.d/simurvan.conf" OOM SwapUsedLimit 90%
ok "oomd: pressure over 50%" has "$S/oomd.conf.d/simurvan.conf" OOM DefaultMemoryPressureLimit 50%
ok "oomd: for 10 s (ADR 0395)" has "$S/oomd.conf.d/simurvan.conf" OOM DefaultMemoryPressureDurationSec 10s
ok "the whole machine's swap is watched" has "$S/system/-.slice.d/simurvan-oomd.conf" Slice ManagedOOMSwap kill
ok "the person's apps are watched for pressure" has "$S/user/app.slice.d/simurvan-oomd.conf" Slice ManagedOOMMemoryPressure kill
ok "at 50%" has "$S/user/app.slice.d/simurvan-oomd.conf" Slice ManagedOOMMemoryPressureLimit 50%
SC=$S/system/session-.scope.d/simurvan-memory.conf
ok "the session keeps 1 GB whatever the pressure (ADR 0395)" has "$SC" Scope MemoryMin 1G
# ADR 0406: no soft floor. cgroup v2 as systemd mounts it
# (memory_recursiveprot) hands the part of a parent's protection its
# session does not use to the session's siblings: the person's apps. A
# 2 GB MemoryLow over a session of about 500 MB gave a runaway app some
# 1.5 GB of protection over the machine's own services (bench run
# 53074493795: the prober's p95 102 ms with it, 70 ms without).
ok "no soft floor on the session (ADR 0406)" bash -c "! grep -q '^MemoryLow' '$SC'"
ok "none of it goes to swap" has "$SC" Scope MemorySwapMax 0
ok "five times an app's CPU share" has "$SC" Scope CPUWeight 500
ok "and of the disk" has "$SC" Scope IOWeight 500
ok "and systemd-oomd avoids it" has "$SC" Scope ManagedOOMPreference avoid
for p in user-.slice user.slice; do
    ok "$p passes the session's floor down" has "$S/system/$p.d/simurvan-memory.conf" Slice MemoryMin 1G
    ok "$p hands no soft floor to the apps (ADR 0406)" bash -c "! grep -q '^MemoryLow' '$S/system/$p.d/simurvan-memory.conf'"
done
ok "the multi-gen LRU keeps the last second's working set (ADR 0395)" grep -qxF 'w- /sys/kernel/mm/lru_gen/min_ttl_ms - - - - 1000' "$ROOT/system/usr/lib/tmpfiles.d/simurvan-mglru.conf"
ok "no MemoryLow anywhere in the system's units (ADR 0406)" bash -c "! grep -rq '^MemoryLow' '$S'"
ok "the record is written and indexed (ADR 0406)" bash -c "[[ -f '$ROOT/docs/adr/0406-no-floor-the-session-does-not-fill.md' ]] && grep -qF '0406-no-floor-the-session-does-not-fill.md' '$ROOT/docs/adr/README.md'"
# Only the session is protected: no app or service unit is avoided.
ok "nothing else is avoided by systemd-oomd" bash -c "[[ \$(grep -rl 'ManagedOOMPreference' '$S') == '$S/system/session-.scope.d/simurvan-memory.conf' ]]"

# The menu: every app through simurvan defaults launch.
menu=$ROOT/shell/services/Menu.qml
ok "the menu starts every app through simurvan defaults launch" grep -qF 'if (kind === "app") Quickshell.execDetached(["simurvan", "defaults", "launch", it.entry.id]);' "$menu"
ok "and never with the shell's own start" bash -c "! grep -q 'entry.execute()' '$menu'"

# The keys: bin/open-app, with stand-ins for systemd-run and the app.
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/bin" "$work/run/systemd"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" >"%s/systemd-run.args"\n' "$work" >"$work/bin/systemd-run"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" >"%s/app.args"\n' "$work" >"$work/bin/my-app"
chmod +x "$work/bin/systemd-run" "$work/bin/my-app"
printf '0::/user.slice/user-1000.slice/session-2.scope\n' >"$work/cgroup.session"
printf '0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-simurvan-x-1.scope\n' >"$work/cgroup.app"
open_app() { # open_app CGROUP-FILE ARGS...
    local cg=$1
    shift
    rm -f "$work"/*.args
    env PATH="$work/bin:/usr/bin:/bin" XDG_RUNTIME_DIR="$work/run" SIMURVAN_CGROUP_FILE="$cg" \
        bash "$ROOT/system/usr/share/simurvan/bin/open-app" "$@"
}
: >"$work/run/systemd/private"
open_app "$work/cgroup.session" my-app --new-window
ok "a key's app starts in a scope under app.slice" bash -c "head -n 7 '$work/systemd-run.args' | tr '\n' ' ' | grep -qx -- '--user --scope --slice=app.slice --collect --quiet --unit=app-simurvan-my-app-[0-9]* -- '"
ok "with its own command after --" bash -c "[[ \$(tail -n 2 '$work/systemd-run.args' | tr '\n' ' ') == 'my-app --new-window ' ]]"
open_app "$work/cgroup.app" my-app --new-window
ok "never a second scope (already in app.slice)" bash -c "[[ ! -e '$work/systemd-run.args' && \$(tr '\n' ' ' <'$work/app.args') == '--new-window ' ]]"
rm -f "$work/run/systemd/private"
open_app "$work/cgroup.session" my-app
ok "no service manager: the app starts as it is" bash -c "[[ ! -e '$work/systemd-run.args' && -e '$work/app.args' ]]"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
