//! An external screen's own brightness over DDC/CI (ADR 0314).
//!
//! A laptop panel has a kernel backlight ([`crate::backlight`]); a screen
//! on a cable has none: its brightness lives in the screen, reached over
//! the I2C bus of its cable (DDC/CI, VESA MCCS feature 0x10). This module
//! finds that bus from the DRM connector the compositor names (`DP-1`),
//! and asks `ddcutil` on that bus only. It never scans other I2C buses:
//! those are a machine's `SMBus` (memory, sensors), where a write can do
//! harm, and the connector's own `ddc` link is the only bus that is the
//! screen's by the kernel's word.

use crate::{Error, Host, Runner};
use serde::Serialize;
use std::path::Path;
use std::time::Duration;

/// MCCS feature code of the screen's luminance.
pub const BRIGHTNESS: u8 = 0x10;

/// A DDC/CI exchange is slow by the standard (40 ms a reply, 50 ms after a
/// write, retried on a busy screen); a screen that is off or asleep can take
/// seconds before ddcutil gives up. Past this it is no answer.
pub const DDC_TIMEOUT: Duration = Duration::from_secs(4);

/// One screen's brightness as the screen says it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct Level {
    pub current: u16,
    pub max: u16,
}

impl Level {
    /// The level in percent of the screen's own maximum, rounded.
    pub fn percent(self) -> u8 {
        if self.max == 0 {
            return 0;
        }
        let p = (u32::from(self.current.min(self.max)) * 100 + u32::from(self.max) / 2)
            / u32::from(self.max);
        u8::try_from(p).unwrap_or(100)
    }

    /// The raw value for `percent` of this screen's maximum, rounded.
    pub fn raw(self, percent: u8) -> u16 {
        let p = u32::from(percent.min(100));
        u16::try_from((p * u32::from(self.max) + 50) / 100).unwrap_or(self.max)
    }
}

/// What a connector name may be: the kernel's own names (`DP-1`,
/// `HDMI-A-2`, `eDP-1`, `DVI-D-1`, `USB-C-1`), letters, digits and `-`.
/// Anything else is refused before it reaches a path or a command line.
fn valid_connector(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 32
        && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
        && !name.starts_with('-')
}

/// The I2C bus number of `connector`'s DDC channel, from the kernel's own
/// link `/sys/class/drm/card<N>-<connector>/ddc` (it points at the bus,
/// `…/i2c-<bus>`). `None` when no card has that connector or its driver
/// gives it no DDC link (most virtual screens; NVIDIA's own driver).
pub fn bus<R: Runner>(host: &Host<R>, connector: &str) -> Option<u32> {
    if !valid_connector(connector) {
        return None;
    }
    let drm = host.sys("/sys/class/drm");
    let suffix = format!("-{connector}");
    // Every card that has this connector, with or without a DDC link:
    // the screen is found first, its bus second (Greptile on #371). A
    // connector two cards name is no answer, even when only one of them
    // has a link: that one may be another screen.
    let cards: Vec<String> = std::fs::read_dir(&drm)
        .ok()?
        .filter_map(Result::ok)
        .filter_map(|e| {
            let name = e.file_name().to_str()?.to_owned();
            let card = name.strip_suffix(&suffix)?;
            // card0, card1: the card's own number, nothing more.
            let n = card.strip_prefix("card")?;
            (!n.is_empty() && n.bytes().all(|b| b.is_ascii_digit())).then_some(name)
        })
        .collect();
    match cards.as_slice() {
        [one] => bus_of_link(&drm.join(one).join("ddc")),
        _ => None,
    }
}

fn bus_of_link(link: &Path) -> Option<u32> {
    let target = std::fs::read_link(link).ok()?;
    let last = target.file_name()?.to_str()?;
    let n = last.strip_prefix("i2c-")?;
    if n.is_empty() || !n.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    n.parse().ok()
}

/// Reads `ddcutil --brief getvcp` for one feature: `VCP 10 C 50 100` is a
/// continuous feature at 50 of 100. Anything else (`VCP 10 ERR`, a
/// non-continuous type, another feature, a maximum of 0) is no level.
pub fn parse_getvcp(out: &str, feature: u8) -> Option<Level> {
    let want = format!("{feature:02X}");
    out.lines().find_map(|line| {
        let mut f = line.split_whitespace();
        if f.next()? != "VCP" || !f.next()?.eq_ignore_ascii_case(&want) || f.next()? != "C" {
            return None;
        }
        let current: u16 = f.next()?.parse().ok()?;
        let max: u16 = f.next()?.parse().ok()?;
        if f.next().is_some() || max == 0 || current > max {
            return None;
        }
        Some(Level { current, max })
    })
}

fn ddcutil<R: Runner>(host: &Host<R>, bus: u32, args: &[&str]) -> Result<String, Error> {
    let bus = bus.to_string();
    let mut all: Vec<&str> = vec!["--bus", &bus, "--brief"];
    all.extend_from_slice(args);
    host.runner.run("ddcutil", &all, None, DDC_TIMEOUT)
}

/// Whether `ddcutil --brief getvcp` said the screen has no such feature
/// (`VCP 10 ERR`).
fn says_err(out: &str, feature: u8) -> bool {
    let want = format!("{feature:02X}");
    out.lines().any(|line| {
        let f: Vec<&str> = line.split_whitespace().collect();
        f.len() == 3 && f[0] == "VCP" && f[1].eq_ignore_ascii_case(&want) && f[2] == "ERR"
    })
}

fn unsupported_feature(connector: &str) -> Error {
    Error::Unsupported(format!(
        "{connector}: the screen does not say its brightness"
    ))
}

/// How many times `getvcp` is asked before its `VCP 10 ERR` is taken as
/// the screen's answer.
const READS: usize = 2;

/// The brightness the screen on `bus` says. `ddcutil` says `VCP 10 ERR`
/// both for a feature the screen does not have and for an exchange that
/// failed this once (a screen waking, a busy bus), on a zero or a non-zero
/// exit (reviews on #371). Asked again once: the same answer twice is the
/// screen's (unsupported); a level on the second ask is the level. Any
/// other failure is the failure.
fn read_on<R: Runner>(host: &Host<R>, bus: u32, connector: &str) -> Result<Level, Error> {
    for _ in 0..READS {
        let out = match ddcutil(host, bus, &["getvcp", &format!("{BRIGHTNESS:02x}")]) {
            Ok(out) => out,
            Err(Error::Failed { stdout, .. }) if says_err(&stdout, BRIGHTNESS) => continue,
            Err(e) => return Err(e),
        };
        if let Some(level) = parse_getvcp(&out, BRIGHTNESS) {
            return Ok(level);
        }
        if !says_err(&out, BRIGHTNESS) {
            break;
        }
    }
    Err(unsupported_feature(connector))
}

/// `connector`'s brightness as its screen says it.
///
/// # Errors
///
/// Unsupported when the connector has no DDC bus or the screen does not
/// answer feature 0x10; the error of `ddcutil` otherwise.
pub fn read<R: Runner>(host: &Host<R>, connector: &str) -> Result<Level, Error> {
    let bus = bus(host, connector).ok_or_else(|| no_bus(connector))?;
    read_on(host, bus, connector)
}

/// Sets `connector`'s brightness to `percent` of its screen's maximum and
/// returns the level set. The maximum is read first (screens differ: 100,
/// 255, 50), and the write is not read back (`--noverify`): a screen that
/// takes the value but is slow to report it would otherwise be retried.
/// The bus is looked up once and the write goes to the bus that was read,
/// never to another the connector names a moment later (a review on
/// #371). That is a bus, not a screen: a screen swapped on the same
/// cable in the milliseconds between the read and the write is not told
/// apart.
///
/// # Errors
///
/// As [`read`], and the error of the write.
pub fn set<R: Runner>(host: &Host<R>, connector: &str, percent: u8) -> Result<Level, Error> {
    let bus = bus(host, connector).ok_or_else(|| no_bus(connector))?;
    let now = read_on(host, bus, connector)?;
    write_on(host, bus, now, now.raw(percent))
}

fn write_on<R: Runner>(host: &Host<R>, bus: u32, now: Level, raw: u16) -> Result<Level, Error> {
    ddcutil(
        host,
        bus,
        &[
            "--noverify",
            "setvcp",
            &format!("{BRIGHTNESS:02x}"),
            &raw.to_string(),
        ],
    )?;
    Ok(Level {
        current: raw,
        max: now.max,
    })
}

/// `percent` moved by `delta` points, held between 0 and 100.
pub fn stepped(percent: u8, delta: i16) -> u8 {
    u8::try_from(
        i16::from(percent.min(100))
            .saturating_add(delta)
            .clamp(0, 100),
    )
    .unwrap_or(100)
}

/// The raw level `delta` percent points away from `now`: at least one raw
/// level when `delta` is not zero and there is room, so a screen with few
/// levels (50) still moves on `-1` (Greptile on #371), never past 0 or the
/// screen's maximum; a step of 0 keeps the level as it is, never rounded
/// through a percent (a review on #371).
pub fn step_raw(now: Level, delta: i16) -> u16 {
    let cur = now.current.min(now.max);
    if delta == 0 {
        return cur;
    }
    let target = now.raw(stepped(now.percent(), delta));
    match delta.signum() {
        1 if target <= cur => cur.saturating_add(1).min(now.max),
        -1 if target >= cur => cur.saturating_sub(1),
        _ => target,
    }
}

/// Moves `connector`'s brightness by `delta` percent points, from the level
/// the screen says now, and returns the level set; one bus lookup, the
/// write to the bus read, as [`set`].
///
/// # Errors
///
/// As [`set`].
pub fn step<R: Runner>(host: &Host<R>, connector: &str, delta: i16) -> Result<Level, Error> {
    let bus = bus(host, connector).ok_or_else(|| no_bus(connector))?;
    let now = read_on(host, bus, connector)?;
    write_on(host, bus, now, step_raw(now, delta))
}

fn no_bus(connector: &str) -> Error {
    Error::Unsupported(format!(
        "{connector}: no DDC/CI channel (a built-in screen, a virtual one, or a driver that gives none)"
    ))
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use std::cell::RefCell;
    use std::os::unix::fs::symlink;

    #[derive(Debug, Default)]
    struct Fake {
        calls: RefCell<Vec<Vec<String>>>,
        reply: String,
        /// Exit non-zero, `reply` on stdout (ddcutil's `VCP 10 ERR`).
        fail: bool,
        /// The first this many calls exit non-zero with `VCP 10 ERR`, then
        /// `reply` (an exchange that failed once).
        fail_first: std::cell::Cell<u32>,
        /// A `ddc` link moved to bus 9 on the first call: another screen
        /// on that connector between the read and the write.
        swap: RefCell<Option<std::path::PathBuf>>,
    }
    impl Runner for &Fake {
        fn run(
            &self,
            program: &str,
            args: &[&str],
            _stdin: Option<&[u8]>,
            timeout: Duration,
        ) -> Result<String, Error> {
            assert_eq!(program, "ddcutil");
            assert_eq!(timeout, DDC_TIMEOUT);
            self.calls
                .borrow_mut()
                .push(args.iter().map(|s| (*s).to_owned()).collect());
            if let Some(link) = self.swap.borrow_mut().take() {
                std::fs::remove_file(&link).expect("old link");
                symlink("../../i2c-9", &link).expect("new link");
            }
            if self.fail_first.get() > 0 {
                self.fail_first.set(self.fail_first.get() - 1);
                return Err(Error::Failed {
                    program: program.to_owned(),
                    code: Some(1),
                    stderr: String::new(),
                    stdout: "VCP 10 ERR\n".to_owned(),
                });
            }
            if self.fail {
                return Err(Error::Failed {
                    program: program.to_owned(),
                    code: Some(1),
                    stderr: String::new(),
                    stdout: self.reply.clone(),
                });
            }
            Ok(self.reply.clone())
        }
    }

    fn host<'a>(root: &Path, fake: &'a Fake) -> Host<&'a Fake> {
        Host {
            root: root.to_owned(),
            runner: fake,
            state_dir: root.join("state"),
            runtime_dir: None,
        }
    }

    /// A card with `connector`, its `ddc` link pointing at `target`.
    fn connector(root: &Path, dir: &str, target: Option<&str>) {
        let d = root.join("sys/class/drm").join(dir);
        std::fs::create_dir_all(&d).expect("connector dir");
        if let Some(t) = target {
            symlink(t, d.join("ddc")).expect("ddc link");
        }
    }

    #[test]
    fn the_bus_is_the_connectors_own_ddc_link() {
        let t = tempfile::tempdir().expect("temp dir");
        let f = Fake::default();
        connector(
            t.path(),
            "card1-DP-1",
            Some("../../../../devices/pci0000:00/0000:00:02.0/i2c-7"),
        );
        connector(t.path(), "card1-HDMI-A-1", Some("../../i2c-12"));
        connector(t.path(), "card1-eDP-1", None);
        let h = host(t.path(), &f);
        assert_eq!(bus(&h, "DP-1"), Some(7));
        assert_eq!(bus(&h, "HDMI-A-1"), Some(12));
        assert_eq!(bus(&h, "eDP-1"), None, "no link: no bus, never a guess");
        assert_eq!(bus(&h, "DP-2"), None);
    }

    #[test]
    fn a_connector_name_never_reaches_a_path_unchecked() {
        let t = tempfile::tempdir().expect("temp dir");
        let f = Fake::default();
        connector(t.path(), "card0-DP-1", Some("../../i2c-3"));
        let h = host(t.path(), &f);
        for bad in [
            "",
            "../DP-1",
            "DP-1/..",
            "DP 1",
            "-DP-1",
            "DP-1;reboot",
            "*",
        ] {
            assert_eq!(bus(&h, bad), None, "{bad:?}");
        }
        // A suffix match is a whole connector, not the end of another.
        connector(t.path(), "card0-eDP-1", Some("../../i2c-4"));
        assert_eq!(bus(&h, "DP-1"), Some(3));
    }

    #[test]
    fn a_link_that_is_not_an_i2c_bus_is_no_bus() {
        let t = tempfile::tempdir().expect("temp dir");
        let f = Fake::default();
        connector(t.path(), "card0-DP-1", Some("../../i2c-"));
        connector(t.path(), "card0-DP-2", Some("../../i2c-3x"));
        connector(t.path(), "card0-DP-3", Some("../../spi-3"));
        connector(t.path(), "cardX-DP-4", Some("../../i2c-3"));
        let h = host(t.path(), &f);
        for c in ["DP-1", "DP-2", "DP-3", "DP-4"] {
            assert_eq!(bus(&h, c), None, "{c}");
        }
    }

    #[test]
    fn two_cards_naming_one_connector_is_no_answer_even_when_one_has_no_link() {
        // Greptile on #371: the screen asked for may be card0's, which has
        // no link; card1's link is another screen's.
        let t = tempfile::tempdir().expect("temp dir");
        let f = Fake::default();
        connector(t.path(), "card0-DP-1", None);
        connector(t.path(), "card1-DP-1", Some("../../i2c-9"));
        assert_eq!(bus(&host(t.path(), &f), "DP-1"), None);
    }

    #[test]
    fn a_step_on_a_screen_with_few_levels_moves_one_level_at_least() {
        // Greptile on #371: 25 of 50 is 50 %; -1 is 49 %, which rounds
        // back to 25, and the screen would never move.
        let l = |current, max| Level { current, max };
        assert_eq!(step_raw(l(25, 50), -1), 24);
        assert_eq!(step_raw(l(25, 50), 1), 26);
        assert_eq!(step_raw(l(25, 50), 0), 25);
        assert_eq!(step_raw(l(25, 50), -10), 20);
        assert_eq!(step_raw(l(0, 50), -1), 0);
        assert_eq!(step_raw(l(50, 50), 1), 50);
        // Many levels: the step is the percent's own.
        assert_eq!(step_raw(l(128, 255), 5), 140);
    }

    #[test]
    fn a_step_writes_from_the_level_the_screen_says() {
        let t = tempfile::tempdir().expect("temp dir");
        connector(t.path(), "card1-DP-1", Some("../../i2c-7"));
        let f = Fake {
            reply: "VCP 10 C 25 50\n".into(),
            ..Fake::default()
        };
        let h = host(t.path(), &f);
        assert_eq!(
            step(&h, "DP-1", -1).expect("step"),
            Level {
                current: 24,
                max: 50
            }
        );
        assert_eq!(
            f.calls.borrow().last().expect("a call"),
            &["--bus", "7", "--brief", "--noverify", "setvcp", "10", "24"]
        );
    }

    #[test]
    fn a_screen_without_the_feature_is_unsupported_though_ddcutil_fails() {
        // ddcutil prints `VCP 10 ERR` and exits non-zero (CodeRabbit on
        // #371): unsupported, exit 2, and never written.
        let t = tempfile::tempdir().expect("temp dir");
        connector(t.path(), "card1-DP-1", Some("../../i2c-7"));
        let f = Fake {
            reply: "VCP 10 ERR\n".into(),
            fail: true,
            ..Fake::default()
        };
        let h = host(t.path(), &f);
        assert!(matches!(read(&h, "DP-1"), Err(Error::Unsupported(_))));
        assert!(matches!(set(&h, "DP-1", 40), Err(Error::Unsupported(_))));
        assert!(matches!(step(&h, "DP-1", 5), Err(Error::Unsupported(_))));
        assert!(
            f.calls
                .borrow()
                .iter()
                .all(|c| !c.iter().any(|a| a == "setvcp"))
        );
        // Any other failure is the failure.
        let g = Fake {
            reply: String::new(),
            fail: true,
            ..Fake::default()
        };
        let h = host(t.path(), &g);
        assert!(matches!(read(&h, "DP-1"), Err(Error::Failed { .. })));
    }

    #[test]
    fn a_failed_exchange_is_asked_again_once_before_it_is_unsupported() {
        // A review on #371: `VCP 10 ERR` is also what a failed exchange
        // says. Once is asked again; twice is the screen's answer.
        let t = tempfile::tempdir().expect("temp dir");
        connector(t.path(), "card1-DP-1", Some("../../i2c-7"));
        let f = Fake {
            reply: "VCP 10 C 50 100\n".into(),
            fail_first: std::cell::Cell::new(1),
            ..Fake::default()
        };
        let h = host(t.path(), &f);
        assert_eq!(
            read(&h, "DP-1").expect("the second ask answers"),
            Level {
                current: 50,
                max: 100
            }
        );
        assert_eq!(f.calls.borrow().len(), 2);
        for fail in [true, false] {
            let g = Fake {
                reply: "VCP 10 ERR\n".into(),
                fail,
                ..Fake::default()
            };
            let h = host(t.path(), &g);
            assert!(matches!(read(&h, "DP-1"), Err(Error::Unsupported(_))));
            assert_eq!(g.calls.borrow().len(), READS, "asked twice, no more");
        }
        // A reply that is neither a level nor ERR is not asked again.
        let k = Fake {
            reply: "VCP 10 SNC x01\n".into(),
            ..Fake::default()
        };
        let h = host(t.path(), &k);
        assert!(matches!(read(&h, "DP-1"), Err(Error::Unsupported(_))));
        assert_eq!(k.calls.borrow().len(), 1);
    }

    #[test]
    fn a_step_of_nothing_keeps_the_level() {
        let now = Level {
            current: 60,
            max: 255,
        };
        assert_eq!(step_raw(now, 0), 60, "not rounded through 24 %");
        let t = tempfile::tempdir().expect("temp dir");
        connector(t.path(), "card1-DP-1", Some("../../i2c-7"));
        let f = Fake {
            reply: "VCP 10 C 60 255\n".into(),
            ..Fake::default()
        };
        let h = host(t.path(), &f);
        assert_eq!(step(&h, "DP-1", 0).expect("step").current, 60);
    }

    #[test]
    fn the_write_goes_to_the_bus_that_was_read() {
        // The connector's link moves to another bus between the read and
        // the write (a review on #371): bus 7 was read, bus 7 is written,
        // never the bus the connector names a moment later. Bus routing
        // only; the raw value for the read maximum is pinned by
        // `read_and_set_ask_that_bus_only`.
        let t = tempfile::tempdir().expect("temp dir");
        connector(t.path(), "card1-DP-1", Some("../../i2c-7"));
        let link = t.path().join("sys/class/drm/card1-DP-1/ddc");
        for op in 0..2 {
            let f = Fake {
                reply: "VCP 10 C 50 100\n".into(),
                swap: RefCell::new(Some(link.clone())),
                ..Fake::default()
            };
            let h = host(t.path(), &f);
            if op == 0 {
                set(&h, "DP-1", 40).expect("set");
            } else {
                step(&h, "DP-1", 5).expect("step");
            }
            let calls = f.calls.borrow();
            assert_eq!(calls.len(), 2);
            assert!(calls.iter().all(|c| c[..2] == ["--bus", "7"]), "{calls:?}");
            drop(calls);
            std::fs::remove_file(&link).expect("link");
            symlink("../../i2c-7", &link).expect("link back");
        }
    }

    #[test]
    fn two_cards_naming_one_connector_with_two_buses_is_no_answer() {
        let t = tempfile::tempdir().expect("temp dir");
        let f = Fake::default();
        connector(t.path(), "card0-DP-1", Some("../../i2c-3"));
        connector(t.path(), "card1-DP-1", Some("../../i2c-9"));
        assert_eq!(bus(&host(t.path(), &f), "DP-1"), None);
    }

    #[test]
    fn the_brief_reply_is_read_strictly() {
        assert_eq!(
            parse_getvcp("VCP 10 C 50 100\n", BRIGHTNESS),
            Some(Level {
                current: 50,
                max: 100
            })
        );
        assert_eq!(
            parse_getvcp("VCP 10 C 128 255", BRIGHTNESS)
                .expect("a level")
                .percent(),
            50
        );
        for bad in [
            "",
            "VCP 10 ERR",
            "VCP 10 SNC x01",
            "VCP 12 C 50 100",
            "VCP 10 C 50",
            "VCP 10 C 50 0",
            "VCP 10 C 150 100",
            "VCP 10 C 50 100 7",
            "VCP 10 C -5 100",
            "Display not found",
        ] {
            assert_eq!(parse_getvcp(bad, BRIGHTNESS), None, "{bad:?}");
        }
    }

    #[test]
    fn percent_and_raw_follow_the_screens_own_maximum() {
        let l = Level {
            current: 0,
            max: 255,
        };
        assert_eq!(l.raw(40), 102);
        assert_eq!(l.raw(100), 255);
        assert_eq!(l.raw(0), 0);
        assert_eq!(l.raw(250), 255, "over 100 is 100");
        let l = Level {
            current: 33,
            max: 50,
        };
        assert_eq!(l.percent(), 66);
        assert_eq!(l.raw(66), 33);
        assert_eq!(Level { current: 9, max: 0 }.percent(), 0);
    }

    #[test]
    fn a_step_is_held_between_none_and_full() {
        assert_eq!(stepped(50, 5), 55);
        assert_eq!(stepped(98, 5), 100);
        assert_eq!(stepped(3, -5), 0);
        assert_eq!(stepped(200, -10), 90, "a level over 100 is 100 first");
        assert_eq!(stepped(0, i16::MIN), 0);
        assert_eq!(stepped(100, i16::MAX), 100);
    }

    #[test]
    fn read_and_set_ask_that_bus_only() {
        let t = tempfile::tempdir().expect("temp dir");
        connector(t.path(), "card1-DP-1", Some("../../i2c-7"));
        let f = Fake {
            reply: "VCP 10 C 60 255\n".into(),
            ..Fake::default()
        };
        let h = host(t.path(), &f);
        assert_eq!(read(&h, "DP-1").expect("a level").percent(), 24);
        let set_to = set(&h, "DP-1", 40).expect("set");
        assert_eq!(
            set_to,
            Level {
                current: 102,
                max: 255
            }
        );
        let calls = f.calls.borrow();
        assert_eq!(calls[0], ["--bus", "7", "--brief", "getvcp", "10"]);
        assert_eq!(
            calls.last().expect("a call"),
            &["--bus", "7", "--brief", "--noverify", "setvcp", "10", "102"]
        );
        assert!(calls.iter().all(|c| c[..2] == ["--bus", "7"]));
    }

    #[test]
    fn no_bus_runs_nothing() {
        let t = tempfile::tempdir().expect("temp dir");
        connector(t.path(), "card1-eDP-1", None);
        let f = Fake::default();
        let h = host(t.path(), &f);
        assert!(matches!(read(&h, "eDP-1"), Err(Error::Unsupported(_))));
        assert!(matches!(set(&h, "eDP-1", 40), Err(Error::Unsupported(_))));
        assert!(f.calls.borrow().is_empty());
    }

    #[test]
    fn a_screen_that_does_not_say_its_level_is_unsupported_and_never_written() {
        let t = tempfile::tempdir().expect("temp dir");
        connector(t.path(), "card1-DP-1", Some("../../i2c-7"));
        let f = Fake {
            reply: "VCP 10 ERR\n".into(),
            ..Fake::default()
        };
        let h = host(t.path(), &f);
        assert!(matches!(set(&h, "DP-1", 40), Err(Error::Unsupported(_))));
        assert!(
            f.calls
                .borrow()
                .iter()
                .all(|c| !c.iter().any(|a| a == "setvcp"))
        );
    }
}
