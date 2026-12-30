#!/usr/bin/env bash
# simurvan:exclusive
# The terminal (ADR 0219): the shell's history search on Up and Down, the
# prompt, the terminal's look, and the terminal and Files keys starting in
# the folder in front. Runs bash in a pseudo-terminal with Simurvan's
# bashrc and types into it as a person would.
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
export ROOT
command -v python3 >/dev/null || { echo "missing: python3"; exit 1; }
exec python3 - <<'PY'
import hashlib, os, pty, re, select, shutil, subprocess, sys, tempfile, time

root = os.environ["ROOT"]
rc = os.path.join(root, "system/usr/share/simurvan/bash/bashrc")
passed = failed = 0
def ok(name, cond, why=""):
    global passed, failed
    if cond:
        passed += 1; print("ok  ", name)
    else:
        failed += 1; print("FAIL", name, why)

def rd(p):
    return open(os.path.join(root, p), encoding="utf-8").read()

home = tempfile.mkdtemp()
hist = os.path.join(home, ".bash_history")
HISTORY = "echo nano-1\nls -la\necho nano-2\necho git-1\necho nano-3\necho last-1\n"
os.makedirs(os.path.join(home, "src/app/.git"))
open(os.path.join(home, "src/app/.git/HEAD"), "w").write("ref: refs/heads/main\n")
bad = os.path.join(home, "$(touch PWNED)")
os.makedirs(bad)
for d in ("Downloads", "Music", "Documents", "src/app"):
    os.makedirs(os.path.join(home, d), exist_ok=True)
os.makedirs(os.path.join(home, "bin"))
# pkgfile as Arch has it: which package holds a program. The program is
# one no machine has, so the test never runs a real one (a CI runner has htop).
MISSING = "simurvan-not-here"
assert shutil.which(MISSING, path="/usr/bin:/bin") is None, MISSING
open(os.path.join(home, "bin/pkgfile"), "w").write(f'#!/bin/sh\n[ "$2" = -- ] && [ "$3" = {MISSING} ] && echo extra/{MISSING}\nexit 0\n')
os.chmod(os.path.join(home, "bin/pkgfile"), 0o755)
init = os.path.join(home, "init")
open(init, "w").write(f". {rc}\nHISTFILE={hist}\nhistory -c; history -r\n")

def session(keys, wait=1.2):
    """Type keys into an interactive bash, the same history each time;
    return what the screen received."""
    open(hist, "w").write(HISTORY)
    pid, fd = pty.fork()
    if pid == 0:
        env = {"HOME": home, "PATH": os.path.join(home, "bin") + ":/usr/bin:/bin", "LANG": "C.UTF-8", "TERM": "xterm-256color", "COLUMNS": "120",
               "LINES": "40", "INPUTRC": "/dev/null", "HOSTNAME": "pc"}
        os.chdir(home)
        os.execve("/bin/bash", ["bash", "--noprofile", "--rcfile", init, "-i"], env)
    out = b""
    def drain(t, until=None):
        # Read for t seconds, or (with until) only until the screen shows
        # what the step waits for: a slow runner never cuts a step short.
        nonlocal out
        end = time.time() + t
        while time.time() < end:
            if until is not None and re.search(until, plain(out.decode("utf-8", "replace"))):
                return
            r, _, _ = select.select([fd], [], [], 0.05)
            if r:
                try:
                    out += os.read(fd, 65536)
                except OSError:
                    return
    drain(wait)
    for k in keys:
        if callable(k):
            k()
            continue
        k, t, until = (k + (None,))[:3] if isinstance(k, tuple) else (k, 0.45, None)
        os.write(fd, k.encode())
        drain(t, until)
    os.write(fd, b"exit\r")
    drain(0.5)
    try:
        os.kill(pid, 9)
    except ProcessLookupError:
        pass
    os.waitpid(pid, 0)
    return out.decode("utf-8", "replace")

def plain(s):
    s = re.sub(r"\x1b\][^\x07]*\x07", "", s)
    s = re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", s)
    return s.replace("\r", "")

# Up with "echo nano" typed goes through the commands that begin so,
# newest first; Enter runs the one shown.
def ran(out):
    return re.findall(r"^(nano-\d|git-\d|last-\d)$", plain(out), re.M)
out = session(["echo nano", "\x1b[A", "\r"])
ok("Up with a start typed brings back the newest command that begins so", ran(out) == ["nano-3"], ran(out))
out = session(["echo nano", "\x1b[A", "\x1b[A", "\r"])
ok("Up again skips the commands that begin otherwise", ran(out) == ["nano-2"], ran(out))
out = session(["echo nano", "\x1b[A", "\x1b[A", "\x1b[A", "\x1b[B", "\r"])
ok("Down goes back toward the newest match", ran(out) == ["nano-2"], ran(out))
out = session(["\x1bOA", "\r"])
ok("with nothing typed, Up (also as \\eOA) is the last command", ran(out) == ["last-1"], ran(out))

# The prompt.
out = session(["cd src/app\r", "false\r"])
p = plain(out)
ok("the prompt names the folder, its parents and the branch", re.search(r"~/src/app  main ›", p) is not None, p[-300:])
ok("a failed command turns the mark into its exit code", re.search(r"main 1 ›", p) is not None, p[-200:])
ok("the folder is the terminal's title and OSC 7 says where it is",
   "\x1b]0;app\x07" in out and re.search(r"\x1b\]7;file://pc/.+/src/app\x07", out) is not None)
ok("the prompt is marked for foot's prompt jumps (OSC 133)", "\x1b]133;A\x07" in out)
os.makedirs(os.path.join(home, ".config/simurvan"), exist_ok=True)
open(os.path.join(home, ".config/simurvan/theme.json"), "w").write('{"colors": {"muted": "#9A9588", "accent": "#D9B66C", "danger": "#EC9A79"}}')
out = session(["true\r", "false\r"])
ok("the mark is the theme's accent, the parents its muted colour, a failure its danger colour",
   "\x1b[38;2;217;182;108m" in out and "\x1b[38;2;154;149;136m" in out and "\x1b[38;2;236;154;121m" in out)
os.remove(os.path.join(home, ".config/simurvan/theme.json"))
# A theme applied while the terminal is open recolours it at the next prompt.
foot_theme = os.path.join(home, ".config/foot/simurvan-theme.ini")
os.makedirs(os.path.dirname(foot_theme), exist_ok=True)
open(foot_theme, "w").write("[colors-dark]\nbackground=1A1D24\nforeground=ECE6D8\ncursor=1A1D24 D9B66C\nregular3=D9B66C\nbright4=AFC6F0\n")
light = "[colors-light]\nbackground=FFFDF8\nforeground=13203F\ncursor=FFFDF8 1D44C2\nregular3=9A5B00\nbright4=15339A\n"
out = session(["true\r", "true\r"])
ok("nothing is sent while the theme is the one the terminal opened with", "\x1b]11;" not in out)
out = session(["true\r", lambda: open(foot_theme, "w").write(light), "true\r"])
ok("a theme applied while it is open recolours the terminal at the next prompt",
   all(x in out for x in ["\x1b]11;#FFFDF8\x07", "\x1b]10;#13203F\x07", "\x1b]12;#1D44C2\x07",
                          "\x1b]4;3;#9A5B00\x07", "\x1b]4;12;#15339A\x07"]), repr(out[-400:]))
os.remove(foot_theme)
out = session(["cd '$(touch PWNED)'\r", "true\r"])
ok("a folder's name is shown, never run", not os.path.exists(os.path.join(home, "PWNED"))
   and not os.path.exists(os.path.join(bad, "PWNED")) and "$(touch PWNED)" in plain(out))
# Wait for the next prompt (up to 30 s), not a fixed 5.6 s: on a busy
# runner the prompt came back late and the line was not drawn yet.
# A busy runner may take 6 s or more for `sleep 5` (CI on #463 drew "6s"):
# any whole number of seconds from five up is the right line.
took_line = r"~  (?:[5-9]|[1-9]\d+)s ›"
out = session([("sleep 5\r", 30, took_line)])
ok("how long a command took shows past five seconds", re.search(took_line, plain(out)) is not None, plain(out)[-120:])
out = session(["echo a\r", "echo b\r"])
ok("no time shown for quick commands", not re.search(r"\d+s ›", plain(out)))
ok("each prompt reads the other terminals' new commands", "history -n" in rd("system/usr/share/simurvan/bash/bashrc"))
ok("history is written as commands run (every terminal sees them)",
   "echo b" in open(hist).read())

# A folder by its name: Enter on a name that is no command goes there.
def pwds(out):
    return re.findall(r"^PWD=(\S+)$", plain(out), re.M)
out = session(["downloads\r", "echo PWD=$PWD\r"])
ok("a folder's name in any case goes there (downloads -> ~/Downloads)", pwds(out) == [home + "/Downloads"], pwds(out))
ok("the line shows the cd it ran", "cd ~/Downloads" in plain(out), plain(out)[-300:])
out = session(["cd downlods\r", "echo PWD=$PWD\r"])
ok("cd with a typo in the name goes to the folder", pwds(out) == [home + "/Downloads"], pwds(out))
out = session(["mus\r", "echo PWD=$PWD\r"])
ok("the start of a name (three letters or more) is enough when only one folder starts so", pwds(out) == [home + "/Music"], pwds(out))
out = session(["do\r", "echo PWD=$PWD\r"])
ok("too short, or two folders start so (Downloads, Documents): nothing is guessed", pwds(out) == [home], pwds(out))
out = session(["cd src\r", "music\r", "echo PWD=$PWD\r"])
ok("a folder in home is found from anywhere", pwds(out) == [home + "/Music"], pwds(out))
out = session(["cd src/app\r", "cd\r", "app\r", "echo PWD=$PWD\r"])
ok("the folders you go to are found by name from anywhere (app -> ~/src/app)", pwds(out) == [home + "/src/app"], pwds(out))
out = session(["echo\r", "true\r", "for x in 1; do\r", "music\r", "done\r", "echo PWD=$PWD\r"])
ok("a command keeps its name, and a line inside a loop is never rewritten", pwds(out) == [home] and "cd ~/Music" not in plain(out), plain(out)[-300:])
out = session(["'music'\r", "echo PWD=$PWD\r"])
ok("a quoted word is left as typed", pwds(out) == [home], pwds(out))
# A program that is not installed.
out = session([MISSING + "\r", "echo CODE=$?\r"])
ok("a program not installed names its package", f"{MISSING}: not installed." in plain(out) and f"sudo pacman -S {MISSING}" in plain(out), plain(out)[-300:])
ok("and the exit code stays 127", "CODE=127" in plain(out))
out = session(["grpe x /dev/null\r"])
ok("a typo of an installed command offers it", "Did you mean grep?" in plain(out), plain(out)[-300:])
# A command of ten seconds or more says it is done (foot shows it when its
# window is not in front).
out = session(["sleep 0; __sp_t0=$((SECONDS - 12))\r"])
ok("a long command sends a notification when it ends (OSC 777)", re.search(r"\x1b\]777;notify;Done in 12s;sleep 0\x07", out) is not None, repr(out[-300:]))
out = session(["echo quick\r"])
ok("a quick one sends none", "777;notify" not in out)

# The bashrc stays quiet and safe.
b = rd("system/usr/share/simurvan/bash/bashrc")
ok("only interactive shells read it", "[[ $- == *i* ]] || return 0" in b)
ok("the prompt starts no program (no git, no subshell in PS1)", "$(git" not in b and "`" not in b.split("PROMPT_COMMAND")[0].split("# ---- The prompt")[1].replace("`git`", ""))
ok("Up and Down search by what is typed, both key modes",
   all(f'bind \'"{k}": history-search-{d}\'' in b for k, d in [("\\e[A", "backward"), ("\\e[B", "forward"), ("\\eOA", "backward"), ("\\eOB", "forward")]))

# setup-user adds the one line to ~/.bashrc once and places foot's file.
def setup_user(h):
    stub = os.path.join(h, "bin")
    os.makedirs(stub, exist_ok=True)
    open(os.path.join(stub, "simurvan"), "w").write("#!/bin/sh\nexit 0\n")
    os.chmod(os.path.join(stub, "simurvan"), 0o755)
    env = {"HOME": h, "PATH": stub + ":/usr/bin:/bin", "XDG_CONFIG_HOME": os.path.join(h, ".config"),
           "SIMURVAN_SKEL": os.path.join(root, "system/usr/share/simurvan/skel")}
    return subprocess.run(["bash", os.path.join(root, "system/usr/share/simurvan/bin/setup-user")],
                          env=env, capture_output=True, text=True)
line = ". /usr/share/simurvan/bash/bashrc"
h = tempfile.mkdtemp()
open(os.path.join(h, ".bashrc"), "w").write("alias ll='ls -l'\n")
r1 = setup_user(h); r2 = setup_user(h)
b1 = open(os.path.join(h, ".bashrc")).read()
ok("setup-user adds Simurvan's bashrc to ~/.bashrc once, after what was there",
   r1.returncode == 0 and r2.returncode == 0 and b1.count(line) == 1 and b1.startswith("alias ll="), r1.stderr + b1)
h2 = tempfile.mkdtemp()
target = os.path.join(h2, "dots-bashrc"); open(target, "w").write("# mine\n")
os.symlink(target, os.path.join(h2, ".bashrc"))
setup_user(h2)
ok("a ~/.bashrc that is a link is left alone", open(target).read() == "# mine\n")
# foot.ini: one exactly as earlier versions wrote it becomes the one that
# includes Simurvan's look; one the person changed is kept.
# A copy of it (6a5fec8), so a shallow checkout tests the same file.
old_ini = rd("tests/fixtures/foot/foot-before.ini")
ok("the copy is the file setup-user knows", hashlib.sha256(old_ini.encode()).hexdigest() in rd("system/usr/share/simurvan/bin/setup-user"))
h3 = tempfile.mkdtemp(); os.makedirs(os.path.join(h3, ".config/foot"))
open(os.path.join(h3, ".config/foot/foot.ini"), "w").write(old_ini)
setup_user(h3)
ok("an untouched foot.ini from before is replaced by the one that includes Simurvan's look",
   old_ini != "" and "include=/usr/share/simurvan/foot/foot.ini" in open(os.path.join(h3, ".config/foot/foot.ini")).read())
h4 = tempfile.mkdtemp(); os.makedirs(os.path.join(h4, ".config/foot"))
open(os.path.join(h4, ".config/foot/foot.ini"), "w").write(old_ini + "font=Mine:size=14\n")
setup_user(h4)
ok("a foot.ini the person changed is kept", "font=Mine:size=14" in open(os.path.join(h4, ".config/foot/foot.ini")).read())
for d in (h, h2, h3, h4):
    shutil.rmtree(d, ignore_errors=True)

# foot: Simurvan's look comes from a system file the user's foot.ini includes.
sys_ini = rd("system/usr/share/simurvan/foot/foot.ini")
skel = rd("system/usr/share/simurvan/skel/foot/foot.ini")
ok("the user's foot.ini includes Simurvan's and then the theme",
   skel.index("include=/usr/share/simurvan/foot/foot.ini") < skel.index("include=~/.config/foot/simurvan-theme.ini"))
ok("the cursor does not blink and nothing animates", "blink=no" in sys_ini and "blink=yes" not in sys_ini)
ok("no bell, the pointer hides while typing", "hide-when-typing=yes" in sys_ini and re.search(r"\[bell\][^\[]*urgent=no", sys_ini))
ok("the done notification shows only when the window is not in front", re.search(r"\[desktop-notifications\][^\[]*inhibit-when-focused=yes", sys_ini) is not None)
ok("long scrollback", re.search(r"lines=\d{5,}", sys_ini) is not None)
foot = shutil.which("foot")
if foot:
    r = subprocess.run([foot, "--check-config", "--config", os.path.join(root, "system/usr/share/simurvan/foot/foot.ini")],
                       capture_output=True, text=True)
    ok("foot reads Simurvan's file without a complaint", r.returncode == 0 and "warn" not in r.stderr.lower(), r.stderr)
else:
    print("skip: foot is not installed (its own check of the file)")

print(f"terminal: {passed} passed, {failed} failed")
shutil.rmtree(home, ignore_errors=True)
sys.exit(1 if failed else 0)
PY
