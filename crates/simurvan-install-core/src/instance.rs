//! One installer at a time (audit RX-IN-1).
//!
//! The guided install and an unattended one start by letting go of what an
//! earlier, interrupted run left behind ([`steps::release_previous`]): its
//! image unpacking, its keyring job, its mounts under [`Env::mnt`] and the
//! encrypted root. Done while another installer is still working (the live
//! system's motd names `simurvan-install` on every console), that ends the
//! running install and offers its disk again. [`claim`] takes a lock first
//! and lets go of an earlier run's leftovers only once it holds it. The
//! lock stays held until the process exits, or, in the guided install,
//! until *Done* shows an install that finished and let go of its disk
//! (nothing of it is left for a second installer to end, and the repair
//! may open the new system from another console). A second installer is refused
//! and names the one that is running. The kernel drops an `flock` when its
//! holder exits, however it ends, so a run that crashed or was killed never
//! leaves the lock behind.

use crate::steps::{self, Env};
use simurvan_system::{Exec, Machine};
use std::io::{Read as _, Seek as _, Write as _};
use std::os::unix::fs::OpenOptionsExt as _;

/// The lock file: on the live system's `/run` (RAM, root's alone to write).
/// It holds the PID and terminal of the installer that holds the lock.
pub const LOCK: &str = "/run/simurvan/installer.lock";

/// The installer lock, held for as long as this value lives: closing the
/// file lets go of it.
#[derive(Debug)]
pub struct Held {
    _file: std::fs::File,
}

/// Take the installer lock for `holder` (this process, as a second
/// installer names it: [`this_process`]), then let go of what an earlier,
/// interrupted run left behind.
///
/// # Errors
///
/// Another installer holds the lock (named, when it said who it is), or the
/// lock file cannot be made or locked. Nothing has been touched then.
pub fn claim<E: Exec>(m: &Machine<E>, env: &Env, holder: &str) -> Result<Held, String> {
    let held = take(m, holder)?;
    steps::release_previous(m, env);
    Ok(held)
}

/// The lock alone: taken without waiting, and `holder` written into it.
fn take<E: Exec>(m: &Machine<E>, holder: &str) -> Result<Held, String> {
    let path = m.path(LOCK);
    let said = |e: &dyn std::fmt::Display| format!("{}: {e}", path.display());
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    }
    // Opened without truncating: the holder's name stays readable until
    // this process holds the lock. A link in its place is never followed.
    let mut f = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .custom_flags(rustix::fs::OFlags::NOFOLLOW.bits().cast_signed())
        .mode(0o600)
        .open(&path)
        .map_err(|e| said(&e))?;
    match rustix::fs::flock(&f, rustix::fs::FlockOperation::NonBlockingLockExclusive) {
        Ok(()) => {}
        Err(rustix::io::Errno::WOULDBLOCK) => {
            let mut who = String::new();
            // An unreadable name still refuses; it only goes unsaid.
            let _ = f.read_to_string(&mut who);
            let who = who.trim();
            let named = if who.is_empty() {
                String::new()
            } else {
                format!(" ({who})")
            };
            return Err(format!(
                "another installer is running{named}: let it finish, or leave it, before starting the installer again"
            ));
        }
        Err(e) => return Err(said(&e)),
    }
    f.set_len(0)
        .and_then(|()| f.rewind())
        .and_then(|()| writeln!(f, "{holder}"))
        .map_err(|e| said(&e))?;
    Ok(Held { _file: f })
}

/// This process as a second installer names it: its PID and the terminal
/// it was started on.
pub fn this_process() -> String {
    let tty = std::fs::read_link("/proc/self/fd/0")
        .map_or_else(|_| "no terminal".to_owned(), |p| p.display().to_string());
    format!("pid {} on {tty}", std::process::id())
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir cannot be made"
    )]
    use super::*;
    use crate::fake::Script;

    fn machine(root: &std::path::Path) -> Machine<Script> {
        Machine {
            root: root.to_owned(),
            exec: Script::default().lenient(),
            arch: simurvan_system::Arch::X86_64,
        }
    }

    /// Audit RX-IN-1: a second installer started while one runs is refused
    /// before it touches anything; the first run's unpacking, mounts and
    /// encrypted root are left alone.
    #[test]
    fn a_second_installer_is_refused_and_leaves_the_running_install_alone() {
        let t = tempfile::tempdir().expect("temp dir");
        let first = machine(t.path());
        let held = claim(&first, &Env::default(), "pid 41 on /dev/tty1").expect("first");
        assert!(
            first
                .exec
                .seen()
                .iter()
                .any(|c| c.starts_with("umount -R /mnt")),
            "the first installer lets go of an earlier run's leftovers: {:?}",
            first.exec.seen()
        );

        let second = machine(t.path());
        let r = claim(&second, &Env::default(), "pid 42 on /dev/tty2");
        assert_eq!(
            r.as_ref().map(|_| ()),
            Err(&"another installer is running (pid 41 on /dev/tty1): let it finish, or leave it, before starting the installer again".to_owned()),
        );
        assert!(
            second.exec.seen().is_empty(),
            "the second installer ran {:?}",
            second.exec.seen()
        );

        // Once the first one ends, however it ends, the next one starts.
        drop(held);
        let third = machine(t.path());
        claim(&third, &Env::default(), "pid 43 on /dev/tty2").expect("after the first");
        assert_eq!(
            std::fs::read_to_string(t.path().join(LOCK.trim_start_matches('/'))).expect("lock"),
            "pid 43 on /dev/tty2\n"
        );
    }

    /// A name left in the file by a run that ended (the lock itself went
    /// with it) holds nothing up.
    #[test]
    fn a_name_left_by_an_ended_run_holds_nothing_up() {
        let t = tempfile::tempdir().expect("temp dir");
        let lock = t.path().join(LOCK.trim_start_matches('/'));
        std::fs::create_dir_all(lock.parent().expect("parent")).expect("run");
        std::fs::write(
            &lock,
            "pid 7 on /dev/tty1, a much longer name than the next\n",
        )
        .expect("old");
        let m = machine(t.path());
        let _held = claim(&m, &Env::default(), "pid 8 on /dev/tty1").expect("claim");
        assert_eq!(
            std::fs::read_to_string(&lock).expect("lock"),
            "pid 8 on /dev/tty1\n"
        );
    }

    /// A link planted where the lock goes is not followed.
    #[test]
    fn a_link_in_place_of_the_lock_is_refused() {
        let t = tempfile::tempdir().expect("temp dir");
        let lock = t.path().join(LOCK.trim_start_matches('/'));
        std::fs::create_dir_all(lock.parent().expect("parent")).expect("run");
        let target = t.path().join("elsewhere");
        std::os::unix::fs::symlink(&target, &lock).expect("link");
        let m = machine(t.path());
        assert!(claim(&m, &Env::default(), "pid 9 on /dev/tty1").is_err());
        assert!(!target.exists());
        assert_eq!(m.exec.seen(), Vec::<String>::new());
    }
}
