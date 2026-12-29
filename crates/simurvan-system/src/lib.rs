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
//!
//! Nothing here prints with `print!`/`eprintln!`, which panic when the
//! terminal is gone (a hangup) or the reader of a pipe went away: a panic
//! in the middle of an update leaves it without its verdict. Messages go
//! through [`warn`] (audit RX-SY-13, ADR 0154).
#![deny(
    clippy::print_stderr,
    clippy::print_stdout,
    reason = "a write to a dead terminal must not end an update half way (ADR 0154)"
)]

pub mod appdata;
pub mod arch;
pub mod baseline;
pub mod boot;
pub mod boot_admin;
pub mod display;
pub mod dkms;
pub mod exec;
pub mod fallback;
pub mod firmware;
pub mod gpu;
pub mod hardware_rows;
pub mod input;
pub mod interrupt;
pub mod journal;
pub mod layout;
pub mod limine;
pub mod migrate;
pub mod modules;
pub mod pending;
pub mod pkgfiles;
pub mod progress;
pub mod rollback;
pub mod snapper;
pub mod state;
pub mod update;

#[cfg(test)]
pub(crate) mod fake;

pub use arch::Arch;
pub use exec::{Bounded, Exec, System};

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
    /// The network went away while packages were being fetched; nothing
    /// was changed (ADR 0368). The message is the whole line people see.
    #[error("{0}")]
    Offline(String),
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
        MEANWHILE.with(|m| m.borrow_mut().clear());
    }
    type Meanwhile = Vec<(String, Box<dyn FnOnce()>)>;
    thread_local! {
        /// What someone else does at a point, once: another program saving
        /// a file the operation is about to replace.
        static MEANWHILE: RefCell<Meanwhile> = RefCell::new(Vec::new());
    }
    /// Run `act` when the operation next reaches `name`, as another
    /// program would at that moment.
    pub fn meanwhile(name: &str, act: impl FnOnce() + 'static) {
        MEANWHILE.with(|m| m.borrow_mut().push((name.to_owned(), Box::new(act))));
    }
    /// The act waiting at `name`, taken out.
    pub fn take_meanwhile(name: &str) -> Option<Box<dyn FnOnce()>> {
        MEANWHILE.with(|m| {
            let mut m = m.borrow_mut();
            let i = m.iter().position(|(n, _)| n == name)?;
            Some(m.remove(i).1)
        })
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
    if let Some(act) = failpoint::take_meanwhile(name) {
        act();
    }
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
    /// Its processor architecture: the row of [`Arch`]'s table its boot
    /// files, kernel images and partition types follow (ADR 0130). The real
    /// machine's is the one this program was built for; a test says which
    /// machine it plays, so its fixtures never depend on the host it runs on.
    pub arch: Arch,
}

impl Machine<System> {
    /// The real machine.
    pub fn system() -> Self {
        Self {
            root: PathBuf::from("/"),
            exec: System,
            arch: Arch::HOST,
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
    let tmp = temp_beside(path)?;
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

/// The temp file every write of simurvan's makes beside `path` before it
/// renames it into place: `.NAME.simurvan-PID.tmp`, where PID is the
/// writing process. The one scheme ([`write_atomic`],
/// [`boot::stage`]) is what lets [`sweep_stale_temps`] tell a temp file a
/// crash left from one a running process is still writing (audit SY-15).
pub(crate) fn temp_beside(path: &Path) -> Result<PathBuf, Error> {
    let dir = path
        .parent()
        .ok_or_else(|| Error::Invalid(format!("{} has no parent", path.display())))?;
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    Ok(dir.join(format!(".{name}.simurvan-{}.tmp", std::process::id())))
}

/// Who wrote one of simurvan's temp files.
#[derive(Debug, PartialEq, Eq)]
enum TempWriter {
    /// The process with this PID ([`temp_beside`]'s scheme).
    Process(u32),
    /// A release before that scheme (the fixed `.NAME.simurvan.tmp`): its
    /// writer cannot be running any more, the release that wrote it was
    /// replaced.
    OldRelease,
}

/// Who wrote a temp file named `name`; `None` when it is not one of
/// simurvan's.
fn temp_writer(name: &str) -> Option<TempWriter> {
    let rest = name.strip_prefix('.')?.strip_suffix(".tmp")?;
    if rest.ends_with(".simurvan") {
        return Some(TempWriter::OldRelease);
    }
    let (_, pid) = rest.rsplit_once(".simurvan-")?;
    if pid.is_empty() || !pid.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    pid.parse().ok().map(TempWriter::Process)
}

/// Where simurvan writes through temp files, each with how deep to look:
/// the EFI partition (its room is what an update arms with), simurvan's
/// own state, `/etc` (modprobe.d, mkinitcpio's preset) and the kept
/// modules' marks one level into `/usr/lib/modules`.
const TEMP_DIRS: [(&str, usize); 4] = [
    ("/boot", 6),
    ("/var/lib/simurvan", 6),
    ("/etc", 4),
    ("/usr/lib/modules", 1),
];

/// Remove the temp files of simurvan's ([`temp_beside`]) whose writer is no
/// longer running: what a crash, a power cut or `kill -9` between a write
/// and its rename left. They took room on the EFI partition and went into
/// every snapshot. A file a running process writes (its `/proc/PID` is
/// there) and every file of anyone else's stay. Links are not followed.
/// Best effort: a file that cannot be removed is left for the next run.
pub(crate) fn sweep_stale_temps<E: Exec>(m: &Machine<E>) {
    fn sweep(dir: &Path, depth: usize, proc: &Path) {
        let Ok(entries) = std::fs::read_dir(dir) else {
            return;
        };
        for e in entries.filter_map(Result::ok) {
            let Ok(kind) = e.file_type() else { continue };
            if kind.is_dir() {
                if depth > 0 {
                    sweep(&e.path(), depth - 1, proc);
                }
                continue;
            }
            if !kind.is_file() {
                continue;
            }
            let stale = match temp_writer(&e.file_name().to_string_lossy()) {
                Some(TempWriter::OldRelease) => true,
                Some(TempWriter::Process(pid)) => {
                    pid != std::process::id() && !proc.join(pid.to_string()).exists()
                }
                None => false,
            };
            if stale {
                let _ = std::fs::remove_file(e.path());
            }
        }
    }
    let proc = m.path("/proc");
    for (dir, depth) in TEMP_DIRS {
        sweep(&m.path(dir), depth, &proc);
    }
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

/// Say `text` on standard error, as a line. A failed write is dropped:
/// after a hangup the terminal answers every write with EIO, and a reader
/// that went away (`| tee log`, Ctrl+C) with EPIPE, and `eprintln!` would
/// then panic in the middle of an update that is being carried to its
/// verdict (audit RX-SY-13, ADR 0154). What the update did is in its
/// journal and its result either way.
pub(crate) fn warn(text: &str) {
    warn_to(&mut std::io::stderr().lock(), text);
}

/// [`warn`] to `out`.
fn warn_to(out: &mut impl std::io::Write, text: &str) {
    let _ = writeln!(out, "{text}").and_then(|()| out.flush());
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

/// A proleptic Gregorian date to days since 1970-01-01 (Howard Hinnant's
/// `days_from_civil`, the inverse of [`civil_from_days`]).
pub(crate) fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y.rem_euclid(400);
    let doy = (153 * (m + if m > 2 { -3 } else { 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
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
    fn days_from_civil_is_the_inverse_of_civil_from_days() {
        for z in [-1, 0, 1, 59, 60, 11_016, 20_775, 2_932_896] {
            let (y, m, d) = civil_from_days(z);
            assert_eq!(days_from_civil(y, m.into(), d.into()), z, "{y}-{m}-{d}");
        }
    }

    #[test]
    fn temp_files_are_known_by_their_writer() {
        assert_eq!(
            temp_writer(".limine.conf.simurvan-123.tmp"),
            Some(TempWriter::Process(123))
        );
        assert_eq!(
            temp_writer(".vmlinuz-linux.simurvan.tmp"),
            Some(TempWriter::OldRelease)
        );
        assert_eq!(temp_writer(".a.simurvan-.tmp"), None);
        assert_eq!(temp_writer(".a.simurvan-12x.tmp"), None);
        assert_eq!(temp_writer("limine.conf.simurvan-1.tmp"), None);
        assert_eq!(temp_writer(".fstab.tmp"), None);
        let p = Path::new("/boot/limine/limine.conf");
        let tmp = temp_beside(p).ok();
        let name = tmp
            .as_ref()
            .and_then(|t| t.file_name())
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default();
        assert_eq!(
            temp_writer(&name),
            Some(TempWriter::Process(std::process::id()))
        );
        assert_eq!(tmp.as_deref().and_then(Path::parent), p.parent());
    }

    /// Audit RX-SY-13: a message to a terminal that hung up (EIO) or a
    /// pipe whose reader went away (EPIPE) is dropped, never a panic.
    #[test]
    fn a_message_to_a_dead_terminal_is_dropped() {
        struct Dead;
        impl std::io::Write for Dead {
            fn write(&mut self, _: &[u8]) -> std::io::Result<usize> {
                Err(std::io::Error::from_raw_os_error(5))
            }
            fn flush(&mut self) -> std::io::Result<()> {
                Err(std::io::Error::from_raw_os_error(5))
            }
        }
        warn_to(&mut Dead, "simurvan: still here");
        let mut out = Vec::new();
        warn_to(&mut out, "simurvan: said");
        assert_eq!(out, b"simurvan: said\n");
    }

    #[test]
    fn root_from_proc_status() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: fake::Script::default(),
            arch: crate::Arch::X86_64,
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
