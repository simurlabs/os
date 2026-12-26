//! What wakes `simurvan status --watch` to read Wi-Fi and the power
//! profile again (ADR 0332).
//!
//! Those two come from helper programs (`nmcli`, `powerprofilesctl`), and
//! a program started on a clock wakes the machine whether or not anything
//! changed. Both daemons say on the system bus when they change, so the
//! watch reads them once at the start and then only when one of them
//! speaks: `NetworkManager`'s state or its own properties (the radio, the
//! connection in use), power-profiles-daemon's properties under either
//! of its names, or one of those names coming onto the bus or leaving it
//! (the daemon started late, restarted, stopped). A signal only says
//! "read again"; what is shown is always what the programs then say.
//!
//! The signal strength of the network in use is not followed here: the
//! shell reads it live from `NetworkManager` itself (Quickshell's
//! Networking), and this reading is its fallback.

use std::sync::mpsc::{Receiver, Sender, channel};
use std::time::Duration;

pub const NETWORK_MANAGER: &str = "org.freedesktop.NetworkManager";
const NM_PATH: &str = "/org/freedesktop/NetworkManager";
/// power-profiles-daemon's name before 0.20 and after it; both may be
/// owned at once (the old one kept as an alias).
pub const POWER_PROFILES: [&str; 2] = [
    "net.hadess.PowerProfiles",
    "org.freedesktop.UPower.PowerProfiles",
];
const PROPERTIES: &str = "org.freedesktop.DBus.Properties";

/// Signals that arrive together (a connection going up changes several
/// properties at once) are read as one.
pub const SETTLE: Duration = Duration::from_millis(250);

/// Every bus signal that means Wi-Fi or the power profile may have
/// changed.
///
/// # Errors
///
/// Fails only when a rule cannot be built (a malformed constant).
pub fn rules() -> zbus::Result<Vec<zbus::MatchRule<'static>>> {
    let signal = || zbus::MatchRule::builder().msg_type(zbus::message::Type::Signal);
    let mut rules = vec![
        signal()
            .sender(NETWORK_MANAGER)?
            .path(NM_PATH)?
            .interface(PROPERTIES)?
            .member("PropertiesChanged")?
            .build(),
        signal()
            .sender(NETWORK_MANAGER)?
            .path(NM_PATH)?
            .interface(NETWORK_MANAGER)?
            .member("StateChanged")?
            .build(),
    ];
    for name in POWER_PROFILES {
        rules.push(
            signal()
                .sender(name)?
                .interface(PROPERTIES)?
                .member("PropertiesChanged")?
                .build(),
        );
    }
    for name in std::iter::once(NETWORK_MANAGER).chain(POWER_PROFILES) {
        rules.push(
            signal()
                .sender("org.freedesktop.DBus")?
                .interface("org.freedesktop.DBus")?
                .member("NameOwnerChanged")?
                .arg(0, name)?
                .build(),
        );
    }
    Ok(rules)
}

/// Whether to read the helper programs now: when the bus said something
/// changed, or, only where there is no bus to listen to, on the old clock.
#[must_use]
pub fn helpers_due(woken: bool, polling: bool, since: Duration, every: Duration) -> bool {
    woken || (polling && since >= every)
}

/// Listen on the system bus. `None` when there is no bus (a container, a
/// test run); the watch then falls back to reading on a clock.
#[must_use]
pub fn listen() -> Option<Receiver<()>> {
    let address = std::env::var("SIMURVAN_STATUS_BUS")
        .ok()
        .filter(|a| !a.is_empty());
    let conn = match address {
        Some(a) => zbus::blocking::connection::Builder::address(a.as_str())
            .and_then(zbus::blocking::connection::Builder::build),
        None => zbus::blocking::Connection::system(),
    }
    .ok()?;
    let (tx, rx) = channel();
    for rule in rules().ok()? {
        let events = zbus::blocking::MessageIterator::for_match_rule(rule, &conn, None).ok()?;
        forward(events, tx.clone());
    }
    Some(rx)
}

fn forward(events: zbus::blocking::MessageIterator, tx: Sender<()>) {
    std::thread::spawn(move || {
        for _ in events.flatten() {
            if tx.send(()).is_err() {
                return;
            }
        }
    });
}

/// Wait up to `tick` for a signal; `Some(true)` woken, `Some(false)` the
/// tick passed, `None` the bus went away. Signals arriving within
/// [`SETTLE`] of the first are taken with it.
#[must_use]
pub fn wait(rx: &Receiver<()>, tick: Duration) -> Option<bool> {
    use std::sync::mpsc::RecvTimeoutError;
    match rx.recv_timeout(tick) {
        Ok(()) => {
            while rx.recv_timeout(SETTLE).is_ok() {}
            Some(true)
        }
        Err(RecvTimeoutError::Timeout) => Some(false),
        Err(RecvTimeoutError::Disconnected) => None,
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, reason = "a malformed rule fails the test loudly")]
    use super::*;

    #[test]
    fn helpers_are_read_when_the_bus_speaks_never_on_a_clock() {
        let long = Duration::from_secs(3600);
        let every = Duration::from_secs(30);
        // With a bus: an hour of silence reads nothing; a signal reads.
        assert!(!helpers_due(false, false, long, every));
        assert!(helpers_due(true, false, Duration::ZERO, every));
        // No bus at all: the old clock, as the fallback.
        assert!(!helpers_due(false, true, Duration::from_secs(29), every));
        assert!(helpers_due(false, true, every, every));
    }

    #[test]
    fn the_rules_follow_network_manager_and_both_power_profile_names() {
        let rules: Vec<String> = rules()
            .expect("rules")
            .iter()
            .map(ToString::to_string)
            .collect();
        let has = |needle: &[&str]| rules.iter().any(|r| needle.iter().all(|n| r.contains(n)));
        assert!(has(&[
            "sender='org.freedesktop.NetworkManager'",
            "member='PropertiesChanged'"
        ]));
        assert!(has(&[
            "sender='org.freedesktop.NetworkManager'",
            "member='StateChanged'"
        ]));
        for name in POWER_PROFILES {
            assert!(has(&[
                &format!("sender='{name}'"),
                "member='PropertiesChanged'"
            ]));
            assert!(has(&[
                "member='NameOwnerChanged'",
                &format!("arg0='{name}'")
            ]));
        }
        assert!(has(&[
            "member='NameOwnerChanged'",
            "arg0='org.freedesktop.NetworkManager'"
        ]));
        // Signals only, never a method call or a reply.
        assert!(rules.iter().all(|r| r.contains("type='signal'")));
    }

    #[test]
    fn a_burst_of_signals_is_one_read_and_silence_is_a_tick() {
        let (tx, rx) = channel();
        for _ in 0..5 {
            tx.send(()).expect("send");
        }
        assert_eq!(wait(&rx, Duration::from_millis(10)), Some(true));
        assert_eq!(wait(&rx, Duration::from_millis(10)), Some(false));
        drop(tx);
        assert_eq!(wait(&rx, Duration::from_millis(10)), None);
    }
}
