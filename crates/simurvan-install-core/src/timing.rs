//! Where an install's time went (ADR 0039, ADR 0051): each step's seconds,
//! the whole install's, and letting go of the disk, on a monotonic clock,
//! as one small file for programs ([`TIMES`]) and lines for the person.
//!
//! The clock starts when the install is handed its confirmed plan and
//! stops when the install returns, its last step done and the installed
//! mark written ([`Clock::installed`]); letting
//! go of the disk (the last sync, the unmount, closing the encrypted root)
//! comes after it and is timed on its own ([`Clock::released`]). What the
//! person waits for after confirming is the two together:
//! [`Clock::waited`], the measure ADR 0051 holds to its budget.
//!
//! The file, its fields separated by tabs:
//!
//! ```text
//! # simurvan install-times 1: kind, number, name, seconds
//! cpus 4
//! step 1 Use Simurvan's snapshot of Arch 0.0
//! ...
//! step 12 Check the new system 0.5
//! total 60.6
//! release 1.2
//! waited 61.8
//! ```
//!
//! A run that stopped has no `total`, `release` or `waited` line: only the
//! steps that finished.

use crate::steps::{Event, STEPS};
use std::path::Path;
use std::time::{Duration, Instant};

/// The file on the live system, rewritten by every install run.
pub const TIMES: &str = "/run/simurvan/install-times.tsv";
/// Its first line: the format.
pub const HEADER: &str = "# simurvan install-times 1: kind, number, name, seconds";

/// The clock of one install run.
#[derive(Debug, Clone)]
pub struct Clock {
    began: Instant,
    step: Option<(usize, Instant)>,
    steps: Vec<(usize, Duration)>,
    total: Option<Duration>,
    release: Option<Duration>,
}

impl Clock {
    /// A clock started now.
    #[must_use]
    pub fn new() -> Self {
        Self::at(Instant::now())
    }

    /// A clock started at `began`.
    #[must_use]
    pub fn at(began: Instant) -> Self {
        Self {
            began,
            step: None,
            steps: Vec::new(),
            total: None,
            release: None,
        }
    }

    /// An event of the install, as it happens.
    pub fn event(&mut self, e: &Event) -> Option<Duration> {
        self.event_at(e, Instant::now())
    }

    /// An event of the install at `now`. Returns a finished step's seconds.
    pub fn event_at(&mut self, event: &Event, now: Instant) -> Option<Duration> {
        match event {
            Event::Start(index, _) => {
                self.step = Some((*index, now));
                None
            }
            Event::Done(index) => match self.step.take() {
                Some((running, since)) if running == *index => {
                    let took = now.saturating_duration_since(since);
                    self.steps.push((*index, took));
                    Some(took)
                }
                other => {
                    self.step = other;
                    None
                }
            },
            Event::Note(_) | Event::Detail(_) | Event::Progress(..) => None,
        }
    }

    /// The installed mark is written: the install's own time ends here.
    pub fn installed(&mut self) {
        self.installed_at(Instant::now());
    }

    pub fn installed_at(&mut self, now: Instant) {
        self.total = Some(now.saturating_duration_since(self.began));
    }

    /// How long letting go of the disk took.
    pub fn released(&mut self, took: Duration) {
        self.release = Some(took);
    }

    /// The finished steps, by index, with their time.
    #[must_use]
    pub fn steps(&self) -> &[(usize, Duration)] {
        &self.steps
    }

    /// From the confirmed plan to the installed mark.
    #[must_use]
    pub fn total(&self) -> Option<Duration> {
        self.total
    }

    /// What the person waited after confirming: the install and letting go
    /// of the disk. `None` until both are known.
    #[must_use]
    pub fn waited(&self) -> Option<Duration> {
        Some(self.total? + self.release?)
    }

    /// The file's text; `cpus` is how many processors the machine had.
    #[must_use]
    pub fn render(&self, cpus: usize) -> String {
        use std::fmt::Write as _;
        let mut out = format!("{HEADER}\ncpus\t{cpus}\n");
        for (i, d) in &self.steps {
            let name = STEPS.get(*i).copied().unwrap_or("?");
            let _ = writeln!(out, "step\t{}\t{name}\t{}", i + 1, tenths(*d));
        }
        for (kind, value) in [
            ("total", self.total),
            ("release", self.release),
            ("waited", self.waited()),
        ] {
            if let Some(v) = value {
                let _ = writeln!(out, "{kind}\t{}", tenths(v));
            }
        }
        out
    }

    /// Written to `path` (its directory made); a file that cannot be
    /// written never stops an install, so the error is only returned.
    ///
    /// # Errors
    ///
    /// The directory or the file cannot be written.
    pub fn write(&self, path: &Path, cpus: usize) -> std::io::Result<()> {
        if let Some(d) = path.parent() {
            std::fs::create_dir_all(d)?;
        }
        std::fs::write(path, self.render(cpus))
    }
}

impl Default for Clock {
    fn default() -> Self {
        Self::new()
    }
}

/// Seconds with one decimal, never rounded down to a smaller tenth than
/// the clock saw: 0.04 s is `0.1`, so a budget is never met by rounding.
#[must_use]
pub fn tenths(d: Duration) -> String {
    let ms = d.as_millis();
    let t = ms.div_ceil(100);
    format!("{}.{}", t / 10, t % 10)
}

/// The processors this machine has online, from `root`'s
/// `/sys/devices/system/cpu/online` (`0-3`, `0,2-5`); 1 when it cannot be
/// read.
#[must_use]
pub fn online_cpus(root: &Path) -> usize {
    std::fs::read_to_string(root.join("sys/devices/system/cpu/online"))
        .ok()
        .and_then(|s| cpu_count(s.trim()))
        .unwrap_or(1)
}

/// How many processors a kernel CPU list names (`0-3,6`).
#[must_use]
pub fn cpu_count(list: &str) -> Option<usize> {
    if list.is_empty() {
        return None;
    }
    let mut n = 0usize;
    for part in list.split(',') {
        let part = part.trim();
        if let Some((a, b)) = part.split_once('-') {
            let (a, b) = (a.parse::<usize>().ok()?, b.parse::<usize>().ok()?);
            if b < a {
                return None;
            }
            n += b - a + 1;
        } else {
            part.parse::<usize>().ok()?;
            n += 1;
        }
    }
    Some(n)
}

/// The memory the kernel says is available now, in KiB, from `root`'s
/// `/proc/meminfo`.
#[must_use]
pub fn mem_available_kib(root: &Path) -> Option<u64> {
    let text = std::fs::read_to_string(root.join("proc/meminfo")).ok()?;
    text.lines()
        .find_map(|l| l.strip_prefix("MemAvailable:"))
        .and_then(|v| v.split_whitespace().next())
        .and_then(|v| v.parse().ok())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ms(n: u64) -> Duration {
        Duration::from_millis(n)
    }

    #[test]
    fn steps_total_release_and_wait_are_timed_and_rendered() {
        let t0 = Instant::now();
        let mut c = Clock::at(t0);
        assert!(c.event_at(&Event::Start(0, STEPS[0]), t0).is_none());
        assert_eq!(c.event_at(&Event::Done(0), t0 + ms(40)), Some(ms(40)));
        c.event_at(&Event::Start(1, STEPS[1]), t0 + ms(40));
        c.event_at(&Event::Note("n".into()), t0 + ms(100));
        c.event_at(&Event::Detail("d".into()), t0 + ms(100));
        assert_eq!(c.event_at(&Event::Done(1), t0 + ms(1540)), Some(ms(1500)));
        assert_eq!(c.waited(), None);
        c.installed_at(t0 + ms(1600));
        assert_eq!(
            c.waited(),
            None,
            "letting go of the disk is part of the wait"
        );
        c.released(ms(1200));
        assert_eq!(c.total(), Some(ms(1600)));
        assert_eq!(c.waited(), Some(ms(2800)));
        assert_eq!(
            c.render(4),
            format!(
                "{HEADER}\ncpus\t4\nstep\t1\t{}\t0.1\nstep\t2\t{}\t1.5\ntotal\t1.6\nrelease\t1.2\nwaited\t2.8\n",
                STEPS[0], STEPS[1]
            )
        );
    }

    #[test]
    fn a_stopped_run_has_only_its_finished_steps() {
        let t0 = Instant::now();
        let mut c = Clock::at(t0);
        c.event_at(&Event::Start(0, STEPS[0]), t0);
        c.event_at(&Event::Done(0), t0 + ms(100));
        c.event_at(&Event::Start(1, STEPS[1]), t0 + ms(100));
        let text = c.render(2);
        assert_eq!(text.lines().filter(|l| l.starts_with("step\t")).count(), 1);
        assert!(!text.contains("total") && !text.contains("waited"));
    }

    #[test]
    fn a_done_that_is_not_the_running_step_is_not_counted() {
        let t0 = Instant::now();
        let mut c = Clock::at(t0);
        assert!(c.event_at(&Event::Done(0), t0).is_none());
        c.event_at(&Event::Start(3, STEPS[3]), t0);
        assert!(c.event_at(&Event::Done(2), t0 + ms(5)).is_none());
        assert_eq!(c.event_at(&Event::Done(3), t0 + ms(10)), Some(ms(10)));
        assert_eq!(c.steps(), &[(3, ms(10))]);
    }

    #[test]
    fn tenths_never_round_down() {
        assert_eq!(tenths(ms(0)), "0.0");
        assert_eq!(tenths(ms(1)), "0.1");
        assert_eq!(tenths(ms(100)), "0.1");
        assert_eq!(tenths(ms(101)), "0.2");
        assert_eq!(tenths(ms(89_999)), "90.0");
        assert_eq!(tenths(ms(90_001)), "90.1");
    }

    #[test]
    fn cpu_lists_and_meminfo_are_read() {
        assert_eq!(cpu_count("0"), Some(1));
        assert_eq!(cpu_count("0-3"), Some(4));
        assert_eq!(cpu_count("0,2-5,7"), Some(6));
        assert_eq!(cpu_count(""), None);
        assert_eq!(cpu_count("3-1"), None);
        assert_eq!(cpu_count("x"), None);
        let Ok(t) = tempfile::tempdir() else { return };
        assert_eq!(online_cpus(t.path()), 1, "unreadable: one");
        assert_eq!(mem_available_kib(t.path()), None);
        assert!(std::fs::create_dir_all(t.path().join("sys/devices/system/cpu")).is_ok());
        assert!(std::fs::write(t.path().join("sys/devices/system/cpu/online"), "0-7\n").is_ok());
        assert!(std::fs::create_dir_all(t.path().join("proc")).is_ok());
        assert!(
            std::fs::write(
                t.path().join("proc/meminfo"),
                "MemTotal:        8000000 kB\nMemFree:  1 kB\nMemAvailable:    6000000 kB\n",
            )
            .is_ok()
        );
        assert_eq!(online_cpus(t.path()), 8);
        assert_eq!(mem_available_kib(t.path()), Some(6_000_000));
    }

    #[test]
    fn the_file_is_written_with_its_directory() {
        let Ok(t) = tempfile::tempdir() else { return };
        let p = t.path().join("run/simurvan/install-times.tsv");
        let mut c = Clock::new();
        c.installed();
        c.released(ms(10));
        assert!(c.write(&p, 2).is_ok());
        let text = std::fs::read_to_string(&p).unwrap_or_default();
        assert!(
            text.starts_with(HEADER) && text.contains("\ncpus\t2\n") && text.contains("\nwaited\t")
        );
    }
}
