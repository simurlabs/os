#!/usr/bin/env python3
"""The login bench's summary (bench-x86_64.sh run): one Markdown report from
WORK/bench.tsv (side, boot, first, metric, value; value in ms or "-") and
WORK/cpu.tsv (tests/ci/host-cpu.sh: the runner's CPU class).

For every metric and side, over the boots that were not a side's first
(first=0: a normal boot, warm caches): n, median, min, max and the sample
standard deviation. Each side after the first named is compared with the
first (the baseline): the difference of the medians and a 95 % interval
for it (a bootstrap of both sides' boots, 4000 resamples, seeded, so the
same TSV always gives the same report). A difference is "beyond noise" only
when that interval leaves out 0; otherwise "within noise". The first boots
(first=1, one per side) are listed apart, never mixed in.

  bench_stats.py BENCH_TSV [CPU_TSV]

Exit 0, or 2 when a file cannot be read or holds no row.
"""
import random
import statistics
import sys

ORDER = [
    ("screen_greeter", "power-on -> login screen on the screen (QEMU's screens)"),
    ("k_greeter", "kernel -> the login screen's record (bin/greeter)"),
    ("k_initrd", "kernel -> the initramfs' systemd (the boot image unpacked; ADR 0408)"),
    ("k_root", "kernel -> the installed system's systemd (the initramfs done)"),
    ("initramfs_kb", "the boot image's size (KB)"),
    ("k_users", "kernel -> systemd-user-sessions active"),
    ("users_to_quit", "systemd-user-sessions -> plymouth-quit started"),
    ("k_quit", "kernel -> plymouth-quit done"),
    ("k_greetd", "kernel -> greetd active"),
    ("e_session", "Return -> the person's PAM session"),
    ("e_manager", "Return -> the user manager up"),
    ("e_hyprland", "Return -> the desktop's Hyprland started"),
    ("e_compositor", "Return -> the cover's window (compositor step)"),
    ("e_first", "Return -> the desktop's first frame (first=)"),
    ("e_shell", "Return -> the shell's QML loaded"),
    ("e_island", "Return -> the island on every screen"),
    ("e_rail", "Return -> the rail on every screen"),
    ("e_wallpaper", "Return -> the wallpaper on every screen"),
    ("e_desktop", "Return -> the desktop complete (enter-to-desktop)"),
    ("screen_desktop", "Return typed -> the desktop seen (QEMU's screens)"),
    ("e_shell_watch", "Return -> shell-watch: the shell on the screen"),
    ("idle_shell_mb", "memory at idle: the shell's resident memory (MB, ADR 0396)"),
    ("idle_hypr_mb", "memory at idle: Hyprland's resident memory (MB)"),
    ("idle_used_mb", "memory at idle: the machine's used memory (MB)"),
    ("p_kill", "pressure: the app started -> the app gone (ADR 0394)"),
    ("p_idle_p50", "pressure: desktop round trip before, median"),
    ("p_idle_max", "pressure: desktop round trip before, worst"),
    ("p_lat_p50", "pressure: desktop round trip under pressure, median"),
    ("p_lat_p95", "pressure: desktop round trip under pressure, 95th percentile"),
    ("p_lat_max", "pressure: desktop round trip under pressure, worst"),
    ("p_stalls", "pressure: round trips that failed or took 10 s (count)"),
    ("p_samples", "pressure: round trips measured under pressure (count)"),
    ("p_peak_mb", "pressure: the most memory the app was seen holding (MB, lower bound)"),
    ("idle_desk_mb", "memory at idle: the desktop's cgroup, page cache included (MB, ADR 0406)"),
    ("p_probe_stall_ms", "pressure: time the prober (a system service) waited on memory (ADR 0406)"),
    ("p_desk_stall_ms", "pressure: time the desktop's cgroup waited on memory (ADR 0406)"),
]

# Outcomes, never a median: how many boots of each side ended each way.
OUTCOMES = {
    "p_killer": ("pressure: who stopped the app", {1: "systemd-oomd", 2: "the kernel", 0: "nobody"}),
    "p_desktop": ("pressure: the desktop after", {1: "the same Hyprland and shell", 0: "lost"}),
}


def read(path):
    rows = []
    with open(path, encoding="utf-8") as f:
        for i, line in enumerate(f):
            fields = line.rstrip("\n").split("\t")
            if i == 0 and fields[0] == "side":
                continue
            if len(fields) != 5:
                continue
            side, boot, first, metric, value = fields
            try:
                rows.append((side, int(boot), first == "1", metric, float(value)))
            except ValueError:
                continue  # "-": not measured on this boot
    return rows


def bootstrap_ci(a, b, rng, n=4000):
    """95 % interval of median(b) - median(a), resampling both."""
    diffs = []
    for _ in range(n):
        ra = [rng.choice(a) for _ in a]
        rb = [rng.choice(b) for _ in b]
        diffs.append(statistics.median(rb) - statistics.median(ra))
    diffs.sort()
    return diffs[int(0.025 * n)], diffs[int(0.975 * n) - 1]


def fmt(v):
    return f"{v:.0f}"


def report(rows, cpu):
    sides = []
    for s, *_ in rows:
        if s not in sides:
            sides.append(s)
    metrics = [m for m, _ in ORDER] + sorted({r[3] for r in rows} - {m for m, _ in ORDER} - set(OUTCOMES))
    label = dict(ORDER)
    out = ["# Login bench", ""]
    out.append(f"Runner CPU: {cpu or 'unknown'}. Sides: {', '.join(sides)} (baseline: {sides[0]}). Times in ms.")
    out.append("Normal boots only (each side's first boot is listed apart).")
    out.append("")
    out.append("| metric | side | n | median | min | max | stddev | vs baseline (median diff, 95 % CI) |")
    out.append("|---|---|---|---|---|---|---|---|")
    rng = random.Random(20261209)
    for m in metrics:
        base = [v for s, _, f, mm, v in rows if s == sides[0] and mm == m and not f]
        for s in sides:
            vals = [v for ss, _, f, mm, v in rows if ss == s and mm == m and not f]
            if not vals:
                continue
            sd = statistics.stdev(vals) if len(vals) > 1 else 0.0
            cmp = "baseline" if s == sides[0] else "-"
            if s != sides[0] and len(base) >= 2 and len(vals) >= 2:
                d = statistics.median(vals) - statistics.median(base)
                lo, hi = bootstrap_ci(base, vals, rng)
                verdict = "beyond noise" if lo > 0 or hi < 0 else "within noise"
                cmp = f"{d:+.0f} [{lo:+.0f}, {hi:+.0f}] {verdict}"
            out.append(
                f"| {m} ({label.get(m, m)}) | {s} | {len(vals)} | {fmt(statistics.median(vals))} | {fmt(min(vals))} | "
                f"{fmt(max(vals))} | {sd:.0f} | {cmp} |"
            )
    for m, (title, names) in OUTCOMES.items():
        seen = [(s, v) for s, _, f, mm, v in rows if mm == m and not f]
        if not seen:
            continue
        out += ["", f"{title} (normal boots, count of each):", ""]
        out.append("| outcome | " + " | ".join(sides) + " |")
        out.append("|---|" + "---|" * len(sides))
        for code, name in names.items():
            counts = [sum(1 for s, v in seen if s == side and v == code) for side in sides]
            totals = [sum(1 for s, _ in seen if s == side) for side in sides]
            out.append(f"| {name} | " + " | ".join(f"{c} of {t}" for c, t in zip(counts, totals)) + " |")
    firsts = [r for r in rows if r[2]]
    if firsts:
        out += ["", "First boots (the installer's first-boot work, cold caches; n = 1 per side):", ""]
        out.append("| metric | " + " | ".join(sides) + " |")
        out.append("|---|" + "---|" * len(sides))
        for m in metrics:
            vals = {s: v for s, _, f, mm, v in firsts if mm == m}
            if vals:
                out.append(f"| {m} | " + " | ".join(fmt(vals[s]) if s in vals else "-" for s in sides) + " |")
        # The outcomes of each first boot, by name (never a code).
        for m, (title, names) in OUTCOMES.items():
            vals = {s: v for s, _, f, mm, v in firsts if mm == m}
            if vals:
                out.append(
                    f"| {m} ({title}) | "
                    + " | ".join(names.get(int(vals[s]), "-") if s in vals else "-" for s in sides)
                    + " |"
                )
    return "\n".join(out) + "\n"


def main():
    if len(sys.argv) not in (2, 3):
        print(__doc__, file=sys.stderr)
        return 2
    try:
        rows = read(sys.argv[1])
        cpu = ""
        if len(sys.argv) == 3:
            with open(sys.argv[2], encoding="utf-8") as f:
                line = f.readline().rstrip("\n").split("\t")
                cpu = " ".join(line[1:]) if line and line[0] == "cpu" else ""
    except OSError as e:
        print(f"bench_stats: {e}", file=sys.stderr)
        return 2
    if not rows:
        print("bench_stats: no measured row", file=sys.stderr)
        return 2
    sys.stdout.write(report(rows, cpu))
    return 0


if __name__ == "__main__":
    sys.exit(main())
