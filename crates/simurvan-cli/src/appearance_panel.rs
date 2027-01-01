//! The Appearance page's side in Rust (ADR 0195): `simurvan appearance
//! get`, `set` and `tick`.
//!
//! The page's choices live in `~/.config/simurvan/appearance.json`, the
//! page's own file. The theme, the accent and the window border reach every
//! app through `simurvan theme apply` (the theme as rendered, with the
//! choices put on it); the gaps are applied at once with `hyprctl eval` and
//! kept in a block of `~/.config/simurvan/look.lua` that is the page's
//! alone; the shell reads the text size and the wallpaper from the file
//! itself. With "By hour" on, `tick` (the shell calls it each minute) puts
//! Porcelain on by day and Night by night.
//!
//! Two switches (ADR 0371): Glass (the compositor's blur behind the
//! windows, the bar, the menu and the panels, kept in the page's block of
//! look.lua) and Rounded corners (one radius, [`ROUNDING`], for the
//! windows and the shell alike, all through the theme as rendered).

use crate::keyboard_panel::{hyprctl, merge_block};
use crate::write_text;
use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE};
use serde::{Deserialize, Serialize};
use simurvan_theme::{GLASS_WINDOW_ACTIVE, GLASS_WINDOW_INACTIVE, Rgb, Theme, Variant};
use std::path::{Path, PathBuf};
use std::process::ExitCode;

/// The page's block in the user's look.lua.
pub const BEGIN: &str =
    "-- simurvan: Appearance (written by the Appearance page; change it there) begin";
pub const END: &str = "-- simurvan: Appearance end";

/// The built-in themes the page offers, in its order.
pub const THEMES: [&str; 10] = simurvan_theme::ROOM_ORDER;
/// By hour: this theme by day, that one by night.
pub const DAY_THEME: &str = "porcelain";
pub const NIGHT_THEME: &str = "night";

/// The accents: (id, on a dark theme, on a light theme). Each passes the
/// themes' contrast check on every built-in theme of its kind (tested).
pub const ACCENTS: [(&str, &str, &str); 6] = [
    ("saffron", "#D9B66C", "#8A6414"),
    ("teal", "#5FC4B8", "#0A6E6D"),
    ("pomegranate", "#EE7B6E", "#B23A2E"),
    ("pistachio", "#A3C76F", "#4E6E1C"),
    ("rose", "#E595B3", "#A33A64"),
    ("lapis", "#86A8FF", "#1D44C2"),
];
/// The accents' earlier names (ADR 0232: English names anyone can say),
/// still read from an Appearance choice written before.
pub const ACCENT_RENAMED: [(&str, &str); 5] = [
    ("sunrise", "teal"),
    ("anar", "pomegranate"),
    ("pesteh", "pistachio"),
    ("golsorkh", "rose"),
    ("lajvard", "lapis"),
];

/// An accent's name now.
pub fn accent_name(id: &str) -> &str {
    ACCENT_RENAMED
        .iter()
        .find(|(old, _)| *old == id)
        .map_or(id, |(_, new)| new)
}
pub const GAPS: [u8; 4] = [0, 4, 6, 12];
pub const TEXT: [&str; 3] = ["small", "normal", "large"];
/// The menu's and panels' edge (ADR 0249): the theme's hairline, or the
/// windows' own border (the accent at the window border's width).
pub const EDGES: [&str; 2] = ["hairline", "window"];
/// Rounded corners (ADR 0371): the one radius of application windows and
/// of the shell's surfaces (the menu, the panels, the notifications).
pub const ROUNDING: u8 = 12;
/// ...and of what sits inside them (a field, a hover's light, the lock
/// screen's controls), softer.
pub const ROUNDING_CONTROL: u8 = 8;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Choice {
    pub theme: String,
    pub by_hour: bool,
    /// "HH:MM": by hour, the day theme from here...
    pub day_from: String,
    /// ...until here.
    pub night_from: String,
    /// "theme" (the theme's own) or one of [`ACCENTS`].
    pub accent: String,
    /// Application windows' border, 1 to 3 px.
    pub border: u8,
    /// Between windows; the screen's edge gets twice and two more.
    pub gaps: u8,
    pub text: String,
    /// The menu's and panels' edge: one of [`EDGES`].
    pub edge: String,
    /// Empty: the theme's colour. Else a picture's full path.
    pub wallpaper: String,
    /// Glass (ADR 0371): windows, the bar, the menu and the panels a
    /// little see-through, the desktop blurred behind them.
    pub glass: bool,
    /// Rounded corners (ADR 0371): windows and the whole shell at
    /// [`ROUNDING`]; off, the theme's own (square on every built-in).
    pub rounded: bool,
}

impl Default for Choice {
    fn default() -> Self {
        Self {
            theme: "sunset".into(),
            by_hour: false,
            day_from: "07:00".into(),
            night_from: "19:00".into(),
            accent: "theme".into(),
            border: simurvan_theme::DEFAULT_WINDOW_BORDER,
            gaps: 6,
            text: "normal".into(),
            edge: "hairline".into(),
            wallpaper: String::new(),
            glass: false,
            rounded: false,
        }
    }
}

/// Minutes after midnight of "HH:MM".
pub fn minutes(hhmm: &str) -> Option<u32> {
    let (h, m) = hhmm.split_once(':')?;
    let (h, m): (u32, u32) = (h.parse().ok()?, m.parse().ok()?);
    (h < 24 && m < 60 && hhmm.len() == 5).then_some(h * 60 + m)
}

/// What is wrong with a choice, if anything, its theme included: a
/// built-in theme, or an installed one or one of the person's own that
/// reads (ADR 0252, 0418).
pub fn check(c: &Choice) -> Result<(), String> {
    if !THEMES.contains(&c.theme.as_str()) && !matches!(simurvan_theme::find(&c.theme), Some(Ok(_)))
    {
        return Err(format!(
            "theme is one of {}, an installed one, or one of your own in ~/.config/simurvan/themes",
            THEMES.join(", ")
        ));
    }
    check_record(c)
}

/// What is wrong with a kept choice, if anything. Its theme need only be a
/// theme's name: whether that theme can be worn now is the theme's own
/// matter, so a theme of one's own that breaks never costs the person
/// their other choices (review on #414); `theme apply` then wears
/// system.toml's theme and says why.
pub fn check_record(c: &Choice) -> Result<(), String> {
    if !THEMES.contains(&c.theme.as_str()) && !simurvan_theme::own_name_ok(&c.theme) {
        return Err(format!("theme `{}` is not a theme's name", c.theme));
    }
    if c.accent != "theme" && !ACCENTS.iter().any(|a| a.0 == c.accent) {
        return Err(
            "accent is theme or one of saffron, teal, pomegranate, pistachio, rose, lapis".into(),
        );
    }
    if !(1..=3).contains(&c.border) {
        return Err("border is 1 to 3 px".into());
    }
    if !GAPS.contains(&c.gaps) {
        return Err("gaps is 0, 4, 6 or 12".into());
    }
    if !TEXT.contains(&c.text.as_str()) {
        return Err("text is small, normal or large".into());
    }
    if !EDGES.contains(&c.edge.as_str()) {
        return Err("edge is hairline or window".into());
    }
    match (minutes(&c.day_from), minutes(&c.night_from)) {
        (Some(d), Some(n)) if d != n => {}
        _ => return Err("by hour needs two different times, HH:MM".into()),
    }
    if !c.wallpaper.is_empty() && !Path::new(&c.wallpaper).is_absolute() {
        return Err("a wallpaper is a full path".into());
    }
    Ok(())
}

/// The theme to show at `now` (minutes after midnight).
pub fn theme_at(c: &Choice, now: u32) -> &str {
    if !c.by_hour {
        return &c.theme;
    }
    let (d, n) = (
        minutes(&c.day_from).unwrap_or(7 * 60),
        minutes(&c.night_from).unwrap_or(19 * 60),
    );
    let day = if d < n {
        now >= d && now < n
    } else {
        now >= d || now < n
    };
    if day { DAY_THEME } else { NIGHT_THEME }
}

/// `a` mixed toward `b` by `t` (0 is `a`).
fn mix(a: Rgb, b: Rgb, t: f64) -> Rgb {
    let m = |x: u8, y: u8| {
        let v = f64::from(x) + (f64::from(y) - f64::from(x)) * t;
        // Within 0..=255 by construction.
        #[allow(
            clippy::cast_possible_truncation,
            clippy::cast_sign_loss,
            reason = "rounded within 0..=255"
        )]
        let out = v.round().clamp(0.0, 255.0) as u8;
        out
    };
    Rgb(m(a.0, b.0), m(a.1, b.1), m(a.2, b.2))
}

fn rgb(hex: &str) -> Option<Rgb> {
    let digits = hex.strip_prefix('#')?;
    let value = u32::from_str_radix(digits, 16).ok()?;
    let [_, red, green, blue] = value.to_be_bytes();
    (digits.len() == 6).then_some(Rgb(red, green, blue))
}

/// The theme with the choice put on it: the accent (and its soft fill,
/// the accent over the theme's base), the windows' border and, with
/// Rounded corners on, every corner (ADR 0371): the windows'
/// (`window_rounding`), the shell's surfaces and what reads them (the
/// shell, the launcher, notifications: `radius_window`) and the controls
/// inside (`radius_control`). Off, the theme's own: square on every
/// built-in. Then the colours are settled again (ADR 0378): a chosen
/// accent that does not read on this theme's grounds, and with Glass on
/// a word that does not read on its see-through surfaces, has its
/// lightness moved until it does, as a theme grown from seeds is settled;
/// and any of the theme's own words that do not read are lifted the same
/// way (ADR 0399).
pub fn dress(mut t: Theme, c: &Choice) -> Theme {
    let preset = ACCENTS.iter().find(|a| a.0 == c.accent);
    if let Some(a) = preset {
        let hex = if t.variant == Variant::Light {
            a.2
        } else {
            a.1
        };
        if let Some(accent) = rgb(hex) {
            let soft = if t.variant == Variant::Light {
                0.14
            } else {
                0.22
            };
            t.colors.accent = accent;
            t.colors.accent_soft = mix(t.colors.base, accent, soft);
        }
    }
    t.shape.window_border = c.border;
    if c.rounded {
        t.shape.window_rounding = ROUNDING;
        t.shape.radius_window = ROUNDING;
        t.shape.radius_control = ROUNDING_CONTROL;
    }
    t.glass = c.glass;
    if preset.is_some() || c.glass {
        t.settle_choices(preset.is_some());
    }
    // A theme whose own words do not read is worn lifted (ADR 0399).
    t.lift_unreadable();
    t
}

/// The gaps as one line of Lua, read by `hyprctl eval` and look.lua.
pub fn rule(c: &Choice) -> String {
    format!(
        "hl.config({{ general = {{ gaps_in = {}, gaps_out = {} }} }})",
        c.gaps,
        if c.gaps == 0 { 0 } else { c.gaps * 2 + 2 }
    )
}

/// The shell's layers that wear Glass (ADR 0371): the bar, the menu, the
/// panels, the shelf, the on-screen notice, the notifications and the
/// screens' numbers (every layer the shell draws a `Surface` on).
pub const GLASS_LAYERS: &str = "^simurvan-(island|menu|panel|shelf|osd|notifications|identify)$";

/// Glass as Lua, read by `hyprctl eval` and look.lua (ADR 0371), a frost:
/// a thick dual-Kawase blur (Hyprland's own) with a
/// little grain and the colours kept alive (vibrancy). On: the focused
/// window nearly whole, the others a little see-through (fullscreen ones
/// stay whole, Hyprland's `fullscreen_opacity`; pictures and films stay
/// whole by a rule), the
/// desktop blurred behind them and behind the shell's layers. Only where
/// the GPU draws: where Hyprland draws in software (`hypr/gpu.lua`) blur
/// costs every frame, so nothing is turned on there; gpu.lua turns blur
/// off there again after every read of the config. Off: every value back
/// to the system's (look.lua), so one `hyprctl eval` takes it back.
pub fn glass_rule(c: &Choice) -> String {
    use std::fmt::Write as _;
    let on = c.glass;
    let mut s = String::new();
    if on {
        s.push_str(
            "local gpu = rawget(_G, \"simurvan\") and simurvan.gpu\n\
             if not (gpu and gpu.light ~= false and gpu.software_cards()) then\n",
        );
        // The opacities are the theme crate's, the ones its check reads
        // words on (ADR 0378).
        let _ = writeln!(
            s,
            "    hl.config({{ decoration = {{ active_opacity = {GLASS_WINDOW_ACTIVE}, inactive_opacity = {GLASS_WINDOW_INACTIVE}, \
             blur = {{ enabled = true, size = 10, passes = 3, noise = 0.02, contrast = 1.0, \
             brightness = 1.0, vibrancy = 0.25, vibrancy_darkness = 0.2, popups = true, xray = false }} }} }})\n\
             end"
        );
    } else {
        s.push_str(
            "hl.config({ decoration = { active_opacity = 1.0, inactive_opacity = 1.0, blur = { enabled = false } } })\n",
        );
    }
    let _ = write!(
        s,
        "hl.layer_rule({{ name = \"simurvan-glass\", match = {{ namespace = \"{GLASS_LAYERS}\" }}, blur = true, ignore_alpha = 0.4, enabled = {on} }})\n\
         hl.window_rule({{ name = \"simurvan-glass-pictures\", match = {{ class = \"^(mpv|imv|vlc|org\\\\.gnome\\\\.Loupe)$\" }}, opaque = true, enabled = {on} }})"
    );
    s
}

/// The page's block of look.lua: the gaps, then Glass only while it is
/// on, so the page never speaks for blur or opacity it was not asked
/// about: with Glass off the user's own settings (or the system's) hold.
pub fn block(c: &Choice) -> String {
    if c.glass {
        format!("{}\n{}", rule(c), glass_rule(c))
    } else {
        rule(c)
    }
}

/// What `appearance set` tells the running desktop: the new block and,
/// when Glass was on and is turned off now, or `--glass off` is asked
/// outright (a retry after a write that failed: the saved choice already
/// says off while the desktop still wears it), Glass's values taken back
/// (the file no longer holds them, so a reload agrees). A change of the
/// gaps alone never speaks for blur or opacity.
pub fn live(old: &Choice, new: &Choice, glass_off_asked: bool) -> String {
    if (old.glass || glass_off_asked) && !new.glass {
        format!("{}\n{}", rule(new), glass_rule(new))
    } else {
        block(new)
    }
}

fn config_dir() -> Option<PathBuf> {
    std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config")))
        .map(|d| d.join("simurvan"))
}

/// The page's file.
pub fn choice_file() -> Option<PathBuf> {
    config_dir().map(|d| d.join("appearance.json"))
}

/// The page's choice, or `None` when the page has never been used (the
/// theme then comes from system.toml, as before).
pub fn read_choice(path: &Path) -> Option<Choice> {
    let text = std::fs::read_to_string(path).ok()?;
    serde_json::from_str::<Choice>(&text)
        .ok()
        .map(|mut c| {
            // An earlier theme name (ADR 0231) reads as the theme's name now.
            c.theme = simurvan_theme::canonical(&c.theme).to_string();
            c.accent = accent_name(&c.accent).to_string();
            c
        })
        .filter(|c| check_record(c).is_ok())
}

fn now_minutes() -> u32 {
    let Ok(out) = std::process::Command::new("date").arg("+%H:%M").output() else {
        return 12 * 60;
    };
    minutes(String::from_utf8_lossy(&out.stdout).trim()).unwrap_or(12 * 60)
}

/// The theme `simurvan theme apply` renders when given none: the page's,
/// when it was used; else `None` (system.toml's).
pub fn configured() -> Option<(String, Choice)> {
    let c = read_choice(&choice_file()?)?;
    Some((theme_at(&c, now_minutes()).to_owned(), c))
}

/// Pictures to offer as wallpaper: ~/Pictures/Wallpapers, then ~/Pictures,
/// then every theme's own pictures, read from its folder (ADR 0400): one's
/// own themes' (`~/.config/simurvan/themes/<name>/wallpapers/`), then the
/// built-in ones' and the installed ones' (ADR 0418;
/// `/usr/share/simurvan/themes/<name>/wallpapers/`); at most 24. Only
/// names are read here, never a picture: the page decodes the one it
/// shows, at its size.
pub fn pictures() -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let mut add = |found: Vec<String>| {
        for f in found {
            if out.len() < 24 && !out.contains(&f) {
                out.push(f);
            }
        }
    };
    add(own_pictures());
    let roots = simurvan_theme::Roots::here();
    if let Some(own) = &roots.own {
        for name in simurvan_theme::own_names_in(own) {
            add(simurvan_theme::read_pictures(&own.join(&name)).unwrap_or_default());
        }
    }
    for name in roots.names().iter().filter(|n| roots.ships(n)) {
        add(simurvan_theme::read_pictures(&roots.share.join(name)).unwrap_or_default());
    }
    out
}

/// One's own pictures, never a theme's (ADR 0405): those in `$HOME`'s
/// Pictures/Wallpapers, then Pictures, at most [`OWN_PICTURES`].
pub fn own_pictures() -> Vec<String> {
    std::env::var_os("HOME")
        .map(|h| own_pictures_in(Path::new(&h)))
        .unwrap_or_default()
}

/// The most own pictures offered: the changer shows every one as a card,
/// and only names are read, never a picture.
const OWN_PICTURES: usize = 200;

/// [`own_pictures`] under the home folder `home`: Pictures/Wallpapers,
/// then Pictures, each by name, each picture once.
fn own_pictures_in(home: &Path) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for d in [home.join("Pictures/Wallpapers"), home.join("Pictures")] {
        for f in pictures_in(&d) {
            if out.len() < OWN_PICTURES && !out.contains(&f) {
                out.push(f);
            }
        }
    }
    out
}

/// The pictures in `dir` (PNG, JPEG, WebP), by name.
fn pictures_in(dir: &Path) -> Vec<String> {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut found: Vec<String> = rd
        .filter_map(Result::ok)
        .map(|e| e.path())
        .filter(|p| {
            p.extension().and_then(|e| e.to_str()).is_some_and(|e| {
                matches!(
                    e.to_ascii_lowercase().as_str(),
                    "png" | "jpg" | "jpeg" | "webp"
                )
            })
        })
        .map(|p| p.to_string_lossy().into_owned())
        .collect();
    found.sort();
    found
}

#[derive(Serialize)]
struct Got {
    #[serde(flatten)]
    choice: Choice,
    /// The theme showing now.
    showing: String,
    pictures: Vec<String>,
    /// One's own pictures only, apart from the themes' (ADR 0405).
    own_pictures: Vec<String>,
    /// Whether Glass can show on this machine (ADR 0371): not where every
    /// GPU draws in software, where the desktop goes without blur.
    glass_here: bool,
    /// Rounded corners' radius, so the shell draws the windows' own.
    corner: u8,
    /// The accents, from [`ACCENTS`], so the shell keeps no copy (ADR 0378).
    accents: Vec<Accent>,
}

#[derive(Serialize)]
struct Accent {
    id: &'static str,
    dark: &'static str,
    light: &'static str,
}

/// Whether the desktop can blur (ADR 0371): false where every DRM card
/// draws in software, the rule `hypr/gpu.lua` turns the effects off by;
/// a machine with no card found is not taken for software. The sysfs is
/// under `SIMURVAN_ROOT` (tests only), as gpu.lua reads it.
pub fn glass_here(sys: &Path) -> bool {
    let cards = crate::machine::gpus(sys);
    cards.is_empty() || cards.iter().any(|g| !g.software)
}

fn sys_root() -> PathBuf {
    let root = std::env::var_os("SIMURVAN_ROOT")
        .map(PathBuf::from)
        .unwrap_or_default();
    if root.as_os_str().is_empty() {
        PathBuf::from("/sys")
    } else {
        root.join("sys")
    }
}

/// `simurvan appearance get`: the choice, the theme showing now and the
/// pictures to offer, as JSON.
pub fn get() -> ExitCode {
    let choice = choice_file()
        .and_then(|p| read_choice(&p))
        .unwrap_or_default();
    let showing = theme_at(&choice, now_minutes()).to_owned();
    let got = Got {
        choice,
        showing,
        pictures: pictures(),
        own_pictures: own_pictures(),
        glass_here: glass_here(&sys_root()),
        corner: ROUNDING,
        accents: ACCENTS
            .iter()
            .map(|&(id, dark, light)| Accent { id, dark, light })
            .collect(),
    };
    match serde_json::to_string(&got) {
        Ok(s) => match crate::emit(&format!("{s}\n")) {
            Ok(()) => ExitCode::SUCCESS,
            Err(c) => c,
        },
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_FAILED)
        }
    }
}

/// What `set` changes; `None` keeps it.
#[derive(Debug, Default)]
pub struct Change {
    pub theme: Option<String>,
    pub by_hour: Option<bool>,
    pub day_from: Option<String>,
    pub night_from: Option<String>,
    pub accent: Option<String>,
    pub border: Option<u8>,
    pub gaps: Option<u8>,
    pub text: Option<String>,
    pub edge: Option<String>,
    pub wallpaper: Option<String>,
    pub glass: Option<bool>,
    pub rounded: Option<bool>,
}

/// The choice with the change on it, at `now` (minutes after midnight).
/// Choosing a theme other than the one showing at `now` (By hour's, when
/// it is on) lets go of the picture chosen before, so the new theme's own
/// picture (and its moving wallpaper) shows (ADR 0415); a picture chosen
/// in the same change is kept, and the theme showing chosen again keeps
/// the picture. The shell's `AppearanceLogic.changed` is the same rule.
pub fn changed(mut c: Choice, ch: Change, now: u32) -> Choice {
    if let Some(v) = ch.theme {
        let theme = simurvan_theme::canonical(&v).to_string();
        if theme != simurvan_theme::canonical(theme_at(&c, now)) {
            c.wallpaper = String::new();
        }
        c.theme = theme;
        // Choosing a theme is choosing it at every hour.
        c.by_hour = false;
    }
    if let Some(v) = ch.by_hour {
        c.by_hour = v;
    }
    if let Some(v) = ch.day_from {
        c.day_from = v;
    }
    if let Some(v) = ch.night_from {
        c.night_from = v;
    }
    if let Some(v) = ch.accent {
        c.accent = accent_name(&v).to_string();
    }
    if let Some(v) = ch.border {
        c.border = v;
    }
    if let Some(v) = ch.gaps {
        c.gaps = v;
    }
    if let Some(v) = ch.text {
        c.text = v;
    }
    if let Some(v) = ch.edge {
        c.edge = v;
    }
    if let Some(v) = ch.wallpaper {
        c.wallpaper = if v == "colour" { String::new() } else { v };
    }
    if let Some(v) = ch.glass {
        c.glass = v;
    }
    if let Some(v) = ch.rounded {
        c.rounded = v;
    }
    c
}

/// `simurvan appearance set`: check, keep, and apply.
pub fn set(ch: Change, apply_theme: &dyn Fn(&str, &Choice) -> ExitCode) -> ExitCode {
    let Some(path) = choice_file() else {
        eprintln!("error: no home to keep the appearance in");
        return ExitCode::from(EXIT_IO);
    };
    let old = read_choice(&path).unwrap_or_default();
    // The gaps and Glass live in the page's block of look.lua.
    let block_changed = ch.gaps.is_some() || ch.glass.is_some();
    let glass_off_asked = ch.glass == Some(false);
    // A theme chosen now must be wearable; a kept one is left as it is.
    let theme_chosen = ch.theme.is_some();
    let now = now_minutes();
    let new = changed(old.clone(), ch, now);
    let checked = if theme_chosen {
        check(&new)
    } else {
        check_record(&new)
    };
    if let Err(e) = checked {
        eprintln!("error: {e}");
        return ExitCode::from(EXIT_USAGE);
    }
    let text = match serde_json::to_string_pretty(&new) {
        Ok(t) => t + "\n",
        Err(e) => {
            eprintln!("error: {e}");
            return ExitCode::from(EXIT_FAILED);
        }
    };
    if let Err(e) = write_text(&path, &text) {
        eprintln!("error: could not write {}: {e}", path.display());
        return ExitCode::from(EXIT_IO);
    }
    if block_changed {
        if let Some(look) = config_dir().map(|d| d.join("look.lua")) {
            let file = std::fs::read_to_string(&look).unwrap_or_default();
            if let Err(e) = write_text(&look, &merge_block(&file, BEGIN, END, &block(&new))) {
                eprintln!("error: could not write {}: {e}", look.display());
                return ExitCode::from(EXIT_IO);
            }
        }
        // Now, too; without a desktop (a test, a TTY) the file is enough.
        let _ = hyprctl(&["eval", &live(&old, &new, glass_off_asked)]);
    }
    apply_theme(theme_at(&new, now), &new)
}

/// `simurvan appearance tick`: with By hour on, the theme for this minute.
/// `theme apply` writes nothing that is already as it should be.
pub fn tick(apply_theme: &dyn Fn(&str, &Choice) -> ExitCode) -> ExitCode {
    match choice_file().and_then(|p| read_choice(&p)) {
        Some(c) if c.by_hour => apply_theme(theme_at(&c, now_minutes()), &c),
        _ => ExitCode::SUCCESS,
    }
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::unwrap_used,
        reason = "a test fails loudly on a broken fixture"
    )]
    use super::*;

    /// Midday, a time for `changed` where By hour is off.
    const NOON: u32 = 12 * 60;

    /// ADR 0405: the wallpaper changer keeps one's own pictures apart from
    /// the themes': `own_pictures` is ~/Pictures/Wallpapers, then
    /// ~/Pictures, by name, each once, pictures only, never a theme's.
    #[test]
    fn own_pictures_are_the_home_pictures_only_wallpapers_first() {
        let home = tempfile::tempdir().unwrap();
        let h = home.path();
        std::fs::create_dir_all(h.join("Pictures/Wallpapers")).unwrap();
        for f in [
            "Pictures/b.jpg",
            "Pictures/a.PNG",
            "Pictures/notes.txt",
            "Pictures/Wallpapers/z.webp",
        ] {
            std::fs::write(h.join(f), b"x").unwrap();
        }
        let got = own_pictures_in(h);
        let want: Vec<String> = [
            "Pictures/Wallpapers/z.webp",
            "Pictures/a.PNG",
            "Pictures/b.jpg",
        ]
        .iter()
        .map(|f| h.join(f).display().to_string())
        .collect();
        assert_eq!(got, want);
        assert_eq!(own_pictures_in(&h.join("nobody")), Vec::<String>::new());
    }

    #[test]
    fn every_accent_reads_on_every_builtin_theme() {
        for name in THEMES {
            let t = simurvan_theme::builtin(name).unwrap().unwrap();
            for (id, _, _) in ACCENTS {
                let c = Choice {
                    accent: id.into(),
                    ..Choice::default()
                };
                let issues = dress(t.clone(), &c).check();
                assert!(issues.is_empty(), "{name} + {id}: {issues:?}");
            }
        }
    }

    #[test]
    fn a_preset_accent_reads_on_a_light_theme_of_ones_own() {
        // Regression (TH-1, ADR 0378): a pale cream light theme that passes
        // the check, worn with Saffron, had the accent at 2.93:1 on raised.
        let own = Theme::from_toml_str(
            "name = \"cream\"\ndisplay_name = \"Cream\"\n[seed]\nbase = \"#D8D2C4\"\ntext = \"#202020\"\naccent = \"#7A3A00\"\nmode = \"light\"\n",
        )
        .unwrap();
        assert!(own.check().is_empty(), "{:?}", own.check());
        let c = Choice {
            accent: "saffron".into(),
            ..Choice::default()
        };
        let d = dress(own.clone(), &c);
        assert!(d.check().is_empty(), "{:?}", d.check());
        for g in [d.colors.base, d.colors.surface, d.colors.raised] {
            assert!(d.colors.accent.contrast(g) >= simurvan_theme::MIN_TEXT_CONTRAST);
        }
        // Lightness alone moved: the preset's hue is kept, darker.
        let (was, now) = (
            simurvan_theme::seed::to_oklch(rgb("#8A6414").unwrap()),
            simurvan_theme::seed::to_oklch(d.colors.accent),
        );
        assert!(
            now.l < was.l && (now.h - was.h).abs() < 6.0,
            "{was:?} {now:?}"
        );
        assert_eq!(d.colors.base, own.colors.base);
    }

    #[test]
    fn every_accent_reads_on_every_builtin_theme_under_glass() {
        for name in THEMES {
            let t = simurvan_theme::builtin(name).unwrap().unwrap();
            for id in std::iter::once("theme").chain(ACCENTS.iter().map(|a| a.0)) {
                let c = Choice {
                    accent: id.into(),
                    glass: true,
                    ..Choice::default()
                };
                let d = dress(t.clone(), &c);
                assert!(d.glass);
                let issues = d.check();
                assert!(issues.is_empty(), "{name} + {id} + Glass: {issues:?}");
            }
        }
    }

    #[test]
    fn a_builtin_with_a_preset_and_no_glass_is_worn_as_it_was() {
        // The presets were chosen to read on every built-in: settling
        // moves none of them.
        for name in THEMES {
            let t = simurvan_theme::builtin(name).unwrap().unwrap();
            for (id, dark, light) in ACCENTS {
                let c = Choice {
                    accent: id.into(),
                    ..Choice::default()
                };
                let want = rgb(if t.variant == Variant::Light {
                    light
                } else {
                    dark
                })
                .unwrap();
                assert_eq!(dress(t.clone(), &c).colors.accent, want, "{name} + {id}");
            }
        }
    }

    #[test]
    fn dress_sets_the_accent_and_the_window_border_only() {
        let t = simurvan_theme::builtin("porcelain").unwrap().unwrap();
        let c = Choice {
            accent: "pomegranate".into(),
            border: 3,
            ..Choice::default()
        };
        let d = dress(t.clone(), &c);
        assert_eq!(d.colors.accent, rgb("#B23A2E").unwrap());
        assert_eq!(d.shape.window_border, 3);
        assert_eq!(d.colors.base, t.colors.base);
        assert_eq!(d.shape.window_rounding, 0, "square stays square");
        // The theme's own accent: untouched.
        let own = dress(t.clone(), &Choice::default());
        assert_eq!(own.colors.accent, t.colors.accent);
    }

    #[test]
    fn by_hour_is_porcelain_by_day_and_night_by_night() {
        let c = Choice {
            by_hour: true,
            ..Choice::default()
        };
        assert_eq!(theme_at(&c, 6 * 60 + 59), "night");
        assert_eq!(theme_at(&c, 7 * 60), "porcelain");
        assert_eq!(theme_at(&c, 18 * 60 + 59), "porcelain");
        assert_eq!(theme_at(&c, 19 * 60), "night");
        // Day across midnight (a night worker).
        let late = Choice {
            by_hour: true,
            day_from: "22:00".into(),
            night_from: "06:00".into(),
            ..Choice::default()
        };
        assert_eq!(theme_at(&late, 23 * 60), "porcelain");
        assert_eq!(theme_at(&late, 12 * 60), "night");
        // Off: the chosen theme at every hour.
        let off = Choice {
            theme: "lapis".into(),
            ..Choice::default()
        };
        assert_eq!(theme_at(&off, 3 * 60), "lapis");
    }

    #[test]
    fn a_themes_earlier_name_reads_and_sets_as_its_name_now() {
        // ADR 0231: an appearance.json written before the rename.
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("appearance.json");
        let c = Choice {
            theme: "shab".into(),
            ..Choice::default()
        };
        std::fs::write(&f, serde_json::to_string(&c).unwrap()).unwrap();
        assert_eq!(read_choice(&f).map(|c| c.theme), Some("night".to_string()));
        let n = changed(
            Choice::default(),
            Change {
                theme: Some("lajvard".into()),
                ..Change::default()
            },
            NOON,
        );
        assert_eq!(n.theme, "lapis");
        assert!(check(&n).is_ok());
    }

    #[test]
    fn choosing_a_theme_turns_by_hour_off() {
        let c = Choice {
            by_hour: true,
            ..Choice::default()
        };
        let n = changed(
            c,
            Change {
                theme: Some("lapis".into()),
                ..Change::default()
            },
            NOON,
        );
        assert!(!n.by_hour);
        assert_eq!(n.theme, "lapis");
    }

    /// ADR 0415: choosing another theme lets go of the picture chosen
    /// before, so the new theme's own picture (and its moving wallpaper)
    /// shows; the same theme again, or a picture chosen with the theme,
    /// keeps the picture.
    #[test]
    fn choosing_another_theme_lets_go_of_the_picture() {
        let forest = "/home/s/.config/simurvan/themes/gruvbox/wallpapers/1-forest.jpg";
        let snow = "/home/s/.config/simurvan/themes/tokyo-night/wallpapers/3-snow-gate.jpg";
        let kept = Choice {
            theme: "gruvbox".into(),
            wallpaper: forest.into(),
            ..Choice::default()
        };
        let theme = |t: &str| Change {
            theme: Some(t.into()),
            ..Change::default()
        };
        assert_eq!(
            changed(kept.clone(), theme("tokyo-night"), NOON).wallpaper,
            ""
        );
        let mine = Choice {
            wallpaper: "/home/s/Pictures/dune.webp".into(),
            ..kept.clone()
        };
        assert_eq!(changed(mine, theme("tokyo-night"), NOON).wallpaper, "");
        assert_eq!(
            changed(kept.clone(), theme("gruvbox"), NOON).wallpaper,
            forest
        );
        let both = Change {
            theme: Some("tokyo-night".into()),
            wallpaper: Some(snow.into()),
            ..Change::default()
        };
        assert_eq!(changed(kept.clone(), both, NOON).wallpaper, snow);
        let accent = Change {
            accent: Some("teal".into()),
            ..Change::default()
        };
        assert_eq!(changed(kept.clone(), accent, NOON).wallpaper, forest);
        // An earlier name of the same theme is the same theme.
        let night = Choice {
            theme: "night".into(),
            wallpaper: forest.into(),
            ..Choice::default()
        };
        assert_eq!(changed(night, theme("shab"), NOON).wallpaper, forest);
    }

    /// ADR 0415 (Greptile on #509): with By hour on, the theme a choice
    /// is switched from is the one showing (Night at night), not the one
    /// saved: choosing Sunset at night lets go of the picture, choosing
    /// Night at night keeps it, as the Themes room showed while trying.
    #[test]
    fn with_by_hour_on_the_theme_switched_from_is_the_one_showing() {
        let mine = "/home/s/Pictures/dune.webp";
        let by_hour = Choice {
            theme: "sunset".into(),
            by_hour: true,
            wallpaper: mine.into(),
            ..Choice::default()
        };
        let theme = |t: &str| Change {
            theme: Some(t.into()),
            ..Change::default()
        };
        let night = 23 * 60;
        assert_eq!(theme_at(&by_hour, night), "night");
        assert_eq!(
            changed(by_hour.clone(), theme("sunset"), night).wallpaper,
            ""
        );
        assert_eq!(
            changed(by_hour.clone(), theme("night"), night).wallpaper,
            mine
        );
        assert_eq!(changed(by_hour, theme("porcelain"), NOON).wallpaper, mine);
    }

    #[test]
    fn check_refuses_what_the_page_never_offers() {
        let ok = Choice::default();
        assert!(check(&ok).is_ok());
        let bad = [
            Choice {
                theme: "neon".into(),
                ..ok.clone()
            },
            Choice {
                accent: "#ff00ff".into(),
                ..ok.clone()
            },
            Choice {
                border: 0,
                ..ok.clone()
            },
            Choice {
                border: 4,
                ..ok.clone()
            },
            Choice {
                gaps: 5,
                ..ok.clone()
            },
            Choice {
                text: "huge".into(),
                ..ok.clone()
            },
            Choice {
                edge: "glow".into(),
                ..ok.clone()
            },
            Choice {
                day_from: "7:00".into(),
                ..ok.clone()
            },
            Choice {
                night_from: "07:00".into(),
                ..ok.clone()
            },
            Choice {
                wallpaper: "Pictures/a.png".into(),
                ..ok.clone()
            },
        ];
        for b in bad {
            assert!(check(&b).is_err(), "{b:?}");
        }
    }

    #[test]
    fn gaps_rule_matches_the_system_default_and_zero_is_zero() {
        let six = Choice::default();
        assert_eq!(
            rule(&six),
            "hl.config({ general = { gaps_in = 6, gaps_out = 14 } })"
        );
        let none = Choice { gaps: 0, ..six };
        assert_eq!(
            rule(&none),
            "hl.config({ general = { gaps_in = 0, gaps_out = 0 } })"
        );
    }

    #[test]
    fn the_block_is_the_pages_alone_in_look_lua() {
        let mine = "-- my own line\nhl.config({ decoration = { dim_inactive = true } })";
        let once = merge_block(mine, BEGIN, END, "A");
        let twice = merge_block(&once, BEGIN, END, "B");
        assert_eq!(twice, format!("{mine}\n\n{BEGIN}\nB\n{END}\n"));
    }

    #[test]
    fn a_broken_file_is_the_default_never_an_error() {
        let dir = std::env::temp_dir().join(format!("simurvan-app-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("appearance.json");
        std::fs::write(&p, "{ not json").unwrap();
        assert_eq!(read_choice(&p), None);
        std::fs::write(&p, "{\"gaps\": 5}").unwrap();
        assert_eq!(read_choice(&p), None, "a value the page never offers");
        std::fs::write(&p, "{\"accent\": \"teal\"}").unwrap();
        assert_eq!(read_choice(&p).unwrap().accent, "teal");
        // ADR 0232: an accent's earlier name reads as its name now.
        for (old, new) in ACCENT_RENAMED {
            std::fs::write(&p, format!("{{\"accent\": \"{old}\"}}")).unwrap();
            assert_eq!(read_choice(&p).unwrap().accent, new);
            let n = changed(
                Choice::default(),
                Change {
                    accent: Some(old.into()),
                    ..Change::default()
                },
                NOON,
            );
            assert_eq!(n.accent, new);
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_edge_is_a_hairline_until_chosen_and_an_old_file_still_reads() {
        assert_eq!(Choice::default().edge, "hairline");
        // A file written before the edge knob (ADR 0249) reads as a hairline.
        let old: Choice = serde_json::from_str(r#"{"theme":"night","border":3}"#).unwrap();
        assert_eq!(old.edge, "hairline");
        assert!(check(&old).is_ok());
        let n = changed(
            old,
            Change {
                edge: Some("window".into()),
                ..Change::default()
            },
            NOON,
        );
        assert_eq!(n.edge, "window");
        assert_eq!(n.border, 3, "the edge leaves the windows' border alone");
        assert!(check(&n).is_ok());
    }

    #[test]
    fn glass_and_rounded_are_off_until_chosen_and_an_old_file_still_reads() {
        let d = Choice::default();
        assert!(!d.glass && !d.rounded);
        // A file written before the two switches (ADR 0371) reads as off.
        let old: Choice = serde_json::from_str(r#"{"theme":"night","edge":"window"}"#).unwrap();
        assert!(!old.glass && !old.rounded);
        assert!(check(&old).is_ok());
        let n = changed(
            old,
            Change {
                glass: Some(true),
                rounded: Some(true),
                ..Change::default()
            },
            NOON,
        );
        assert!(n.glass && n.rounded);
        assert_eq!(n.edge, "window", "the switches leave the rest alone");
        let back = changed(
            n,
            Change {
                glass: Some(false),
                ..Change::default()
            },
            NOON,
        );
        assert!(!back.glass && back.rounded);
    }

    #[test]
    fn rounded_corners_round_the_windows_and_off_keeps_the_themes_own() {
        let t = simurvan_theme::builtin("night").unwrap().unwrap();
        let on = Choice {
            rounded: true,
            ..Choice::default()
        };
        assert_eq!(dress(t.clone(), &on).shape.window_rounding, ROUNDING);
        let issues = dress(t.clone(), &on).check();
        assert!(issues.is_empty(), "{issues:?}");
        // Off: a theme's own corners stay, square or not.
        let mut own = t.clone();
        own.shape.window_rounding = 6;
        assert_eq!(dress(own, &Choice::default()).shape.window_rounding, 6);
        assert_eq!(dress(t, &Choice::default()).shape.window_rounding, 0);
        // The whole shell with it: its surfaces and the controls inside.
        let d = dress(simurvan_theme::builtin("porcelain").unwrap().unwrap(), &on);
        assert_eq!(d.shape.radius_window, ROUNDING);
        assert_eq!(d.shape.radius_control, ROUNDING_CONTROL);
        let flat = dress(
            simurvan_theme::builtin("porcelain").unwrap().unwrap(),
            &Choice::default(),
        );
        assert_eq!(
            (flat.shape.radius_window, flat.shape.radius_control),
            (0, 0)
        );
    }

    #[test]
    fn glass_blurs_only_where_the_gpu_draws_and_off_puts_every_value_back() {
        let on = glass_rule(&Choice {
            glass: true,
            ..Choice::default()
        });
        assert!(on.contains("blur = { enabled = true"));
        assert!(
            on.contains("active_opacity = 0.97, inactive_opacity = 0.9,"),
            "the theme crate's opacities: {on}"
        );
        assert!(on.contains("gpu.light ~= false and gpu.software_cards()"));
        assert!(
            on.contains("enabled = true })"),
            "the shell's layers blur: {on}"
        );
        assert!(on.contains(GLASS_LAYERS));
        assert!(on.contains("opaque = true, enabled = true"));
        let off = glass_rule(&Choice::default());
        assert!(
            off.contains(
                "active_opacity = 1.0, inactive_opacity = 1.0, blur = { enabled = false }"
            )
        );
        assert!(off.contains("blur = true, ignore_alpha = 0.4, enabled = false"));
        assert!(off.contains("opaque = true, enabled = false"));
        assert!(!off.contains("software_cards"));
    }

    #[test]
    fn the_block_holds_the_gaps_then_glass_and_a_second_write_replaces_it() {
        let a = Choice {
            glass: true,
            gaps: 12,
            ..Choice::default()
        };
        let b = block(&a);
        assert!(b.starts_with(&rule(&a)));
        assert!(b.ends_with(&glass_rule(&a)));
        let once = merge_block("-- mine", BEGIN, END, &b);
        let twice = merge_block(&once, BEGIN, END, &block(&Choice::default()));
        assert_eq!(twice.matches(BEGIN).count(), 1);
        assert!(twice.starts_with("-- mine\n"));
        assert!(
            !twice.contains("blur"),
            "Glass off speaks for nothing: {twice}"
        );
    }

    #[test]
    fn the_gaps_alone_never_touch_blur_or_opacity() {
        // Regression: a gaps-only change turned the user's own blur off.
        let gaps = Choice {
            gaps: 8,
            ..Choice::default()
        };
        assert_eq!(block(&gaps), rule(&gaps));
        assert_eq!(live(&Choice::default(), &gaps, false), rule(&gaps));
        assert_eq!(live(&gaps, &gaps, false), rule(&gaps));
        // Only Glass turned off takes its values back, once and live.
        let on = Choice {
            glass: true,
            ..gaps.clone()
        };
        let back = live(&on, &gaps, false);
        assert!(back.contains("blur = { enabled = false }"));
        assert!(back.contains("opaque = true, enabled = false"));
        assert!(!block(&gaps).contains("opacity"));
    }

    #[test]
    fn glass_off_asked_again_takes_it_back_even_when_the_file_says_off() {
        // Regression: a retry of `--glass off` after a failed look.lua
        // write found the saved choice already off and sent nothing.
        let off = Choice::default();
        let back = live(&off, &off, true);
        assert!(back.contains("blur = { enabled = false }"));
        assert!(back.contains("opaque = true, enabled = false"));
        // Turning it on is never a take-back.
        let on = Choice {
            glass: true,
            ..Choice::default()
        };
        assert!(live(&off, &on, false).contains("blur = { enabled = true"));
    }

    #[test]
    fn glass_is_offered_where_a_card_draws_with_its_gpu() {
        let card = |d: &Path, name: &str, driver: &str| {
            let dev = d.join("class/drm").join(name).join("device");
            std::fs::create_dir_all(&dev).unwrap();
            std::os::unix::fs::symlink(
                format!("../../../bus/pci/drivers/{driver}"),
                dev.join("driver"),
            )
            .unwrap();
        };
        let none = tempfile::tempdir().unwrap();
        assert!(
            glass_here(none.path()),
            "no card found: not taken for software"
        );
        let soft = tempfile::tempdir().unwrap();
        card(soft.path(), "card0", "bochs-drm");
        assert!(!glass_here(soft.path()));
        let gpu = tempfile::tempdir().unwrap();
        card(gpu.path(), "card0", "simple-framebuffer");
        card(gpu.path(), "card1", "i915");
        assert!(glass_here(gpu.path()));
    }
}
