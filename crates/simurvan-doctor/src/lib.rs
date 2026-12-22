//! Read-only health checks.
//!
//! Every check reads the machine through a [`Host`], never through global
//! paths directly. Tests build a fake root in a temp dir; production uses
//! [`Host::system`]. Checks never modify anything, so `simurvan doctor` is
//! always safe to run, including from installers and CI.

use simurvan_config::{NotLoaded, Severity as ConfigSeverity};
use std::fmt;
use std::path::{Path, PathBuf};

mod arch_snapshot;
mod boot;
mod devices;
mod graphics;
mod hardware;
mod kernel;
mod layers;
mod repo_key;
mod state;
mod storage;
mod system_files;

/// How long one helper program a check runs may take before it is stopped:
/// doctor is safe to run anytime, so a hung file system or service is a
/// failed check, not a hung command (audit RX-CL-11).
pub(crate) const HELPER_LIMIT: std::time::Duration = std::time::Duration::from_secs(10);
/// Where checks look. `root` is prefixed to every absolute path read, and
/// `path_dirs` replaces `$PATH` for binary lookups.
#[derive(Debug, Clone)]
pub struct Host {
    pub root: PathBuf,
    pub path_dirs: Vec<PathBuf>,
    pub config_path: Option<PathBuf>,
    /// Under `sudo`, the person whose `config_path` root reads: it is read
    /// as theirs (`simurvan_config::load_owned`, audit RX-CL-1). `None`
    /// reads it with this process's own rights.
    pub config_owner: Option<u32>,
    /// The machine's processor architecture: which row of
    /// [`simurvan_system::Arch`]'s table its boot files, kernels, virtual
    /// machine and graphics devices are judged by (ADR 0130). The real
    /// machine's is the one this program was built for; a test says which
    /// machine its root plays.
    pub arch: simurvan_system::Arch,
}

impl Host {
    /// The real machine. Under `sudo`, the config checked is the invoking
    /// user's, not root's (`simurvan_config::caller_path`).
    pub fn system() -> Self {
        let path_dirs = std::env::var_os("PATH")
            .map(|p| std::env::split_paths(&p).collect())
            .unwrap_or_default();
        Self {
            root: PathBuf::from("/"),
            path_dirs,
            config_path: simurvan_config::caller_path(),
            config_owner: simurvan_config::caller_owner(),
            arch: simurvan_system::Arch::HOST,
        }
    }

    /// The machine the system crate's checks read: this root, its
    /// architecture, and real programs, each stopped after [`HELPER_LIMIT`]
    /// (audit RX-CL-11).
    pub(crate) fn machine(&self) -> simurvan_system::Machine<simurvan_system::Bounded> {
        simurvan_system::Machine {
            root: self.root.clone(),
            exec: simurvan_system::Bounded(HELPER_LIMIT),
            arch: self.arch,
        }
    }

    pub(crate) fn path(&self, abs: &str) -> PathBuf {
        self.root.join(abs.trim_start_matches('/'))
    }

    pub(crate) fn read(&self, abs: &str) -> Option<String> {
        std::fs::read_to_string(self.path(abs)).ok()
    }

    fn has_binary(&self, name: &str) -> bool {
        self.path_dirs.iter().any(|d| is_executable(&d.join(name)))
    }
}

#[cfg(unix)]
fn is_executable(p: &Path) -> bool {
    use std::os::unix::fs::PermissionsExt;
    p.metadata()
        .is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
}

#[cfg(not(unix))]
fn is_executable(p: &Path) -> bool {
    p.is_file()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Status {
    Pass,
    Warn,
    Fail,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CheckResult {
    pub id: &'static str,
    pub status: Status,
    pub summary: String,
    /// Lines under the summary, one fact each, when one line cannot say
    /// all of it (the hardware check's rows in effect, ADR 0068).
    pub details: Vec<String>,
    /// What to do about it. Empty for passing checks.
    pub hint: String,
}

/// The column a check's summary starts at in [`CheckResult`]'s text
/// (`[ ok ] `, the id in 14, a space): its detail lines line up under it.
const SUMMARY_COLUMN: usize = 22;

impl CheckResult {
    /// The same result with `details` under its summary.
    #[must_use]
    pub fn with_details(mut self, details: Vec<String>) -> Self {
        self.details = details;
        self
    }
}

impl fmt::Display for CheckResult {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let tag = match self.status {
            Status::Pass => " ok ",
            Status::Warn => "warn",
            Status::Fail => "FAIL",
        };
        write!(f, "[{tag}] {:<14} {}", self.id, self.summary)?;
        for d in &self.details {
            write!(f, "\n{:SUMMARY_COLUMN$}{d}", "")?;
        }
        if !self.hint.is_empty() {
            write!(f, "\n       {:<14} -> {}", "", self.hint)?;
        }
        Ok(())
    }
}

fn pass(id: &'static str, summary: impl Into<String>) -> CheckResult {
    CheckResult {
        id,
        status: Status::Pass,
        summary: summary.into(),
        details: Vec::new(),
        hint: String::new(),
    }
}

fn warn(id: &'static str, summary: impl Into<String>, hint: impl Into<String>) -> CheckResult {
    CheckResult {
        id,
        status: Status::Warn,
        summary: summary.into(),
        details: Vec::new(),
        hint: hint.into(),
    }
}

fn fail(id: &'static str, summary: impl Into<String>, hint: impl Into<String>) -> CheckResult {
    CheckResult {
        id,
        status: Status::Fail,
        summary: summary.into(),
        details: Vec::new(),
        hint: hint.into(),
    }
}

/// Seconds since the Unix epoch by the system clock; 0 when the clock
/// reads earlier than that.
fn now_unix() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

/// Run every check in a fixed order.
pub fn run_all(host: &Host) -> Vec<CheckResult> {
    vec![
        check_os(host),
        check_uefi(host),
        check_root_fs(host),
        check_rollback_layout(host),
        check_update(host),
        check_app_data(host),
        state::check(host),
        storage::check(host),
        boot::check(host),
        boot::admin_check(host),
        check_binary(
            host,
            "pacman",
            "pacman",
            Status::Fail,
            "Simurvan requires Arch Linux's pacman",
        ),
        check_binary(
            host,
            "snapper",
            "snapper",
            Status::Fail,
            "install it: sudo pacman -S snapper",
        ),
        check_binary(
            host,
            "hyprland",
            "Hyprland",
            Status::Warn,
            "install it: sudo pacman -S hyprland",
        ),
        check_binary(
            host,
            "quickshell",
            "quickshell",
            Status::Warn,
            "install it from the simurvan repo (phase 1)",
        ),
        check_config(host),
        check_apps(host),
        system_files::check(host, host.root == Path::new("/")),
        layers::check(host),
        graphics::check(host),
        devices::renderer(host),
        devices::video(host),
        devices::audio(host),
        devices::wifi(host),
        hardware::check(host),
        kernel::check(host),
        repo_key::check(host, now_unix()),
        arch_snapshot::check(host, i64::try_from(now_unix() / 86_400).unwrap_or(0)),
        check_firmware(host),
    ]
}

/// Firmware updates (ADR 0221, ADR 0068 decision 5): fwupd is there, and
/// until the person says yes nothing asks the LVFS. Off is not a fault:
/// it is said, with how to turn them on.
fn check_firmware(host: &Host) -> CheckResult {
    use simurvan_system::firmware::{self as fw, Consent};
    if !host.has_binary("fwupdmgr") {
        return warn(
            "firmware",
            "fwupd is not installed: firmware versions cannot be read or updated",
            "install it: sudo pacman -S fwupd",
        );
    }
    let timer_on = host
        .path(&format!(
            "/etc/systemd/system/timers.target.wants/{}",
            fw::REFRESH_TIMER
        ))
        .exists();
    match fw::read_consent(&host.root) {
        Consent::Yes => pass(
            "firmware",
            "firmware updates are on: the LVFS is asked for new firmware about once a day",
        ),
        _ if timer_on => warn(
            "firmware",
            format!(
                "firmware updates were not turned on, yet {} is enabled and asks the LVFS",
                fw::REFRESH_TIMER
            ),
            "stop it: pkexec simurvan firmware consent off",
        ),
        _ => CheckResult {
            hint: "to turn them on: Firmware in the Simurvan menu, or pkexec simurvan firmware consent on".into(),
            ..pass(
                "firmware",
                "firmware updates are off: nothing is asked of the LVFS until you say yes",
            )
        },
    }
}

/// The worst status in a report; drives the process exit code.
pub fn overall(results: &[CheckResult]) -> Status {
    results
        .iter()
        .map(|r| r.status)
        .max()
        .unwrap_or(Status::Pass)
}

/// The desktop's default apps (ADR 0028, the apps section): terminal,
/// launcher, files, browser, editor. A missing one only warns: its key does
/// nothing until it is installed. Chromium is not on the ISO: until
/// simurvan-apps-online installs it on the first boot with internet, its
/// absence is a note, not a warning.
const APPS: [(&str, &str); 5] = [
    ("foot", "foot"),
    ("fuzzel", "fuzzel"),
    ("nautilus", "nautilus"),
    ("chromium", "chromium"),
    ("nvim", "neovim"),
];

/// The apps that come from the network after install.
const ONLINE_APPS: [&str; 1] = ["chromium"];

fn check_apps(host: &Host) -> CheckResult {
    let (pending, missing): (Vec<&str>, Vec<&str>) = APPS
        .iter()
        .filter(|(bin, _)| !host.has_binary(bin))
        .map(|(_, pkg)| *pkg)
        .partition(|pkg| ONLINE_APPS.contains(pkg));
    let note = if pending.is_empty() {
        String::new()
    } else {
        format!(
            "; pending: {} (installs on the first boot with internet, simurvan-apps-online)",
            pending.join(", ")
        )
    };
    if missing.is_empty() {
        pass(
            "apps",
            if pending.is_empty() {
                "terminal, launcher, files, browser and editor are installed".to_string()
            } else {
                format!("terminal, launcher, files and editor are installed{note}")
            },
        )
    } else {
        warn(
            "apps",
            format!("not installed: {}{note}", missing.join(", ")),
            format!("install them: sudo pacman -S {}", missing.join(" ")),
        )
    }
}

/// Parse `/etc/os-release` into its `ID` and `ID_LIKE` values.
fn os_ids(text: &str) -> (Option<String>, Vec<String>) {
    let mut id = None;
    let mut like = Vec::new();
    for line in text.lines() {
        let Some((k, v)) = line.split_once('=') else {
            continue;
        };
        let v = v.trim().trim_matches('"').trim_matches('\'');
        match k.trim() {
            "ID" => id = Some(v.to_string()),
            "ID_LIKE" => like = v.split_whitespace().map(str::to_string).collect(),
            _ => {}
        }
    }
    (id, like)
}

fn check_os(host: &Host) -> CheckResult {
    let Some(text) = host.read("/etc/os-release") else {
        return fail(
            "os",
            "cannot read /etc/os-release",
            "is this a Linux system?",
        );
    };
    match os_ids(&text) {
        (Some(id), _) if id == "arch" => pass("os", "Arch Linux"),
        // Simurvan's live ISO calls itself Simurvan on top of Arch (ADR 0026).
        (Some(id), like) if id == "simurvan" && like.iter().any(|l| l == "arch") => {
            pass("os", "Simurvan (Arch Linux)")
        }
        (Some(id), like) if like.iter().any(|l| l == "arch") => warn(
            "os",
            format!("Arch-based ({id})"),
            "only plain Arch Linux is tested; derivatives may differ",
        ),
        (id, _) => fail(
            "os",
            format!("not Arch Linux ({})", id.as_deref().unwrap_or("unknown")),
            "Simurvan installs on Arch Linux only",
        ),
    }
}

fn check_uefi(host: &Host) -> CheckResult {
    if host.path("/sys/firmware/efi").is_dir() {
        pass("uefi", "booted in UEFI mode")
    } else {
        fail(
            "uefi",
            "not booted in UEFI mode",
            "enable UEFI in firmware settings; legacy BIOS is not supported",
        )
    }
}

/// What is mounted at `/`, from a `/proc/self/mounts` table.
pub(crate) struct RootMount<'a> {
    pub(crate) source: &'a str,
    pub(crate) fstype: &'a str,
}

/// The mount at `/` from a mounts table. The last matching line wins, as
/// in the kernel's view: with something mounted over `/` (live and rescue
/// setups), every check must judge the same, visible, filesystem.
pub(crate) fn root_mount(mounts: &str) -> Option<RootMount<'_>> {
    mounts.lines().rev().find_map(|l| {
        let mut f = l.split_whitespace();
        let source = f.next()?;
        let mnt = f.next()?;
        let fstype = f.next()?;
        (mnt == "/").then_some(RootMount { source, fstype })
    })
}

/// Find the filesystem type mounted at `/` from a mounts table.
fn root_fstype(mounts: &str) -> Option<String> {
    root_mount(mounts).map(|m| m.fstype.to_string())
}

fn check_root_fs(host: &Host) -> CheckResult {
    let Some(mounts) = host
        .read("/proc/self/mounts")
        .or_else(|| host.read("/proc/mounts"))
    else {
        return fail(
            "root-fs",
            "cannot read the mount table",
            "is /proc mounted?",
        );
    };
    match root_fstype(&mounts).as_deref() {
        Some("btrfs") => pass("root-fs", "/ is btrfs"),
        Some(other) => fail(
            "root-fs",
            format!("/ is {other}, not btrfs"),
            "snapshots and rollback need a btrfs root; reinstall with btrfs",
        ),
        None => fail(
            "root-fs",
            "no filesystem mounted at /",
            "check /proc/self/mounts",
        ),
    }
}

/// `simurvan update` and `simurvan rollback` need `@` at `/` and the separate
/// `@snapshots` at `/.snapshots`, mounted by name (see simurvan-system's
/// layout module). Only checked on a btrfs root; `root-fs` covers the rest.
fn check_rollback_layout(host: &Host) -> CheckResult {
    let mounts = host
        .read("/proc/self/mounts")
        .or_else(|| host.read("/proc/mounts"))
        .unwrap_or_default();
    if root_fstype(&mounts).as_deref() != Some("btrfs") {
        return warn("rollback", "not checked: / is not btrfs", "see root-fs");
    }
    let m = host.machine();
    match simurvan_system::layout::check(&m) {
        Ok(l) => pass(
            "rollback",
            format!(
                "@ and @snapshots on {}: updates and rollback are safe",
                l.device
            ),
        ),
        Err(e) => fail(
            "rollback",
            e.to_string(),
            "simurvan update and rollback refuse to run until this is fixed (the ISO installer sets it up)",
        ),
    }
}

/// The update journal: an update cut off by a crash must be finished
/// before anything else changes the system; the snapper filter must exist
/// or updates refuse to run.
fn check_update(host: &Host) -> CheckResult {
    use simurvan_system::journal;
    let m = host.machine();
    match journal::read(&m) {
        Err(e) => {
            return fail(
                "update",
                format!("the update journal is unreadable: {e}"),
                format!(
                    "check `simurvan rollback --list`, then remove {}",
                    journal::PATH
                ),
            );
        }
        Ok(Some(j)) if !j.phase.is_finished() => {
            return fail(
                "update",
                format!("an update was cut off ({})", j.phase),
                "sudo simurvan update --recover",
            );
        }
        Ok(_) => {}
    }
    if !journal::filter_installed(&m) {
        return fail(
            "update",
            format!("{} is missing", journal::FILTER),
            "simurvan update refuses to run without it: reinstall the package (sudo pacman -S simurvan)",
        );
    }
    pass("update", "no unfinished update; snapper filter in place")
}

/// App and service data a rollback left in its kept root (ADR 0260): it
/// moves to the restored system as the machine shuts down, or at its first
/// boot after a power cut; every kept root whose data still waits is said,
/// each with the one command that brings it in. A record only root can
/// read (`/.snapshots`) is left to `sudo simurvan doctor`; the last move's
/// report is readable by everyone.
fn check_app_data(host: &Host) -> CheckResult {
    use simurvan_system::appdata;
    let m = host.machine();
    let waiting = match appdata::pending(&m) {
        Ok(w) => w,
        // `/.snapshots` is root's: `sudo simurvan doctor` reads it.
        Err(simurvan_system::Error::Io { source, .. })
            if source.kind() == std::io::ErrorKind::PermissionDenied =>
        {
            appdata::Waiting::default()
        }
        Err(e) => {
            return warn(
                "app-data",
                format!("the records of rollbacks' app data cannot be read: {e}"),
                format!(
                    "check `sudo simurvan rollback --list` and the kept roots, then fix {}",
                    appdata::CARRY_DIR
                ),
            );
        }
    };
    if let Some(row) = app_data_waiting(&waiting, &appdata::this_boot(&m)) {
        return row;
    }
    app_data_report(&m)
}

/// The `app-data` row for the carry records waiting, worst first: one that
/// cannot be read, kept roots whose data stays there, then those asked
/// for or due at this shutdown. `None` when no record waits.
fn app_data_waiting(
    waiting: &simurvan_system::appdata::Waiting,
    this_boot: &str,
) -> Option<CheckResult> {
    if !waiting.unreadable.is_empty() {
        return Some(
            warn(
                "app-data",
                "the record of a rollback's app data cannot be read",
                "check `sudo simurvan rollback --list` and the kept roots, then remove the record and run `sudo simurvan rollback --bring-back @.broken-<id>`",
            )
            .with_details(waiting.unreadable.clone()),
        );
    }
    let (asked, rest): (Vec<_>, Vec<_>) = waiting.records.iter().partition(|c| c.asked);
    let (due, stays): (Vec<_>, Vec<_>) = rest.into_iter().partition(|c| c.boot == this_boot);
    let names = |cs: &[&simurvan_system::appdata::Carry]| {
        cs.iter().map(|c| c.kept()).collect::<Vec<_>>().join(", ")
    };
    if !stays.is_empty() {
        return Some(
            warn(
                "app-data",
                format!(
                    "app and service data written before a rollback is still only in {}",
                    names(&stays)
                ),
                BRING_EACH,
            )
            .with_details(
                stays
                    .iter()
                    .map(|c| format!("sudo simurvan rollback --bring-back {}", c.kept()))
                    .collect(),
            ),
        );
    }
    if !asked.is_empty() {
        return Some(warn(
            "app-data",
            format!(
                "app and service data in {} moves in at the next boot",
                names(&asked)
            ),
            "restart",
        ));
    }
    due.first().map(|c| {
        pass(
            "app-data",
            format!(
                "app and service data moves to snapshot {} as this computer shuts down",
                c.number
            ),
        )
    })
}

/// What `doctor` says to do for a kept root whose data still waits; the
/// commands are its detail lines.
const BRING_EACH: &str = "run the line below for each kept root, then restart: it moves in before any service starts, and what this system wrote in the same places is kept beside it";

/// The `left=` lines of a carry report, each with the kept root (`from=`)
/// of the part it is in.
fn report_left(report: &[(String, String)]) -> Vec<(String, String)> {
    let mut from = String::new();
    let mut out = Vec::new();
    for (k, v) in report {
        match k.as_str() {
            "from" => from.clone_from(v),
            "left" => out.push((from.clone(), v.clone())),
            _ => {}
        }
    }
    out
}

/// The `app-data` row from the last carry's report (readable by everyone).
fn app_data_report<E: simurvan_system::Exec>(m: &simurvan_system::Machine<E>) -> CheckResult {
    let report = simurvan_system::appdata::read_report(m);
    let lines = |key: &str| -> Vec<String> {
        report
            .iter()
            .filter(|(k, _)| k == key)
            .map(|(_, v)| v.clone())
            .collect()
    };
    let left = report_left(&report);
    if !left.is_empty() {
        // One part per kept root: its lines are together.
        let mut roots: Vec<&str> = left.iter().map(|(from, _)| from.as_str()).collect();
        roots.dedup();
        let mut details: Vec<String> = left.iter().map(|(_, l)| l.clone()).collect();
        details.extend(
            roots
                .iter()
                .map(|r| format!("sudo simurvan rollback --bring-back {r}")),
        );
        return warn(
            "app-data",
            format!(
                "{} data places are still only in {}",
                left.len(),
                roots.join(", ")
            ),
            BRING_EACH,
        )
        .with_details(details);
    }
    let newer: Vec<String> = lines("newer")
        .iter()
        .filter_map(|l| {
            let f: Vec<&str> = l.split(' ').collect();
            match f.as_slice() {
                [unit, package, wrote, "-"] => Some(format!(
                    "{unit}: last written by {package} {wrote}, which this system does not have"
                )),
                [unit, package, wrote, has] => Some(format!(
                    "{unit}: last written by {package} {wrote}; this system has {has}"
                )),
                _ => None,
            }
        })
        .collect();
    if !newer.is_empty() {
        return warn(
            "app-data",
            "data a newer app version wrote may not open with the version this system has",
            "sudo simurvan update brings the newer versions back",
        )
        .with_details(newer);
    }
    let aside: Vec<String> = lines("aside")
        .iter()
        .filter_map(|l| l.split_once(' '))
        .map(|(u, a)| format!("{u}: what this system wrote there is kept as {a}"))
        .collect();
    pass(
        "app-data",
        "app and service data stays out of rollbacks and undone updates",
    )
    .with_details(aside)
}

fn check_binary(
    host: &Host,
    id: &'static str,
    bin: &str,
    missing: Status,
    hint: &str,
) -> CheckResult {
    if host.has_binary(bin) {
        pass(id, format!("{bin} found"))
    } else {
        CheckResult {
            id,
            status: missing,
            summary: format!("{bin} not found"),
            details: Vec::new(),
            hint: hint.to_string(),
        }
    }
}

fn check_config(host: &Host) -> CheckResult {
    let Some(path) = &host.config_path else {
        return warn("config", "no config location ($HOME unset)", "set $HOME");
    };
    let missing = || {
        warn(
            "config",
            format!("{} does not exist", path.display()),
            "create it: simurvan config init",
        )
    };
    match simurvan_config::load_for(path, host.config_owner) {
        Ok(None) => missing(),
        Ok(Some(l)) if l.warnings.is_empty() => {
            pass("config", format!("{} is valid", path.display()))
        }
        Ok(Some(l)) => warn(
            "config",
            format!(
                "{} is valid with {} warning(s)",
                path.display(),
                l.warnings.len()
            ),
            "see: simurvan config check",
        ),
        Err(NotLoaded::Config(simurvan_config::ConfigError::Invalid { diagnostics, .. })) => fail(
            "config",
            format!(
                "{} has {} error(s)",
                path.display(),
                diagnostics
                    .iter()
                    .filter(|d| d.severity == ConfigSeverity::Error)
                    .count()
            ),
            "see: simurvan config check",
        ),
        // toml's own message quotes the line it stopped at over several
        // lines; a row of the report is one line (audit RX-CL-1).
        Err(NotLoaded::Config(simurvan_config::ConfigError::Parse { .. })) => fail(
            "config",
            format!("{} is not valid system.toml", path.display()),
            "see: simurvan config check",
        ),
        Err(NotLoaded::Config(e)) => fail("config", e.to_string(), "see: simurvan config check"),
        Err(NotLoaded::Refused(e)) => fail(
            "config",
            e.to_string(),
            "run `simurvan config check` without sudo",
        ),
    }
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir cannot be made"
    )]
    use super::*;

    /// Audit RX-CL-11: a helper a check runs that hangs (a failing ESP's
    /// file system, a stuck service) stopped doctor for ever; it is now
    /// stopped at [`HELPER_LIMIT`] and the check goes on.
    #[test]
    fn a_hung_helper_does_not_hang_doctor() {
        use simurvan_system::Exec as _;
        let host = Host {
            root: PathBuf::from("/"),
            path_dirs: Vec::new(),
            config_path: None,
            config_owner: None,
            arch: simurvan_system::Arch::HOST,
        };
        let start = std::time::Instant::now();
        let r = host.machine().exec.output("sleep", &["60"]);
        assert!(r.is_err(), "{r:?}");
        assert!(
            start.elapsed() < HELPER_LIMIT + std::time::Duration::from_secs(5),
            "{:?}",
            start.elapsed()
        );
    }

    fn firmware_host(dir: &Path, with_fwupd: bool) -> Host {
        let bin = dir.join("bin");
        let _ = std::fs::create_dir_all(&bin);
        if with_fwupd {
            let f = bin.join("fwupdmgr");
            let _ = std::fs::write(&f, "#!/bin/sh\n");
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                let _ = std::fs::set_permissions(&f, std::fs::Permissions::from_mode(0o755));
            }
        }
        Host {
            root: dir.to_owned(),
            path_dirs: vec![bin],
            config_path: None,
            config_owner: None,
            arch: simurvan_system::Arch::HOST,
        }
    }

    /// ADR 0221: until the person says yes, doctor says firmware updates
    /// are off and how to turn them on; that is not a warning.
    #[test]
    fn firmware_updates_off_are_said_with_how_to_turn_them_on() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = check_firmware(&firmware_host(t.path(), true));
        assert_eq!(r.status, Status::Pass);
        assert!(r.summary.contains("firmware updates are off"), "{r}");
        assert!(
            r.hint.contains("pkexec simurvan firmware consent on"),
            "{r}"
        );
        let c = t.path().join("etc/simurvan");
        std::fs::create_dir_all(&c).expect("dir");
        std::fs::write(c.join("firmware-consent"), "yes\n").expect("write");
        let r = check_firmware(&firmware_host(t.path(), true));
        assert_eq!(r.status, Status::Pass);
        assert!(r.summary.contains("on") && r.hint.is_empty(), "{r}");
    }

    #[test]
    fn firmware_without_fwupd_or_with_a_timer_not_agreed_to_warns() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = check_firmware(&firmware_host(t.path(), false));
        assert_eq!(r.status, Status::Warn);
        assert!(r.hint.contains("pacman -S fwupd"), "{r}");
        let w = t.path().join("etc/systemd/system/timers.target.wants");
        std::fs::create_dir_all(&w).expect("dir");
        std::fs::write(w.join("fwupd-refresh.timer"), "").expect("write");
        let r = check_firmware(&firmware_host(t.path(), true));
        assert_eq!(r.status, Status::Warn);
        assert!(r.hint.contains("consent off"), "{r}");
    }

    #[test]
    fn os_release_parsing() {
        let (id, like) = os_ids("NAME=\"Arch Derived\"\nID=archderived\nID_LIKE=\"arch\"\n");
        assert_eq!(id.as_deref(), Some("archderived"));
        assert_eq!(like, vec!["arch"]);
    }

    #[test]
    fn root_fstype_last_wins() {
        let m = "rootfs / rootfs rw 0 0\n/dev/nvme0n1p2 / btrfs rw,subvol=/@ 0 0\nproc /proc proc rw 0 0\n";
        assert_eq!(root_fstype(m).as_deref(), Some("btrfs"));
        assert_eq!(root_fstype("proc /proc proc rw 0 0\n"), None);
    }
}
