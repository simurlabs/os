//! Ctrl+C and termination while the system is half changed (audit SY-11).
//!
//! Ctrl+C reaches the terminal's whole foreground process group: pacman
//! and `simurvan update` alike. pacman holds it off while it commits a
//! transaction; simurvan, with the default action, died at once. The
//! update journal then stayed at `pacman`, the fallback stayed the boot
//! default, and no post snapshot, health check or undo happened until the
//! next boot, while the user went on working on a system nobody had
//! checked, and the next `simurvan update` refused until `--recover`.
//! `systemctl stop` of a unit running an update (SIGTERM) did the same.
//!
//! So from the moment an update starts changing the system until its
//! verdict (kept or undone) is reached, SIGINT and SIGTERM are only noted
//! ([`Deferred`]); the run goes on and says, once pacman is done, that it
//! is finishing first. Outside such a stretch they end the process as
//! before. SIGKILL cannot be held off, and a hangup (the terminal gone)
//! still ends the run: the messages that follow would go to a terminal
//! that is not there. Both leave the journal, and the next boot finishes
//! the update (ADR 0009).
//!
//! The handlers are installed once, on first use, through `signal-hook`
//! (the workspace forbids `unsafe`): one notes the signal, the other runs
//! the signal's default action (the process ends with that signal, as it
//! did) whenever no stretch is under way. A signal the process was started
//! with ignored keeps being ignored: no handler is installed for it.

use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock, PoisonError};

/// The signals held off: Ctrl+C, and the stop of a service or a `kill`.
const HELD: [i32; 2] = [signal_hook::consts::SIGINT, signal_hook::consts::SIGTERM];

/// The installed handlers' shared state.
struct Handlers {
    /// Whether a held-off signal ends the process (no stretch under way).
    ends: Arc<AtomicBool>,
    /// The last held-off signal that arrived during a stretch; 0: none.
    noted: Arc<AtomicUsize>,
}

/// How many [`Deferred`] stretches are under way, nested or not.
static DEPTH: Mutex<usize> = Mutex::new(0);

/// The handlers, installed on first use. `None` when they could not be
/// installed: the signals then keep their default action, as before.
fn handlers() -> Option<&'static Handlers> {
    static HANDLERS: OnceLock<Option<Handlers>> = OnceLock::new();
    HANDLERS
        .get_or_init(|| {
            let h = Handlers {
                ends: Arc::new(AtomicBool::new(true)),
                noted: Arc::new(AtomicUsize::new(0)),
            };
            let ignored = ignored_signals();
            for sig in HELD {
                // A signal this process was started with ignored (a script's
                // background job ignores SIGINT) cannot cut anything off:
                // it stays ignored, untouched.
                if ignored & (1 << (sig - 1)) != 0 {
                    continue;
                }
                // Noted first, so a signal that ends the process is never
                // one a stretch would have wanted to know about.
                let noted = signal_hook::flag::register_usize(
                    sig,
                    Arc::clone(&h.noted),
                    usize::try_from(sig).unwrap_or_default(),
                );
                let ends = signal_hook::flag::register_conditional_default(sig, Arc::clone(&h.ends));
                if let Err(e) = noted.and(ends) {
                    eprintln!(
                        "simurvan: warning: Ctrl+C cannot be held off during the update ({e}); if it is pressed while pacman runs, the next boot finishes the update"
                    );
                    return None;
                }
            }
            Some(h)
        })
        .as_ref()
}

/// The signals this process ignores, as the kernel's mask (bit N-1 for
/// signal N), from `SigIgn` in `/proc/self/status`; 0 when it cannot be
/// read. Read before any handler is installed: what it says then is what
/// the process was started with.
fn ignored_signals() -> u64 {
    std::fs::read_to_string("/proc/self/status")
        .ok()
        .and_then(|s| {
            s.lines()
                .find_map(|l| l.strip_prefix("SigIgn:"))
                .and_then(|m| u64::from_str_radix(m.trim(), 16).ok())
        })
        .unwrap_or(0)
}

/// A stretch during which SIGINT and SIGTERM do not end the process. It
/// ends when the value is dropped.
#[derive(Debug)]
#[must_use = "the signals are held off only while this value lives"]
pub(crate) struct Deferred {
    _private: (),
}

/// Hold SIGINT and SIGTERM off until the returned value is dropped.
pub(crate) fn defer() -> Deferred {
    if let Some(h) = handlers() {
        let mut depth = DEPTH.lock().unwrap_or_else(PoisonError::into_inner);
        if *depth == 0 {
            h.noted.store(0, Ordering::SeqCst);
            h.ends.store(false, Ordering::SeqCst);
        }
        *depth += 1;
    }
    Deferred { _private: () }
}

impl Deferred {
    /// The signal that arrived during this stretch and was held off, if
    /// one did (its number: 2 for SIGINT, 15 for SIGTERM).
    pub(crate) fn noted(&self) -> Option<i32> {
        let n = handlers()?.noted.load(Ordering::SeqCst);
        i32::try_from(n).ok().filter(|n| *n != 0)
    }
}

impl Drop for Deferred {
    fn drop(&mut self) {
        let Some(h) = handlers() else { return };
        let mut depth = DEPTH.lock().unwrap_or_else(PoisonError::into_inner);
        *depth = depth.saturating_sub(1);
        if *depth == 0 {
            h.ends.store(true, Ordering::SeqCst);
        }
    }
}

/// The name of a held-off signal, for messages.
pub(crate) fn name(sig: i32) -> &'static str {
    if sig == signal_hook::consts::SIGINT {
        "Ctrl+C (SIGINT)"
    } else {
        "SIGTERM"
    }
}
