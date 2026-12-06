//! `simurvan update`, `simurvan rollback` and `simurvan boot backup`.

use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE};
use simurvan_system::{Error, Machine, boot, rollback as rb, snapper, update as up};
use std::path::{Path, PathBuf};
use std::process::ExitCode;

fn fail(e: &Error) -> ExitCode {
    eprintln!("error: {e}");
    match e {
        Error::Invalid(_)
        | Error::NotRoot
        | Error::Busy(_)
        | Error::Layout(_)
        | Error::NoSpace(_) => ExitCode::from(EXIT_USAGE),
        Error::Io { .. } | Error::Spawn { .. } => ExitCode::from(EXIT_IO),
        Error::Failed { .. } => ExitCode::from(EXIT_FAILED),
    }
}

/// The home directory of `user` from an `/etc/passwd`-format text.
fn home_of(passwd: &str, user: &str) -> Option<PathBuf> {
    passwd.lines().find_map(|l| {
        let f: Vec<&str> = l.split(':').collect();
        (f.len() >= 7 && f[0] == user && f[5].starts_with('/')).then(|| PathBuf::from(f[5]))
    })
}

/// The system.toml an update should obey. Under sudo this is the invoking
/// user's file, not root's.
fn config_path(file: Option<PathBuf>) -> Option<PathBuf> {
    if file.is_some() {
        return file;
    }
    if let Ok(user) = std::env::var("SUDO_USER")
        && user != "root"
        && let Some(home) = std::fs::read_to_string("/etc/passwd")
            .ok()
            .and_then(|p| home_of(&p, &user))
    {
        return Some(home.join(".config/simurvan/system.toml"));
    }
    simurvan_config::default_path()
}

/// Update settings from system.toml, or the defaults when there is none.
fn settings(file: Option<PathBuf>) -> Result<simurvan_config::Update, ExitCode> {
    let Some(path) = config_path(file) else {
        return Ok(simurvan_config::Update::default());
    };
    if !path.exists() {
        return Ok(simurvan_config::Update::default());
    }
    match simurvan_config::load(&path) {
        Ok(l) => Ok(l.config.update),
        Err(e) => {
            eprintln!("error: {e}");
            eprintln!("       fix it (`simurvan config check`) before updating");
            Err(ExitCode::from(EXIT_USAGE))
        }
    }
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
            println!("{} package(s) would be upgraded:", list.len());
            for l in list {
                println!("  {l}");
            }
            ExitCode::SUCCESS
        }
        Ok(up::Outcome::UpToDate) => {
            println!("Everything is up to date.");
            ExitCode::SUCCESS
        }
        Ok(up::Outcome::Unchanged { pacman_code, .. }) => {
            if pacman_code == 0 {
                println!("Nothing was changed.");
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
        }) => {
            println!("Updated. Snapshots {pre} (before) and {post} (after).");
            for s in state {
                println!("State: {s}");
            }
            for w in warnings {
                eprintln!("warning: {w}");
            }
            if reboot {
                println!("The kernel or its settings changed: reboot when convenient.");
            }
            println!("Changed your mind? `sudo simurvan rollback {pre}` and reboot.");
            ExitCode::SUCCESS
        }
        Ok(up::Outcome::UpdatedUnprotected { reboot, problems }) => {
            println!("Updated without snapshots (update.snapshot_before_update is off).");
            for p in &problems {
                eprintln!("problem: {p}");
            }
            if reboot {
                println!("The kernel was updated: reboot when convenient.");
            }
            if problems.is_empty() {
                ExitCode::SUCCESS
            } else {
                ExitCode::from(EXIT_FAILED)
            }
        }
        Ok(up::Outcome::Undone { pre, reasons, .. }) => {
            eprintln!("The update was undone; your system is as it was (snapshot {pre}).");
            for r in reasons {
                eprintln!("  because: {r}");
            }
            ExitCode::from(EXIT_FAILED)
        }
        Err(e) => fail(&e),
    }
}

pub fn recover(reboot_if_needed: bool) -> ExitCode {
    let m = Machine::system();
    let rec = match up::recover(&m) {
        Ok(r) => r,
        Err(e) => return fail(&e),
    };
    match rec.action {
        up::Recovered::Nothing => {
            println!("No unfinished update.");
        }
        up::Recovered::Closed { phase } => {
            println!("An update stopped before changing anything ({phase}); closed it.");
        }
        up::Recovered::Kept { pre, post } => {
            println!(
                "The last update had finished and was healthy (snapshots {pre}..{post}); kept it."
            );
        }
        up::Recovered::Undone { pre } => {
            println!(
                "An interrupted update was undone; your system is as it was (snapshot {pre})."
            );
        }
    }
    if !rec.reboot {
        return ExitCode::SUCCESS;
    }
    if !reboot_if_needed {
        println!("Reboot now: the running kernel does not match the modules on disk.");
        return ExitCode::SUCCESS;
    }
    println!("The running kernel does not match the modules on disk: rebooting.");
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
            Ok(snaps) => {
                print_list(&snaps);
                ExitCode::SUCCESS
            }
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
            println!(
                "Snapshot {} will be your system from the next boot.",
                done.number
            );
            println!(
                "The current system is kept as the subvolume {}.",
                done.kept_as
            );
            println!("Reboot now: `systemctl reboot`.");
            ExitCode::SUCCESS
        }
        Err(e) => fail(&e),
    }
}

fn print_list(snaps: &[snapper::Snapshot]) {
    if snaps.is_empty() {
        println!("No snapshots yet.");
        return;
    }
    println!("{:>5}  {:<19}  {:<6}  description", "#", "date", "type");
    for s in snaps {
        let kind = match (s.kind.as_str(), s.pre_number) {
            ("post", Some(p)) => format!("after {p}"),
            ("pre", _) => "before".to_owned(),
            (k, _) => k.to_owned(),
        };
        println!(
            "{:>5}  {:<19}  {:<6}  {}",
            s.number, s.date, kind, s.description
        );
    }
    println!(
        "Roll back with `sudo simurvan rollback <#>`; a \"before\" snapshot is the system before an update."
    );
}

pub fn boot_backup() -> ExitCode {
    let m = Machine::system();
    if !m.is_root() {
        return fail(&Error::NotRoot);
    }
    match boot::backup(&m) {
        Ok(names) => {
            println!(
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
            println!(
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
        Ok(changed) => {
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
            println!(
                "{} Limine's menu: {what}.",
                if changed { "Rewrote" } else { "Unchanged:" }
            );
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
            println!("Kept a copy of the modules of {}.", v.join(", "));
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
                println!(
                    "Kept the modules of {} for the boot entry that can still start it.",
                    k.restored.join(", ")
                );
            }
            if !k.pruned.is_empty() {
                println!(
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
                println!(
                    "Back to systemd-boot: it is first in the firmware's boot order again, and updates use its fallback entry. Restart when you like."
                );
                ExitCode::SUCCESS
            }
            Err(e) => fail(&e),
        };
    }
    // The snapshot's limine, the version it pins: its databases first (a
    // fresh install keeps none), from the repositories this machine already
    // uses, which serve that snapshot and nothing newer; to_limine refuses
    // any other version.
    if simurvan_system::limine::installed_limine_package(&m).is_none() {
        println!("Installing limine from this machine's snapshot");
        let run = |args: &[&str]| {
            std::process::Command::new("pacman")
                .args(args)
                .status()
                .is_ok_and(|s| s.success())
        };
        let synced = (0..3).any(|i| {
            if i > 0 {
                std::thread::sleep(std::time::Duration::from_secs(5));
            }
            run(&["-Sy", "--noconfirm"])
        });
        if !synced {
            return fail(&Error::Invalid(
                "pacman could not read the package databases (network?)".into(),
            ));
        }
        if !run(&["-S", "--needed", "--noconfirm", "limine"]) {
            return fail(&Error::Invalid("pacman could not install limine".into()));
        }
    }
    match migrate::to_limine(&m) {
        Ok(moved) => {
            println!(
                "Limine is set up next to systemd-boot (firmware entry Boot{}), with this command line:\n  {}\nRestart: the next boot goes through Limine once. If it comes up, Limine stays; if not, the machine starts systemd-boot as before and the move is undone. `sudo simurvan boot migrate --back` returns to systemd-boot later.",
                moved.entry, moved.cmdline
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
            println!(
                "This boot came through Limine: the move from systemd-boot is done, and Limine is first from now on."
            );
        }
        Ok(migrate::Check::Undone { booted }) => {
            println!(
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
            println!("The new kernel booted: it is the default from now on.");
            ExitCode::SUCCESS
        }
        Ok(Check::Failed { booted }) => {
            println!(
                "The new kernel did not boot (this boot is {booted}): the previous kernel stays the default. `simurvan doctor` shows it; `sudo simurvan rollback` can undo the update."
            );
            ExitCode::SUCCESS
        }
        Err(e) => fail(&e),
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
    for r in state::check(&m) {
        let (word, why) = match &r.status {
            Status::Holds => ("holds", ""),
            Status::Differs(w) => ("next update", w.as_str()),
            Status::Kept(w) => ("kept", w.as_str()),
            Status::Reboot(w) => ("reboot", w.as_str()),
            Status::Blocked(w) => ("blocked", w.as_str()),
        };
        open |= matches!(
            r.status,
            Status::Differs(_) | Status::Reboot(_) | Status::Blocked(_)
        );
        if why.is_empty() {
            println!("{:<10} {word}", r.name);
        } else {
            println!("{:<10} {word}: {why}", r.name);
        }
    }
    if check && open {
        ExitCode::from(EXIT_FAILED)
    } else {
        ExitCode::SUCCESS
    }
}

#[cfg(test)]
mod tests {
    use super::home_of;
    use std::path::PathBuf;

    #[test]
    fn finds_a_users_home() {
        let p = "root:x:0:0::/root:/bin/bash\nsaman:x:1000:1000:Saman:/home/saman:/bin/bash\nbad:line\n";
        assert_eq!(home_of(p, "saman"), Some(PathBuf::from("/home/saman")));
        assert_eq!(home_of(p, "nobody"), None);
        assert_eq!(home_of(p, "bad"), None);
    }
}
