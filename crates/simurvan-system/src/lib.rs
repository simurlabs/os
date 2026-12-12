//! Safe system changes for Simurvan.
//!
//! Two operations live here, both built on btrfs and snapper:
//!
//! * [`update`]: a pacman upgrade between a snapper pre and post snapshot.
//!   When the upgrade fails or the system does not pass the health check
//!   afterwards, the changes are undone in place (`snapper undochange`) and
//!   the kernel files in `/boot` are put back.
//! * [`rollback`]: replace the whole root subvolume `@` with a read-write
//!   copy of an earlier snapshot, keeping the current root as `@.broken-…`.
//!   It takes effect at the next boot.
//!
//! Both need the simurvan layout (the Arch wiki's suggested snapper layout):
//! `/` is the btrfs subvolume `@`, and `/.snapshots` is the separate
//! subvolume `@snapshots`, so snapshots survive replacing `@`. See
//! [`layout`].
//!
//! `/boot` is the FAT EFI partition, outside every snapshot. So that a
//! snapshot always holds the kernel that matches its modules, the kernel
//! files are copied into `/var/lib/simurvan/boot` (inside `@`) after every
//! pacman transaction and before every update ([`boot`]).
//!
//! Every external program goes through [`Exec`] and every file through the
//! [`Machine`]'s root, so the whole flow is tested without a real machine.

pub mod boot;
pub mod display;
pub mod dkms;
pub mod exec;
pub mod fallback;
pub mod gpu;
pub mod hardware_rows;
pub mod input;
pub mod journal;
pub mod layout;
pub mod limine;
pub mod migrate;
pub mod modules;
pub mod pkgfiles;
pub mod rollback;
pub mod snapper;
pub mod state;
pub mod update;

#[cfg(test)]
pub(crate) mod fake;

pub use exec::{Exec, System};

use std::path::{Path, PathBuf};

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("could not run {program}: {source}")]
    Spawn {
        program: String,
        #[source]
        source: std::io::Error,
    },
    #[error("{program} failed{}{}", code.map(|c| format!(" (exit {c})")).unwrap_or_default(), if stderr.is_empty() { String::new() } else { format!(": {stderr}") })]
    Failed {
        program: String,
        code: Option<i32>,
        stderr: String,
    },
    #[error("{path}: {source}")]
    Io {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    /// The machine is not laid out the way simurvan needs.
    #[error("{0}")]
    Layout(String),
    /// Something else holds the lock (another update, or pacman).
    #[error("{0}")]
    Busy(String),
    #[error("this needs root: run it with sudo")]
    NotRoot,
    #[error("{0}")]
    Invalid(String),
    /// Not enough free space to change the system safely.
    #[error("{0}")]
    NoSpace(String),
    /// A change failed and its own way back failed too: the machine is left
    /// between the old state and the new one. The message says where things
    /// are and how to finish by hand. This is a failure of the run, not a
    /// mistake in how it was called.
    #[error("{0}")]
    NotPutBack(String),
}

pub(crate) fn io_err(path: &Path) -> impl FnOnce(std::io::Error) -> Error + '_ {
    move |source| Error::Io {
        path: path.to_owned(),
        source,
    }
}

/// Named points where tests make an operation fail, to prove that every
/// step's failure is handled. Compiled out of real builds.
#[cfg(test)]
pub(crate) mod failpoint {
    use std::cell::RefCell;
    thread_local! {
        /// Armed points, each with the hits it lets pass before it fails.
        static ARMED: RefCell<Vec<(String, usize)>> = const { RefCell::new(Vec::new()) };
    }
    /// Make `name` fail, once.
    pub fn arm(name: &str) {
        arm_nth(name, 1);
    }
    /// Make the `nth` hit of `name` from now fail (1: the next one), once.
    pub fn arm_nth(name: &str, nth: usize) {
        ARMED.with(|a| {
            a.borrow_mut()
                .push((name.to_owned(), nth.saturating_sub(1)));
        });
    }
    pub fn disarm_all() {
        ARMED.with(|a| a.borrow_mut().clear());
    }
    /// A simulated kill (power cut, `kill -9`) at a step boundary: the
    /// panic payload [`step`] throws. Nothing after the boundary runs, not
    /// even an error path; tests catch it and boot the machine as the
    /// disk left it (ADR 0094).
    #[derive(Debug)]
    pub struct Crash;

    thread_local! {
        /// Boundaries passed since [`count`], and the one to die at.
        static STEPS: RefCell<Option<(Vec<String>, Option<usize>)>> = const { RefCell::new(None) };
    }
    /// Count every boundary from now on; die at the `at`-th (from 1).
    pub fn count(at: Option<usize>) {
        STEPS.with(|s| *s.borrow_mut() = Some((Vec::new(), at)));
    }
    /// Stop counting; the boundaries passed, by name.
    pub fn counted() -> Vec<String> {
        STEPS.with(|s| {
            s.borrow_mut()
                .take()
                .map(|(seen, _)| seen)
                .unwrap_or_default()
        })
    }
    /// A step boundary: every fail point is one, and so is each program the
    /// fake machine runs (before and after it).
    #[expect(
        clippy::panic,
        reason = "a simulated kill must stop the run where it is, past every error path"
    )]
    pub fn step(name: &str) {
        let die = STEPS.with(|s| {
            let mut s = s.borrow_mut();
            let Some((seen, at)) = s.as_mut() else {
                return false;
            };
            seen.push(name.to_owned());
            let die = *at == Some(seen.len());
            if die {
                // The kill happens once; what was passed stays readable.
                *at = None;
            }
            die
        });
        if die {
            std::panic::panic_any(Crash);
        }
    }
    pub fn hit(name: &str) -> bool {
        ARMED.with(|a| {
            let mut a = a.borrow_mut();
            let fired = a
                .iter()
                .position(|(n, pass)| n == name && *pass == 0)
                .map(|i| a.remove(i))
                .is_some();
            for (_, pass) in a.iter_mut().filter(|(n, pass)| n == name && *pass > 0) {
                *pass -= 1;
            }
            fired
        })
    }
}

/// Fail here when a test armed `name`; nothing in real builds.
#[allow(clippy::unnecessary_wraps)]
pub(crate) fn fail_point(name: &str) -> Result<(), Error> {
    #[cfg(test)]
    failpoint::step(name);
    #[cfg(test)]
    if failpoint::hit(name) {
        return Err(Error::Io {
            path: PathBuf::from(name),
            source: std::io::Error::other("injected failure"),
        });
    }
    let _ = name;
    Ok(())
}

/// The machine an operation works on. `root` prefixes every file path, so
/// tests run against a temp dir; production uses `/`.
#[derive(Debug)]
pub struct Machine<E: Exec> {
    pub root: PathBuf,
    pub exec: E,
}

impl Machine<System> {
    /// The real machine.
    pub fn system() -> Self {
        Self {
            root: PathBuf::from("/"),
            exec: System,
        }
    }
}

impl<E: Exec> Machine<E> {
    /// `abs` under this machine's root.
    pub fn path(&self, abs: &str) -> PathBuf {
        self.root.join(abs.trim_start_matches('/'))
    }

    /// Whether the current process runs as root, from `/proc/self/status`
    /// (effective uid), so no unsafe libc call is needed.
    pub fn is_root(&self) -> bool {
        std::fs::read_to_string(self.path("/proc/self/status"))
            .ok()
            .and_then(|s| {
                s.lines()
                    .find_map(|l| l.strip_prefix("Uid:"))
                    .and_then(|v| v.split_whitespace().nth(1).map(str::to_owned))
            })
            .is_some_and(|euid| euid == "0")
    }
}

/// The effective user id of this process, from `/proc/self/status` (no
/// unsafe libc call): the owner of every directory and file it makes.
/// Always the live process's, whatever [`Machine`] root a test uses.
pub(crate) fn effective_uid() -> Option<u32> {
    std::fs::read_to_string("/proc/self/status")
        .ok()?
        .lines()
        .find_map(|l| l.strip_prefix("Uid:"))?
        .split_whitespace()
        .nth(1)?
        .parse()
        .ok()
}

/// Write `bytes` to `path` atomically: temp file in the same directory,
/// fsync, rename, fsync the directory. The temp file never outlives an error.
pub(crate) fn write_atomic(path: &Path, bytes: &[u8]) -> Result<(), Error> {
    use std::io::Write;
    let dir = path
        .parent()
        .ok_or_else(|| Error::Invalid(format!("{} has no parent", path.display())))?;
    std::fs::create_dir_all(dir).map_err(io_err(dir))?;
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    let tmp = dir.join(format!(".{name}.simurvan-{}.tmp", std::process::id()));
    let result = (|| {
        let mut f = std::fs::File::create(&tmp)?;
        f.write_all(bytes)?;
        f.sync_all()?;
        drop(f);
        std::fs::rename(&tmp, path)?;
        settle_rename(path)
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    result.map_err(io_err(path))
}

/// Make a rename to `path` durable: fsync the file under its new name, then
/// its directory.
///
/// The file fsync matters on FAT (the EFI partition): there the rename
/// writes the new directory entry with size 0 and no first cluster, and the
/// real values are only written with the file's inode. Syncing just the
/// directory leaves an empty file after a power cut (found by
/// tests/e2e/iso-x86_64.sh).
///
/// # Errors
///
/// Fails when the file or its directory cannot be opened or synced.
pub(crate) fn settle_rename(path: &std::path::Path) -> std::io::Result<()> {
    std::fs::File::open(path)?.sync_all()?;
    let dir = path.parent().unwrap_or_else(|| std::path::Path::new("/"));
    std::fs::File::open(dir)?.sync_all()
}

/// UTC time as `YYYYMMDDTHHMMSSZ`, for names that sort by time.
pub fn utc_stamp(unix_secs: u64) -> String {
    let days = unix_secs / 86_400;
    let rem = unix_secs % 86_400;
    let (y, m, d) = civil_from_days(i64::try_from(days).unwrap_or(0));
    format!(
        "{y:04}{m:02}{d:02}T{:02}{:02}{:02}Z",
        rem / 3600,
        (rem % 3600) / 60,
        rem % 60
    )
}

/// Days since 1970-01-01 to a proleptic Gregorian date (Howard Hinnant's
/// `civil_from_days`).
fn civil_from_days(z: i64) -> (i64, u32, u32) {
    let z = z + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if m <= 2 { y + 1 } else { y };
    (
        y,
        u32::try_from(m).unwrap_or(1),
        u32::try_from(d).unwrap_or(1),
    )
}

/// Seconds since the Unix epoch, now.
pub fn now_unix() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;

    #[test]
    fn stamps_are_utc_and_sortable() {
        assert_eq!(utc_stamp(0), "19700101T000000Z");
        assert_eq!(utc_stamp(951_782_400), "20000229T000000Z");
        assert_eq!(utc_stamp(1_795_000_000), "20261118T110640Z");
    }

    #[test]
    fn root_from_proc_status() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: fake::Script::default(),
        };
        assert!(!m.is_root());
        let p = t.path().join("proc/self");
        assert!(std::fs::create_dir_all(&p).is_ok());
        assert!(std::fs::write(p.join("status"), "Name:\tx\nUid:\t1000\t0\t0\t0\n").is_ok());
        assert!(m.is_root());
        assert!(std::fs::write(p.join("status"), "Uid:\t0\t1000\t1000\t1000\n").is_ok());
        assert!(!m.is_root());
    }
}
