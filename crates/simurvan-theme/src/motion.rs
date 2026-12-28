//! When a moving wallpaper moves (ADR 0354): one pure decision, so the
//! shell's wallpaper layer (built later) only reads its answer.
//!
//! Saman's rule (2026-12-28): on battery the moving wallpaper runs at
//! 5 frames a second and a third of the screen's resolution; under 20 %
//! battery, or with the power-saver profile, it shows its still frame.

/// A theme's motion defaults (`theme.json` `motion`), also the keys the
/// settings reserve for them.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct MotionPrefs {
    /// Frames a second on mains power, 1–30.
    pub fps: u8,
    /// Share of the screen's resolution drawn on mains power, 0.25–1.
    pub scale: f64,
    /// Frames a second on battery, 1–15.
    pub battery_fps: u8,
    /// Share of the resolution drawn on battery, 0.25–1.
    pub battery_scale: f64,
    /// Under this battery percentage only the still frame shows.
    pub still_below_percent: u8,
}

impl Default for MotionPrefs {
    fn default() -> Self {
        Self {
            fps: 15,
            scale: 0.5,
            battery_fps: 5,
            battery_scale: 1.0 / 3.0,
            still_below_percent: 20,
        }
    }
}

/// What the machine is doing now: each a plain fact the shell reads.
#[allow(clippy::struct_excessive_bools)] // independent facts, not a state machine
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct MotionInput {
    pub on_battery: bool,
    /// The battery's level, when it is known.
    pub battery_percent: Option<u8>,
    /// The power-saver power profile is on.
    pub power_saver: bool,
    /// Reduce motion (the setting or `SIMURVAN_REDUCED_MOTION=1`).
    pub reduced_motion: bool,
    /// The person chose Motion: Still.
    pub still_chosen: bool,
    /// A fullscreen window, or windows, cover the screen.
    pub covered: bool,
    /// The session is locked, idle, or the screen is off.
    pub locked_or_idle: bool,
    /// The person turned "Reduce on battery" off (ADR 0355): on battery
    /// the wallpaper moves as on mains, and a low battery keeps it moving.
    /// The power-saver profile still shows the still frame.
    pub battery_full_motion: bool,
}

/// What the wallpaper does.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum MotionMode {
    /// Draws `fps` frames a second at `scale` of the resolution.
    Moving { fps: u8, scale: f64 },
    /// Keeps the frame it has; nothing is drawn while it cannot be seen.
    Frozen,
    /// The theme's still frame, drawn once.
    Still,
    /// Nothing is drawn at all.
    Stopped,
}

/// The one decision, most binding first: not seen at all; the person's
/// choice; the power rules; covered; then battery or mains.
pub fn decide(p: &MotionPrefs, i: &MotionInput) -> MotionMode {
    if i.locked_or_idle {
        return MotionMode::Stopped;
    }
    if i.reduced_motion || i.still_chosen || i.power_saver {
        return MotionMode::Still;
    }
    let battery_rules = i.on_battery && !i.battery_full_motion;
    if battery_rules
        && i.battery_percent
            .is_some_and(|pct| pct < p.still_below_percent)
    {
        return MotionMode::Still;
    }
    if i.covered {
        return MotionMode::Frozen;
    }
    if battery_rules {
        MotionMode::Moving {
            fps: p.battery_fps,
            scale: p.battery_scale,
        }
    } else {
        MotionMode::Moving {
            fps: p.fps,
            scale: p.scale,
        }
    }
}
