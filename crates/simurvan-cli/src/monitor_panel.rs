//! The Monitors panel's side in Rust (ADR 0189): `simurvan monitors list`,
//! `try`, `keep` and `revert`.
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
use std::path::{Path, PathBuf};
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
}

/// A mode as hyprctl writes it: `2560x1440@143.97Hz`.
pub fn parse_mode(s: &str) -> Option<(u32, u32, f64)> {
    let (size, hz) = s.split_once('@')?;
    let (w, h) = size.split_once('x')?;
    let hz = hz.trim_end_matches("Hz").parse::<f64>().ok()?;
    Some((w.parse().ok()?, h.parse().ok()?, hz))
}

/// The scales a mode can take: every Hyprland step that keeps it whole
/// pixels, and never one that leaves a logical side under 720 (nothing
/// fits then).
pub fn scales_for(w: u32, h: u32) -> Vec<u32> {
    STEPS
        .iter()
        .copied()
        .filter(|&s| valid((w, h), s) && u64::from(w.min(h)) * 120 / u64::from(s) >= 720)
        .chain(std::iter::once(120))
        .collect::<std::collections::BTreeSet<_>>()
        .into_iter()
        .collect()
}

/// Each connected connector's native mode, from sysfs under `sys`
/// (`class/drm/cardN-<connector>/modes`). The kernel sorts a connector's
/// modes with the preferred one first (`drm_mode_sort`): the panel's
/// native timing on a real screen, the host window's size on a virtual
/// GPU (vmwgfx, `virtio_gpu`), which also advertises standard modes far
/// above it. A connector with no preferred mode lists its largest first,
/// which caps nothing: the old behaviour.
pub fn native_modes(sys: &Path) -> Vec<(String, (u32, u32))> {
    crate::machine::screens(sys)
        .into_iter()
        .map(|s| (s.output, s.px))
        .collect()
}

/// Whether a mode fits under the native one: neither side larger. Both
/// are as the connector reports them, before any rotation.
pub fn fits(w: u32, h: u32, native: (u32, u32)) -> bool {
    w <= native.0 && h <= native.1
}

/// The panel's view of hyprctl's screens: the modes deduplicated (one per
/// size and rate), capped at each screen's native mode (ADR 0238, see
/// [`native_modes`], read from `sys`), largest first, each with its
/// scales.
pub fn screens(monitors: &[HyprMonitor], sys: &Path) -> Vec<Screen> {
    let native = native_modes(sys);
    monitors
        .iter()
        .map(|m| {
            let nat = native
                .iter()
                .find(|(o, _)| *o == m.name)
                .map(|(_, px)| *px)
                .filter(|&(w, h)| w > 0 && h > 0);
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
                width: m.width,
                height: m.height,
                refresh: (m.refresh_rate * 100.0).round() / 100.0,
                scale: step_of(m.scale),
                x: m.x,
                y: m.y,
                internal: crate::machine::is_internal(&m.name),
                disabled: m.disabled,
                transform: m.transform,
                native: nat.map(|(w, h)| [w, h]),
                modes,
            }
        })
        .collect()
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
    let needle = format!("output = \"{output}\"");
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
        {
            for l in &lines[..=b] {
                out.push_str(l);
                out.push('\n');
            }
            for l in &lines[b + 1..e] {
                if !l.contains(&needle) {
                    out.push_str(l);
                    out.push('\n');
                }
            }
            out.push_str(line);
            out.push('\n');
            for l in &lines[e..] {
                out.push_str(l);
                out.push('\n');
            }
        }
    } else {
        {
            out.push_str(file);
            if !file.is_empty() && !file.ends_with('\n') {
                out.push('\n');
            }
            if !file.trim().is_empty() {
                out.push('\n');
            }
            let _ = writeln!(out, "{BEGIN}\n{line}\n{END}");
        }
    }
    out
}

/// A change being tried, written down so `keep` and `revert` (another
/// process, maybe much later) know what to keep or to put back.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Trial {
    pub id: String,
    pub output: String,
    pub before: String,
    pub after: String,
    /// Unix seconds after which the change is put back.
    pub until: u64,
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

fn runtime_dir() -> PathBuf {
    std::env::var_os("XDG_RUNTIME_DIR")
        .map_or_else(std::env::temp_dir, PathBuf::from)
        .join("simurvan")
}

fn trial_path() -> PathBuf {
    runtime_dir().join("monitor-trial.json")
}

fn user_file() -> Option<PathBuf> {
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config")))?;
    Some(base.join("simurvan").join("monitors.lua"))
}

fn write_atomic(path: &Path, text: &str) -> std::io::Result<()> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = path.with_extension("tmp");
    std::fs::write(&tmp, text)?;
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
    match serde_json::to_string(&screens(&m, Path::new("/sys"))) {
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
    // A trial already running is put back first: one at a time.
    let _ = put_back(None);
    let t = Trial {
        id: format!("{}-{}", std::process::id(), now()),
        output: screen.name.clone(),
        before,
        after: after.clone(),
        until: now() + seconds,
    };
    let text = match serde_json::to_string(&t) {
        Ok(j) => j,
        Err(e) => {
            eprintln!("error: {e}");
            return ExitCode::from(EXIT_FAILED);
        }
    };
    if let Err(e) = write_atomic(&trial_path(), &text) {
        eprintln!("error: {}: {e}", trial_path().display());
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
        let _ = std::fs::remove_file(trial_path());
        eprintln!("error: could not start the revert; nothing changed");
        return ExitCode::from(EXIT_FAILED);
    }
    if let Err(c) = eval(&after) {
        let _ = std::fs::remove_file(trial_path());
        return c;
    }
    crate::emit(&format!("{}\n", t.id))
        .err()
        .unwrap_or(ExitCode::SUCCESS)
}

fn read_trial_at(path: &Path) -> Option<Trial> {
    let text = std::fs::read_to_string(path).ok()?;
    serde_json::from_str(&text).ok()
}

fn read_trial() -> Option<Trial> {
    read_trial_at(&trial_path())
}

/// Put the trial written at `path` back with `apply`: only the one named,
/// when a name is given. A kept trial has no file and is never put back.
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
    let _ = std::fs::remove_file(path);
    apply(&t.before).map(|()| true)
}

fn put_back(id: Option<&str>) -> Result<bool, ExitCode> {
    put_back_at(&trial_path(), id, eval)
}

/// `simurvan monitors revert [--trial ID] [--after SECONDS]`.
pub fn revert(id: Option<&str>, after: u64) -> ExitCode {
    if after > 0 {
        std::thread::sleep(std::time::Duration::from_secs(after));
    }
    match put_back(id) {
        Ok(_) => ExitCode::SUCCESS,
        Err(c) => c,
    }
}

/// `simurvan monitors keep`: the tried change becomes the screen's rule.
pub fn keep() -> ExitCode {
    let Some(t) = read_trial() else {
        eprintln!("error: no change is being tried");
        return ExitCode::from(EXIT_USAGE);
    };
    let Some(path) = user_file() else {
        eprintln!("error: no home directory");
        return ExitCode::from(EXIT_IO);
    };
    let old = std::fs::read_to_string(&path).unwrap_or_default();
    if let Err(e) = write_atomic(&path, &merge(&old, &t.output, &t.after)) {
        eprintln!("error: {}: {e}", path.display());
        return ExitCode::from(EXIT_IO);
    }
    // Kept: the revert waiting for this trial finds no trial and does
    // nothing.
    let _ = std::fs::remove_file(trial_path());
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]
    use super::*;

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
        // 1.75 no, and nothing that leaves less than 720 logical pixels.
        let s = scales_for(1920, 1080);
        assert!(s.contains(&120) && s.contains(&150) && s.contains(&160) && s.contains(&180));
        assert!(!s.contains(&210), "{s:?}");
        assert!(!s.contains(&240), "540 logical rows is too few: {s:?}");
        for &st in &s {
            assert!(valid((1920, 1080), st));
        }
        // A 4K screen takes 2.
        assert!(scales_for(3840, 2160).contains(&240));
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
    fn a_kept_trial_is_never_reverted_and_an_old_revert_leaves_a_new_trial() {
        let dir = std::env::temp_dir().join(format!("sv-mon-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("monitor-trial.json");
        let t = Trial {
            id: "new".into(),
            output: "eDP-1".into(),
            before: "before".into(),
            after: "after".into(),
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
        let _ = std::fs::remove_dir_all(&dir);
    }
}
