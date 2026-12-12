//! State facts an update skipped (ADR 0131): a fact whose failure cannot
//! stop the next boot is left as it was, the update goes on, and the fact
//! is written down here, so it is tried again and never forgotten, as
//! dpkg keeps a package half-configured until `dpkg --configure -a`.
//!
//! Each fact is tried again by every later update (the update converges
//! every fact that differs), and at boot by
//! `simurvan-state-retry.service` (`simurvan update --retry-pending`),
//! which waits longer after each failure ([`due`]). `simurvan state` and
//! `simurvan doctor` name each fact with its last error; once a fact has
//! failed [`ESCALATE_AFTER`] times, doctor fails instead of warning. A
//! fact that holds again leaves the record ([`crate::state::converge`]).
//!
//! The record is in the update's own directory, which snapper's filter
//! keeps out of every comparison ([`crate::journal::FILTER`]), so an undo
//! of an update does not take away what that update learned.

use crate::{Error, Exec, Machine, io_err};
use std::fmt::Write as _;

/// The record: one line per skipped fact.
pub const RECORD: &str = "/var/lib/simurvan/update/pending-facts";
/// After this many failures, doctor fails rather than warns: the fact will
/// not come by itself, and someone has to look.
pub const ESCALATE_AFTER: u32 = 3;
/// The first wait at boot after a failure; it doubles with each failure.
const FIRST_WAIT: u64 = 15 * 60;
/// The longest wait at boot between two tries: a day.
const LONGEST_WAIT: u64 = 24 * 60 * 60;
/// The first line of [`RECORD`].
const HEADER: &str = "simurvan pending facts 1";

/// One fact skipped by an update.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pending {
    /// The fact's name, as `simurvan state` gives it (`fallback`).
    pub fact: String,
    /// How many times it failed in a row.
    pub attempts: u32,
    /// When it first failed, seconds since the epoch.
    pub first: u64,
    /// When it last failed.
    pub last: u64,
    /// Why it failed the last time, in words.
    pub why: String,
}

impl Pending {
    /// Whether it failed often enough that doctor fails for it.
    #[must_use]
    pub const fn escalated(&self) -> bool {
        self.attempts >= ESCALATE_AFTER
    }

    /// The fact in words for `simurvan state` and doctor.
    #[must_use]
    pub fn text(&self) -> String {
        format!(
            "{} could not be brought {} time(s), will be tried again; last: {}",
            self.fact, self.attempts, self.why
        )
    }
}

/// The skipped facts, oldest first; none when there is no record or it
/// cannot be read (a record nobody can read helps nobody, and the facts
/// themselves still say they differ).
#[must_use]
pub fn read<E: Exec>(m: &Machine<E>) -> Vec<Pending> {
    let Ok(text) = std::fs::read_to_string(m.path(RECORD)) else {
        return Vec::new();
    };
    let mut lines = text.lines();
    if lines.next() != Some(HEADER) {
        return Vec::new();
    }
    lines
        .filter_map(|l| {
            let mut f = l.splitn(5, '\t');
            Some(Pending {
                fact: f.next()?.to_owned(),
                attempts: f.next()?.parse().ok()?,
                first: f.next()?.parse().ok()?,
                last: f.next()?.parse().ok()?,
                why: f.next()?.to_owned(),
            })
        })
        .collect()
}

fn write<E: Exec>(m: &Machine<E>, all: &[Pending]) -> Result<(), Error> {
    let path = m.path(RECORD);
    if all.is_empty() {
        return match std::fs::remove_file(&path) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(io_err(&path)(e)),
            _ => Ok(()),
        };
    }
    if let Some(d) = path.parent() {
        std::fs::create_dir_all(d).map_err(io_err(d))?;
    }
    let mut text = format!("{HEADER}\n");
    for p in all {
        // One line each: a tab or line break in the reason would split it.
        let why: String = p
            .why
            .chars()
            .map(|c| if c == '\t' || c == '\n' { ' ' } else { c })
            .collect();
        let _ = writeln!(
            text,
            "{}\t{}\t{}\t{}\t{why}",
            p.fact, p.attempts, p.first, p.last
        );
    }
    crate::write_atomic(&path, text.as_bytes())
}

/// Write down that `fact` failed `now`, for `why`.
///
/// # Errors
///
/// Fails when the record cannot be written.
pub fn failed<E: Exec>(m: &Machine<E>, fact: &str, why: &str, now: u64) -> Result<(), Error> {
    let mut all = read(m);
    match all.iter_mut().find(|p| p.fact == fact) {
        Some(p) => {
            p.attempts = p.attempts.saturating_add(1);
            p.last = now;
            why.clone_into(&mut p.why);
        }
        None => all.push(Pending {
            fact: fact.to_owned(),
            attempts: 1,
            first: now,
            last: now,
            why: why.to_owned(),
        }),
    }
    write(m, &all)
}

/// Take out every fact of the record that is not in `open`, the facts
/// that still differ: they hold again, or are the admin's now.
///
/// # Errors
///
/// Fails when the record cannot be written.
pub fn keep_only<E: Exec>(m: &Machine<E>, open: &[&str]) -> Result<(), Error> {
    let all = read(m);
    let left: Vec<Pending> = all
        .iter()
        .filter(|p| open.contains(&p.fact.as_str()))
        .cloned()
        .collect();
    if left.len() == all.len() {
        return Ok(());
    }
    write(m, &left)
}

/// How long the boot-time retry waits after the last failure of `p`:
/// [`FIRST_WAIT`], doubled with each failure, at most [`LONGEST_WAIT`]. A
/// fact that fails at every boot does not take a snapshot pair and an
/// initramfs build from every boot.
#[must_use]
pub fn wait(p: &Pending) -> u64 {
    let doublings = p.attempts.saturating_sub(1).min(16);
    FIRST_WAIT.saturating_mul(1 << doublings).min(LONGEST_WAIT)
}

/// Whether a skipped fact is due to be tried again at `now`.
#[must_use]
pub fn due<E: Exec>(m: &Machine<E>, now: u64) -> bool {
    read(m)
        .iter()
        .any(|p| now >= p.last.saturating_add(wait(p)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fake::Script;

    fn machine(t: &std::path::Path) -> Machine<Script> {
        Machine {
            root: t.to_owned(),
            exec: Script::default(),
            arch: crate::Arch::X86_64,
        }
    }

    #[test]
    fn a_fact_that_keeps_failing_is_counted_waits_longer_and_escalates() {
        let t = tempfile::tempdir().ok();
        let Some(t) = t else { return };
        let m = machine(t.path());
        assert_eq!(read(&m), Vec::new());
        assert!(failed(&m, "fallback", "mkinitcpio\tfailed\nbadly", 1000).is_ok());
        let one = read(&m);
        assert_eq!(one.len(), 1);
        assert_eq!(one[0].why, "mkinitcpio failed badly");
        assert!(!one[0].escalated());
        assert_eq!(wait(&one[0]), 15 * 60);
        assert!(!due(&m, 1000 + 15 * 60 - 1));
        assert!(due(&m, 1000 + 15 * 60));
        for at in [2000, 3000] {
            assert!(failed(&m, "fallback", "again", at).is_ok());
        }
        let three = read(&m);
        assert_eq!(
            (three[0].attempts, three[0].first, three[0].last),
            (3, 1000, 3000)
        );
        assert!(three[0].escalated());
        assert_eq!(wait(&three[0]), 60 * 60);
        assert!(three[0].text().contains("3 time(s)") && three[0].text().contains("again"));
        for at in 0..30 {
            assert!(failed(&m, "fallback", "again", 4000 + at).is_ok());
        }
        assert_eq!(wait(&read(&m)[0]), 24 * 60 * 60, "at most a day");
    }

    #[test]
    fn a_fact_that_holds_again_leaves_the_record() {
        let t = tempfile::tempdir().ok();
        let Some(t) = t else { return };
        let m = machine(t.path());
        assert!(failed(&m, "fallback", "x", 1).is_ok());
        assert!(failed(&m, "fstrim", "y", 2).is_ok());
        assert!(keep_only(&m, &["fstrim", "cmdline"]).is_ok());
        assert_eq!(
            read(&m).iter().map(|p| p.fact.as_str()).collect::<Vec<_>>(),
            ["fstrim"]
        );
        assert!(keep_only(&m, &[]).is_ok());
        assert!(!m.path(RECORD).exists(), "no record when nothing waits");
        assert!(!due(&m, u64::MAX));
    }
}
