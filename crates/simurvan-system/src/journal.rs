//! The update journal: where an update is, written to disk before each step.
//!
//! An update can be cut off anywhere: power loss, a kernel panic, `kill -9`,
//! Ctrl+C. The journal is how the next boot (or the next `simurvan update`)
//! knows that happened and what to do about it. It is one small text file,
//! replaced atomically ([`crate::write_atomic`]: temp file, fsync, rename,
//! fsync the directory) before every step that changes the system, so after
//! a crash it holds the last step that may have started.
//!
//! ```text
//! started ─► pre-taken ─► pacman ─► applied ─► verified ─► finished
//!                            │          │
//!                            └────┬─────┘
//!                                 ▼
//!                              undoing ─────────────────► finished
//! ```
//!
//! The file lives in `@` (`/var/lib/simurvan/update/journal`), so two things
//! must keep it honest:
//!
//! * `snapper undochange` would put it back to its state in the pre
//!   snapshot in the middle of an undo, and `snapper status` would always see
//!   it change. The snapper filter [`FILTER`] makes snapper ignore it (see
//!   snapper(8), FILTERS); `simurvan update` refuses to run without it.
//! * A snapshot holds the journal as it was when the snapshot was taken.
//!   `simurvan rollback` removes it from the restored root, so a restored
//!   system never inherits a half-finished update that is not its own.
//!
//! A snapshot simurvan takes itself only ever holds the `started` state (the
//! pre snapshot is taken before its number is written down), which recovery
//! treats as "nothing was changed".

use crate::{Error, Exec, Machine};

/// The journal, inside the root subvolume.
pub const PATH: &str = "/var/lib/simurvan/update/journal";
/// The snapper filter that hides [`PATH`]'s directory from comparisons.
pub const FILTER: &str = "/etc/snapper/filters/simurvan.txt";
/// What [`FILTER`] must contain.
pub const FILTER_LINE: &str = "/var/lib/simurvan/update";

const VERSION: &str = "1";

/// Where an update got to.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Phase {
    /// Checks passed; the pre snapshot may or may not exist. Nothing else
    /// was changed.
    Started,
    /// The pre snapshot exists; pacman has not been started.
    PreTaken { pre: u32 },
    /// pacman was started: anything under `/` may have changed.
    Pacman { pre: u32 },
    /// pacman exited with `code`; `post` is the post snapshot once taken.
    Applied {
        pre: u32,
        code: i32,
        post: Option<u32>,
    },
    /// The new system passed the health check and is being kept.
    Verified { pre: u32, post: u32 },
    /// The changes since `pre` are being undone.
    Undoing { pre: u32, post: Option<u32> },
    /// Over; `result` says how (for people, not for the code).
    Finished { result: String },
}

impl Phase {
    fn name(&self) -> &'static str {
        match self {
            Self::Started => "started",
            Self::PreTaken { .. } => "pre-taken",
            Self::Pacman { .. } => "pacman",
            Self::Applied { .. } => "applied",
            Self::Verified { .. } => "verified",
            Self::Undoing { .. } => "undoing",
            Self::Finished { .. } => "finished",
        }
    }

    /// The update is over: nothing is left to recover.
    pub fn is_finished(&self) -> bool {
        matches!(self, Self::Finished { .. })
    }

    /// The pre snapshot, once known.
    pub fn pre(&self) -> Option<u32> {
        match self {
            Self::PreTaken { pre }
            | Self::Pacman { pre }
            | Self::Applied { pre, .. }
            | Self::Verified { pre, .. }
            | Self::Undoing { pre, .. } => Some(*pre),
            Self::Started | Self::Finished { .. } => None,
        }
    }
}

impl std::fmt::Display for Phase {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.name())?;
        match self {
            Self::Started => Ok(()),
            Self::PreTaken { pre } | Self::Pacman { pre } => write!(f, " (snapshot {pre})"),
            Self::Applied { pre, code, .. } => {
                write!(f, " (snapshot {pre}, pacman exit {code})")
            }
            Self::Verified { pre, post } => write!(f, " (snapshots {pre}..{post})"),
            Self::Undoing { pre, .. } => write!(f, " (back to snapshot {pre})"),
            Self::Finished { result } => write!(f, ": {result}"),
        }
    }
}

/// One update's record.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    /// Unix time the update started; identifies it in messages.
    pub started: u64,
    pub phase: Phase,
    /// Desktop programs that started before the update, so must after it
    /// (see `update::health`).
    pub desktop: Vec<String>,
    /// Health problems the system already had before the update (their
    /// keys): the undo is judged against these, not against perfection.
    pub known: Vec<String>,
}

fn list(v: Option<&str>) -> Vec<String> {
    v.unwrap_or("")
        .split(',')
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect()
}

fn num(v: Option<&str>, key: &str) -> Result<u32, Error> {
    v.and_then(|s| s.parse().ok())
        .ok_or_else(|| Error::Invalid(format!("update journal: bad or missing `{key}`")))
}

impl Entry {
    fn render(&self) -> String {
        let mut out = format!(
            "version={VERSION}\nstarted={}\nphase={}\n",
            self.started,
            self.phase.name()
        );
        let mut kv = |k: &str, v: String| {
            out.push_str(k);
            out.push('=');
            out.push_str(&v);
            out.push('\n');
        };
        match &self.phase {
            Phase::Started => {}
            Phase::PreTaken { pre } | Phase::Pacman { pre } => kv("pre", pre.to_string()),
            Phase::Applied { pre, code, post } => {
                kv("pre", pre.to_string());
                kv("code", code.to_string());
                if let Some(p) = post {
                    kv("post", p.to_string());
                }
            }
            Phase::Verified { pre, post } => {
                kv("pre", pre.to_string());
                kv("post", post.to_string());
            }
            Phase::Undoing { pre, post } => {
                kv("pre", pre.to_string());
                if let Some(p) = post {
                    kv("post", p.to_string());
                }
            }
            Phase::Finished { result } => kv("result", result.replace('\n', " ")),
        }
        kv("desktop", self.desktop.join(","));
        kv("known", self.known.join(",").replace('\n', " "));
        out
    }

    /// Parse a journal file.
    ///
    /// # Errors
    ///
    /// Fails on an unknown version or phase, or a missing field.
    pub fn parse(text: &str) -> Result<Self, Error> {
        let get = |key: &str| {
            text.lines()
                .find_map(|l| l.strip_prefix(key).and_then(|r| r.strip_prefix('=')))
        };
        if get("version") != Some(VERSION) {
            return Err(Error::Invalid(format!(
                "update journal: unknown version {:?}",
                get("version")
            )));
        }
        let pre = || num(get("pre"), "pre");
        let post = || get("post").map(|_| num(get("post"), "post")).transpose();
        let phase = match get("phase").unwrap_or("") {
            "started" => Phase::Started,
            "pre-taken" => Phase::PreTaken { pre: pre()? },
            "pacman" => Phase::Pacman { pre: pre()? },
            "applied" => Phase::Applied {
                pre: pre()?,
                code: get("code")
                    .and_then(|c| c.parse().ok())
                    .ok_or_else(|| Error::Invalid("update journal: bad `code`".into()))?,
                post: post()?,
            },
            "verified" => Phase::Verified {
                pre: pre()?,
                post: num(get("post"), "post")?,
            },
            "undoing" => Phase::Undoing {
                pre: pre()?,
                post: post()?,
            },
            "finished" => Phase::Finished {
                result: get("result").unwrap_or("").to_owned(),
            },
            other => {
                return Err(Error::Invalid(format!(
                    "update journal: unknown phase {other:?}"
                )));
            }
        };
        Ok(Self {
            started: get("started").and_then(|s| s.parse().ok()).unwrap_or(0),
            phase,
            desktop: list(get("desktop")),
            known: list(get("known")),
        })
    }
}

/// The journal on this machine, or `None` when there is none.
///
/// # Errors
///
/// Fails when it exists but cannot be read or parsed: an unreadable journal
/// is never taken for "no update in progress".
pub fn read<E: Exec>(m: &Machine<E>) -> Result<Option<Entry>, Error> {
    let p = m.path(PATH);
    match std::fs::read_to_string(&p) {
        Ok(text) => Entry::parse(&text).map(Some),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(crate::io_err(&p)(e)),
    }
}

/// Write `entry` durably.
///
/// # Errors
///
/// Fails when the file cannot be written and synced.
pub fn write<E: Exec>(m: &Machine<E>, entry: &Entry) -> Result<(), Error> {
    crate::write_atomic(&m.path(PATH), entry.render().as_bytes())
}

/// Whether snapper is told to ignore the journal.
pub fn filter_installed<E: Exec>(m: &Machine<E>) -> bool {
    std::fs::read_to_string(m.path(FILTER))
        .is_ok_and(|t| t.lines().any(|l| l.trim() == FILTER_LINE))
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::fake::Script;

    fn every_phase() -> Vec<Phase> {
        vec![
            Phase::Started,
            Phase::PreTaken { pre: 3 },
            Phase::Pacman { pre: 3 },
            Phase::Applied {
                pre: 3,
                code: 1,
                post: None,
            },
            Phase::Applied {
                pre: 3,
                code: -1,
                post: Some(4),
            },
            Phase::Verified { pre: 3, post: 4 },
            Phase::Undoing { pre: 3, post: None },
            Phase::Undoing {
                pre: 3,
                post: Some(4),
            },
            Phase::Finished {
                result: "undone: pacman exited\nwith 1".into(),
            },
        ]
    }

    #[test]
    fn every_phase_survives_a_round_trip_on_disk() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default(),
        };
        assert_eq!(read(&m).ok(), Some(None));
        for phase in every_phase() {
            let e = Entry {
                started: 1_795_000_000,
                phase,
                desktop: vec!["Hyprland".into(), "qs".into()],
                known: vec!["program:qs".into(), "entry:a.conf:x".into()],
            };
            assert!(write(&m, &e).is_ok());
            let back = read(&m).ok().flatten();
            let want = match &e.phase {
                Phase::Finished { result } => Entry {
                    phase: Phase::Finished {
                        result: result.replace('\n', " "),
                    },
                    ..e.clone()
                },
                _ => e.clone(),
            };
            assert_eq!(back, Some(want));
        }
    }

    #[test]
    fn a_damaged_journal_is_an_error_not_silence() {
        assert!(Entry::parse("").is_err());
        assert!(Entry::parse("version=9\nphase=started\n").is_err());
        assert!(Entry::parse("version=1\nphase=pacman\n").is_err());
        assert!(Entry::parse("version=1\nphase=applied\npre=3\ncode=x\n").is_err());
        assert!(Entry::parse("version=1\nphase=dancing\n").is_err());
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default(),
        };
        let p = m.path(PATH);
        assert!(std::fs::create_dir_all(p.parent().unwrap_or(t.path())).is_ok());
        assert!(std::fs::write(&p, "garbage").is_ok());
        assert!(read(&m).is_err());
    }

    #[test]
    fn filter_must_name_the_journal_directory() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default(),
        };
        assert!(!filter_installed(&m));
        let p = m.path(FILTER);
        assert!(std::fs::create_dir_all(p.parent().unwrap_or(t.path())).is_ok());
        assert!(std::fs::write(&p, "/var/lib/other\n").is_ok());
        assert!(!filter_installed(&m));
        assert!(std::fs::write(&p, "# simurvan\n/var/lib/simurvan/update\n").is_ok());
        assert!(filter_installed(&m));
    }
}
