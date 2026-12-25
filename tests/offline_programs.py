#!/usr/bin/env python3
"""The programs Simurvan runs, and the packages on the medium that bring
them (ADR 0324): every program the shell, the simurvan commands and the
session scripts start is in packaging/programs.tsv, and the package that
brings it is installed from the medium, so nothing a feature needs is
fetched or missing after an offline install.

Usage: offline_programs.py ROOT            check the table against the tree
       offline_programs.py ROOT --list     the programs found, and where
       offline_programs.py ROOT --table CORE.files EXTRA.files
                                           write the table from the pinned
                                           snapshot's files databases
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")

# Words that are not programs: our own commands, and words the rough
# reading of the scripts takes for one.
OURS = {"simurvan"}
NOT_PROGRAMS = {
    # setup-user: variables of its awk program
    "i", "l2", "l3", "found",
    # console-font: arithmetic, w / (px / 2)
    "w",
    # hardware-notice: package names in a case's labels
    "broadcom-wl-dkms", "dkms",
}
TABLE = "packaging/programs.tsv"


def shell_programs():
    found = {}
    for f in sorted((ROOT / "shell").rglob("*")):
        if f.suffix not in (".qml", ".js"):
            continue
        text = f.read_text(errors="replace")
        for m in re.finditer(
            r'(?:\bcommand\s*[:=]\s*|\bcmd\s*=\s*|execDetached\(\s*)\[\s*"([^"]+)"(?:\s*,\s*"([^"]*)"(?:\s*,\s*"([^"]*)")?)?',
            text,
            re.M,
        ):
            prog = m.group(1)
            if prog.startswith("/"):
                continue  # our own scripts, checked as scripts
            if prog in ("sh", "bash") and m.group(2) == "-c" and m.group(3):
                for word in script_words(m.group(3)):
                    found.setdefault(word, f"{f.relative_to(ROOT)}")
            found.setdefault(prog, f"{f.relative_to(ROOT)}")
        # a map of commands the page runs (PowerPage's commands)
        for block in re.findall(r"\bcommands:\s*\(\{(.*?)\}\)", text, re.S):
            for prog in re.findall(r':\s*\[\s*"([a-z][a-z0-9_.+-]*)"', block):
                found.setdefault(prog, f"{f.relative_to(ROOT)}")
    return found


def rust_programs():
    found = {}
    pat = re.compile(r'(?:Command::new|\b(?:run|output|status|cmd|program|tool|spawn|exec|capture|command|run_tool|run_quiet|quiet))\(\s*"([a-z][a-z0-9_.+-]*)"')
    for f in sorted((ROOT / "crates").rglob("*.rs")):
        text = f.read_text(errors="replace")
        # tests name programs that are never run on the system
        # the installer and the rescue run on the live medium, not here
        if "/tests/" in str(f) or "simurvan-install-core" in str(f) or "simurvan-installer/" in str(f):
            continue
        body = text.split("#[cfg(test)]")[0]
        for m in pat.finditer(body):
            found.setdefault(m.group(1), f"{f.relative_to(ROOT)}")
    return found


BUILTINS = set(
    "if then else elif fi for while until do done case esac in function return local "
    "declare readonly export unset set shift trap wait exit echo printf read cd test true "
    "false break continue eval exec source command type mapfile readarray let pushd popd "
    "builtin kill time select coproc compgen".split()
)


def script_words(text):
    """The words in command position in a bash script: rough, but never
    mistakes a quoted word or arithmetic for a program."""
    funcs = set(re.findall(r"^\s*([a-zA-Z_][a-zA-Z0-9_-]*)\s*\(\)\s*\{", text, re.M))
    words = set()
    for line in text.splitlines():
        if line.lstrip().startswith("#"):
            continue
        line = re.sub(r"\s#.*$", "", line)
        line = re.sub(r"\$?\(\([^)]*\)\)", "", line)
        line = re.sub(r"'[^']*'", "''", line)
        line = re.sub(
            r'"((?:[^"\\]|\\.)*)"',
            lambda m: " ; ".join("$(" + x + ")" for x in re.findall(r"\$\(([^)]*)\)", m.group(1))) or '""',
            line,
        )
        for m in re.finditer(
            r"(\$\(|^|[;|&]|\bthen\b|\bdo\b|\belse\b|\bexec\b|!|\btimeout\s+[0-9.]+)\s*([a-z][a-z0-9_.+-]*)(\)|\s|$)", line
        ):
            lead, w, after = m.group(1), m.group(2), m.group(3)
            if after == ")" and lead != "$(":
                continue  # a case label
            if w in BUILTINS or w in funcs:
                continue
            words.add(w)
    return words


def script_programs():
    found = {}
    for f in sorted((ROOT / "system/usr/share/simurvan/bin").iterdir()):
        if f.is_file():
            text = f.read_text(errors="replace")
            for w in script_words(text):
                found.setdefault(w, f"{f.relative_to(ROOT)}")
            # a program a script runs through a variable: X=${SIMURVAN_X:-prog}
            for m in re.finditer(r"\b([A-Z_]+)=\$\{[A-Z_]+:-([a-z][a-z0-9_.+-]*)\}", text):
                # run as "$NAME" (after env, an assignment, setsid, ...)
                lead = r'(?:^\s*|[;&|(]\s*|\b(?:exec|setsid(?:\s+-f)?|env(?:\s+-u\s+\S+)*|[A-Z_]+=\S*)\s+)'
                if re.search(lead + rf'"\${m.group(1)}"', text, re.M):
                    found.setdefault(m.group(2), f"{f.relative_to(ROOT)}")
    # hypridle's commands run under sh -c
    for f in sorted((ROOT / "system/usr/share/simurvan/hypr").glob("*.conf")):
        for m in re.finditer(r"^\s*(?:lock_cmd|unlock_cmd|before_sleep_cmd|after_sleep_cmd|on-timeout|on-resume)\s*=\s*(.+)$", f.read_text(), re.M):
            for w in script_words(m.group(1)):
                found.setdefault(w, f"{f.relative_to(ROOT)}")
    # what the system's units start
    for f in sorted((ROOT / "system/usr/lib/systemd").rglob("*")):
        if f.is_file():
            for m in re.finditer(r"^Exec[A-Za-z]*=[-@+!:]*(?:/usr)?/s?bin/([a-z][a-z0-9_.+-]*)", f.read_text(errors="replace"), re.M):
                found.setdefault(m.group(1), f"{f.relative_to(ROOT)}")
    return found


def hypr_programs():
    found = {}
    for f in sorted((ROOT / "system/usr/share/simurvan/hypr").glob("*.lua")):
        text = f.read_text(errors="replace")
        for m in re.finditer(r'(?:\brun|\bapp|\bhere|\bshow|exec_cmd)\(\s*"([a-z][a-z0-9_.+-]*)[ "]', text):
            found.setdefault(m.group(1), f"{f.relative_to(ROOT)}")
        for m in re.finditer(r'=\s*"(qs|hyprctl|wpctl|playerctl) ', text):
            found.setdefault(m.group(1), f"{f.relative_to(ROOT)}")
    return found


def programs():
    found = {}
    for d in (shell_programs(), rust_programs(), script_programs(), hypr_programs()):
        for k, v in d.items():
            found.setdefault(k, v)
    for k in OURS | NOT_PROGRAMS:
        found.pop(k, None)
    return found


def install_set():
    """What an install puts on the machine by name: base.txt and the lists
    of crates/simurvan-system/src/baseline.rs, with the CPUs' microcode."""
    names = []
    for line in (ROOT / "installer/packages/base.txt").read_text().splitlines():
        line = line.split("#")[0].strip()
        if line:
            names.append(line)
    src = (ROOT / "crates/simurvan-system/src/baseline.rs").read_text()
    for const in ("BASE_KERNEL", "BASE_TOOLS", "DEVELOPER", "APPS_X86_64"):
        m = re.search(r"pub const " + const + r": \[&str; \d+\] = \[(.*?)\n\];", src, re.S)
        if not m:
            raise SystemExit(f"offline_programs: no {const} in baseline.rs")
        names += re.findall(r'^\s*"([^"]+)",', m.group(1), re.M)
    return names + ["intel-ucode", "amd-ucode"]


def read_table():
    rows = {}
    for n, line in enumerate((ROOT / TABLE).read_text().splitlines(), 1):
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) != 3 or not all(parts):
            raise SystemExit(f"{TABLE}:{n}: not PROGRAM<TAB>PACKAGE<TAB>BROUGHT_BY: {line!r}")
        if parts[0] in rows:
            raise SystemExit(f"{TABLE}:{n}: {parts[0]} twice")
        rows[parts[0]] = (parts[1], parts[2])
    return rows


def check():
    found = programs()
    rows = read_table()
    listed = set(install_set())
    bad = []
    for prog in sorted(found):
        if prog not in rows:
            bad.append(f"{prog} ({found[prog]}) is run but not in {TABLE}: which package has it, and is it installed?")
    for prog, (pkg, by) in sorted(rows.items()):
        if prog not in found:
            bad.append(f"{TABLE}: {prog} is no longer run anywhere; take its row out")
        if by not in listed:
            bad.append(f"{TABLE}: {prog} comes with {pkg} through {by}, which the install does not list")
        if pkg in listed and by != pkg:
            bad.append(f"{TABLE}: {prog}: {pkg} is listed itself, so it is brought by {pkg}")
    for b in bad:
        print("FAIL", b)
    print(f"offline programs: {len(found)} programs, {len(bad)} problems")
    return 1 if bad else 0


def load_files_db(paths):
    """The pinned snapshot's .files databases: each package's
    dependencies, what it provides, and its programs in /usr/bin."""
    import tarfile

    deps, prov, owner, names = {}, {}, {}, {}
    for path in paths:
        with tarfile.open(path) as t:
            entries = {}
            for m in t.getmembers():
                if m.isfile():
                    d, f = m.name.split("/")
                    entries.setdefault(d, {})[f] = t.extractfile(m).read().decode()
        for d, files in entries.items():
            sec, cur = {}, None
            for line in files.get("desc", "").splitlines() + files.get("files", "").splitlines():
                if line.startswith("%") and line.endswith("%"):
                    cur = line.strip("%")
                    sec.setdefault(cur, [])
                elif line and cur:
                    sec[cur].append(line)
            name = sec["NAME"][0]
            deps[name] = [re.split("[<>=]", x)[0] for x in sec.get("DEPENDS", [])]
            for p in sec.get("PROVIDES", []):
                prov.setdefault(re.split("[<>=]", p)[0], []).append(name)
            for x in sec.get("FILES", []):
                m = re.match(r"usr/bin/([^/]+)$", x)
                if m:
                    owner.setdefault(m.group(1), []).append(name)
    return deps, prov, owner


def write_table(dbs):
    deps, prov, owner = load_files_db(dbs)

    def resolve(n):
        return n if n in deps else (prov.get(n) or [None])[0]

    def closure(b):
        seen, stack = set(), [b]
        while stack:
            r = resolve(stack.pop())
            if r and r not in seen:
                seen.add(r)
                stack += deps[r]
        return seen

    listed = install_set()
    order = ["base"] + [x for x in listed if x != "base"]
    closures = {b: closure(b) for b in order}
    rows, missing = [], []
    for prog in sorted(programs()):
        have = [p for p in owner.get(prog, []) if any(p in closures[b] for b in order)]
        if not have:
            missing.append(f"{prog} (in {', '.join(owner.get(prog, [])) or 'no package'})")
            continue
        pkg = have[0]
        by = pkg if pkg in listed else next(b for b in order if pkg in closures[b])
        rows.append(f"{prog}\t{pkg}\t{by}")
    if missing:
        for m in missing:
            print("NOT INSTALLED", m)
        return 1
    head = [l for l in (ROOT / TABLE).read_text().splitlines() if l.startswith("#")]
    (ROOT / TABLE).write_text("\n".join(head + rows) + "\n")
    print(f"{TABLE}: {len(rows)} programs")
    return 0


def main():
    if "--list" in sys.argv:
        found = programs()
        for k in sorted(found):
            print(k, found[k])
        return 0
    if "--table" in sys.argv:
        return write_table(sys.argv[sys.argv.index("--table") + 1 :])
    return check()


if __name__ == "__main__":
    sys.exit(main())
