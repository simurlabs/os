//! Ctrl+C, SIGTERM and a hangup while an update changes the system (audit
//! SY-11, ADR 0120; audit RX-SY-1, ADR 0154).
//!
//! Ctrl+C goes to the terminal's whole foreground process group, pacman
//! and `simurvan update` alike. pacman finishes a transaction it is
//! committing; simurvan, with the default action, died at once, so the
//! journal stayed at `pacman`, the fallback stayed the boot default, and
//! there was no post snapshot, health check or undo until the next boot,
//! while the person went on working on a system nobody had checked. A
//! `systemctl stop` (SIGTERM) of a unit running an update did the same.
//!
//! A hangup (the terminal window closed, an SSH link dropped) is the same
//! case: the kernel sends SIGHUP to the terminal's foreground group, and
//! pacman takes it as it takes Ctrl+C. When it ended simurvan, the machine
//! kept running for as long as anyone liked with the journal at `pacman`,
//! and the next boot's recovery undid every change made in `@` since the
//! pre snapshot, the person's own included (audit RX-SY-1).
//!
//! While a [`Hold`] lives, SIGINT, SIGTERM and SIGHUP are only noted: the
//! update stops cleanly at its last point before pacman when one came by
//! then, and once pacman has run it is carried to its verdict (kept, or
//! undone) in the same run. With no hold they end the process as before
//! (the default action). SIGKILL cannot be held; it leaves the journal for
//! the next boot (ADR 0009, ADR 0154). A signal the process was started
//! with ignored (`nohup`) stays ignored: no handler is installed for it,
//! so pacman and every other child inherit it as before. Messages in the
//! held window go through [`crate::warn`], which never panics on a
//! terminal that is gone.
//!
//! Programs the update runs with their output captured ([`crate::Exec::output`]:
//! snapper, btrfs, mkinitcpio) start in a process group of their own while
//! a hold lives, so a Ctrl+C does not stop the undo half way either; pacman
//! runs attached to the terminal ([`crate::Exec::live`]), takes Ctrl+C
//! itself and finishes a transaction it is committing.
//!
//! The handlers are installed once, on first use, through `signal-hook`
//! (the workspace forbids `unsafe`).

use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock, PoisonError};

/// The signals a [`Hold`] holds: Ctrl+C, a service stop or `kill`, and a
/// hangup of the terminal.
const HELD: [i32; 3] = [
    signal_hook::consts::SIGINT,
    signal_hook::consts::SIGTERM,
    signal_hook::consts::SIGHUP,
];

/// The handlers' state, shared with the signal handlers.
#[derive(Debug)]
struct Handlers {
    /// Whether a held signal takes its default action (no hold lives).
    default_action: Arc<AtomicBool>,
    /// The last held signal that came while a hold lived; 0 for none.
    noted: Arc<AtomicUsize>,
}

/// How many holds live (nested holds share one stretch).
static HOLDS: Mutex<usize> = Mutex::new(0);

/// The handlers, installed on first use; `None` when they could not be
/// installed, and the signals then keep their default action.
fn handlers() -> Option<&'static Handlers> {
    static HANDLERS: OnceLock<Option<Handlers>> = OnceLock::new();
    HANDLERS
        .get_or_init(|| {
            let h = Handlers {
                default_action: Arc::new(AtomicBool::new(true)),
                noted: Arc::new(AtomicUsize::new(0)),
            };
            let ignored = ignored_mask(&std::fs::read_to_string("/proc/self/status").unwrap_or_default());
            for sig in HELD {
                if ignored & (1 << (sig - 1)) != 0 {
                    continue;
                }
                // Noted first, then the default action when no hold lives:
                // the process then ends by the signal, as it always did.
                let noted = signal_hook::flag::register_usize(
                    sig,
                    Arc::clone(&h.noted),
                    usize::try_from(sig).unwrap_or_default(),
                );
                let default =
                    signal_hook::flag::register_conditional_default(sig, Arc::clone(&h.default_action));
                if let Err(e) = noted.and(default) {
                    crate::warn(&format!(
                        "simurvan: warning: Ctrl+C and a hangup cannot be held during this update ({e}); one while pacman runs leaves the update for the next boot to finish"
                    ));
                    return None;
                }
            }
            Some(h)
        })
        .as_ref()
}

/// The signals a process ignores, as the kernel's mask (bit N-1 for signal
/// N), from the `SigIgn:` line of `/proc/self/status` (`status`); 0 when
/// there is none. Read before any handler is installed, so it is what the
/// process was started with.
fn ignored_mask(status: &str) -> u64 {
    status
        .lines()
        .find_map(|l| l.strip_prefix("SigIgn:"))
        .and_then(|m| u64::from_str_radix(m.trim(), 16).ok())
        .unwrap_or(0)
}

/// While it lives, SIGINT, SIGTERM and SIGHUP do not end the process;
/// they are noted ([`noted`]). Dropping the last hold gives them their
/// default action back.
#[derive(Debug)]
#[must_use = "the signals are held only while the hold lives"]
pub struct Hold {
    _private: (),
}

/// Hold SIGINT, SIGTERM and SIGHUP until the returned value is dropped. The first
/// of nested holds starts a new stretch: what was noted before is
/// forgotten.
pub fn hold() -> Hold {
    let mut holds = HOLDS.lock().unwrap_or_else(PoisonError::into_inner);
    if let Some(h) = handlers()
        && *holds == 0
    {
        h.noted.store(0, Ordering::SeqCst);
        h.default_action.store(false, Ordering::SeqCst);
    }
    *holds += 1;
    Hold { _private: () }
}

/// Whether a hold lives now: the programs an update starts then get a
/// process group of their own (`System::output`).
pub fn held() -> bool {
    *HOLDS.lock().unwrap_or_else(PoisonError::into_inner) > 0
}

/// The held signal that came since the current stretch of holds began, if
/// one did (2 for SIGINT, 15 for SIGTERM, 1 for SIGHUP). [`crate::Exec::interrupted`]
/// reads it for the real machine.
pub fn noted() -> Option<i32> {
    let n = handlers()?.noted.load(Ordering::SeqCst);
    i32::try_from(n).ok().filter(|n| *n != 0)
}

impl Drop for Hold {
    fn drop(&mut self) {
        let mut holds = HOLDS.lock().unwrap_or_else(PoisonError::into_inner);
        *holds = holds.saturating_sub(1);
        if *holds == 0
            && let Some(h) = handlers()
        {
            h.default_action.store(true, Ordering::SeqCst);
        }
    }
}

/// A held signal in words, for messages.
pub fn name(sig: i32) -> &'static str {
    match sig {
        signal_hook::consts::SIGINT => "Ctrl+C (SIGINT)",
        signal_hook::consts::SIGHUP => "a hangup of the terminal (SIGHUP)",
        _ => "SIGTERM",
    }
}

/// Whether this process ignores `sig` (it was started so, and no handler
/// was installed for it): a test that sends it would prove nothing. A
/// shell's background job starts with SIGINT ignored.
#[cfg(test)]
pub(crate) fn ignored(sig: i32) -> bool {
    let status = std::fs::read_to_string("/proc/self/status").unwrap_or_default();
    ignored_mask(&status) & (1 << (sig - 1)) != 0
}

/// Taken by each test that sends a real signal, so two never overlap and
/// each reads its own in [`noted`].
#[cfg(test)]
static SENDING: Mutex<()> = Mutex::new(());

/// [`SENDING`], with what the test before it sent forgotten. A stretch of
/// holds outlives a sending test while another test holds (an update or a
/// recovery run beside it), and [`hold`] then keeps the old note: the next
/// sending test would read a signal it never sent.
#[cfg(test)]
pub(crate) fn sending() -> std::sync::MutexGuard<'static, ()> {
    let one = SENDING.lock().unwrap_or_else(PoisonError::into_inner);
    if let Some(h) = handlers() {
        h.noted.store(0, Ordering::SeqCst);
    }
    one
}

/// The first held signal this process does not ignore, for a test to send.
#[cfg(test)]
pub(crate) fn sendable() -> Option<i32> {
    HELD.into_iter().find(|s| !ignored(*s))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_ignored_signal_is_read_from_the_kernels_mask() {
        // SIGINT (2) ignored: bit 1.
        let status = "Name:\tx\nSigIgn:\t0000000000000002\nSigCgt:\t0\n";
        assert_eq!(ignored_mask(status) & (1 << 1), 2);
        assert_eq!(ignored_mask(status) & (1 << 14), 0);
        assert_eq!(ignored_mask("Name:\tx\n"), 0);
    }

    /// Audit SY-11: a Ctrl+C while a hold lives is noted and does not end
    /// the process.
    #[test]
    fn a_ctrl_c_during_a_hold_is_noted_and_does_not_end_the_process() {
        let _one = sending();
        let h = hold();
        assert!(held());
        // Each held signal this process was not started ignoring.
        let sent: Vec<i32> = HELD.into_iter().filter(|s| !ignored(*s)).collect();
        assert!(!sent.is_empty(), "SIGINT, SIGTERM and SIGHUP all ignored");
        for sig in sent {
            assert!(signal_hook::low_level::raise(sig).is_ok());
            assert_eq!(noted(), Some(sig));
        }
        assert_eq!(name(signal_hook::consts::SIGINT), "Ctrl+C (SIGINT)");
        assert_eq!(name(signal_hook::consts::SIGTERM), "SIGTERM");
        assert_eq!(
            name(signal_hook::consts::SIGHUP),
            "a hangup of the terminal (SIGHUP)"
        );
        drop(h);
    }
}
