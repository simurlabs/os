//! The touchpad and mouse side of the Keyboard panel (ADR 0205):
//! `simurvan pointer get` and `simurvan pointer set`.
//!
//! `get` reads Hyprland's options and whether a touchpad is there (a
//! pointer device named touchpad or trackpad). `set` checks the choice,
//! applies it at once with `hyprctl eval`, and keeps it in a block of
//! `~/.config/simurvan/input.lua` that is this panel's alone, next to the
//! keyboard's; every other line of that file is kept.

use crate::keyboard_panel::{hyprctl, merge_block};
use crate::write_text;
use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE};
use serde::{Deserialize, Serialize};
use std::fmt::Write as _;
use std::path::PathBuf;
use std::process::ExitCode;

/// The panel's block in the user's input.lua.
pub const BEGIN: &str = "-- simurvan: Pointer panel (written by the panel; change it there) begin";
pub const END: &str = "-- simurvan: Pointer panel end";

/// The pointer as Hyprland has it now.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[allow(
    clippy::struct_excessive_bools,
    reason = "each is one independent on/off switch Hyprland keeps, read back as JSON"
)]
pub struct Pointer {
    /// Whether this machine has a touchpad: its rows show only then.
    pub touchpad: bool,
    /// Touchpad: content follows the fingers.
    pub natural_scroll: bool,
    pub tap_to_click: bool,
    pub disable_while_typing: bool,
    /// A mouse wheel: content follows the wheel like a touchpad.
    pub mouse_natural_scroll: bool,
    /// Pointer speed in tenths, -10 (slowest) to 10; 0 is the default.
    pub speed: i32,
    /// Whether the touchpad itself is on (its device's `enabled`); on
    /// unless the panel turned it off.
    #[serde(default = "yes")]
    pub touchpad_enabled: bool,
}

const fn yes() -> bool {
    true
}

/// What `set` may change; what is not given stays.
#[derive(Debug, Default, Clone, Copy)]
pub struct Change {
    pub natural_scroll: Option<bool>,
    pub tap_to_click: Option<bool>,
    pub disable_while_typing: Option<bool>,
    pub mouse_natural_scroll: Option<bool>,
    pub speed: Option<i32>,
    pub touchpad_enabled: Option<bool>,
}

impl Pointer {
    #[must_use]
    pub fn with(mut self, c: Change) -> Self {
        if let Some(v) = c.natural_scroll {
            self.natural_scroll = v;
        }
        if let Some(v) = c.tap_to_click {
            self.tap_to_click = v;
        }
        if let Some(v) = c.disable_while_typing {
            self.disable_while_typing = v;
        }
        if let Some(v) = c.mouse_natural_scroll {
            self.mouse_natural_scroll = v;
        }
        if let Some(v) = c.speed {
            self.speed = v;
        }
        if let Some(v) = c.touchpad_enabled {
            self.touchpad_enabled = v;
        }
        self
    }
}

/// Why a speed cannot be used.
pub fn check(p: &Pointer) -> Result<(), String> {
    if !(-10..=10).contains(&p.speed) {
        return Err("speed is -10 to 10".into());
    }
    Ok(())
}

/// Hyprland's sensitivity (-1.0 to 1.0) in tenths, rounded.
#[must_use]
pub fn tenths(sensitivity: f64) -> i32 {
    // Clamped first, so the cast cannot overflow.
    #[allow(clippy::cast_possible_truncation, reason = "clamped to -10..=10")]
    let t = (sensitivity.clamp(-1.0, 1.0) * 10.0).round() as i32;
    t
}

/// A Lua string literal of `s`.
fn lua_string(s: &str) -> String {
    let mut o = String::from("\"");
    for c in s.chars() {
        match c {
            '\\' => o.push_str("\\\\"),
            '"' => o.push_str("\\\""),
            '\n' => o.push_str("\\n"),
            c => o.push(c),
        }
    }
    o.push('"');
    o
}

/// The setting as Lua, read by `hyprctl eval` and input.lua: one line for
/// the options, then one per touchpad turning its device on or off.
#[must_use]
pub fn rule(p: &Pointer, pads: &[String]) -> String {
    let speed = if p.speed == 0 {
        "0.0".to_owned()
    } else {
        format!(
            "{}{}.{}",
            if p.speed < 0 { "-" } else { "" },
            p.speed.abs() / 10,
            p.speed.abs() % 10
        )
    };
    let mut line = format!(
        "hl.config({{ input = {{ sensitivity = {speed}, natural_scroll = {}, touchpad = {{ natural_scroll = {}, tap_to_click = {}, disable_while_typing = {} }} }} }})",
        p.mouse_natural_scroll, p.natural_scroll, p.tap_to_click, p.disable_while_typing
    );
    for n in pads {
        let _ = write!(
            line,
            "\nhl.device({{ name = {}, enabled = {} }})",
            lua_string(n),
            p.touchpad_enabled
        );
    }
    line
}

/// Whether the panel's kept block in input.lua leaves the touchpad on:
/// off only when the block turns a device off.
#[must_use]
pub fn kept_enabled(file: &str) -> bool {
    let Some(start) = file.find(BEGIN) else {
        return true;
    };
    let block = &file[start..];
    let block = block.find(END).map_or(block, |e| &block[..e]);
    !block
        .lines()
        .any(|l| l.starts_with("hl.device(") && l.contains("enabled = false"))
}

#[derive(Debug, Deserialize)]
struct Devices {
    #[serde(default)]
    mice: Vec<Mouse>,
}
#[derive(Debug, Deserialize)]
struct Mouse {
    #[serde(default)]
    name: String,
}

/// The touchpads `hyprctl -j devices` lists, by name.
#[must_use]
pub fn touchpad_names(devices_json: &str) -> Vec<String> {
    serde_json::from_str::<Devices>(devices_json).map_or_else(
        |_| Vec::new(),
        |d| {
            d.mice
                .into_iter()
                .filter(|m| {
                    let n = m.name.to_ascii_lowercase();
                    n.contains("touchpad") || n.contains("trackpad")
                })
                .map(|m| m.name)
                .collect()
        },
    )
}

/// The touchpads the panel's kept block in input.lua names, in order.
#[must_use]
pub fn kept_pads(file: &str) -> Vec<String> {
    let Some(start) = file.find(BEGIN) else {
        return Vec::new();
    };
    let block = &file[start..];
    let block = block.find(END).map_or(block, |e| &block[..e]);
    block
        .lines()
        .filter(|l| l.starts_with("hl.device("))
        .filter_map(|l| l.split_once("name = \"").map(|(_, rest)| rest))
        .filter_map(|rest| {
            let mut o = String::new();
            let mut it = rest.chars();
            while let Some(c) = it.next() {
                match c {
                    '"' => return Some(o),
                    '\\' => match it.next()? {
                        'n' => o.push('\n'),
                        e => o.push(e),
                    },
                    c => o.push(c),
                }
            }
            None
        })
        .collect()
}

/// The touchpads to read and to set: those Hyprland lists, then any the
/// kept block names that it does not. Hyprland may leave a disabled device
/// out of its list; its kept name keeps the row on the page and lets
/// "on" reach it again (ADR 0344).
#[must_use]
pub fn known_pads(listed: Vec<String>, file: &str) -> Vec<String> {
    let mut all = listed;
    for n in kept_pads(file) {
        if !all.contains(&n) {
            all.push(n);
        }
    }
    all
}

fn kept_file() -> String {
    user_file()
        .and_then(|p| std::fs::read_to_string(p).ok())
        .unwrap_or_default()
}

fn pads() -> Vec<String> {
    let listed = hyprctl(&["-j", "devices"])
        .map(|d| touchpad_names(&d))
        .unwrap_or_default();
    known_pads(listed, &kept_file())
}

#[derive(Debug, Deserialize)]
struct OptionValue {
    #[serde(default)]
    int: Option<i64>,
    #[serde(default)]
    float: Option<f64>,
}

fn option(name: &str) -> Result<OptionValue, ExitCode> {
    let out = hyprctl(&["-j", "getoption", name])?;
    serde_json::from_str(&out).map_err(|e| {
        eprintln!("error: hyprctl getoption {name}: {e}");
        ExitCode::from(EXIT_FAILED)
    })
}

/// Tap to click, by the name Hyprland's Lua config gives it first; the
/// dashed name of the older config only when that one is not known.
pub const TAP_TO_CLICK: [&str; 2] = ["input:touchpad:tap_to_click", "input:touchpad:tap-to-click"];

/// The first of `names` that `look` can read.
fn first_option<F>(names: &[&str], look: F) -> Result<OptionValue, ExitCode>
where
    F: Fn(&str) -> Result<OptionValue, ExitCode>,
{
    let mut last = Err(ExitCode::from(EXIT_FAILED));
    for n in names {
        last = look(n);
        if last.is_ok() {
            return last;
        }
    }
    last
}

fn current(pads: &[String]) -> Result<Pointer, ExitCode> {
    let on = |n, d: bool| option(n).map(|o| o.int.map_or(d, |v| v != 0));
    let kept = kept_file();
    Ok(Pointer {
        touchpad: !pads.is_empty(),
        touchpad_enabled: kept_enabled(&kept),
        natural_scroll: on("input:touchpad:natural_scroll", true)?,
        tap_to_click: first_option(&TAP_TO_CLICK, option)?
            .int
            .is_none_or(|v| v != 0),
        disable_while_typing: on("input:touchpad:disable_while_typing", true)?,
        mouse_natural_scroll: on("input:natural_scroll", false)?,
        speed: tenths(option("input:sensitivity")?.float.unwrap_or(0.0)),
    })
}

fn user_file() -> Option<PathBuf> {
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config")))?;
    Some(base.join("simurvan").join("input.lua"))
}

/// `simurvan pointer get`: the touchpad and mouse now, as JSON.
pub fn get() -> ExitCode {
    let p = match current(&pads()) {
        Ok(p) => p,
        Err(c) => return c,
    };
    match serde_json::to_string(&p) {
        Ok(j) => crate::emit(&(j + "\n")).err().unwrap_or(ExitCode::SUCCESS),
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_FAILED)
        }
    }
}

/// `simurvan pointer set`: check, apply now, and keep in input.lua.
pub fn set(change: Change) -> ExitCode {
    let pads = pads();
    let p = match current(&pads) {
        Ok(p) => p.with(change),
        Err(c) => return c,
    };
    if let Err(e) = check(&p) {
        eprintln!("error: {e}");
        return ExitCode::from(EXIT_USAGE);
    }
    let line = rule(&p, &pads);
    match hyprctl(&["eval", &line]) {
        Ok(o) if o.trim() == "ok" => {}
        Ok(o) => {
            eprintln!("error: hyprctl eval: {}", o.trim());
            return ExitCode::from(EXIT_FAILED);
        }
        Err(c) => return c,
    }
    let Some(path) = user_file() else {
        eprintln!("error: no home to keep the pointer in");
        return ExitCode::from(EXIT_IO);
    };
    let file = std::fs::read_to_string(&path).unwrap_or_default();
    if let Err(e) = write_text(&path, &merge_block(&file, BEGIN, END, &line)) {
        eprintln!("error: could not write {}: {e}", path.display());
        return ExitCode::from(EXIT_IO);
    }
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::unwrap_used,
        reason = "a test fails loudly on a broken fixture"
    )]
    use super::*;

    fn base() -> Pointer {
        Pointer {
            touchpad: true,
            natural_scroll: true,
            tap_to_click: true,
            disable_while_typing: true,
            mouse_natural_scroll: false,
            speed: 0,
            touchpad_enabled: true,
        }
    }

    #[test]
    fn the_touchpad_is_turned_on_and_off_by_its_device() {
        let pads = vec!["elan0712:00-04f3:30fd-touchpad".to_owned()];
        let on = rule(&base(), &pads);
        assert!(on.ends_with(
            "\nhl.device({ name = \"elan0712:00-04f3:30fd-touchpad\", enabled = true })"
        ));
        let off = base().with(Change {
            touchpad_enabled: Some(false),
            ..Change::default()
        });
        assert!(!off.touchpad_enabled && off.tap_to_click);
        assert!(
            rule(&off, &pads).contains(
                "hl.device({ name = \"elan0712:00-04f3:30fd-touchpad\", enabled = false })"
            )
        );
        // No touchpad: no device line.
        assert!(!rule(&off, &[]).contains("hl.device"));
        // A quote in a name cannot break the Lua.
        assert!(rule(&off, &["a\"b".to_owned()]).contains(r#"name = "a\"b""#));
    }

    #[test]
    fn the_touchpads_are_listed_by_name() {
        assert_eq!(
            touchpad_names(
                r#"{"mice":[{"name":"logitech-usb-receiver"},{"name":"elan0712:00-04f3:30fd-touchpad"}]}"#
            ),
            vec!["elan0712:00-04f3:30fd-touchpad".to_owned()]
        );
        assert_eq!(touchpad_names("not json").len(), 0);
    }

    #[test]
    fn whether_the_touchpad_is_on_is_read_from_the_kept_block() {
        let off = format!(
            "x\n{BEGIN}\nhl.config({{}})\nhl.device({{ name = \"t\", enabled = false }})\n{END}\n"
        );
        assert!(!kept_enabled(&off));
        let on = off.replace("enabled = false", "enabled = true");
        assert!(kept_enabled(&on));
        assert!(kept_enabled(""));
        // A line outside the block is not the panel's.
        assert!(kept_enabled(
            "hl.device({ name = \"t\", enabled = false })\n"
        ));
    }

    #[test]
    fn get_says_touchpad_enabled_and_old_json_reads_as_on() {
        let j = serde_json::to_string(&base()).unwrap();
        assert!(j.contains("\"touchpad_enabled\":true"));
        let old: Pointer = serde_json::from_str(
            r#"{"touchpad":true,"natural_scroll":true,"tap_to_click":true,"disable_while_typing":true,"mouse_natural_scroll":false,"speed":0}"#,
        )
        .unwrap();
        assert!(old.touchpad_enabled);
    }

    #[test]
    fn the_rule_says_every_choice() {
        assert_eq!(
            rule(&base(), &[]),
            "hl.config({ input = { sensitivity = 0.0, natural_scroll = false, touchpad = { natural_scroll = true, tap_to_click = true, disable_while_typing = true } } })"
        );
        let slow = base().with(Change {
            speed: Some(-3),
            tap_to_click: Some(false),
            ..Change::default()
        });
        assert!(rule(&slow, &[]).contains("sensitivity = -0.3,"));
        assert!(rule(&slow, &[]).contains("tap_to_click = false"));
        let fast = base().with(Change {
            speed: Some(10),
            ..Change::default()
        });
        assert!(rule(&fast, &[]).contains("sensitivity = 1.0,"));
    }

    #[test]
    fn a_speed_out_of_range_is_refused() {
        assert!(check(&base()).is_ok());
        let p = base().with(Change {
            speed: Some(11),
            ..Change::default()
        });
        assert!(check(&p).is_err());
        assert_eq!(tenths(-0.25), -3);
        assert_eq!(tenths(4.0), 10);
    }

    #[test]
    fn what_is_not_given_stays() {
        let p = base().with(Change {
            mouse_natural_scroll: Some(true),
            ..Change::default()
        });
        assert!(p.mouse_natural_scroll && p.natural_scroll && p.tap_to_click && p.speed == 0);
    }

    #[test]
    fn a_touchpad_is_found_by_its_name() {
        assert_eq!(touchpad_names(r#"{"mice":[{"name":"logitech-usb-receiver"},{"name":"elan0712:00-04f3:30fd-touchpad"}]}"#).len(), 1);
        assert_eq!(
            touchpad_names(r#"{"mice":[{"name":"Apple Magic Trackpad"}]}"#).len(),
            1
        );
        assert_eq!(
            touchpad_names(r#"{"mice":[{"name":"logitech-usb-receiver"}]}"#).len(),
            0
        );
        assert_eq!(touchpad_names("not json").len(), 0);
    }

    #[test]
    fn its_block_is_its_own_beside_the_keyboards() {
        let kb = format!(
            "{}\nK\n{}\n",
            crate::keyboard_panel::BEGIN,
            crate::keyboard_panel::END
        );
        let once = merge_block(&kb, BEGIN, END, "P");
        assert!(once.starts_with(&kb));
        assert!(once.ends_with(&format!("{BEGIN}\nP\n{END}\n")));
        let twice = merge_block(&once, BEGIN, END, "Q");
        assert_eq!(twice.matches(BEGIN).count(), 1);
        assert!(twice.contains("\nQ\n") && !twice.contains("\nP\n"));
    }

    #[test]
    fn tap_to_click_is_read_by_the_name_the_lua_config_uses() {
        // Hyprland's Lua config names it tap_to_click (input.lua, the
        // 0.57 stubs); the dashed name is only a fallback.
        assert_eq!(TAP_TO_CLICK[0], "input:touchpad:tap_to_click");
        assert_eq!(TAP_TO_CLICK[1], "input:touchpad:tap-to-click");
        let only_underscore = |n: &str| {
            if n == "input:touchpad:tap_to_click" {
                Ok(OptionValue {
                    int: Some(0),
                    float: None,
                })
            } else {
                Err(ExitCode::from(EXIT_FAILED))
            }
        };
        let o = first_option(&TAP_TO_CLICK, only_underscore).unwrap();
        assert_eq!(o.int, Some(0));
        let only_dashed = |n: &str| {
            if n == "input:touchpad:tap-to-click" {
                Ok(OptionValue {
                    int: Some(1),
                    float: None,
                })
            } else {
                Err(ExitCode::from(EXIT_FAILED))
            }
        };
        assert_eq!(
            first_option(&TAP_TO_CLICK, only_dashed).unwrap().int,
            Some(1)
        );
        assert!(first_option(&TAP_TO_CLICK, |_| Err(ExitCode::from(EXIT_FAILED))).is_err());
    }

    #[test]
    fn a_touchpad_turned_off_is_still_known_when_the_list_hides_it() {
        let file = format!(
            "x\n{BEGIN}\nhl.config({{}})\nhl.device({{ name = \"pad \\\"one\\\"\", enabled = false }})\n{END}\n"
        );
        assert_eq!(kept_pads(&file), vec!["pad \"one\"".to_string()]);
        // Hyprland may drop a disabled device from its list: the kept name
        // still counts, so the row stays and turning it on reaches it.
        assert_eq!(
            known_pads(Vec::new(), &file),
            vec!["pad \"one\"".to_string()]
        );
        assert_eq!(
            known_pads(vec!["pad \"one\"".into(), "b".into()], &file),
            vec!["pad \"one\"".to_string(), "b".to_string()]
        );
        assert_eq!(kept_pads("no block"), Vec::<String>::new());
    }
}
