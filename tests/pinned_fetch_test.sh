#!/usr/bin/env bash
# tests/pinned-fetch.sh: a download of a pinned file that failed on the
# network (a TLS handshake the server broke off, as gitlab.archlinux.org
# did in CI job 146115142906; its 403s in job 146040533553) is tried again
# within a bound; a 404 or a file that is not the pinned one fails at once;
# a file already in the cache with the pinned checksum is not downloaded;
# every failure says why. Stand-ins for curl and git, no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
ok() { # ok NAME CMD...
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/bin"
export WORK=$work
# curl: one planned answer a call from $WORK/plan ("EXIT HTTP"), consumed
# in order; exit 0 writes "pinned" to -o's file. Each call is counted.
cat >"$work/bin/curl" <<'S'
#!/usr/bin/env bash
out=''
while (($#)); do [[ $1 == -o ]] && { out=$2; shift; }; shift; done
echo x >>"$WORK/calls"
read -r rc code < <(head -n1 "$WORK/plan"); sed -i 1d "$WORK/plan"
case ${rc:-7} in
0) echo pinned >"$out"; printf 200; exit 0 ;;
35) echo "curl: (35) TLS connect error: error:0A000438:SSL routines::tlsv1 alert internal error" >&2; printf 000 ;;
22) echo "curl: (22) The requested URL returned error: $code" >&2; printf '%s' "$code" ;;
*) printf 000 ;;
esac
exit "${rc:-7}"
S
# git: fails with $WORK/git-plan's lines (one message a call) until they
# run out, then succeeds.
cat >"$work/bin/git" <<'S'
#!/usr/bin/env bash
echo x >>"$WORK/calls"
msg=$(head -n1 "$WORK/git-plan" 2>/dev/null); sed -i 1d "$WORK/git-plan" 2>/dev/null
[[ -z $msg ]] && exit 0
echo "$msg" >&2
exit 128
S
chmod +x "$work/bin/"*
export PATH=$work/bin:$PATH
export PINNED_FETCH_DELAY=0
# shellcheck source=tests/pinned-fetch.sh
source "$ROOT/tests/pinned-fetch.sh"
SUM=$(printf 'pinned\n' | sha256sum | cut -d' ' -f1)

# try PLAN...: pinned_fetch with these curl answers; its status, its output
# in $work/out, the number of curl calls in $work/n.
try() {
    rm -f "$work/calls" "$work/f"
    printf '%s\n' "$@" >"$work/plan"
    pinned_fetch https://gitlab.archlinux.org/x "$work/f" "$SUM" >"$work/out" 2>&1
    local rc=$?
    wc -l <"$work/calls" 2>/dev/null | tr -d ' ' >"$work/n" || echo 0 >"$work/n"
    return "$rc"
}
calls() { [[ $(cat "$work/n") == "$1" ]]; }
says() { grep -q -- "$1" "$work/out"; }

ok "a TLS handshake broken off twice, then answered: the file, in three tries" try "35 000" "35 000" "0 200"
ok "  three calls" calls 3
ok "  the pinned file is in place" pinned_same_sum "$work/f" "$SUM"
ok "  each retry says why" says 'tlsv1 alert internal error; again in'
ok "a 403 from the server's front, then answered: the file" try "22 403" "0 200"
ok "  two calls" calls 2
ok "a 503, then answered: the file" try "22 503" "0 200"
! try "22 404" "0 200"
ok "a 404 fails at once" test $? -eq 0
ok "  one call" calls 1
ok "  and says it is not a network error" says 'not a network error, not tried again'
! try "35 000" "35 000" "35 000" "35 000" "0 200"
ok "a TLS failure every time: fails after four tries, never more" test $? -eq 0
ok "  four calls" calls 4
ok "  and says the server failed, nothing skipped" says 'failed 4 times on network errors.*nothing was skipped'
ok "  naming the last error" says 'tlsv1 alert internal error'
ok "  no file left behind as if downloaded" test ! -e "$work/f"
PINNED_FETCH_TRIES=2 try "35 000" "35 000" "0 200"
ok "PINNED_FETCH_TRIES bounds the tries" calls 2
echo wrong >"$work/f"
rm -f "$work/calls"
printf '0 200\n' >"$work/plan"
! pinned_fetch https://gitlab.archlinux.org/x "$work/f.other" "0000" >"$work/out" 2>&1
ok "a downloaded file that is not the pinned one fails" test $? -eq 0
ok "  and says which checksum it had" says 'is not the file the PKGBUILD pins'
printf 'pinned\n' >"$work/f"
rm -f "$work/calls"
pinned_fetch https://gitlab.archlinux.org/x "$work/f" "$SUM" >"$work/out" 2>&1
ok "a cached file with the pinned checksum: kept, no download" test ! -e "$work/calls"

# git
gtry() {
    rm -f "$work/calls"
    printf '%s\n' "$@" >"$work/git-plan"
    pinned_git_fetch "$work" -q --depth 2 https://gitlab.freedesktop.org/plymouth/plymouth.git >"$work/out" 2>&1
    local rc=$?
    wc -l <"$work/calls" | tr -d ' ' >"$work/n"
    return "$rc"
}
ok "git: a broken TLS handshake, then fetched" gtry "fatal: unable to access 'https://gitlab.freedesktop.org/': gnutls_handshake() failed: Error in the pull function."
ok "  two calls" calls 2
! gtry "fatal: couldn't find remote ref refs/tags/24.004.60" "x"
ok "git: a missing tag fails at once" test $? -eq 0
ok "  one call" calls 1
! gtry "fatal: unable to access 'x': Could not resolve host: x" "fatal: unable to access 'x': Could not resolve host: x" \
    "fatal: unable to access 'x': Could not resolve host: x" "fatal: unable to access 'x': Could not resolve host: x" ""
ok "git: a network failure every time fails after four tries" test $? -eq 0
ok "  four calls" calls 4

printf 'pinned-fetch: %s passed, %s failed\n' "$PASS" "$FAIL"
((FAIL == 0))
