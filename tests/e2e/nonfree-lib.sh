# shellcheck shell=bash
# The NVIDIA paths as an installed Simurvan reads them (ADR 0042, ADR 0043,
# release step R1), for the ISO E2E (iso-guest.sh, after the real update):
# the VM has no NVIDIA GPU, so no row fires and nothing of this is
# installed; this proves what a machine that has one would get, from the
# same system, its keyring and the published repositories, without
# changing either (a copy of pacman's database, a copy of pacman.conf).
#
# - [simurvan-nonfree] of the system's channel, through the installer's
#   own section (pacman-repo.sh --print-nonfree): its database synced with
#   signatures required, against the key the system trusts; it offers
#   every package of NONFREE_PACKAGES;
# - the Maxwell, Pascal, Volta row (nvidia-maxwell-pascal-volta): when the
#   published modules are for this system's linux, pacman resolves the
#   row's packages onto this system, the nonfree ones from
#   [simurvan-nonfree]; when they are for another linux (a snapshot move
#   the nonfree job has not built for yet: ADR 0043 decision 6, which
#   Packages' audit fails on main) it says so and does not fail;
# - the Turing-and-newer row (nvidia-turing-and-newer): pacman resolves it
#   onto this system from the snapshot.
#
# A fourth argument, test-only, names a command run on the pacman.conf
# built for this (`COMMAND FILE`) before pacman reads it: iso-guest.sh's
# repo_frozen_conf, so [simurvan-nonfree] is read from the run's frozen
# copy like the rest (repo-frozen-lib.sh); signatures are still required.
#
# Calls pass and fail (iso-guest.sh's). tests/nonfree_e2e_test.sh runs it
# against a stand-in pacman before a VM does (NONFREE_E2E_PACMAN_CONF and
# NONFREE_E2E_DBPATH stand for /etc/pacman.conf and /var/lib/pacman).

# nonfree_row_packages TABLE ID: the row's packages and nonfree packages,
# one per line (the table writes each as a one-line array).
nonfree_row_packages() {
    awk -v id="$2" '
        /^\[\[row\]\]/ { inrow = 0; next }
        /^id = / { gsub(/"/, "", $3); inrow = ($3 == id); next }
        inrow && /^(packages|nonfree) = \[/ {
            s = $0; sub(/^[a-z]+ = \[/, "", s); sub(/\].*$/, "", s); gsub(/[",]/, " ", s)
            n = split(s, w, " "); for (i = 1; i <= n; i++) print w[i]
        }' "$1"
}

# nonfree_paths REPO_CONF PACMAN_REPO TABLE [TRANSPORT]
nonfree_paths() {
    local repo_conf=$1 pacman_repo=$2 table=$3 transport=${4:-} w names p have mlinux ilinux pkgs list
    local nfname nfpkgs
    # repo.conf's two values, read in a subshell (nothing else of it here).
    # shellcheck disable=SC1090,SC2016
    read -r nfname nfpkgs < <(bash -c 'source "$1" && printf "%s %s\n" "$NONFREE_NAME" "$NONFREE_PACKAGES"' _ "$repo_conf")
    local NONFREE_NAME=$nfname NONFREE_PACKAGES=$nfpkgs
    [[ -n $NONFREE_NAME && -n $NONFREE_PACKAGES ]] || { fail "nvidia paths" "repo.conf names no nonfree repository"; return; }
    w=$(mktemp -d /tmp/nonfree-e2e.XXXXXX)
    mkdir -p "$w/db"
    cp -a "${NONFREE_E2E_DBPATH:-/var/lib/pacman}/local" "$w/db/" 2>/dev/null
    {
        cat "${NONFREE_E2E_PACMAN_CONF:-/etc/pacman.conf}"
        printf '\n'
        bash "$pacman_repo" --print-nonfree
    } >"$w/pacman.conf" 2>"$w/err" || { fail "nvidia paths" "pacman-repo.sh --print-nonfree: $(cat "$w/err")"; rm -rf -- "$w"; return; }
    if [[ -n $transport ]] && ! "$transport" "$w/pacman.conf" 2>"$w/err"; then
        fail "nvidia paths" "$transport: $(cat "$w/err")"
        rm -rf -- "$w"
        return
    fi
    nf() { pacman --config "$w/pacman.conf" --dbpath "$w/db" --disable-sandbox "$@" </dev/null; }
    if nf -Sy >"$w/sy" 2>&1; then
        pass "[$NONFREE_NAME] synced on the installed system with its own section (signatures required, the system's keyring)"
    else
        fail "[$NONFREE_NAME] sync" "$(tail -n3 "$w/sy" | tr '\n' ' ')"
        rm -rf -- "$w"
        return
    fi
    names=$(nf -Slq "$NONFREE_NAME" 2>/dev/null)
    have=1
    for p in $NONFREE_PACKAGES; do grep -qxF -- "$p" <<<"$names" || have=0; done
    if ((have)); then
        pass "[$NONFREE_NAME] offers $NONFREE_PACKAGES"
    else
        fail "[$NONFREE_NAME] contents" "offers: $(tr '\n' ' ' <<<"$names")"
    fi
    # The 580 legacy row: for this system's linux, or held (said, not failed).
    mlinux=$(nf -Si nvidia-580xx 2>/dev/null | awk -F' *: *' '/^Depends On/ { print $2 }' | tr ' ' '\n' | sed -n 's/^linux=//p')
    ilinux=$(pacman -Q linux 2>/dev/null | awk '{ print $2 }')
    mapfile -t pkgs < <(nonfree_row_packages "$table" nvidia-maxwell-pascal-volta)
    if [[ -z $mlinux || -z $ilinux ]]; then
        fail "nvidia 580 row" "modules' linux '${mlinux}', this system's '${ilinux}'"
    elif [[ $mlinux != "$ilinux" ]]; then
        pass "[$NONFREE_NAME]'s modules are for linux $mlinux, this system has $ilinux: its kernel would wait for the nonfree job (ADR 0043 decision 6)"
    elif ! list=$(nf -Sp --print-format '%r %n' -- "${pkgs[@]}" 2>"$w/err"); then
        fail "nvidia 580 row on this system" "${pkgs[*]}: $(tr '\n' ' ' <"$w/err")"
    else
        local wrong=''
        for p in $NONFREE_PACKAGES; do grep -qx "$NONFREE_NAME $p" <<<"$list" || wrong+=" $p"; done
        if [[ -z $wrong ]]; then
            pass "the Maxwell, Pascal, Volta row resolves onto this system (linux $ilinux): ${pkgs[*]}, the driver from [$NONFREE_NAME]"
        else
            fail "nvidia 580 row's repository" "not from [$NONFREE_NAME]:$wrong; $(tr '\n' ';' <<<"$list")"
        fi
    fi
    mapfile -t pkgs < <(nonfree_row_packages "$table" nvidia-turing-and-newer)
    if ((${#pkgs[@]})) && nf -Sp --print-format '%n' -- "${pkgs[@]}" >/dev/null 2>"$w/err"; then
        pass "the Turing-and-newer row resolves onto this system from the snapshot: ${pkgs[*]}"
    else
        fail "nvidia open row on this system" "${pkgs[*]}: $(tr '\n' ' ' <"$w/err")"
    fi
    unset -f nf
    rm -rf -- "$w"
}
