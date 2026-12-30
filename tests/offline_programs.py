#!/usr/bin/env python3
"""The programs Simurvan runs, and the packages on the medium that bring
them (ADR 0324): every program the shell, the simurvan commands and the
session scripts start is in packaging/programs.tsv, and the package that
brings it is installed from the medium, so nothing a feature needs is
fetched or missing after an offline install.

Usage: offline_programs.py ROOT            check the table against the tree
       offline_programs.py ROOT --list     the programs found, and where
       offline_programs.py ROOT --words     the programs in the bash script
                                           on standard input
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
NOT_PROGRAMS = set()
TABLE = "packaging/programs.tsv"
# Commands that run the command after them, and what comes between: its
# options (and their values), as a regex over what follows the word.
WRAPPERS = {
    "exec": r"(?:\s+-a\s+\S+|\s+-[cl]+)*",
    "time": r"(?:\s+-p)?",
    "timeout": r"(?:\s+-[ksv]\S*(?:\s+[0-9.]+[smhd]?)?|\s+--\S+)*\s+[0-9.]+[smhd]?",
    "setsid": r"(?:\s+-[cfw]+)*",
    "nice": r"(?:\s+-n\s+-?[0-9]+|\s+-[0-9]+)*",
}


def js_array(text, at):
    """The elements of the JS array literal that opens at text[at] ("["),
    each as its source text, split at the commas outside strings and
    brackets."""
    parts, cur, depth, i, quote = [], "", 0, at, ""
    while i < len(text):
        c = text[i]
        if quote:
            cur += c
            if c == "\\" and i + 1 < len(text):
                cur += text[i + 1]
                i += 1
            elif c == quote:
                quote = ""
        elif c in "\"'`":
            quote = c
            cur += c
        elif c in "[({":
            depth += 1
            if depth > 1:
                cur += c
        elif c in "])}":
            depth -= 1
            if depth == 0:
                parts.append(cur.strip())
                break
            cur += c
        elif c == "," and depth == 1:
            parts.append(cur.strip())
            cur = ""
        else:
            cur += c
        i += 1
    return parts


def js_strings(expr):
    """Every string literal in a JS expression, '...', "..." or `...`,
    with its escapes undone."""
    out = []
    for m in re.finditer(r"'((?:[^'\\]|\\.)*)'|\"((?:[^\"\\]|\\.)*)\"|`((?:[^`\\]|\\.)*)`", expr):
        body = next(g for g in m.groups() if g is not None)
        out.append(re.sub(r"\\(.)", r"\1", body))
    return out


def shell_programs():
    found = {}
    for f in sorted((ROOT / "shell").rglob("*")):
        if f.suffix not in (".qml", ".js"):
            continue
        text = f.read_text(errors="replace")
        for m in re.finditer(r'(?:\bcommand\s*[:=]\s*|\bcmd\s*=\s*|execDetached\(\s*)\[\s*"([^"]+)"', text, re.M):
            prog = m.group(1)
            if prog.startswith("/"):
                continue  # our own scripts, checked as scripts
            found.setdefault(prog, f"{f.relative_to(ROOT)}")
            if prog in ("sh", "bash"):
                rest = js_array(text, text.rindex("[", 0, m.start(1)))
                # each element kept as its source, so a plain "..." script
                # is read as a string like any other (Greptile on #381)
                if len(rest) > 2 and js_strings(rest[1]) == ["-c"]:
                    # the script: every string of the argument after -c, in
                    # either quote style, each branch of a conditional
                    for script in js_strings(rest[2]):
                        for word in script_words(script):
                            found.setdefault(word, f"{f.relative_to(ROOT)}")
        # a map of commands the page runs (PowerPage's commands)
        for block in re.findall(r"\bcommands:\s*\(\{(.*?)\}\)", text, re.S):
            for prog in re.findall(r':\s*\[\s*"([a-z][a-z0-9_.+-]*)"', block):
                found.setdefault(prog, f"{f.relative_to(ROOT)}")
    return found


def rust_programs():
    found = {}
    pat = re.compile(r'(?:Command::new|\b(?:run|output|status|cmd|program|tool|spawn|exec|capture|command|run_tool|run_quiet|run_limited|quiet))\(\s*"([a-z][a-z0-9_.+-]*)"')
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
    "builtin kill time select coproc compgen umask ulimit shopt getopts hash alias unalias "
    "caller disown fg bg jobs suspend enable help logout times dirs complete compopt "
    "typeset bind fc history".split()
)


def open_quote(line, quote=""):
    """The quote a line of bash leaves open at its end ("", "'" or '"'),
    given the one open at its start."""
    i = 0
    while i < len(line):
        c = line[i]
        if quote == "'":
            if c == "'":
                quote = ""
        elif quote == '"':
            if c == "\\":
                i += 1
            elif c == '"':
                quote = ""
        else:
            if c == "\\":
                i += 1
            elif c == "#" and (i == 0 or line[i - 1] in " \t;|&("):
                break
            elif c in "'\"":
                quote = c
        i += 1
    return quote


def subshell(line, i):
    """The body of the $( ... ) whose "(" is at line[i], and where it ends."""
    depth, j, quote = 0, i, ""
    while j < len(line):
        c = line[j]
        if quote:
            if c == "\\" and quote == '"':
                j += 1
            elif c == quote:
                quote = ""
        elif c in "'\"":
            quote = c
        elif c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return line[i + 1 : j], j + 1
        j += 1
    return line[i + 1 :], len(line)


def unquote(line):
    """A line with its quoted words emptied: '...' and "..." become '' and
    "", except the $( ... ) inside double quotes, which run and are kept,
    each as a command of its own."""
    out, i = [], 0
    while i < len(line):
        c = line[i]
        if c == "\\":
            out.append(line[i : i + 2])
            i += 2
        elif c == "#" and (i == 0 or line[i - 1] in " \t;|&("):
            break  # a comment
        elif line.startswith("((", i) or line.startswith("$((", i):
            # arithmetic: no program runs in it
            j, depth = i + (1 if c == "$" else 0), 0
            while j < len(line):
                depth += {"(": 1, ")": -1}.get(line[j], 0)
                j += 1
                if depth == 0:
                    break
            out.append("0")
            i = j
        elif c == "'":
            j = line.find("'", i + 1)
            i = len(line) if j < 0 else j + 1
            out.append("''")
        elif c == '"':
            i += 1
            kept = []
            while i < len(line) and line[i] != '"':
                if line[i] == "\\":
                    i += 2
                elif line.startswith("$(", i) and not line.startswith("$((", i):
                    body, i = subshell(line, i + 1)
                    kept.append("$(" + unquote(body) + ")")
                else:
                    i += 1
            i += 1
            out.append(" ; ".join(kept) if kept else '""')
        elif line.startswith("$(", i) and not line.startswith("$((", i):
            body, i = subshell(line, i + 1)
            out.append("$(" + unquote(body) + ")")
        else:
            out.append(c)
            i += 1
    return "".join(out)


def logical_lines(text):
    """The script's lines as bash reads them: a line ending in a backslash,
    or inside a quoted string, joined to the next (a multi-line awk program
    is one argument), and a here-document's body, up to its end word, left
    out."""
    out, cur, quote, ending = [], "", "", None
    for line in text.splitlines():
        if ending is not None:
            if line.strip() == ending:
                ending = None
            continue
        if not quote and line.lstrip().startswith("#"):
            continue
        quote = open_quote(line, quote)
        if quote:
            cur += line + " "
            continue
        if line.endswith("\\"):
            cur += line[:-1] + " "
            continue
        line = cur + line
        cur = ""
        out.append(line)
        m = re.search(r"<<-?\s*['\"]?([A-Za-z_][A-Za-z0-9_]*)['\"]?", line)
        if m:
            ending = m.group(1)
    if cur:
        out.append(cur)
    return out


def script_words(text):
    """The words in command position in a bash script: rough, but never
    mistakes a quoted word or arithmetic for a program."""
    funcs = set(re.findall(r"^\s*([a-zA-Z_][a-zA-Z0-9_-]*)\s*\(\)\s*\{", text, re.M))
    words = set()
    cases = 0
    for line in logical_lines(text):
        if line.lstrip().startswith("#"):
            continue
        line = unquote(line)
        # inside a case, a line's patterns up to its ")" are not commands
        if cases and re.match(r"^\s*\(?[^();]*\)", line) and not re.match(r"^\s*esac\b", line):
            line = line[line.index(")") + 1 :]
        cases += len(re.findall(r"\bcase\b.*\bin\b", line)) - len(re.findall(r"\besac\b", line))
        cases = max(cases, 0)
        for m in re.finditer(
            # what starts a command: a line, $( ), ; | &, a group's { or
            # a subshell's ( (not an array's =( nor a ${ }), and the
            # keywords before a command (Graphite on #381: if, elif, while
            # and until were taken as the word and hid the program after)
            r"(\$\(|^|[;|&]|(?<!=)\(|(?<!\$)\{|\b(?:then|do|else|if|elif|while|until)\b|!)\s*"
            r"(?!(?:if|elif|while|until|then|do|else)(?![A-Za-z0-9_.+-]))"
            r"([A-Za-z][A-Za-z0-9_.+-]*)(\)|\s|$)",
            line
        ):
            lead, w, after = m.group(1), m.group(2), m.group(3)
            if after == ")" and lead != "$(":
                continue  # a case label
            if w in WRAPPERS:
                # a command that runs another: that one is run too, the
                # first word after its options (exec -a NAME, timeout's
                # duration)
                if w not in BUILTINS:
                    words.add(w)
                nxt = re.match(WRAPPERS[w] + r"\s+([A-Za-z][A-Za-z0-9_.+-]*)", line[m.end(2) :])
                if nxt and nxt.group(1) not in BUILTINS and nxt.group(1) not in funcs:
                    words.add(nxt.group(1))
                continue
            if w in BUILTINS or w in funcs:
                continue
            words.add(w)
        # command -v NAME: the program is looked for because it is run
        for m in re.finditer(r"\bcommand\s+-v\s+(?:--\s+)?([A-Za-z][A-Za-z0-9_.+-]*)", line):
            words.add(m.group(1))
    # A program held in an array the script runs: NAME=(prog ...) and
    # "${NAME[@]}" in command position (after exec, env, setsid or --).
    for name in set(re.findall(r'"\$\{([A-Za-z_][A-Za-z0-9_]*)\[@\]\}"', text)):
        lead = r'(?:^\s*|[;&|(]\s*|\b(?:exec|setsid|env)\s+|\s--\s+)"\$\{' + name + r'\[@\]\}"'
        if re.search(lead, text, re.M):
            for m in re.finditer(r"\b" + name + r"=\(\s*([A-Za-z][A-Za-z0-9_.+-]*)", text):
                words.add(m.group(1))
    return words


def script_programs():
    found = {}
    for f in sorted((ROOT / "system/usr/share/simurvan/bin").iterdir()):
        if f.is_file():
            text = f.read_text(errors="replace")
            for w in script_words(text):
                found.setdefault(w, f"{f.relative_to(ROOT)}")
            # a program a script runs through a variable: X=${SIMURVAN_X:-prog}
            for m in re.finditer(r"\b([A-Z_]+)=\$\{[A-Z_]+:-([A-Za-z][A-Za-z0-9_.+-]*)\}", text):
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
    if "--words" in sys.argv:
        print(" ".join(sorted(script_words(sys.stdin.read()))))
        return 0
    if "--table" in sys.argv:
        return write_table(sys.argv[sys.argv.index("--table") + 1 :])
    return check()


if __name__ == "__main__":
    sys.exit(main())
