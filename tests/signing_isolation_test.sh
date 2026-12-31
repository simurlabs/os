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
#   RELEASE_SIGNING_SUBKEY: release; PKG_SIGNING_KEY, the old repository
#   key: key-transition), and no workflow names any other signing secret;
# - every secret is read by name and is one of the seven known ones:
#   toJSON(secrets), secrets[...] and `secrets: inherit` are refused
#   anywhere, in any case, over lines and after a }} inside a '...'
#   string (where GitHub does not end the expression), checked on copies
#   of Packages changed each of those ways (audit RV-CI-5);
# - every job that reads PKGS_TOKEN or CODEBERG_TOKEN runs in an
#   environment that is to hold it (PKGS_TOKEN: testing, stable,
#   key-transition; CODEBERG_TOKEN: testing), as PKG_SIGNING_KEY's job
#   runs in key-transition, so neither needs to stay a repository secret
#   (audit RV-CI-3);
# - the archive.org keys IA_ACCESS_KEY and IA_SECRET_KEY are read only in
#   the release environment, by ISO's archive job alone: a job that builds
#   nothing, holds no signing key and no write token, between sign and
#   publish, so no GitHub release is made unless the ISO is on archive.org
#   (ADR 0174);
# - PKG_SIGNING_KEY is named by Key transition's sign job alone (ADR
#   0145), a job that builds nothing and signs only a keyring it held to
#   this checkout first;
# - nothing publishes with the new repository key while repo.conf says
#   REPO_KEY_STAGE=transition;
# - each build job and the job that signs what it made are split the way
#   the ADR says (Packages, Packages (aarch64), ISO), the artifact between
#   them short-lived;
# - packaging/import-signing-key.sh takes a signing-subkey-only export
#   (primary stubbed), still holds the primary fingerprint to the one
#   named, signs with the subkey, refuses a wrong, missing or certify-only
#   key, and exports the least that signs;
# - ISO's release-build builds simurvan and the installer before its key
#   is imported, and no step after the import runs cargo (audit RV-CI-4):
#   cargo no longer runs while the key is in the keyring; crates' code
#   still runs as root in that job (ADR 0144 decision 4);
# - each publish job checks the packages a build handed on before its key
#   is imported (packaging/check-packages.sh, audit RV-CI-1).
#
# Needs bash, python3 with PyYAML, gpg, zstd, bsdtar, cmp.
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
# The secrets check, kept in a file: it runs on the workflows, then on
# copies of them each changed in one way it must refuse.
cat >"$W/secrets.py" <<'PY'
import re, sys, yaml
BUILD = re.compile(r"build-packages\.sh|build-aarch64\.sh|\bmakepkg\b|\bcargo\b|iso/build\.sh|\bmkarchiso\b")
# GitHub reads an expression's names in any case and with spaces around
# the dot (`Secrets . X` is secrets.X), so the patterns do too, and a name
# is compared upper-cased.
SECRET = re.compile(r"secrets\s*\.\s*([A-Za-z0-9_]*(?:SIGN|GPG|PGP|_KEY\b)[A-Za-z0-9_]*)", re.I)
# Every secret is named (audit RV-CI-5): `secrets` as a whole
# (toJSON(secrets), secrets[...] with any key, a reusable workflow's
# `secrets: inherit`) hands a job every secret it can see, whatever its
# name, and is refused in any job; so is a name not listed here.
NAMED = re.compile(r"\bsecrets\s*\.\s*([A-Za-z_][A-Za-z0-9_]*)", re.I)
WHOLE = re.compile(r"\bsecrets\b(?!\s*\.\s*[A-Za-z_])", re.I)
KNOWN = {"REPO_SIGNING_SUBKEY", "RELEASE_SIGNING_SUBKEY", "PKG_SIGNING_KEY", "PKGS_TOKEN", "CODEBERG_TOKEN",
         "IA_ACCESS_KEY", "IA_SECRET_KEY", "APP_PRIVATE_KEY"}
# The tokens are to be environment secrets (audit RV-CI-3, a settings
# change docs/ORGANIZATION.md describes): a repository secret can be named
# by a workflow pushed to any branch, an environment's only by a job its
# branch rule lets in. Every job that reads one runs in an environment
# that is to hold it.
# The archive.org keys are the release environment's alone (ADR 0174).
TOKENS = {"PKGS_TOKEN": {"testing", "stable", "key-transition"}, "CODEBERG_TOKEN": {"testing"},
          "IA_ACCESS_KEY": {"release"}, "IA_SECRET_KEY": {"release"},
          # The simurvan-themes-bot App's key: Themes bump auto-merge alone (ADR 0403).
          "APP_PRIVATE_KEY": {"themes-bump"}}
def strings(o):  # every key and value, as the workflow holds it
    if isinstance(o, dict):
        for k, v in o.items():
            yield str(k)
            yield from strings(v)
    elif isinstance(o, list):
        for v in o:
            yield from strings(v)
    elif o is not None:
        yield str(o)
def text_of(o):
    return "\n".join(strings(o))
def exprs(o):  # what GitHub evaluates: every ${{ }} expression, read from the values themselves,
    out = []     # ending at the first }} outside a '...' string literal, as GitHub reads it
    for t in strings(o):
        i = t.find("${{")
        while i >= 0:
            k, q = i + 3, False
            while k < len(t) and (q or t[k:k + 2] != "}}"):
                q ^= t[k] == "'"
                k += 1
            out.append(t[i:k + 2])
            i = t.find("${{", k + 2)
    return out
ENVS = {"REPO_SIGNING_SUBKEY": {"testing", "stable"}, "RELEASE_SIGNING_SUBKEY": {"release"},
        "PKG_SIGNING_KEY": {"key-transition"}}
# The one job that builds and holds a key (ADR 0144 decision 4).
MEDIUM = ("iso.yml", "release-build")
bad, holders = [], set()
for f in sys.argv[1:]:
    name = f.rsplit("/", 1)[1]
    w = yaml.safe_load(open(f))
    top = {k: v for k, v in w.items() if k != "jobs"}
    for m in SECRET.finditer(text_of(top)):
        bad.append(f"{name}: {m.group(1)} outside a job")
    for e in exprs(top):
        if WHOLE.search(e) or NAMED.search(e):
            bad.append(f"{name}: a secret outside a job: {e}")
    for jn, j in (w.get("jobs") or {}).items():
        text = text_of(j)
        if "secrets" in j:
            bad.append(f"{name} job {jn}: passes secrets to a reusable workflow ({j['secrets']!r}); name each in a step's env instead")
        for e in exprs(j):
            if WHOLE.search(e):
                bad.append(f"{name} job {jn}: reads the secrets as a whole, not by name: {e}")
            for n in NAMED.findall(e):
                if n.upper() not in KNOWN:
                    bad.append(f"{name} job {jn}: unexpected secret {n}")
        jenv = j.get("environment")
        jenv = jenv.get("name") if isinstance(jenv, dict) else jenv
        for n in sorted({n.upper() for e in exprs(j) for n in NAMED.findall(e)} & set(TOKENS)):
            if jenv not in TOKENS[n]:
                bad.append(f"{name} job {jn}: reads {n} in environment {jenv!r}, not one of {sorted(TOKENS[n])}")
        secrets = {m.group(1).upper() for m in SECRET.finditer(text)}
        signing = {s for s in secrets if "SIGN" in s or "GPG" in s or "PGP" in s}
        if not signing:
            continue
        holders.add((name, jn))
        for s in signing - set(ENVS):
            bad.append(f"{name} job {jn}: signing secret {s} is not one of {sorted(ENVS)} ")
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
    ("packages.yml", "pkgs-publish"),  # the pinned recipes (ADR 0388)
    ("packages-aarch64.yml", "publish"), ("aarch64-publish.yml", "publish"), ("promote.yml", "reconcile"),
    ("iso.yml", "release-build"), ("iso.yml", "sign"), ("key-transition.yml", "sign"),
}
if holders != want:
    bad.append(f"the jobs holding a signing key are {sorted(holders)}, not {sorted(want)}")
assert not bad, "\n".join(bad)
PY
check "no build job holds a signing secret; every job that holds one is in its environment (audit SH-3)" python3 "$W/secrets.py" "$ROOT"/.github/workflows/*.yml
# mutate NAME PYTHON: $W/mut-NAME, the workflows with packages.yml changed by PYTHON (j: its build job)
mutate() {
    rm -rf -- "$W/mut-$1" && cp -r -- "$ROOT/.github/workflows" "$W/mut-$1"
    python3 - "$W/mut-$1/packages.yml" "$2" <<'PY'
import sys, yaml
w = yaml.safe_load(open(sys.argv[1]))
j = w["jobs"]["build"]
exec(sys.argv[2])
open(sys.argv[1], "w").write(yaml.safe_dump(w, width=float("inf")))
PY
}
# refuses NAME PATTERN: the check fails on $W/mut-NAME, saying PATTERN
refuses() { ! python3 "$W/secrets.py" "$W/mut-$1"/*.yml >"$W/mut-$1.out" 2>&1 && grep -Eq -- "$2" "$W/mut-$1.out"; }
mutate none 'pass'
check "... the check passes Packages unchanged" python3 "$W/secrets.py" "$W"/mut-none/*.yml
# Python text that holds workflow expressions, not shell ones.
# shellcheck disable=SC2016
{
    mutate tojson 'j["steps"][-1].setdefault("env", {})["ALL"] = "${{ toJSON(secrets) }}"'
    check "... and refuses toJSON(secrets) in a build job (audit RV-CI-5)" refuses tojson 'job build: reads the secrets as a whole, not by name: \$\{\{ toJSON\(secrets\) \}\}'
    # GitHub ends an expression at the first }} outside a '...' string.
    mutate quoted 'q = chr(39); j["steps"][-1].setdefault("env", {})["ALL"] = "${{ format(" + q + "}}{0}" + q + ", toJSON(secrets)) }}"'
    check "... and toJSON(secrets) after a }} inside a string" refuses quoted "job build: reads the secrets as a whole, not by name: .*toJSON\\(secrets\\)"
    mutate index 'j["steps"][-1].setdefault("env", {})["T"] = "${{ secrets[format(\"{0}_TOKEN\", \"PKGS\")] }}"'
    check "... and secrets[...] with any key" refuses index 'job build: reads the secrets as a whole, not by name: \$\{\{ secrets\['
    mutate wenv 'w["env"] = {"ALL": "${{ toJSON(secrets) }}"}'
    check "... and secrets read outside a job" refuses wenv 'packages.yml: a secret outside a job'
    mutate inherit 'j["secrets"] = "inherit"'
    check "... and secrets: inherit" refuses inherit "job build: passes secrets to a reusable workflow \('inherit'\)"
    mutate other 'j["steps"][-1].setdefault("env", {})["X"] = "${{ secrets.SOME_OTHER_NAME }}"'
    check "... and a secret of any other name" refuses other 'job build: unexpected secret SOME_OTHER_NAME'
    # An expression's names are read in any case and over lines; the run
    # string's trailing tab makes a YAML dump quote it and write its
    # newline as \n, so the expression is read from the value itself.
    mutate upper 'j["steps"][-1].setdefault("env", {})["ALL"] = "${{ toJSON(SECRETS) }}"'
    check "... and toJSON(SECRETS)" refuses upper 'job build: reads the secrets as a whole, not by name: \$\{\{ toJSON\(SECRETS\) \}\}'
    mutate mixed 'j["steps"][-1].setdefault("env", {})["X"] = "${{ Secrets . SOME_OTHER_NAME }}"'
    check "... and Secrets . X" refuses mixed 'job build: unexpected secret SOME_OTHER_NAME'
    mutate lines 'j["steps"].append({"run": "echo \"${{ toJSON(\nsecrets) }}\"\t\n"})'
    check "... and toJSON( and secrets on two lines of a run" refuses lines 'job build: reads the secrets as a whole, not by name: \$\{\{ toJSON\($'
    mutate token 'j["steps"][-1].setdefault("env", {})["T"] = "${{ secrets.PKGS_TOKEN }}"'
    check "... and a token read in a job with no environment (audit RV-CI-3)" refuses token "job build: reads PKGS_TOKEN in environment None"
    mutate tokencase 'j["steps"][-1].setdefault("env", {})["T"] = "${{ secrets.pkgs_token }}"'
    check "... in any case" refuses tokencase "job build: reads PKGS_TOKEN in environment None"
    mutate tokenquoted 'q = chr(39); j["steps"][-1].setdefault("env", {})["T"] = "${{ format(" + q + "}}{0}" + q + ", secrets.PKGS_TOKEN) }}"'
    check "... or after a }} inside a string" refuses tokenquoted "job build: reads PKGS_TOKEN in environment None"
    mutate iakey 'j["steps"][-1].setdefault("env", {})["K"] = "${{ secrets.IA_SECRET_KEY }}"'
    check "... and an archive.org key read outside the release environment (ADR 0174)" refuses iakey "job build: reads IA_SECRET_KEY in environment None, not one of \\['release'\\]"
    mutate iacase 'j["steps"][-1].setdefault("env", {})["K"] = "${{ Secrets . ia_access_key }}"'
    check "... in any case" refuses iacase "job build: reads IA_ACCESS_KEY in environment None"
    mutate wrongenv 'w["jobs"]["publish"]["environment"] = "stable"'
    check "... or in an environment that does not hold it" refuses wrongenv "job publish: reads CODEBERG_TOKEN in environment 'stable', not one of \\['testing'\\]"
}

check "each environment is the one ADR 0144 names for its job" python3 - "$ROOT/.github/workflows" <<'PY'
import sys, yaml
d = sys.argv[1]
def job(f, j):
    return yaml.safe_load(open(f"{d}/{f}"))["jobs"][j]
want = {
    ("packages.yml", "publish"): "testing", ("packages.yml", "nonfree"): "testing",
    ("packages.yml", "hardware-kernels-publish"): "testing", ("packages-aarch64.yml", "publish"): "testing",
    ("aarch64-publish.yml", "publish"): "testing", ("promote.yml", "reconcile"): "stable",
    ("iso.yml", "release-build"): "release", ("iso.yml", "sign"): "release", ("iso.yml", "archive"): "release",
    ("key-transition.yml", "sign"): "key-transition",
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
    # publish copies the channel it published (testing, or rc, ADR 0383).
    if ("mirror-sync.sh \"$CHANNEL\"" if pub == "publish" else "mirror-sync.sh testing") not in runs(pub):
        bad.append(f"{pub}: no mirror step")
# The [simurvan] builds run one at a time in commit order, so their
# publishes join the publish lock in that order.
c = jobs["build"].get("concurrency") or {}
if c.get("group") == "packages-publish" or c.get("queue") != "max" or c.get("cancel-in-progress") is not False:
    bad.append(f"build: concurrency {c}")
# The pinned recipes (ADR 0388): built with no key and no secret into
# short-lived artifacts, published by their own job in the same lock,
# checked before the key is imported.
pb, pp = jobs["pkgs-build"], jobs["pkgs-publish"]
if pb.get("permissions") != {"contents": "read"} or "secrets." in yaml.safe_dump(pb) or pb.get("environment"):
    bad.append("pkgs-build: holds more than read access")
pu = uses("pkgs-build", "actions/upload-artifact@")
if [(u.get("with") or {}).get("name") for u in pu] != ["pkgs-${{ matrix.recipe }}"] or int((pu[0].get("with") or {}).get("retention-days", 90)) > 7:
    bad.append("pkgs-build: no short-lived pkgs-<recipe> artifact")
if pp.get("needs") != ["build", "pkgs-build"] or pp.get("environment") != "testing":
    bad.append(f"pkgs-publish: needs {pp.get('needs')}, environment {pp.get('environment')}")
c = pp.get("concurrency") or {}
if c.get("group") != "packages-publish" or c.get("queue") != "max" or c.get("cancel-in-progress") is not False:
    bad.append(f"pkgs-publish: not inside the publish lock ({c})")
if [(u.get("with") or {}).get("pattern") for u in uses("pkgs-publish", "actions/download-artifact@")] != ["pkgs-*"]:
    bad.append("pkgs-publish does not take what pkgs-build made")
if not str(pp.get("if", "")).startswith("needs.build.outputs.key_stage == 'new' && "):
    bad.append(f"pkgs-publish: if {pp.get('if')}")
names = [st.get("name") or st.get("run") or st.get("uses") for st in pp["steps"]]
ck = next(i for i, st in enumerate(pp["steps"]) if "packaging/check-packages.sh" in (st.get("run") or ""))
im = next(i for i, st in enumerate(pp["steps"]) if "import-signing-key.sh" in (st.get("run") or ""))
if not ck < im:
    bad.append("pkgs-publish: the key is imported before the packages are checked")
assert not bad, "\n".join(bad)
PY

# Every job that signs what a build handed on checks each package before
# the key is imported: its file name is what its .PKGINFO says, its name
# one this checkout builds, and a simurvan-keyring this checkout's,
# whatever the file is called (audit RX-CI-3, RV-CI-1).
for jf in packages.yml:publish packages.yml:nonfree packages.yml:hardware-kernels-publish packages-aarch64.yml:publish; do
    python3 - "$ROOT/.github/workflows/${jf%%:*}" "${jf#*:}" >"$W/check-${jf/:/-}.sh" <<'PY'
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))["jobs"][sys.argv[2]]["steps"]
at = [i for i, s in enumerate(steps) if "packaging/check-packages.sh " in (s.get("run") or "")]
imp = [i for i, s in enumerate(steps) if "import-signing-key.sh" in (s.get("run") or "")]
assert len(at) == 1 and len(imp) == 1 and at[0] < imp[0], (at, imp)
print(steps[at[0]]["run"])
PY
    check "${jf/:/ job }: checks the packages before the key is imported (audit RV-CI-1)" test -s "$W/check-${jf/:/-}.sh"
done
# case NAME FILE PKGNAME VERSION ARCH [LINE]: $W/case-NAME/out/FILE, a package whose .PKGINFO says PKGNAME VERSION ARCH, then LINE
KRV=$(bash -c '. "$1"; printf "%s-%s" "$pkgver" "$pkgrel"' _ "$ROOT/packaging/simurvan-keyring/PKGBUILD")
case_() {
    local d=$W/case-$1 s=$W/case-$1-src
    mkdir -p "$d/out" "$s"
    [[ -e $d/packaging ]] || ln -s "$ROOT/packaging" "$d/packaging"
    printf 'pkgname = %s\npkgver = %s\narch = %s\n' "$3" "$4" "$5" >"$s/.PKGINFO"
    [[ -z ${6:-} ]] || printf '%s\n' "$6" >>"$s/.PKGINFO"
    tar -C "$s" -cf - .PKGINFO | zstd -q -f -o "$d/out/$2"
}
case_ good simurvan-snapshot-1-1-any.pkg.tar.zst simurvan-snapshot 1-1 any $'xdata = pkgtype=pkg\ndepend = bash>=5\ndepend = coreutils'
case_ forged "simurvan-keyring-$KRV-any.pkg.tar.zst" simurvan-keyring "$KRV" any
case_ renamed zz-1-1-any.pkg.tar.zst simurvan-keyring 999-1 any
case_ headers linux-t2-headers-7.3.6.arch1-1-x86_64.pkg.tar.zst simurvan-keyring 999-1 any
case_ stranger stranger-1-1-any.pkg.tar.zst stranger 1-1 any
# repo-add reads either line as pkgname, the last one winning.
case_ splitname simurvan-snapshot-1-1-any.pkg.tar.zst simurvan-snapshot 1-1 any pkgname=simurvan-keyring
case_ spaced simurvan-snapshot-1-1-any.pkg.tar.zst simurvan-snapshot 1-1 any 'pkgname  =  simurvan-keyring'
case_ reserved simurvan-snapshot-1-1-any.pkg.tar.zst simurvan-snapshot 1-1 any '_depends = inert'
# stops CASE STEP PATTERN: STEP fails in $W/case-CASE, saying PATTERN
stops() { ! (cd "$W/case-$1" && sh -e "$W/check-$2.sh") >"$W/stop-$1-$2.out" 2>&1 && grep -Eq -- "$3" "$W/stop-$1-$2.out"; }
for jf in packages.yml-publish packages.yml-hardware-kernels-publish packages-aarch64.yml-publish; do
    [[ -s $W/check-$jf.sh ]] || continue
    check "$jf: a build's packages that are what they say go on" bash -c "cd '$W/case-good' && sh -e '$W/check-$jf.sh'"
    check "$jf: a keyring the build forged stops the publish" stops forged "$jf" "simurvan-keyring-$KRV-any.pkg.tar.zst: a simurvan-keyring that is not this checkout's"
    check "$jf: a keyring under another file name stops the publish" stops renamed "$jf" 'zz-1-1-any\.pkg\.tar\.zst: its \.PKGINFO says simurvan-keyring 999-1 any'
    check "$jf: a kernel headers file that is a keyring stops the publish" stops headers "$jf" 'linux-t2-headers-.*: its \.PKGINFO says simurvan-keyring'
    check "$jf: a package this checkout does not build stops the publish" stops stranger "$jf" 'stranger is not a package this checkout'
    check "$jf: a second pkgname written key=value stops the publish" stops splitname "$jf" 'simurvan-snapshot-1-1-any\.pkg\.tar\.zst: its \.PKGINFO has a line repo-add would read otherwise: 4:pkgname=simurvan-keyring'
    check "$jf: ... and one with other spacing" stops spaced "$jf" 'repo-add would read otherwise: 4:pkgname  =  simurvan-keyring'
    check "$jf: an internal field stops the publish" stops reserved "$jf" 'unsupported field: 4:_depends'
done
# The nonfree publish checks against NONFREE_PACKAGES (testing-nonfree).
case_ nfgood nvidia-580xx-1-1-x86_64.pkg.tar.zst nvidia-580xx 1-1 x86_64 $'xdata = pkgtype=pkg\ndepend = linux'
case_ nffree simurvan-snapshot-1-1-any.pkg.tar.zst simurvan-snapshot 1-1 any
case_ nfreserved nvidia-580xx-1-1-x86_64.pkg.tar.zst nvidia-580xx 1-1 x86_64 '_depends = inert'
if [[ -s $W/check-packages.yml-nonfree.sh ]]; then
    check "packages.yml-nonfree: nonfree packages that are what they say go on" bash -c "cd '$W/case-nfgood' && sh -e '$W/check-packages.yml-nonfree.sh'"
    check "packages.yml-nonfree: a free package stops the nonfree publish" stops nffree packages.yml-nonfree 'simurvan-snapshot is not a package'
    check "packages.yml-nonfree: an internal field stops the publish" stops nfreserved packages.yml-nonfree 'unsupported field: 4:_depends'
fi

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

check "ISO: a build by hand holds no key; a tag's ISO is signed by a job that builds nothing; simurvan and the installer are built before the key's import and no step after it runs cargo" python3 - "$ROOT/.github/workflows/iso.yml" <<'PY'
import re, sys, yaml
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
# cargo does not run while the key is in the keyring (audit RV-CI-4):
# simurvan and the installer are built before the import, and iso/build.sh
# is handed them (--bin), so it runs no cargo. Both packages: iso/build.sh
# builds the installer itself when it is not beside the --bin binary. This
# does not keep crates' code from the key: their build scripts still run as
# root in this container before the import, and their code runs inside
# simurvan-installer after it; only splitting iso/build.sh (ADR 0144
# decision 4) does.
imp_at = names.index("Import the release signing key")
iso_at = [st.get("name", "") for st in b["steps"]].index("Build the ISO (release compression)")
for jn, before in (("build", b["steps"][:iso_at]), ("release-build", r["steps"][:imp_at])):
    pre = "\n".join(st.get("run") or "" for st in before)
    for pkg in ("simurvan-cli", "simurvan-installer"):
        assert re.search(r"\bcargo build\b[^\n]* -p " + pkg + r"(\s|$)", pre), f"{jn}: {pkg} is not built before the ISO build and the key's import (iso/build.sh would run cargo for it)"
for st in r["steps"][imp_at + 1:]:
    run = st.get("run") or ""
    assert not re.search(r"\bcargo\b", run), f"cargo runs after the key is imported: {run}"
    if "iso/build.sh" in run:
        assert re.search(r"iso/build\.sh --bin \S+", run), f"iso/build.sh builds simurvan itself with the key in the job: {run}"
assert r["steps"][names.index("Forget the exported key")].get("if") == "always()"
assert "release-iso.sh sign" not in yaml.safe_dump(r), "the privileged build signs the ISO"
assert s["needs"] == "release-build" and s["if"] == TAG and s["environment"] == "release"
assert "container" not in s and "options" not in yaml.safe_dump(s), "the signing job is unprivileged"
srun = "\n".join(st.get("run") or "" for st in s["steps"])
for word in ("iso/build.sh", "pacman ", "makepkg", "cargo", "mkarchiso"):
    assert word not in srun, f"the signing job runs {word}"
assert "release-iso.sh sign" in srun and "import-signing-key.sh" in srun
assert s["permissions"] == {"actions": "read"}, s["permissions"]
assert "secrets." not in yaml.safe_dump(p), "publish holds a secret"
# The ISO on archive.org (ADR 0174): only the archive job, after sign and
# before publish, reads the archive.org keys, in the release environment;
# it builds nothing, holds no signing key, and only reads.
a = jobs["archive"]
assert a["needs"] == "sign" and a["if"] == TAG and a["environment"] == "release", (a.get("needs"), a.get("if"), a.get("environment"))
assert p["needs"] == "archive" and p["if"] == TAG and "environment" not in p, (p.get("needs"), p.get("environment"))
IA = re.compile(r"secrets\s*\.\s*IA_", re.I)
for jn, j in jobs.items():
    assert bool(IA.search(yaml.safe_dump(j, width=float("inf")))) == (jn == "archive"), f"{jn} reads an archive.org key" if jn != "archive" else "archive reads no archive.org key"
adump = yaml.safe_dump(a, width=float("inf"))
assert "secrets.IA_ACCESS_KEY" in adump and "secrets.IA_SECRET_KEY" in adump, "archive does not read both keys"
assert "SIGNING" not in adump and "import-signing-key.sh" not in adump, "the archive job holds a signing key"
assert "container" not in a and a["permissions"] == {"actions": "read"}, a.get("permissions")
arun = "\n".join(st.get("run") or "" for st in a["steps"])
for word in ("iso/build.sh", "pacman ", "makepkg", "cargo", "mkarchiso", "release-iso.sh sign", "release-iso.sh publish"):
    assert word not in arun, f"the archive job runs {word}"
assert "release-iso.sh archive \"$GITHUB_REF_NAME\"" in arun, "the archive job does not archive the tag's ISO"
key_step = [st for st in a["steps"] if IA.search(yaml.safe_dump(st))]
assert len(key_step) == 1 and "release-iso.sh archive" in key_step[0]["run"], "the keys reach a step other than the upload"
PY

check "Promote: only reconcile signs, in stable" python3 - "$ROOT/.github/workflows/promote.yml" <<'PY'
import sys, yaml
jobs = yaml.safe_load(open(sys.argv[1]))["jobs"]
for jn, j in jobs.items():
    has = "SIGNING_SUBKEY" in yaml.safe_dump(j)
    assert has == (jn == "reconcile"), jn
assert jobs["reconcile"]["environment"] == "stable"
PY

check "PKG_SIGNING_KEY: named by Key transition's sign job alone (ADR 0145)" python3 - "$ROOT/.github" <<'PY'
import os, re, sys, yaml
bad = []
for d, _, fs in os.walk(sys.argv[1]):
    for f in fs:
        path = os.path.join(d, f)
        t = open(path, errors="replace").read()
        if "PKG_SIGNING_KEY" in t and not path.endswith("workflows/key-transition.yml"):
            bad.append(f"{path} names PKG_SIGNING_KEY")
w = yaml.safe_load(open(f"{sys.argv[1]}/workflows/key-transition.yml"))
for jn, j in w["jobs"].items():
    n = len(re.findall(r"secrets\.PKG_SIGNING_KEY\b", yaml.safe_dump(j)))
    if n != (1 if jn == "sign" else 0):
        bad.append(f"key-transition.yml job {jn} names secrets.PKG_SIGNING_KEY {n} times")
steps = [st for st in w["jobs"]["sign"]["steps"] if "PKG_SIGNING_KEY" in yaml.safe_dump(st)]
if len(steps) != 1 or (steps[0].get("env") or {}).get("KEY_NAME") != "PKG_SIGNING_KEY" or "import-signing-key.sh" not in steps[0].get("run", ""):
    bad.append(f"the one step holding it is not import-signing-key.sh with KEY_NAME=PKG_SIGNING_KEY: {steps}")
assert not bad, "\n".join(bad)
PY

check "Key transition: by hand on main, a keyless build, then a sign job that builds nothing and checks the keyring first" python3 - "$ROOT/.github/workflows/key-transition.yml" <<'PY'
import sys, yaml
w = yaml.safe_load(open(sys.argv[1]))
on = w.get("on", w.get(True))
assert on == {"workflow_dispatch": None}, f"triggers {on}"
assert w.get("permissions") == {"contents": "read"}, w.get("permissions")
jobs = w["jobs"]
assert set(jobs) == {"build", "sign"}, set(jobs)
b, s = jobs["build"], jobs["sign"]
for j in (b, s):
    assert j.get("if") == "github.ref == 'refs/heads/main'", j.get("if")
    assert "permissions" not in j, j.get("permissions")
brun = "\n".join(st.get("run") or "" for st in b["steps"])
assert "build-packages.sh out --only simurvan-keyring" in brun, brun
assert "secrets." not in yaml.safe_dump(b) and "environment" not in b, "the build holds a key"
assert "REPO_KEY_STAGE" in brun, "the build does not check the stage"
up = [st for st in b["steps"] if str(st.get("uses", "")).startswith("actions/upload-artifact@")]
assert len(up) == 1 and up[0]["with"]["name"] == "transition-keyring" and int(up[0]["with"]["retention-days"]) <= 3, up
assert s["needs"] == "build" and s["environment"] == "key-transition", (s.get("needs"), s.get("environment"))
c = s.get("concurrency") or {}
assert c.get("group") == "packages-publish" and c.get("queue") == "max" and c.get("cancel-in-progress") is False, c
dl = [st for st in s["steps"] if str(st.get("uses", "")).startswith("actions/download-artifact@")]
assert len(dl) == 1 and dl[0]["with"]["name"] == "transition-keyring", dl
runs = [st.get("run") or "" for st in s["steps"]]
srun = "\n".join(l for l in "\n".join(runs).splitlines() if "pacman-fetch.sh" not in l and "pacman -Syu" not in l)
for word in ("build-packages.sh", "makepkg", "cargo", "iso/build.sh", "mkarchiso", "build-aarch64.sh"):
    assert word not in srun, f"the sign job runs {word}"
at = lambda w: next(i for i, r in enumerate(runs) if w in r)
inst = runs[at("pacman-fetch.sh")]
assert all(p in inst.split() for p in ("diffutils", "gnupg", "python", "zstd", "curl", "jq")), f"the sign job does not install what check-keyring-package.sh and key-transition.sh run (cmp: diffutils): {inst}"
assert at("check-keyring-package.sh") < at("import-signing-key.sh") < at("key-transition.sh"), "the keyring is not checked before the old key is imported and used"
assert "container" in s and "privileged" not in yaml.safe_dump(s.get("container")), s.get("container")
PY

check "while REPO_KEY_STAGE=transition nothing publishes with the new key (ADR 0145)" python3 - "$ROOT" <<'PY'
import re, sys, yaml
root = sys.argv[1]
conf = open(f"{root}/packaging/repo.conf").read()
stage = re.search(r"^REPO_KEY_STAGE=(\S+)$", conf, re.M).group(1)
assert stage in ("transition", "new"), stage
wf = lambda f: yaml.safe_load(open(f"{root}/.github/workflows/{f}"))["jobs"]
p = wf("packages.yml")
bad = []
if p["build"].get("outputs", {}).get("key_stage") != "${{ steps.stage.outputs.key_stage }}":
    bad.append("Packages build: no key_stage output")
if not p["publish"]["if"].startswith("needs.build.outputs.key_stage == 'new' && "):
    bad.append(f"Packages publish: if {p['publish']['if']}")
for j in ("nonfree-build", "hardware-kernels-plan"):
    plan = next(st for st in p[j]["steps"] if st.get("id") == "plan")["run"]
    if 'if [ "$REPO_KEY_STAGE" != new ]; then' not in plan:
        bad.append(f"Packages {j}: its plan does not stop at the key stage")
a = wf("packages-aarch64.yml")
if a["build"].get("outputs", {}).get("key_stage") != "${{ steps.stage.outputs.key_stage }}":
    bad.append("Packages (aarch64) build: no key_stage output")
if not a["publish"]["if"].startswith("needs.build.outputs.key_stage == 'new' && "):
    bad.append(f"Packages (aarch64) publish: if {a['publish']['if']}")
plan = next(st for st in wf("promote.yml")["plan"]["steps"] if st.get("id") == "p")["run"]
if 'if [ "$REPO_KEY_STAGE" != new ]; then' not in plan:
    bad.append("Promote plan: reconciles during the transition")
assert not bad, "\n".join(bad)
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

check "EXPORT_TO writes the subkeys of a whole key, the primary stubbed" bash -c "
    rm -rf '$W/e' '$W/e2' && mkdir -m700 '$W/e' '$W/e2' &&
    GNUPGHOME='$W/e' KEY=\"\$(cat '$W/whole.asc')\" KEY_FPR='$FPR' EXPORT_TO='$W/medium.gpg' bash '$IMPORT' >/dev/null 2>&1 &&
    test \"\$(stat -c %a '$W/medium.gpg')\" = 600 &&
    GNUPGHOME='$W/e2' gpg --batch --quiet --import '$W/medium.gpg' 2>/dev/null &&
    GNUPGHOME='$W/e2' gpg --batch --with-colons --list-secret-keys '$FPR' | awk -F: '\$1 == \"sec\" { exit \$15 != \"#\" }' &&
    GNUPGHOME='$W/e2' gpg --batch --yes --local-user '$FPR' --detach-sign -o '$W/m.sig' '$W/data' 2>/dev/null"
check "EXPORT_TO leaves the caller's keyring without the key (audit RX-CI-11)" bash -c "
    ! GNUPGHOME='$W/e' gpg --batch --with-colons --list-secret-keys 2>/dev/null | grep -q '^sec' &&
    ! GNUPGHOME='$W/e' gpg --batch --with-colons --list-keys '$FPR' 2>/dev/null | grep -q '^pub'"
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

# The fingerprints by secret name, from a copy of the script beside a
# repo.conf of the test keys (stage STAGE).
tree() { # tree DIR STAGE
    rm -rf -- "$1" && mkdir -p -- "$1"
    cp -- "$IMPORT" "$1/"
    printf 'REPO_KEY_FPR=%s\nREPO_SUBKEY_FPR=%s\nREPO_OLD_KEY_FPR=%s\nREPO_KEY_STAGE=%s\nRELEASE_PRIMARY_FPR=%s\nRELEASE_SUBKEY_FPR=%s\n' \
        "$FPR" "$SUB" "$LEG" "$2" "$FPR" "$SUB" >"$1/repo.conf"
}
timp() { # timp OUT DIR FILE [VAR=VALUE...]: the copy in DIR, no KEY_FPR
    local o=$1 d=$2 f=$3
    shift 3
    rm -rf -- "${W:?}/${o:?}" && mkdir -m700 "$W/$o"
    env GNUPGHOME="$W/$o" KEY="$(cat -- "$f")" "$@" bash "$d/import-signing-key.sh" >"$W/$o.out" 2>&1
}
tree "$W/tn" new
tree "$W/tt" transition
check "the default, REPO_SIGNING_SUBKEY, is repo.conf's REPO_KEY_FPR and REPO_SUBKEY_FPR (REPO_KEY_STAGE=new)" timp dn "$W/tn" "$W/subkeys.asc"
check "... refused while REPO_KEY_STAGE=transition" fails timp dt "$W/tt" "$W/subkeys.asc"
check "... saying the new key may not sign yet" grep -q "REPO_SIGNING_SUBKEY may not sign yet: packaging/repo.conf says REPO_KEY_STAGE=transition" "$W/dt.out"
check "... and held to REPO_KEY_FPR" bash -c "sed -i 's/^REPO_KEY_FPR=.*/REPO_KEY_FPR=$OTHER/' '$W/tn/repo.conf'; ! env GNUPGHOME=\$(mktemp -d) KEY=\"\$(cat '$W/subkeys.asc')\" bash '$W/tn/import-signing-key.sh' >'$W/dn2.out' 2>&1 && grep -q 'holds no secret of the key $OTHER' '$W/dn2.out'"
tree "$W/tn" new
check "a signing subkey other than REPO_SUBKEY_FPR is refused" bash -c "sed -i 's/^REPO_SUBKEY_FPR=.*/REPO_SUBKEY_FPR=$OTHER/' '$W/tn/repo.conf'; ! env GNUPGHOME=\$(mktemp -d) KEY=\"\$(cat '$W/subkeys.asc')\" bash '$W/tn/import-signing-key.sh' >'$W/sub2.out' 2>&1 && grep -q 'not the signing key $OTHER named in packaging/repo.conf' '$W/sub2.out'"
check "... and so is it given as KEY_SUBKEY_FPR" fails imp ksub "$W/subkeys.asc" KEY_SUBKEY_FPR="$OTHER"
check "... while the right one passes" imp ksub2 "$W/subkeys.asc" KEY_SUBKEY_FPR="$SUB"
tree "$W/tn" new
check "RELEASE_SIGNING_SUBKEY is RELEASE_PRIMARY_FPR and RELEASE_SUBKEY_FPR, whatever the stage" timp rel "$W/tt" "$W/subkeys.asc" KEY_NAME=RELEASE_SIGNING_SUBKEY
check "PKG_SIGNING_KEY is REPO_OLD_KEY_FPR, a primary that signs, while REPO_KEY_STAGE=transition" timp old "$W/tt" "$W/legacy.asc" KEY_NAME=PKG_SIGNING_KEY
check "... with no warning: that key has no subkeys to store" fails grep -q '::warning::' "$W/old.out"
check "... refused once REPO_KEY_STAGE=new" fails timp oldn "$W/tn" "$W/legacy.asc" KEY_NAME=PKG_SIGNING_KEY
check "... saying it signs only the transition keyring" grep -q "PKG_SIGNING_KEY signs only the transition keyring" "$W/oldn.out"
check "... and a new key given as PKG_SIGNING_KEY is refused" fails timp oldw "$W/tt" "$W/subkeys.asc" KEY_NAME=PKG_SIGNING_KEY
check "a secret name repo.conf names no key for is refused" fails timp unk "$W/tn" "$W/subkeys.asc" KEY_NAME=SOMETHING_ELSE
check "the repository's public keys are imported beside the secret" bash -c "GNUPGHOME='$W/sub' gpg --batch --with-colons --list-keys 2>/dev/null | grep -q \"^fpr:::::::::\$(. '$ROOT/packaging/repo.conf'; echo \"\$REPO_OLD_KEY_FPR\"):\""

printf 'signing isolation: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
