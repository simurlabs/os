//! Battery from `/sys/class/power_supply`.

use crate::{Host, Runner};
use serde::Serialize;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum State {
    Charging,
    Discharging,
    Full,
    NotCharging,
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Battery {
    pub percent: u8,
    pub state: State,
    /// Minutes until empty (discharging) or full (charging), when the
    /// battery reports enough to estimate it.
    pub minutes: Option<u32>,
    /// Whether the island should warn: 15% or less and not charging.
    pub low: bool,
}

/// Percent at or below which the battery counts as low.
pub const LOW_PERCENT: u8 = 15;

/// Read the first battery (`type` = `Battery`, `scope` not `Device`), or
/// `None` on a machine without one.
pub fn read<R: Runner>(host: &Host<R>) -> Option<Battery> {
    let dir = host.sys("/sys/class/power_supply");
    let mut names: Vec<_> = std::fs::read_dir(&dir)
        .ok()?
        .filter_map(Result::ok)
        .map(|e| e.file_name())
        .collect();
    names.sort();
    for name in names {
        let base = dir.join(&name);
        let get = |f: &str| {
            std::fs::read_to_string(base.join(f))
                .ok()
                .map(|s| s.trim().to_owned())
        };
        if get("type").as_deref() != Some("Battery") {
            continue;
        }
        // Peripheral batteries (mice, headsets) report scope=Device.
        if get("scope").as_deref() == Some("Device") {
            continue;
        }
        if get("present").as_deref() == Some("0") {
            continue;
        }
        return parse(&|f| get(f));
    }
    None
}

fn num(s: Option<String>) -> Option<u64> {
    s?.parse().ok()
}

fn parse(get: &dyn Fn(&str) -> Option<String>) -> Option<Battery> {
    let state = match get("status").as_deref() {
        Some("Charging") => State::Charging,
        Some("Discharging") => State::Discharging,
        Some("Full") => State::Full,
        Some("Not charging") => State::NotCharging,
        _ => State::Unknown,
    };

    // Prefer energy (µWh, µW); some batteries only report charge (µAh, µA).
    let (now, full, rate) = match (num(get("energy_now")), num(get("energy_full"))) {
        (Some(n), Some(f)) => (Some(n), Some(f), num(get("power_now"))),
        _ => (
            num(get("charge_now")),
            num(get("charge_full")),
            num(get("current_now")),
        ),
    };

    let percent = match num(get("capacity")) {
        Some(c) => c.min(100),
        None => match (now, full) {
            (Some(n), Some(f)) if f > 0 => (n.saturating_mul(100) / f).min(100),
            _ => return None,
        },
    };
    let percent = u8::try_from(percent).unwrap_or(100);

    let minutes = match (state, now, full, rate) {
        (_, _, _, None | Some(0)) => None,
        (State::Discharging, Some(n), _, Some(r)) => Some(n.saturating_mul(60) / r),
        (State::Charging, Some(n), Some(f), Some(r)) => {
            Some(f.saturating_sub(n).saturating_mul(60) / r)
        }
        _ => None,
    };
    // Ignore nonsense estimates (a rate spike right after plugging in).
    let minutes = minutes
        .filter(|m| *m > 0 && *m < 48 * 60)
        .and_then(|m| u32::try_from(m).ok());

    Some(Battery {
        percent,
        state,
        minutes,
        low: percent <= LOW_PERCENT && state != State::Charging && state != State::Full,
    })
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::exec::fake::Script;
    use std::path::Path;

    fn host(root: &Path) -> Host<Script> {
        Host {
            root: root.to_owned(),
            runner: Script::default(),
            state_dir: root.join("state"),
            runtime_dir: Some(root.join("run")),
        }
    }

    fn supply(root: &Path, name: &str, files: &[(&str, &str)]) {
        let d = root.join("sys/class/power_supply").join(name);
        std::fs::create_dir_all(&d).ok();
        for (f, v) in files {
            std::fs::write(d.join(f), format!("{v}\n")).ok();
        }
    }

    #[test]
    fn no_power_supply_dir_means_no_battery() {
        let t = tempfile::tempdir().ok();
        let t = t.expect("temp dir");
        assert_eq!(read(&host(t.path())), None);
    }

    #[test]
    fn discharging_with_energy_estimates_time_left() {
        let t = tempfile::tempdir().expect("temp dir");
        supply(t.path(), "AC", &[("type", "Mains"), ("online", "0")]);
        supply(
            t.path(),
            "BAT0",
            &[
                ("type", "Battery"),
                ("status", "Discharging"),
                ("capacity", "78"),
                ("energy_now", "39000000"),
                ("energy_full", "50000000"),
                ("power_now", "10000000"),
            ],
        );
        let b = read(&host(t.path()));
        assert_eq!(
            b,
            Some(Battery {
                percent: 78,
                state: State::Discharging,
                minutes: Some(234),
                low: false
            })
        );
    }

    #[test]
    fn charging_with_charge_counters_estimates_time_to_full() {
        let t = tempfile::tempdir().expect("temp dir");
        supply(
            t.path(),
            "BAT1",
            &[
                ("type", "Battery"),
                ("status", "Charging"),
                ("charge_now", "2000000"),
                ("charge_full", "4000000"),
                ("current_now", "2000000"),
            ],
        );
        let b = read(&host(t.path()));
        assert_eq!(b.as_ref().map(|b| b.percent), Some(50));
        assert_eq!(b.as_ref().and_then(|b| b.minutes), Some(60));
        assert_eq!(b.map(|b| b.low), Some(false));
    }

    #[test]
    fn low_only_when_not_charging() {
        let t = tempfile::tempdir().expect("temp dir");
        supply(
            t.path(),
            "BAT0",
            &[
                ("type", "Battery"),
                ("status", "Discharging"),
                ("capacity", "12"),
            ],
        );
        assert_eq!(read(&host(t.path())).map(|b| b.low), Some(true));
        supply(t.path(), "BAT0", &[("status", "Charging")]);
        assert_eq!(read(&host(t.path())).map(|b| b.low), Some(false));
    }

    #[test]
    fn peripheral_batteries_are_skipped() {
        let t = tempfile::tempdir().expect("temp dir");
        supply(
            t.path(),
            "hidpp_battery_0",
            &[("type", "Battery"), ("scope", "Device"), ("capacity", "5")],
        );
        assert_eq!(read(&host(t.path())), None);
    }

    #[test]
    fn absurd_estimates_are_dropped() {
        let t = tempfile::tempdir().expect("temp dir");
        supply(
            t.path(),
            "BAT0",
            &[
                ("type", "Battery"),
                ("status", "Discharging"),
                ("capacity", "90"),
                ("energy_now", "90000000"),
                ("energy_full", "100000000"),
                ("power_now", "1"),
            ],
        );
        assert_eq!(read(&host(t.path())).and_then(|b| b.minutes), None);
    }
}
