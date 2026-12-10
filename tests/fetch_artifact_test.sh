#!/usr/bin/env bash
# tests/ci/fetch-artifact.sh, the ISO E2E's download of iso-under-test,
# against a stand-in curl (no network): a stall then the rest resumed from
# where it stopped, a fresh blob URL every attempt, a zip whose digest is
# wrong never unpacked, every attempt failing ends in an error, a name the
# run does not have refused. And every VM job of iso-e2e.yml gets its ISO
# through it, not actions/download-artifact (PR 165: both of its tries
# stalled on the same blob, 6 min each, and the job failed).
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
FA=$ROOT/tests/ci/fetch-artifact.sh
PASS=0 FAIL=0
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
ok() { # ok NAME CMD...
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

# The artifact: a stored zip holding a made-up ISO, as upload-artifact makes
# it (compression-level 0).
python3 - "$tmp/blob.zip" <<'EOF'
import os, sys, zipfile
data = os.urandom(300_000)
with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_STORED) as z:
    z.writestr("simurvan-2026.12.08-x86_64.iso", data)
open(sys.argv[1] + ".iso", "wb").write(data)
EOF
SIZE=$(stat -c %s "$tmp/blob.zip")
DIGEST=sha256:$(sha256sum "$tmp/blob.zip" | cut -d' ' -f1)
# A zip whose stored member differs in one byte: its CRC no longer holds.
python3 - "$tmp/blob.zip" "$tmp/crcbad.zip" <<'EOF'
import sys
b = bytearray(open(sys.argv[1], "rb").read())
b[200] ^= 0xFF  # inside the member's data, after its 30 + name bytes of header
open(sys.argv[2], "wb").write(b)
EOF

# The stand-in curl. The API: the run's artifacts (filtered by name, as
# GitHub's is), then a 302 to a new blob URL per call. The blob: each call
# does the next line of $PLAN from the byte it is asked for (-C - and the
# file's length; without -C - from 0, the file overwritten):
#   stall N  write N bytes, then exit 28 (too slow)
#   ok       write the rest, exit 0
#   flip     write the rest with one byte changed, exit 0
#   crcbad   write the rest of crcbad.zip, exit 0
#   down     write nothing, exit 7
mkdir -p "$tmp/bin"
cat >"$tmp/bin/curl" <<'EOF'
#!/usr/bin/env bash
out="" url="" resume=0 w="" sl="" st="" hdr=""
while (($#)); do
    case $1 in
        -o) out=$2; shift 2 ;;
        -w) w=$2; shift 2 ;;
        -C) resume=1; shift 2 ;;
        -H) hdr=$2; shift 2 ;;
        --speed-limit) sl=$2; shift 2 ;;
        --speed-time) st=$2; shift 2 ;;
        --retry|--retry-delay|--connect-timeout|--max-time) shift 2 ;;
        -*) shift ;;
        *) url=$1; shift ;;
    esac
done
case $url in
    */actions/runs/*/artifacts\?*)
        printf 'list %s token=%s\n' "$url" "$(grep -c "Bearer $EXPECT_TOKEN" "${hdr#@}")" >>"$CALLLOG"
        [[ ${API_DOWN:-} == 1 ]] && { echo "curl: (7) Failed to connect" >&2; exit 7; }
        n=${url#*name=}; n=${n%%&*}
        if [[ $n == "$ART_NAME" ]]; then cat "$LIST"; else echo '{"total_count":0,"artifacts":[]}'; fi ;;
    */actions/artifacts/*/zip)
        k=$(($(grep -c '^redirect' "$CALLLOG") + 1))
        printf 'redirect %s\n' "$url" >>"$CALLLOG"
        printf '302 https://blob.invalid/artifact.zip?sig=%s' "$k" ;;
    https://blob.invalid/*)
        step=$(sed -n "$(($(grep -c '^blob' "$CALLLOG") + 1))p" "$PLAN")
        from=0
        if ((resume)) && [[ -f $out ]]; then from=$(stat -c %s "$out"); else : >"$out"; fi
        printf 'blob %s from=%s speed=%s/%s step=%s\n' "$url" "$from" "$sl" "$st" "$step" >>"$CALLLOG"
        case $step in
            stall\ *) tail -c +"$((from + 1))" "$BLOB" | head -c "${step#stall }" >>"$out"
                echo "curl: (28) Operation too slow. Less than $sl bytes/sec transferred the last $st seconds" >&2; exit 28 ;;
            ok) tail -c +"$((from + 1))" "$BLOB" >>"$out" ;;
            flip) tail -c +"$((from + 1))" "$BLOB" | python3 -c '
import sys; b = bytearray(sys.stdin.buffer.read()); b[-100] ^= 1; sys.stdout.buffer.write(b)' >>"$out" ;;
            crcbad) tail -c +"$((from + 1))" "$CRCBAD" >>"$out" ;;
            *) echo "curl: (7) Failed to connect to blob.invalid" >&2; exit 7 ;;
        esac ;;
    *) echo "stand-in curl: unexpected $url" >&2; exit 99 ;;
esac
EOF
chmod +x "$tmp/bin/curl"

list() { # list [DIGEST]: the run's artifact list
    jq -n --argjson size "$SIZE" --arg digest "${1-$DIGEST}" '{total_count: 1, artifacts: [{
        id: 16187635070, name: "iso-under-test", size_in_bytes: $size, expired: false,
        archive_download_url: "https://api.invalid/repos/simurlabs/os/actions/artifacts/16187635070/zip",
        workflow_run: {id: 48100049164}} + (if $digest == "" then {} else {digest: $digest} end)]}' >"$tmp/list.json"
}
run() { # run NAME EXPECTED_STATUS ARTIFACT_NAME PLAN_STEPS...
    local name=$1 want=$2 art=$3 got
    shift 3
    printf '%s\n' "$@" >"$tmp/plan"
    rm -rf "$tmp/out" "$tmp/rt" && mkdir -p "$tmp/rt"
    : >"$tmp/calls"
    PATH=$tmp/bin:$PATH CALLLOG=$tmp/calls PLAN=$tmp/plan BLOB=$tmp/blob.zip CRCBAD=$tmp/crcbad.zip \
        LIST=$tmp/list.json ART_NAME=iso-under-test EXPECT_TOKEN=tok123 \
        GITHUB_TOKEN=tok123 GITHUB_REPOSITORY=simurlabs/os GITHUB_API_URL=https://api.invalid \
        RUNNER_TEMP=$tmp/rt FETCH_BACKOFF=0 FETCH_ATTEMPTS=${ATTEMPTS:-4} \
        bash "$FA" "$art" 48100049164 "$tmp/out" >"$tmp/log" 2>&1
    got=$?
    ok "$name: exit $want (got $got)" test "$got" = "$want"
    ok "$name: no zip or temp dir left" test -z "$(ls -A "$tmp/rt")"
}
blobs() { grep -c '^blob' "$tmp/calls"; }
unpacked() { cmp -s "$tmp/out/simurvan-2026.12.08-x86_64.iso" "$tmp/blob.zip.iso"; }
nothing_unpacked() { [[ ! -e $tmp/out ]] || [[ -z $(ls -A "$tmp/out") ]]; }

list
run "one clean download" 0 iso-under-test ok
ok "the ISO is unpacked, byte for byte" unpacked
ok "the token went in a header file" grep -q '^list .*name=iso-under-test.* token=1$' "$tmp/calls"
ok "a stall is a speed limit, 1 MiB/s for 60 s" grep -q '^blob .* speed=1048576/60 ' "$tmp/calls"
ok "the digest is said" grep -qF "$DIGEST checked" "$tmp/log"

run "a stall, then the rest" 0 iso-under-test "stall 100000" ok
ok "the ISO is unpacked after the stall" unpacked
ok "the second try resumed at byte 100000" grep -q '^blob .* from=100000 speed=[^ ]* step=ok' "$tmp/calls"
ok "each try had its own blob URL" test "$(sed -n 's/^blob .*sig=\([0-9]*\) .*/\1/p' "$tmp/calls" | tr '\n' ' ')" = "1 2 "
ok "the stall is a warning naming curl's exit" grep -q '^::warning::fetch-artifact: attempt 1 of 4: curl exit 28 after 100000 new bytes; again in 0 s from byte 100000' "$tmp/log"

run "two stalls on the same blob, then the rest (PR 165)" 0 iso-under-test "stall 50000" "stall 70000" ok
ok "three tries, the third from byte 120000" grep -q '^blob .*sig=3 from=120000 speed=[^ ]* step=ok' "$tmp/calls"
ok "unpacked" unpacked

run "a connection that fails, then works" 0 iso-under-test down ok
ok "unpacked" unpacked

run "a digest mismatch is never unpacked" 1 iso-under-test flip flip flip flip
ok "it says digest mismatch" grep -q '^::error::fetch-artifact: .* not fetched in 4 attempts; last: digest mismatch' "$tmp/log"
ok "nothing unpacked" nothing_unpacked
ok "each mismatch is fetched again from byte 0" test "$(grep -cE "from=0 speed=[^ ]* step=flip" "$tmp/calls")" = 4

run "a mismatch once, then the right bytes" 0 iso-under-test flip ok
ok "the second try from byte 0" grep -q '^blob .*sig=2 from=0 speed=[^ ]* step=ok' "$tmp/calls"
ok "unpacked" unpacked

run "every attempt fails" 1 iso-under-test "stall 10" "stall 10" "stall 10" "stall 10"
ok "it says so as an error" grep -q '^::error::fetch-artifact: .* not fetched in 4 attempts; last: curl exit 28' "$tmp/log"
ok "nothing unpacked" nothing_unpacked
ok "exactly the attempts asked for" test "$(blobs)" = 4

ATTEMPTS=2 run "FETCH_ATTEMPTS bounds the tries" 1 iso-under-test down down down
ok "two tries" test "$(blobs)" = 2

run "a name the run does not have is refused" 1 iso-under-tset ok
ok "it says how many it found" grep -q "^::error::fetch-artifact: run 48100049164 has 0 artifacts named 'iso-under-tset', not one" "$tmp/log"
ok "nothing downloaded" test "$(blobs)" = 0

jq '.artifacts += .artifacts' "$tmp/list.json" >"$tmp/l2" && mv "$tmp/l2" "$tmp/list.json"
run "two artifacts of that name are refused" 1 iso-under-test ok
ok "nothing downloaded" test "$(blobs)" = 0

list
jq '.artifacts[0].expired = true' "$tmp/list.json" >"$tmp/l2" && mv "$tmp/l2" "$tmp/list.json"
run "an expired artifact is refused" 1 iso-under-test ok
ok "it says expired" grep -q '::error::.*has expired' "$tmp/log"

list "md5:abc"
run "a digest that is not sha256 is refused" 1 iso-under-test ok
ok "nothing downloaded" test "$(blobs)" = 0

list ""
run "no digest: the size and the zip's CRCs" 0 iso-under-test ok
ok "a warning says only those are checked" grep -q '^::warning::.*has no digest' "$tmp/log"
ok "unpacked" unpacked
run "no digest and a bad CRC: refused" 1 iso-under-test crcbad
ok "it says the zip does not unpack" grep -q "^::error::fetch-artifact: .*the zip does not unpack" "$tmp/log"
ok "zipfile named the CRC" grep -q 'Bad CRC-32' "$tmp/log"

list
API_DOWN=1 run "an API that does not answer" 1 iso-under-test ok
ok "it says so" grep -q '^::error::fetch-artifact: could not list the artifacts of run 48100049164' "$tmp/log"

ok "refuses no token" test "$(GITHUB_TOKEN='' GITHUB_REPOSITORY=a/b bash "$FA" x 1 "$tmp/o" >/dev/null 2>&1; echo $?)" = 1
ok "refuses a run id that is not a number" test "$(GITHUB_TOKEN=t GITHUB_REPOSITORY=a/b bash "$FA" x 1a "$tmp/o" >/dev/null 2>&1; echo $?)" = 1
ok "refuses two arguments" test "$(bash "$FA" x 1 >/dev/null 2>&1; echo $?)" = 2

# The workflow: every job that runs a test on iso-out/ gets it through
# fetch-artifact.sh, and no step downloads iso-under-test any other way.
WF=$ROOT/.github/workflows/iso-e2e.yml
python3 - "$WF" >"$tmp/wf" 2>&1 <<'EOF'
import re, sys, yaml
jobs = yaml.safe_load(open(sys.argv[1]))["jobs"]
for name, job in jobs.items():
    steps = job.get("steps", [])
    uses_iso = any("iso-out/" in (s.get("run") or "") for s in steps)
    for s in steps:
        if "download-artifact" in (s.get("uses") or "") and (s.get("with") or {}).get("name") == "iso-under-test":
            print(f"{name}: actions/download-artifact for iso-under-test")
    fetch = [s for s in steps if "tests/ci/fetch-artifact.sh iso-under-test" in (s.get("run") or "")]
    if uses_iso and len(fetch) != 1:
        print(f"{name}: runs on iso-out/ with {len(fetch)} fetch-artifact.sh steps")
    # The login bench is the one job that fetches several ISOs (one per
    # side, in a loop, each installed and deleted before the next): its
    # step's limit covers every side's fetch and install, and its run ids
    # come from bench_sides, the side named "this" being this run's own
    # (or the reused run's) ISO.
    bench = name == "bench"
    if bench and len(fetch) == 1 and not re.search(r'for kv in "\$\{sides\[@\]\}"; do', fetch[0]["run"]):
        print(f"{name}: the bench's fetch-artifact.sh is not in its loop over the sides")
    for s in fetch:
        if s.get("env", {}).get("GITHUB_TOKEN") != "${{ github.token }}":
            print(f"{name}: fetch-artifact.sh without GITHUB_TOKEN")
        if s.get("env", {}).get("ISO_RUN") != "${{ needs.iso.outputs.reuse_run || github.run_id }}" or '"$ISO_RUN"' not in s["run"]:
            print(f"{name}: fetch-artifact.sh not on the reused run's id")
        limit = (10, 150) if bench else (10, 25)
        if not limit[0] <= s.get("timeout-minutes", 0) <= limit[1]:
            print(f"{name}: fetch-artifact.sh step limit {s.get('timeout-minutes')}")
    if fetch and "read" != (job.get("permissions") or {}).get("actions"):
        print(f"{name}: fetch-artifact.sh without actions: read")
EOF
ok "iso-e2e.yml: every VM job fetches its ISO through fetch-artifact.sh" test ! -s "$tmp/wf"
[[ -s $tmp/wf ]] && sed 's/^/  /' "$tmp/wf"
ok "iso-e2e.yml: at least the six VM jobs" test "$(grep -c 'tests/ci/fetch-artifact.sh iso-under-test' "$WF")" -ge 6

echo "fetch-artifact: $PASS passed, $FAIL failed"
((FAIL == 0))
