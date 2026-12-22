//! Automatic power profiles on a laptop (ADR 0261): performance on the
//! charger, balanced on battery, power saver when the battery runs low.
//!
//! The profile follows only when the situation changes (plugged in,
//! unplugged, the battery crossing low), never between changes, so a mode
//! the person picks holds until the next one. Low is entered at
//! [`LOW_PERCENT`] and left [`HYSTERESIS`] points above it, so a battery
//! hovering at the line does not flip the profile back and forth.
//!
//! `simurvan power-auto watch` (`simurvan-power-auto.service`, root) runs
//! [`watch`]; `simurvan status` reports [`read`] to the Battery panel.

use crate::uevent::Uevents;
use crate::{Error, Host, Runner, battery, prefs};
use serde::Serialize;
use std::time::Duration;

/// The setting: `off` turns it off; no file, or anything else, is on.
pub const SETTING: &str = "/etc/simurvan/power-auto";
/// The profile the service chose last, in its runtime directory (gone when
/// the service stops: off, or a machine without a battery).
pub const TARGET: &str = "/run/simurvan/power/target";
/// The service; `power-auto on|off` restarts it.
pub const UNIT: &str = "simurvan-power-auto.service";
/// At or below this percent on battery, power saver.
pub const LOW_PERCENT: u8 = 20;
/// Points above [`LOW_PERCENT`] the battery climbs before it is no longer low.
pub const HYSTERESIS: u8 = 3;
/// How often the battery is read while on it (two small files), for the
/// drivers that send no event as the level falls; on the charger only
/// events wake the service.
pub const TICK: Duration = Duration::from_secs(60);


/// Where the machine's power comes from, as the profile sees it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Situation {
    Charger,
    Battery,
    Low,
}

impl Situation {
    /// The profile it asks for.
    pub const fn profile(self) -> &'static str {
        match self {
            Self::Charger => "performance",
            Self::Battery => "balanced",
            Self::Low => "power-saver",
        }
    }

    const fn words(self) -> &'static str {
        match self {
            Self::Charger => "on the charger",
            Self::Battery => "on battery",
            Self::Low => "low on battery",
        }
    }
}

/// One look at the power: plugged in or not, and the battery's percent.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Reading {
    pub plugged: bool,
    pub percent: u8,
}

/// The rule engine: which situation a reading is, given the last one.
#[derive(Debug, Default)]
pub struct Rules {
    last: Option<Situation>,
    missed: bool,
}

impl Rules {
    /// The situation of `r`. Low holds until the battery is
    /// [`HYSTERESIS`] points above [`LOW_PERCENT`] or the charger is in.
    pub fn situation(&self, r: Reading) -> Situation {
        let stays_low = self.last == Some(Situation::Low) && r.percent < LOW_PERCENT + HYSTERESIS;
        if r.plugged {
            Situation::Charger
        } else if r.percent <= LOW_PERCENT || stays_low {
            Situation::Low
        } else {
            Situation::Battery
        }
    }

    /// The situation when it differs from the last reading's, or when the
    /// last one's profile could not be set: the moments the profile follows.
    /// `None` while it holds, which leaves the person's own pick alone.
    pub fn changed(&mut self, r: Reading) -> Option<Situation> {
        let s = self.situation(r);
        let moved = self.last.replace(s) != Some(s);
        (moved | std::mem::take(&mut self.missed)).then_some(s)
    }

    /// The profile was not set: the next reading tries again.
    pub fn missed(&mut self) {
        self.missed = true;
    }

    /// How long to sleep before the next reading: until an event on the
    /// charger, at most [`TICK`] on battery, after a miss, or with no
    /// events to wake it.
    pub fn wait(&self, events: bool) -> Option<Duration> {
        let quiet = events && !self.missed && self.last == Some(Situation::Charger);
        (!quiet).then_some(TICK)
    }
}

/// The profile for `s` among those offered: a machine without performance
/// (power-profiles-daemon offers it only where the hardware has it) stays
/// balanced on the charger.
pub fn profile_for(s: Situation, offered: &[&str]) -> &'static str {
    let want = s.profile();
    if offered.contains(&want) {
        want
    } else {
        Situation::Battery.profile()
    }
}

/// The power now, or `None` on a machine without a battery. Plugged in is
/// what the chargers say; where none is listed, a battery not discharging.
pub fn reading<R: Runner>(host: &Host<R>) -> Option<Reading> {
    let b = battery::read(host)?;
    let plugged = battery::on_mains(host).unwrap_or(b.state != battery::State::Discharging);
    Some(Reading {
        plugged,
        percent: b.percent,
    })
}

/// What the Battery panel shows of it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct PowerAuto {
    /// The setting.
    pub on: bool,
    /// The profile the service chose last, while it runs.
    pub target: Option<String>,
}

/// The setting and the service's last choice: two small files, no process.
pub fn read<R: Runner>(host: &Host<R>) -> PowerAuto {
    let target = std::fs::read_to_string(host.sys(TARGET))
        .ok()
        .map(|t| t.trim().to_owned())
        .filter(|t| prefs::PROFILES.contains(&t.as_str()));
    PowerAuto {
        on: is_on(host),
        target,
    }
}

/// Whether the setting is on: its last line that is not a comment, `off`
/// turning it off.
pub fn is_on<R: Runner>(host: &Host<R>) -> bool {
    std::fs::read_to_string(host.sys(SETTING)).map_or(true, |text| {
        text.lines()
            .map(str::trim)
            .rfind(|l| !l.is_empty() && !l.starts_with('#'))
            != Some("off")
    })
}

/// The setting file's text.
pub fn setting_text(on: bool) -> String {
    format!(
        "# Automatic power profiles (ADR 0261): on the charger performance,\n# on battery balanced, low on battery power saver.\n# Changed by `simurvan power-auto on|off`.\n{}\n",
        if on { "on" } else { "off" }
    )
}

/// Turn it on or off: the setting, then the service started again, which
/// follows the power at once when on and stops when off. Root's.
///
/// # Errors
///
/// Fails when the setting cannot be written or the service not restarted.
pub fn set<R: Runner>(host: &Host<R>, on: bool) -> Result<(), Error> {
    crate::write_atomic_readable(&host.sys(SETTING), setting_text(on).as_bytes())?;
    host.run("systemctl", &["restart", UNIT]).map(drop)
}

/// Why [`watch`] ended.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Stopped {
    /// The setting is off.
    Off,
    /// No battery: a desktop, a virtual machine.
    NoBattery,
}

/// Why the service has nothing to do, or `None` when it follows the power.
/// A battery whose level cannot be read yet is followed: its next reading
/// counts. One that appears later starts the service again (its udev rule).
pub fn idle<R: Runner>(host: &Host<R>) -> Option<Stopped> {
    if !is_on(host) {
        Some(Stopped::Off)
    } else if !battery::present(host) {
        Some(Stopped::NoBattery)
    } else {
        None
    }
}

/// The service: follow the power until stopped. Returns at once when
/// [`idle`] says so; otherwise never.
pub fn watch<R: Runner>(host: &Host<R>, events: Option<&Uevents>) -> Stopped {
    if let Some(why) = idle(host) {
        return why;
    }
    let mut rules = Rules::default();
    loop {
        step(host, &mut rules);
        let limit = rules.wait(events.is_some());
        match events {
            Some(e) => e.wait(limit, TICK),
            None => std::thread::sleep(limit.unwrap_or(TICK)),
        }
    }
}

/// Read the power once and follow it when the situation changed.
pub fn step<R: Runner>(host: &Host<R>, rules: &mut Rules) {
    let Some(s) = reading(host).and_then(|r| rules.changed(r)) else {
        return;
    };
    match follow(host, s) {
        Ok(p) => eprintln!("{}: {p}", s.words()),
        Err(e) => {
            eprintln!("{}: the profile was not set ({e}); trying again", s.words());
            rules.missed();
        }
    }
}

/// Set the profile for `s`, then say which for the panel. Only a profile
/// not set counts as a miss: one tried again would undo the person's pick.
fn follow<R: Runner>(host: &Host<R>, s: Situation) -> Result<&'static str, Error> {
    let p = profile_for(s, &prefs::offered_profiles(host)?);
    prefs::set_power_profile(host, p)?;
    if let Err(e) = crate::write_atomic(&host.sys(TARGET), format!("{p}\n").as_bytes()) {
        eprintln!("the panel is not told: {e}");
    }
    Ok(p)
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

    const ON_AC: Reading = Reading {
        plugged: true,
        percent: 50,
    };

    fn on_battery(percent: u8) -> Reading {
        Reading {
            plugged: false,
            percent,
        }
    }

    fn host(root: &Path, s: Script) -> Host<Script> {
        Host {
            root: root.to_owned(),
            runner: s,
            state_dir: root.join("state"),
            runtime_dir: None,
        }
    }

    fn supply(root: &Path, name: &str, files: &[(&str, &str)]) {
        let d = root.join("sys/class/power_supply").join(name);
        std::fs::create_dir_all(&d).expect("supply dir");
        for (f, v) in files {
            std::fs::write(d.join(f), format!("{v}\n")).expect("supply file");
        }
    }

    fn laptop(root: &Path, online: &str, percent: &str, status: &str) {
        supply(root, "AC", &[("type", "Mains"), ("online", online)]);
        supply(
            root,
            "BAT0",
            &[
                ("type", "Battery"),
                ("capacity", percent),
                ("status", status),
            ],
        );
    }

    const ALL: &str = "  performance:\n\n* balanced:\n\n  power-saver:\n";

    #[test]
    fn a_battery_not_readable_yet_is_followed_and_none_leaves_it_idle() {
        let t = tempfile::tempdir().expect("tmp");
        let h = host(t.path(), Script::default());
        assert_eq!(idle(&h), Some(Stopped::NoBattery));
        supply(t.path(), "AC", &[("type", "Mains"), ("online", "1")]);
        assert_eq!(idle(&h), Some(Stopped::NoBattery));
        // The pack's driver is there, its level not yet.
        supply(t.path(), "BAT0", &[("type", "Battery")]);
        assert_eq!(reading(&h), None);
        assert_eq!(idle(&h), None);
        std::fs::create_dir_all(t.path().join("etc/simurvan")).expect("etc");
        std::fs::write(h.sys(SETTING), setting_text(false)).expect("setting");
        assert_eq!(idle(&h), Some(Stopped::Off));
    }

    #[test]
    fn each_situation_asks_for_its_profile() {
        let r = Rules::default();
        assert_eq!(r.situation(ON_AC), Situation::Charger);
        assert_eq!(r.situation(on_battery(80)), Situation::Battery);
        assert_eq!(r.situation(on_battery(LOW_PERCENT)), Situation::Low);
        assert_eq!(
            r.situation(Reading {
                plugged: true,
                percent: 5
            }),
            Situation::Charger
        );
        assert_eq!(Situation::Charger.profile(), "performance");
        assert_eq!(Situation::Battery.profile(), "balanced");
        assert_eq!(Situation::Low.profile(), "power-saver");
    }

    #[test]
    fn low_is_left_only_a_few_points_above_the_line() {
        let mut r = Rules::default();
        assert_eq!(r.changed(on_battery(21)), Some(Situation::Battery));
        assert_eq!(r.changed(on_battery(20)), Some(Situation::Low));
        // Hovering at the line: no flapping.
        for p in [21, 22, 20, 21, 22] {
            assert_eq!(r.changed(on_battery(p)), None, "at {p}%");
        }
        assert_eq!(
            r.changed(on_battery(LOW_PERCENT + HYSTERESIS)),
            Some(Situation::Battery)
        );
        assert_eq!(r.changed(on_battery(22)), None);
    }

    #[test]
    fn the_charger_ends_low_and_unplugging_starts_fresh() {
        let mut r = Rules::default();
        assert_eq!(r.changed(on_battery(15)), Some(Situation::Low));
        assert_eq!(
            r.changed(Reading {
                plugged: true,
                percent: 15
            }),
            Some(Situation::Charger)
        );
        // Unplugged at 22%: above the line, not low any more.
        assert_eq!(r.changed(on_battery(22)), Some(Situation::Battery));
    }

    #[test]
    fn the_profile_follows_only_a_change_so_a_pick_holds() {
        let mut r = Rules::default();
        assert_eq!(r.changed(ON_AC), Some(Situation::Charger));
        // The person picks power saver on the charger: nothing undoes it
        // while the charger stays in, whatever the level does.
        for p in [60, 70, 100] {
            assert_eq!(
                r.changed(Reading {
                    plugged: true,
                    percent: p
                }),
                None
            );
        }
        assert_eq!(r.changed(on_battery(99)), Some(Situation::Battery));
        for p in [90, 60, 30, 21] {
            assert_eq!(r.changed(on_battery(p)), None);
        }
        assert_eq!(r.changed(on_battery(20)), Some(Situation::Low));
    }

    #[test]
    fn a_profile_not_set_is_tried_again_once() {
        let mut r = Rules::default();
        assert_eq!(r.changed(ON_AC), Some(Situation::Charger));
        r.missed();
        assert_eq!(r.wait(true), Some(TICK));
        assert_eq!(r.changed(ON_AC), Some(Situation::Charger));
        assert_eq!(r.changed(ON_AC), None);
    }

    #[test]
    fn on_the_charger_only_events_wake_it() {
        let mut r = Rules::default();
        r.changed(ON_AC);
        assert_eq!(r.wait(true), None);
        assert_eq!(r.wait(false), Some(TICK));
        r.changed(on_battery(70));
        assert_eq!(r.wait(true), Some(TICK));
    }

    #[test]
    fn performance_missing_stays_balanced() {
        assert_eq!(
            profile_for(Situation::Charger, &["power-saver", "balanced"]),
            "balanced"
        );
        assert_eq!(
            profile_for(Situation::Low, &["power-saver", "balanced"]),
            "power-saver"
        );
        assert_eq!(
            profile_for(Situation::Charger, &prefs::PROFILES),
            "performance"
        );
    }

    #[test]
    fn plugged_is_the_chargers_word_else_the_batterys() {
        let t = tempfile::tempdir().expect("temp dir");
        laptop(t.path(), "1", "57", "Discharging");
        let h = host(t.path(), Script::default());
        assert_eq!(
            reading(&h),
            Some(Reading {
                plugged: true,
                percent: 57
            })
        );
        let t = tempfile::tempdir().expect("temp dir");
        supply(
            t.path(),
            "BAT1",
            &[
                ("type", "Battery"),
                ("capacity", "40"),
                ("status", "Not charging"),
            ],
        );
        supply(
            t.path(),
            "ucsi-source-psy-1",
            &[("type", "USB"), ("online", "0")],
        );
        let h = host(t.path(), Script::default());
        assert_eq!(
            reading(&h),
            Some(Reading {
                plugged: false,
                percent: 40
            })
        );
        std::fs::remove_dir_all(t.path().join("sys/class/power_supply/ucsi-source-psy-1"))
            .expect("rm");
        assert_eq!(
            reading(&h),
            Some(Reading {
                plugged: true,
                percent: 40
            })
        );
    }

    #[test]
    fn a_change_sets_the_profile_and_tells_the_panel() {
        let t = tempfile::tempdir().expect("temp dir");
        laptop(t.path(), "1", "57", "Charging");
        let h = host(
            t.path(),
            Script::default()
                .expect("powerprofilesctl list", "* balanced:\n\n  power-saver:\n")
                .expect("powerprofilesctl set balanced", "")
                .expect("powerprofilesctl list", ALL)
                .expect("powerprofilesctl set power-saver", ""),
        );
        let mut r = Rules::default();
        step(&h, &mut r);
        assert_eq!(read(&h).target.as_deref(), Some("balanced"));
        // Nothing changed: nothing run.
        step(&h, &mut r);
        laptop(t.path(), "0", "18", "Discharging");
        step(&h, &mut r);
        assert_eq!(
            read(&h),
            PowerAuto {
                on: true,
                target: Some("power-saver".into())
            }
        );
        assert!(h.runner.done());
    }

    #[test]
    fn a_daemon_not_answering_is_tried_again() {
        let t = tempfile::tempdir().expect("temp dir");
        laptop(t.path(), "0", "80", "Discharging");
        let h = host(
            t.path(),
            Script::default()
                .expect_fail("powerprofilesctl list", "not running")
                .expect("powerprofilesctl list", ALL)
                .expect("powerprofilesctl set balanced", ""),
        );
        let mut r = Rules::default();
        step(&h, &mut r);
        assert_eq!(read(&h).target, None);
        step(&h, &mut r);
        assert_eq!(read(&h).target.as_deref(), Some("balanced"));
        assert!(h.runner.done());
    }

    #[test]
    fn off_or_no_battery_ends_at_once() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(t.path(), Script::default());
        assert_eq!(watch(&h, None), Stopped::NoBattery);
        laptop(t.path(), "1", "90", "Charging");
        std::fs::create_dir_all(t.path().join("etc/simurvan")).expect("etc");
        std::fs::write(
            t.path().join("etc/simurvan/power-auto"),
            setting_text(false),
        )
        .expect("setting");
        assert_eq!(watch(&h, None), Stopped::Off);
        assert!(h.runner.done());
    }

    #[test]
    fn audit_pr318_the_setting_stays_readable_under_a_strict_umask() {
        use std::os::unix::fs::PermissionsExt;
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            t.path(),
            Script::default().expect("systemctl restart simurvan-power-auto.service", ""),
        );
        let before = rustix::process::umask(rustix::fs::Mode::from_raw_mode(0o077));
        let done = set(&h, false);
        rustix::process::umask(before);
        done.expect("off");
        let mode = std::fs::metadata(t.path().join("etc/simurvan/power-auto"))
            .expect("setting")
            .permissions()
            .mode();
        assert_eq!(mode & 0o777, 0o644, "the user's panel must read it");
    }

    #[test]
    fn the_setting_is_on_unless_it_says_off() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            t.path(),
            Script::default()
                .expect("systemctl restart simurvan-power-auto.service", "")
                .expect("systemctl restart simurvan-power-auto.service", ""),
        );
        assert!(is_on(&h));
        set(&h, false).expect("off");
        assert!(!read(&h).on);
        set(&h, true).expect("on");
        assert!(is_on(&h));
        std::fs::write(t.path().join("etc/simurvan/power-auto"), "# off\n\n").expect("write");
        assert!(is_on(&h));
        assert!(h.runner.done());
    }
}
