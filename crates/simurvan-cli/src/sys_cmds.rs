//! `simurvan update`, `simurvan rollback` and `simurvan boot backup`.
//!
//! Lines on stderr go through `tell!`, never `eprintln!`: the update's and
//! the recovery's report must not panic on a terminal that is gone (audit
//! RX-SY-13, ADR 0154).

use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE};
use simurvan_system::{Error, Machine, appdata, boot, rollback as rb, snapper, update as up};
use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

pub(crate) fn fail(e: &Error) -> ExitCode {
    tell!("error: {e}");
    ExitCode::from(exit_code(e))
}

/// The exit code for a system error (docs/CLI.md): usage for how the
/// command was called (a wrong argument, not root); failed for a refusal
/// by the machine's state (another update or pacman running, a layout
/// Simurvan cannot work on, no room), which changes nothing and is not the
/// caller's syntax (audit RC-15), and for a run that went wrong, including
/// one whose way back did not finish (audit SYS-08).
fn exit_code(e: &Error) -> u8 {
    match e {
        Error::Invalid(_) | Error::NotRoot => EXIT_USAGE,
        Error::Io { .. } | Error::Spawn { .. } => EXIT_IO,
        Error::Busy(_)
        | Error::Offline(_)
        | Error::Layout(_)
        | Error::NoSpace(_)
        | Error::Failed { .. }
        | Error::NotPutBack(_) => EXIT_FAILED,
    }
}

/// What `simurvan update` takes from system.toml.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Settings {
    /// `update.snapshot_before_update`.
    snapshot: bool,
    /// `update.keep_snapshots`; `None` keeps the limit snapper has.
    keep: Option<u32>,
}

impl Settings {
    /// For a file that is there and cannot be used, and for root's services
    /// with no machine file: a snapshot before the update, and the
    /// snapshots the machine keeps now, none deleted beyond its limit
    /// (ADR 0096).
    const SAFE: Self = Self {
        snapshot: true,
        keep: None,
    };

    fn of(u: &simurvan_config::Update) -> Self {
        Self {
            snapshot: u.snapshot_before_update,
            keep: Some(u.keep_snapshots),
        }
    }
}

/// The one system.toml an update obeys (ADR 0096).
#[derive(Debug, PartialEq, Eq)]
enum Source {
    /// `--file`: the caller named it; read as it is, and a file that does
    /// not load stops the update.
    Named(PathBuf),
    /// Under sudo: the invoking person's, which must be theirs ([`owned`]).
    Person { path: PathBuf, uid: u32 },
    /// Root with no person behind it (root's services: hardware-later,
    /// apps-online, the display fallback): the machine's own file, owned
    /// by root (`uid` 0). No person's file is ever read.
    Machine { path: PathBuf, uid: u32 },
    /// Not root and no sudo: the caller's own, read with their own rights.
    Own(Option<PathBuf>),
}

fn source(
    file: Option<PathBuf>,
    sudo_user: Option<&str>,
    passwd: &str,
    root: bool,
    own: Option<PathBuf>,
    machine: &Path,
) -> Source {
    if let Some(f) = file {
        return Source::Named(f);
    }
    let person = sudo_user.filter(|u| *u != "root").and_then(|u| {
        Some(Source::Person {
            path: simurvan_config::sudo_user_path(Some(u), passwd)?,
            uid: simurvan_config::uid_of(passwd, u)?,
        })
    });
    match person {
        Some(p) => p,
        None if root => Source::Machine {
            path: machine.to_path_buf(),
            uid: 0,
        },
        None => Source::Own(own),
    }
}

/// Update settings from system.toml, or the defaults when there is none.
/// Whether `simurvan update --file F` would get its settings, said as
/// the update itself says it; nothing runs (`update --channel` checks this
/// before it switches, ADR 0374).
///
/// # Errors
///
/// The exit code the update would stop with.
pub fn check_settings(file: Option<PathBuf>) -> Result<(), ExitCode> {
    settings(file).map(|_| ())
}

fn settings(file: Option<PathBuf>) -> Result<Settings, ExitCode> {
    let sudo_user = std::env::var("SUDO_USER").ok();
    let passwd = simurvan_config::passwd_for(sudo_user.as_deref());
    if let Some(u) = sudo_user.as_deref().filter(|u| *u != "root")
        && simurvan_config::uid_of(&passwd, u).is_none()
    {
        tell!(
            "warning: no account named {u} (SUDO_USER) was found, so their system.toml is not read"
        );
    }
    let src = source(
        file,
        sudo_user.as_deref(),
        &passwd,
        Machine::system().is_root(),
        simurvan_config::default_path(),
        Path::new(simurvan_config::MACHINE_PATH),
    );
    let (s, warnings) = settings_for(src)?;
    for w in warnings {
        tell!("warning: {w}");
    }
    Ok(s)
}

/// The settings `src` gives, and what to warn about. Only `--file` and the
/// caller's own file (read with the caller's rights) can stop the update;
/// a person's file read by root, or the machine's, that cannot be used is
/// a warning and [`Settings::SAFE`], so no one's file blocks root's repairs.
fn settings_for(src: Source) -> Result<(Settings, Vec<String>), ExitCode> {
    let defaults = Settings::of(&simurvan_config::Update::default());
    match src {
        Source::Named(path) | Source::Own(Some(path)) if path.exists() => {
            match simurvan_config::load(&path) {
                Ok(l) => Ok((Settings::of(&l.config.update), Vec::new())),
                Err(e) => {
                    tell!("error: {e}");
                    tell!("       fix it (`simurvan config check`) before updating");
                    // A file that does not validate is a failed check
                    // (docs/CLI.md exit 1), not how the command was
                    // called (audit RX-CL-5).
                    Err(ExitCode::from(EXIT_FAILED))
                }
            }
        }
        // The file the caller named and is not there (a typo in `--file`)
        // stops the update: only the caller's own default file may be
        // absent (audit RX-CL-4).
        Source::Named(path) => {
            let why = std::fs::metadata(&path)
                .err()
                .map_or_else(|| "not a file".to_string(), |e| e.to_string());
            tell!("error: could not read {}: {why}", path.display());
            Err(ExitCode::from(EXIT_IO))
        }
        Source::Own(_) => Ok((defaults, Vec::new())),
        Source::Person { path, uid } => Ok(owned(&path, uid, defaults)),
        Source::Machine { path, uid } => Ok(owned(&path, uid, Settings::SAFE)),
    }
}

/// A file read for an account other than the reader's own: through
/// [`simurvan_config::load_owned`], `missing` when there is none, and
/// [`Settings::SAFE`] with a warning that quotes nothing of the file when
/// it cannot be used.
fn owned(path: &Path, uid: u32, missing: Settings) -> (Settings, Vec<String>) {
    match simurvan_config::load_owned(path, uid) {
        Ok(Some(l)) => (Settings::of(&l.config.update), Vec::new()),
        Ok(None) => (missing, Vec::new()),
        Err(e) => (
            Settings::SAFE,
            vec![format!(
                "{e}; updating with a snapshot first and the snapshots this machine keeps now (`simurvan config check` as its owner says what is wrong)"
            )],
        ),
    }
}

/// Tells the owner what a protected update did: the snapshot pair, state
/// changes, kernels held back, warnings and how to go back. Kept apart from
/// `update` so each outcome's report reads on its own.
/// What a kept update brought, as `up::Outcome::Updated` holds it: the
/// report takes the fields, so no other outcome can reach it (audit
/// RX-CL-16).
struct Updated {
    pre: u32,
    post: u32,
    reboot: bool,
    warnings: Vec<String>,
    state: Vec<String>,
    skipped: Vec<String>,
    held: Vec<simurvan_system::dkms::Gap>,
}

fn report_updated(updated: Updated) -> ExitCode {
    let Updated {
        pre,
        post,
        reboot,
        warnings,
        state,
        skipped,
        held,
    } = updated;
    say!("Updated. Snapshots {pre} (before) and {post} (after).");
    for s in state {
        say!("State: {s}");
    }
    for g in &held {
        say!(
            "Held back: {} {} and its headers, because {}. Everything else is updated, and this computer keeps the {} it has. {}",
            g.kernel.pkgbase,
            g.kernel.release,
            g.text(),
            g.kernel.pkgbase,
            held_todo(g)
        );
    }
    for w in warnings {
        tell!("warning: {w}");
    }
    if reboot {
        say!("The kernel or its settings changed: reboot when convenient.");
    }
    say!("Changed your mind? `sudo simurvan rollback {pre}` and reboot.");
    simurvan_system::progress::finish(reboot);
    skipped_exit(&skipped)
}

/// `simurvan update --retry-pending`, at boot (simurvan-state-retry.service):
/// the state facts an earlier update skipped, as `--state-only` brings
/// them, once a skipped fact's wait since its last failure is over, so
/// one that fails at every boot does not take a snapshot pair and an
/// initramfs build from every boot (ADR 0131).
pub fn retry_pending(file: Option<PathBuf>) -> ExitCode {
    if !simurvan_system::pending::due(&Machine::system(), simurvan_system::now_unix()) {
        say!("No skipped state fact is due to be tried again.");
        simurvan_system::progress::finish(false);
        return ExitCode::SUCCESS;
    }
    update(false, true, file, Vec::new(), true)
}

/// Whether `simurvan update` ended with its change in place: a success,
/// or [`crate::EXIT_SKIPPED`], kept with a fact that is not critical
/// skipped (ADR 0131). A critical fact (the display fallback, a hardware
/// row's) is then true.
pub fn kept(code: ExitCode) -> bool {
    code == ExitCode::SUCCESS || code == ExitCode::from(crate::EXIT_SKIPPED)
}

/// Say the state facts an update skipped (ADR 0131); the exit is
/// [`crate::EXIT_SKIPPED`] when there are any, success otherwise.
fn skipped_exit(skipped: &[String]) -> ExitCode {
    if skipped.is_empty() {
        return ExitCode::SUCCESS;
    }
    tell!(
        "{} item(s) could not be brought up to date and were left as they were; none of them stops the next boot, and each is tried again at the next update and boot (simurvan state names them):",
        skipped.len()
    );
    for s in skipped {
        tell!("  skipped: {s}");
    }
    ExitCode::from(crate::EXIT_SKIPPED)
}

/// `simurvan update --dry-run --json` (ADR 0210): the upgrades for the
/// Updates panel; errors as a plain dry run gives them.
pub fn update_json(file: Option<PathBuf>) -> ExitCode {
    let cfg = match settings(file) {
        Ok(c) => c,
        Err(c) => return c,
    };
    let opts = up::Options {
        dry_run: true,
        yes: false,
        snapshot: cfg.snapshot,
        keep_snapshots: cfg.keep,
        add: Vec::new(),
        state_only: false,
    };
    let list = match up::run(&Machine::system(), &opts) {
        Ok(up::Outcome::Pending(list)) => list,
        Ok(_) => Vec::new(),
        Err(e) => return fail(&e),
    };
    let sizes = up::sizes(&Machine::system(), &list);
    crate::emit(&pending_json(&list, &sizes)).map_or_else(|c| c, |()| ExitCode::SUCCESS)
}

/// `simurvan update --status` (ADR 0368): whether an update runs, from
/// its live lock owner; no root.
pub fn update_status() -> ExitCode {
    let s = up::status(&Machine::system());
    crate::emit(&format!("{}\n", up::status_json(&s))).map_or_else(|c| c, |()| ExitCode::SUCCESS)
}

pub fn update(
    dry_run: bool,
    yes: bool,
    file: Option<PathBuf>,
    add: Vec<String>,
    state_only: bool,
) -> ExitCode {
    let cfg = match settings(file) {
        Ok(c) => c,
        Err(c) => return c,
    };
    let opts = up::Options {
        dry_run,
        yes,
        snapshot: cfg.snapshot,
        keep_snapshots: cfg.keep,
        add,
        state_only,
    };
    let m = Machine::system();
    match up::run(&m, &opts) {
        Ok(up::Outcome::Pending(list)) => {
            // What a dry run gives: its output is the product.
            let mut text = format!("{} package(s) would be upgraded:\n", list.len());
            for l in list {
                let _ = writeln!(text, "  {l}");
            }
            crate::emit(&text).map_or_else(|c| c, |()| ExitCode::SUCCESS)
        }
        Ok(up::Outcome::UpToDate) => {
            say!("Everything is up to date.");
            // Every run the panel watches ends with its own done line
            // (review on #397): nothing changed, nothing to restart.
            simurvan_system::progress::finish(false);
            ExitCode::SUCCESS
        }
        Ok(up::Outcome::Unchanged {
            pacman_code,
            warnings,
            skipped,
            ..
        }) => {
            for w in warnings {
                tell!("warning: {w}");
            }
            if pacman_code == 0 {
                say!("Nothing was changed.");
                simurvan_system::progress::finish(false);
                skipped_exit(&skipped)
            } else {
                tell!("pacman stopped (exit {pacman_code}) before changing anything.");
                ExitCode::from(EXIT_FAILED)
            }
        }
        Ok(up::Outcome::Updated {
            pre,
            post,
            reboot,
            warnings,
            state,
            skipped,
            held,
        }) => report_updated(Updated {
            pre,
            post,
            reboot,
            warnings,
            state,
            skipped,
            held,
        }),
        Ok(up::Outcome::UpdatedUnprotected { reboot, problems }) => {
            report_unprotected(reboot, &problems)
        }
        Ok(up::Outcome::Undone {
            pre,
            reasons,
            held,
            warnings,
            ..
        }) => {
            tell!("The update was undone; your system is as it was (snapshot {pre}).\n{DATA_KEPT}");
            for r in reasons {
                tell!("  because: {r}");
            }
            for g in &held {
                tell!(
                    "  held back: {} {}, because {}. {}",
                    g.kernel.pkgbase,
                    g.kernel.release,
                    g.text(),
                    held_todo(g)
                );
            }
            for w in warnings {
                tell!("warning: {w}");
            }
            ExitCode::from(EXIT_FAILED)
        }
        Err(e) => fail(&e),
    }
}

/// An update made without snapshots, as `simurvan update` says it.
fn report_unprotected(reboot: bool, problems: &[String]) -> ExitCode {
    say!("Updated without snapshots (update.snapshot_before_update is off).");
    for p in problems {
        tell!("problem: {p}");
    }
    if reboot {
        say!("The kernel was updated: reboot when convenient.");
    }
    simurvan_system::progress::finish(reboot);
    if problems.is_empty() {
        ExitCode::SUCCESS
    } else {
        ExitCode::from(EXIT_FAILED)
    }
}

/// What clears a kernel held back for a module that did not build (ADR
/// 0073).
fn held_todo(g: &simurvan_system::dkms::Gap) -> String {
    let todo = g.held_action();
    let mut t = todo.chars();
    t.next()
        .map(|c| c.to_uppercase().chain(t).collect::<String>() + ".")
        .unwrap_or_default()
}

pub fn recover(reboot_if_needed: bool) -> ExitCode {
    let m = Machine::system();
    let rec = match up::recover(&m) {
        Ok(r) => r,
        Err(e) => return fail(&e),
    };
    match &rec.rollback {
        Some(rb::Resumed::Finished { number, kept_as }) => {
            say!(
                "A rollback to snapshot {number} was cut off after the roots were swapped; finished it: snapshot {number} is your system (the one before is kept as {kept_as})."
            );
        }
        Some(rb::Resumed::Cancelled { number }) => {
            say!(
                "A rollback to snapshot {number} was cut off before it changed your system; took it back. Run `sudo simurvan rollback {number}` again to roll back."
            );
        }
        None => {}
    }
    match rec.action {
        up::Recovered::Nothing => {
            say!("No unfinished update.");
        }
        up::Recovered::Closed { phase } => {
            say!("An update stopped before changing anything ({phase}); closed it.");
        }
        up::Recovered::Kept { pre, post } => {
            say!(
                "The last update had finished and was healthy (snapshots {pre}..{post}); kept it."
            );
        }
        up::Recovered::Undone { pre } => {
            say!("An interrupted update was undone; your system is as it was (snapshot {pre}).");
            say!("{DATA_KEPT}");
        }
        up::Recovered::AnotherRoot { phase, root } => {
            say!(
                "An unfinished update ({phase}) came with the snapshot this system was restored from (it was written on subvolume {root}); closed it, nothing undone."
            );
        }
    }
    if !rec.reboot {
        return ExitCode::SUCCESS;
    }
    if !reboot_if_needed {
        say!("Reboot now: the running kernel does not match the modules on disk.");
        return ExitCode::SUCCESS;
    }
    say!("The running kernel does not match the modules on disk: rebooting.");
    match std::process::Command::new("systemctl")
        .arg("reboot")
        .status()
    {
        Ok(s) if s.success() => ExitCode::SUCCESS,
        _ => {
            tell!("error: could not reboot; reboot by hand");
            ExitCode::from(EXIT_FAILED)
        }
    }
}

/// `simurvan rollback`: `--bring-back` and `--data-at` (ADR 0260), or a
/// rollback, or the list.
pub fn rollback_cmd(
    number: Option<u32>,
    (list, factory, json): (bool, bool, bool),
    bring_back: Option<String>,
    data_at: Option<String>,
) -> ExitCode {
    match (bring_back, data_at) {
        (Some(kept), _) => self::bring_back(&kept),
        (None, Some(when)) => appdata(&when),
        (None, None) => rollback(number, list, factory, json),
    }
}

pub fn rollback(number: Option<u32>, list: bool, factory: bool, json: bool) -> ExitCode {
    let m = Machine::system();
    if list {
        return match snapper::list(&m.exec) {
            Ok(snaps) => crate::emit(&if json {
                snapshots_json(&snaps)
            } else {
                list_text(&snaps)
            })
            .map_or_else(|c| c, |()| ExitCode::SUCCESS),
            Err(e) => fail(&e),
        };
    }
    let number = if factory {
        match snapper::list(&m.exec).map(|s| snapper::factory(&s)) {
            Ok(Some(n)) => Some(n),
            Ok(None) => {
                tell!(
                    "error: there is no snapshot \"{}\" (systems installed before it was taken have none); see `simurvan rollback --list`",
                    snapper::FACTORY
                );
                return ExitCode::from(EXIT_FAILED);
            }
            Err(e) => return fail(&e),
        }
    } else {
        number
    };
    let Some(n) = number else {
        tell!("error: give a snapshot number, or --list");
        return ExitCode::from(EXIT_USAGE);
    };
    match rb::run(&m, n, simurvan_system::now_unix()) {
        Ok(done) => {
            say!(
                "Snapshot {} will be your system from the next boot.",
                done.number
            );
            say!(
                "The current system is kept as the subvolume {}.",
                done.kept_as
            );
            for line in data_preview(&appdata::preview(&m, done.number)) {
                say!("{line}");
            }
            if let Err(e) = appdata::arm_shutdown(&m) {
                tell!(
                    "warning: the move of app and service data at shutdown could not be set up ({e}); after the restart, `sudo simurvan rollback --bring-back` moves it"
                );
            }
            say!("Reboot now: `systemctl reboot`.");
            ExitCode::SUCCESS
        }
        Err(e) => fail(&e),
    }
}

/// Said after an undone update (ADR 0260).
const DATA_KEPT: &str = "App and service data (in /var/lib, /var/opt, /var/spool and /srv) was kept as the update left it.";

/// What a rollback says about app and service data (ADR 0260): it moves to
/// the restored system as this one shuts down, and which of it a newer
/// version of its app wrote than the restored system has.
pub(crate) fn data_preview((units, newer): &(usize, Vec<appdata::Newer>)) -> Vec<String> {
    let mut out = Vec::new();
    if *units > 0 {
        out.push(format!(
            "App and service data is not rolled back: {units} {} in /var/lib, /var/opt, /var/spool and /srv {} to the restored system as this one shuts down.",
            if *units == 1 { "place" } else { "places" },
            if *units == 1 { "moves" } else { "move" },
        ));
    }
    for n in newer {
        out.push(match &n.restored {
            Some(r) => format!(
                "  /{} was last written by {} {}; the restored system has {r}, which may not open it. `sudo simurvan update` brings the newer version back.",
                n.unit, n.package, n.wrote
            ),
            None => format!(
                "  /{} belongs to {} {}, which the restored system does not have; `sudo simurvan update --add {}` installs it again.",
                n.unit, n.package, n.wrote, n.package
            ),
        });
    }
    out
}

/// `simurvan rollback --bring-back [KEPT]` (ADR 0260).
pub fn bring_back(kept: &str) -> ExitCode {
    let m = Machine::system();
    let kept = (!kept.is_empty()).then_some(kept);
    match appdata::ask(&m, kept) {
        Ok(name) => {
            say!(
                "The app and service data in {name} moves into your system at the next boot, before any service starts."
            );
            say!(
                "Where your system wrote to the same place since, that is kept beside it as NAME.simurvan-kept-<id>."
            );
            say!("Reboot to do it now: `systemctl reboot`.");
            ExitCode::SUCCESS
        }
        Err(e) => fail(&e),
    }
}

/// What one kept root's carry did: moves to the journal, what stays or
/// may not open to the console too.
fn say_carried(c: &appdata::Carried) {
    say!(
        "App and service data from {}: {} moved into the restored system.",
        c.kept_as,
        c.moved.len()
    );
    for (u, a) in &c.aside {
        say!("  /{u}: what this system wrote there is kept as {a}");
    }
    for (u, why) in &c.left {
        tell!(
            "  /{u} stays in {} ({why}); `sudo simurvan rollback --bring-back {}` tries again at the next boot",
            c.kept_as,
            c.kept_as
        );
    }
    for n in &c.newer {
        tell!(
            "  /{} was last written by {} {}; this system has {}",
            n.unit,
            n.package,
            n.wrote,
            n.restored.as_deref().unwrap_or("none")
        );
    }
}

/// `simurvan rollback --data-at boot|shutdown`, run by
/// simurvan-appdata.service (ADR 0260): carry a rollback's data, then (at
/// boot) make every data place its own subvolume.
pub fn appdata(when: &str) -> ExitCode {
    let m = Machine::system();
    let at = if when == "shutdown" {
        appdata::When::Shutdown
    } else {
        appdata::When::Boot
    };
    // Started after boot (to arm its stop): nothing to do at start, as
    // services are running.
    if at == appdata::When::Boot && !appdata::at_early_boot(&m) {
        return ExitCode::SUCCESS;
    }
    let mut code = ExitCode::SUCCESS;
    for got in appdata::carry(&m, at) {
        match got {
            Ok(c) => say_carried(&c),
            Err(e) => {
                tell!("error: app and service data was not moved: {e}");
                code = ExitCode::from(EXIT_FAILED);
            }
        }
    }
    if at == appdata::When::Boot {
        match appdata::settle(&m) {
            Ok(s) => {
                if !s.converted.is_empty() {
                    say!(
                        "App and service data: {} places became their own subvolumes (kept out of rollbacks).",
                        s.converted.len()
                    );
                }
                for u in &s.returned {
                    say!(
                        "  /{u} is part of the system again: a package installs files there (its data places stay out of rollbacks)"
                    );
                }
                for u in &s.nested {
                    say!("  /{u} stays inside the root: it holds btrfs subvolumes of its own");
                }
                for u in &s.cleared {
                    say!(
                        "  /{u}: a snapshot's empty stand-in no data waits for was removed; the app makes its data there again"
                    );
                }
                for (u, why) in &s.left {
                    tell!("  /{u} stays inside the root, not kept out of rollbacks: {why}");
                }
            }
            Err(simurvan_system::Error::Layout(_)) => {}
            Err(e) => {
                tell!("error: app and service data places: {e}");
                code = ExitCode::from(EXIT_FAILED);
            }
        }
    }
    code
}

/// `simurvan update --dry-run --json` (ADR 0210): the upgrades for the
/// Updates panel, each `name old -> new` split into its parts.
/// The dry run's list as the Updates panel reads it (ADR 0210): each
/// package with its versions, or marked added or dropped, and (ADR 0338)
/// its download size in bytes when pacman gave one (`sizes`), what it
/// brings along that is not there yet (`also`), and the whole download.
pub(crate) fn pending_json(list: &[String], sizes: &[(String, u64)]) -> String {
    let size_of = |n: &str| sizes.iter().find(|(s, _)| s == n).map(|(_, b)| *b);
    let mut packages: Vec<serde_json::Value> = list
        .iter()
        .map(|l| {
            let mut parts = l.split_whitespace();
            match (
                parts.next(),
                parts.next(),
                parts.next(),
                parts.next(),
                parts.next(),
            ) {
                (Some(name), Some(from), Some("->"), Some(to), None) => {
                    serde_json::json!({ "name": name, "from": from, "to": to })
                }
                // A base package a fresh install has, added by the update
                // (ADR 0222).
                (Some(name), Some(up::NEW), None, None, None) => {
                    serde_json::json!({ "name": name, "from": "", "to": "", "added": true })
                }
                // A package Simurvan installed that left the base set,
                // removed by the update (ADR 0223).
                (Some(name), Some(up::DROPPED), None, None, None) => {
                    serde_json::json!({ "name": name, "from": "", "to": "", "dropped": true })
                }
                _ => serde_json::json!({ "name": l.trim(), "from": "", "to": "" }),
            }
        })
        .collect();
    for p in &mut packages {
        let size = p["name"].as_str().and_then(size_of);
        if let (Some(b), Some(o)) = (size, p.as_object_mut()) {
            o.insert("size".into(), b.into());
        }
    }
    let listed: Vec<&str> = list
        .iter()
        .filter_map(|l| l.split_whitespace().next())
        .collect();
    let also: Vec<serde_json::Value> = sizes
        .iter()
        .filter(|(n, _)| !listed.contains(&n.as_str()))
        .map(|(n, b)| serde_json::json!({ "name": n, "size": b }))
        .collect();
    let download: u64 = sizes.iter().map(|(_, b)| b).sum();
    format!(
        "{}\n",
        serde_json::json!({ "packages": packages, "also": also, "download": download })
    )
}

/// `simurvan rollback --list --json` (ADR 0210): the snapshots for the
/// Updates panel, newest last, with "before" and "after" for an update's
/// pair as `--list` words them.
pub(crate) fn snapshots_json(snaps: &[snapper::Snapshot]) -> String {
    let rows: Vec<serde_json::Value> = snaps
        .iter()
        .map(|s| {
            let kind = match s.kind.as_str() {
                "pre" => "before",
                "post" => "after",
                k => k,
            };
            serde_json::json!({
                "number": s.number,
                "date": s.date,
                "kind": kind,
                "pre": s.pre_number,
                "description": s.description,
            })
        })
        .collect();
    format!("{}\n", serde_json::Value::Array(rows))
}

/// `simurvan rollback --list`: the snapshots, one per line.
fn list_text(snaps: &[snapper::Snapshot]) -> String {
    if snaps.is_empty() {
        return "No snapshots yet.\n".to_owned();
    }
    let mut text = format!("{:>5}  {:<19}  {:<6}  description\n", "#", "date", "type");
    for s in snaps {
        let kind = match (s.kind.as_str(), s.pre_number) {
            ("post", Some(p)) => format!("after {p}"),
            ("pre", _) => "before".to_owned(),
            (k, _) => k.to_owned(),
        };
        let _ = writeln!(
            text,
            "{:>5}  {:<19}  {:<6}  {}",
            s.number, s.date, kind, s.description
        );
    }
    text.push_str(
        "Roll back with `sudo simurvan rollback <#>`; a \"before\" snapshot is the system before an update.\n",
    );
    text
}

pub fn boot_backup() -> ExitCode {
    let m = Machine::system();
    if !m.is_root() {
        return fail(&Error::NotRoot);
    }
    match boot::backup(&m) {
        Ok(names) => {
            say!(
                "Copied {} kernel file(s) to {}.",
                names.len(),
                Path::new(boot::BACKUP_DIR).display()
            );
            ExitCode::SUCCESS
        }
        Err(e) => fail(&e),
    }
}

pub fn limine_update() -> ExitCode {
    let m = Machine::system();
    if !m.is_root() {
        return fail(&Error::NotRoot);
    }
    match simurvan_system::limine::update_binary(&m) {
        Ok(true) => {
            say!(
                "The new Limine is on the EFI partition; its removable copy follows after the next boot."
            );
            ExitCode::SUCCESS
        }
        Ok(false) => ExitCode::SUCCESS,
        Err(e) => fail(&e),
    }
}

/// `simurvan boot reset <option>` (ADR 0131): the admin's value for the
/// option is taken out of the drop-ins and Simurvan's applies again.
pub fn boot_reset(option: &str) -> ExitCode {
    let m = Machine::system();
    if !m.is_root() {
        return fail(&Error::NotRoot);
    }
    match simurvan_system::boot_admin::reset(&m, option) {
        Ok(files) => {
            say!(
                "`{option}` is Simurvan's again (taken out of {}); Limine's menu is written again.",
                files.join(", ")
            );
            ExitCode::SUCCESS
        }
        Err(e) => fail(&e),
    }
}

pub fn boot_config() -> ExitCode {
    let m = Machine::system();
    if !m.is_root() {
        return fail(&Error::NotRoot);
    }
    let scratch = "/run/simurvan/esp";
    // A hand edit is kept before the menu is written again, and said; both
    // under the update lock, never from a root a rollback is replacing.
    match simurvan_system::boot_admin::rewrite_menu(&m, scratch, &mut |k| {
        say!("Boot menu: {k}.");
    }) {
        Ok(simurvan_system::limine::Refresh { changed, unread }) => {
            let others = simurvan_system::limine::read_config(&m)
                .map(|c| {
                    c.chains
                        .iter()
                        .map(|x| x.comment.clone())
                        .collect::<Vec<_>>()
                })
                .unwrap_or_default();
            let what = if others.is_empty() {
                "Simurvan only".to_owned()
            } else {
                format!("Simurvan, then {}", others.join(", "))
            };
            say!(
                "{} Limine's menu: {what}.",
                if changed { "Rewrote" } else { "Unchanged:" }
            );
            // Never a stop (ADR 0023), never kept quiet (ADR 0062
            // decision 5): a partition still on the machine keeps the
            // entries the menu had on it (decision 6); a system on it that
            // was in no menu is not in it now.
            for u in &unread {
                if u.kept.is_empty() {
                    tell!(
                        "warning: EFI partition {u} could not be looked into: a system on it is not in Limine's menu"
                    );
                } else {
                    tell!(
                        "warning: EFI partition {u} could not be looked into: its entries in Limine's menu ({}) are kept as they were, until the partition is gone",
                        u.kept.join(", ")
                    );
                }
            }
            ExitCode::SUCCESS
        }
        Err(e) => fail(&e),
    }
}

pub fn modules_save() -> ExitCode {
    let m = Machine::system();
    if !m.is_root() {
        return fail(&Error::NotRoot);
    }
    match simurvan_system::modules::save(&m) {
        Ok(v) if v.is_empty() => ExitCode::SUCCESS,
        Ok(v) => {
            say!("Kept a copy of the modules of {}.", v.join(", "));
            ExitCode::SUCCESS
        }
        Err(e) => fail(&e),
    }
}

pub fn modules_restore() -> ExitCode {
    let m = Machine::system();
    if !m.is_root() {
        return fail(&Error::NotRoot);
    }
    match simurvan_system::modules::restore(&m) {
        Ok(k) => {
            if !k.restored.is_empty() {
                say!(
                    "Kept the modules of {} for the boot entry that can still start it.",
                    k.restored.join(", ")
                );
            }
            if !k.pruned.is_empty() {
                say!(
                    "Removed the kept modules of {}: no boot entry starts it any more.",
                    k.pruned.join(", ")
                );
            }
            ExitCode::SUCCESS
        }
        Err(e) => fail(&e),
    }
}

/// Move a systemd-boot machine to Limine, or back (ADR 0021, amendment of
/// 2026-12-01).
pub fn boot_migrate(back: bool) -> ExitCode {
    use simurvan_system::migrate;
    let m = Machine::system();
    if !m.is_root() {
        return fail(&Error::NotRoot);
    }
    if back {
        return match migrate::back(&m) {
            Ok(()) => {
                say!(
                    "Back to systemd-boot: it is first in the firmware's boot order again, and updates use its fallback entry. Restart when you like."
                );
                ExitCode::SUCCESS
            }
            Err(e) => fail(&e),
        };
    }
    if simurvan_system::limine::installed_limine_package(&m).is_none() {
        say!("Installing limine from this machine's snapshot");
        if let Err(e) = migrate::install_limine(&m) {
            return fail(&e);
        }
    }
    match migrate::to_limine(&m) {
        Ok(moved) => {
            say!(
                "Limine is set up next to systemd-boot (firmware entry Boot{}), with this command line:\n  {}\nRestart: the next boot goes through Limine once. If it comes up, Limine stays; if not, the machine starts systemd-boot as before and the move is undone. `sudo simurvan boot migrate --back` returns to systemd-boot later.",
                moved.entry,
                moved.cmdline
            );
            ExitCode::SUCCESS
        }
        Err(e) => fail(&e),
    }
}

pub fn boot_check() -> ExitCode {
    use simurvan_system::limine::{self, Check};
    use simurvan_system::migrate;
    let m = Machine::system();
    if !m.is_root() {
        return fail(&Error::NotRoot);
    }
    match migrate::check(&m) {
        Ok(migrate::Check::Nothing) => {}
        Ok(migrate::Check::Committed) => {
            say!(
                "This boot came through Limine: the move from systemd-boot is done, and Limine is first from now on."
            );
        }
        Ok(migrate::Check::Undone { booted }) => {
            say!(
                "The trial boot through Limine did not come up (this boot: {booted}); systemd-boot stays in charge and the move is undone."
            );
            return ExitCode::SUCCESS;
        }
        Err(e) => return fail(&e),
    }
    // The kernel's verdict first, then the Limine binary: each on its own,
    // so a failed copy of the binary never keeps a kernel from its verdict
    // (ADR 0057; audit SYS-02).
    let verdict = match limine::boot_check(&m) {
        Ok(Check::Nothing) => ExitCode::SUCCESS,
        Ok(Check::Blessed) => {
            say!("The new kernel booted: it is the default from now on.");
            ExitCode::SUCCESS
        }
        Ok(Check::BlessedWithProblems { problems }) => {
            say!(
                "The new kernel booted: it is the default from now on. The update left problems that are not the kernel's, so starting the previous kernel would not fix them: {}. `simurvan doctor` shows them; `sudo simurvan rollback --list` shows the snapshot before the update to roll back to.",
                problems.join("; ")
            );
            ExitCode::SUCCESS
        }
        Ok(Check::Failed { booted }) => {
            say!(
                "The new kernel did not boot (this boot is {booted}): the previous kernel stays the default. `simurvan doctor` shows it; `sudo simurvan rollback --list` shows the snapshot before the update to roll back to."
            );
            ExitCode::SUCCESS
        }
        Ok(Check::NotOffered {
            booted,
            why: limine::Offer::KnownGoodOnly,
        }) => {
            say!(
                "This boot came through the removable path's known-good config (this boot is {booted}): the firmware lost or ignored Simurvan's boot entry, so the new kernel was not offered. It is not judged and keeps waiting for its trial on a boot through the firmware entry; a restart alone does not bring that while the firmware keeps starting the removable path. `simurvan doctor` says how to put the entry back."
            );
            ExitCode::SUCCESS
        }
        Ok(Check::NotOffered { booted, why }) => {
            say!(
                "This boot ({booted}) is no verdict on the new kernel: {}. The new kernel was not offered, so it is not judged; it keeps waiting for its trial, set again for the next boot through Simurvan's Limine. `simurvan doctor` shows it.",
                why.why_not()
            );
            ExitCode::SUCCESS
        }
        Ok(Check::OneShotLost { booted }) => {
            say!(
                "This boot ({booted}) did not start the new kernel's trial because its one-shot could not be set again after an earlier boot that did not offer it. It is set now: the new kernel is not judged and gets its trial on the next boot."
            );
            ExitCode::SUCCESS
        }
        Ok(Check::Unhealthy { problems }) => {
            say!(
                "The new kernel booted, but the system it started failed the health check: {}. It is not made the default: restart to go back to the previous kernel. `simurvan doctor` shows it; `sudo simurvan rollback --list` shows the snapshot before the update to roll back to.",
                problems.join("; ")
            );
            ExitCode::SUCCESS
        }
        Err(e) => fail(&e),
    };
    // A blessed trial whose known-good config could not be written then
    // (ADR 0059): its own step, so it never holds back the rest.
    let verdict = match limine::place_known_good(&m) {
        Ok(_) => verdict,
        Err(e) => {
            tell!(
                "simurvan: the kernel's check is done, but the removable path's known-good config could not be updated; the one before stays and the next boot tries again"
            );
            fail(&e)
        }
    };
    // A config from before ADR 0178 gets Simurvan's menu once nothing
    // names an entry (a trial blessed, no update armed): its own step too.
    let verdict = match limine::settle_menu(&m) {
        Ok(_) => verdict,
        Err(e) => {
            tell!(
                "simurvan: the kernel's check is done, but the boot menu could not be written in its new layout; the one before stays, still boots, and the next boot tries again"
            );
            fail(&e)
        }
    };
    // This boot got this far: a new Limine it came through is good.
    match limine::promote_binary(&m) {
        Ok(_) => verdict,
        Err(e) => {
            tell!(
                "simurvan: the kernel's check is done, but the new Limine could not be copied to the removable path; the previous one stays there and the next boot tries again"
            );
            fail(&e)
        }
    }
}

/// `simurvan state`: every fact and where it stands (ADR 0029).
pub fn state(check: bool) -> ExitCode {
    use simurvan_system::state::{self, Status};
    let m = Machine::system();
    let mut open = false;
    let mut text = String::new();
    let facts = state::check(&m);
    for r in &facts {
        let (word, why) = match &r.status {
            Status::Holds => ("holds", ""),
            Status::Differs(w) => ("next update", w.as_str()),
            Status::Kept(w) => ("kept", w.as_str()),
            Status::Reboot(w) => ("reboot", w.as_str()),
            Status::Blocked(w) => ("blocked", w.as_str()),
            Status::Unchecked(w) => ("unchecked", w.as_str()),
        };
        // An unchecked fact is not known to hold: `--check` says so.
        open |= matches!(
            r.status,
            Status::Differs(_) | Status::Reboot(_) | Status::Blocked(_) | Status::Unchecked(_)
        );
        if why.is_empty() {
            let _ = writeln!(text, "{:<10} {word}", r.name);
        } else {
            let _ = writeln!(text, "{:<10} {word}: {why}", r.name);
        }
    }
    // What an update skipped and tries again (ADR 0131), for a fact that
    // still does not hold.
    for p in simurvan_system::pending::read(&m) {
        if facts.iter().any(|f| {
            f.name == p.fact && matches!(f.status, Status::Differs(_) | Status::Blocked(_))
        }) {
            let _ = writeln!(text, "{:<10} skipped: {}", p.fact, p.text());
        }
    }
    // The facts are what `state` gives; `| grep -q` under pipefail
    // closes the pipe at its match.
    if let Err(c) = crate::emit(&text) {
        return c;
    }
    if check && open {
        ExitCode::from(EXIT_FAILED)
    } else {
        ExitCode::SUCCESS
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used)]
    use super::{Settings, Source, exit_code, pending_json, settings_for, snapshots_json, source};
    use simurvan_config::home_of;
    use std::path::{Path, PathBuf};

    /// ADR 0131: an update kept with a state fact skipped exits 4, never
    /// 0, so a script tells it from a clean success; it still counts as
    /// kept for the display fallback, whose fact is critical.
    #[test]
    fn an_update_kept_with_a_skipped_fact_exits_4() {
        use std::process::ExitCode;
        let code = super::skipped_exit(&["fstrim: no such unit".to_owned()]);
        assert_eq!(code, ExitCode::from(4));
        assert_ne!(code, ExitCode::SUCCESS);
        assert!(super::kept(code));
        assert_eq!(super::skipped_exit(&[]), ExitCode::SUCCESS);
        assert!(!super::kept(ExitCode::from(crate::EXIT_FAILED)));
    }

    /// Audit RC-15: a refusal by the machine's state (busy, a layout
    /// Simurvan cannot work on, no room) was exit 2, the code clap gives
    /// a wrong argument, so a script could not tell "try later" from "you
    /// called it wrong". It is exit 1 now; how it was called stays 2.
    #[test]
    fn a_refusal_by_the_machines_state_is_not_a_usage_error() {
        for e in [
            simurvan_system::Error::Busy("another `simurvan update` is running".into()),
            simurvan_system::Error::Layout("/ is not the subvolume @".into()),
            simurvan_system::Error::NoSpace("only 10 MiB free on /".into()),
        ] {
            assert_eq!(exit_code(&e), crate::EXIT_FAILED, "{e}");
        }
        for e in [
            simurvan_system::Error::NotRoot,
            simurvan_system::Error::Invalid("no snapshot 9".into()),
        ] {
            assert_eq!(exit_code(&e), crate::EXIT_USAGE, "{e}");
        }
    }

    /// Audit RC-15: the hints told the person to run sudo simurvan rollback
    /// with no argument, which rollback refuses (it needs a number,
    /// `--list` or `--factory`).
    #[test]
    fn every_rollback_hint_is_a_command_that_runs() {
        let bare = concat!("`sudo simurvan ", "rollback`");
        for (file, src) in [
            ("sys_cmds.rs", include_str!("sys_cmds.rs")),
            (
                "simurvan-system/src/limine.rs",
                include_str!("../../simurvan-system/src/limine.rs"),
            ),
        ] {
            assert!(
                !src.contains(bare),
                "{file}: a hint names {bare} without a number, --list or --factory"
            );
        }
    }

    #[test]
    fn a_rollback_left_half_undone_exits_failed_not_usage() {
        let e = simurvan_system::Error::NotPutBack("the old root is kept as @.broken-x".into());
        assert_eq!(exit_code(&e), crate::EXIT_FAILED);
        assert_ne!(exit_code(&e), crate::EXIT_USAGE);
    }

    #[test]
    fn finds_a_users_home() {
        let p = "root:x:0:0::/root:/bin/bash\nsaman:x:1000:1000:Saman:/home/saman:/bin/bash\nbad:line\n";
        assert_eq!(home_of(p, "saman"), Some(PathBuf::from("/home/saman")));
        assert_eq!(home_of(p, "nobody"), None);
        assert_eq!(home_of(p, "bad"), None);
    }

    /// A home holding a system.toml with these update settings.
    fn home_with(root: &Path, user: &str, keep: u32, snapshot: bool) -> PathBuf {
        let home = root.join("home").join(user);
        let dir = home.join(".config/simurvan");
        assert!(std::fs::create_dir_all(&dir).is_ok());
        let mut text = std::fs::read_to_string(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../config/system.example.toml"
        ))
        .unwrap_or_default();
        text = text.replace("keep_snapshots = 10", &format!("keep_snapshots = {keep}"));
        if !snapshot {
            text = text.replace(
                "snapshot_before_update = true",
                "snapshot_before_update = false",
            );
        }
        assert!(std::fs::write(dir.join("system.toml"), text).is_ok());
        home
    }

    /// The uid the test runs as: the owner of a file it makes.
    fn my_uid(p: &Path) -> u32 {
        use std::os::unix::fs::MetadataExt as _;
        std::fs::metadata(p).expect("meta").uid()
    }

    fn passwd_for(user: &str, uid: u32, home: &Path) -> String {
        format!(
            "root:x:0:0::/root:/bin/bash\nnobody:x:65534:65534::/:/usr/bin/nologin\n{user}:x:{uid}:{uid}::{}:/bin/bash\n",
            home.display()
        )
    }

    /// A file that is not the person's: the first line is what must never
    /// reach root's journal.
    const SECRET: &str = "root:$6$SECRETHASH$abc:20000:0:99999:7:::\n";

    /// Audit RC-1: a root service (no `SUDO_USER`) reads the machine's file
    /// only, never a person's: a person's `keep_snapshots = 100` and
    /// `snapshot_before_update = false` do not count, and with no machine
    /// file snapper's limit is left as it is (CR-01 stays fixed: nothing is
    /// pruned to the default 10).
    #[test]
    fn a_root_service_reads_only_the_machine_file() {
        let t = tempfile::tempdir().expect("tmp");
        let home = home_with(t.path(), "saman", 100, false);
        let uid = my_uid(&home);
        let passwd = passwd_for("saman", uid, &home);
        let machine = t.path().join("etc/simurvan/system.toml");
        let roots = home_with(t.path(), "root", 77, false).join(".config/simurvan/system.toml");
        for (sudo, own) in [(None, None), (Some("root"), Some(roots))] {
            let src = source(None, sudo, &passwd, true, own, &machine);
            assert_eq!(
                src,
                Source::Machine {
                    path: machine.clone(),
                    uid: 0
                }
            );
            let (s, w) = settings_for(src).expect("settings");
            assert_eq!(s, Settings::SAFE);
            assert!(w.is_empty(), "{w:?}");
        }
        // The machine's own file is obeyed (owned by its owner; root's in
        // real life).
        let dir = home_with(t.path(), "etc-simurvan", 30, true);
        let path = dir.join(".config/simurvan/system.toml");
        let (s, _) = settings_for(Source::Machine { path, uid }).expect("settings");
        assert_eq!(
            s,
            Settings {
                snapshot: true,
                keep: Some(30)
            }
        );
    }

    /// Under sudo the person's own file is obeyed when it is theirs.
    #[test]
    fn under_sudo_the_persons_own_file_is_obeyed() {
        let t = tempfile::tempdir().expect("tmp");
        let home = home_with(t.path(), "saman", 50, false);
        let uid = my_uid(&home);
        let passwd = passwd_for("saman", uid, &home);
        let src = source(None, Some("saman"), &passwd, true, None, Path::new("/x"));
        let (s, w) = settings_for(src).expect("settings");
        assert_eq!(
            s,
            Settings {
                snapshot: false,
                keep: Some(50)
            }
        );
        assert_eq!(w, Vec::<String>::new());
        // No file: the documented defaults, as before.
        let other = t.path().join("home/nobody-here");
        let passwd = passwd_for("saman", uid, &other);
        let (s, _) = settings_for(source(
            None,
            Some("saman"),
            &passwd,
            true,
            None,
            Path::new("/x"),
        ))
        .expect("settings");
        assert_eq!(s, Settings::of(&simurvan_config::Update::default()));
    }

    /// The file a sudo run reads for a person, made bad in one way: what
    /// root does with it. It never stops the run and never quotes it.
    fn person_with(bad: impl FnOnce(&Path, &Path)) -> (Settings, Vec<String>) {
        let t = tempfile::tempdir().expect("tmp");
        let home = home_with(t.path(), "saman", 50, false);
        let uid = my_uid(&home);
        let file = home.join(".config/simurvan/system.toml");
        bad(&file, t.path());
        let passwd = passwd_for("saman", uid, &home);
        let src = source(None, Some("saman"), &passwd, true, None, Path::new("/x"));
        let r = settings_for(src).expect("a person's file never stops the run");
        for w in &r.1 {
            assert!(!w.contains("SECRET"), "quoted the file: {w}");
            assert!(!w.contains("chinni"), "quoted the file: {w}");
        }
        r
    }

    /// A file that belongs to an account other than the one the test runs
    /// as, holding [`SECRET`] when the test can make one.
    fn foreign_file(tmp: &Path) -> PathBuf {
        use std::os::unix::fs::MetadataExt as _;
        let me = std::fs::metadata(tmp).expect("tmp").uid();
        if me != 0 {
            return PathBuf::from("/etc/passwd");
        }
        let f = tmp.join("shadow");
        assert!(std::fs::write(&f, SECRET).is_ok());
        assert!(std::os::unix::fs::chown(&f, Some(65534), Some(65534)).is_ok());
        f
    }

    #[test]
    fn a_link_to_another_accounts_file_is_not_followed() {
        // `system.toml -> /etc/shadow`: another account's file, never read
        // for a person (ADR 0096, 0149). Run as a person, /etc/passwd
        // stands in for it (root's); run as root (CI's Arch container), a
        // file of its own handed to nobody (65534).
        let (s, w) = person_with(|file, tmp| {
            assert!(std::fs::remove_file(file).is_ok());
            let target = foreign_file(tmp);
            assert!(std::os::unix::fs::symlink(&target, file).is_ok());
        });
        assert_eq!(s, Settings::SAFE);
        assert!(w[0].contains("symbolic link to no regular file"), "{w:?}");
        assert!(!w[0].contains("root:"), "quoted the file: {w:?}");
    }

    #[test]
    fn a_dangling_link_says_what_a_foreign_one_says() {
        // No answer tells a person whether a path root can read exists.
        let (s, w) = person_with(|file, tmp| {
            assert!(std::fs::remove_file(file).is_ok());
            assert!(std::os::unix::fs::symlink(tmp.join("no-such"), file).is_ok());
        });
        assert_eq!(s, Settings::SAFE);
        assert!(w[0].contains("symbolic link to no regular file"), "{w:?}");
    }

    #[test]
    fn a_persons_own_dotfile_link_is_obeyed_under_sudo() {
        // stow or chezmoi: `~/.config/simurvan/system.toml` is the
        // person's link to the person's own file (audit RC-1, ADR 0149).
        let t = tempfile::tempdir().expect("tmp");
        let home = home_with(t.path(), "saman", 50, false);
        let uid = my_uid(&home);
        let file = home.join(".config/simurvan/system.toml");
        let repo = t.path().join("dotfiles");
        assert!(std::fs::create_dir_all(&repo).is_ok());
        assert!(std::fs::rename(&file, repo.join("system.toml")).is_ok());
        // Relative, as stow makes it, and through a second link.
        assert!(std::os::unix::fs::symlink(repo.join("system.toml"), repo.join("hop")).is_ok());
        assert!(std::os::unix::fs::symlink("../../../../dotfiles/hop", &file).is_ok());
        let passwd = passwd_for("saman", uid, &home);
        let src = source(None, Some("saman"), &passwd, true, None, Path::new("/x"));
        let (s, w) = settings_for(src).expect("settings");
        assert_eq!(w, Vec::<String>::new());
        assert_eq!(
            s,
            Settings {
                snapshot: false,
                keep: Some(50)
            }
        );
    }

    #[test]
    fn a_fifo_does_not_hang_root() {
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let r = person_with(|file, _| {
                assert!(std::fs::remove_file(file).is_ok());
                let ok = std::process::Command::new("mkfifo")
                    .arg(file)
                    .status()
                    .is_ok_and(|s| s.success());
                assert!(ok, "mkfifo");
            });
            let _ = tx.send(r);
        });
        let (s, w) = rx
            .recv_timeout(std::time::Duration::from_secs(20))
            .expect("root hung on a FIFO");
        assert_eq!(s, Settings::SAFE);
        assert!(w[0].contains("not a regular file"), "{w:?}");
    }

    #[test]
    fn a_file_of_another_owner_is_not_used() {
        let t = tempfile::tempdir().expect("tmp");
        let home = home_with(t.path(), "saman", 100, false);
        let uid = my_uid(&home);
        // passwd says saman is uid+1: the file is not theirs.
        let passwd = passwd_for("saman", uid + 1, &home);
        let src = source(None, Some("saman"), &passwd, true, None, Path::new("/x"));
        let (s, w) = settings_for(src).expect("settings");
        assert_eq!(s, Settings::SAFE);
        assert!(w[0].contains("belongs to uid"), "{w:?}");
    }

    #[test]
    fn an_oversized_file_is_not_read() {
        let (s, w) = person_with(|file, _| {
            let mut text = std::fs::read_to_string(file).expect("read");
            text.push_str("# ");
            text.push_str(&"x".repeat(300 * 1024));
            text.push('\n');
            assert!(std::fs::write(file, text).is_ok());
        });
        assert_eq!(s, Settings::SAFE);
        assert!(w[0].contains("larger than"), "{w:?}");
    }

    /// A typo (ADR 0064 makes an unknown theme an error) or a file that is
    /// not toml: a warning and the safe settings, never a refusal, and
    /// neither the bad line nor the value is printed.
    #[test]
    fn a_malformed_file_warns_and_never_stops_the_run() {
        let (s, w) = person_with(|file, _| {
            let text = std::fs::read_to_string(file).expect("read");
            let typo = text.replacen("theme = \"sunset\"", "theme = \"shafaghh\"", 1);
            assert_ne!(text, typo, "the example sets the theme");
            assert!(std::fs::write(file, typo).is_ok());
        });
        assert_eq!(s, Settings::SAFE);
        assert!(w[0].contains("not valid"), "{w:?}");
        let (s, w) = person_with(|file, _| {
            assert!(std::fs::write(file, format!("[update]\n{SECRET}")).is_ok());
        });
        assert_eq!(s, Settings::SAFE);
        assert!(w[0].contains("line 2 is not valid"), "{w:?}");
    }

    /// `--file` and the caller's own file (not root, no sudo) are read
    /// with the caller's rights and as before: a bad one stops the update.
    #[test]
    fn a_named_file_is_read_as_before() {
        let t = tempfile::tempdir().expect("tmp");
        let a = home_with(t.path(), "a", 30, false);
        let file = a.join(".config/simurvan/system.toml");
        let (s, _) = settings_for(source(
            Some(file.clone()),
            Some("b"),
            "",
            true,
            None,
            Path::new("/x"),
        ))
        .expect("settings");
        assert_eq!(
            s,
            Settings {
                snapshot: false,
                keep: Some(30)
            }
        );
        let (s, _) = settings_for(source(
            None,
            None,
            "",
            false,
            Some(file.clone()),
            Path::new("/x"),
        ))
        .expect("settings");
        assert_eq!(s.keep, Some(30));
        assert!(std::fs::write(&file, "[update]\nkeep_snapshots = \"x\"\n").is_ok());
        // A named file that does not validate is a failed check: exit 1
        // (audit RX-CL-5).
        assert!(matches!(
            settings_for(Source::Named(file)),
            Err(c) if c == std::process::ExitCode::from(crate::EXIT_FAILED)
        ));
        // A named file that is not there is an error, not the defaults
        // (audit RX-CL-4).
        assert!(settings_for(Source::Named(PathBuf::from("/nonexistent/sytem.toml"))).is_err());
        // Nobody named a file and there is none: the defaults.
        let (s, _) =
            settings_for(source(None, None, "", false, None, Path::new("/x"))).expect("settings");
        assert_eq!(s, Settings::of(&simurvan_config::Update::default()));
    }

    // ADR 0210: the Updates panel reads these.
    /// ADR 0222: a base package the update adds is listed as added, so the
    /// Updates panel says it is new rather than showing no versions.
    #[test]
    fn pending_json_marks_a_base_package_added() {
        let list = vec![
            "linux 6.12.1.arch1-1 -> 6.12.2.arch1-1".to_owned(),
            format!("fzf {}", simurvan_system::update::NEW),
        ];
        let v: serde_json::Value = serde_json::from_str(&pending_json(&list, &[])).expect("json");
        assert_eq!(v["packages"][0].get("added"), None);
        assert_eq!(v["packages"][1]["name"], "fzf");
        assert_eq!(v["packages"][1]["added"], true);
        assert_eq!(v["packages"][1]["to"], "");
    }

    /// ADR 0223: a package that leaves the base set is listed as dropped,
    /// so the Updates panel says it leaves.
    #[test]
    fn pending_json_marks_a_dropped_package() {
        let list = vec![format!("old-tool {}", simurvan_system::update::DROPPED)];
        let v: serde_json::Value = serde_json::from_str(&pending_json(&list, &[])).expect("json");
        assert_eq!(v["packages"][0]["name"], "old-tool");
        assert_eq!(v["packages"][0]["dropped"], true);
        assert_eq!(v["packages"][0].get("added"), None);
    }

    /// ADR 0338: each package's download, what comes along, the whole.
    #[test]
    fn pending_json_sizes_the_download() {
        let list = vec!["mesa 1-1 -> 2-1".to_owned(), "fzf (new)".to_owned()];
        let sizes = vec![
            ("mesa".to_owned(), 1000),
            ("fzf".to_owned(), 20),
            ("libdep".to_owned(), 5),
        ];
        let v: serde_json::Value =
            serde_json::from_str(&pending_json(&list, &sizes)).expect("json");
        assert_eq!(v["packages"][0]["size"], 1000);
        assert_eq!(v["packages"][1]["size"], 20);
        assert_eq!(v["also"][0]["name"], "libdep");
        assert_eq!(v["also"][0]["size"], 5);
        assert_eq!(v["download"], 1025);
        // Unsized: no size, nothing more.
        let n: serde_json::Value = serde_json::from_str(&pending_json(&list, &[])).expect("json");
        assert_eq!(n["packages"][0].get("size"), None);
        assert_eq!(n["download"], 0);
    }

    #[test]
    fn pending_json_splits_name_and_versions() {
        let list = vec![
            "linux 6.12.1.arch1-1 -> 6.12.2.arch1-1".to_owned(),
            "odd line".to_owned(),
        ];
        let v: serde_json::Value = serde_json::from_str(&pending_json(&list, &[])).expect("json");
        assert_eq!(v["packages"][0]["name"], "linux");
        assert_eq!(v["packages"][0]["from"], "6.12.1.arch1-1");
        assert_eq!(v["packages"][0]["to"], "6.12.2.arch1-1");
        assert_eq!(v["packages"][1]["name"], "odd line");
        assert_eq!(v["packages"][1]["to"], "");
        let none: serde_json::Value = serde_json::from_str(&pending_json(&[], &[])).expect("json");
        assert_eq!(none["packages"].as_array().map(Vec::len), Some(0));
    }

    #[test]
    fn snapshots_json_names_before_and_after() {
        let snaps = vec![
            simurvan_system::snapper::Snapshot {
                number: 4,
                kind: "pre".into(),
                pre_number: None,
                date: "2026-12-16 10:00:00".into(),
                description: "simurvan update".into(),
                important: false,
            },
            simurvan_system::snapper::Snapshot {
                number: 5,
                kind: "post".into(),
                pre_number: Some(4),
                date: "2026-12-16 10:05:00".into(),
                description: "simurvan update".into(),
                important: false,
            },
        ];
        let v: serde_json::Value = serde_json::from_str(&snapshots_json(&snaps)).expect("json");
        assert_eq!(v[0]["number"], 4);
        assert_eq!(v[0]["kind"], "before");
        assert_eq!(v[1]["kind"], "after");
        assert_eq!(v[1]["pre"], 4);
        assert_eq!(v[1]["date"], "2026-12-16 10:05:00");
    }
}
