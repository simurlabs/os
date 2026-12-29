//! The Monitors panel's side in Rust (ADR 0189): `simurvan monitors list`,
//! `try`, `keep` and `revert`. Since ADR 0254 a try can carry the whole
//! layout (`--layout`): where every screen sits, which one is the main
//! screen, which are off and which show a copy of another, and variable
//! refresh where a screen takes it; one trial, one revert, one keep.
//!
//! A change is tried before it is kept. `try` applies the new mode and
//! scale at once, writes down what the screen had before, and leaves a
//! revert running on its own: unless `keep` comes within the time given
//! (15 s), the screen goes back by itself, even when the shell died or the
//! picture is black. Only `keep` writes the choice, into a block of
//! `~/.config/simurvan/monitors.lua` that is the panel's alone; the rest of
//! that file is never touched. A screen with a rule there is the user's:
//! `monitors apply` leaves it alone (audit UI-2).

use crate::machine::{HYPRCTL_LIMIT, HyprMonitor, STEPS, show, valid};
use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE};
use serde::{Deserialize, Serialize};
use std::fmt::Write as _;
use std::io::{self, Write as _};
use std::os::unix::fs::{DirBuilderExt as _, MetadataExt as _, OpenOptionsExt as _};
use std::path::{Component, Path, PathBuf};
use std::process::ExitCode;

/// How long a tried change stays without `keep`.
pub const TRIAL_SECONDS: u64 = 15;

/// The panel's block in the user's monitors.lua.
pub const BEGIN: &str = "-- simurvan: Monitors panel (written by the panel; change it there) begin";
pub const END: &str = "-- simurvan: Monitors panel end";

/// One mode a screen offers.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Mode {
    pub width: u32,
    pub height: u32,
    /// Hz, as hyprctl gives it (60.00 → 60.0).
    pub refresh: f64,
    /// The scales this mode shows without blur, in 1/120 steps.
    pub scales: Vec<u32>,
}

/// One screen, as the panel shows it.
#[derive(Debug, Serialize)]
#[allow(
    clippy::struct_excessive_bools,
    reason = "plain JSON for the panel, one flag per thing it shows"
)]
pub struct Screen {
    pub name: String,
    /// Make and model, for people (`Dell U2720Q`), else the connector.
    pub title: String,
    pub width: u32,
    pub height: u32,
    pub refresh: f64,
    /// The scale now, in 1/120 steps.
    pub scale: u32,
    pub x: i32,
    pub y: i32,
    pub internal: bool,
    pub disabled: bool,
    /// The rotation now, as Wayland numbers it (0 normal, 1 90°, 2 180°,
    /// 3 270°; 4–7 flipped), kept by every rule the panel writes.
    pub transform: u8,
    /// The screen's native mode (`[width, height]`): the DRM connector's
    /// preferred mode, which the kernel lists first in sysfs (ADR 0238).
    /// `None` when sysfs does not name the connector.
    pub native: Option<[u32; 2]>,
    /// Every mode no larger than [`Screen::native`] (ADR 0238), plus the
    /// mode the screen has now; all of them when the native mode is
    /// unknown or no mode fits under it.
    pub modes: Vec<Mode>,
    /// The screen this one shows a copy of (its name), or empty.
    pub mirror: String,
    /// Variable refresh: 0 off, 1 on, 2 only for a full-screen window.
    pub vrr: u8,
    /// The screen takes a variable refresh rate at all.
    pub vrr_capable: bool,
    /// The main screen: workspace 1 opens there (ADR 0254).
    pub main: bool,
    /// Turned off in the panel (not by the lid): off while another screen
    /// is on.
    pub turned_off: bool,
    /// Has the keyboard's focus now.
    pub focused: bool,
    /// The screen's diagonal in inches, to a tenth (ADR 0321); `None`
    /// when its EDID gives no size that fits its pixels.
    pub inches: Option<f64>,
    /// Its pixels per inch, whole, from its native mode and that size.
    pub ppi: Option<u32>,
}

/// A screen's diagonal and pixel density (ADR 0321), from its native
/// pixels `px` and its size `mm`, or `None` when the size cannot be the
/// screen's: under 2 inches or over 400 diagonally (a projector, a
/// placeholder), or a shape more than 10 % off its pixels' in either
/// orientation (a size that is an aspect ratio, or a wrong timing). The
/// pixels are taken as square, as every desktop screen's are.
pub fn facts(px: (u32, u32), mm: (u32, u32)) -> Option<(f64, u32)> {
    let (pw, ph) = (f64::from(px.0), f64::from(px.1));
    let (mw, mh) = (f64::from(mm.0), f64::from(mm.1));
    if pw <= 0.0 || ph <= 0.0 || mw <= 0.0 || mh <= 0.0 {
        return None;
    }
    let inches = mw.hypot(mh) / 25.4;
    if !(2.0..=400.0).contains(&inches) {
        return None;
    }
    let shape = |a: f64, b: f64| (a / b) / (pw / ph);
    let off = |r: f64| (r - 1.0).abs() <= 0.10;
    if !off(shape(mw, mh)) && !off(shape(mh, mw)) {
        return None;
    }
    let ppi = pw.hypot(ph) / inches;
    // Whole tenths and whole dots; both far inside u32 and finite here.
    #[allow(
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss,
        reason = "a positive ppi under 100000, rounded"
    )]
    let ppi = ppi.round() as u32;
    Some(((inches * 10.0).round() / 10.0, ppi))
}

/// A mode as hyprctl writes it: `2560x1440@143.97Hz`.
pub fn parse_mode(s: &str) -> Option<(u32, u32, f64)> {
    let (size, hz) = s.split_once('@')?;
    let (w, h) = size.split_once('x')?;
    let hz = hz.trim_end_matches("Hz").parse::<f64>().ok()?;
    Some((w.parse().ok()?, h.parse().ok()?, hz))
}

/// The steps past 3 the panel offers by hand (ADR 0337): 2.75, 3.25, 3.5,
/// 3.75 and 4. Detection never picks them ([`STEPS`] stays its list).
const HAND_STEPS: [u32; 5] = [330, 390, 420, 450, 480];

/// The fewest logical pixels a screen's short side keeps (ADR 0337): a
/// 4K screen goes to 4, a 1080p one to 2.
const MIN_LOGICAL: u64 = 540;

/// The scales a mode can take: every Hyprland step up to 4 that keeps it
/// whole pixels, and never one that leaves its short side under
/// [`MIN_LOGICAL`] logical pixels.
pub fn scales_for(w: u32, h: u32) -> Vec<u32> {
    STEPS
        .iter()
        .chain(HAND_STEPS.iter())
        .copied()
        .filter(|&s| valid((w, h), s) && u64::from(w.min(h)) * 120 / u64::from(s) >= MIN_LOGICAL)
        .chain(std::iter::once(120))
        .collect::<std::collections::BTreeSet<_>>()
        .into_iter()
        .collect()
}

/// Each connected connector's native mode, from what sysfs shows
/// ([`crate::machine::screens`]: `class/drm/cardN-<connector>/modes`). The kernel sorts a connector's
/// modes with the preferred one first (`drm_mode_sort`): the panel's
/// native timing on a real screen, the host window's size on a virtual
/// GPU (vmwgfx, `virtio_gpu`), which also advertises standard modes far
/// above it. A connector with no preferred mode lists its largest first,
/// which caps nothing: the old behaviour.
pub fn native_modes(known: &[crate::machine::Screen]) -> Vec<(String, (u32, u32))> {
    known.iter().map(|s| (s.output.clone(), s.px)).collect()
}

/// Whether a mode fits under the native one: neither side larger. Both
/// are as the connector reports them, before any rotation.
pub fn fits(w: u32, h: u32, native: (u32, u32)) -> bool {
    w <= native.0 && h <= native.1
}

/// A screen's modes for the panel: one per size and rate, capped at its
/// native mode `nat` (ADR 0238) except the mode it has now, largest
/// first; the mode now alone when hyprctl lists none.
fn modes_of(m: &HyprMonitor, nat: Option<(u32, u32)>) -> Vec<Mode> {
    let mut modes: Vec<Mode> = Vec::new();
    for (w, h, hz) in m.available_modes.iter().filter_map(|s| parse_mode(s)) {
        let hz = (hz * 100.0).round() / 100.0;
        if modes
            .iter()
            .any(|x| x.width == w && x.height == h && (x.refresh - hz).abs() < 0.01)
        {
            continue;
        }
        modes.push(Mode {
            width: w,
            height: h,
            refresh: hz,
            scales: scales_for(w, h),
        });
    }
    if let Some(n) = nat {
        // The mode the screen has now stays listed even above the
        // native one (a rule chosen before), so the panel shows it.
        let now = |x: &Mode| {
            x.width == m.width
                && x.height == m.height
                && (x.refresh - (m.refresh_rate * 100.0).round() / 100.0).abs() < 0.01
        };
        let capped: Vec<Mode> = modes
            .iter()
            .filter(|x| fits(x.width, x.height, n) || now(x))
            .cloned()
            .collect();
        if capped.iter().any(|x| fits(x.width, x.height, n)) {
            modes = capped;
        }
    }
    if modes.is_empty() {
        modes.push(Mode {
            width: m.width,
            height: m.height,
            refresh: (m.refresh_rate * 100.0).round() / 100.0,
            scales: scales_for(m.width, m.height),
        });
    }
    modes.sort_by(|a, b| {
        (u64::from(b.width) * u64::from(b.height))
            .cmp(&(u64::from(a.width) * u64::from(a.height)))
            .then(b.refresh.total_cmp(&a.refresh))
    });
    modes
}

/// The panel's view of hyprctl's screens: the modes deduplicated (one per
/// size and rate), capped at each screen's native mode (ADR 0238, see
/// [`native_modes`], read from `sys`, where each screen's EDID size is
/// read too), largest first, each with its
/// scales.
pub fn screens(monitors: &[HyprMonitor], sys: &Path) -> Vec<Screen> {
    let known = crate::machine::screens(sys);
    let native = native_modes(&known);
    monitors
        .iter()
        .map(|m| {
            let nat = native
                .iter()
                .find(|(o, _)| *o == m.name)
                .map(|(_, px)| *px)
                .filter(|&(w, h)| w > 0 && h > 0);
            let modes = modes_of(m, nat);
            // A screen that is off has no mode now (hyprctl gives 0x0):
            // the panel offers it back at its largest.
            let (width, height, refresh) = match modes.first() {
                Some(f) if m.disabled && (m.width == 0 || m.height == 0) => {
                    (f.width, f.height, f.refresh)
                }
                _ => (m.width, m.height, (m.refresh_rate * 100.0).round() / 100.0),
            };
            let scale = match step_of(m.scale) {
                0 => 120,
                s => s,
            };
            // ADR 0321: the size from the connector's EDID, the pixels its
            // native mode's (the screen's own), else the mode it has now.
            let size = known
                .iter()
                .find(|s| s.output == m.name)
                .and_then(|s| s.size)
                .and_then(|mm| facts(nat.unwrap_or((m.width, m.height)), mm));
            let title = format!("{} {}", m.make.trim(), m.model.trim())
                .trim()
                .to_string();
            Screen {
                name: m.name.clone(),
                title: if title.is_empty() {
                    m.name.clone()
                } else {
                    title
                },
                width,
                height,
                refresh,
                scale,
                x: m.x,
                y: m.y,
                internal: crate::machine::is_internal(&m.name),
                disabled: m.disabled,
                transform: m.transform,
                native: nat.map(|(w, h)| [w, h]),
                modes,
                mirror: monitors
                    .iter()
                    .find(|o| o.name != m.name && o.id.to_string() == m.mirror_of)
                    .map(|o| o.name.clone())
                    .unwrap_or_default(),
                vrr: u8::from(m.vrr),
                vrr_capable: m.hardware_details.vrr_capable,
                main: false,
                turned_off: false,
                focused: m.focused,
                inches: size.map(|f| f.0),
                ppi: size.map(|f| f.1),
            }
        })
        .collect()
}

/// What the panel's own block of monitors.lua says beyond each screen's
/// rule: the screens turned off, the main screen, and each screen's
/// variable refresh as it was chosen (hyprctl tells only whether it is on
/// right now, not "only for full screen").
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Block {
    pub off: Vec<String>,
    pub main: Option<String>,
    pub vrr: Vec<(String, u8)>,
}

/// The lines between [`BEGIN`] and [`END`], or none.
fn block_lines(file: &str) -> Vec<&str> {
    let mut inside = false;
    let mut out = Vec::new();
    for l in file.lines() {
        let t = l.trim();
        if t == BEGIN {
            inside = true;
        } else if t == END {
            inside = false;
        } else if inside {
            out.push(t);
        }
    }
    out
}

/// The text inside `key = "…"` in a line, when it is there.
fn quoted<'a>(line: &'a str, key: &str) -> Option<&'a str> {
    let at = line.find(&format!("{key} = \""))? + key.len() + 4;
    let rest = &line[at..];
    Some(&rest[..rest.find('"')?])
}

/// The panel's block read back (see [`Block`]).
pub fn read_block(file: &str) -> Block {
    let mut b = Block::default();
    for l in block_lines(file) {
        if let Some(rest) = l.strip_prefix("simurvan.monitors.off[\"") {
            if let Some((name, tail)) = rest.split_once("\"]")
                && tail.trim() == "= true"
                && safe_output(name)
            {
                b.off.push(name.to_string());
            }
        } else if l.starts_with("hl.workspace_rule(") && quoted(l, "workspace") == Some("1") {
            b.main = quoted(l, "monitor")
                .filter(|m| safe_output(m))
                .map(str::to_string);
        } else if l.starts_with("hl.monitor(")
            && let (Some(o), Some(at)) = (quoted(l, "output"), l.find("vrr = "))
            && let Some(v) = l[at + 6..].chars().next().and_then(|c| c.to_digit(10))
            && v <= 2
        {
            b.vrr.push((o.to_string(), u8::try_from(v).unwrap_or(0)));
        }
    }
    b
}

/// The screens with what the panel's block adds: which is the main
/// screen (the block's, else the one showing workspace 1, else the one at
/// the top left of the layout), which the person turned off, and the
/// variable refresh each was given.
pub fn screens_with(monitors: &[HyprMonitor], sys: &Path, file: &str) -> Vec<Screen> {
    let mut all = screens(monitors, sys);
    let b = read_block(file);
    for s in &mut all {
        s.turned_off = s.disabled && b.off.contains(&s.name);
        if let Some((_, v)) = b.vrr.iter().find(|(o, _)| *o == s.name) {
            // Chosen "only for full screen" reads as off from hyprctl
            // whenever no window is full screen: the block knows.
            if s.vrr_capable && *v == 2 {
                s.vrr = 2;
            }
        }
    }
    let on = |s: &Screen| !s.disabled && s.mirror.is_empty();
    let main = b
        .main
        .as_deref()
        .filter(|m| all.iter().any(|s| s.name == *m && on(s)))
        .map(str::to_string)
        .or_else(|| {
            monitors
                .iter()
                .find(|m| m.active_workspace.id == 1 && !m.disabled)
                .map(|m| m.name.clone())
                .filter(|n| all.iter().any(|s| s.name == *n && on(s)))
        })
        .or_else(|| {
            all.iter()
                .filter(|s| on(s))
                .min_by_key(|s| (s.x, s.y))
                .map(|s| s.name.clone())
        });
    for s in &mut all {
        s.main = main.as_deref() == Some(s.name.as_str());
    }
    all
}

/// A refresh rate as a rule writes it: `60`, `143.97`.
fn hz(r: f64) -> String {
    let mut s = format!("{r:.3}");
    while s.ends_with('0') {
        s.pop();
    }
    if s.ends_with('.') {
        s.pop();
    }
    s
}

/// The rule for one screen, one line of Lua, as `hyprctl eval` and the
/// user's monitors.lua both read it. Names are checked by the caller.
pub fn rule(output: &str, w: u32, h: u32, refresh: f64, step: u32, x: i32, y: i32) -> String {
    let mut mode = format!("{w}x{h}");
    if refresh > 0.0 {
        let _ = write!(mode, "@{}", hz(refresh));
    }
    format!(
        "hl.monitor({{ output = \"{output}\", mode = \"{mode}\", position = \"{x}x{y}\", scale = {} }})",
        show(step)
    )
}

/// A rule turned as `transform` says (ADR 0203). Normal adds nothing, as
/// `machine::eval_rule` does; any other keeps the turn, which a rule
/// without it would undo.
pub fn turned(rule: &str, transform: u8) -> String {
    if transform == 0 {
        return rule.to_string();
    }
    match rule.strip_suffix(" })") {
        Some(head) => format!("{head}, transform = {transform} }})"),
        None => rule.to_string(),
    }
}

/// A connector name we put in a Lua string: letters, digits, `-` and `_`.
pub fn safe_output(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 64
        && s.chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
}

/// The user's monitors.lua with the panel's rule for `output` in its block:
/// the line for that screen replaced or added, every other line of the
/// file as it was. A file with no block gets one at its end.
pub fn merge(file: &str, output: &str, line: &str) -> String {
    merge_keyed(file, &rule_key(output), Some(line))
}

/// The user's monitors.lua with the block's line holding `needle`
/// replaced by `line` (added when there was none), or taken out when
/// `line` is `None`; every other line as it was. A file with no block
/// gets one at its end, and only for a line to add.
pub fn merge_keyed(file: &str, needle: &str, line: Option<&str>) -> String {
    let lines: Vec<&str> = file.lines().collect();
    let begin = lines.iter().position(|l| l.trim() == BEGIN);
    let end = begin.and_then(|b| {
        lines[b..]
            .iter()
            .position(|l| l.trim() == END)
            .map(|e| b + e)
    });
    let mut out = String::new();
    if let (Some(b), Some(e)) = (begin, end) {
        for l in &lines[..=b] {
            out.push_str(l);
            out.push('\n');
        }
        for l in &lines[b + 1..e] {
            if !l.contains(needle) {
                out.push_str(l);
                out.push('\n');
            }
        }
        if let Some(line) = line {
            out.push_str(line);
            out.push('\n');
        }
        for l in &lines[e..] {
            out.push_str(l);
            out.push('\n');
        }
    } else if let Some(line) = line {
        out.push_str(file);
        if !file.is_empty() && !file.ends_with('\n') {
            out.push('\n');
        }
        if !file.trim().is_empty() {
            out.push('\n');
        }
        let _ = writeln!(out, "{BEGIN}\n{line}\n{END}");
    } else {
        out.push_str(file);
    }
    out
}

/// A change being tried, written down so `keep` and `revert` (another
/// process, maybe much later) know what to keep or to put back.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Trial {
    pub id: String,
    /// The one screen a trial written before ADR 0254 changed; its
    /// `after` is that screen's line.
    #[serde(default)]
    pub output: String,
    /// The rules that put it back, applied in order.
    #[serde(deserialize_with = "one_or_many")]
    pub before: Vec<String>,
    /// The rules tried, applied in order.
    #[serde(deserialize_with = "one_or_many")]
    pub after: Vec<String>,
    /// The panel block's lines a keep writes, by key; `None` takes the
    /// line out.
    #[serde(default)]
    pub block: Vec<(String, Option<String>)>,
    /// Unix seconds after which the change is put back.
    pub until: u64,
}

/// A rule list, or one rule as a trial written before ADR 0254 has it.
fn one_or_many<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Vec<String>, D::Error> {
    #[derive(Deserialize)]
    #[serde(untagged)]
    enum Either {
        One(String),
        Many(Vec<String>),
    }
    Ok(match Either::deserialize(d)? {
        Either::One(s) => vec![s],
        Either::Many(v) => v,
    })
}

/// A scale as 1/120 steps; anything outside Hyprland's 0.25..10 is 0, a
/// step no mode lists, so it is refused.
pub fn step_of(scale: f64) -> u32 {
    if !(0.25..=10.0).contains(&scale) {
        return 0;
    }
    #[allow(
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss,
        reason = "checked to be between 0.25 and 10 above"
    )]
    let step = (scale * 120.0).round() as u32;
    step
}

fn now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

fn unsafe_state(path: &Path) -> io::Error {
    io::Error::new(
        io::ErrorKind::PermissionDenied,
        format!("unsafe monitor trial path: {}", path.display()),
    )
}

fn runtime_dir_at(xdg: Option<&Path>, temp: &Path, uid: u32) -> io::Result<PathBuf> {
    let base = xdg.unwrap_or(temp);
    if !base.is_absolute() || base.components().any(|c| c == Component::ParentDir) {
        return Err(unsafe_state(base));
    }
    let base: PathBuf = base.components().collect();
    // Check from the root down so other users cannot swap a checked
    // component between validation and use. A trusted sticky directory
    // (such as /tmp) protects its trusted owners' entries from replacement.
    let ancestors: Vec<_> = base.ancestors().collect();
    for path in ancestors.into_iter().rev() {
        let m = std::fs::symlink_metadata(path)?;
        if !m.is_dir()
            || (m.uid() != 0 && m.uid() != uid)
            || (m.mode() & 0o022 != 0 && m.mode() & 0o1000 == 0)
            || (xdg.is_some() && path == base && (m.uid() != uid || m.mode() & 0o777 != 0o700))
        {
            return Err(unsafe_state(path));
        }
    }

    let dir = base.join(if xdg.is_some() {
        "simurvan".to_string()
    } else {
        format!("simurvan-monitor-{uid}")
    });
    match std::fs::DirBuilder::new().mode(0o700).create(&dir) {
        Ok(()) => {}
        Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
        Err(e) => return Err(e),
    }
    let m = std::fs::symlink_metadata(&dir)?;
    // An existing session folder may be readable, but its XDG parent is
    // already private. The fallback has no such parent.
    let forbidden = if xdg.is_some() { 0o022 } else { 0o077 };
    if !m.is_dir() || m.uid() != uid || m.mode() & forbidden != 0 {
        return Err(unsafe_state(&dir));
    }
    Ok(dir)
}

fn check_state_file(path: &Path, uid: u32) -> io::Result<()> {
    match std::fs::symlink_metadata(path) {
        Ok(m) if m.is_file() && m.uid() == uid && m.mode() & 0o022 == 0 && m.nlink() == 1 => Ok(()),
        Ok(_) => Err(unsafe_state(path)),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e),
    }
}

fn user_file() -> Option<PathBuf> {
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config")))?;
    Some(base.join("simurvan").join("monitors.lua"))
}

fn write_atomic(path: &Path, text: &str) -> io::Result<()> {
    write_atomic_with_mode(path, text, 0o666)
}

fn write_atomic_with_mode(path: &Path, text: &str, mode: u32) -> io::Result<()> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = path.with_extension("tmp");
    std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(mode)
        .open(&tmp)?
        .write_all(text.as_bytes())?;
    std::fs::rename(&tmp, path)
}

fn hyprctl(args: &[&str]) -> Result<String, ExitCode> {
    use simurvan_system::Exec as _;
    match simurvan_system::Bounded(HYPRCTL_LIMIT).output("hyprctl", args) {
        Ok(o) => Ok(o),
        Err(e @ simurvan_system::Error::Spawn { .. }) => {
            eprintln!("error: hyprctl: {e}");
            Err(ExitCode::from(EXIT_IO))
        }
        Err(e) => {
            eprintln!("error: hyprctl {}: {e}", args.first().unwrap_or(&""));
            Err(ExitCode::from(EXIT_FAILED))
        }
    }
}

fn monitors() -> Result<Vec<HyprMonitor>, ExitCode> {
    let out = hyprctl(&["-j", "monitors", "all"])?;
    serde_json::from_str(&out).map_err(|e| {
        eprintln!("error: hyprctl monitors: {e}");
        ExitCode::from(EXIT_FAILED)
    })
}

fn eval(rule: &str) -> Result<(), ExitCode> {
    let o = hyprctl(&["eval", rule])?;
    if o.trim() == "ok" {
        Ok(())
    } else {
        eprintln!("error: hyprctl eval: {}", o.trim());
        Err(ExitCode::from(EXIT_FAILED))
    }
}

/// `simurvan monitors list`: the screens as JSON, for the panel.
pub fn list() -> ExitCode {
    let m = match monitors() {
        Ok(m) => m,
        Err(c) => return c,
    };
    let file = user_file()
        .and_then(|p| std::fs::read_to_string(p).ok())
        .unwrap_or_default();
    match serde_json::to_string(&screens_with(&m, Path::new("/sys"), &file)) {
        Ok(j) => crate::emit(&(j + "\n")).err().unwrap_or(ExitCode::SUCCESS),
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_FAILED)
        }
    }
}

/// What a `try` asks for, checked against what the screen offers.
pub fn check_choice(s: &Screen, w: u32, h: u32, refresh: f64, step: u32) -> Result<(), String> {
    let mode = s
        .modes
        .iter()
        .find(|m| m.width == w && m.height == h && (m.refresh - refresh).abs() < 0.01)
        .ok_or_else(|| format!("{}: has no mode {w}x{h}@{}", s.name, hz(refresh)))?;
    if !mode.scales.contains(&step) {
        return Err(format!(
            "{}: scale {} does not fit {w}x{h} (whole pixels)",
            s.name,
            show(step)
        ));
    }
    Ok(())
}

/// One screen as a layout try asks for it (`--layout`, ADR 0254). A
/// screen left out stays as it is.
#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Choice {
    pub output: String,
    /// WIDTHxHEIGHT@HZ, one the screen lists.
    pub mode: String,
    pub scale: f64,
    #[serde(default)]
    pub transform: u8,
    #[serde(default)]
    pub x: i32,
    #[serde(default)]
    pub y: i32,
    #[serde(default = "on")]
    pub enabled: bool,
    /// The screen to show a copy of, or empty.
    #[serde(default)]
    pub mirror: String,
    /// 0 off, 1 on, 2 only for a full-screen window; the screen's own
    /// when left out.
    #[serde(default)]
    pub vrr: Option<u8>,
}

fn on() -> bool {
    true
}

/// Every screen's choice at once, and the main screen.
#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Layout {
    pub screens: Vec<Choice>,
    #[serde(default)]
    pub main: Option<String>,
}

/// A screen as it will be.
#[derive(Debug, Clone, PartialEq)]
struct Want {
    name: String,
    enabled: bool,
    mirror: String,
    w: u32,
    h: u32,
    refresh: f64,
    step: u32,
    transform: u8,
    x: i32,
    y: i32,
    vrr: Option<u8>,
}

impl Want {
    fn now(s: &Screen) -> Self {
        Self {
            name: s.name.clone(),
            enabled: !s.disabled,
            mirror: s.mirror.clone(),
            w: s.width,
            h: s.height,
            refresh: s.refresh,
            step: s.scale,
            transform: s.transform,
            x: s.x,
            y: s.y,
            vrr: s.vrr_capable.then_some(s.vrr),
        }
    }

    /// On, with a picture of its own (not a copy).
    fn shows(&self) -> bool {
        self.enabled && self.mirror.is_empty()
    }

    /// Its place and size in the layout, in logical pixels, turned:
    /// left, top, right, bottom.
    fn rect(&self) -> [i64; 4] {
        let step = u64::from(self.step.max(1));
        let side = |px: u32| i64::try_from((u64::from(px) * 120 + step / 2) / step).unwrap_or(0);
        let (w, h) = if self.transform % 2 == 1 {
            (side(self.h), side(self.w))
        } else {
            (side(self.w), side(self.h))
        };
        let (x, y) = (i64::from(self.x), i64::from(self.y));
        [x, y, x + w, y + h]
    }

    /// The rule that shows it, kept in the panel's block even while it is
    /// turned off, so it comes back as it was chosen.
    fn on_rule(&self) -> String {
        let mut r = turned(
            &rule(
                &self.name,
                self.w,
                self.h,
                self.refresh,
                self.step,
                self.x,
                self.y,
            ),
            self.transform,
        );
        if !self.mirror.is_empty() {
            r = with_field(&r, &format!("mirror = \"{}\"", self.mirror));
        }
        if let Some(v) = self.vrr {
            r = with_field(&r, &format!("vrr = {v}"));
        }
        r
    }

    /// The rule applied now.
    fn live_rule(&self) -> String {
        if self.enabled {
            self.on_rule()
        } else {
            off_rule(&self.name)
        }
    }
}

/// A screen turned off, as `hyprctl eval` takes it (the lid's own rule,
/// ADR 0160).
pub fn off_rule(output: &str) -> String {
    format!("hl.monitor({{ output = \"{output}\", disabled = true }})")
}

/// The line that marks a screen turned off in the panel's block: the
/// desktop's `hypr/lid.lua` turns it off only while another screen is on.
pub fn off_mark(output: &str) -> String {
    format!("simurvan.monitors.off[\"{output}\"] = true")
}

/// Workspace 1 opens on the main screen.
pub fn main_rule(output: &str) -> String {
    format!("hl.workspace_rule({{ workspace = \"1\", monitor = \"{output}\", default = true }})")
}

/// Workspace 1 moved there now; a session without it changes nothing.
pub fn main_move(output: &str) -> String {
    format!(
        "pcall(function() hl.dispatch(hl.dsp.workspace.move({{ workspace = \"1\", monitor = \"{output}\" }})) end)"
    )
}

/// The block's key for a screen's rule, its off mark and the main screen.
fn rule_key(output: &str) -> String {
    format!("output = \"{output}\"")
}
fn off_key(output: &str) -> String {
    format!("simurvan.monitors.off[\"{output}\"]")
}
const MAIN_KEY: &str = "hl.workspace_rule({ workspace = \"1\"";

/// One more field in a one-line rule, before its closing ` })`.
fn with_field(rule: &str, field: &str) -> String {
    match rule.strip_suffix(" })") {
        Some(head) => format!("{head}, {field} }})"),
        None => rule.to_string(),
    }
}

/// The rules in the order they are safe to apply: screens with a picture
/// of their own first, then copies, then the ones turned off, so the
/// desktop never has no screen even between two lines.
fn ordered(ws: &[&Want]) -> Vec<String> {
    let mut v: Vec<&&Want> = ws.iter().collect();
    v.sort_by_key(|w| u8::from(!w.shows()) + u8::from(!w.enabled));
    v.iter().map(|w| w.live_rule()).collect()
}

/// Two spans overlap by more than a point.
fn spans(a0: i64, a1: i64, b0: i64, b1: i64) -> bool {
    a0.max(b0) < a1.min(b1)
}

/// What a layout try does: the rules now, the rules that put it back, and
/// the block's lines a keep writes (`None` takes a line out).
#[derive(Debug, Default, PartialEq)]
pub struct Plan {
    pub before: Vec<String>,
    pub after: Vec<String>,
    pub block: Vec<(String, Option<String>)>,
}

/// One choice checked against its screen's own list.
fn want_of(s: &Screen, c: &Choice) -> Result<Want, String> {
    if c.transform > 7 {
        return Err("transform is 0 to 7".into());
    }
    let (w, h, refresh) =
        parse_mode(&c.mode).ok_or_else(|| format!("not a mode (WIDTHxHEIGHT@HZ): {}", c.mode))?;
    let step = step_of(c.scale);
    check_choice(s, w, h, refresh, step)?;
    if !c.mirror.is_empty() && !safe_output(&c.mirror) {
        return Err(format!("not a screen name: {}", c.mirror));
    }
    if let Some(v) = c.vrr {
        if v > 2 {
            return Err("vrr is 0, 1 or 2".into());
        }
        if v > 0 && !s.vrr_capable {
            return Err(format!("{}: takes no variable refresh rate", s.name));
        }
    }
    Ok(Want {
        name: s.name.clone(),
        enabled: c.enabled,
        mirror: c.mirror.clone(),
        w,
        h,
        refresh,
        step,
        transform: c.transform,
        x: c.x,
        y: c.y,
        vrr: s.vrr_capable.then(|| c.vrr.unwrap_or(s.vrr)),
    })
}

/// The pictures of a layout: none overlapping, each touching another
/// along an edge.
fn check_places(want: &[Want]) -> Result<(), String> {
    let shown: Vec<&Want> = want.iter().filter(|w| w.shows()).collect();
    for (i, a) in shown.iter().enumerate() {
        let ra = a.rect();
        for b in &shown[i + 1..] {
            let rb = b.rect();
            if spans(ra[0], ra[2], rb[0], rb[2]) && spans(ra[1], ra[3], rb[1], rb[3]) {
                return Err(format!("{} and {} overlap", a.name, b.name));
            }
        }
    }
    let touch = |a: &Want, b: &Want| {
        let (ra, rb) = (a.rect(), b.rect());
        ((ra[2] == rb[0] || rb[2] == ra[0]) && spans(ra[1], ra[3], rb[1], rb[3]))
            || ((ra[3] == rb[1] || rb[3] == ra[1]) && spans(ra[0], ra[2], rb[0], rb[2]))
    };
    let mut reached = vec![false; shown.len()];
    let mut stack = vec![0];
    reached[0] = true;
    while let Some(i) = stack.pop() {
        for j in 0..shown.len() {
            if !reached[j] && touch(shown[i], shown[j]) {
                reached[j] = true;
                stack.push(j);
            }
        }
    }
    if let Some(j) = reached.iter().position(|r| !r) {
        return Err(format!("{} touches no other screen", shown[j].name));
    }
    Ok(())
}

/// A layout checked against the screens and turned into a [`Plan`]:
/// every choice from that screen's own list; at least one screen keeps a
/// picture of its own (never all off, never only copies); a copy only of
/// a screen that shows its own; no two pictures overlapping and every
/// picture touching another along an edge, so the pointer reaches them
/// all; variable refresh only where the screen takes it.
pub fn plan_layout(all: &[Screen], layout: &Layout) -> Result<Plan, String> {
    let mut want: Vec<Want> = all.iter().map(Want::now).collect();
    let mut touched = vec![false; all.len()];
    for c in &layout.screens {
        if !safe_output(&c.output) {
            return Err(format!("not a screen name: {}", c.output));
        }
        let i = all
            .iter()
            .position(|s| s.name == c.output)
            .ok_or_else(|| format!("no screen {}", c.output))?;
        if touched[i] {
            return Err(format!("{}: given twice", c.output));
        }
        touched[i] = true;
        want[i] = want_of(&all[i], c)?;
    }
    if !want.iter().any(Want::shows) {
        return Err("at least one screen stays on".into());
    }
    for w in want.iter().filter(|w| w.enabled && !w.mirror.is_empty()) {
        if w.mirror == w.name {
            return Err(format!("{}: cannot copy itself", w.name));
        }
        match want.iter().find(|o| o.name == w.mirror) {
            Some(o) if o.shows() => {}
            Some(_) => {
                return Err(format!(
                    "{}: {} has no picture of its own to copy",
                    w.name, w.mirror
                ));
            }
            None => return Err(format!("no screen {}", w.mirror)),
        }
    }
    let main_now = all.iter().find(|s| s.main).map(|s| s.name.clone());
    if let Some(m) = &layout.main {
        if !want.iter().any(|w| w.name == *m && w.shows()) {
            return Err(format!(
                "{m}: the main screen has to be on, with its own picture"
            ));
        }
    } else if let Some(m) = &main_now
        && !want.iter().any(|w| w.name == *m && w.shows())
    {
        return Err(format!("{m} is the main screen: choose another first"));
    }
    check_places(&want)?;

    let mut plan = Plan::default();
    let before: Vec<Want> = all
        .iter()
        .zip(&touched)
        .filter(|(_, t)| **t)
        .map(|(s, _)| Want::now(s))
        .collect();
    let after: Vec<&Want> = want
        .iter()
        .zip(&touched)
        .filter(|(_, t)| **t)
        .map(|(w, _)| w)
        .collect();
    plan.before = ordered(&before.iter().collect::<Vec<_>>());
    plan.after = ordered(&after);
    for w in &after {
        plan.block.push((rule_key(&w.name), Some(w.on_rule())));
        plan.block
            .push((off_key(&w.name), (!w.enabled).then(|| off_mark(&w.name))));
    }
    if let Some(m) = &layout.main {
        if main_now.as_deref() != Some(m.as_str()) {
            plan.after.push(main_move(m));
            if let Some(n) = &main_now {
                plan.before.push(main_move(n));
            }
        }
        plan.block.push((MAIN_KEY.to_string(), Some(main_rule(m))));
    }
    if plan.after.is_empty() {
        return Err("nothing to change".into());
    }
    Ok(plan)
}

/// `simurvan monitors try --layout JSON`: the whole layout tried at once,
/// put back by itself unless kept (ADR 0254).
pub fn try_layout(json: &str, seconds: u64) -> ExitCode {
    let layout: Layout = match serde_json::from_str(json) {
        Ok(l) => l,
        Err(e) => {
            eprintln!("error: not a layout: {e}");
            return ExitCode::from(EXIT_USAGE);
        }
    };
    let found = match monitors() {
        Ok(found) => found,
        Err(code) => return code,
    };
    let file = user_file()
        .and_then(|p| std::fs::read_to_string(p).ok())
        .unwrap_or_default();
    let all = screens_with(&found, Path::new("/sys"), &file);
    match plan_layout(&all, &layout) {
        Ok(plan) => with_trial_lock(|path| start_trial(path, plan, seconds)),
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_USAGE)
        }
    }
}

/// Write the trial down, start its revert in its own session, then apply
/// it: no change is ever made that nothing puts back.
fn start_trial(path: &Path, plan: Plan, seconds: u64) -> ExitCode {
    // A trial already running is put back first: one at a time.
    let _ = put_back_at(path, None, eval);
    let t = Trial {
        id: format!("{}-{}", std::process::id(), now()),
        output: String::new(),
        before: plan.before,
        after: plan.after,
        block: plan.block,
        until: now() + seconds,
    };
    let text = match serde_json::to_string(&t) {
        Ok(j) => j,
        Err(e) => {
            eprintln!("error: {e}");
            return ExitCode::from(EXIT_FAILED);
        }
    };
    if let Err(e) = write_atomic_with_mode(path, &text, 0o600) {
        eprintln!("error: {}: {e}", path.display());
        return ExitCode::from(EXIT_IO);
    }
    // The revert runs on its own, in its own session: the shell closing,
    // or crashing, does not stop it.
    let me = std::env::current_exe().unwrap_or_else(|_| PathBuf::from("simurvan"));
    let spawned = std::process::Command::new("setsid")
        .arg("-f")
        .arg(&me)
        .args(["monitors", "revert", "--trial", &t.id, "--after"])
        .arg(seconds.to_string())
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status();
    if !matches!(spawned, Ok(s) if s.success()) {
        // No revert waiting means no trial: never leave a change that
        // nothing puts back.
        let _ = std::fs::remove_file(path);
        eprintln!("error: could not start the revert; nothing changed");
        return ExitCode::from(EXIT_FAILED);
    }
    if let Err(c) = eval(&t.after.join("\n")) {
        let _ = std::fs::remove_file(path);
        return c;
    }
    crate::emit(&format!("{}\n", t.id))
        .err()
        .unwrap_or(ExitCode::SUCCESS)
}

/// `simurvan monitors try OUTPUT --mode WxH@HZ --scale S [--transform T]`.
pub fn try_change(
    output: &str,
    mode: &str,
    scale: f64,
    transform: Option<u8>,
    seconds: u64,
) -> ExitCode {
    if transform.is_some_and(|t| t > 7) {
        eprintln!("error: transform is 0 to 7");
        return ExitCode::from(EXIT_USAGE);
    }
    if !safe_output(output) {
        eprintln!("error: not a screen name: {output}");
        return ExitCode::from(EXIT_USAGE);
    }
    let Some((width, height, refresh)) = parse_mode(mode).or_else(|| {
        // Without a rate: WxH.
        let (wd, ht) = mode.split_once('x')?;
        Some((wd.parse().ok()?, ht.parse().ok()?, 0.0))
    }) else {
        eprintln!("error: not a mode (WIDTHxHEIGHT@HZ): {mode}");
        return ExitCode::from(EXIT_USAGE);
    };
    let step = step_of(scale);
    let found = match monitors() {
        Ok(found) => found,
        Err(code) => return code,
    };
    let all = screens(&found, Path::new("/sys"));
    let Some(screen) = all.iter().find(|x| x.name == output) else {
        eprintln!("error: no screen {output}");
        return ExitCode::from(EXIT_USAGE);
    };
    let refresh = if refresh > 0.0 {
        refresh
    } else {
        screen.refresh
    };
    if let Err(e) = check_choice(screen, width, height, refresh, step) {
        eprintln!("error: {e}");
        return ExitCode::from(EXIT_USAGE);
    }
    let before = turned(
        &rule(
            &screen.name,
            screen.width,
            screen.height,
            screen.refresh,
            screen.scale,
            screen.x,
            screen.y,
        ),
        screen.transform,
    );
    let after = turned(
        &rule(
            &screen.name,
            width,
            height,
            refresh,
            step,
            screen.x,
            screen.y,
        ),
        transform.unwrap_or(screen.transform),
    );
    with_trial_lock(|path| {
        start_trial(
            path,
            Plan {
                before: vec![before],
                block: vec![(rule_key(&screen.name), Some(after.clone()))],
                after: vec![after],
            },
            seconds,
        )
    })
}

fn read_trial_at(path: &Path) -> Option<Trial> {
    let text = std::fs::read_to_string(path).ok()?;
    serde_json::from_str(&text).ok()
}

/// Hold the lock at `path` while `f` runs.
fn with_lock_at<T>(path: &Path, f: impl FnOnce() -> T) -> io::Result<T> {
    let file = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .mode(0o600)
        .open(path)
        .map_err(|e| io::Error::new(e.kind(), format!("{}: {e}", path.display())))?;
    file.lock()?;
    let out = f();
    drop(file);
    Ok(out)
}

fn with_trial_in<T>(dir: &Path, uid: u32, f: impl FnOnce(&Path) -> T) -> io::Result<T> {
    let lock = dir.join("monitor-trial.lock");
    check_state_file(&lock, uid)?;
    with_lock_at(&lock, || {
        let path = dir.join("monitor-trial.json");
        check_state_file(&path, uid)?;
        check_state_file(&path.with_extension("tmp"), uid)?;
        Ok(f(&path))
    })?
}

/// The lock every change to the trial holds (review on #396): starting
/// one, putting it back, keeping it and setting a layout run one at a
/// time, from the read of the record to its end. A revert whose timer
/// runs out while a keep holds the lock waits, then finds the trial kept
/// (no record) or, when the keep failed, still there, and puts it back.
/// A set waits for a revert under way, so an old put back can never land
/// after a new layout. The kernel lets the lock go when its holder ends,
/// however it ends.
fn with_trial_lock(f: impl FnOnce(&Path) -> ExitCode) -> ExitCode {
    let xdg = std::env::var_os("XDG_RUNTIME_DIR").filter(|s| !s.is_empty());
    let result = crate::effective_uid()
        .ok_or_else(|| io::Error::other("could not determine the effective user ID"))
        .and_then(|uid| {
            let dir = runtime_dir_at(xdg.as_deref().map(Path::new), &std::env::temp_dir(), uid)?;
            with_trial_in(&dir, uid, f)
        });
    match result {
        Ok(code) => code,
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_IO)
        }
    }
}

/// Put the trial written at `path` back with `apply`: only the one named,
/// when a name is given. A kept trial has no file and is never put back.
/// The record goes only once the screens are back: when Hyprland cannot
/// be asked now, the trial stays for the next revert or set. Called with
/// the trial lock held.
fn put_back_at(
    path: &Path,
    id: Option<&str>,
    apply: impl FnOnce(&str) -> Result<(), ExitCode>,
) -> Result<bool, ExitCode> {
    let Some(t) = read_trial_at(path) else {
        return Ok(false);
    };
    if id.is_some_and(|i| i != t.id) {
        return Ok(false);
    }
    apply(&t.before.join("\n"))?;
    let _ = std::fs::remove_file(path);
    Ok(true)
}

/// Keep the trial written at `path` with `save`; when it cannot be saved
/// the record stays, and the revert waiting for it still puts the screens
/// back. Called with the trial lock held.
fn keep_at(path: &Path, save: impl FnOnce(&Trial) -> Result<(), ExitCode>) -> Result<(), ExitCode> {
    let Some(t) = read_trial_at(path) else {
        eprintln!("error: no change is being tried");
        return Err(ExitCode::from(EXIT_USAGE));
    };
    save(&t)?;
    // Kept: the revert waiting for this trial finds no trial and does
    // nothing.
    let _ = std::fs::remove_file(path);
    Ok(())
}

/// `simurvan monitors revert [--trial ID] [--after SECONDS]`.
pub fn revert(id: Option<&str>, after: u64) -> ExitCode {
    if after > 0 {
        std::thread::sleep(std::time::Duration::from_secs(after));
    }
    with_trial_lock(|path| match put_back_at(path, id, eval) {
        Ok(_) => ExitCode::SUCCESS,
        Err(c) => c,
    })
}

/// The panel's block of the user's monitor file with `block` written in
/// (each key's line replaced, added, or taken out).
pub fn with_block(file: &str, block: &[(String, Option<String>)]) -> String {
    block.iter().fold(file.to_string(), |f, (key, line)| {
        merge_keyed(&f, key, line.as_deref())
    })
}

/// Write `block` into the user's monitor file.
fn save_block(block: &[(String, Option<String>)]) -> Result<(), ExitCode> {
    let Some(path) = user_file() else {
        eprintln!("error: no home directory");
        return Err(ExitCode::from(EXIT_IO));
    };
    let old = std::fs::read_to_string(&path).unwrap_or_default();
    write_atomic(&path, &with_block(&old, block)).map_err(|e| {
        eprintln!("error: {}: {e}", path.display());
        ExitCode::from(EXIT_IO)
    })
}

/// `simurvan monitors keep`: the tried change becomes the screen's rule.
pub fn keep() -> ExitCode {
    with_trial_lock(|path| match keep_at(path, save_trial) {
        Ok(()) => ExitCode::SUCCESS,
        Err(c) => c,
    })
}

/// Write a kept trial into the user's monitor file.
fn save_trial(t: &Trial) -> Result<(), ExitCode> {
    if !t.block.is_empty() {
        return save_block(&t.block);
    }
    // A trial written before ADR 0254: one screen, one line.
    let Some(path) = user_file() else {
        eprintln!("error: no home directory");
        return Err(ExitCode::from(EXIT_IO));
    };
    let old = std::fs::read_to_string(&path).unwrap_or_default();
    let new = match t.after.first() {
        Some(line) => merge(&old, &t.output, line),
        None => old,
    };
    write_atomic(&path, &new).map_err(|e| {
        eprintln!("error: {}: {e}", path.display());
        ExitCode::from(EXIT_IO)
    })
}

/// `simurvan monitors set --layout JSON` (ADR 0337): the whole layout set
/// at once and saved, with no trial and no revert. A trial still running
/// is put back first, so the layout is planned against the screens as
/// they are kept. The screens change first; when the file cannot be
/// written they are put back, so what shows is always what is saved.
pub fn set_layout(json: &str) -> ExitCode {
    let layout: Layout = match serde_json::from_str(json) {
        Ok(l) => l,
        Err(e) => {
            eprintln!("error: not a layout: {e}");
            return ExitCode::from(EXIT_USAGE);
        }
    };
    // Held from the put back to the save: a revert waits for it.
    with_trial_lock(|path| {
        if let Err(code) = put_back_at(path, None, eval) {
            eprintln!(
                "error: the screens of the running trial could not be put back; nothing changed"
            );
            return code;
        }
        let found = match monitors() {
            Ok(found) => found,
            Err(code) => return code,
        };
        let file = user_file()
            .and_then(|p| std::fs::read_to_string(p).ok())
            .unwrap_or_default();
        let all = screens_with(&found, Path::new("/sys"), &file);
        let plan = match plan_layout(&all, &layout) {
            Ok(plan) => plan,
            Err(e) => {
                eprintln!("error: {e}");
                return ExitCode::from(EXIT_USAGE);
            }
        };
        commit(&plan, eval, save_block)
    })
}

/// Set `plan` with `apply` and keep it with `save`; when it cannot be
/// kept, put the screens back with `apply`, so nothing shows that is not
/// saved.
fn commit(
    plan: &Plan,
    mut apply: impl FnMut(&str) -> Result<(), ExitCode>,
    save: impl FnOnce(&[(String, Option<String>)]) -> Result<(), ExitCode>,
) -> ExitCode {
    if let Err(c) = apply(&plan.after.join("\n")) {
        return c;
    }
    if let Err(c) = save(&plan.block) {
        if apply(&plan.before.join("\n")).is_err() {
            eprintln!("error: the screens could not be put back; they show what is not saved");
        }
        return c;
    }
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]
    use super::*;

    #[test]
    fn a_set_layout_is_kept_or_put_back() {
        let plan = Plan {
            before: vec!["old".into()],
            after: vec!["new".into()],
            block: vec![("k".into(), Some("new".into()))],
        };
        // Set and saved: the new rule shows, nothing put back.
        let mut seen = Vec::new();
        let code = commit(
            &plan,
            |r| {
                seen.push(r.to_string());
                Ok(())
            },
            |_| Ok(()),
        );
        assert_eq!(code, ExitCode::SUCCESS);
        assert_eq!(seen, vec!["new".to_string()]);
        // Not saved: the screens go back, and the error stands.
        let mut seen = Vec::new();
        let code = commit(
            &plan,
            |r| {
                seen.push(r.to_string());
                Ok(())
            },
            |_| Err(ExitCode::from(EXIT_IO)),
        );
        assert_eq!(code, ExitCode::from(EXIT_IO));
        assert_eq!(seen, vec!["new".to_string(), "old".to_string()]);
        // Not set: nothing saved.
        let mut saved = false;
        let code = commit(
            &plan,
            |_| Err(ExitCode::from(EXIT_FAILED)),
            |_| {
                saved = true;
                Ok(())
            },
        );
        assert_eq!(code, ExitCode::from(EXIT_FAILED));
        assert!(!saved);
    }

    #[test]
    fn a_block_writes_each_key() {
        let key = rule_key("DP-9");
        let line = format!("{key} 1920x1080");
        let f = with_block("", &[(key.clone(), Some(line.clone()))]);
        assert!(f.contains(&line), "{f}");
        let g = with_block(&f, &[(key, None)]);
        assert!(!g.contains(&line), "{g}");
    }

    fn mon(json: &str) -> Vec<HyprMonitor> {
        serde_json::from_str(json).expect("json")
    }

    /// A sysfs with no DRM connector: the native mode is unknown.
    fn nosys() -> PathBuf {
        PathBuf::from("/nonexistent/simurvan-test-sys")
    }

    /// A sysfs with one connected connector whose modes file is `modes`,
    /// preferred first, as the kernel writes it.
    fn sys_with(t: &Path, output: &str, modes: &str) -> PathBuf {
        let d = t.join(format!("class/drm/card0-{output}"));
        std::fs::create_dir_all(&d).unwrap();
        std::fs::write(d.join("status"), "connected\n").unwrap();
        std::fs::write(d.join("modes"), modes).unwrap();
        t.to_path_buf()
    }

    /// `VMware`'s virtual GPU in a 1920x1080 window: hyprctl lists the
    /// standard modes vmwgfx advertises up to 2560x1600 too.
    const VMWARE: &str = r#"[{"name":"Virtual-1","make":"VMware","model":"Virtual","width":2560,"height":1600,"refreshRate":60.0,"scale":1.0,"availableModes":["2560x1600@60.00Hz","2560x1440@60.00Hz","1920x1440@60.00Hz","1920x1200@60.00Hz","1920x1080@60.00Hz","1600x1200@60.00Hz","1280x800@60.00Hz","1024x768@60.00Hz"]}]"#;

    #[test]
    fn modes_above_the_native_one_are_not_offered() {
        // ADR 0238: the connector's preferred mode is 1920x1080; nothing
        // larger on either side is listed, except the mode it has now.
        let t = tempfile::tempdir().unwrap();
        let sys = sys_with(
            t.path(),
            "Virtual-1",
            "1920x1080\n2560x1600\n2560x1440\n1920x1440\n1920x1200\n1600x1200\n1280x800\n1024x768\n",
        );
        let s = screens(&mon(VMWARE), &sys);
        assert_eq!(s[0].native, Some([1920, 1080]));
        let m: Vec<_> = s[0].modes.iter().map(|m| (m.width, m.height)).collect();
        assert_eq!(
            m,
            vec![(2560, 1600), (1920, 1080), (1280, 800), (1024, 768)],
            "the current 2560x1600 stays, nothing else above 1920x1080"
        );
        // A screen at its native mode lists nothing above it.
        let at_native = VMWARE.replace(
            "\"width\":2560,\"height\":1600",
            "\"width\":1920,\"height\":1080",
        );
        let s = screens(&mon(&at_native), &sys);
        let m: Vec<_> = s[0].modes.iter().map(|m| (m.width, m.height)).collect();
        assert_eq!(m, vec![(1920, 1080), (1280, 800), (1024, 768)]);
        // try refuses what the list does not offer.
        assert!(check_choice(&s[0], 2560, 1440, 60.0, 120).is_err());
        assert!(check_choice(&s[0], 1920, 1080, 60.0, 120).is_ok());
    }

    #[test]
    fn every_screen_is_capped_at_its_own_native_mode() {
        // An external monitor beside the laptop: each by its connector.
        let t = tempfile::tempdir().unwrap();
        let sys = sys_with(t.path(), "eDP-1", "2880x1800\n1920x1200\n");
        sys_with(t.path(), "HDMI-A-1", "1920x1080\n3840x2160\n2560x1440\n");
        let json = r#"[
          {"name":"eDP-1","width":2880,"height":1800,"refreshRate":120.0,"scale":1.8,"availableModes":["2880x1800@120.00Hz","1920x1200@60.00Hz"]},
          {"name":"HDMI-A-1","width":1920,"height":1080,"refreshRate":60.0,"scale":1.0,"availableModes":["3840x2160@30.00Hz","2560x1440@60.00Hz","1920x1080@60.00Hz","1280x720@60.00Hz"]}
        ]"#;
        let s = screens(&mon(json), &sys);
        let m: Vec<_> = s[1].modes.iter().map(|m| (m.width, m.height)).collect();
        assert_eq!(m, vec![(1920, 1080), (1280, 720)]);
        assert_eq!(
            s[0].modes.len(),
            2,
            "the laptop's own modes are all native or below"
        );
    }

    #[test]
    fn an_unknown_native_mode_caps_nothing() {
        // No sysfs entry, or one whose first mode fits under no mode
        // hyprctl lists: every mode, as before ADR 0238.
        let s = screens(&mon(VMWARE), &nosys());
        assert_eq!(s[0].native, None);
        assert_eq!(s[0].modes.len(), 8);
        let t = tempfile::tempdir().unwrap();
        let sys = sys_with(t.path(), "Virtual-1", "800x600\n");
        let s = screens(&mon(VMWARE), &sys);
        assert_eq!(s[0].modes.len(), 8);
        // A connector not connected tells nothing either.
        let t = tempfile::tempdir().unwrap();
        let sys = sys_with(t.path(), "Virtual-1", "1920x1080\n");
        std::fs::write(
            t.path().join("class/drm/card0-Virtual-1/status"),
            "disconnected\n",
        )
        .unwrap();
        assert_eq!(screens(&mon(VMWARE), &sys)[0].modes.len(), 8);
    }

    const LAPTOP: &str = r#"[{"name":"eDP-1","make":"BOE","model":"0x0BCA","description":"BOE 0x0BCA","width":2880,"height":1800,"refreshRate":120.0,"x":0,"y":0,"scale":1.8,"availableModes":["2880x1800@120.00Hz","2880x1800@60.00Hz","1920x1200@60.00Hz","2880x1800@120.00Hz"]}]"#;

    #[test]
    fn modes_are_parsed_deduplicated_and_largest_first() {
        let s = screens(&mon(LAPTOP), &nosys());
        assert_eq!(s[0].title, "BOE 0x0BCA");
        assert_eq!(s[0].scale, 216);
        let m: Vec<_> = s[0].modes.iter().map(|m| (m.width, m.refresh)).collect();
        assert_eq!(m, vec![(2880, 120.0), (2880, 60.0), (1920, 60.0)]);
    }

    #[test]
    fn only_scales_that_keep_whole_pixels_are_offered() {
        // 1920x1080: 1.25 (1536x864) yes, 1.6 (1200x675) yes, 4/3 (1440x810) yes,
        // 1.75 no; 2 (960x540) is the most (ADR 0337), 2.4 (800x450) too far.
        let s = scales_for(1920, 1080);
        assert!(s.contains(&120) && s.contains(&150) && s.contains(&160) && s.contains(&180));
        assert!(!s.contains(&210), "{s:?}");
        assert!(s.contains(&240), "{s:?}");
        assert!(!s.contains(&288), "450 logical rows is too few: {s:?}");
        for &st in &s {
            assert!(valid((1920, 1080), st));
        }
        // ADR 0337: a 4K screen goes up to 4, through 2, 2.5 and 3.
        let k = scales_for(3840, 2160);
        assert!(
            k.contains(&240) && k.contains(&300) && k.contains(&360) && k.contains(&480),
            "{k:?}"
        );
        assert_eq!(k.last(), Some(&480));
        // 1440p goes to 8/3 (960x540), never past.
        assert_eq!(scales_for(2560, 1440).last(), Some(&320));
    }

    #[test]
    fn a_choice_the_screen_cannot_show_is_refused() {
        let s = screens(&mon(LAPTOP), &nosys());
        assert!(check_choice(&s[0], 2880, 1800, 60.0, 180).is_ok());
        assert!(check_choice(&s[0], 3840, 2160, 60.0, 120).is_err());
        assert!(
            check_choice(&s[0], 2880, 1800, 60.0, 210).is_err(),
            "1.75 blurs 2880x1800"
        );
    }

    #[test]
    fn the_rule_is_one_line_hyprland_reads() {
        assert_eq!(
            rule("DP-2", 2560, 1440, 143.97, 150, 2880, 0),
            "hl.monitor({ output = \"DP-2\", mode = \"2560x1440@143.97\", position = \"2880x0\", scale = 1.25 })"
        );
        assert!(rule("eDP-1", 1920, 1080, 60.0, 160, 0, 0).contains("@60\", position"));
    }

    #[test]
    fn a_turned_screen_stays_turned_and_normal_adds_nothing() {
        // ADR 0203: the rule keeps the screen's rotation.
        let r = rule("eDP-1", 2560, 1600, 60.0, 240, 0, 0);
        assert_eq!(turned(&r, 0), r);
        assert!(
            turned(&r, 1).ends_with(", scale = 2, transform = 1 })"),
            "{}",
            turned(&r, 1)
        );
        let s = screens(
            &mon(
                r#"[{"name":"eDP-1","width":2560,"height":1600,"refreshRate":60.0,"scale":2.0,"transform":3}]"#,
            ),
            &nosys(),
        );
        assert_eq!(s[0].transform, 3);
    }

    #[test]
    fn names_that_could_break_out_of_lua_are_refused() {
        assert!(safe_output("eDP-1") && safe_output("HDMI-A-1"));
        assert!(!safe_output("x\" }) os.execute(\"rm"));
        assert!(!safe_output(""));
    }

    #[test]
    fn keep_touches_only_the_panels_block() {
        let mine = "-- my own\nhl.monitor({ output = \"HDMI-A-1\", mode = \"preferred\" })\n";
        let l1 = rule("eDP-1", 2880, 1800, 120.0, 180, 0, 0);
        let one = merge(mine, "eDP-1", &l1);
        assert!(one.starts_with(mine), "{one}");
        assert!(one.contains(BEGIN) && one.contains(&l1) && one.trim_end().ends_with(END));
        // Again for the same screen: replaced, not added.
        let l2 = rule("eDP-1", 2880, 1800, 60.0, 240, 0, 0);
        let two = merge(&one, "eDP-1", &l2);
        assert!(!two.contains(&l1) && two.contains(&l2), "{two}");
        assert_eq!(two.matches(BEGIN).count(), 1);
        assert!(two.starts_with(mine));
        // Another screen joins the block.
        let l3 = rule("DP-1", 3840, 2160, 60.0, 240, 1600, 0);
        let three = merge(&two, "DP-1", &l3);
        assert!(three.contains(&l2) && three.contains(&l3));
        // An empty file is only the block.
        assert_eq!(merge("", "eDP-1", &l1), format!("{BEGIN}\n{l1}\n{END}\n"));
    }

    #[test]
    fn trial_runtime_rejects_replaced_or_shared_directories() {
        use std::os::unix::fs::{PermissionsExt as _, symlink};
        let temp = tempfile::Builder::new()
            .permissions(std::fs::Permissions::from_mode(0o700))
            .tempdir()
            .unwrap();
        let base = temp.path();
        let uid = crate::effective_uid().unwrap();
        let fallback = runtime_dir_at(None, base, uid).unwrap();
        assert_ne!(fallback, base.join("simurvan"));
        assert_eq!(fallback.metadata().unwrap().mode() & 0o777, 0o700);

        std::fs::set_permissions(&fallback, std::fs::Permissions::from_mode(0o777)).unwrap();
        assert!(runtime_dir_at(None, base, uid).is_err());
        std::fs::remove_dir(&fallback).unwrap();
        symlink(base, &fallback).unwrap();
        assert!(runtime_dir_at(None, base, uid).is_err());

        let shared = base.join("shared");
        std::fs::create_dir(&shared).unwrap();
        std::fs::set_permissions(&shared, std::fs::Permissions::from_mode(0o777)).unwrap();
        let xdg = shared.join("runtime");
        std::fs::DirBuilder::new().mode(0o700).create(&xdg).unwrap();
        assert!(runtime_dir_at(Some(&xdg), base, uid).is_err());
        assert!(!xdg.join("simurvan").exists());
    }

    #[test]
    fn trial_operations_require_safe_state_files() {
        use std::os::unix::fs::{PermissionsExt as _, symlink};
        let temp = tempfile::Builder::new()
            .permissions(std::fs::Permissions::from_mode(0o700))
            .tempdir()
            .unwrap();
        let uid = crate::effective_uid().unwrap();
        let dir = runtime_dir_at(Some(temp.path()), temp.path(), uid).unwrap();
        let path = dir.join("monitor-trial.json");
        let record = r#"{"id":"7","output":"eDP-1","before":"b","after":"a","until":0}"#;
        std::fs::write(&path, record).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644)).unwrap();
        // A valid older trial already in the desktop runtime dir is usable.
        assert_eq!(
            with_trial_in(&dir, uid, |p| read_trial_at(p).unwrap().id).unwrap(),
            "7"
        );

        for name in [
            "monitor-trial.lock",
            "monitor-trial.json",
            "monitor-trial.tmp",
        ] {
            let entry = dir.join(name);
            let _ = std::fs::remove_file(&entry);
            symlink(temp.path().join("outside"), &entry).unwrap();
            assert!(with_trial_in(&dir, uid, |_| unreachable!()).is_err());
            std::fs::remove_file(entry).unwrap();
        }
        std::fs::write(&path, record).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o666)).unwrap();
        assert!(with_trial_in(&dir, uid, |_| unreachable!()).is_err());
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
        let alias = temp.path().join("alias");
        std::fs::hard_link(&path, alias).unwrap();
        assert!(with_trial_in(&dir, uid, |_| unreachable!()).is_err());
    }

    #[test]
    fn a_kept_trial_is_never_reverted_and_an_old_revert_leaves_a_new_trial() {
        let dir = std::env::temp_dir().join(format!("sv-mon-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("monitor-trial.json");
        let t = Trial {
            id: "new".into(),
            output: "eDP-1".into(),
            before: vec!["before".into()],
            after: vec!["after".into()],
            block: Vec::new(),
            until: 0,
        };
        write_atomic(&path, &serde_json::to_string(&t).unwrap()).unwrap();
        let never = |_: &str| -> Result<(), ExitCode> { Err(ExitCode::from(99)) };
        // A revert left by an earlier trial finds another id: nothing done.
        assert!(matches!(put_back_at(&path, Some("old"), never), Ok(false)));
        assert_eq!(read_trial_at(&path).unwrap(), t);
        // Its own revert puts back exactly what the screen had.
        let mut got = String::new();
        assert!(matches!(
            put_back_at(&path, Some("new"), |r| {
                got = r.to_string();
                Ok(())
            }),
            Ok(true)
        ));
        assert_eq!(got, "before");
        assert!(read_trial_at(&path).is_none());
        // Kept (no file): a revert does nothing.
        assert!(matches!(put_back_at(&path, Some("new"), never), Ok(false)));
        // A put back that fails keeps the trial for the next try.
        write_atomic(&path, &serde_json::to_string(&t).unwrap()).unwrap();
        assert!(put_back_at(&path, Some("new"), never).is_err());
        assert_eq!(read_trial_at(&path).unwrap(), t);
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// Review on #396: every change to the trial holds one lock, so a
    /// keep, a revert and a set never overlap; a keep that fails leaves
    /// the trial for the revert that waits on it.
    #[test]
    fn trial_changes_take_turns_and_a_failed_keep_is_still_put_back() {
        let dir = std::env::temp_dir().join(format!("sv-lock-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let lock = dir.join("monitor-trial.lock");
        let path = dir.join("monitor-trial.json");
        let t = Trial {
            id: "t1".into(),
            output: String::new(),
            before: vec!["before".into()],
            after: vec!["after".into()],
            block: vec![("k".into(), Some("after".into()))],
            until: 0,
        };
        write_atomic(&path, &serde_json::to_string(&t).unwrap()).unwrap();
        // While one holds the lock, no other can take it.
        let held = with_lock_at(&lock, || {
            let other = std::fs::OpenOptions::new().write(true).open(&lock).unwrap();
            matches!(other.try_lock(), Err(std::fs::TryLockError::WouldBlock))
        })
        .unwrap();
        assert!(held);
        // Once it is let go, the next one gets it.
        let other = std::fs::OpenOptions::new().write(true).open(&lock).unwrap();
        assert!(other.try_lock().is_ok());
        drop(other);
        // A revert whose time comes while a keep holds the lock waits; the
        // keep fails, so the revert finds the trial and puts it back.
        let order = std::sync::Mutex::new(Vec::new());
        let (locked, has_lock) = std::sync::mpsc::channel();
        std::thread::scope(|sc| {
            let keeper = sc.spawn(|| {
                with_lock_at(&lock, || {
                    order.lock().unwrap().push("keep");
                    // The revert starts only once the keep holds the lock.
                    locked.send(()).unwrap();
                    std::thread::sleep(std::time::Duration::from_millis(150));
                    keep_at(&path, |_| Err(ExitCode::from(EXIT_IO)))
                })
                .unwrap()
            });
            has_lock.recv().unwrap();
            let back = with_lock_at(&lock, || {
                order.lock().unwrap().push("revert");
                put_back_at(&path, Some("t1"), |r| {
                    assert_eq!(r, "before");
                    Ok(())
                })
            })
            .unwrap();
            assert!(keeper.join().unwrap().is_err());
            assert!(matches!(back, Ok(true)));
        });
        assert_eq!(*order.lock().unwrap(), vec!["keep", "revert"]);
        assert!(read_trial_at(&path).is_none());
        // A keep that saves leaves no trial: the revert after it does nothing.
        write_atomic(&path, &serde_json::to_string(&t).unwrap()).unwrap();
        assert!(
            keep_at(&path, |k| {
                assert_eq!(k.after, vec!["after".to_string()]);
                Ok(())
            })
            .is_ok()
        );
        let never = |_: &str| -> Result<(), ExitCode> { Err(ExitCode::from(99)) };
        assert!(matches!(put_back_at(&path, Some("t1"), never), Ok(false)));
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A laptop with two screens beside it, as hyprctl 0.57 lists them:
    /// the laptop (id 0) at the left, a 4K screen in the middle that
    /// takes a variable rate and shows workspace 1, and a TV at the right.
    /// An EDID whose base block says `cm` and whose first timing says
    /// `mm` (ADR 0321).
    fn edid(cm: (u8, u8), mm: (u16, u16)) -> Vec<u8> {
        let mut e = vec![0u8; 128];
        e[..8].copy_from_slice(&[0, 255, 255, 255, 255, 255, 255, 0]);
        e[21] = cm.0;
        e[22] = cm.1;
        e[54] = 0x01;
        e[55] = 0x1d;
        let [wl, wh] = mm.0.to_le_bytes();
        let [hl, hh] = mm.1.to_le_bytes();
        e[66] = wl;
        e[67] = hl;
        e[68] = (wh << 4) | (hh & 0x0f);
        e
    }

    #[test]
    fn a_screen_s_diagonal_and_density_from_its_size_and_pixels() {
        // ADR 0321: a 27-inch 4K screen (597 x 336 mm) is 163 ppi.
        assert_eq!(facts((3840, 2160), (597, 336)), Some((27.0, 163)));
        // A 14-inch 2880 x 1800 laptop panel (302 x 189 mm).
        assert_eq!(facts((2880, 1800), (302, 189)), Some((14.0, 242)));
        // Turned a quarter: the size read the other way round still fits.
        assert_eq!(facts((2160, 3840), (597, 336)), Some((27.0, 163)));
        // An aspect ratio in place of a size, or a shape that is not the
        // pixels': none.
        assert_eq!(facts((3840, 2160), (16, 9)), None);
        assert_eq!(facts((3840, 2160), (400, 400)), None);
        // A projector's nothing, and nonsense sizes.
        assert_eq!(facts((1920, 1080), (0, 0)), None);
        assert_eq!(facts((1920, 1080), (16000, 9000)), None);
        assert_eq!(facts((0, 0), (597, 336)), None);
    }

    #[test]
    fn the_panel_gets_each_screen_s_inches_and_ppi() {
        let t = tempfile::tempdir().unwrap();
        let sys = sys_with(t.path(), "DP-1", "3840x2160\n2560x1440\n");
        std::fs::write(
            t.path().join("class/drm/card0-DP-1/edid"),
            edid((60, 34), (597, 336)),
        )
        .unwrap();
        let all = screens(&mon(THREE), &sys);
        let dp = all.iter().find(|s| s.name == "DP-1").unwrap();
        assert_eq!((dp.inches, dp.ppi), (Some(27.0), Some(163)));
        let tv = all.iter().find(|s| s.name == "HDMI-A-1").unwrap();
        assert_eq!((tv.inches, tv.ppi), (None, None), "no EDID: no size said");
        let json = serde_json::to_string(dp).unwrap();
        assert!(json.contains("\"inches\":27.0") && json.contains("\"ppi\":163"));
    }

    const THREE: &str = r#"[
      {"id":0,"name":"eDP-1","width":2880,"height":1800,"refreshRate":120.0,"x":0,"y":0,"scale":2.0,"availableModes":["2880x1800@120.00Hz","2880x1800@60.00Hz"],"mirrorOf":"none","activeWorkspace":{"id":3}},
      {"id":1,"name":"DP-1","make":"Dell","model":"U2723QE","width":3840,"height":2160,"refreshRate":60.0,"x":1440,"y":0,"scale":1.5,"availableModes":["3840x2160@60.00Hz","2560x1440@60.00Hz"],"mirrorOf":"none","vrr":true,"focused":true,"hardwareDetails":{"vrrCapable":true},"activeWorkspace":{"id":1}},
      {"id":2,"name":"HDMI-A-1","make":"LG","model":"TV","width":1920,"height":1080,"refreshRate":60.0,"x":4000,"y":0,"scale":1.0,"availableModes":["1920x1080@60.00Hz","1280x720@60.00Hz"],"mirrorOf":"none","activeWorkspace":{"id":2}}
    ]"#;

    fn three() -> Vec<Screen> {
        screens_with(&mon(THREE), &nosys(), "")
    }

    fn choice(o: &str, mode: &str, scale: f64, x: i32, y: i32) -> Choice {
        Choice {
            output: o.into(),
            mode: mode.into(),
            scale,
            transform: 0,
            x,
            y,
            enabled: true,
            mirror: String::new(),
            vrr: None,
        }
    }

    fn layout(screens: Vec<Choice>, main: Option<&str>) -> Layout {
        Layout {
            screens,
            main: main.map(str::to_string),
        }
    }

    #[test]
    fn the_list_says_main_copies_variable_refresh_and_focus() {
        let s = three();
        assert!(s[1].main, "the screen showing workspace 1 is the main one");
        assert!(!s[0].main && !s[2].main);
        assert!(s[1].vrr_capable && s[1].vrr == 1 && s[1].focused);
        assert!(!s[0].vrr_capable && s[0].vrr == 0);
        assert!(s.iter().all(|x| x.mirror.is_empty() && !x.turned_off));
        // A copy names the screen it copies, by hyprctl's id.
        let m = THREE.replacen(
            "\"mirrorOf\":\"none\",\"activeWorkspace\":{\"id\":2}",
            "\"mirrorOf\":\"0\",\"activeWorkspace\":{\"id\":2}",
            1,
        );
        assert_eq!(screens_with(&mon(&m), &nosys(), "")[2].mirror, "eDP-1");
    }

    #[test]
    fn the_block_names_the_main_screen_the_ones_turned_off_and_full_screen_vrr() {
        let file = format!(
            "-- mine\n{BEGIN}\n{}\n{}\n{}\n{END}\n",
            main_rule("eDP-1"),
            off_mark("HDMI-A-1"),
            "hl.monitor({ output = \"DP-1\", mode = \"3840x2160@60\", position = \"1440x0\", scale = 1.5, vrr = 2 })"
        );
        let b = read_block(&file);
        assert_eq!(b.main.as_deref(), Some("eDP-1"));
        assert_eq!(b.off, vec!["HDMI-A-1".to_string()]);
        assert_eq!(b.vrr, vec![("DP-1".to_string(), 2)]);
        let json = THREE.replace(
            "\"x\":4000,\"y\":0,",
            "\"x\":4000,\"y\":0,\"disabled\":true,",
        );
        let s = screens_with(&mon(&json), &nosys(), &file);
        assert!(s[0].main && !s[1].main);
        assert!(s[2].turned_off, "off in the block and off now");
        let off0 = json
            .replace("\"width\":1920,\"height\":1080", "\"width\":0,\"height\":0")
            .replace(
                "\"scale\":1.0,\"availableModes\":[\"1920",
                "\"scale\":0,\"availableModes\":[\"1920",
            );
        let t = &screens_with(&mon(&off0), &nosys(), &file)[2];
        assert_eq!(
            (t.width, t.height, t.scale),
            (1920, 1080, 120),
            "off: offered back at its largest"
        );
        assert_eq!(
            s[1].vrr, 2,
            "hyprctl says on; the block says only for full screen"
        );
        // Off in the block but on now (the other screens went): not
        // turned off.
        assert!(!screens_with(&mon(THREE), &nosys(), &file)[2].turned_off);
        // A line outside the block is the user's, not the panel's.
        assert_eq!(read_block(&main_rule("DP-1")), Block::default());
    }

    #[test]
    fn a_layout_never_turns_every_screen_off() {
        let s = three();
        let mut l = layout(
            vec![
                choice("eDP-1", "2880x1800@120", 2.0, 0, 0),
                choice("DP-1", "3840x2160@60", 1.5, 1440, 0),
                choice("HDMI-A-1", "1920x1080@60", 1.0, 4000, 0),
            ],
            None,
        );
        for c in &mut l.screens {
            c.enabled = false;
        }
        assert_eq!(
            plan_layout(&s, &l).unwrap_err(),
            "at least one screen stays on"
        );
        // Only copies is no picture at all either.
        l.screens[0].enabled = true;
        l.screens[0].mirror = "DP-1".into();
        assert!(plan_layout(&s, &l).is_err());
    }

    #[test]
    fn a_screen_turned_off_goes_last_and_is_marked_for_the_lid_watch() {
        let s = three();
        let mut tv = choice("HDMI-A-1", "1920x1080@60", 1.0, 4000, 0);
        tv.enabled = false;
        let p = plan_layout(
            &s,
            &layout(vec![choice("eDP-1", "2880x1800@60", 2.0, 0, 0), tv], None),
        )
        .unwrap();
        assert_eq!(p.after.last().unwrap(), &off_rule("HDMI-A-1"));
        assert!(p.after[0].contains("2880x1800@60"));
        assert!(
            p.before.iter().all(|r| !r.contains("disabled")),
            "{:?}",
            p.before
        );
        assert!(
            p.block
                .contains(&(off_key("HDMI-A-1"), Some(off_mark("HDMI-A-1"))))
        );
        assert!(
            p.block.contains(&(off_key("eDP-1"), None)),
            "on again: the mark goes"
        );
        let kept = p
            .block
            .iter()
            .find(|(k, _)| *k == rule_key("HDMI-A-1"))
            .unwrap();
        assert!(
            kept.1
                .as_deref()
                .unwrap()
                .contains("mode = \"1920x1080@60\""),
            "it comes back as chosen"
        );
    }

    #[test]
    fn the_main_screen_has_to_show_a_picture_and_moves_workspace_one() {
        let s = three();
        let tv = choice("HDMI-A-1", "1920x1080@60", 1.0, 4000, 0);
        let p = plan_layout(&s, &layout(vec![tv.clone()], Some("HDMI-A-1"))).unwrap();
        assert!(p.after.contains(&main_move("HDMI-A-1")));
        assert!(
            p.before.contains(&main_move("DP-1")),
            "put back: workspace 1 goes home"
        );
        assert!(
            p.block
                .contains(&(MAIN_KEY.to_string(), Some(main_rule("HDMI-A-1"))))
        );
        assert!(main_rule("HDMI-A-1").contains(MAIN_KEY));
        let mut off = tv;
        off.enabled = false;
        assert!(plan_layout(&s, &layout(vec![off.clone()], Some("HDMI-A-1"))).is_err());
        // The main screen itself cannot go off without another taking it.
        let mut dell = choice("DP-1", "3840x2160@60", 1.5, 1440, 0);
        dell.enabled = false;
        assert!(plan_layout(&s, &layout(vec![dell.clone()], None)).is_err());
        let mut tv = choice("HDMI-A-1", "1920x1080@60", 1.0, 1440, 0);
        tv.x = 1440;
        assert!(plan_layout(&s, &layout(vec![dell, tv], Some("eDP-1"))).is_ok());
    }

    /// The `hl.` functions a line calls: `hl.dsp.workspace.move(` gives
    /// `["dsp", "workspace", "move"]`.
    fn hl_calls(line: &str) -> Vec<Vec<String>> {
        let mut out = Vec::new();
        let mut rest = line;
        while let Some(i) = rest.find("hl.") {
            let after = &rest[i + 3..];
            let end = after
                .find(|c: char| !(c.is_ascii_alphanumeric() || c == '_' || c == '.'))
                .unwrap_or(after.len());
            if after[end..].starts_with('(') {
                out.push(after[..end].split('.').map(str::to_string).collect());
            }
            rest = &after[end..];
        }
        out
    }

    /// Whether Hyprland's own API (the stubs Hyprland generates) has `path` under `hl`.
    fn hyprland_has(stubs: &str, path: &[String]) -> bool {
        let mut class = "HL.API".to_string();
        for (n, seg) in path.iter().enumerate() {
            let head = format!("---@class {class}\n");
            let Some(start) = stubs.find(&head) else {
                return false;
            };
            let body = &stubs[start + head.len()..];
            let body = &body[..body.find("\nlocal ").unwrap_or(body.len())];
            let field = format!("---@field {seg} ");
            let Some(line) = body.lines().find(|l| l.starts_with(&field)) else {
                return false;
            };
            let ty = line[field.len()..].trim();
            if n + 1 < path.len() {
                if !ty.starts_with("HL.") {
                    return false;
                }
                ty.clone_into(&mut class);
            }
        }
        true
    }

    #[test]
    fn every_hyprland_function_a_layout_try_sends_exists() {
        // The lines run inside `pcall` or `hyprctl eval`, so a wrong name
        // would fail without a word; check them against Hyprland's API.
        let stubs = include_str!("../../../tests/fixtures/hyprland-0.57.2-stubs.lua");
        let s = three();
        let tv = choice("HDMI-A-1", "1920x1080@60", 1.0, 4000, 0);
        let mut lap = choice("eDP-1", "2880x1800@120", 2.0, 0, 0);
        lap.enabled = false;
        let mut dell = choice("DP-1", "3840x2160@60", 1.5, 1440, 0);
        dell.vrr = Some(2);
        let p = plan_layout(&s, &layout(vec![tv, lap, dell], Some("HDMI-A-1"))).unwrap();
        let mut lines: Vec<String> = p.before.iter().chain(&p.after).cloned().collect();
        lines.extend(p.block.iter().filter_map(|(_, l)| l.clone()));
        lines.push(main_move("DP-1"));
        lines.push(off_rule("DP-1"));
        lines.push(main_rule("DP-1"));
        let mut seen = 0;
        for line in &lines {
            for call in hl_calls(line) {
                seen += 1;
                assert!(
                    hyprland_has(stubs, &call),
                    "hl.{} is not in Hyprland's API: {line}",
                    call.join(".")
                );
            }
        }
        assert!(seen >= 4, "the lines call Hyprland: {lines:?}");
    }

    #[test]
    fn a_copy_shows_a_screen_with_its_own_picture() {
        let s = three();
        let mut tv = choice("HDMI-A-1", "1920x1080@60", 1.0, 0, 0);
        tv.mirror = "eDP-1".into();
        let p = plan_layout(&s, &layout(vec![tv.clone()], None)).unwrap();
        assert!(
            p.after[0].ends_with(", mirror = \"eDP-1\" })"),
            "{}",
            p.after[0]
        );
        tv.mirror = "HDMI-A-1".into();
        assert!(
            plan_layout(&s, &layout(vec![tv.clone()], None)).is_err(),
            "not itself"
        );
        tv.mirror = "DP-9".into();
        assert!(plan_layout(&s, &layout(vec![tv.clone()], None)).is_err());
        // A copy of a screen that is itself a copy, or off: refused.
        tv.mirror = "eDP-1".into();
        let mut lap = choice("eDP-1", "2880x1800@120", 2.0, 0, 0);
        lap.mirror = "DP-1".into();
        assert!(plan_layout(&s, &layout(vec![tv, lap], None)).is_err());
        // A screen copied from is placed in the layout; its copy is not.
        let mut tv = choice("HDMI-A-1", "1920x1080@60", 1.0, 0, 0);
        tv.mirror = "DP-1".into();
        assert!(
            plan_layout(&s, &layout(vec![tv], None)).is_ok(),
            "a copy may sit anywhere"
        );
    }

    #[test]
    fn pictures_never_overlap_and_all_touch() {
        let s = three();
        // 2880x1800 at 2 is 1440 wide: the Dell at 1400 overlaps it.
        let e = plan_layout(
            &s,
            &layout(vec![choice("DP-1", "3840x2160@60", 1.5, 1400, 0)], None),
        )
        .unwrap_err();
        assert!(e.contains("overlap"), "{e}");
        // At 1500 a gap: the pointer could not cross.
        let e = plan_layout(
            &s,
            &layout(
                vec![
                    choice("DP-1", "3840x2160@60", 1.5, 1500, 0),
                    choice("HDMI-A-1", "1920x1080@60", 1.0, 4060, 0),
                ],
                None,
            ),
        )
        .unwrap_err();
        assert!(e.contains("touches no other screen"), "{e}");
        // Below the laptop, edge to edge: fine; a corner alone is not.
        assert!(
            plan_layout(
                &s,
                &layout(vec![choice("HDMI-A-1", "1280x720@60", 1.0, 0, 900),], None)
            )
            .is_ok()
        );
        assert!(
            plan_layout(
                &s,
                &layout(
                    vec![choice("HDMI-A-1", "1920x1080@60", 1.0, -1920, 900),],
                    None
                )
            )
            .is_err()
        );
        // A turned screen is placed by its turned size: the TV on its
        // side is 1080 wide.
        let mut tv = choice("HDMI-A-1", "1920x1080@60", 1.0, 4000, 0);
        tv.transform = 1;
        let p = plan_layout(&s, &layout(vec![tv], None)).unwrap();
        assert!(p.after[0].ends_with(", transform = 1 })"), "{}", p.after[0]);
    }

    #[test]
    fn variable_refresh_only_where_the_screen_takes_it() {
        let s = three();
        let mut dell = choice("DP-1", "3840x2160@60", 1.5, 1440, 0);
        dell.vrr = Some(2);
        let p = plan_layout(&s, &layout(vec![dell.clone()], None)).unwrap();
        assert!(p.after[0].ends_with(", vrr = 2 })"), "{}", p.after[0]);
        assert!(p.before[0].ends_with(", vrr = 1 })"), "{}", p.before[0]);
        dell.vrr = Some(3);
        assert!(plan_layout(&s, &layout(vec![dell], None)).is_err());
        let mut lap = choice("eDP-1", "2880x1800@120", 2.0, 0, 0);
        lap.vrr = Some(1);
        assert!(plan_layout(&s, &layout(vec![lap.clone()], None)).is_err());
        lap.vrr = Some(0);
        assert!(!plan_layout(&s, &layout(vec![lap], None)).unwrap().after[0].contains("vrr"));
    }

    #[test]
    fn a_layout_checks_every_choice_against_the_screens_own_list() {
        let s = three();
        assert!(
            plan_layout(
                &s,
                &layout(vec![choice("DP-1", "5120x2880@60", 1.0, 1440, 0)], None)
            )
            .is_err()
        );
        assert!(
            plan_layout(
                &s,
                &layout(vec![choice("DP-1", "3840x2160@60", 1.75, 1440, 0)], None)
            )
            .is_err()
        );
        assert!(
            plan_layout(
                &s,
                &layout(
                    vec![choice("x\" }) os.execute(\"", "1x1@60", 1.0, 0, 0)],
                    None
                )
            )
            .is_err()
        );
        let twice = vec![
            choice("eDP-1", "2880x1800@120", 2.0, 0, 0),
            choice("eDP-1", "2880x1800@120", 2.0, 0, 0),
        ];
        assert!(plan_layout(&s, &layout(twice, None)).is_err());
        let j: Layout = serde_json::from_str(r#"{"main":"DP-1","screens":[{"output":"eDP-1","mode":"2880x1800@60","scale":2,"x":0,"y":0}]}"#).unwrap();
        assert!(j.screens[0].enabled && j.screens[0].vrr.is_none());
        assert!(serde_json::from_str::<Layout>(r#"{"screens":[],"wat":1}"#).is_err());
    }

    #[test]
    fn keep_writes_and_takes_out_the_blocks_lines_by_key() {
        let f = merge_keyed("-- mine\n", &off_key("DP-1"), Some(&off_mark("DP-1")));
        assert!(f.starts_with("-- mine\n") && f.contains(&off_mark("DP-1")));
        let g = merge_keyed(&f, &off_key("DP-1"), None);
        assert!(!g.contains("off[") && g.contains(BEGIN) && g.starts_with("-- mine\n"));
        // Nothing to take out and no block: the file as it was.
        assert_eq!(
            merge_keyed("-- mine\n", &off_key("DP-1"), None),
            "-- mine\n"
        );
        // The main screen's line is replaced, not added again.
        let h = merge_keyed(&g, MAIN_KEY, Some(&main_rule("eDP-1")));
        let h = merge_keyed(&h, MAIN_KEY, Some(&main_rule("DP-1")));
        assert_eq!(h.matches("workspace_rule").count(), 1);
        assert!(h.contains(&main_rule("DP-1")));
    }

    #[test]
    fn a_trial_written_before_the_layout_still_reverts_and_keeps() {
        let old = r#"{"id":"7","output":"eDP-1","before":"b","after":"a","until":0}"#;
        let t: Trial = serde_json::from_str(old).unwrap();
        assert_eq!(t.before, vec!["b".to_string()]);
        assert_eq!(t.after, vec!["a".to_string()]);
        assert_eq!(t.block.len(), 0);
    }
}
