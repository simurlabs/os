//! Screen brightness: read from `/sys/class/backlight`, set with
//! `brightnessctl` (which goes through logind, so no root is needed).

use crate::{Error, Host, Runner};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Backlight {
    pub current: u64,
    pub max: u64,
}

impl Backlight {
    pub fn percent(self) -> u8 {
        if self.max == 0 {
            return 0;
        }
        let p = (self.current.min(self.max) * 100 + self.max / 2) / self.max;
        u8::try_from(p).unwrap_or(100)
    }
}

/// One backlight device under `/sys/class/backlight`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Device {
    pub name: String,
    pub level: Backlight,
}

/// Preference order of the kernel's backlight types: firmware (ACPI),
/// then platform, then raw (a register on the GPU). This is the order the
/// kernel's sysfs ABI (sysfs-class-backlight, `type`) asks userspace to use.
fn type_rank(kind: &str) -> u8 {
    match kind.trim() {
        "firmware" => 0,
        "platform" => 1,
        "raw" => 2,
        _ => 3,
    }
}

/// The backlight device simurvan reads and changes, or `None` (desktops,
/// most VMs). Reads and writes always use this same device, so the percent
/// the shell shows is the one it sets.
pub fn device<R: Runner>(host: &Host<R>) -> Option<Device> {
    let dir = host.sys("/sys/class/backlight");
    let mut found: Vec<(u8, String, Backlight)> = std::fs::read_dir(&dir)
        .ok()?
        .filter_map(Result::ok)
        .filter_map(|e| {
            let name = e.file_name().to_str()?.to_owned();
            let base = dir.join(&name);
            let get = |f: &str| -> Option<u64> {
                std::fs::read_to_string(base.join(f))
                    .ok()?
                    .trim()
                    .parse()
                    .ok()
            };
            let level = Backlight {
                current: get("brightness")?,
                max: get("max_brightness")?,
            };
            if level.max == 0 {
                return None;
            }
            let rank = std::fs::read_to_string(base.join("type")).map_or(3, |t| type_rank(&t));
            Some((rank, name, level))
        })
        .collect();
    found.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.cmp(&b.1)));
    found
        .into_iter()
        .next()
        .map(|(_, name, level)| Device { name, level })
}

/// The chosen device's level, or `None`.
pub fn read<R: Runner>(host: &Host<R>) -> Option<Backlight> {
    device(host).map(|d| d.level)
}

/// Lowest brightness simurvan sets, so a slip of the keyboard never turns
/// the screen fully dark.
pub const FLOOR: u8 = 5;

fn no_backlight() -> Error {
    Error::Unsupported("this screen has no backlight simurvan can control".into())
}

/// Set brightness in percent, never below [`FLOOR`].
///
/// # Errors
///
/// Fails when the value is out of range, there is no backlight, or `brightnessctl` fails.
pub fn set<R: Runner>(host: &Host<R>, percent: u8) -> Result<u8, Error> {
    if percent > 100 {
        return Err(Error::Invalid(format!(
            "brightness must be 0..=100, got {percent}"
        )));
    }
    let dev = device(host).ok_or_else(no_backlight)?;
    set_on(host, &dev.name, percent.max(FLOOR))
}

fn set_on<R: Runner>(host: &Host<R>, name: &str, p: u8) -> Result<u8, Error> {
    host.run(
        "brightnessctl",
        &[
            "--quiet",
            "--class=backlight",
            &format!("--device={name}"),
            "set",
            &format!("{p}%"),
        ],
    )?;
    Ok(p)
}

/// Change brightness by `delta` percent points (hardware keys), clamped to
/// [`FLOOR`]..=100. Returns the new level in percent.
///
/// The step is taken in the device's raw levels, at least one level per
/// press: ACPI `firmware` backlights (preferred by [`device`]) often have
/// only 7..15 levels, and a step in rounded percent then maps back to the
/// same raw level, so the key did nothing.
///
/// # Errors
///
/// Fails when there is no backlight or `brightnessctl` fails.
pub fn step<R: Runner>(host: &Host<R>, delta: i16) -> Result<u8, Error> {
    let dev = device(host).ok_or_else(no_backlight)?;
    let raw = step_raw(dev.level, delta);
    host.run(
        "brightnessctl",
        &[
            "--quiet",
            "--class=backlight",
            &format!("--device={}", dev.name),
            "set",
            &raw.to_string(),
        ],
    )?;
    Ok(Backlight {
        current: raw,
        max: dev.level.max,
    }
    .percent())
}

/// The raw level `delta` percent points away from `level`: at least one
/// level when `delta` is not zero, never above `max`, never below the
/// lowest lit level for [`FLOOR`] (at least raw 1, so a few-level panel is
/// never set fully dark).
fn step_raw(level: Backlight, delta: i16) -> u64 {
    let max = level.max;
    let floor = max
        .saturating_mul(u64::from(FLOOR))
        .div_ceil(100)
        .max(1)
        .min(max);
    let cur = level.current.min(max);
    let size = max
        .saturating_mul(u64::from(delta.unsigned_abs()))
        .saturating_add(50)
        / 100;
    let target = match delta.signum() {
        1 => cur.saturating_add(size.max(1)),
        -1 => cur.saturating_sub(size.max(1)),
        _ => cur,
    };
    target.clamp(floor, max)
}

/// Where [`dim`] keeps the brightness from before idle. `$XDG_RUNTIME_DIR`
/// is emptied at logout and at every boot, so a value left behind by a
/// crash or a power cut while dimmed never comes back in a later session.
fn saved_file<R: Runner>(host: &Host<R>) -> Result<std::path::PathBuf, Error> {
    Ok(host.runtime_dir()?.join("simurvan/brightness-saved"))
}

/// Remember the current brightness, then dim to `percent` (idle dimming).
/// Dimming never raises the screen: when it is already darker, it stays.
/// A second dim keeps the first saved value, so restore brings back the
/// brightness from before idle.
///
/// # Errors
///
/// Fails when `XDG_RUNTIME_DIR` is not set, there is no backlight, the
/// saved value cannot be written, or `brightnessctl` fails.
pub fn dim<R: Runner>(host: &Host<R>, percent: u8) -> Result<u8, Error> {
    let dev = device(host).ok_or_else(no_backlight)?;
    let now = dev.level.percent();
    let file = saved_file(host)?;
    if !file.exists() {
        crate::write_atomic(&file, format!("{now}\n").as_bytes())?;
    }
    let target = percent.clamp(FLOOR, 100);
    if target >= now {
        return Ok(now);
    }
    set_on(host, &dev.name, target)
}

/// Bring back the brightness saved by [`dim`] in this session. Does nothing
/// when nothing was saved, so a stray restore never jumps the screen to a
/// stale value.
///
/// # Errors
///
/// Fails when `XDG_RUNTIME_DIR` is not set, there is no backlight, or
/// `brightnessctl` fails.
pub fn restore<R: Runner>(host: &Host<R>) -> Result<Option<u8>, Error> {
    let file = saved_file(host)?;
    let Ok(text) = std::fs::read_to_string(&file) else {
        return Ok(None);
    };
    let _ = std::fs::remove_file(&file);
    let Ok(p) = text.trim().parse::<u8>() else {
        return Ok(None);
    };
    let dev = device(host).ok_or_else(no_backlight)?;
    set_on(host, &dev.name, p.clamp(FLOOR, 100)).map(Some)
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::exec::fake::Script;

    #[test]
    fn percent_rounds() {
        assert_eq!(Backlight { current: 0, max: 0 }.percent(), 0);
        assert_eq!(
            Backlight {
                current: 96_000,
                max: 120_000
            }
            .percent(),
            80
        );
        assert_eq!(Backlight { current: 1, max: 3 }.percent(), 33);
        assert_eq!(Backlight { current: 9, max: 3 }.percent(), 100);
    }

    fn dev(root: &std::path::Path, name: &str, kind: Option<&str>, cur: u64, max: u64) {
        let d = root.join("sys/class/backlight").join(name);
        assert!(std::fs::create_dir_all(&d).is_ok());
        assert!(std::fs::write(d.join("brightness"), format!("{cur}\n")).is_ok());
        assert!(std::fs::write(d.join("max_brightness"), format!("{max}\n")).is_ok());
        if let Some(k) = kind {
            assert!(std::fs::write(d.join("type"), format!("{k}\n")).is_ok());
        }
    }

    fn host(t: &std::path::Path, s: Script) -> Host<Script> {
        Host {
            root: t.to_owned(),
            runner: s,
            state_dir: t.join("s"),
            runtime_dir: Some(t.join("run")),
        }
    }

    #[test]
    fn reads_and_sets_the_same_device_with_floor() {
        let t = tempfile::tempdir().expect("temp dir");
        dev(t.path(), "intel_backlight", Some("raw"), 48000, 96000);
        let h = host(
            t.path(),
            Script::default().expect(
                "brightnessctl --quiet --class=backlight --device=intel_backlight set 5%",
                "",
            ),
        );
        assert_eq!(read(&h).map(Backlight::percent), Some(50));
        assert_eq!(set(&h, 0).ok(), Some(5));
        assert!(set(&h, 101).is_err());
        assert!(h.runner.done());
    }

    #[test]
    fn prefers_firmware_then_platform_then_raw() {
        let t = tempfile::tempdir().expect("temp dir");
        dev(t.path(), "amdgpu_bl0", Some("raw"), 10, 100);
        dev(t.path(), "acpi_video0", Some("firmware"), 7, 10);
        dev(t.path(), "broken", Some("firmware"), 0, 0);
        let h = host(t.path(), Script::default());
        assert_eq!(device(&h).map(|d| d.name), Some("acpi_video0".into()));
    }

    #[test]
    fn no_device_is_unsupported() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(t.path(), Script::default());
        assert!(read(&h).is_none());
        assert!(matches!(set(&h, 50), Err(Error::Unsupported(_))));
        assert!(matches!(step(&h, 5), Err(Error::Unsupported(_))));
    }

    #[test]
    fn step_clamps() {
        let t = tempfile::tempdir().expect("temp dir");
        dev(t.path(), "intel_backlight", None, 97, 100);
        // On a 100-level device the raw level is the percent.
        let h = host(
            t.path(),
            Script::default()
                .expect(
                    "brightnessctl --quiet --class=backlight --device=intel_backlight set 100",
                    "",
                )
                .expect(
                    "brightnessctl --quiet --class=backlight --device=intel_backlight set 5",
                    "",
                ),
        );
        assert_eq!(step(&h, 5).ok(), Some(100));
        assert_eq!(step(&h, -100).ok(), Some(5));
        assert!(h.runner.done());
    }

    /// ACPI `firmware` backlights (the preferred type) often have 7..15
    /// levels: a 5% step in rounded percent maps back to the same raw
    /// level, so the key did nothing. Each press must move at least one
    /// raw level, in both directions.
    #[test]
    fn a_step_on_a_backlight_with_few_levels_moves_at_least_one_level() {
        let t = tempfile::tempdir().expect("temp dir");
        dev(t.path(), "acpi_video0", Some("firmware"), 3, 7);
        let h = host(
            t.path(),
            Script::default().expect(
                "brightnessctl --quiet --class=backlight --device=acpi_video0 set 4",
                "",
            ),
        );
        assert_eq!(step(&h, 5).ok(), Some(57));
        assert!(h.runner.done());
        dev(t.path(), "acpi_video0", Some("firmware"), 4, 7);
        let h = host(
            t.path(),
            Script::default().expect(
                "brightnessctl --quiet --class=backlight --device=acpi_video0 set 3",
                "",
            ),
        );
        assert_eq!(step(&h, -5).ok(), Some(43));
        assert!(h.runner.done());
        // The floor is a lit level, never raw 0 (5% of 7 rounds to 0).
        dev(t.path(), "acpi_video0", Some("firmware"), 1, 7);
        let h = host(
            t.path(),
            Script::default().expect(
                "brightnessctl --quiet --class=backlight --device=acpi_video0 set 1",
                "",
            ),
        );
        assert_eq!(step(&h, -5).ok(), Some(14));
        assert!(h.runner.done());
    }

    #[test]
    fn dim_saves_once_and_restore_brings_it_back() {
        let t = tempfile::tempdir().expect("temp dir");
        dev(t.path(), "intel_backlight", None, 80, 100);
        let h = host(
            t.path(),
            Script::default()
                .expect(
                    "brightnessctl --quiet --class=backlight --device=intel_backlight set 30%",
                    "",
                )
                .expect(
                    "brightnessctl --quiet --class=backlight --device=intel_backlight set 80%",
                    "",
                ),
        );
        assert_eq!(dim(&h, 30).ok(), Some(30));
        // The fake /sys still says 80, but the first saved value must win
        // even if dim runs again before restore.
        assert!(
            std::fs::write(
                t.path()
                    .join("sys/class/backlight/intel_backlight/brightness"),
                "30\n"
            )
            .is_ok()
        );
        assert_eq!(dim(&h, 30).ok(), Some(30));
        assert_eq!(restore(&h).ok(), Some(Some(80)));
        assert_eq!(restore(&h).ok(), Some(None));
        assert!(h.runner.done());
    }

    #[test]
    fn a_value_saved_before_a_crash_is_not_restored_in_a_later_session() {
        let t = tempfile::tempdir().expect("temp dir");
        dev(t.path(), "intel_backlight", None, 40, 100);
        // The machine powered off while dimmed days ago: on-resume never
        // ran `--restore`, and the saved 90 % was left behind.
        let state = t.path().join("s");
        std::fs::create_dir_all(&state).expect("state dir");
        std::fs::write(state.join("brightness-saved"), "90\n").expect("stale value");
        let h = host(
            t.path(),
            Script::default()
                .expect(
                    "brightnessctl --quiet --class=backlight --device=intel_backlight set 30%",
                    "",
                )
                .expect(
                    "brightnessctl --quiet --class=backlight --device=intel_backlight set 40%",
                    "",
                ),
        );
        assert_eq!(dim(&h, 30).ok(), Some(30));
        assert_eq!(restore(&h).ok(), Some(Some(40)));
        assert!(h.runner.done());
    }

    #[test]
    fn dim_never_brightens() {
        let t = tempfile::tempdir().expect("temp dir");
        dev(t.path(), "intel_backlight", None, 20, 100);
        let h = host(t.path(), Script::default());
        assert_eq!(dim(&h, 30).ok(), Some(20));
        assert!(h.runner.done());
    }
}
