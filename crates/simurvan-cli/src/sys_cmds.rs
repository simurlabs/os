//! `simurvan update`, `simurvan rollback` and `simurvan boot backup`.

use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE};
use simurvan_system::{Error, Machine, boot, rollback as rb, snapper, update as up};
use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

fn fail(e: &Error) -> ExitCode {
    eprintln!("error: {e}");
    ExitCode::from(exit_code(e))
}

/// The exit code for a system error: usage for what the caller can fix
/// before running again, failed for a run that went wrong, including one
/// whose way back did not finish (audit SYS-08).
fn exit_code(e: &Error) -> u8 {
    match e {
        Error::Invalid(_)
        | Error::NotRoot
        | Error::Busy(_)
        | Error::Layout(_)
        | Error::NoSpace(_) => EXIT_USAGE,
        Error::Io { .. } | Error::Spawn { .. } => EXIT_IO,
        Error::Failed { .. } | Error::NotPutBack(_) => EXIT_FAILED,
    }
}

/// The homes of the machine's people in an `/etc/passwd`-format text: the
/// accounts from uid 1000 (`UID_MIN`), without `nobody`.
fn people_homes(passwd: &str) -> Vec<PathBuf> {
    passwd
        .lines()
        .filter_map(|l| {
            let f: Vec<&str> = l.split(':').collect();
            let uid: u32 = f.get(2)?.parse().ok()?;
            (f.len() >= 7 && (1000..65534).contains(&uid) && f[5].starts_with('/'))
                .then(|| PathBuf::from(f[5]))
        })
        .collect()
}

/// The system.toml files an update should obey. `--file` names one; under
/// sudo it is the invoking user's, not root's; otherwise the caller's own,
/// when it has one. A root service (hardware-later, apps-online, the display
/// fallback) has no `SUDO_USER` and no system.toml of its own: it obeys the
/// files of the machine's people, never the defaults over them (CR-01).
fn config_paths(
    file: Option<PathBuf>,
    sudo_user: Option<&str>,
    passwd: &str,
    own: Option<PathBuf>,
) -> Vec<PathBuf> {
    if let Some(f) = file {
        return vec![f];
    }
    if let Some(path) = simurvan_config::sudo_user_path(sudo_user, passwd) {
        return vec![path];
    }
    if let Some(own) = own.filter(|p| p.exists()) {
        return vec![own];
    }
    people_homes(passwd)
        .iter()
        .map(|h| simurvan_config::user_path(h))
        .filter(|p| p.exists())
        .collect()
}

/// Update settings from system.toml, or the defaults when there is none.
fn settings(file: Option<PathBuf>) -> Result<simurvan_config::Update, ExitCode> {
    let sudo_user = std::env::var("SUDO_USER").ok();
    let passwd = std::fs::read_to_string("/etc/passwd").unwrap_or_default();
    settings_for(
        file,
        sudo_user.as_deref(),
        &passwd,
        simurvan_config::default_path(),
    )
}

/// The update settings of these files. Several (more than one person on a
/// root service's machine) keep the most anyone asked for: the largest
/// `keep_snapshots`, and a snapshot when any of them wants one.
fn settings_for(
    file: Option<PathBuf>,
    sudo_user: Option<&str>,
    passwd: &str,
    own: Option<PathBuf>,
) -> Result<simurvan_config::Update, ExitCode> {
    let mut merged: Option<simurvan_config::Update> = None;
    for path in config_paths(file, sudo_user, passwd, own) {
        if !path.exists() {
            continue;
        }
        let u = match simurvan_config::load(&path) {
            Ok(l) => l.config.update,
            Err(e) => {
                eprintln!("error: {e}");
                eprintln!("       fix it (`simurvan config check`) before updating");
                return Err(ExitCode::from(EXIT_USAGE));
            }
        };
        merged = Some(match merged {
            None => u,
            Some(m) => simurvan_config::Update {
                snapshot_before_update: m.snapshot_before_update || u.snapshot_before_update,
                keep_snapshots: m.keep_snapshots.max(u.keep_snapshots),
                ..m
            },
        });
    }
    Ok(merged.unwrap_or_default())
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
        snapshot: cfg.snapshot_before_update,
        keep_snapshots: cfg.keep_snapshots,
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
            ExitCode::SUCCESS
        }
        Ok(up::Outcome::Unchanged { pacman_code, .. }) => {
            if pacman_code == 0 {
                say!("Nothing was changed.");
                ExitCode::SUCCESS
            } else {
                eprintln!("pacman stopped (exit {pacman_code}) before changing anything.");
                ExitCode::from(EXIT_FAILED)
            }
        }
        Ok(up::Outcome::Updated {
            pre,
            post,
            reboot,
            warnings,
            state,
            held,
        }) => {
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
                eprintln!("warning: {w}");
            }
            if reboot {
                say!("The kernel or its settings changed: reboot when convenient.");
            }
            say!("Changed your mind? `sudo simurvan rollback {pre}` and reboot.");
            ExitCode::SUCCESS
        }
        Ok(up::Outcome::UpdatedUnprotected { reboot, problems }) => {
            say!("Updated without snapshots (update.snapshot_before_update is off).");
            for p in &problems {
                eprintln!("problem: {p}");
            }
            if reboot {
                say!("The kernel was updated: reboot when convenient.");
            }
            if problems.is_empty() {
                ExitCode::SUCCESS
            } else {
                ExitCode::from(EXIT_FAILED)
            }
        }
        Ok(up::Outcome::Undone {
            pre, reasons, held, ..
        }) => {
            eprintln!("The update was undone; your system is as it was (snapshot {pre}).");
            for r in reasons {
                eprintln!("  because: {r}");
            }
            for g in &held {
                eprintln!(
                    "  held back: {} {}, because {}. {}",
                    g.kernel.pkgbase,
                    g.kernel.release,
                    g.text(),
                    held_todo(g)
                );
            }
            ExitCode::from(EXIT_FAILED)
        }
        Err(e) => fail(&e),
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
            eprintln!("error: could not reboot; reboot by hand");
            ExitCode::from(EXIT_FAILED)
        }
    }
}

pub fn rollback(number: Option<u32>, list: bool, factory: bool) -> ExitCode {
    let m = Machine::system();
    if list {
        return match snapper::list(&m.exec) {
            Ok(snaps) => crate::emit(&list_text(&snaps)).map_or_else(|c| c, |()| ExitCode::SUCCESS),
            Err(e) => fail(&e),
        };
    }
    let number = if factory {
        match snapper::list(&m.exec).map(|s| snapper::factory(&s)) {
            Ok(Some(n)) => Some(n),
            Ok(None) => {
                eprintln!(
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
        eprintln!("error: give a snapshot number, or --list");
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
            say!("Reboot now: `systemctl reboot`.");
            ExitCode::SUCCESS
        }
        Err(e) => fail(&e),
    }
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

pub fn boot_config() -> ExitCode {
    let m = Machine::system();
    if !m.is_root() {
        return fail(&Error::NotRoot);
    }
    let scratch = "/run/simurvan/esp";
    match simurvan_system::limine::refresh_config(&m, scratch) {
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
                    eprintln!(
                        "warning: EFI partition {u} could not be looked into: a system on it is not in Limine's menu"
                    );
                } else {
                    eprintln!(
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
        Ok(Check::Failed { booted }) => {
            say!(
                "The new kernel did not boot (this boot is {booted}): the previous kernel stays the default. `simurvan doctor` shows it; `sudo simurvan rollback` can undo the update."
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
                "The new kernel booted, but the system it started failed the health check: {}. It is not made the default: restart to go back to the previous kernel. `simurvan doctor` shows it; `sudo simurvan rollback` can undo the update.",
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
            eprintln!(
                "simurvan: the kernel's check is done, but the removable path's known-good config could not be updated; the one before stays and the next boot tries again"
            );
            fail(&e)
        }
    };
    // This boot got this far: a new Limine it came through is good.
    match limine::promote_binary(&m) {
        Ok(_) => verdict,
        Err(e) => {
            eprintln!(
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
    for r in state::check(&m) {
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
    use super::{exit_code, settings_for};
    use simurvan_config::home_of;
    use std::path::{Path, PathBuf};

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

    /// CR-01: root's services (hardware-later, apps-online, the display
    /// fallback) run `simurvan update` with no `SUDO_USER` and no `--file`. They
    /// must keep the snapshots the machine's user asked for, not reset
    /// snapper to the default 10.
    #[test]
    fn a_root_service_update_keeps_the_users_settings() {
        let t = tempfile::tempdir().expect("tmp");
        let home = home_with(t.path(), "saman", 50, false);
        let passwd = format!(
            "root:x:0:0::/root:/bin/bash\nnobody:x:65534:65534::/:/usr/bin/nologin\nsaman:x:1000:1000:Saman:{}:/bin/bash\n",
            home.display()
        );
        // Root's own HOME has no system.toml (or there is no HOME at all).
        let roots = t.path().join("root/.config/simurvan/system.toml");
        for own in [None, Some(roots)] {
            let u = settings_for(None, None, &passwd, own).expect("settings");
            assert_eq!(u.keep_snapshots, 50);
            assert!(!u.snapshot_before_update);
        }
        // `sudo -i` (SUDO_USER=root) is a root run too.
        let u = settings_for(None, Some("root"), &passwd, None).expect("settings");
        assert_eq!(u.keep_snapshots, 50);
    }

    /// Two people on a root service's machine: the most either asked for.
    /// Under sudo, or with --file, only that one file counts.
    #[test]
    fn a_root_service_update_keeps_the_most_anyone_asked_for() {
        let t = tempfile::tempdir().expect("tmp");
        let a = home_with(t.path(), "a", 30, false);
        let b = home_with(t.path(), "b", 20, true);
        let passwd = format!(
            "a:x:1000:1000::{}:/bin/bash\nb:x:1001:1001::{}:/bin/bash\nsvc:x:990:990::/var/lib/svc:/usr/bin/nologin\n",
            a.display(),
            b.display()
        );
        let u = settings_for(None, None, &passwd, None).expect("settings");
        assert_eq!((u.keep_snapshots, u.snapshot_before_update), (30, true));
        let u = settings_for(None, Some("b"), &passwd, None).expect("settings");
        assert_eq!((u.keep_snapshots, u.snapshot_before_update), (20, true));
        let file = a.join(".config/simurvan/system.toml");
        let u = settings_for(Some(file), Some("b"), &passwd, None).expect("settings");
        assert_eq!((u.keep_snapshots, u.snapshot_before_update), (30, false));
        // Nobody has a system.toml: the defaults.
        let u = settings_for(None, None, "root:x:0:0::/root:/bin/bash\n", None).expect("settings");
        assert_eq!(u, simurvan_config::Update::default());
    }
}
