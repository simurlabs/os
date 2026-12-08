#!/usr/bin/env bash
# Download a run's artifact (the ISO E2E's 2 GB iso-under-test) so that a
# stall costs a minute, not the job, and unpack it only once its bytes are
# the ones uploaded.
#
#   tests/ci/fetch-artifact.sh NAME RUN_ID DEST_DIR
#
# actions/download-artifact@v4 streams the blob into unzip with no stall
# limit and no resume: on PR 165 (run 48100049164, artifact 16187635070)
# both of a job's tries stalled after "Starting download of artifact" and
# hit their 6 minute limit, each from byte 0 again (and one hung 29 min on
# 2026-12-02). Here, through GitHub's REST API (actions: read):
#   1. the run's artifacts named NAME: exactly one, not expired; its size
#      and its digest (sha256 of the zip, the one download-artifact
#      checks: "Expected Digest: sha256:…");
#   2. each attempt asks for a fresh blob URL (it is good for one minute)
#      and curl goes on from the bytes already here (-C -); a transfer
#      under FETCH_SPEED_LIMIT bytes/s for FETCH_SPEED_TIME s is a stall
#      and ends the attempt; the next one waits a little longer;
#   3. the whole zip's sha256 must be the digest, or it is thrown away and
#      fetched again from byte 0; it is never unpacked otherwise. With no
#      digest (an artifact from before v4) its size and the zip's own CRCs
#      are all there is to check, and a warning says so;
#   4. unpacked into DEST_DIR (each member's CRC checked), the zip removed.
# Every failure is a GitHub Actions ::error:: naming what was wrong.
#
# Environment: GITHUB_TOKEN and GITHUB_REPOSITORY (required), GITHUB_API_URL
# (default https://api.github.com), RUNNER_TEMP (where the zip goes, else
# $TMPDIR), FETCH_ATTEMPTS (1 to 10, default 6), FETCH_BACKOFF (seconds
# before attempt n+1 is n times this, at most 60; default 10),
# FETCH_SPEED_LIMIT (bytes/s, default 1048576), FETCH_SPEED_TIME (s,
# default 60).
set -uo pipefail

err() { printf '::error::fetch-artifact: %s\n' "$*"; exit 1; }
warn() { printf '::warning::fetch-artifact: %s\n' "$*"; }
say() { printf 'fetch-artifact: %s\n' "$*"; }
usage() { printf 'usage: %s NAME RUN_ID DEST_DIR\n' "$0" >&2; exit 2; }

(($# == 3)) || usage
name=$1 run=$2 dest=$3
[[ -n $name && $name != */* ]] || usage
[[ $run =~ ^[0-9]+$ ]] || err "the run id is a number, not '$run'"
[[ -n ${GITHUB_TOKEN:-} ]] || err "GITHUB_TOKEN is not set"
[[ ${GITHUB_REPOSITORY:-} =~ ^[^/]+/[^/]+$ ]] || err "GITHUB_REPOSITORY is not owner/repo: '${GITHUB_REPOSITORY:-}'"
api=${GITHUB_API_URL:-https://api.github.com}
attempts=${FETCH_ATTEMPTS:-6} backoff=${FETCH_BACKOFF:-10}
speed_limit=${FETCH_SPEED_LIMIT:-1048576} speed_time=${FETCH_SPEED_TIME:-60}
if ! [[ $attempts =~ ^[0-9]+$ ]] || ((attempts < 1 || attempts > 10)); then
    err "FETCH_ATTEMPTS is 1 to 10, not '$attempts'"
fi
for v in backoff speed_limit speed_time; do
    [[ ${!v} =~ ^[0-9]+$ ]] || err "${v^^} is a number, not '${!v}'"
done
for t in curl jq python3 sha256sum; do
    command -v "$t" >/dev/null || err "$t is not installed"
done

work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/fetch-artifact.XXXXXX") || err "no temp dir"
trap 'rm -rf -- "$work"' EXIT
# The token goes to curl in a file, never on its command line.
hdr=$work/headers
(umask 077 && printf 'Authorization: Bearer %s\nAccept: application/vnd.github+json\nX-GitHub-Api-Version: 2022-11-28\n' "$GITHUB_TOKEN" >"$hdr")

# 1. The artifact.
meta=$(curl -sS --fail --retry 3 --retry-delay 5 --connect-timeout 30 --max-time 60 -H @"$hdr" \
    "$api/repos/$GITHUB_REPOSITORY/actions/runs/$run/artifacts?name=$name&per_page=100") ||
    err "could not list the artifacts of run $run"
found=$(jq -c --arg n "$name" '[.artifacts[]? | select(.name == $n)]' <<<"$meta") ||
    err "the artifact list of run $run is not JSON"
count=$(jq length <<<"$found")
((count == 1)) || err "run $run has $count artifacts named '$name', not one"
id=$(jq -r '.[0].id' <<<"$found")
size=$(jq -r '.[0].size_in_bytes' <<<"$found")
digest=$(jq -r '.[0].digest // ""' <<<"$found")
[[ $(jq -r '.[0].expired' <<<"$found") == false ]] || err "artifact '$name' ($id) of run $run has expired"
[[ $id =~ ^[0-9]+$ && $size =~ ^[0-9]+$ ]] || err "artifact '$name' of run $run has no id or size: $found"
if [[ -z $digest ]]; then
    warn "artifact '$name' ($id) has no digest: only its size and the zip's CRCs are checked"
elif ! [[ $digest =~ ^sha256:[0-9a-f]{64}$ ]]; then
    err "artifact '$name' ($id) has a digest that is not sha256: '$digest'"
fi
say "artifact '$name' ($id) of run $run: $size bytes, ${digest:-no digest}"

# 2 and 3. Its zip, resumed across attempts, its bytes checked.
zip=$work/artifact.zip
have() { stat -c %s -- "$zip" 2>/dev/null || echo 0; }
good=0 last="no attempt finished"
for ((i = 1; i <= attempts; i++)); do
    if ((i > 1)); then
        wait=$((backoff * (i - 1)))
        ((wait > 60)) && wait=60
        warn "attempt $((i - 1)) of $attempts: $last; again in $wait s from byte $(have)"
        sleep "$wait"
    fi
    (($(have) > size)) && rm -f -- "$zip"
    if (($(have) < size)); then
        # A fresh blob URL every attempt: GitHub's is good for one minute.
        loc=$(curl -sS --connect-timeout 30 --max-time 60 -H @"$hdr" -o /dev/null \
            -w '%{http_code} %{redirect_url}' "$api/repos/$GITHUB_REPOSITORY/actions/artifacts/$id/zip")
        code=${loc%% *} url=${loc#* }
        [[ $code == 410 ]] && err "artifact '$name' ($id) is gone (HTTP 410)"
        if [[ $code != 302 || $url != https://* ]]; then
            last="no blob URL (HTTP ${code:-none})"
            continue
        fi
        from=$(have)
        say "attempt $i of $attempts: from byte $from of $size"
        curl -sS --fail --connect-timeout 30 --speed-limit "$speed_limit" --speed-time "$speed_time" \
            -C - -o "$zip" "$url"
        status=$?
        # 33: the server ignored the range; 36: a resume it refused.
        ((status == 33 || status == 36)) && rm -f -- "$zip"
        if ((status != 0)); then
            last="curl exit $status after $(($(have) - from)) new bytes"
            continue
        fi
    fi
    if (($(have) != size)); then
        last="$(have) bytes, not $size"
        (($(have) > size)) && rm -f -- "$zip"
        continue
    fi
    if [[ -n $digest ]]; then
        sum=sha256:$(sha256sum -- "$zip" | cut -d' ' -f1)
        if [[ $sum != "$digest" ]]; then
            last="digest mismatch: got $sum, want $digest (thrown away)"
            rm -f -- "$zip"
            continue
        fi
    fi
    good=1
    break
done
((good)) || err "artifact '$name' ($id) of run $run not fetched in $attempts attempts; last: $last"
say "attempt $i: $size bytes${digest:+, $digest checked}"

# 4. Unpacked; zipfile checks each member's CRC as it reads it.
mkdir -p -- "$dest" || err "cannot make $dest"
python3 - "$zip" "$dest" <<'EOF' || err "artifact '$name' ($id): the zip does not unpack (see above)"
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    z.extractall(sys.argv[2])
    for i in z.infolist():
        print(f"fetch-artifact: {i.filename} ({i.file_size} bytes)")
EOF
rm -f -- "$zip"
