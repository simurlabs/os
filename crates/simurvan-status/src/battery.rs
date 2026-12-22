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

/// Read the machine's batteries (`type` = `Battery`, `scope` not
/// `Device`) as one, or `None` on a machine without one. Dual-battery
/// laptops (`ThinkPad`s with `BAT0` and `BAT1`) drain one pack first, so
/// every pack counts: see [`combine`].
pub fn read<R: Runner>(host: &Host<R>) -> Option<Battery> {
    let packs: Vec<Pack> = supplies(host)?
        .filter(|s| s.is("Battery") && s.get("present").as_deref() != Some("0"))
        .map(|s| pack(&|f| s.get(f)))
        .collect();
    combine(&packs)
}

/// Whether the machine runs on an external supply: a mains adapter or a
/// USB (Type-C) charger the kernel reports `online`. `None` when it lists
/// none, as some batteries' firmware does; then only the battery's own
/// state can tell (ADR 0261).
pub fn on_mains<R: Runner>(host: &Host<R>) -> Option<bool> {
    let online: Vec<bool> = supplies(host)?
        .filter(|s| s.is("Mains") || s.is("USB"))
        .filter_map(|s| s.get("online"))
        .map(|v| v != "0")
        .collect();
    (!online.is_empty()).then(|| online.contains(&true))
}

/// Whether the machine has a battery of its own, readable or not yet: a
/// pack whose driver still loads, or whose level is briefly unreadable,
/// still counts.
pub fn present<R: Runner>(host: &Host<R>) -> bool {
    supplies(host).is_some_and(|mut s| s.any(|x| x.is("Battery")))
}

/// One supply under `/sys/class/power_supply`.
struct Supply(std::path::PathBuf);

impl Supply {
    fn get(&self, f: &str) -> Option<String> {
        std::fs::read_to_string(self.0.join(f))
            .ok()
            .map(|s| s.trim().to_owned())
    }

    fn is(&self, kind: &str) -> bool {
        self.get("type").as_deref() == Some(kind)
    }
}

/// The machine's own supplies, by name. Peripherals (a mouse, a headset)
/// report `scope` `Device` and are left out.
fn supplies<R: Runner>(host: &Host<R>) -> Option<impl Iterator<Item = Supply>> {
    let dir = host.sys("/sys/class/power_supply");
    let mut paths: Vec<_> = std::fs::read_dir(&dir)
        .ok()?
        .filter_map(Result::ok)
        .map(|e| e.path())
        .collect();
    paths.sort();
    Some(
        paths
            .into_iter()
            .map(Supply)
            .filter(|s| s.get("scope").as_deref() != Some("Device")),
    )
}

fn num(s: Option<String>) -> Option<u64> {
    s?.parse().ok()
}

/// A rate (`power_now`, `current_now`) as its size. The kernel's ABI signs
/// a battery's current by its direction (negative while discharging), and
/// many fuel gauges do so for the power too; `status` already says which
/// way it flows.
fn rate(s: Option<String>) -> Option<u64> {
    s?.parse::<i64>().ok().map(i64::unsigned_abs)
}

/// What a pack's counters measure: energy (µWh, rate µW) or charge (µAh,
/// rate µA, for batteries that report only that).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Unit {
    Energy,
    Charge,
}

/// One battery pack as sysfs reports it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Pack {
    state: State,
    /// The pack's own percent (`capacity`).
    capacity: Option<u64>,
    /// Its counters: what they measure, now, full and the rate.
    counters: Option<(Unit, u64, u64, Option<u64>)>,
    /// Its voltage (µV), to count a charge-only pack as energy.
    voltage: Option<u64>,
}

impl Pack {
    /// The counters in energy, when they are or can be.
    fn energy(self) -> Option<(u64, u64, Option<u64>)> {
        match self.counters? {
            (Unit::Energy, now, full, rate) => Some((now, full, rate)),
            (Unit::Charge, now, full, rate) => {
                let v = self.voltage.filter(|v| *v > 0)?;
                let e = |x: u64| x.saturating_mul(v) / 1_000_000;
                Some((e(now), e(full), rate.map(e)))
            }
        }
    }

    /// The pack's percent: its own, else from its counters.
    fn percent(self) -> Option<u64> {
        self.capacity
            .map(|c| c.min(100))
            .or_else(|| match self.counters {
                Some((_, n, f, _)) if f > 0 => Some((n.saturating_mul(100) / f).min(100)),
                _ => None,
            })
    }
}

fn pack(get: &dyn Fn(&str) -> Option<String>) -> Pack {
    let state = match get("status").as_deref() {
        Some("Charging") => State::Charging,
        Some("Discharging") => State::Discharging,
        Some("Full") => State::Full,
        Some("Not charging") => State::NotCharging,
        _ => State::Unknown,
    };
    // Prefer energy (µWh, µW); some batteries only report charge (µAh, µA).
    let counters = match (num(get("energy_now")), num(get("energy_full"))) {
        (Some(n), Some(f)) => Some((Unit::Energy, n, f, rate(get("power_now")))),
        _ => match (num(get("charge_now")), num(get("charge_full"))) {
            (Some(n), Some(f)) => Some((Unit::Charge, n, f, rate(get("current_now")))),
            _ => None,
        },
    };
    Pack {
        state,
        capacity: num(get("capacity")),
        counters,
        voltage: num(get("voltage_now")),
    }
}

/// The packs as one battery.
///
/// One pack is read as it reports itself (its `capacity` first). Several
/// are summed: the percent is their stored energy against their full
/// energy, and the time left is that energy against their summed rate (the
/// pack in use draws, the other reports 0). When the packs' counters cannot
/// be added (one has none, or one has only charge and no voltage), the
/// percent is the packs' own percents, each counted once, and no time is
/// given. The state is the machine's: charging when any pack charges, else
/// discharging when any discharges, full when all are full, not charging
/// when any holds (a charge threshold), else unknown. `None` when there is
/// no pack, or a pack whose level cannot be read at all.
fn combine(packs: &[Pack]) -> Option<Battery> {
    let state = if packs.iter().any(|p| p.state == State::Charging) {
        State::Charging
    } else if packs.iter().any(|p| p.state == State::Discharging) {
        State::Discharging
    } else if !packs.is_empty() && packs.iter().all(|p| p.state == State::Full) {
        State::Full
    } else if packs.iter().any(|p| p.state == State::NotCharging) {
        State::NotCharging
    } else {
        State::Unknown
    };

    let (percent, counters) = match packs {
        [] => return None,
        [one] => (one.percent()?, one.counters.map(|(_, n, f, r)| (n, f, r))),
        _ => {
            if let Some(e) = packs.iter().map(|p| p.energy()).collect::<Option<Vec<_>>>() {
                let now: u64 = e.iter().map(|x| x.0).sum();
                let full: u64 = e.iter().map(|x| x.1).sum();
                let rate = e
                    .iter()
                    .map(|x| x.2)
                    .collect::<Option<Vec<_>>>()
                    .map(|r| r.iter().sum());
                if full == 0 {
                    return None;
                }
                (
                    (now.saturating_mul(100) / full).min(100),
                    Some((now, full, rate)),
                )
            } else {
                let each = packs
                    .iter()
                    .map(|p| p.percent())
                    .collect::<Option<Vec<_>>>()?;
                let n = u64::try_from(each.len()).ok()?;
                (each.iter().sum::<u64>() / n, None)
            }
        }
    };
    let percent = u8::try_from(percent).unwrap_or(100);

    let minutes = match (state, counters) {
        (_, None | Some((_, _, None | Some(0)))) => None,
        (State::Discharging, Some((n, _, Some(r)))) => Some(n.saturating_mul(60) / r),
        (State::Charging, Some((n, f, Some(r)))) => {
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
    fn on_mains_is_any_charger_online_and_unknown_without_one() {
        let t = tempfile::tempdir().expect("temp dir");
        assert_eq!(on_mains(&host(t.path())), None);
        supply(t.path(), "BAT0", &[("type", "Battery"), ("capacity", "50")]);
        supply(
            t.path(),
            "hidpp_battery_0",
            &[("type", "USB"), ("scope", "Device"), ("online", "1")],
        );
        assert_eq!(on_mains(&host(t.path())), None);
        supply(t.path(), "AC", &[("type", "Mains"), ("online", "0")]);
        assert_eq!(on_mains(&host(t.path())), Some(false));
        supply(
            t.path(),
            "ucsi-source-psy-USBC000:001",
            &[("type", "USB"), ("online", "1")],
        );
        assert_eq!(on_mains(&host(t.path())), Some(true));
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

    /// Dual-battery laptops (`ThinkPad`s with `BAT0` and `BAT1`) drain one pack
    /// first: only the first battery was read, so the island said 100%
    /// while the machine was at 50%, with that pack's time and no warning.
    #[test]
    fn every_system_battery_counts_toward_the_percent_and_the_time() {
        let t = tempfile::tempdir().expect("temp dir");
        supply(
            t.path(),
            "BAT0",
            &[
                ("type", "Battery"),
                ("status", "Not charging"),
                ("capacity", "100"),
                ("energy_now", "50000000"),
                ("energy_full", "50000000"),
                ("power_now", "0"),
            ],
        );
        supply(
            t.path(),
            "BAT1",
            &[
                ("type", "Battery"),
                ("status", "Discharging"),
                ("capacity", "0"),
                ("energy_now", "0"),
                ("energy_full", "50000000"),
                ("power_now", "10000000"),
            ],
        );
        assert_eq!(
            read(&host(t.path())),
            Some(Battery {
                percent: 50,
                state: State::Discharging,
                minutes: Some(300),
                low: false
            })
        );
        // Both packs low: the whole machine is low, with both packs' energy
        // against the total drain (10 Wh + 4 Wh at 7 W: 120 minutes).
        supply(
            t.path(),
            "BAT0",
            &[("capacity", "20"), ("energy_now", "10000000")],
        );
        supply(
            t.path(),
            "BAT1",
            &[
                ("capacity", "8"),
                ("energy_now", "4000000"),
                ("power_now", "7000000"),
            ],
        );
        assert_eq!(
            read(&host(t.path())),
            Some(Battery {
                percent: 14,
                state: State::Discharging,
                minutes: Some(120),
                low: true
            })
        );
        // One pack charging: the machine is charging.
        supply(t.path(), "BAT0", &[("status", "Charging")]);
        assert_eq!(
            read(&host(t.path())).map(|b| b.state),
            Some(State::Charging)
        );
    }

    /// A pack without energy or charge counters: the packs' own percents,
    /// each counted once, and no time left (it cannot be told).
    #[test]
    fn packs_without_counters_average_their_percents() {
        let t = tempfile::tempdir().expect("temp dir");
        for (name, cap) in [("BAT0", "90"), ("BAT1", "30")] {
            supply(
                t.path(),
                name,
                &[
                    ("type", "Battery"),
                    ("status", "Discharging"),
                    ("capacity", cap),
                ],
            );
        }
        assert_eq!(read(&host(t.path())).map(|b| b.percent), Some(60));
    }

    /// A pack that reports only charge counts as energy at its voltage
    /// (20 Wh of 40 Wh at 10 V, plus 20 Wh of 60 Wh: 40%); without a
    /// voltage the packs' own percents are averaged ((50 + 33) / 2).
    #[test]
    fn a_charge_only_pack_counts_at_its_voltage() {
        let t = tempfile::tempdir().expect("temp dir");
        supply(
            t.path(),
            "BAT0",
            &[
                ("type", "Battery"),
                ("status", "Discharging"),
                ("charge_now", "2000000"),
                ("charge_full", "4000000"),
                ("voltage_now", "10000000"),
            ],
        );
        supply(
            t.path(),
            "BAT1",
            &[
                ("type", "Battery"),
                ("status", "Discharging"),
                ("energy_now", "20000000"),
                ("energy_full", "60000000"),
            ],
        );
        assert_eq!(read(&host(t.path())).map(|b| b.percent), Some(40));
        std::fs::remove_file(t.path().join("sys/class/power_supply/BAT0/voltage_now")).expect("rm");
        assert_eq!(read(&host(t.path())).map(|b| b.percent), Some(41));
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

    /// Fuel gauges on many ARM boards and some laptops sign the rate by its
    /// direction, as the kernel's ABI describes `current_now` (negative
    /// while discharging): `-10000000` did not parse as a count, so such a
    /// machine never had a time left. Audit RC-14.
    #[test]
    fn a_rate_signed_by_its_direction_still_gives_the_time() {
        let t = tempfile::tempdir().expect("temp dir");
        supply(
            t.path(),
            "BAT0",
            &[
                ("type", "Battery"),
                ("status", "Discharging"),
                ("capacity", "78"),
                ("energy_now", "39000000"),
                ("energy_full", "50000000"),
                ("power_now", "-10000000"),
            ],
        );
        assert_eq!(read(&host(t.path())).and_then(|b| b.minutes), Some(234));
        supply(
            t.path(),
            "BAT0",
            &[
                ("energy_now", ""),
                ("energy_full", ""),
                ("power_now", ""),
                ("status", "Discharging"),
                ("charge_now", "2000000"),
                ("charge_full", "4000000"),
                ("current_now", "-1000000"),
            ],
        );
        assert_eq!(read(&host(t.path())).and_then(|b| b.minutes), Some(120));
        // A counter that is not a count still gives nothing.
        supply(t.path(), "BAT0", &[("current_now", "-x")]);
        assert_eq!(read(&host(t.path())).and_then(|b| b.minutes), None);
    }
}
