//! The install as a typed sequence of events (ADR 0027 decision 2).
//!
//! The install is a fixed line of [`STEPS`]: `start 0, done 0, start 1, …,
//! done 11`, then `installed`; or a `failed` anywhere, after which nothing
//! else may be recorded. [`Journal`] refuses any other order, so a bug in
//! the step runner shows up as a failed test instead of a progress bar that
//! lies.
//!
//! Every event is one line of JSON, written to
//! [`JOURNAL`] on the live system (copied into the new system as
//! [`TARGET_JOURNAL`]) and, when the VM has one, to the virtio-serial port
//! [`PORT`], where the end-to-end test reads it. A test decides on these
//! events, never on what a screen shows.
//!
//! ```json
//! {"v":1,"seq":3,"ms":5120,"event":"start","step":1,"name":"Prepare the disk"}
//! ```

use crate::steps::{Event, STEPS};
use serde::Serialize;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::Instant;

/// The journal on the live system.
pub const JOURNAL: &str = "/run/simurvan/install.jsonl";
/// The journal kept in the installed system.
pub const TARGET_JOURNAL: &str = "var/log/simurvan/install.jsonl";
/// The virtio-serial port a test VM offers (`-device
/// virtserialport,name=org.simurvan.install.0`).
pub const PORT: &str = "/dev/virtio-ports/org.simurvan.install.0";
/// The format's version, in every line.
pub const VERSION: u32 = 1;

/// Where the install stands.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum State {
    /// Nothing started yet.
    Ready,
    /// Step `n` started and has not finished.
    Running(usize),
    /// Step `n` finished; the next one may start.
    Between(usize),
    /// Every step finished and the result was checked.
    Installed,
    /// Stopped; nothing more happens.
    Failed,
}

/// What may be recorded.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Record {
    /// The install was refused before any step (medium, hardware report).
    Refused(String),
    Step(Event),
    /// A step failed: its index (`None` when no step had started).
    Failed(Option<usize>, String),
    Installed,
}

#[derive(Serialize)]
struct Line<'a> {
    v: u32,
    seq: u64,
    ms: u128,
    event: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    step: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    name: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    detail: Option<&'a str>,
}

/// An event that does not follow from the current state.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutOfOrder {
    pub state: State,
    pub record: Record,
}

impl std::fmt::Display for OutOfOrder {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{:?} cannot follow {:?}", self.record, self.state)
    }
}

/// The next state, or why `r` is not allowed in `s`.
///
/// # Errors
///
/// [`OutOfOrder`] for anything but the one line of steps.
pub fn next(s: State, r: &Record) -> Result<State, OutOfOrder> {
    let bad = || OutOfOrder {
        state: s,
        record: r.clone(),
    };
    let last = STEPS.len() - 1;
    match (s, r) {
        (State::Installed | State::Failed, _) => Err(bad()),
        (_, Record::Step(Event::Note(_) | Event::Detail(_) | Event::Progress(..))) => Ok(s),
        (State::Ready, Record::Step(Event::Start(0, _))) => Ok(State::Running(0)),
        (State::Between(d), Record::Step(Event::Start(i, _))) if *i == d + 1 => {
            Ok(State::Running(*i))
        }
        (State::Running(i), Record::Step(Event::Done(d))) if *d == i => Ok(State::Between(i)),
        (State::Running(i), Record::Failed(Some(f), _)) if *f == i => Ok(State::Failed),
        (State::Ready, Record::Refused(_))
        | (State::Ready | State::Between(_), Record::Failed(None, _)) => Ok(State::Failed),
        (State::Between(d), Record::Installed) if d == last => Ok(State::Installed),
        _ => Err(bad()),
    }
}

/// The install's events: checked against [`next`], then written.
#[derive(Debug)]
pub struct Journal {
    state: State,
    seq: u64,
    began: Instant,
    sinks: Vec<(PathBuf, std::fs::File)>,
    /// What [`next`] refused: never expected; kept so a test can assert it
    /// stays empty, and written as an `out-of-order` line.
    pub refused: Vec<OutOfOrder>,
}

impl Journal {
    /// A journal writing to `paths` (each created or truncated; one that
    /// cannot be opened is left out, so a missing port never stops an
    /// install).
    #[must_use]
    pub fn open(paths: &[PathBuf]) -> Self {
        let sinks = paths
            .iter()
            .filter_map(|p| {
                if let Some(d) = p.parent() {
                    let _ = std::fs::create_dir_all(d);
                }
                std::fs::OpenOptions::new()
                    .create(true)
                    .write(true)
                    .truncate(true)
                    .open(p)
                    .ok()
                    .map(|f| (p.clone(), f))
            })
            .collect();
        Self {
            state: State::Ready,
            seq: 0,
            began: Instant::now(),
            sinks,
            refused: Vec::new(),
        }
    }

    /// The journal of the live system under `root` (`/` on the ISO, a
    /// temporary directory in tests), and the test port when it exists.
    #[must_use]
    pub fn live(root: &Path) -> Self {
        let under = |p: &str| root.join(p.trim_start_matches('/'));
        let mut paths = vec![under(JOURNAL)];
        let port = under(PORT);
        if port.exists() {
            paths.push(port);
        }
        Self::open(&paths)
    }

    #[must_use]
    pub fn state(&self) -> State {
        self.state
    }

    /// The path of the first sink (the journal file), if it opened.
    #[must_use]
    pub fn file(&self) -> Option<&Path> {
        self.sinks.first().map(|(p, _)| p.as_path())
    }

    /// Check `r` against the state and write it. An event out of order is
    /// written as `out-of-order` and kept in [`Self::refused`]; the state
    /// does not move.
    pub fn record(&mut self, r: &Record) {
        let (event, step, name, detail) = match r {
            // A program's output, line by line, is for the details view
            // only: thousands of lines would bury the journal's events.
            Record::Step(Event::Detail(_) | Event::Progress(..)) => return,
            Record::Refused(d) => ("refused", None, None, Some(d.as_str())),
            Record::Step(Event::Start(i, n)) => ("start", Some(*i), Some(*n), None),
            Record::Step(Event::Done(i)) => ("done", Some(*i), STEPS.get(*i).copied(), None),
            Record::Step(Event::Note(n)) => ("note", None, None, Some(n.as_str())),
            Record::Failed(i, d) => (
                "failed",
                *i,
                i.and_then(|i| STEPS.get(i).copied()),
                Some(d.as_str()),
            ),
            Record::Installed => ("installed", None, None, None),
        };
        let (event, detail_owned) = match next(self.state, r) {
            Ok(s) => {
                self.state = s;
                (event, None)
            }
            Err(e) => {
                let d = e.to_string();
                self.refused.push(e);
                ("out-of-order", Some(d))
            }
        };
        self.seq += 1;
        let line = Line {
            v: VERSION,
            seq: self.seq,
            ms: self.began.elapsed().as_millis(),
            event,
            step,
            name,
            detail: detail_owned.as_deref().or(detail),
        };
        let Ok(mut text) = serde_json::to_string(&line) else {
            return;
        };
        text.push('\n');
        for (_, f) in &mut self.sinks {
            // One write per line, flushed: a line is whole or absent even
            // when the machine stops right after.
            let _ = f.write_all(text.as_bytes()).and_then(|()| f.flush());
        }
    }
}

/// Parse a journal back into its records (for tests and doctor).
///
/// # Errors
///
/// The first line that is not one of ours.
pub fn parse(text: &str) -> Result<Vec<(String, Option<usize>)>, String> {
    text.lines()
        .filter(|l| !l.trim().is_empty())
        .enumerate()
        .map(|(n, l)| {
            let v: serde_json::Value =
                serde_json::from_str(l).map_err(|e| format!("line {}: {e}", n + 1))?;
            if v.get("v").and_then(serde_json::Value::as_u64) != Some(u64::from(VERSION)) {
                return Err(format!("line {}: not version {VERSION}", n + 1));
            }
            let event = v
                .get("event")
                .and_then(serde_json::Value::as_str)
                .ok_or_else(|| format!("line {}: no event", n + 1))?
                .to_owned();
            let step = v
                .get("step")
                .and_then(serde_json::Value::as_u64)
                .and_then(|s| usize::try_from(s).ok());
            Ok((event, step))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;

    fn whole_line() -> Vec<Record> {
        let mut v = Vec::new();
        for (i, n) in STEPS.iter().enumerate() {
            v.push(Record::Step(Event::Start(i, n)));
            v.push(Record::Step(Event::Note("x".into())));
            v.push(Record::Step(Event::Done(i)));
        }
        v.push(Record::Installed);
        v
    }

    #[test]
    fn the_one_line_of_steps_is_accepted() {
        let mut s = State::Ready;
        for r in whole_line() {
            let n = next(s, &r);
            assert!(n.is_ok(), "{n:?}");
            s = n.unwrap_or(State::Failed);
        }
        assert_eq!(s, State::Installed);
    }

    #[test]
    fn anything_else_is_refused() {
        let start = |i: usize| Record::Step(Event::Start(i, STEPS[i]));
        let done = |i: usize| Record::Step(Event::Done(i));
        for (s, r) in [
            (State::Ready, start(1)),               // skipped a step
            (State::Ready, done(0)),                // done before start
            (State::Running(0), start(1)),          // started before done
            (State::Running(2), done(3)),           // wrong step done
            (State::Between(2), start(2)),          // same step again
            (State::Between(2), start(4)),          // skipped
            (State::Between(5), Record::Installed), // installed half-way
            (State::Running(3), Record::Installed), // installed mid-step
            (State::Running(3), Record::Failed(Some(4), "x".into())),
            (State::Running(3), Record::Refused("x".into())), // too late to refuse
            (State::Installed, start(0)),                     // nothing after the end
            (State::Failed, start(0)),
            (State::Failed, Record::Step(Event::Note("x".into()))),
        ] {
            assert!(next(s, &r).is_err(), "{s:?} then {r:?}");
        }
    }

    #[test]
    fn written_lines_parse_back_and_refusals_are_written_too() {
        let t = tempfile::tempdir().expect("temp dir");
        let p = t.path().join("j.jsonl");
        let mut j = Journal::open(std::slice::from_ref(&p));
        j.record(&Record::Step(Event::Start(0, STEPS[0])));
        j.record(&Record::Step(Event::Start(5, STEPS[5])));
        j.record(&Record::Step(Event::Done(0)));
        j.record(&Record::Failed(None, "network".into()));
        assert_eq!(j.state(), State::Failed);
        assert_eq!(j.refused.len(), 1);
        let text = std::fs::read_to_string(&p).unwrap_or_default();
        let parsed = parse(&text).unwrap_or_default();
        assert_eq!(
            parsed,
            vec![
                ("start".into(), Some(0)),
                ("out-of-order".into(), Some(5)),
                ("done".into(), Some(0)),
                ("failed".into(), None),
            ]
        );
    }

    #[test]
    fn a_port_that_is_not_there_is_left_out() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut j = Journal::live(t.path());
        assert_eq!(j.sinks.len(), 1);
        j.record(&Record::Refused("medium".into()));
        let text = std::fs::read_to_string(t.path().join("run/simurvan/install.jsonl"))
            .unwrap_or_default();
        assert!(text.contains("\"event\":\"refused\""), "{text}");
    }
}
