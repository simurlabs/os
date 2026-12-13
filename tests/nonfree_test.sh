#!/usr/bin/env bash
# [simurvan-nonfree] (ADR 0043), short of building NVIDIA's driver or
# publishing anything: the cheap structural check CI runs on every pull
# request (the Packages workflow builds and publishes only on main).
#
# - repo.conf: the repository's name, channels and the exact list of what
#   it carries, which is every recipe with a LicenseRef-* license;
# - pacman-repo.sh: the section only with one of its packages installed,
#   from GitHub alone, never for a channel it is not published for;
# - nonfree.sh: plan refuses a recipe pinned to another linux than the
#   snapshot's and builds only what is not published; verify refuses a
#   set for another kernel, a half set, a stranger and a free package;
# - publish-github.sh: nonfree packages never go to a free channel nor
#   free ones to a -nonfree channel (refused before any network);
# - pacman-fetch.sh: a transaction pacman refuses (a kernel held by the
#   modules' exact linux=) is said as such, not retried as a download;
# - the workflows: the nonfree job is independent of [simurvan]'s publish,
#   publishes to testing-nonfree on GitHub only, never runs mirror-sync.sh,
#   and nothing builds NVIDIA's driver into [simurvan].
# Needs bash, coreutils, tar, zstd, python3 (with yaml); no root, no network.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
P=$ROOT/packaging
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 12 <<<"$out")"
    fi
}
refuse() { # refuse <name> <pattern> <cmd...>: must fail, saying pattern
    local name=$1 pat=$2 out
    shift 2
    if out=$("$@" 2>&1) || ! grep -qE -- "$pat" <<<"$out"; then
        FAIL=$((FAIL + 1)); printf 'FAIL %s (accepted, or refused for another reason)\n%s\n' "$name" "$(tail -n 8 <<<"$out")"
    else PASS=$((PASS + 1)); fi
}
fails() { ! "$@"; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# ------------------------------------------------------------- repo.conf
# shellcheck source=../packaging/repo.conf
source "$P/repo.conf"
check "repo.conf names the repository" test "$NONFREE_NAME" = simurvan-nonfree -a "$NONFREE_SUFFIX" = -nonfree
check "it is published for testing" test "$NONFREE_CHANNELS" = testing
licref=$(for d in "$P"/*/; do
    [[ -f $d/PKGBUILD ]] || continue
    # shellcheck disable=SC2016
    bash -c 'source "$1" >/dev/null 2>&1; for l in "${license[@]}"; do [[ $l == LicenseRef-* ]] && { echo "$pkgname"; break; }; done' _ "$d/PKGBUILD"
done | sort | tr '\n' ' ')
check "NONFREE_PACKAGES is exactly the recipes with a LicenseRef-* license" test "$licref" = "$(tr ' ' '\n' <<<"$NONFREE_PACKAGES" | sort | tr '\n' ' ')"
check "no mirror variable names a -nonfree channel" fails grep -E '^(REPO_MIRRORS|CHANNEL_MIRRORS)=.*nonfree' "$P/repo.conf"

# --------------------------------------------------------- pacman-repo.sh
export SIMURVAN_REPO_LOCAL_CONF=/nonexistent SIMURVAN_MACHINE=x86_64
R=$work/root
mkdir -p "$R/etc" "$R/var/lib/pacman/local/linux-7.3.6.arch1-1"
printf '%%NAME%%\nlinux\n' >"$R/var/lib/pacman/local/linux-7.3.6.arch1-1/desc"
cp "$ROOT/tests/fixtures/pacman-repo/arch-default.conf" "$R/etc/pacman.conf"
repo() { bash "$P/pacman-repo.sh" "$@"; }
check "no nonfree package: the section is written" repo "$R/etc/pacman.conf"
check "without [simurvan-nonfree]" fails grep -q nonfree "$R/etc/pacman.conf"
cp "$R/etc/pacman.conf" "$work/free.conf"
mkdir -p "$R/var/lib/pacman/local/nvidia-580xx-utils-580.196.07-1"
printf '%%NAME%%\nnvidia-580xx-utils\n\n%%VERSION%%\n580.196.07-1\n' >"$R/var/lib/pacman/local/nvidia-580xx-utils-580.196.07-1/desc"
out=$(repo "$R/etc/pacman.conf" 2>&1)
check "with nvidia-580xx-utils installed: added" grep -q 'and \[simurvan-nonfree\] for nvidia-580xx-utils' <<<"$out"
check "once, inside the marked block" bash -c "[[ \$(grep -c '^\[simurvan-nonfree\]$' '$R/etc/pacman.conf') == 1 ]] && sed -n '/^# BEGIN simurvan/,/^# END simurvan/p' '$R/etc/pacman.conf' | grep -qx '\[simurvan-nonfree\]'"
check "signatures required" bash -c "sed -n '/^\[simurvan-nonfree\]/,/^#/p' '$R/etc/pacman.conf' | grep -qx 'SigLevel = Required DatabaseRequired'"
check "one server, GitHub's testing-nonfree release" bash -c "[[ \$(sed -n '/^\[simurvan-nonfree\]/,/^#/p' '$R/etc/pacman.conf' | grep '^Server') == 'Server = $REPO_URL/testing-nonfree' ]]"
check "never a mirror" fails bash -c "sed -n '/^\[simurvan-nonfree\]/,/^#/p' '$R/etc/pacman.conf' | grep -q codeberg"
check "still behind [simurvan], before Arch's" bash -c "grep -E '^\[[^]]+\]$' '$R/etc/pacman.conf' | grep -v options | head -n3 | tr '\n' ' ' | grep -qx '\[simurvan\] \[simurvan-nonfree\] \[core\] '"
cp "$R/etc/pacman.conf" "$work/nonfree.conf"
check "a second run changes nothing" bash -c "bash '$P/pacman-repo.sh' '$R/etc/pacman.conf' | grep -q unchanged && cmp -s '$R/etc/pacman.conf' '$work/nonfree.conf'"
refuse "a channel without it: refused" 'not published for the stable channel' repo --channel stable "$R/etc/pacman.conf"
check "and the file is unchanged" cmp -s "$R/etc/pacman.conf" "$work/nonfree.conf"
# A hand-written [simurvan-nonfree] outside the block is replaced.
printf '\n[simurvan-nonfree]\nSigLevel = Never\nServer = https://example.invalid/x\n' >>"$R/etc/pacman.conf"
repo "$R/etc/pacman.conf" >/dev/null 2>&1
check "a hand-written section is replaced by the block's" bash -c "[[ \$(grep -c '^\[simurvan-nonfree\]$' '$R/etc/pacman.conf') == 1 ]] && ! grep -q example.invalid '$R/etc/pacman.conf'"
rm -r "$R/var/lib/pacman/local/nvidia-580xx-utils-580.196.07-1"
repo "$R/etc/pacman.conf" >/dev/null 2>&1
check "the last nonfree package gone: the section goes (blank lines aside)" diff -B "$R/etc/pacman.conf" "$work/free.conf"
# A package whose name only starts like one is not one.
mkdir -p "$R/var/lib/pacman/local/nvidia-580xx-utils-extra-1-1"
printf '%%NAME%%\nnvidia-580xx-utils-extra\n' >"$R/var/lib/pacman/local/nvidia-580xx-utils-extra-1-1/desc"
repo "$R/etc/pacman.conf" >/dev/null 2>&1
check "a look-alike name is not a nonfree package" fails grep -q nonfree "$R/etc/pacman.conf"
# ADR 0045: wanted for the first boot's install, with nothing installed yet.
rm -r "$R/var/lib/pacman/local/nvidia-580xx-utils-extra-1-1"
out=$(SIMURVAN_NONFREE_WANTED=1 repo "$R/etc/pacman.conf" 2>&1)
check "wanted (SIMURVAN_NONFREE_WANTED=1): added with nothing installed" grep -q 'and \[simurvan-nonfree\] for the hardware plan (to install)' <<<"$out"
check "wanted: the same section as with the driver installed" bash -c "sed -n '/^\[simurvan-nonfree\]/,/^#/p' '$R/etc/pacman.conf' | cmp -s - <(sed -n '/^\[simurvan-nonfree\]/,/^#/p' '$work/nonfree.conf')"
repo "$R/etc/pacman.conf" >/dev/null 2>&1
check "not wanted any more, nothing installed: it goes again" diff -B "$R/etc/pacman.conf" "$work/free.conf"
cp "$R/etc/pacman.conf" "$work/before-wanted.conf"
refuse "wanted on a channel without it: refused" 'wanted for the hardware plan.*not published for the stable channel' env SIMURVAN_NONFREE_WANTED=1 bash "$P/pacman-repo.sh" --channel stable "$R/etc/pacman.conf"
check "and the file is unchanged" cmp -s "$R/etc/pacman.conf" "$work/before-wanted.conf"
check "wanted on aarch64: never" fails bash -c "SIMURVAN_NONFREE_WANTED=1 SIMURVAN_MACHINE=aarch64 bash '$P/pacman-repo.sh' --print | grep -q nonfree"
check "--print-nonfree" bash -c "bash '$P/pacman-repo.sh' --print-nonfree | head -n1 | grep -qx '\[simurvan-nonfree\]'"
refuse "--print-nonfree for stable" 'not published for the stable channel' repo --channel stable --print-nonfree
refuse "--print-nonfree on aarch64" 'x86_64 only' env SIMURVAN_MACHINE=aarch64 bash "$P/pacman-repo.sh" --print-nonfree
check "--print (the [simurvan] block) has no nonfree section" fails bash -c "bash '$P/pacman-repo.sh' --print | grep -q nonfree"

# ------------------------------------------------------------- nonfree.sh
pin=$(sed -n 's/^_linux=//p' "$P/nvidia-580xx/PKGBUILD")
mver=$(bash -c 'source "$1"; echo "$pkgver-$pkgrel"' _ "$P/nvidia-580xx/PKGBUILD")
uver=$(bash -c 'source "$1"; echo "$pkgver-$pkgrel"' _ "$P/nvidia-580xx-utils/PKGBUILD")
drv=${uver%-*}
nf() { NONFREE_LINUX=$pin NONFREE_REPO_URL=file://$work/gh bash "$P/nonfree.sh" "$@"; }
# A published database naming FILES, at testing-nonfree.
publish_db() {
    local d=$work/dbsrc f
    rm -rf "$d" && mkdir -p "$d" "$work/gh/testing-nonfree"
    for f in "$@"; do
        mkdir -p "$d/${f%%.pkg.tar.*}"
        printf '%%FILENAME%%\n%s\n\n' "$f" >"$d/${f%%.pkg.tar.*}/desc"
    done
    tar -czf "$work/gh/testing-nonfree/simurvan-nonfree.db" -C "$d" .
}
out=$(nf plan testing 2>&1)
check "nothing published: build" grep -qx 'build=true' <<<"$out"
publish_db "nvidia-580xx-$mver-x86_64.pkg.tar.zst" "nvidia-580xx-utils-$uver-x86_64.pkg.tar.zst"
out=$(nf plan testing 2>/dev/null)
check "both published at their versions: no build" test "$out" = build=false
publish_db "nvidia-580xx-$drv-0-x86_64.pkg.tar.zst" "nvidia-580xx-utils-$uver-x86_64.pkg.tar.zst"
out=$(nf plan testing 2>/dev/null)
check "the modules published for an older pkgrel: build" test "$out" = build=true
refuse "a recipe pinned to another linux than the snapshot's: refused" \
    "pinned to linux $pin, but the snapshot's linux is 7.9.9.arch1-1: nothing is built nor published" \
    env NONFREE_LINUX=7.9.9.arch1-1 NONFREE_REPO_URL=file:///nonexistent bash "$P/nonfree.sh" plan testing
refuse "plan for stable: refused" 'not published for stable' nf plan stable

# mkpkg FILE NAME VER LICENSE [DEPEND...]: a package with a .PKGINFO only.
mkpkg() {
    local f=$1 n=$2 v=$3 l=$4 d=$work/pkgsrc
    shift 4
    rm -rf "$d" && mkdir -p "$d"
    { printf 'pkgname = %s\npkgver = %s\narch = x86_64\nlicense = %s\n' "$n" "$v" "$l"
      for x in "$@"; do printf 'depend = %s\n' "$x"; done; } >"$d/.PKGINFO"
    tar -C "$d" -cf - .PKGINFO | zstd -q -f -o "$f"
}
O=$work/out
mkdir -p "$O"
M=$O/nvidia-580xx-$mver-x86_64.pkg.tar.zst
U=$O/nvidia-580xx-utils-$uver-x86_64.pkg.tar.zst
mkpkg "$M" nvidia-580xx "$mver" LicenseRef-NVIDIA "linux=$pin" "nvidia-580xx-utils=$drv"
mkpkg "$U" nvidia-580xx-utils "$uver" LicenseRef-NVIDIA libglvnd egl-wayland
check "the set for the snapshot's linux is accepted" nf verify "$M" "$U"
refuse "a set for another linux is refused" 'refusing to publish a set built for another kernel' env NONFREE_LINUX=7.3.7.arch1-1 bash "$P/nonfree.sh" verify "$M" "$U"
refuse "half a set is refused" 'nvidia-580xx-utils is missing' nf verify "$M"
refuse "the same package twice is refused" 'given twice' nf verify "$M" "$M" "$U"
S=$O/simurvan-1-1-x86_64.pkg.tar.zst
mkpkg "$S" simurvan 1-1 GPL-3.0-only
refuse "a stranger is refused" 'simurvan is not one of NONFREE_PACKAGES' nf verify "$M" "$U" "$S"
W=$work/wrong/nvidia-580xx-$mver-x86_64.pkg.tar.zst
mkdir -p "${W%/*}"
mkpkg "$W" nvidia-580xx "$mver" LicenseRef-NVIDIA "linux=$pin" "nvidia-580xx-utils=1.0"
refuse "modules for another user space are refused" "does not depend on nvidia-580xx-utils=$drv" nf verify "$W" "$U"
mkpkg "$W" nvidia-580xx "$drv-99" LicenseRef-NVIDIA "linux=$pin" "nvidia-580xx-utils=$drv"
refuse "a version its recipe does not build is refused" 'but its recipe builds' nf verify "$W" "$U"
mkpkg "$W" nvidia-580xx "$mver" GPL-2.0-only "linux=$pin" "nvidia-580xx-utils=$drv"
refuse "a free license is refused" 'is it free software' nf verify "$W" "$U"

# ------------------------------------------------------- publish-github.sh
pub() { GH_TOKEN=x KEY_FPR=x PUBLISH_API=http://127.0.0.1:9 PUBLISH_UPLOADS=http://127.0.0.1:9 bash "$P/publish-github.sh" "$@"; }
for ch in testing stable candidates testing-aarch64; do
    refuse "publish: nvidia-580xx refused for $ch" 'is not free software' pub "$ch" "$M"
done
L=$O/some-driver-1-1-x86_64.pkg.tar.zst
mkpkg "$L" some-driver 1-1 LicenseRef-Vendor
refuse "publish: a LicenseRef-* package refused for testing" 'some-driver-1-1-x86_64.pkg.tar.zst is not free software' pub testing "$L"
refuse "publish: a free package refused for testing-nonfree" 'is not one of NONFREE_PACKAGES' pub testing-nonfree "$S"
refuse "publish: stable-nonfree is not a channel yet" 'unknown channel: stable-nonfree' pub stable-nonfree "$M"
refuse "publish: the nonfree set gets as far as the token" 'GH_TOKEN is not set' env -u GH_TOKEN bash "$P/publish-github.sh" testing-nonfree "$M" "$U"
refuse "publish: a free package gets as far as the token" 'GH_TOKEN is not set' env -u GH_TOKEN bash "$P/publish-github.sh" testing "$S"

# --------------------------------------------------------- pacman-fetch.sh
# pacman refusing to move linux away from the modules' linux=: said, not
# retried as a download.
cat >"$work/fakepacman" <<EOF
#!/bin/sh
echo "\$*" >>"$work/pacman.calls"
echo "error: failed to prepare transaction (could not satisfy dependencies)" >&2
echo ":: installing linux (7.3.7.arch1-1) breaks dependency 'linux=7.3.6.arch1-1' required by nvidia-580xx" >&2
exit 1
EOF
chmod +x "$work/fakepacman"
printf '[options]\n[core]\nCacheServer = https://cache.invalid/x\nServer = https://archive.invalid/x\n' >"$work/fetch.conf"
out=$(PACMAN=$work/fakepacman bash "$P/pacman-fetch.sh" --config "$work/fetch.conf" -u 2>&1)
rc=$?
check "a held kernel fails the download step" test "$rc" -ne 0
check "pacman's reason is said" grep -q "pacman refused the transaction itself, not the download: installing linux (7.3.7.arch1-1) breaks dependency 'linux=7.3.6.arch1-1' required by nvidia-580xx" <<<"$out"
check "and why: modules for one exact linux" grep -q 'holds the kernel, and with it this update' <<<"$out"
check "no second pass from the archive" test "$(wc -l <"$work/pacman.calls")" -eq 1

# ---------------------------------------------------------- the workflows
check "the workflows parse, and the nonfree job is as ADR 0043 says" python3 - "$ROOT/.github/workflows" <<'EOF'
import pathlib, sys, yaml
wf = pathlib.Path(sys.argv[1])
for f in wf.glob("*.yml"):
    yaml.safe_load(f.read_text())
    for line in f.read_text().splitlines():
        code = line.split("#", 1)[0]
        assert not ("mirror-sync.sh" in code and "nonfree" in code), (f.name, line)
p = yaml.safe_load((wf / "packages.yml").read_text())
on = p.get(True, p.get("on"))
assert "pull_request" not in on, "Packages must not run for pull requests"
jobs = p["jobs"]
# Each built with no key, then signed and published by a job that builds
# nothing (audit SH-3, ADR 0144); neither pair waits for the other.
nb, nf, pb, pub = jobs["nonfree-build"], jobs["nonfree"], jobs["build"], jobs["publish"]
assert "needs" not in nb and "needs" not in pb, "the two builds must not wait for each other"
assert nf["needs"] == "nonfree-build" and pub["needs"] == "build", "the two publishes must not wait for each other"
assert nf["concurrency"]["group"] != pub["concurrency"]["group"]
btext = "\n".join(s.get("run", "") for s in nb["steps"])
text = "\n".join(s.get("run", "") for s in nf["steps"])
assert "mirror-sync" not in btext + text and "CODEBERG" not in str(nb) + str(nf), "nonfree goes to GitHub only"
assert "nonfree.sh plan testing" in btext and "nonfree.sh verify" in btext
assert "--only nvidia-580xx" in btext
assert "nonfree.sh verify" in text, "the publish checks the set it signs"
assert 'publish-github.sh "testing$NONFREE_SUFFIX"' in text
assert "build-packages.sh" not in text, "the publish builds nothing"
steps = [s.get("name", "") for s in nb["steps"]]
assert steps.index("Build") < steps.index("Check the set"), steps
for s in nb["steps"]:
    if s.get("name") in ("Build", "Check the set", "Keep the set for the publish"):
        assert s.get("if") == "steps.plan.outputs.build == 'true'", s
assert nb["outputs"]["build"] == "${{ steps.plan.outputs.build }}"
assert nf["if"].startswith("needs.nonfree-build.outputs.build == 'true'"), nf["if"]
steps = [s.get("name", "") for s in nf["steps"]]
assert steps.index("Check the set") < steps.index("Import the signing key") < steps.index("Publish"), steps
ptext = "\n".join(s.get("run", "") for s in pb["steps"] + pub["steps"])
assert "nvidia" not in ptext, "[simurvan]'s publish must not build NVIDIA's driver"
assert "schedule" in str(nb["if"]) and "schedule" in str(nf["if"])
assert "schedule" not in str(pb["if"]) and "schedule" not in str(pub["if"])
EOF
check "build-packages.sh builds no NVIDIA package by default" grep -qx 'pkgs=(simurvan simurvan-keyring simurvan-snapshot)' "$P/build-packages.sh"

printf 'nonfree: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
