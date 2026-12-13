#!/usr/bin/env bash
# The signing keys never reach build code (audit SH-3, ADR 0144):
#
# - no job that builds (build-packages.sh, build-aarch64.sh, makepkg,
#   cargo, iso/build.sh, mkarchiso) references a signing secret, except
#   ISO's release-build, which signs the medium manifest mid-build (ADR
#   0144 decision 4): that one only on a v* tag, in the release
#   environment, with the release subkey alone;
# - every job that references a signing secret runs in an environment,
#   the one its secret belongs to (REPO_SIGNING_SUBKEY: testing or stable;
#   RELEASE_SIGNING_SUBKEY: release), and no workflow names the old
#   PKG_SIGNING_KEY or any other signing secret;
# - each build job and the job that signs what it made are split the way
#   the ADR says (Packages, Packages (aarch64), ISO), the artifact between
#   them short-lived;
# - packaging/import-signing-key.sh takes a signing-subkey-only export
#   (primary stubbed), still holds the primary fingerprint to the one
#   named, signs with the subkey, refuses a wrong, missing or certify-only
#   key, and exports the least that signs.
#
# Needs bash, python3 with PyYAML, gpg.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1 out
    shift
    if out=$("$@" 2>&1); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n%s\n' "$name" "$(tail -n 25 <<<"$out")"
    fi
}
fails() { ! "$@"; }
W=$(mktemp -d)
trap 'gpgconf --homedir "$W/g" --kill all 2>/dev/null; rm -rf -- "$W"' EXIT

# ------------------------------------------------------------ workflows
check "no build job holds a signing secret; every job that holds one is in its environment (audit SH-3)" python3 - "$ROOT"/.github/workflows/*.yml <<'PY'
import re, sys, yaml
BUILD = re.compile(r"build-packages\.sh|build-aarch64\.sh|\bmakepkg\b|\bcargo\b|iso/build\.sh|\bmkarchiso\b")
SECRET = re.compile(r"secrets\.([A-Za-z0-9_]*(?:SIGN|GPG|PGP|_KEY\b)[A-Za-z0-9_]*)")
ENVS = {"REPO_SIGNING_SUBKEY": {"testing", "stable"}, "RELEASE_SIGNING_SUBKEY": {"release"}}
# The one job that builds and holds a key (ADR 0144 decision 4).
MEDIUM = ("iso.yml", "release-build")
bad, holders = [], set()
for f in sys.argv[1:]:
    name = f.rsplit("/", 1)[1]
    w = yaml.safe_load(open(f))
    wtext = yaml.safe_dump({k: v for k, v in w.items() if k != "jobs"})
    for m in SECRET.finditer(wtext):
        bad.append(f"{name}: {m.group(1)} outside a job")
    for jn, j in (w.get("jobs") or {}).items():
        text = yaml.safe_dump(j)
        secrets = {m.group(1) for m in SECRET.finditer(text)}
        signing = {s for s in secrets if "SIGN" in s or "GPG" in s or "PGP" in s}
        for s in secrets - signing:
            if s not in ("PKGS_TOKEN", "CODEBERG_TOKEN"):
                bad.append(f"{name} job {jn}: unexpected secret {s}")
        if not signing:
            continue
        holders.add((name, jn))
        for s in signing - set(ENVS):
            bad.append(f"{name} job {jn}: signing secret {s} is not one of {sorted(ENVS)} (PKG_SIGNING_KEY is gone)")
        env = j.get("environment")
        env = env.get("name") if isinstance(env, dict) else env
        if not env:
            bad.append(f"{name} job {jn}: holds {sorted(signing)} with no environment")
        elif "${{" in str(env):
            bad.append(f"{name} job {jn}: its environment is an expression ({env}); name it")
        for s in signing & set(ENVS):
            if env and env not in ENVS[s]:
                bad.append(f"{name} job {jn}: {s} in environment {env}, not {sorted(ENVS[s])}")
        # What runs, less the lines that install tools (apt-get's
        # `makepkg` package, pacman's `rust`): an install is not a build.
        runs = "\n".join(st.get("run") or "" for st in j.get("steps") or []).replace("\\\n", " ")
        runs = "\n".join(l for l in runs.splitlines() if not re.search(r"apt-get|apt-install\.sh|pacman(-fetch\.sh)? .*-S|pacman-fetch\.sh", l))
        uses = " ".join(str(st.get("uses", "")) for st in j.get("steps") or [])
        if BUILD.search(runs) or "rust-toolchain" in uses:
            if (name, jn) != MEDIUM:
                bad.append(f"{name} job {jn}: builds ({BUILD.search(runs).group(0) if BUILD.search(runs) else uses}) and holds {sorted(signing)}")
            elif signing != {"RELEASE_SIGNING_SUBKEY"} or env != "release" or j.get("if") != "startsWith(github.ref, 'refs/tags/v')":
                bad.append(f"{name} job {jn}: the medium build holds {sorted(signing)} in {env}, if {j.get('if')!r}")
want = {
    ("packages.yml", "publish"), ("packages.yml", "nonfree"), ("packages.yml", "hardware-kernels-publish"),
    ("packages-aarch64.yml", "publish"), ("aarch64-publish.yml", "publish"), ("promote.yml", "reconcile"),
    ("iso.yml", "release-build"), ("iso.yml", "sign"),
}
if holders != want:
    bad.append(f"the jobs holding a signing key are {sorted(holders)}, not {sorted(want)}")
assert not bad, "\n".join(bad)
PY

check "each environment is the one ADR 0144 names for its job" python3 - "$ROOT/.github/workflows" <<'PY'
import sys, yaml
d = sys.argv[1]
def job(f, j):
    return yaml.safe_load(open(f"{d}/{f}"))["jobs"][j]
want = {
    ("packages.yml", "publish"): "testing", ("packages.yml", "nonfree"): "testing",
    ("packages.yml", "hardware-kernels-publish"): "testing", ("packages-aarch64.yml", "publish"): "testing",
    ("aarch64-publish.yml", "publish"): "testing", ("promote.yml", "reconcile"): "stable",
    ("iso.yml", "release-build"): "release", ("iso.yml", "sign"): "release",
}
bad = [f"{f} {j}: environment {job(f, j).get('environment')!r}, not {e}" for (f, j), e in want.items() if job(f, j).get("environment") != e]
assert not bad, "\n".join(bad)
PY

check "Packages builds with no key and publishes from the artifact, inside the publish lock" python3 - "$ROOT/.github/workflows/packages.yml" <<'PY'
import sys, yaml
jobs = yaml.safe_load(open(sys.argv[1]))["jobs"]
def runs(j):
    return "\n".join(s.get("run") or "" for s in jobs[j]["steps"])
def uses(j, a):
    return [s for s in jobs[j]["steps"] if str(s.get("uses", "")).startswith(a)]
bad = []
for build, pub, art in (("build", "publish", "packages"), ("nonfree-build", "nonfree", "packages-nonfree"),
                        ("hardware-kernels-build", "hardware-kernels-publish", None)):
    if "build-packages.sh" not in runs(build):
        bad.append(f"{build} does not build")
    if jobs[build].get("permissions") not in (None, {"contents": "read"}):
        bad.append(f"{build}: permissions {jobs[build].get('permissions')}")
    if "secrets." in yaml.safe_dump(jobs[build]):
        bad.append(f"{build}: names a secret")
    up = uses(build, "actions/upload-artifact@")
    if not up or not all(int((u.get("with") or {}).get("retention-days", 90)) <= 7 for u in up):
        bad.append(f"{build}: no short-lived artifact")
    needs = jobs[pub].get("needs")
    needs = [needs] if isinstance(needs, str) else needs or []
    if build not in needs:
        bad.append(f"{pub} does not need {build}")
    if not uses(pub, "actions/download-artifact@"):
        bad.append(f"{pub} does not download what {build} made")
    if art and [(u.get("with") or {}).get("name") for u in uses(build, "actions/upload-artifact@")] != [art]:
        bad.append(f"{build}: artifact is not {art}")
    if art and [(u.get("with") or {}).get("name") for u in uses(pub, "actions/download-artifact@")] != [art]:
        bad.append(f"{pub}: does not download {art}")
    if "import-signing-key.sh" not in runs(pub) or "publish-github.sh" not in runs(pub):
        bad.append(f"{pub}: does not import the key and publish")
    if "group: packages-publish" in yaml.safe_dump(jobs[build].get("concurrency") or {}):
        bad.append(f"{build}: holds the publish lock")
for pub in ("publish", "hardware-kernels-publish"):
    c = jobs[pub].get("concurrency") or {}
    if c.get("group") != "packages-publish" or c.get("queue") != "max" or c.get("cancel-in-progress") is not False:
        bad.append(f"{pub}: concurrency {c}")
    if "mirror-sync.sh testing" not in runs(pub):
        bad.append(f"{pub}: no mirror step")
# The [simurvan] builds run one at a time in commit order, so their
# publishes join the publish lock in that order.
c = jobs["build"].get("concurrency") or {}
if c.get("group") == "packages-publish" or c.get("queue") != "max" or c.get("cancel-in-progress") is not False:
    bad.append(f"build: concurrency {c}")
assert not bad, "\n".join(bad)
PY

check "Packages (aarch64) builds on pull requests with no key; only main's publish job signs" python3 - "$ROOT/.github/workflows/packages-aarch64.yml" <<'PY'
import sys, yaml
jobs = yaml.safe_load(open(sys.argv[1]))["jobs"]
b, p = jobs["build"], jobs["publish"]
brun = "\n".join(s.get("run") or "" for s in b["steps"])
prun = "\n".join(s.get("run") or "" for s in p["steps"])
assert "build-aarch64.sh" in brun and "secrets." not in yaml.safe_dump(b), "build"
assert "publish-github.sh" not in brun and "mirror-sync" not in brun, "the build publishes"
assert p["needs"] == "build", p["needs"]
assert "pull_request" in p["if"] and "refs/heads/main" in p["if"], p["if"]
assert "privileged" not in str(p.get("container")), p.get("container")
assert "build-aarch64.sh" not in prun and "makepkg " not in prun.replace("makepkg gnupg", ""), prun
assert any(str(s.get("uses", "")).startswith("actions/download-artifact@") for s in p["steps"])
assert "publish-github.sh testing-aarch64" in prun and "mirror-sync.sh testing-aarch64" in prun
PY

check "ISO: a build by hand holds no key; a tag's ISO is signed by a job that builds nothing" python3 - "$ROOT/.github/workflows/iso.yml" <<'PY'
import sys, yaml
jobs = yaml.safe_load(open(sys.argv[1]))["jobs"]
TAG = "startsWith(github.ref, 'refs/tags/v')"
b, r, s, p = jobs["build"], jobs["release-build"], jobs["sign"], jobs["publish"]
assert b["if"] == "${{ !startsWith(github.ref, 'refs/tags/v') }}", b["if"]
assert "secrets." not in yaml.safe_dump(b) and "environment" not in b, "the build by hand holds a key"
assert r["if"] == TAG and r["environment"] == "release", (r.get("if"), r.get("environment"))
# The two builds are the same build: every step but the release key's.
key = lambda st: "SIGNING_SUBKEY" in yaml.safe_dump(st) or "medium-key.gpg" in yaml.safe_dump(st)
assert [st for st in b["steps"]] == [st for st in r["steps"] if not key(st)], "the release build is not the build plus its key"
imp = [st for st in r["steps"] if "RELEASE_SIGNING_SUBKEY" in yaml.safe_dump(st)]
assert len(imp) == 1 and "EXPORT_TO=" in imp[0]["run"], "the medium gets the exported subkeys"
names = [st.get("name", "") for st in r["steps"]]
assert names.index("Import the release signing key") < names.index("Build the ISO (release compression)") < names.index("Forget the exported key")
assert r["steps"][names.index("Forget the exported key")].get("if") == "always()"
assert "release-iso.sh sign" not in yaml.safe_dump(r), "the privileged build signs the ISO"
assert s["needs"] == "release-build" and s["if"] == TAG and s["environment"] == "release"
assert "container" not in s and "options" not in yaml.safe_dump(s), "the signing job is unprivileged"
srun = "\n".join(st.get("run") or "" for st in s["steps"])
for word in ("iso/build.sh", "pacman ", "makepkg", "cargo", "mkarchiso"):
    assert word not in srun, f"the signing job runs {word}"
assert "release-iso.sh sign" in srun and "import-signing-key.sh" in srun
assert s["permissions"] == {"actions": "read"}, s["permissions"]
assert p["needs"] == "sign" and p["if"] == TAG and "environment" not in p
assert "secrets." not in yaml.safe_dump(p), "publish holds a secret"
PY

check "Promote: only reconcile signs, in stable" python3 - "$ROOT/.github/workflows/promote.yml" <<'PY'
import sys, yaml
jobs = yaml.safe_load(open(sys.argv[1]))["jobs"]
for jn, j in jobs.items():
    has = "SIGNING_SUBKEY" in yaml.safe_dump(j)
    assert has == (jn == "reconcile"), jn
assert jobs["reconcile"]["environment"] == "stable"
PY

check "ADR 0144 names the three environments, their branches and reviewer" python3 - "$ROOT/docs/adr" <<'PY'
import glob, re, sys
f = glob.glob(f"{sys.argv[1]}/0144-*.md")
assert len(f) == 1, f
t = open(f[0]).read()
for w in ("`testing`", "`stable`", "`release`", "itscallssh", "REPO_SIGNING_SUBKEY", "RELEASE_SIGNING_SUBKEY", "SH-3", "export-secret-subkeys"):
    assert w in t, w
assert re.search(r"^- Status: ", t, re.M)
idx = open(f"{sys.argv[1]}/README.md").read()
assert "[0144](" + f[0].rsplit("/", 1)[1] + ")" in idx
PY

# --------------------------------------------------- import-signing-key.sh
IMPORT=$ROOT/packaging/import-signing-key.sh
G=$W/g
mkdir -m700 "$G"
gpg_() { GNUPGHOME=$G gpg --batch --quiet "$@" 2>/dev/null; }
gpg_ --passphrase '' --quick-gen-key 'Test signing <t@test.invalid>' ed25519 cert 1y
FPR=$(gpg_ --with-colons --list-keys t@test.invalid | awk -F: '$1 == "fpr" { print $10; exit }')
gpg_ --passphrase '' --quick-add-key "$FPR" ed25519 sign 1y
SUB=$(gpg_ --with-colons --list-keys "$FPR" | awk -F: '$1 == "sub" { s = 1; next } s && $1 == "fpr" { print $10; exit }')
gpg_ --armor --export-secret-subkeys "$FPR" >"$W/subkeys.asc"
gpg_ --armor --export-secret-keys "$FPR" >"$W/whole.asc"
gpg_ --armor --export "$FPR" >"$W/public.asc"
# A primary that only certifies, its signing subkey's secret left out.
gpg_ --armor --export-secret-subkeys "$FPR!" >"$W/certonly.asc"
gpg_ --passphrase '' --quick-gen-key 'Other <o@test.invalid>' ed25519 sign 1y
OTHER=$(gpg_ --with-colons --list-keys o@test.invalid | awk -F: '$1 == "fpr" { print $10; exit }')
gpg_ --armor --export-secret-keys "$OTHER" >"$W/other.asc"
check "the test keys were made" test -n "$FPR" -a -n "$SUB" -a -n "$OTHER" -a -s "$W/subkeys.asc"

# imp NAME FILE [VAR=VALUE...]: run the import into a fresh keyring.
imp() {
    local n=$1 f=$2
    shift 2
    rm -rf -- "${W:?}/${n:?}"
    mkdir -m700 "$W/$n"
    env GNUPGHOME="$W/$n" KEY="$(cat -- "$f" 2>/dev/null)" KEY_FPR="$FPR" "$@" bash "$IMPORT" >"$W/$n.out" 2>&1
}
check "a subkey-only export imports" imp sub "$W/subkeys.asc"
check "its primary is a stub (sec#)" bash -c "GNUPGHOME='$W/sub' gpg --batch --list-secret-keys '$FPR' 2>/dev/null | grep -q '^sec#'"
check "gpg --list-secret-keys FPR succeeds with the stubbed primary" env GNUPGHOME="$W/sub" gpg --batch --list-secret-keys "$FPR"
check "it says no warning" fails grep -q '::warning::' "$W/sub.out"
echo data >"$W/data"
check "signing with the primary fingerprint signs with the subkey" bash -c "
    GNUPGHOME='$W/sub' gpg --batch --yes --local-user '$FPR' --detach-sign -o '$W/data.sig' '$W/data' 2>/dev/null &&
    mkdir -m700 '$W/v' && GNUPGHOME='$W/v' gpg --batch --quiet --import '$W/public.asc' 2>/dev/null &&
    GNUPGHOME='$W/v' gpg --batch --status-fd 1 --verify '$W/data.sig' '$W/data' 2>/dev/null |
        grep -qx '\[GNUPG:\] VALIDSIG $SUB .* $FPR'"
check "the stubbed primary cannot certify (extend the key)" fails env GNUPGHOME="$W/sub" gpg --batch --yes --pinentry-mode loopback --passphrase '' --quick-set-expire "$FPR" 2y
check "a whole secret key still imports" imp whole "$W/whole.asc"
check "... with a warning to store the subkeys only" grep -q "::warning::REPO_SIGNING_SUBKEY holds the primary key's secret" "$W/whole.out"
check "the body without its armor lines imports" imp bare <(sed '/^-----/d' "$W/subkeys.asc")
check "a missing secret fails" fails imp none /dev/null
check "... naming the secret and its environment" grep -q '::error::the REPO_SIGNING_SUBKEY secret is missing: it is a secret of this job' "$W/none.out"
check "... by the name it is given" bash -c "env GNUPGHOME='$W/g2' KEY= KEY_NAME=RELEASE_SIGNING_SUBKEY KEY_FPR='$FPR' bash '$IMPORT' 2>&1 | grep -q 'the RELEASE_SIGNING_SUBKEY secret is missing'"
check "another key fails" fails imp other "$W/other.asc"
check "... saying which key was wanted" grep -q "holds no secret of the key $FPR" "$W/other.out"
check "a key whose signing subkey's secret is missing fails" fails imp cert "$W/certonly.asc"
check "... saying its signing subkey's secret is missing" grep -q "holds no secret of the key $FPR named in packaging/repo.conf (another key, or its signing subkey's secret left out)" "$W/cert.out"
check "the subkey's own fingerprint is not taken for the primary's" fails imp asub "$W/subkeys.asc" KEY_FPR="$SUB"
check "not a key fails" fails imp junk <(echo 'not a key')
mkdir -m700 "$W/d2"
check "the fingerprint defaults to repo.conf's REPO_KEY_FPR, and is held to it" bash -c "env GNUPGHOME='$W/d2' KEY=\"\$(cat '$W/subkeys.asc')\" bash '$IMPORT' 2>&1 | grep -q \"holds no secret of the key \$(. '$ROOT/packaging/repo.conf'; echo \"\$REPO_KEY_FPR\")\""
check "EXPORT_TO writes the subkeys of a whole key, the primary stubbed" bash -c "
    rm -rf '$W/e' '$W/e2' && mkdir -m700 '$W/e' '$W/e2' &&
    GNUPGHOME='$W/e' KEY=\"\$(cat '$W/whole.asc')\" KEY_FPR='$FPR' EXPORT_TO='$W/medium.gpg' bash '$IMPORT' >/dev/null 2>&1 &&
    test \"\$(stat -c %a '$W/medium.gpg')\" = 600 &&
    GNUPGHOME='$W/e2' gpg --batch --quiet --import '$W/medium.gpg' 2>/dev/null &&
    GNUPGHOME='$W/e2' gpg --batch --with-colons --list-secret-keys '$FPR' | awk -F: '\$1 == \"sec\" { exit \$15 != \"#\" }' &&
    GNUPGHOME='$W/e2' gpg --batch --yes --local-user '$FPR' --detach-sign -o '$W/m.sig' '$W/data' 2>/dev/null"
# The key in use until the owner makes the signing subkeys: a primary
# alone that signs. It still works, warned.
gpg_ --passphrase '' --quick-gen-key 'Legacy <l@test.invalid>' ed25519 sign 1y
LEG=$(gpg_ --with-colons --list-keys l@test.invalid | awk -F: '$1 == "fpr" { print $10; exit }')
gpg_ --armor --export-secret-keys "$LEG" >"$W/legacy.asc"
check "a primary-only signing key (today's) still imports, warned" bash -c "
    rm -rf '$W/l' && mkdir -m700 '$W/l' &&
    GNUPGHOME='$W/l' KEY=\"\$(cat '$W/legacy.asc')\" KEY_FPR='$LEG' EXPORT_TO='$W/legacy.gpg' bash '$IMPORT' 2>&1 | grep -q '::warning::' &&
    rm -rf '$W/l2' && mkdir -m700 '$W/l2' && GNUPGHOME='$W/l2' gpg --batch --quiet --import '$W/legacy.gpg' 2>/dev/null &&
    GNUPGHOME='$W/l2' gpg --batch --yes --local-user '$LEG' --detach-sign -o '$W/l.sig' '$W/data' 2>/dev/null"

printf 'signing isolation: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
