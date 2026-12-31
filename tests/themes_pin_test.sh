#!/usr/bin/env bash
# simurvan:lane host
# ADR 0403: the themes come from simurlabs/simurvan-themes at the commit
# packaging/simurvan-themes/PKGBUILD pins. packaging/themes-pin.sh says
# which pins a branch may serve: main only a themes commit whose Check and
# Package runs passed on its main (Edge, asked of GitHub's API);
# release/X.Y only a release tag of its line (Release candidate), and only
# the final tag once the branch's version is final (Stable is Release
# candidate's bytes). The Packages build asks it before building. A
# stand-in for GitHub's API (curl), no network. Needs bash, grep, sed, jq.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
S=$ROOT/packaging/themes-pin.sh
R=$ROOT/packaging/simurvan-themes/PKGBUILD
PASS=0 FAIL=0
ok() { if eval "$2"; then PASS=$((PASS + 1)); echo "ok   $1"; else FAIL=$((FAIL + 1)); echo "FAIL $1"; fi; }
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export work

# curl: records each URL; answers the runs of COMMIT's WORKFLOW from
# $work/runs/COMMIT-WORKFLOW (a JSON list, newest first; none: no runs),
# fails as curl -f does on HTTP 500 when $work/down exists, and refuses
# any query but head_sha + branch=main + event=push.
mkdir -p "$work/bin" "$work/runs"
cat >"$work/bin/curl" <<'C'
#!/usr/bin/env bash
url=
for a; do [[ $a == http* ]] && url=$a; done
echo "$url" >>"$work/calls"
[[ ! -e $work/down ]] || exit 22
[[ $url =~ ^https://api\.test/repos/simurlabs/simurvan-themes/actions/workflows/([a-z]+)\.yml/runs\?head_sha=([0-9a-f]{40})\&branch=main\&event=push\&per_page=100$ ]] || exit 22
f=$work/runs/${BASH_REMATCH[2]}-${BASH_REMATCH[1]}
if [[ -f $f ]]; then jq '{workflow_runs: .}' "$f"; else echo '{"total_count":0,"workflow_runs":[]}'; fi
C
chmod +x "$work/bin/curl"
export PATH="$work/bin:$PATH" THEMES_PIN_API=https://api.test
G=1111111111111111111111111111111111111111 # green: Check and Package passed
P=2222222222222222222222222222222222222222 # Package failed
C=3333333333333333333333333333333333333333 # Check still running
F=4444444444444444444444444444444444444444 # Check failed, then a re-run passed
N=5555555555555555555555555555555555555555 # never pushed to main (no runs)
run() { printf '{"status":"%s","conclusion":%s,"html_url":"https://runs/%s"}' "$1" "$2" "$3"; }
for wf in check package; do echo "[$(run completed '"success"' "$G-$wf")]" >"$work/runs/$G-$wf"; done
echo "[$(run completed '"success"' 1)]" >"$work/runs/$P-check"
echo "[$(run completed '"failure"' 2)]" >"$work/runs/$P-package"
echo "[$(run in_progress null 3)]" >"$work/runs/$C-check"
echo "[$(run completed '"success"' 4)]" >"$work/runs/$C-package"
echo "[$(run completed '"success"' 5),$(run completed '"failure"' 6)]" >"$work/runs/$F-check"
echo "[$(run completed '"success"' 7)]" >"$work/runs/$F-package"

pin() { # pin VERSION [COMMIT]: a recipe pinning a commit of that version
    printf 'pkgname=simurvan-themes\npkgver=%s\npkgrel=1\n_commit=%s\n' "$1" "${2:-$G}" >"$work/PKGBUILD"
}
may() { bash "$S" check "$1" "$2" "$work/PKGBUILD" >"$work/out" 2>&1; }

pin 0.0.0.r7.g11111111
ok "main serves a green commit between tags (Edge)" "may main 0.3.0-alpha.1"
ok "... asked of both of its workflows' runs on main" "grep -c 'head_sha=$G&branch=main&event=push' '$work/calls' | grep -qx 2"
pin 0.0.0.r7.g22222222 "$P"
ok "main refuses a commit whose Package failed" "! may main 0.3.0-alpha.1 && grep -q 'package.yml passed on its main; $P: completed, failure' '$work/out'"
pin 0.0.0.r7.g33333333 "$C"
ok "main refuses a commit whose Check has not finished" "! may main 0.3.0-alpha.1 && grep -q 'check.yml.*in_progress' '$work/out'"
pin 0.0.0.r7.g44444444 "$F"
ok "main takes the latest run: a re-run that passed counts" "may main 0.3.0-alpha.1"
pin 0.0.0.r7.g55555555 "$N"
ok "main refuses a commit with no run of a push to main" "! may main 0.3.0-alpha.1 && grep -q 'no run of a push to main' '$work/out'"
pin 0.0.0.r7.g11111111
touch "$work/down"
ok "main refuses when GitHub cannot be read" "! may main 0.3.0-alpha.1 && grep -q 'refused, as an unchecked pin' '$work/out'"
pin 0.0.0.r7.g11111111 abc
ok "main refuses a recipe with no full _commit" "! may main 0.3.0-alpha.1"
: >"$work/calls"
pin 0.0.0.r7.g22222222 "$P"
ok "a branch that feeds nothing has no rule, and asks nothing" "may feat/x 0.3.0-alpha.1 && ! test -s '$work/calls'"
ok "release/0.2 asks nothing of GitHub" "! may release/0.2 0.2.0-rc.1 && ! test -s '$work/calls'"
rm -f "$work/down"
ok "release/0.2 refuses a commit between tags" "! may release/0.2 0.2.0-rc.1"
pin 0.2.0rc1.r3.gabcdef12
ok "... also one after a candidate's tag" "! may release/0.2 0.2.0-rc.2"
pin 0.2.0rc1
ok "release/0.2 serves the themes' candidate v0.2.0-rc.1" "may release/0.2 0.2.0-rc.1"
ok "... not on release/0.3 (another line)" "! may release/0.3 0.3.0-rc.1"
ok "... nor once release/0.2 is final (0.2.0)" "! may release/0.2 0.2.0"
pin 0.2.0
ok "release/0.2 at 0.2.0 serves the themes' release v0.2.0" "may release/0.2 0.2.0"
ok "... and a candidate of the branch may already serve it" "may release/0.2 0.2.0-rc.3"
pin 0.2.1
ok "a patch release of the line is the line's" "may release/0.2 0.2.1"
pin 0.20.0
ok "0.20 is not the line 0.2" "! may release/0.2 0.2.0"
pin ''
ok "a recipe with no pkgver is refused" "! may main 0.3.0"

ok "the recipe pins a full commit" "grep -Eq '^_commit=[0-9a-f]{40}$' '$R'"
ok "the recipe fetches exactly that commit" "grep -qF 'git+https://github.com/simurlabs/simurvan-themes.git#commit=\$_commit' '$R'"
ok "the recipe refuses a pkgver that is not the commit's own" "grep -qF 'pkgver is \$pkgver, but \$_commit is \$v there' '$R'"
own=$(sed -nE 's/^_commit=([0-9a-f]{40})$/\1/p' "$R")
for wf in check package; do echo "[$(run completed '"success"' "$own")]" >"$work/runs/$own-$wf"; done
ok "this checkout's own pin passes on main (its runs passed)" "bash '$S' check main 0.1.0 >/dev/null"
# shellcheck disable=SC2016  # the literal text of the workflow
ok "Packages asks before it builds, in a step of its own with a token" "grep -B12 -F 'bash packaging/themes-pin.sh check \"\$BRANCH\" \"\$version\"' '$ROOT/.github/workflows/packages.yml' | grep -qF 'GH_TOKEN: \${{ github.token }}'"
ok "... before the Build step" "awk '/themes-pin.sh check/{t=NR} /- name: Build\$/{b=NR} END{exit !(t && b && t < b)}' '$ROOT/.github/workflows/packages.yml'"
ok "Packages builds it when its version is not published" "grep -q 'for p in simurvan-themes quickshell ' '$ROOT/.github/workflows/packages.yml'"
ok "a publish keeps the published file" "grep -q '^NEVER_SAME_BYTES=\"simurvan-themes ' '$ROOT/packaging/publish-github.sh'"
ok "the ISO takes or builds it" "grep -qxF 'own_pkg simurvan-themes \"\${SIMURVAN_THEMES_CACHE:-}\"' '$ROOT/iso/build.sh'"
ok "the image installs and checks it (both lists)" "test \"\$(grep -c 'yay simurvan-themes' '$ROOT/iso/make-image.sh')\" -eq 2"
# What simurvan asks for on each architecture, read as makepkg and the
# aarch64 build (packaging/build-aarch64.sh) read it.
deps_of() { # deps_of ARCH
    # shellcheck disable=SC1090,SC2154
    bash -c 'depends=() depends_x86_64=() depends_aarch64=(); source "$1"; v="depends_$2[@]"; printf "%s\n" "${depends[@]}" "${!v}"' _ "$ROOT/packaging/simurvan/PKGBUILD" "$1"
}
ok "simurvan depends on it on x86_64" "deps_of x86_64 | grep -qx simurvan-themes"
ok "... and never on aarch64, whose copy has none" "! deps_of aarch64 | grep -qx simurvan-themes"
# Greptile on #490: a rollback that pins an older version is refused by
# publishing, so the documented rollback is a revert in simurvan-themes,
# never a revert of the bump pull request here.
ok "publishing refuses an older version" "grep -qF 'refusing to step the \$CHANNEL channel back' '$ROOT/packaging/publish-github.sh'"
for doc in docs/CHANNELS.md docs/adr/0403-themes-from-simurvan-themes.md; do
    ok "$doc rolls the themes back in simurvan-themes" "tr '\\n' ' ' <'$ROOT/$doc' | grep -qE 'back (on Edge )?is reverting the bad change in +simurvan-themes'"
    ok "... and never by reverting the bump here" "! tr '\\n' ' ' <'$ROOT/$doc' | grep -qE 'is reverting +that +pull +request'"
done
# CI on main after #490: every install of simurvan in the package and
# repository tests takes simurvan-themes as installed, main's package too
# (it depends on it since ADR 0403), or pacman cannot satisfy it there.
# Each pacman -U or -S line there that installs simurvan ($pkg, $oldpkg or
# the repository's simurvan) without "${THEMES[@]}".
# shellcheck disable=SC2016  # the literal $ and ${...} of those lines
bare_installs() {
    grep -nE 'pacman -[US] .*(\$pkg|\$oldpkg|REPO_NAME/simurvan)' "$ROOT/tests/package_test.sh" "$ROOT/tests/repo_test.sh" |
        grep -vF '"${THEMES[@]}"'
}
ok "every simurvan install in the package tests takes the themes as installed" "! bare_installs"

echo "themes pin: $PASS passed, $FAIL failed"
((FAIL == 0))
