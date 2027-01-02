#!/usr/bin/env python3
"""The community theme catalog still has the shape Simurvan's import reads
(ADR 0420). Run weekly by .github/workflows/theme-catalog-contract.yml,
never on a pull request: the catalog belongs to others and may change.

Reads the catalog's address from crates/simurvan-theme/src/import/source.rs
(the one place it is written), fetches catalog.json, holds every entry to
the schema import::catalog reads, and reads the palette file of a few
sample themes at their checked commit. Prints what it found.

With --issue (GITHUB_TOKEN and GITHUB_REPOSITORY set) it keeps one issue,
"Theme catalog contract drifted": opened or updated when the catalog
drifted, closed when it agrees again. It always exits 0: drift is news,
not a failure of this repository.
"""
import json
import os
import re
import sys
import tomllib
import urllib.request

TITLE = "Theme catalog contract drifted"
UA = "Simurvan-contract-check (+https://github.com/simurlabs/os)"
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
SOURCE = os.path.join(ROOT, "crates/simurvan-theme/src/import/source.rs")


def address(text):
    """The catalog's address as source.rs builds it (catalog_base): its
    format string with the hex name (NAME_HEX) in it. The name is written
    nowhere in the tree, here neither."""
    name = re.search(r'const NAME_HEX: &str = "([0-9a-f]+)";', text)
    fmt = re.search(r'format!\("(https://[^"{}]*\{\}[^"{}]*)", registry_name\(\)\)', text)
    if not name or not fmt:
        raise SystemExit("the catalog address (NAME_HEX, catalog_base) not found in source.rs")
    return fmt.group(1).replace("{}", bytes.fromhex(name.group(1)).decode())


def base():
    text = open(SOURCE, encoding="utf-8").read()
    schema = re.search(r"pub const CATALOG_SCHEMA: u64 = (\d+);", text)
    return address(text), int(schema.group(1)) if schema else 1


def get(url, token=None, raw=False):
    headers = {"User-Agent": UA, "Accept": "application/vnd.github+json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=60) as r:
        data = r.read()
    return data if raw else json.loads(data)


SLUG = re.compile(r"^[a-z0-9_][a-z0-9._+-]{0,63}$")
COMMIT = re.compile(r"^[0-9a-f]{40}$")
REPO = re.compile(r"^https://github\.com/[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*$")


def entry_problems(e):
    """What makes an entry one import::catalog leaves out (its typed())."""
    out = []
    for k in ("slug", "name", "repo", "commit", "mode"):
        if not isinstance(e.get(k), str):
            out.append(f"{k} missing or not a string")
    if not isinstance(e.get("colors"), dict):
        out.append("colors missing")
    elif not all(k in e["colors"] for k in ("background", "foreground")):
        out.append("colors without background or foreground")
    if e.get("mode") not in ("dark", "light"):
        out.append("mode not dark or light")
    if isinstance(e.get("slug"), str) and not SLUG.match(e["slug"]):
        out.append("slug of another form")
    if isinstance(e.get("commit"), str) and not COMMIT.match(e["commit"]):
        out.append("commit of another form")
    if isinstance(e.get("repo"), str) and not REPO.match(e["repo"].removesuffix(".git")):
        out.append("repository not on GitHub over https")
    for k, t in (("stars", int), ("tags", list), ("installed_files", list), ("supertheme", bool)):
        if e.get(k) is not None and not isinstance(e[k], t):
            out.append(f"{k} not {t.__name__}")
    return out


def palette_problems(e, token):
    files = e.get("installed_files") or []
    for name in ("theme.toml", "colors.toml", "alacritty.toml"):
        if name in files:
            break
    else:
        return ["no palette file in installed_files"]
    owner_repo = e["repo"].removeprefix("https://github.com/").removesuffix(".git")
    url = f"https://raw.githubusercontent.com/{owner_repo}/{e['commit']}/{name}"
    try:
        t = tomllib.loads(get(url, raw=True).decode("utf-8"))
    except Exception as err:  # a fetch or TOML error is drift to report
        return [f"{name}: {err}"]
    for k in ("schema", "schema_version", "format", "format_version"):
        if k in t or k in (t.get("theme") or {}):
            return [f"{name} says a version ({k})"]
    if name == "colors.toml" and not all(k in t or short in t for k, short in (("background", "bg"), ("foreground", "fg"))):
        return ["colors.toml without background or foreground"]
    if name == "theme.toml" and not ("colors" in t or any("colors" in (t.get(m) or {}) for m in ("dark", "light"))):
        return ["theme.toml without [colors], [dark.colors] or [light.colors]"]
    if name == "alacritty.toml" and "primary" not in (t.get("colors") or {}):
        return ["alacritty.toml without [colors.primary]"]
    return []


def check(token):
    url, schema = base()
    problems = []
    try:
        cat = get(f"{url}/catalog.json")
    except Exception as err:
        return [f"catalog.json could not be fetched: {err}"], {}
    if not isinstance(cat, dict):
        return [f"catalog.json is not an object ({type(cat).__name__})"], {}
    if cat.get("schema_version") != schema:
        problems.append(f"schema_version is {cat.get('schema_version')!r}, the import reads {schema}")
    themes = cat.get("themes")
    if not isinstance(themes, list) or not themes:
        return problems + ["no list of themes"], {}
    bad = {}
    for e in themes:
        p = entry_problems(e) if isinstance(e, dict) else ["not an object"]
        if p:
            bad[e.get("slug", "?") if isinstance(e, dict) else "?"] = p
    share = len(bad) / len(themes)
    if share > 0.02:
        problems.append(f"{len(bad)} of {len(themes)} entries ({share:.0%}) are of another shape; first: "
                        + "; ".join(f"{k}: {', '.join(v)}" for k, v in list(bad.items())[:5]))
    good = [e for e in themes if isinstance(e, dict) and not entry_problems(e)]
    sample = sorted(good, key=lambda e: -(e.get("stars") or 0))[:3]
    sample += [e for e in good if (e.get("supertheme") or "theme.toml" in (e.get("installed_files") or []))][:2]
    for e in sample:
        for p in palette_problems(e, token):
            problems.append(f"{e['slug']}: {p}")
    return problems, {"themes": len(themes), "left_out": len(bad), "sampled": [e["slug"] for e in sample]}


def issue(problems, facts, token, repo):
    api = f"https://api.github.com/repos/{repo}"

    def call(method, path, body=None):
        req = urllib.request.Request(api + path, method=method,
                                     data=json.dumps(body).encode() if body is not None else None,
                                     headers={"Authorization": f"Bearer {token}", "User-Agent": UA,
                                              "Accept": "application/vnd.github+json",
                                              "Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=60) as r:
            return json.loads(r.read() or b"{}")

    open_issues = [i for i in call("GET", "/issues?state=open&per_page=100")
                   if i.get("title") == TITLE and "pull_request" not in i]
    if problems:
        body = ("The weekly check (tests/ci/theme-catalog-contract.py, ADR 0420) found the community theme "
                "catalog no longer has the shape the import reads. Installed themes are not affected; "
                "new installs may refuse until the import is brought up to date.\n\n"
                + "\n".join(f"- {p}" for p in problems)
                + f"\n\nFacts: `{json.dumps(facts)}`")
        if open_issues:
            call("PATCH", f"/issues/{open_issues[0]['number']}", {"body": body})
        else:
            call("POST", "/issues", {"title": TITLE, "body": body})
    else:
        for i in open_issues:
            call("POST", f"/issues/{i['number']}/comments",
                 {"body": f"The catalog agrees with the import again: `{json.dumps(facts)}`"})
            call("PATCH", f"/issues/{i['number']}", {"state": "closed"})


def main():
    token = os.environ.get("GITHUB_TOKEN")
    problems, facts = check(token)
    print(json.dumps({"problems": problems, **facts}, indent=1))
    if "--issue" in sys.argv:
        repo = os.environ.get("GITHUB_REPOSITORY")
        if token and repo:
            issue(problems, facts, token, repo)
        else:
            print("no GITHUB_TOKEN or GITHUB_REPOSITORY: no issue kept")
    return 0


if __name__ == "__main__":
    sys.exit(main())
