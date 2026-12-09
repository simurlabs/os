# shellcheck shell=bash
# Downloads for tests that check a file pinned by its sha256 (sourced, no
# side effects): tests/handoff_patches_test.sh reads Arch's packaging files
# at the tag of the snapshot's build from gitlab.archlinux.org.
#
#   pinned_fetch URL FILE SUM   FILE is URL's, by its checksum: kept when
#                               FILE already has SUM, else downloaded
#   pinned_git_fetch REPO ARGS… `git -C REPO fetch ARGS…`, tried again the
#                               same way
#
# A try that failed on the network (no answer, a refused or reset
# connection, a TLS handshake the server broke off, HTTP 403/408/429/5xx
# from the server's front) is tried again, PINNED_FETCH_TRIES times in all
# (default 4), PINNED_FETCH_DELAY seconds apart at first (default 5),
# doubling. curl's own --retry is not enough: it never tries a TLS
# handshake failure (exit 35) again, which is how gitlab.archlinux.org
# fails (CI job 146115142906, 2026-12-06: "TLS connect error ... tlsv1
# alert internal error" for all seven files). Any other failure (a 404, a
# checksum that differs) fails at once. Every failure says what failed and
# why; nothing is ever skipped: the checksum is the gate.

PINNED_FETCH_TRIES=${PINNED_FETCH_TRIES:-4}
PINNED_FETCH_DELAY=${PINNED_FETCH_DELAY:-5}

pinned_same_sum() { [[ -f $1 && $(sha256sum -- "$1" | cut -d' ' -f1) == "$2" ]]; }

# pinned_transient CURL-EXIT HTTP-CODE: the network or the server's front
# failed, not the request.
pinned_transient() {
    case $1 in
        6 | 7 | 28 | 35 | 52 | 55 | 56) return 0 ;;
        22) [[ $2 =~ ^(403|408|429|500|502|503|504)$ ]] ;;
        *) return 1 ;;
    esac
}

pinned_fetch() {
    local url=$1 file=$2 sum=$3 try rc code err delay=$PINNED_FETCH_DELAY
    pinned_same_sum "$file" "$sum" && return 0
    for ((try = 1; ; try++)); do
        rc=0
        code=$(curl -fsSL --connect-timeout 20 --max-time 300 -w '%{http_code}' -o "$file.part" "$url" 2>"$file.err") || rc=$?
        if ((rc == 0)); then
            mv -f -- "$file.part" "$file"
            break
        fi
        err=$(tr '\n' ' ' <"$file.err" | sed 's/ *$//' | cut -c1-300)
        if ! pinned_transient "$rc" "$code"; then
            echo "pinned-fetch: $url: ${err:-curl exit $rc} (curl exit $rc, HTTP ${code:-none}): not a network error, not tried again"
            rm -f -- "$file.part" "$file.err"
            return 1
        fi
        if ((try >= PINNED_FETCH_TRIES)); then
            echo "pinned-fetch: $url failed $try times on network errors, last: ${err:-curl exit $rc} (curl exit $rc, HTTP ${code:-none}). The server or the way to it failed, not the file; nothing was skipped."
            rm -f -- "$file.part" "$file.err"
            return 1
        fi
        echo "pinned-fetch: $url, try $try of $PINNED_FETCH_TRIES: ${err:-curl exit $rc}; again in ${delay}s" >&2
        sleep "$delay"
        delay=$((delay * 2))
    done
    rm -f -- "$file.err"
    pinned_same_sum "$file" "$sum" || {
        echo "pinned-fetch: $url is not the file the PKGBUILD pins: sha256 $(sha256sum -- "$file" | cut -d' ' -f1), pinned $sum"
        return 1
    }
}

# What git says when the network, not the repository, failed.
PINNED_GIT_FLAKE='Could not resolve host|Failed to connect|Connection (timed out|reset|refused)|Operation timed out|gnutls_handshake|TLS connect error|SSL_(connect|read|ERROR)|unexpected disconnect|early EOF|RPC failed|The requested URL returned error: (403|408|429|50[0-4])'

pinned_git_fetch() {
    local repo=$1 try out delay=$PINNED_FETCH_DELAY
    shift
    for ((try = 1; ; try++)); do
        out=$(git -C "$repo" fetch "$@" 2>&1) && return 0
        if ! grep -qE -- "$PINNED_GIT_FLAKE" <<<"$out"; then
            echo "pinned-fetch: git fetch $*: $out: not a network error, not tried again"
            return 1
        fi
        if ((try >= PINNED_FETCH_TRIES)); then
            echo "pinned-fetch: git fetch $* failed $try times on network errors, last: $out. The server or the way to it failed; nothing was skipped."
            return 1
        fi
        echo "pinned-fetch: git fetch, try $try of $PINNED_FETCH_TRIES: $(head -n1 <<<"$out"); again in ${delay}s" >&2
        sleep "$delay"
        delay=$((delay * 2))
    done
}
