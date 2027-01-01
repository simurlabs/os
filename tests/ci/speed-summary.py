#!/usr/bin/env python3
"""The speed of a pull request's checks, as Markdown for the Actions job
summary (ADR 0037). Reads what GitHub's API says about this run's jobs and
about every workflow run on the same commit, plus what the ISO E2E jobs
measured themselves; prints the tables. Writes nothing anywhere else: no
comment, no file. Exits 3, after the tables, when a measure is over its
budget (below); any other failure is the summary's own.

  speed-summary.py --jobs JOBS.json --runs RUNS.json [--run-id ID]
                   [--timings TIMINGS.tsv] [--iso-bytes N]
                   [--compression NAME] [--installed-seconds N]
                   [--login-shell-ms N] [--shell-idle-mb N]
                   [--kernel-to-graphical-ms N]
                   [--steps STEPS.tsv] [--now ISO8601]

JOBS.json   GET /repos/O/R/actions/runs/ID/jobs (this run)
RUNS.json   GET /repos/O/R/actions/runs?head_sha=SHA (every workflow run)
TIMINGS.tsv tests/e2e/iso-x86_64.sh's VM seconds: NAME, SECONDS, ended|timeout;
            with it, the install and login measures are checked against
            their budgets. Its row "cpu, CLASS, CORES, MODEL"
            (tests/ci/host-cpu.sh) names the runner's CPU: the VMs run on
            it, so every seconds line says the CPU class it was measured on
STEPS.tsv   tests/e2e/install_timeline.py's seconds of each install step:
            NUMBER, NAME, SECONDS (ADR 0039)
N (login)   milliseconds from the login to the shell's layers on boot 1
            (tests/e2e/iso-guest.sh, E2E-TIME login-to-shell-layers)
N (idle)    the shell's resident memory in MB on boot 1, the desktop
            complete and 10 s drawn (iso-guest.sh, E2E-TIME
            shell-idle-rss-mb; ADR 0409)
N (boot)    milliseconds from the kernel's start to graphical.target on
            boot 1, systemd's own stamp (iso-guest.sh, E2E-TIME
            kernel-to-graphical-ms; ADR 0411): said, no budget yet
"""

import argparse
import datetime as dt
import json
import sys

# Budgets, checked like LIVE_INITRAMFS_BUDGET in iso/build.sh (ADR 0037,
# amendment of 2026-12-04): set from what CI measured, with headroom for
# the runners' spread, and lowered when the measure is lowered for good.
# Raising one needs the measure that made it necessary, in that ADR.
#
# The installer's own count of a whole install on the install job's VM
# ("installed through the interface in N s", from R to the disk released),
# per runner CPU class: the VMs run on the host's CPU, and the same tree
# takes up to half again as long on the slowest class as on the fastest
# (ADR 0051, which gives the runs each is set from).
# A class not listed, or a run with no CPU row, is held to the target.
INSTALL_BUDGET_S = 90
INSTALL_BUDGETS_S = {
    "amd epyc 7763": 90,
    "amd epyc 9v74": 80,
    "amd epyc 9v45": 75,
    # 75 until ADR 0051's amendment of 2026-12-18: the medium's essential
    # apps, Neovim's and Yaru's packages (ADR 0233, 0235, 0236) took a
    # release install on this class to 77 s (run 50346973775).
    "intel xeon platinum 8573c": 85,
    "intel xeon platinum 8370c": 70,
    "intel xeon 6975p-c": 70,
}
# Boot 1, from logind's session of the user to the island and the rail in
# hyprctl layers (tests/e2e/iso-guest.sh): 25 to 29 s in every run until
# the shell stopped waiting on power-profiles-daemon at its start, of which
# 25.4 s was that wait (run 47198054034; ADR 0036, amendment of 2026-12-04).
# The 2.5 s left (Hyprland up, the shell's load, its layers) is the measure
# this budget holds, with room for the runners' spread; one D-Bus timeout
# (25 s) or a restart by the shell's watchdog (30 s) is far over it.
LOGIN_SHELL_BUDGET_MS = 6000
# The shell's resident memory (VmRSS) on boot 1, the desktop complete and
# drawn 10 s (ADR 0409). Set from the login bench's reading of the same
# shell at idle on the same VM class: 440 to 483 MB over 17 boots of main's
# ISO (run 53074493795, idle_shell_mb), software rendering. About a fifth
# above the highest, so a leak or a new resident part of 100 MB or more is
# over it and the runners' spread is not.
SHELL_IDLE_BUDGET_MB = 600


def install_budget(cpu_class):
    """The install's budget in seconds for a runner CPU class, and what it
    was taken for: the class's own, or the target for a class not listed
    (or not logged)."""
    key = (cpu_class or "").strip().lower()
    if key in INSTALL_BUDGETS_S:
        return INSTALL_BUDGETS_S[key], cpu_class.strip()
    return INSTALL_BUDGET_S, "any CPU class" if not key else f"{cpu_class.strip()}, a class with no budget of its own"


def slowest_step(steps):
    """The step that took longest, as 'N Name S s', from steps_rows()."""
    if not steps:
        return "not measured"
    n, name, secs = max(steps, key=lambda r: float(r[2]))
    return f"{n} {name} {float(secs):.1f} s"


def budgets_part(installed, login_ms, cpu_class=None, steps=None, idle_mb=""):
    """The budget lines, and the names of the measures over budget. A
    measure that is missing is said, never counted as within or over: its
    job has failed already. The install is held to its CPU class's budget,
    and a run over it names its slowest step."""
    rows, over = [], []
    ib, ifor = install_budget(cpu_class)
    for name, value, budget, unit, why in (
        ("Install (the installer's own count)", installed, ib, "s", f" for {ifor}"),
        ("Login to the shell's layers", login_ms, LOGIN_SHELL_BUDGET_MS, "ms", ""),
        ("The shell's memory at idle (resident)", idle_mb, SHELL_IDLE_BUDGET_MB, "MB", ""),
    ):
        shown = f"{budget} {unit}" + (f" ({ifor})" if why else "")
        if not str(value).isdigit():
            rows.append([name, "not measured", shown, "not checked"])
            continue
        ok = int(value) <= budget
        rows.append([name, f"{int(value)} {unit}", shown, "within" if ok else "**over**"])
        if not ok:
            line = f"{name}: {int(value)} {unit}, over its budget of {budget} {unit}{why}"
            if why:
                line += f"; slowest step: {slowest_step(steps)}"
            over.append(line)
    out = ["### Budgets", ""] + table(["Measure", "This run", "Budget", "Result"], rows)
    return out, over


def when(s):
    if not s:
        return None
    return dt.datetime.fromisoformat(s.replace("Z", "+00:00"))


def mmss(seconds):
    seconds = int(round(seconds))
    return f"{seconds // 60}:{seconds % 60:02d}"


def table(head, rows):
    out = ["| " + " | ".join(head) + " |", "|" + "---|" * len(head)]
    out += ["| " + " | ".join(str(c) for c in r) + " |" for r in rows]
    return out


def jobs_part(jobs, now):
    started = [when(j.get("started_at")) for j in jobs if j.get("started_at")]
    if not started:
        return ["No job has started yet."], None
    t0 = min(started)
    rows, ends = [], []
    for j in sorted(jobs, key=lambda j: (j.get("started_at") or "", j.get("name", ""))):
        s, c = when(j.get("started_at")), when(j.get("completed_at"))
        if s is None:
            rows.append([j["name"], "", "", j.get("conclusion") or j.get("status", "")])
            continue
        if j.get("status") == "completed" and c is not None:
            wall, result = (c - s).total_seconds(), j.get("conclusion") or ""
            ends.append(c)
        else:
            wall, result = (now - s).total_seconds(), "running"
        rows.append([j["name"], mmss(wall), "+" + mmss((s - t0).total_seconds()), result])
    out = ["### Jobs of this run", ""] + table(["Job", "Wall (m:ss)", "Started at", "Result"], rows)
    end = max(ends) if ends else now
    out += ["", f"This run so far: **{mmss((end - t0).total_seconds())}** from its first job's start."]
    return out, t0


def runs_part(runs, run_id, now):
    rows, starts, ends, running = [], [], [], False
    for r in sorted(runs, key=lambda r: r.get("name", "")):
        s = when(r.get("run_started_at") or r.get("created_at"))
        if s is None:
            continue
        starts.append(s)
        done = r.get("status") == "completed"
        e = when(r.get("updated_at")) if done else now
        if str(r.get("id")) == str(run_id):
            done, e = False, now
        running |= not done
        ends.append(e)
        rows.append([r.get("name", ""), mmss((e - s).total_seconds()),
                     (r.get("conclusion") or "") if done else "running (this summary)" if str(r.get("id")) == str(run_id) else "running"])
    if not rows:
        return []
    whole = (max(ends) - min(starts)).total_seconds()
    out = ["### Every workflow on this commit", ""] + table(["Workflow", "Wall (m:ss)", "Result"], rows)
    out += ["", f"Whole pull request: **{mmss(whole)}**" + (" so far (still running)" if running else "") + "."]
    return out


def cpu_of(parts):
    """The runner's CPU from a timings.tsv row (tests/ci/host-cpu.sh):
    (class, cores, model), or None for any other row."""
    if len(parts) < 2 or parts[0] != "cpu" or parts[1].isdigit() or not parts[1].strip():
        return None
    cores = parts[2] if len(parts) > 2 and parts[2].isdigit() else ""
    model = parts[3].strip() if len(parts) > 3 else ""
    return parts[1].strip(), cores, model


def cpu_line(cpu):
    """The CPU class the seconds were measured on, one line."""
    if cpu is None:
        return "Runner CPU class: not logged (no cpu row in timings.tsv)."
    cls, cores, model = cpu
    extra = [f"{cores} cores"] if cores else []
    if model and model != cls:
        extra.append(model)
    return f"Runner CPU class: **{cls}**" + (f" ({', '.join(extra)})" if extra else "") + "."


def timings_part(path, installed, login_ms="", idle_mb="", graphical_ms=""):
    rows, chains, cpu = [], {"canary": 0, "kernel": 0}, None
    with open(path) as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if cpu is None:
                cpu = cpu_of(parts)
                if cpu is not None:
                    continue
            if len(parts) != 3 or not parts[1].isdigit():
                continue
            name, secs, end = parts[0], int(parts[1]), parts[2]
            rows.append([name, secs, end])
            if name.startswith("kernel-boot"):
                chains["kernel"] += secs
            elif name.startswith("boot"):
                chains["canary"] += secs
    if not rows:
        return [cpu_line(cpu)] if cpu else []
    on = f", on {cpu[0]}" if cpu else ""
    out = ["### Install and boots (VM seconds, tests/e2e/iso-x86_64.sh)", "", cpu_line(cpu), ""]
    out += table(["VM", "Seconds", "Ended"], rows)
    out += ["", f"Canary chain {chains['canary']} s, kernel chain {chains['kernel']} s, side by side{on}."]
    if installed:
        out.append(f"The installer itself: {installed} s (its own count, after the cut-off install).")
    if str(login_ms).isdigit():
        out.append(f"Login to the shell's layers on boot 1: {int(login_ms)} ms "
                   "(logind's session of the user to the island and the rail in hyprctl layers).")
    if str(idle_mb).isdigit():
        out.append(f"The shell's resident memory at idle on boot 1: {int(idle_mb)} MB "
                   "(VmRSS, the desktop complete and 10 s drawn).")
    if str(graphical_ms).isdigit():
        out.append(f"Boot 1, the kernel to graphical.target: {int(graphical_ms)} ms "
                   "(systemd's own stamp, initrd included; said, no budget yet, ADR 0411).")
    return out


def read_cpu(path):
    """The CPU class of timings.tsv's cpu row, or None."""
    try:
        with open(path) as f:
            for line in f:
                cpu = cpu_of(line.rstrip("\n").split("\t"))
                if cpu is not None:
                    return cpu[0]
    except OSError:
        pass
    return None


def steps_rows(path):
    """steps.tsv's rows: [number, name, seconds as text]."""
    rows = []
    if not path:
        return rows
    try:
        with open(path) as f:
            for line in f:
                parts = line.rstrip("\n").split("\t")
                if len(parts) != 3 or not parts[0].isdigit():
                    continue
                try:
                    rows.append([parts[0], parts[1], f"{float(parts[2]):.1f}"])
                except ValueError:
                    continue
    except OSError:
        return []
    return rows


def steps_part(path):
    """The install's steps, each with its seconds (ADR 0039)."""
    rows = steps_rows(path)
    if not rows:
        return []
    total = sum(float(r[2]) for r in rows)
    out = ["### The install's steps (the installer's events, s)", ""]
    out += table(["Step", "Name", "Seconds"], rows)
    out += ["", f"Steps together: {total:.1f} s."]
    return out


def main(argv=None):
    p = argparse.ArgumentParser()
    p.add_argument("--jobs", required=True)
    p.add_argument("--runs", required=True)
    p.add_argument("--run-id", default="")
    p.add_argument("--timings")
    p.add_argument("--iso-bytes", type=int)
    p.add_argument("--compression", default="")
    p.add_argument("--installed-seconds", default="")
    p.add_argument("--login-shell-ms", default="")
    p.add_argument("--shell-idle-mb", default="")
    p.add_argument("--kernel-to-graphical-ms", default="")
    p.add_argument("--steps")
    p.add_argument("--now")
    a = p.parse_args(argv)
    now = when(a.now) if a.now else dt.datetime.now(dt.timezone.utc)
    jobs = json.load(open(a.jobs)).get("jobs", [])
    runs = json.load(open(a.runs)).get("workflow_runs", [])

    out = ["## Speed of the checks", ""]
    part, _ = jobs_part(jobs, now)
    out += part + [""]
    if a.iso_bytes:
        out += [f"ISO under test: **{a.iso_bytes / 2**20:.0f} MiB** ({a.iso_bytes} bytes), "
                f"{a.compression or 'unknown'} compression (ADR 0037).", ""]
    over = []
    if a.timings:
        try:
            part = timings_part(a.timings, a.installed_seconds, a.login_shell_ms, a.shell_idle_mb,
                                a.kernel_to_graphical_ms)
        except OSError:
            part = ["The install job left no timings."]
        else:
            budgets, over = budgets_part(a.installed_seconds, a.login_shell_ms,
                                         read_cpu(a.timings), steps_rows(a.steps),
                                         a.shell_idle_mb)
            part += [""] + budgets
        out += part + [""]
    if a.steps:
        part = steps_part(a.steps)
        if part:
            out += part + [""]
    out += runs_part(runs, a.run_id, now)
    print("\n".join(out).rstrip() + "\n")
    for line in over:
        print(f"over budget: {line} (tests/ci/speed-summary.py)", file=sys.stderr)
    return 3 if over else 0


if __name__ == "__main__":
    sys.exit(main())
