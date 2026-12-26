//! Machine status for the simurvan shell.
//!
//! The shell (Quickshell) draws; this crate reads and changes state. It talks
//! to the machine only through standard tools and files: `nmcli` for Wi-Fi,
//! `/sys/class/power_supply` for the battery, `/sys/class/backlight` and
//! `brightnessctl` for the screen, `powerprofilesctl`, `makoctl`, and
//! `hyprctl hyprsunset`.
//!
//! Reading never fails as a whole: a part that cannot be read is `None`, so a
//! machine without a battery or without Wi-Fi still gets a status.
//!
//! Secrets never appear on a command line. A Wi-Fi password is passed to
//! `NetworkManager` through a 0600 file in `$XDG_RUNTIME_DIR` that is removed
//! right after use.

pub mod backlight;
pub mod battery;
pub mod ddc;
pub mod exec;
pub mod net;
pub mod portal;
pub mod power_auto;
pub mod prefs;
pub mod uevent;
pub mod wifi;

use serde::Serialize;
use std::path::{Path, PathBuf};
use std::time::Duration;

pub use exec::{Runner, System};

/// Default deadline for a helper program.
pub const TIMEOUT: Duration = Duration::from_secs(5);
/// Deadline for a Wi-Fi scan or connection attempt.
pub const SLOW_TIMEOUT: Duration = Duration::from_secs(30);

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("could not run {program}: {source}")]
    Spawn {
        program: String,
        #[source]
        source: std::io::Error,
    },
    #[error("{program} took longer than {seconds}s and was stopped")]
    Timeout { program: String, seconds: u64 },
    #[error("{program} failed{}{}", code.map(|c| format!(" (exit {c})")).unwrap_or_default(), if stderr.is_empty() { String::new() } else { format!(": {stderr}") })]
    Failed {
        program: String,
        code: Option<i32>,
        stderr: String,
        /// What it printed before it failed: some programs say why there
        /// (`ddcutil --brief`'s `VCP 10 ERR`). Empty when unknown.
        stdout: String,
    },
    #[error("{0}")]
    Invalid(String),
    #[error("{path}: {source}")]
    Io {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error("{0}")]
    Unsupported(String),
}

/// Where status is read from. Tests point `root` at a temp dir.
#[derive(Debug, Clone)]
pub struct Host<R: Runner> {
    pub root: PathBuf,
    pub runner: R,
    /// `$XDG_STATE_HOME/simurvan`: small state the shell keeps (night light).
    pub state_dir: PathBuf,
    /// `$XDG_RUNTIME_DIR`: where short-lived secret files go. Only the
    /// commands that need it ask for it ([`Host::runtime_dir`]), so
    /// `sudo simurvan brightness 50` or `simurvan status` over SSH work
    /// without one.
    pub runtime_dir: Option<PathBuf>,
}

impl Host<System> {
    /// The real machine and the current user's directories.
    ///
    /// # Errors
    ///
    /// Fails when both `XDG_STATE_HOME` and `HOME` are unset.
    pub fn system() -> Result<Self, Error> {
        let home = std::env::var_os("HOME").map(PathBuf::from);
        let state_dir = std::env::var_os("XDG_STATE_HOME")
            .map(PathBuf::from)
            .filter(|p| p.is_absolute())
            .or_else(|| home.map(|h| h.join(".local/state")))
            .ok_or_else(|| Error::Invalid("neither XDG_STATE_HOME nor HOME is set".into()))?
            .join("simurvan");
        let runtime_dir = std::env::var_os("XDG_RUNTIME_DIR")
            .map(PathBuf::from)
            .filter(|p| p.is_absolute());
        // SIMURVAN_SYSFS_ROOT lets tests and screenshots point the battery
        // and backlight reads at a fake /sys tree. Only reads use it.
        let root = std::env::var_os("SIMURVAN_SYSFS_ROOT")
            .map(PathBuf::from)
            .filter(|p| p.is_absolute())
            .unwrap_or_else(|| PathBuf::from("/"));
        Ok(Self {
            root,
            runner: System,
            state_dir,
            runtime_dir,
        })
    }
}

impl Host<System> {
    /// The real machine for root's own work (the power-profile service and
    /// its setting, ADR 0261): `/` as it is, no person's directories. A
    /// system service has no `HOME`.
    pub fn machine() -> Self {
        Self {
            root: PathBuf::from("/"),
            runner: System,
            state_dir: PathBuf::from("/var/lib/simurvan"),
            runtime_dir: None,
        }
    }
}

impl<R: Runner> Host<R> {
    pub(crate) fn sys(&self, abs: &str) -> PathBuf {
        self.root.join(abs.trim_start_matches('/'))
    }

    /// `$XDG_RUNTIME_DIR`, for the commands that keep a short-lived file.
    ///
    /// # Errors
    ///
    /// Says it is not set (`sudo`, SSH, a root unit).
    pub fn runtime_dir(&self) -> Result<&std::path::Path, Error> {
        self.runtime_dir.as_deref().ok_or_else(|| {
            Error::Invalid(
                "XDG_RUNTIME_DIR is not set; run this from your desktop session, not with sudo"
                    .into(),
            )
        })
    }

    pub(crate) fn run(&self, program: &str, args: &[&str]) -> Result<String, Error> {
        self.runner.run(program, args, None, TIMEOUT)
    }
}

/// Everything the island shows, in one JSON object.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Status {
    pub wifi: Option<wifi::WifiStatus>,
    pub battery: Option<battery::Battery>,
    /// Screen brightness in percent, when the machine has a backlight.
    pub brightness: Option<u8>,
    /// `power-saver`, `balanced` or `performance`, when power-profiles-daemon runs.
    pub power_profile: Option<String>,
    /// Do not disturb, when mako runs.
    pub dnd: Option<bool>,
    pub night_light: bool,
    /// Automatic power profiles (ADR 0261), on a machine with a battery.
    pub power_auto: Option<power_auto::PowerAuto>,
}

/// The parts of [`Status`] that come from helper programs (`nmcli`,
/// `powerprofilesctl`). Each read starts processes, so a watch reads these
/// only when the bus says they changed (ADR 0332), never on a clock.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Helpers {
    pub wifi: Option<wifi::WifiStatus>,
    pub power_profile: Option<String>,
}

/// Read the helper-backed parts. Never fails; unreadable parts are `None`.
pub fn read_helpers<R: Runner>(host: &Host<R>) -> Helpers {
    Helpers {
        wifi: wifi::status(host).ok(),
        power_profile: prefs::power_profile(host).ok(),
    }
}

/// Combine fresh file-backed parts (battery, backlight, night light, do
/// not disturb: plain file reads, no processes) with the given
/// helper-backed parts.
pub fn read_with<R: Runner>(host: &Host<R>, helpers: &Helpers) -> Status {
    let battery = battery::read(host);
    Status {
        power_auto: battery.as_ref().map(|_| power_auto::read(host)),
        wifi: helpers.wifi.clone(),
        battery,
        brightness: backlight::read(host).map(backlight::Backlight::percent),
        power_profile: helpers.power_profile.clone(),
        dnd: prefs::dnd(host).ok(),
        night_light: prefs::night_light(host),
    }
}

/// Read everything. Never fails; unreadable parts are `None`.
pub fn read<R: Runner>(host: &Host<R>) -> Status {
    read_with(host, &read_helpers(host))
}

/// Write `bytes` to `path` atomically: a temp file in the same directory,
/// synced, renamed over the target, then the directory synced. On error the
/// temp file is removed.
pub(crate) fn write_atomic(path: &Path, bytes: &[u8]) -> Result<(), Error> {
    write_atomic_with(path, bytes, None)
}

/// [`write_atomic`] for a file other users must read (a machine setting the
/// panel shows): mode 0644 whatever the writer's umask.
pub(crate) fn write_atomic_readable(path: &Path, bytes: &[u8]) -> Result<(), Error> {
    write_atomic_with(path, bytes, Some(0o644))
}

fn write_atomic_with(path: &Path, bytes: &[u8], mode: Option<u32>) -> Result<(), Error> {
    use std::io::Write;
    use std::os::unix::fs::PermissionsExt;
    let io = |source| Error::Io {
        path: path.to_owned(),
        source,
    };
    let dir = path
        .parent()
        .ok_or_else(|| Error::Invalid(format!("{} has no parent", path.display())))?;
    std::fs::create_dir_all(dir).map_err(io)?;
    let (tmp_path, mut file) = tempfile_in(dir).map_err(io)?;
    let result = (|| {
        file.write_all(bytes)?;
        if let Some(m) = mode {
            file.set_permissions(std::fs::Permissions::from_mode(m))?;
        }
        file.sync_all()?;
        drop(file);
        std::fs::rename(&tmp_path, path)?;
        // Persist the rename itself, so a crash cannot bring the old file back.
        std::fs::File::open(dir)?.sync_all()
    })();
    if result.is_err() {
        // Never leave a half-written temp file behind.
        let _ = std::fs::remove_file(&tmp_path);
    }
    result.map_err(io)
}

fn tempfile_in(dir: &Path) -> std::io::Result<(PathBuf, std::fs::File)> {
    let pid = std::process::id();
    for n in 0..100u32 {
        let p = dir.join(format!(".simurvan-{pid}-{n}.tmp"));
        match std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&p)
        {
            Ok(f) => return Ok((p, f)),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
            Err(e) => return Err(e),
        }
    }
    Err(std::io::Error::other("no free temp file name"))
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::{Helpers, Host, read_with, write_atomic};
    use crate::exec::fake::Script;

    #[test]
    fn fast_reads_start_no_processes() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = Host {
            root: t.path().to_owned(),
            // No expected calls: any helper program would fail the test.
            runner: Script::default(),
            state_dir: t.path().join("s"),
            runtime_dir: Some(t.path().to_owned()),
        };
        // Do not disturb is a file of ours (ADR 0194): read on the fast
        // tick, so a change shows within it and starts nothing (ADR 0332).
        std::fs::create_dir_all(&h.state_dir).expect("state dir");
        std::fs::write(h.state_dir.join("dnd"), "on\n").expect("dnd file");
        let s = read_with(&h, &Helpers::default());
        assert_eq!(s.dnd, Some(true));
        // No battery: nothing to say about automatic power profiles.
        assert_eq!(s.power_auto, None);
        assert!(h.runner.seen.borrow().is_empty());
    }

    #[test]
    fn write_atomic_replaces_and_leaves_no_temp_files() {
        let t = tempfile::tempdir().expect("temp dir");
        let p = t.path().join("a/b/state");
        assert!(write_atomic(&p, b"one\n").is_ok());
        assert!(write_atomic(&p, b"two\n").is_ok());
        assert_eq!(std::fs::read_to_string(&p).ok().as_deref(), Some("two\n"));
        let names: Vec<_> = std::fs::read_dir(t.path().join("a/b"))
            .map(|d| d.filter_map(Result::ok).map(|e| e.file_name()).collect())
            .unwrap_or_default();
        assert_eq!(names.len(), 1, "temp files left: {names:?}");
    }

    #[test]
    fn write_atomic_cleans_up_when_rename_fails() {
        let t = tempfile::tempdir().expect("temp dir");
        // The target is a non-empty directory, so the rename must fail.
        let p = t.path().join("target");
        assert!(std::fs::create_dir_all(p.join("x")).is_ok());
        assert!(write_atomic(&p, b"x").is_err());
        let names: Vec<_> = std::fs::read_dir(t.path())
            .map(|d| d.filter_map(Result::ok).map(|e| e.file_name()).collect())
            .unwrap_or_default();
        assert_eq!(names, vec![std::ffi::OsString::from("target")]);
    }
}
