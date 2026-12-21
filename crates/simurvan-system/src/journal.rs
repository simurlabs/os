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
//! A snapshot holds the journal as it was then, and simurvan's own are taken
//! in the middle of an update: the post snapshot holds `applied`, the
//! "(interrupted)" one recovery takes holds `undoing`. (ADR 0009 said they
//! only ever hold `started`; that was wrong, audit SY-2.) So every write
//! records the root it was made on ([`Entry::root`], the btrfs id of the
//! subvolume at `/`), and recovery leaves alone a journal that another root
//! wrote: a root restored from a snapshot, by `simurvan rollback` or by
//! hand, is a new subvolume with a new id (ADR 0095).

use crate::{Error, Exec, Machine};

/// The journal, inside the root subvolume.
pub const PATH: &str = "/var/lib/simurvan/update/journal";
/// When the last update that was kept started (unix time, one line):
/// [`PATH`] is replaced by every update, one that changed nothing too, so
/// the day the system last changed is kept here (ADR 0257).
pub const LAST_UPDATED: &str = "/var/lib/simurvan/update/last-updated";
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
    /// The root the journal was written on (the btrfs id of the subvolume
    /// at `/`); [`write`] sets it. `None` in a journal from before this was
    /// recorded, or where it cannot be read.
    pub root: Option<u64>,
    /// The kernel's id of the boot the update started in
    /// (`/proc/sys/kernel/random/boot_id`). Recovery trusts pacman's log
    /// alone only within that boot (ADR 0172). `None` in a journal from
    /// before this was recorded, or where it could not be read.
    pub boot: Option<String>,
}

/// One item of a comma-separated list field. Keys are made from file
/// names, which may hold `,`, `%` or a line break: those are
/// percent-encoded, so every item comes back exactly as it was written
/// (audit SYS-09).
fn encode(item: &str) -> String {
    let mut out = String::with_capacity(item.len());
    for c in item.chars() {
        match c {
            '%' => out.push_str("%25"),
            ',' => out.push_str("%2C"),
            '\n' => out.push_str("%0A"),
            '\r' => out.push_str("%0D"),
            c => out.push(c),
        }
    }
    out
}

/// The inverse of [`encode`]. A `%` that starts none of its codes stays as
/// it is, so a journal written before keys were encoded reads the same.
fn decode(item: &str) -> String {
    let mut out = String::with_capacity(item.len());
    let mut rest = item;
    while let Some(at) = rest.find('%') {
        out.push_str(&rest[..at]);
        let code = match rest.get(at + 1..at + 3) {
            Some("25") => Some('%'),
            Some("2C") => Some(','),
            Some("0A") => Some('\n'),
            Some("0D") => Some('\r'),
            _ => None,
        };
        if let Some(c) = code {
            out.push(c);
            rest = &rest[at + 3..];
        } else {
            out.push('%');
            rest = &rest[at + 1..];
        }
    }
    out.push_str(rest);
    out
}

fn list(v: Option<&str>) -> Vec<String> {
    v.unwrap_or("")
        .split(',')
        .filter(|s| !s.is_empty())
        .map(decode)
        .collect()
}

fn render_list(items: &[String]) -> String {
    items
        .iter()
        .map(|i| encode(i))
        .collect::<Vec<_>>()
        .join(",")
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
        kv("desktop", render_list(&self.desktop));
        kv("known", render_list(&self.known));
        if let Some(r) = self.root {
            kv("root", r.to_string());
        }
        if let Some(b) = &self.boot {
            kv("boot", b.clone());
        }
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
            root: get("root").and_then(|r| r.parse().ok()),
            boot: get("boot")
                .map(str::trim)
                .filter(|b| !b.is_empty())
                .map(str::to_owned),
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
    crate::fail_point(&format!("journal:{}", entry.phase.name()))?;
    let here = Entry {
        root: crate::layout::root_id(m),
        ..entry.clone()
    };
    crate::write_atomic(&m.path(PATH), here.render().as_bytes())
}

/// The root `entry` was written on, when it is not the one running now:
/// the journal came with a snapshot this root was restored from, and the
/// update it tells of is that root's, not this one's. `None` when it is
/// this root's, or when either side is not known (a journal from before
/// the root was recorded is trusted, as before).
pub fn written_on_another_root<E: Exec>(m: &Machine<E>, entry: &Entry) -> Option<u64> {
    let (Some(was), Some(now)) = (entry.root, crate::layout::root_id(m)) else {
        return None;
    };
    (was != now).then_some(was)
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
            arch: crate::Arch::X86_64,
        };
        assert_eq!(read(&m).ok(), Some(None));
        for phase in every_phase() {
            let e = Entry {
                started: 1_795_000_000,
                phase,
                desktop: vec!["Hyprland".into(), "qs".into()],
                known: vec!["program:qs".into(), "entry:a.conf:x".into()],
                root: None,
                boot: Some("4f3c0d1e-8a1b-4c2d-9e7f-0a1b2c3d4e5f".into()),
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
    fn keys_with_separators_and_line_breaks_come_back_whole() {
        // Problem keys are made from file names, which may hold `,`, `%`
        // or a line break (audit SYS-09).
        let e = Entry {
            started: 1_795_000_000,
            phase: Phase::Undoing {
                pre: 3,
                post: Some(4),
            },
            desktop: vec!["a,b".into(), "100%".into()],
            known: vec![
                "entry:a,b.conf:x".into(),
                "boot:line\nbreak".into(),
                "kernel:%2C.img".into(),
                "boot:cr\r".into(),
            ],
            root: Some(256),
            boot: None,
        };
        assert_eq!(Entry::parse(&e.render()).ok(), Some(e));
    }

    #[test]
    fn a_journal_written_before_keys_were_encoded_reads_the_same() {
        let e = Entry::parse("version=1\nphase=started\nknown=boot:50%,entry:x.conf:y%\n");
        assert_eq!(
            e.ok().map(|e| e.known),
            Some(vec!["boot:50%".to_owned(), "entry:x.conf:y%".to_owned()])
        );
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
            arch: crate::Arch::X86_64,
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
            arch: crate::Arch::X86_64,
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
