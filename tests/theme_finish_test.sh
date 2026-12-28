#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the stand-ins and the node script
# ADR 0357: themes finished end to end.
#   1. The lock's guard (bin/lock, stand-ins for hyprlock and simurvan):
#      $XDG_RUNTIME_DIR/simurvan/lock-state says "locked" while the lock
#      screen runs and "open" after it, written by rename; the still is
#      asked for before the lock screen starts, bounded, and a slow or
#      missing simurvan never holds the lock up or fails it.
#   2. The moving wallpaper stops when the session locks: Motion.qml reads
#      lock-state through a file watch (no process, no clock) into
#      locked_or_idle; MotionLogic.lockedFrom under node.
#   3. Through the binary (SIMURVAN_BIN, when built): `theme still` makes
#      one whole PNG at a stable path and makes it again only when its
#      source changed; `theme apply` points the lock screen at it; `theme
#      install` and `theme new --from` carry films and refuse bad ones;
#      `theme check` proves films gapless with ffmpeg (films made here),
#      says "skipped: ffmpeg not installed" without it, and fails a jump.
#   4. The wiring: CI runs this with ffmpeg; the package names ffmpeg.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
LOCK=$ROOT/system/usr/share/simurvan/bin/lock
MOTION=$ROOT/shell/services/Motion.qml
LOGIC=$ROOT/shell/services/MotionLogic.js
BIN=${SIMURVAN_BIN:-$ROOT/target/debug/simurvan}
PASS=0 FAIL=0 SKIP=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
skip() { SKIP=$((SKIP + 1)); printf 'SKIP %s\n' "$*"; }
has() { grep -qF -- "$2" <<<"$1"; }

TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT

# ---- 1. The lock's guard ----------------------------------------------
run=$TMP/run
bin=$TMP/bin
mkdir -p "$run" "$bin"
export WORK=$TMP
# hyprlock: records the lock state it sees, then ends 0 (unlocked).
cat >"$bin/hyprlock" <<'S'
#!/usr/bin/env bash
cat "$XDG_RUNTIME_DIR/simurvan/lock-state" >>"$WORK/seen"
echo "hyprlock $*" >>"$WORK/calls"
S
cat >"$bin/simurvan" <<'S'
#!/usr/bin/env bash
echo "simurvan $*" >>"$WORK/calls"
[[ -n ${SLOW:-} ]] && sleep 5
exit 0
S
for c in hyprctl notify-send logger; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"$bin/$c"
done
chmod +x "$bin"/*
guard() { # guard [env...]: one run of `lock --guard`
    env "$@" PATH="$bin:$PATH" XDG_RUNTIME_DIR="$run" SIMURVAN_HYPRLOCK=hyprlock \
        SIMURVAN_LOCK_FINGERPRINT_BIN=/nonexistent SIMURVAN_MACHINE_TXT=/nonexistent \
        SIMURVAN_HYPRLOCK_CONF=/nonexistent bash "$LOCK" --guard
}
# guard_bg: one run of `lock --guard` in the background; $! is the guard
# itself (env execs bash), so it is ended by its own PID, never by a name
# another process could share (CodeRabbit on #416).
guard_bg() {
    env PATH="$bin:$PATH" XDG_RUNTIME_DIR="$run" SIMURVAN_HYPRLOCK=hyprlock \
        SIMURVAN_LOCK_FINGERPRINT_BIN=/nonexistent SIMURVAN_MACHINE_TXT=/nonexistent \
        SIMURVAN_HYPRLOCK_CONF=/nonexistent bash "$LOCK" --guard &
}
rm -f "$TMP/seen" "$TMP/calls"
guard
check "the lock screen runs while lock-state says locked" grep -qx locked "$TMP/seen"
check "lock-state says open once the lock screen ends" grep -qx open "$run/simurvan/lock-state"
check "no temporary lock-state is left" test ! -e "$run/simurvan/lock-state.tmp"
check "the still is asked for before the lock screen" \
    bash -c 'grep -n . "$1" | head -1 | grep -q "simurvan theme still --quiet"' _ "$TMP/calls"
rm -f "$TMP/calls"
start=$(date +%s)
guard SLOW=1 SIMURVAN_LOCK_STILL_WAIT=1
took=$(($(date +%s) - start))
check "a slow still never holds the lock screen up (took ${took}s)" test "$took" -le 3
check "the lock screen starts after a slow still" grep -q '^hyprlock' "$TMP/calls"
# review on #416: a still that ignores TERM is killed, never waited on.
cat >"$bin/stubborn" <<'S'
#!/usr/bin/env bash
trap '' TERM
sleep 15 &
echo "$!" >"$WORK/stubborn-sleep.pid"
wait "$!"
S
chmod +x "$bin/stubborn"
rm -f "$TMP/calls"
start=$(date +%s)
guard SIMURVAN_LOCK_STILL_CMD=stubborn SIMURVAN_LOCK_STILL_WAIT=0.2
took=$(($(date +%s) - start))
check "a still that ignores TERM is killed (took ${took}s)" test "$took" -le 3
check "and the lock screen starts" grep -q '^hyprlock' "$TMP/calls"
# review on #416: the cleanup is set before locked is said.
check "the EXIT trap is set before lock-state says locked" bash -c '
    t=$(grep -n "trap .mark open. EXIT" "$1" | cut -d: -f1)
    m=$(grep -n "^    mark locked" "$1" | cut -d: -f1)
    [[ -n $t && -n $m && $t -lt $m ]]' _ "$LOCK"
rm -f "$TMP/calls"
guard SIMURVAN_LOCK_STILL_CMD=/nonexistent/simurvan
check "no simurvan: the lock screen still starts" grep -q '^hyprlock' "$TMP/calls"
# What the killed still left running (its sleep) never held the guard's
# lock: the lock above started while it still ran.
[[ -s $TMP/stubborn-sleep.pid ]] && kill "$(cat "$TMP/stubborn-sleep.pid")" 2>/dev/null || true
# Ended by a signal (the session's end): open again.
cat >"$bin/hyprlock" <<'S'
#!/usr/bin/env bash
echo "$$" >"$WORK/hyprlock.pid"
cat "$XDG_RUNTIME_DIR/simurvan/lock-state" >>"$WORK/seen"
exec sleep 30
S
guard_bg
gpid=$!
for _ in $(seq 50); do [[ -s $TMP/seen ]] && grep -qx locked "$run/simurvan/lock-state" && break; sleep 0.1; done
kill -TERM "$gpid" 2>/dev/null
wait "$gpid" 2>/dev/null
check "lock-state says open after the guard is ended by a signal" grep -qx open "$run/simurvan/lock-state"
[[ -s $TMP/hyprlock.pid ]] && kill "$(cat "$TMP/hyprlock.pid")" 2>/dev/null || true
# CodeRabbit on #416: the lock screen keeps failing but Hyprland holds the
# session locked: lock-state stays "locked", so motion stays stopped under
# the compositor's lock until a lock screen runs again.
cp "$bin/hyprlock" "$TMP/hyprlock.kept"
cp "$bin/hyprctl" "$TMP/hyprctl.kept"
printf '#!/usr/bin/env bash\nexit 1\n' >"$bin/hyprlock"
printf '#!/usr/bin/env bash\necho %s\n' "'[{\"solitaryBlockedBy\": [\"LOCK\"]}]'" >"$bin/hyprctl"
SIMURVAN_LOCK_TRIES=2 SIMURVAN_LOCK_PAUSE=0 guard
check "retries spent with Hyprland still locked: lock-state stays locked" grep -qx locked "$run/simurvan/lock-state"
printf '#!/usr/bin/env bash\necho %s\n' "'[{\"solitaryBlockedBy\": []}]'" >"$bin/hyprctl"
SIMURVAN_LOCK_TRIES=2 SIMURVAN_LOCK_PAUSE=0 guard
check "retries spent and the screen not locked: lock-state says open" grep -qx open "$run/simurvan/lock-state"
cp "$TMP/hyprlock.kept" "$bin/hyprlock"
cp "$TMP/hyprctl.kept" "$bin/hyprctl"

# review on #416: the session writes "open" before the shell starts (a
# watch on a file missing at the shell's start sees nothing), and keeps a
# lock screen's word while a guard holds its lock.
SESSION=$ROOT/system/usr/share/simurvan/bin/session
check "the session says open before Hyprland and the shell start" bash -c '
    w=$(grep -n "^lock_state_open$" "$1" | cut -d: -f1)
    h=$(grep -n "^run=(Hyprland)" "$1" | cut -d: -f1)
    [[ -n $w && -n $h && $w -lt $h ]]' _ "$SESSION"
fn=$(sed -n '/^lock_state_open() {/,/^}/p' "$SESSION")
rm -rf "$run/simurvan"
( eval "$fn"; XDG_RUNTIME_DIR=$run lock_state_open )
check "a new session's lock-state is open" grep -qx open "$run/simurvan/lock-state"
# A guard that runs keeps its word: the session's "open" never lands over
# a live guard's "locked".
cat >"$bin/hyprlock" <<'S'
#!/usr/bin/env bash
echo "$$" >"$WORK/hyprlock.pid"
exec sleep 30
S
rm -f "$TMP/hyprlock.pid"
guard_bg
gpid=$!
for _ in $(seq 50); do [[ -s $TMP/hyprlock.pid ]] && break; sleep 0.1; done
( eval "$fn"; XDG_RUNTIME_DIR=$run lock_state_open )
check "a guard that runs keeps its word" grep -qx locked "$run/simurvan/lock-state"
kill -TERM "$gpid" 2>/dev/null
wait "$gpid" 2>/dev/null
[[ -s $TMP/hyprlock.pid ]] && kill "$(cat "$TMP/hyprlock.pid")" 2>/dev/null || true
cp "$TMP/hyprlock.kept" "$bin/hyprlock"
printf 'locked\n' >"$run/simurvan/lock-state"
( eval "$fn"; XDG_RUNTIME_DIR=$run lock_state_open )
check "a locked left by a killed guard is cleared at login" grep -qx open "$run/simurvan/lock-state"
# CodeRabbit on #416: the session's write never holds the guard's lock, so
# a lock asked for meanwhile never takes it for a guard and starts one.
mkdir -p "$TMP/slowmv"
printf '#!/usr/bin/env bash\nsleep 0.6\nexec %q "$@"\n' "$(command -v mv)" >"$TMP/slowmv/mv"
chmod +x "$TMP/slowmv/mv"
( eval "$fn"; PATH="$TMP/slowmv:$PATH" XDG_RUNTIME_DIR=$run lock_state_open ) &
spid=$!
sleep 0.3
check "while the session writes open, the guard's lock is free" flock -n "$run/simurvan/lock-guard" true
wait "$spid"
check "... and the session's open is written" grep -qx open "$run/simurvan/lock-state"

# ---- 2. Motion stops when the session locks ----------------------------
motion=$(<"$MOTION")
check "Motion reads lock-state from the runtime directory" has "$motion" '"/simurvan/lock-state"'
check "through a file watch" bash -c 'grep -A6 "id: lockState" "$1" | grep -q "watchChanges: true"' _ "$MOTION"
check "locked counts as stopped" has "$motion" 'locked_or_idle: root.idle || root.locked'
check "Motion starts no process" bash -c '! grep -qE "^\s*(Process|Timer)\s*\{" "$1"' _ "$MOTION"
if command -v node >/dev/null; then
    out=$(node -e '
const fs = require("fs");
const src = fs.readFileSync(process.argv[1], "utf8").replace(/^\.pragma library/m, "");
const L = new Function(src + "; return { lockedFrom };")();
const cases = [["locked\n", true], ["locked", true], ["open\n", false], ["", false], [null, false], ["locked-ish", false]];
for (const [t, want] of cases) console.log((L.lockedFrom(t) === want ? "PASS " : "FAIL lockedFrom ") + JSON.stringify(t));
' "$LOGIC")
    while IFS= read -r line; do
        case $line in
            "PASS "*) PASS=$((PASS + 1)) ;;
            *) FAIL=$((FAIL + 1)); printf '%s\n' "$line" ;;
        esac
    done <<<"$out"
else
    skip "node not installed: MotionLogic.lockedFrom"
fi

# ---- 3. Through the binary ---------------------------------------------
if [[ -x $BIN ]]; then
    export HOME=$TMP/home XDG_CONFIG_HOME=$TMP/home/.config XDG_STATE_HOME=$TMP/home/.local/state \
        XDG_DATA_HOME=$TMP/home/.local/share XDG_CACHE_HOME=$TMP/home/.cache
    OWN=$XDG_CONFIG_HOME/simurvan/themes
    STILL=$XDG_STATE_HOME/simurvan/still.png
    mkdir -p "$OWN"
    out=$("$BIN" theme still --theme night 2>&1)
    check "theme still prints its stable path" test "$out" = "$STILL"
    check "the still is a PNG" bash -c 'head -c 8 "$1" | od -An -c | grep -q "P   N   G"' _ "$STILL"
    before=$(stat -c %Y.%i "$STILL")
    sleep 1
    "$BIN" theme still --theme night --quiet
    check "asked again with nothing changed, it is not written again" test "$(stat -c %Y.%i "$STILL")" = "$before"
    if command -v ffmpeg >/dev/null; then
        mkdir -p "$XDG_CACHE_HOME/simurvan/still"
        ffmpeg -v error -y -f lavfi -i color=c=0x112233:s=96x54 -frames:v 1 "$XDG_CACHE_HOME/simurvan/still/night-96x54.png"
        "$BIN" theme still --theme night --quiet
        check "a frame the shell drew since is the still now" cmp -s "$STILL" "$XDG_CACHE_HOME/simurvan/still/night-96x54.png"
    fi
    "$BIN" theme apply --theme night >/dev/null 2>&1
    lockconf=$XDG_CONFIG_HOME/hypr/simurvan-hyprlock-theme.conf
    check "the lock screen shows the still" grep -qx "\$simurvan_wallpaper = $STILL" "$lockconf"
    check "theme render says what apply wrote" cmp -s <("$BIN" theme render hyprlock --theme night) "$lockconf"
    # review on #416: a still that cannot be made: the picture, as before,
    # and render still says what apply wrote.
    rm -f "$STILL" "$XDG_STATE_HOME/simurvan/still.json"
    mkdir -p "$STILL"
    "$BIN" theme apply --theme lapis >/dev/null 2>&1
    check "no still: the lock screen shows the picture" bash -c '! grep -q "still.png" "$1"' _ "$lockconf"
    check "no still: render says what apply wrote" cmp -s <("$BIN" theme render hyprlock --theme lapis) "$lockconf"
    rmdir "$STILL"

    # A theme with films.
    film() { # film <out> <colour> [extra...]
        local out=$1 c=$2
        shift 2
        ffmpeg -v error -y -f lavfi -i "color=c=$c:s=64x36:r=10:d=1" "$@" -c:v mpeg4 -q:v 2 -pix_fmt yuv420p "$out"
    }
    src=$TMP/src/films
    mkdir -p "$src/backgrounds/loops" "$src/wallpapers"
    sed 's/^name = "night"/name = "films"/' "$ROOT/themes/night/colors.toml" >"$src/colors.toml"
    if command -v ffmpeg >/dev/null; then
        film "$src/backgrounds/loops/forest.mp4" 0x306030
        ffmpeg -v error -y -f lavfi -i color=c=0x306030:s=64x36 -frames:v 1 -q:v 2 "$src/wallpapers/1-forest.jpg"
        # The theme's own poster is its first picture (forest): give the
        # theme's own film forest's colours too.
        film "$src/intro.mp4" 0x306030
        film "$src/loop.mp4" 0x306030
    else
        printf '\0\0\0\x18ftypisom' >"$src/intro.mp4"
        printf '\0\0\0\x18ftypisom' >"$src/loop.mp4"
        printf '\0\0\0\x18ftypisom' >"$src/backgrounds/loops/forest.mp4"
        printf 'jpg' >"$src/wallpapers/1-forest.jpg"
    fi
    out=$("$BIN" theme install "$src" 2>&1)
    check "install carries the films: $out" test -f "$OWN/films/intro.mp4" -a -f "$OWN/films/loop.mp4" \
        -a -f "$OWN/films/backgrounds/loops/forest.mp4"
    check "the films are copies, byte for byte" cmp -s "$src/loop.mp4" "$OWN/films/loop.mp4"
    "$BIN" theme new copied --from films >/dev/null 2>&1
    check "theme new --from carries the films" test -f "$OWN/copied/loop.mp4" -a -f "$OWN/copied/backgrounds/loops/forest.mp4"
    bad=$TMP/src/bad
    mkdir -p "$bad"
    sed 's/^name = "night"/name = "bad"/' "$ROOT/themes/night/colors.toml" >"$bad/colors.toml"
    printf '#!/bin/sh\n' >"$bad/intro.mp4"
    out=$("$BIN" theme install "$bad" 2>&1)
    check "a film that is not one is refused: $out" has "$out" "not an MP4"
    check "and nothing of it is left" test ! -e "$OWN/bad"
    rm -f "$bad/intro.mp4"
    truncate -s $((128 * 1024 * 1024 + 1)) "$bad/loop.webm"
    out=$("$BIN" theme install "$bad" 2>&1)
    check "a film over its cap is refused in MiB: $out" has "$out" "MiB"
    rm -f "$bad/loop.webm"
    ln -s /etc/passwd "$bad/intro.mp4"
    out=$("$BIN" theme install "$bad" 2>&1)
    check "a linked film is refused: $out" has "$out" "symbolic link"

    if command -v ffmpeg >/dev/null && command -v ffprobe >/dev/null; then
        out=$("$BIN" theme check "$OWN/films" 2>&1)
        check "theme check proves gapless films: $out" has "$out" "films: gapless"
        out=$(SIMURVAN_FFMPEG=/nonexistent "$BIN" theme check "$OWN/films" 2>&1)
        check "without ffmpeg: skipped, said plainly: $out" has "$out" "films: skipped: ffmpeg not installed"
        check "without ffmpeg: never gapless" bash -c '! grep -q "films: gapless" <<<"$1"' _ "$out"
        check "without ffmpeg: never a plain ok (review on #416)" bash -c '! grep -qx "films: ok" <<<"$1"' _ "$out"
        check "without ffmpeg: the colours are said to pass, alone" has "$out" "films: colours ok"
        film "$OWN/films/loop.mp4" red -f lavfi -i anullsrc=r=8000:cl=mono -shortest -c:a aac
        out=$("$BIN" theme check "$OWN/films" 2>&1)
        rc=$?
        check "a jump fails theme check (status $rc)" test "$rc" -ne 0
        check "and says the handoff jumps: $out" has "$out" "the handoff jumps"
        check "and says it is not silent" has "$out" "audio stream"
    else
        skip "ffmpeg not installed: the gapless proof (CI's Arch job installs it)"
    fi
else
    skip "no simurvan binary at $BIN: the binary part"
fi

# ---- 4. The wiring ------------------------------------------------------
check "CI runs this test with ffmpeg" \
    grep -qE 'pacman -S .*ffmpeg.*theme_finish_test\.sh' "$ROOT/.github/workflows/ci.yml"
check "the package names ffmpeg" grep -qE "^optdepends=\(.*'ffmpeg: " "$ROOT/packaging/simurvan/PKGBUILD"

printf 'theme finish: %d passed, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"
((FAIL == 0))
