#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the bash -c checks and the node script
# The shell left alone starts no program (ADR 0332, alpha 3 item 7.3).
#
#  1. The decisions, under node: By hour's theme for a minute
#     (shell/services/AppearanceLogic.js, the same rule as the backend's
#     `theme_at`) and when the backend is asked to swap.
#  2. The sources, read as text: the status watch reads Wi-Fi and the power
#     profile when the bus says they changed; the project's git status is
#     read on events, never on a clock; By hour asks the backend only when a
#     theme is due.
#  3. Live (SHELL_IDLE_LIVE=1 BIN; needs sway, qs, strace, dbus-daemon and
#     git): the real shell in a headless compositor on a bus of its own,
#     with a project open in a git repository, under
#     `strace -f -e trace=execve`. After it has settled, 35 s left alone
#     must start no program at all; any one fails, named.
#
#   tests/shell_idle_test.sh            # 1 and 2
#   SHELL_IDLE_LIVE=1 tests/shell_idle_test.sh target/debug/simurvan
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check NAME CMD...
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
tally() {
    local line
    while IFS= read -r line; do
        case $line in
            "PASS "*) PASS=$((PASS + 1)) ;;
            *) FAIL=$((FAIL + 1)); printf '%s\n' "$line" ;;
        esac
    done
}

L=$ROOT/shell/services/AppearanceLogic.js
A=$ROOT/shell/services/Appearance.qml
P=$ROOT/shell/services/Projects.qml
W=$ROOT/crates/simurvan-cli/src/status_wake.rs
C=$ROOT/crates/simurvan-cli/src/shell_cmds.rs

# ---- 1. The decisions
if command -v node >/dev/null; then
    out=$(node - "$L" <<'JS'

const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8").replace(/^\.pragma library\s*$/m, "");
const ok = (name, cond) => console.log((cond ? "PASS " : "FAIL ") + name);
try {
    const L = new Function(src + "; return { minutes, themeAt, tickDue, retryWait };")();
    ok("a saved time read as the backend reads it", L.minutes("07:30") === 450 && L.minutes("23:59") === 1439 && L.minutes("8:030") === 510 && L.minutes("+8:30") === 510 && L.minutes("7:30") === -1 && L.minutes("24:00") === -1 && L.minutes("07:60") === -1 && L.minutes("") === -1 && L.minutes("ab:cd") === -1);
    ok("8:030 is 08:30 for By hour too, not the 07:00 default", L.themeAt({ by_hour: true, day_from: "8:030", night_from: "19:00" }, 8 * 60) === "night" && L.themeAt({ by_hour: true, day_from: "8:030", night_from: "19:00" }, 8 * 60 + 30) === "porcelain");
    const day = { by_hour: true, theme: "sunset", day_from: "07:00", night_from: "19:00" };
    ok("by day Porcelain, by night Night", L.themeAt(day, 8 * 60) === "porcelain" && L.themeAt(day, 19 * 60) === "night" && L.themeAt(day, 6 * 60 + 59) === "night");
    const late = { by_hour: true, day_from: "22:00", night_from: "06:00" };
    ok("a day across midnight, as the backend's theme_at", L.themeAt(late, 23 * 60) === "porcelain" && L.themeAt(late, 5 * 60) === "porcelain" && L.themeAt(late, 12 * 60) === "night");
    ok("By hour off: the theme chosen, never a swap", L.themeAt({ by_hour: false, theme: "lapis" }, 3) === "lapis" && !L.tickDue({ by_hour: false, theme: "lapis" }, "sunset", 3, "", 0, 0));
    ok("a minute where the theme applied is the one due asks nothing", !L.tickDue(day, "porcelain", 12 * 60, "", 0, 0));
    ok("the minute it is due, asked once", L.tickDue(day, "porcelain", 19 * 60, "", 0, 0) && !L.tickDue(day, "porcelain", 19 * 60 + 1, "night", 1000, 5000));
    ok("a swap that did not take is asked again once its wait has passed", L.tickDue(day, "porcelain", 19 * 60 + 3, "night", 5000, 5000));
    ok("the wait grows: 2 min, then double, up to an hour", L.retryWait(0) === 120000 && L.retryWait(120000) === 240000 && L.retryWait(3000000) === 3600000 && L.retryWait(3600000) === 3600000);
} catch (e) {
    console.log("FAIL the decisions threw: " + e);
}
JS
)
    tally <<<"$out"
else
    check "node is there for the decisions" false
fi

# ---- 2. The sources
check "the status watch listens to the bus before it reads, and reads the helpers only when woken" bash -c 'grep -qF "let mut wake = crate::status_wake::listen();" "$1" && grep -qF "crate::status_wake::helpers_due(" "$1" && grep -qF "wake.is_none()," "$1" && grep -qF "crate::status_wake::wait(&w.rx, interval)" "$1"' _ "$C"
check "a watch leaves with the shell that started it (it writes only on a change)" bash -c 'grep -qF "let parent = std::os::unix::process::parent_id();" "$1" && grep -qF "if std::os::unix::process::parent_id() != parent {" "$1"' _ "$C"
check "a burst is taken until a deadline from its first signal, never until silence" bash -c 'grep -qF "let end = Instant::now() + SETTLE;" "$1" && ! grep -qF "while rx.recv_timeout(SETTLE).is_ok()" "$1"' _ "$W"
check "a part left empty while its daemon is on the bus is tried again, with a growing wait" bash -c 'grep -qF "woken || retry.due(now)," "$1" && grep -qF "retry.after_read(failed, helpers_at);" "$1" && grep -qF "w.owned(crate::status_wake::NETWORK_MANAGER)" "$1"' _ "$C"
check "what wakes it: NetworkManager, both power-profile names, and their owners" bash -c 'grep -qF "\"org.freedesktop.NetworkManager\"" "$1" && grep -qF "\"net.hadess.PowerProfiles\"" "$1" && grep -qF "\"org.freedesktop.UPower.PowerProfiles\"" "$1" && grep -qF "NameOwnerChanged" "$1"' _ "$W"
check "do not disturb is a file read on the fast tick, not a helper" bash -c 'grep -qF "dnd: prefs::dnd(host).ok()," "$1" && ! grep -qF "pub dnd: Option<bool>," <(sed -n "/pub struct Helpers/,/^}/p" "$1")' _ "$ROOT/crates/simurvan-status/src/lib.rs"
check "the project's git status: no repeating timer, read on git's own files (where git says they are, a worktree too) and the desktop's events" bash -c '! grep -qF "repeat: true" "$1" && grep -qF "\"rev-parse\", \"--absolute-git-dir\"" "$1" && grep -qF "root.gitDir + \"/HEAD\"" "$1" && grep -qF "root.gitDir + \"/index\"" "$1" && ! grep -qF "/.git/" "$1" && grep -qF "\"activewindowv2\", \"windowtitlev2\", \"workspacev2\"" "$1" && grep -qF "function refreshGit()" "$1"' _ "$P"
check "a project that is not a repository yet: its folder watched for .git to appear" bash -c 'grep -qF "path: root.current && root.gitDir === \"\" ? root.current.path + \"/.git\" : \"\"" "$1" && grep -qF "onFileChanged: root.findGitDir()" "$1" && grep -qF "root.current.path !== root.gitDirAsked" "$1"' _ "$P"
check "the editor's title says unsaved changes, so editing and saving are events" grep -qF 'o.titlestring = "%t%( %M%) — Neovim"' "$ROOT/system/usr/share/simurvan/nvim/lua/simurvan/options.lua"
check "a swap that did not take is asked again after a growing wait" bash -c 'grep -qF "Logic.tickDue(root.choice, applied, now, root.askedFor, d.getTime(), root.retryAt)" "$1" && grep -qF "Logic.retryWait(root.retryMs)" "$1"' _ "$A"
check "By hour: the minute is worked out in the shell against the theme applied, the backend asked when they differ and once at the start" bash -c 'grep -qF "import \"AppearanceLogic.js\" as Logic" "$1" && grep -qF "const applied = Theme.data.name || \"\";" "$1" && grep -A5 -F "running: root.choice.by_hour === true && Theme.ready" "$1" | grep -qF "triggeredOnStart: true" && ! grep -qF "onTriggered: if (!ticker.running) ticker.running = true" "$1"' _ "$A"
check "the record is written and indexed, and the CHANGELOG says it" bash -c 'ls "$1"/docs/adr/0332-*.md >/dev/null 2>&1 && grep -qF "0332-" "$1/docs/adr/README.md" && grep -qF "ADR 0332" "$1/CHANGELOG.md"' _ "$ROOT"
check "run by CI: a host file of tests/run, the live part in shell_live_test.sh" bash -c '[[ $(bash "$1/tests/run" --lanes-of tests/shell_idle_test.sh) == *host* ]] && grep -qF "env SHELL_IDLE_LIVE=1 bash \"\$ROOT/tests/shell_idle_test.sh\" \"\$BIN\"" "$1/tests/shell_live_test.sh"' _ "$ROOT"

# ---- 3. Live
if [[ ${SHELL_IDLE_LIVE:-0} == 1 ]]; then
    BIN=$(realpath "${SIMURVAN_BIN:-${1:?SHELL_IDLE_LIVE needs the simurvan binary (SIMURVAN_BIN)}}")
    for t in sway qs strace dbus-daemon git; do command -v "$t" >/dev/null || { echo "missing: $t"; exit 1; }; done
    work=$(mktemp -d)
    qs=
    shell=
    sway=
    bus=
    trap 'kill "$shell" "$qs" "$sway" "$bus" 2>/dev/null; rm -rf -- "$work"' EXIT
    export XDG_RUNTIME_DIR=$work/run HOME=$work/home XDG_STATE_HOME=$work/state XDG_CONFIG_HOME=$work/home/.config
    install -d -m700 "$XDG_RUNTIME_DIR"
    mkdir -p "$XDG_CONFIG_HOME/simurvan" "$XDG_STATE_HOME" "$work/bin"
    ln -s "$BIN" "$work/bin/simurvan"
    export PATH=$work/bin:$PATH
    "$BIN" theme render quickshell --theme sunset --output "$XDG_CONFIG_HOME/simurvan/theme.json" || { echo "theme render failed"; exit 1; }
    # A project open with a change in it: the read that used to come every
    # 5 s has something to read.
    # The project is a linked worktree: its `.git` is a file, and git keeps
    # its HEAD and index under the main repository (Greptile on #391).
    git init -q "$work/repo" && git -C "$work/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one &&
        git -C "$work/repo" worktree add -q "$work/proj" -b proj && echo x >"$work/proj/new"
    printf 'schema_version = 1\n\n[[project]]\nname = "proj"\npath = "%s"\n' "$work/proj" >"$XDG_CONFIG_HOME/simurvan/system.toml"
    check "the project is there for the shell to open" bash -c '"$1" project list | grep -qF "\"name\":\"proj\""' _ "$BIN"
    # A bus of its own, standing for the system bus: the watchers listen
    # there instead of giving up, as on a machine (none of the daemons are
    # on it, as on a machine without them).
    dbus-daemon --session --nofork --print-address=4 4>"$work/bus.addr" >/dev/null 2>&1 &
    bus=$!
    for _ in $(seq 1 50); do [[ -s $work/bus.addr ]] && break; sleep 0.1; done
    addr=$(head -1 "$work/bus.addr")
    [[ -n $addr ]] || { echo "the bus did not start"; exit 1; }
    export DBUS_SYSTEM_BUS_ADDRESS=$addr SIMURVAN_STATUS_BUS=$addr SIMURVAN_BT_BUS=$addr SIMURVAN_DRIVES_BUS=$addr
    printf 'output HEADLESS-1 resolution 1920x1080\n' >"$work/sway.conf"
    install -m755 "$(command -v sway)" "$work/sway"
    WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 \
        "$work/sway" --unsupported-gpu -c "$work/sway.conf" >"$work/sway.log" 2>&1 &
    sway=$!
    for _ in $(seq 1 50); do
        sock=$(find "$XDG_RUNTIME_DIR" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print -quit)
        [[ -n $sock ]] && break
        sleep 0.2
    done
    [[ -n ${sock:-} ]] || { cat "$work/sway.log"; echo "sway did not start"; exit 1; }
    export WAYLAND_DISPLAY=${sock##*/}
    QT_QPA_PLATFORM=wayland strace -f -qq -ttt -e trace=execve -e signal=none -o "$work/exec.log" \
        qs -p "${SHELL_IDLE_SHELL:-$ROOT/shell}" --no-duplicate >"$work/qs.log" 2>&1 &
    qs=$!
    shell=
    for _ in $(seq 1 50); do
        shell=$(pgrep -P "$qs" | head -1)
        [[ -n $shell ]] && break
        sleep 0.1
    done
    settle=${SHELL_IDLE_SETTLE:-15}
    window=${SHELL_IDLE_WINDOW:-35}
    sleep "$settle"
    from=$(date +%s.%N)
    sleep "$window"
    to=$(date +%s.%N)
    # Not silenced, only woken by what happens: git writing the index (a
    # stage, as a commit or a checkout would) has the shell read it again.
    git -C "$work/proj" add new
    sleep 3
    check "the shell is still running after it was left alone" kill -0 "${shell:-0}"
    check "strace saw the shell start" grep -qF 'execve(' "$work/exec.log"
    # The shell itself, not strace: strace stays until what it traces ends.
    # Its helpers leave with it (they watch their parent and their stdin).
    kill "$shell" 2>/dev/null
    wait "$qs" 2>/dev/null
    # One line per execve: "PID SECONDS execve("/path", ["argv0", ...], ...".
    # A failed exec of a name tried along PATH is still a program asked for.
    started=$(python3 - "$work/exec.log" "$from" "$to" <<'PY'
import re, sys
log, a, b = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
line = re.compile(r'^\d+\s+(\d+\.\d+)\s+execve\("([^"]*)", \[(.*?)\]')
seen = []
for l in open(log, errors="replace"):
    m = line.match(l)
    if m and a <= float(m.group(1)) <= b:
        argv = re.findall(r'"((?:[^"\\]|\\.)*)"', m.group(3))[:3]
        name = " ".join(argv)
        if name not in seen:
            seen.append(name)
print("; ".join(seen))
PY
)
    reread=$(python3 - "$work/exec.log" "$to" <<'PY'
import re, sys
t = float(sys.argv[2])
line = re.compile(r'^\d+\s+(\d+\.\d+)\s+execve\("[^"]*", \[(.*?)\]')
print(sum(1 for l in open(sys.argv[1], errors="replace") if (m := line.match(l)) and float(m.group(1)) > t and '"--no-optional-locks"' in m.group(2)))
PY
)
    check "a stage in the project has the shell read its git status again ($reread)" test "${reread:-0}" -ge 1
    check "left alone for ${window} s after ${settle} s, the shell started nothing${started:+ (started: $started)}" test -z "$started"
fi

echo "shell idle: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
