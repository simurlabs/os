//! Power profile, do not disturb and night light.

use crate::{Error, Host, Runner};

pub const PROFILES: [&str; 3] = ["power-saver", "balanced", "performance"];

/// Current profile from power-profiles-daemon.
///
/// # Errors
///
/// Fails when `powerprofilesctl` fails or reports an unknown profile.
pub fn power_profile<R: Runner>(host: &Host<R>) -> Result<String, Error> {
    let out = host.run("powerprofilesctl", &["get"])?;
    let p = out.trim();
    if PROFILES.contains(&p) {
        Ok(p.to_owned())
    } else {
        Err(Error::Invalid(format!("unexpected power profile {p:?}")))
    }
}

/// # Errors
///
/// Fails when the profile is unknown or `powerprofilesctl` fails.
pub fn set_power_profile<R: Runner>(host: &Host<R>, profile: &str) -> Result<(), Error> {
    if !PROFILES.contains(&profile) {
        return Err(Error::Invalid(format!(
            "unknown power profile {profile:?} (have: {})",
            PROFILES.join(", ")
        )));
    }
    host.run("powerprofilesctl", &["set", profile]).map(drop)
}

/// The profiles power-profiles-daemon offers on this machine, from
/// `powerprofilesctl list`: one `NAME:` heading each (the active one
/// starred), its drivers indented under it. Power saver and balanced are
/// always there; performance only where the hardware has it.
///
/// # Errors
///
/// Fails when `powerprofilesctl` fails.
pub fn offered_profiles<R: Runner>(host: &Host<R>) -> Result<Vec<&'static str>, Error> {
    let out = host.run("powerprofilesctl", &["list"])?;
    Ok(PROFILES
        .into_iter()
        .filter(|p| out.lines().any(|l| is_heading(l, p)))
        .collect())
}

fn is_heading(line: &str, profile: &str) -> bool {
    line.trim_start_matches(['*', ' '])
        .strip_suffix(':')
        .is_some_and(|name| name == profile)
}

/// mako's mode used for do not disturb. The shipped mako config hides
/// notifications in it.
pub const DND_MODE: &str = "do-not-disturb";

fn dnd_file<R: Runner>(host: &Host<R>) -> std::path::PathBuf {
    host.state_dir.join("dnd")
}

/// Whether do not disturb is on, as last set through simurvan (ADR 0194).
/// The shell serves notifications itself and mako runs only when the
/// shell does not, so the switch lives in the state directory, never only
/// in a daemon that may not be running.
///
/// # Errors
///
/// Never fails today; kept a `Result` for the callers that ask.
pub fn dnd<R: Runner>(host: &Host<R>) -> Result<bool, Error> {
    Ok(std::fs::read_to_string(dnd_file(host)).is_ok_and(|s| s.trim() == "on"))
}

/// Turn do not disturb on or off: remembered first (the shell reads it),
/// then told to mako when it runs (the fallback when the shell is not
/// running); mako not running is not an error.
///
/// # Errors
///
/// Fails when the state file cannot be written.
pub fn set_dnd<R: Runner>(host: &Host<R>, on: bool) -> Result<(), Error> {
    crate::write_atomic(&dnd_file(host), if on { b"on\n" } else { b"off\n" })?;
    // mako is the fallback only: the switch holds without it.
    drop(host.run("makoctl", &["mode", if on { "-a" } else { "-r" }, DND_MODE]));
    Ok(())
}

/// Warm color temperature used by night light.
pub const NIGHT_KELVIN: u32 = 4500;

fn night_file<R: Runner>(host: &Host<R>) -> std::path::PathBuf {
    host.state_dir.join("night-light")
}

/// Whether night light is on, as last set through simurvan.
pub fn night_light<R: Runner>(host: &Host<R>) -> bool {
    std::fs::read_to_string(night_file(host)).is_ok_and(|s| s.trim() == "on")
}

/// Turn night light on or off through hyprsunset, then remember it, so the
/// shell shows the right state and it can be restored at login.
///
/// # Errors
///
/// Fails when `hyprctl` fails (hyprsunset is not running) or the state file cannot be written.
pub fn set_night_light<R: Runner>(host: &Host<R>, on: bool) -> Result<(), Error> {
    if on {
        host.run(
            "hyprctl",
            &["hyprsunset", "temperature", &NIGHT_KELVIN.to_string()],
        )?;
    } else {
        host.run("hyprctl", &["hyprsunset", "identity"])?;
    }
    crate::write_atomic(&night_file(host), if on { b"on\n" } else { b"off\n" })
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::exec::fake::Script;

    fn host(s: Script, t: &std::path::Path) -> Host<Script> {
        Host {
            root: t.to_owned(),
            runner: s,
            state_dir: t.join("state/simurvan"),
            runtime_dir: Some(t.to_owned()),
        }
    }

    #[test]
    fn power_profile_validates_both_ways() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            Script::default()
                .expect("powerprofilesctl get", "balanced\n")
                .expect("powerprofilesctl get", "turbo\n")
                .expect("powerprofilesctl set performance", ""),
            t.path(),
        );
        assert_eq!(power_profile(&h).ok().as_deref(), Some("balanced"));
        assert!(power_profile(&h).is_err());
        assert!(set_power_profile(&h, "performance").is_ok());
        assert!(set_power_profile(&h, "turbo").is_err());
        assert!(h.runner.done());
    }

    #[test]
    fn offered_profiles_are_the_headings_of_the_list() {
        let t = tempfile::tempdir().expect("temp dir");
        let list = "* balanced:\n    CpuDriver:\tintel_pstate\n    PlatformDriver:\tplaceholder\n\n  power-saver:\n    CpuDriver:\tintel_pstate\n";
        let full = "  performance:\n    Degraded:   no\n\n* balanced:\n\n  power-saver:\n";
        let h = host(
            Script::default()
                .expect("powerprofilesctl list", list)
                .expect("powerprofilesctl list", full),
            t.path(),
        );
        assert_eq!(
            offered_profiles(&h).ok(),
            Some(vec!["power-saver", "balanced"])
        );
        assert_eq!(offered_profiles(&h).ok(), Some(PROFILES.to_vec()));
        assert!(h.runner.done());
    }

    #[test]
    fn dnd_is_remembered_and_holds_without_mako() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            Script::default()
                .expect_fail("makoctl mode -a do-not-disturb", "mako not running")
                .expect("makoctl mode -r do-not-disturb", ""),
            t.path(),
        );
        assert_eq!(dnd(&h).ok(), Some(false));
        // The shell serves notifications and mako is not running: the
        // switch still turns on and is read back on.
        assert!(set_dnd(&h, true).is_ok());
        assert_eq!(dnd(&h).ok(), Some(true));
        assert!(set_dnd(&h, false).is_ok());
        assert_eq!(dnd(&h).ok(), Some(false));
        assert!(h.runner.done());
    }

    #[test]
    fn night_light_state_is_remembered_only_after_success() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            Script::default()
                .expect_fail(
                    "hyprctl hyprsunset temperature 4500",
                    "hyprsunset not running",
                )
                .expect("hyprctl hyprsunset temperature 4500", "ok")
                .expect("hyprctl hyprsunset identity", "ok"),
            t.path(),
        );
        assert!(!night_light(&h));
        assert!(set_night_light(&h, true).is_err());
        assert!(!night_light(&h));
        assert!(set_night_light(&h, true).is_ok());
        assert!(night_light(&h));
        assert!(set_night_light(&h, false).is_ok());
        assert!(!night_light(&h));
    }
}
