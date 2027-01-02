//! Theme model and accessibility checks.
//!
//! A theme is a folder (ADR 0283): `theme.toml` (ADR 0381, the contract
//! in docs/THEME-SPEC.md; `colors.toml` and `theme.json` from before still
//! read) of semantic color tokens and shape values, its pictures in
//! `wallpapers/`, and nothing that runs.
//! Components never use raw colors; they use tokens (`text`, `accent`, ...),
//! so every theme works everywhere. A theme may give only a few seeds and
//! have the rest grown from them ([`seed`]). [`Theme::check`] enforces that
//! every text token reaches WCAG AA contrast on every background token.

use serde::{Deserialize, Serialize};
use std::fmt;
use std::path::{Path, PathBuf};
use std::str::FromStr;

pub mod apps;
pub mod background;
pub mod generate;
pub mod greeter_accent;
pub mod import;
pub mod install;
pub mod manifest;
pub mod motion;
pub mod nvim;
pub mod readability;
pub mod render;
pub mod safe;
pub mod seed;
pub mod spec;
pub mod still;

use render::Target;

/// Themes shipped with Simurvan, embedded at build time: each one's
/// `themes/<name>/theme.toml` (ADR 0400). Each built-in theme is a folder
/// laid out as one's own is (`theme.toml`, `wallpapers/`, its films and
/// `override/`), installed whole as `/usr/share/simurvan/themes/<name>/`;
/// the copy embedded here is what is worn when that folder cannot be
/// read, so a broken install never costs the desktop its colours.
pub const BUILTIN: [(&str, &str); 10] = [
    ("calm", include_str!("../../../themes/calm/theme.toml")),
    ("valley", include_str!("../../../themes/valley/theme.toml")),
    (
        "porcelain",
        include_str!("../../../themes/porcelain/theme.toml"),
    ),
    (
        "sunrise",
        include_str!("../../../themes/sunrise/theme.toml"),
    ),
    ("lapis", include_str!("../../../themes/lapis/theme.toml")),
    ("soar", include_str!("../../../themes/soar/theme.toml")),
    ("dawn", include_str!("../../../themes/dawn/theme.toml")),
    ("night", include_str!("../../../themes/night/theme.toml")),
    ("sunset", include_str!("../../../themes/sunset/theme.toml")),
    ("lagoon", include_str!("../../../themes/lagoon/theme.toml")),
];

/// The built-in themes in the order the Themes room and the Appearance
/// page offer them (a test holds it to [`BUILTIN`]).
pub const ROOM_ORDER: [&str; 10] = [
    "night",
    "porcelain",
    "lapis",
    "soar",
    "calm",
    "sunrise",
    "lagoon",
    "valley",
    "dawn",
    "sunset",
];

/// The pictures in each built-in theme's `wallpapers/`, in their order
/// (ADR 0283); a test holds this to the folders. The package installs
/// them in the theme's own folder,
/// `/usr/share/simurvan/themes/<name>/wallpapers/<n>-<stem>.jpg`
/// (ADR 0400), the path the shell and the lock screen are given.
pub const BUILTIN_PICTURES: [(&str, &[&str]); 10] = [
    ("calm", &["1-calm.jpg"]),
    ("valley", &["1-valley.jpg"]),
    ("porcelain", &[]),
    ("sunrise", &["1-sunrise.jpg"]),
    ("lapis", &[]),
    ("soar", &["1-soar.jpg"]),
    ("dawn", &["1-dawn.jpg"]),
    ("night", &[]),
    ("sunset", &["1-sunset.jpg"]),
    ("lagoon", &["1-lagoon.jpg"]),
];

/// The file a theme folder held before `theme.toml` (ADR 0283); still
/// read as it always was (ADR 0381).
pub const COLORS_FILE: &str = "colors.toml";

/// The one file a theme is written in (ADR 0381), docs/THEME-SPEC.md.
pub use spec::THEME_FILE;

/// WCAG 2.x AA minimum for normal text.
pub const MIN_TEXT_CONTRAST: f64 = 4.5;

/// WCAG 2.x 1.4.11 minimum for what is seen but is not text (ADR 0378):
/// the focused window's border against the base.
pub const MIN_NON_TEXT_CONTRAST: f64 = 3.0;

/// Glass (ADR 0371, 0378): how opaque the shell's surfaces are (the bar,
/// the menu, the panels, the notices) on a dark theme...
pub const GLASS_SHELL_DARK: f64 = 0.85;
/// ...and on a light one.
pub const GLASS_SHELL_LIGHT: f64 = 0.93;
/// Glass: the focused application window...
pub const GLASS_WINDOW_ACTIVE: f64 = 0.97;
/// ...and the others.
pub const GLASS_WINDOW_INACTIVE: f64 = 0.9;

/// How opaque the shell's surfaces are under Glass on a theme of `v`.
pub fn glass_opacity(v: Variant) -> f64 {
    match v {
        Variant::Dark => GLASS_SHELL_DARK,
        Variant::Light => GLASS_SHELL_LIGHT,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Rgb(pub u8, pub u8, pub u8);

impl FromStr for Rgb {
    type Err = String;
    fn from_str(s: &str) -> Result<Self, Self::Err> {
        let hex = s
            .strip_prefix('#')
            .ok_or_else(|| format!("`{s}` must start with #"))?;
        if hex.len() != 6 || !hex.chars().all(|c| c.is_ascii_hexdigit()) {
            return Err(format!("`{s}` must be #RRGGBB"));
        }
        let byte = |i: usize| u8::from_str_radix(&hex[i..i + 2], 16).map_err(|e| e.to_string());
        Ok(Self(byte(0)?, byte(2)?, byte(4)?))
    }
}

impl fmt::Display for Rgb {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "#{:02X}{:02X}{:02X}", self.0, self.1, self.2)
    }
}

impl<'de> Deserialize<'de> for Rgb {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        let s = String::deserialize(d)?;
        s.parse().map_err(serde::de::Error::custom)
    }
}

impl Serialize for Rgb {
    fn serialize<S: serde::Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        s.serialize_str(&self.to_string())
    }
}

impl Rgb {
    /// This colour drawn at `alpha` over `back`, as the compositor blends
    /// it (in sRGB, rounded to a byte).
    #[must_use]
    pub fn over(self, back: Self, alpha: f64) -> Self {
        let m = |x: u8, y: u8| {
            let v = f64::from(x) * alpha + f64::from(y) * (1.0 - alpha);
            // In 0..=255 after the clamp; the cast cannot truncate.
            #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
            let b = v.round().clamp(0.0, 255.0) as u8;
            b
        };
        Self(m(self.0, back.0), m(self.1, back.1), m(self.2, back.2))
    }

    /// `RRGGBB` without the leading `#`, as most config formats want.
    pub fn hex(self) -> String {
        format!("{:02X}{:02X}{:02X}", self.0, self.1, self.2)
    }

    /// Relative luminance per WCAG 2.x.
    pub fn luminance(self) -> f64 {
        let ch = |v: u8| {
            let c = f64::from(v) / 255.0;
            if c <= 0.039_28 {
                c / 12.92
            } else {
                ((c + 0.055) / 1.055).powf(2.4)
            }
        };
        0.2126 * ch(self.0) + 0.7152 * ch(self.1) + 0.0722 * ch(self.2)
    }

    /// Contrast ratio between two colors, 1.0..=21.0.
    pub fn contrast(self, other: Self) -> f64 {
        let (a, b) = (self.luminance(), other.luminance());
        let (hi, lo) = if a > b { (a, b) } else { (b, a) };
        (hi + 0.05) / (lo + 0.05)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, PartialOrd, Ord)]
#[serde(rename_all = "lowercase")]
pub enum Variant {
    Light,
    Dark,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Shadow {
    None,
    Soft,
    Deep,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Colors {
    pub base: Rgb,
    pub surface: Rgb,
    pub raised: Rgb,
    pub border: Rgb,
    pub text: Rgb,
    pub subtext: Rgb,
    pub muted: Rgb,
    pub accent: Rgb,
    pub accent_soft: Rgb,
    pub turquoise: Rgb,
    pub success: Rgb,
    pub warning: Rgb,
    pub danger: Rgb,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Shape {
    /// Corners of the shell's surfaces (panels, the bar, the launcher).
    pub radius_window: u8,
    /// Corners of controls inside them; never larger than `radius_window`.
    pub radius_control: u8,
    /// Hairlines of the shell's surfaces.
    pub border_width: u8,
    pub shadow: Shadow,
    /// Corners of application windows (Hyprland `rounding`), apart from
    /// the shell's own (ADR 0185). Square unless a theme says otherwise.
    #[serde(default = "default_window_rounding")]
    pub window_rounding: u8,
    /// Width of the border around application windows (Hyprland
    /// `border_size`), apart from the shell's hairlines (ADR 0185).
    #[serde(default = "default_window_border")]
    pub window_border: u8,
}

impl Default for Shape {
    /// Simurvan's shape: square, a 1 px hairline, a deep shadow, as every
    /// built-in dark theme has it; a theme may leave `[shape]` out.
    fn default() -> Self {
        Self {
            radius_window: 0,
            radius_control: 0,
            border_width: 1,
            shadow: Shadow::Deep,
            window_rounding: DEFAULT_WINDOW_ROUNDING,
            window_border: DEFAULT_WINDOW_BORDER,
        }
    }
}

/// Application windows are square by default (ADR 0185).
pub const DEFAULT_WINDOW_ROUNDING: u8 = 0;
/// Application windows carry a 2 px border by default (ADR 0185).
pub const DEFAULT_WINDOW_BORDER: u8 = 2;

fn default_window_rounding() -> u8 {
    DEFAULT_WINDOW_ROUNDING
}

fn default_window_border() -> u8 {
    DEFAULT_WINDOW_BORDER
}

/// The 16 ANSI colors terminals use.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Terminal {
    pub ansi: [Rgb; 16],
}

/// ANSI indexes that carry meaning as text and must stay readable.
pub const ANSI_TEXT_INDEXES: [usize; 13] = [1, 2, 3, 4, 5, 6, 8, 9, 10, 11, 12, 13, 14];

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(try_from = "RawTheme")]
pub struct Theme {
    pub name: String,
    pub display_name: String,
    pub variant: Variant,
    /// A few words on the theme's look (ADR 0251), shown under its name
    /// in the Themes room: "Ember dusk, coral".
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    /// A picture named in the theme's file (ADR 0231, 0252): a plain
    /// `.jpg`, `.png` or `.webp` name (ADR 0421) beside the file, else
    /// among the pictures Simurvan installs. Used when the theme's folder has no `wallpapers/`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wallpaper: Option<String>,
    pub colors: Colors,
    pub shape: Shape,
    pub terminal: Terminal,
    /// The seeds the theme grew from, when it has them (ADR 0283).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub seed: Option<seed::Seed>,
    /// Where a person's own theme was read from (ADR 0252, 0283): its
    /// folder, or the folder holding its single file; `None` for a
    /// built-in theme. A picture it names is looked for there first.
    #[serde(skip)]
    pub dir: Option<PathBuf>,
    /// The theme's pictures as full paths, its own first (ADR 0283): its
    /// folder's `wallpapers/` in order.
    #[serde(skip)]
    pub pictures: Vec<String>,
    /// The folder's preview (`preview.png`, `.jpg`, `.jpeg` or `.webp`,
    /// ADR 0404), a full path, when it has one.
    #[serde(skip)]
    pub preview: Option<String>,
    /// Files from the folder's `override/` (ADR 0283), each the whole
    /// text for one data-only app; rendered as they are.
    #[serde(skip)]
    pub overrides: Vec<(Target, String)>,
    /// The file a person's own theme was read from: its folder's
    /// `colors.toml`, or its single `<name>.toml`.
    #[serde(skip)]
    pub source: Option<PathBuf>,
    /// The `theme.json` it was read from, when it was (ADR 0354); for a
    /// `theme.toml` with `[background]` or `[motion]`, those tables.
    #[serde(skip)]
    pub manifest: Option<Box<manifest::Manifest>>,
    /// Worn under Glass (ADR 0378): the surfaces see-through, so every
    /// word is checked on them over white and over black as well.
    #[serde(skip)]
    pub glass: bool,
    /// What a `theme.toml` wrote (ADR 0381): which colours are the
    /// author's, kept exactly, and which were grown.
    #[serde(skip)]
    pub spec: Option<Box<spec::Spec>>,
}

/// A theme's file as it is written: any role may be missing when `[seed]`
/// is there to grow it (ADR 0283).
#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct RawTheme {
    name: String,
    display_name: String,
    #[serde(default)]
    variant: Option<Variant>,
    #[serde(default)]
    description: Option<String>,
    #[serde(default)]
    wallpaper: Option<String>,
    #[serde(default)]
    seed: Option<seed::Seed>,
    #[serde(default)]
    colors: seed::PartialColors,
    #[serde(default)]
    shape: Option<Shape>,
    #[serde(default)]
    terminal: Option<Terminal>,
}

impl TryFrom<RawTheme> for Theme {
    type Error = String;

    fn try_from(r: RawTheme) -> Result<Self, String> {
        // Every string is data (ADR 0283): refused here, before anything
        // can render it, whatever command reads the theme.
        if !safe::name_ok(&r.name) {
            return Err(format!(
                "name `{}` must be a lowercase letter, then lowercase letters, digits or dashes (at most 32)",
                r.name.escape_debug()
            ));
        }
        safe::words_ok(&r.display_name, safe::MAX_DISPLAY_NAME)
            .map_err(|why| format!("display_name {why}"))?;
        if let Some(d) = &r.description {
            safe::words_ok(d, safe::MAX_DESCRIPTION).map_err(|why| format!("description {why}"))?;
        }
        if let Some(w) = &r.wallpaper
            && !safe::wallpaper_key_ok(w)
        {
            return Err(format!(
                "wallpaper `{}` must be a plain .jpg, .png or .webp file name, beside the theme's file or a built-in theme's picture (such as valley.jpg)",
                w.escape_debug()
            ));
        }
        let ansi_given = r.terminal.is_some();
        let (variant, colors, terminal) = if let Some(s) = &r.seed {
            if r.variant.is_some_and(|v| v != s.mode) {
                return Err("variant and [seed] mode differ; keep one".into());
            }
            let colors = seed::colors(s, &r.colors);
            let terminal = r
                .terminal
                .unwrap_or_else(|| seed::terminal(&colors, s.mode));
            (s.mode, colors, terminal)
        } else {
            let colors = r.colors.complete().ok_or_else(|| {
                format!(
                    "[colors] is missing {}; give every role, or a [seed] to grow them from (docs/THEMES.md)",
                    r.colors.missing().join(", ")
                )
            })?;
            let variant = r
                .variant
                .ok_or("missing `variant` (dark or light), or a [seed] with its mode")?;
            let terminal = r
                .terminal
                .ok_or("missing [terminal] ansi, or a [seed] to grow it from")?;
            (variant, colors, terminal)
        };
        let mut t = Self {
            name: r.name,
            display_name: r.display_name,
            variant,
            description: r.description,
            wallpaper: r.wallpaper,
            colors,
            shape: r.shape.unwrap_or_default(),
            terminal,
            seed: r.seed,
            dir: None,
            pictures: Vec::new(),
            preview: None,
            overrides: Vec::new(),
            source: None,
            manifest: None,
            glass: false,
            spec: None,
        };
        if t.seed.is_some() {
            settle(&mut t, fixed_of(&r.colors), !ansi_given, !ansi_given, false);
        }
        Ok(t)
    }
}

/// The grounds words are read on, by name: base, surface and raised and,
/// under Glass (ADR 0378), each of them see-through over white and over
/// black, the worst a window or a picture behind can be. The opacity is
/// the lowest anything wears under Glass: the shell's surfaces, or an
/// unfocused window, whichever is lower; a blur only evens out what is
/// behind, so it is never worse than this. The third field says whether
/// the ground is the colour itself (`true`), which an application window
/// also draws, words and all, see-through under Glass ([`drawn_contrast`]).
pub fn grounds(t: &Theme) -> Vec<(String, Rgb, bool)> {
    let c = &t.colors;
    let opaque = [
        ("base", c.base),
        ("surface", c.surface),
        ("raised", c.raised),
    ];
    let mut out: Vec<(String, Rgb, bool)> = opaque
        .iter()
        .map(|(n, g)| ((*n).to_owned(), *g, true))
        .collect();
    if t.glass {
        let alpha = glass_opacity(t.variant).min(GLASS_WINDOW_INACTIVE);
        for (n, g) in opaque {
            for (bn, back) in [("white", Rgb(255, 255, 255)), ("black", Rgb(0, 0, 0))] {
                out.push((
                    format!("{n} under Glass over {bn}"),
                    g.over(back, alpha),
                    false,
                ));
            }
        }
    }
    out
}

/// How `words` on `ground` read as an application window draws them
/// (ADR 0378): as they are and, under Glass, the whole window (the words
/// and their ground alike) at an unfocused window's opacity over white and
/// over black; the worst of these. The shell's surfaces are see-through
/// under words drawn whole, which [`grounds`] covers; a window is
/// see-through words and all, so both colours are blended here.
pub fn drawn_contrast(t: &Theme, words: Rgb, ground: Rgb) -> f64 {
    let mut r = words.contrast(ground);
    if t.glass {
        for back in [Rgb(255, 255, 255), Rgb(0, 0, 0)] {
            let a = GLASS_WINDOW_INACTIVE;
            r = r.min(words.over(back, a).contrast(ground.over(back, a)));
        }
    }
    r
}

/// Every pair `simurvan theme check` holds to 4.5:1, as (words, ground,
/// whether it is also drawn in a window, see [`drawn_contrast`]), in
/// [`readability::pairs`]' order (ADR 0381).
fn contrast_pairs(t: &Theme) -> Vec<(Rgb, Rgb, bool)> {
    readability::pairs(t)
        .into_iter()
        .map(|p| (p.fg, p.bg, p.window))
        .collect()
}

/// A pair's contrast as it is drawn: in a window, or whole on a ground
/// already made see-through.
fn pair_contrast(t: &Theme, f: Rgb, b: Rgb, window: bool) -> f64 {
    if window {
        drawn_contrast(t, f, b)
    } else {
        f.contrast(b)
    }
}

/// Which roles a theme's file wrote, in [`roles_mut`]' order, the base
/// always: those never move when it is settled (ADR 0283, 0381).
pub(crate) fn fixed_of(given: &seed::PartialColors) -> [bool; 13] {
    [
        true,
        given.surface.is_some(),
        given.raised.is_some(),
        given.border.is_some(),
        given.text.is_some(),
        given.subtext.is_some(),
        given.muted.is_some(),
        given.accent.is_some(),
        given.accent_soft.is_some(),
        given.turquoise.is_some(),
        given.success.is_some(),
        given.warning.is_some(),
        given.danger.is_some(),
    ]
}

/// One colour a theme grown from seeds may still move (ADR 0283).
#[derive(Clone, Copy, PartialEq)]
enum Slot {
    Role(usize),
    Ansi(usize),
}

fn roles_mut(c: &mut Colors) -> [&mut Rgb; 13] {
    [
        &mut c.base,
        &mut c.surface,
        &mut c.raised,
        &mut c.border,
        &mut c.text,
        &mut c.subtext,
        &mut c.muted,
        &mut c.accent,
        &mut c.accent_soft,
        &mut c.turquoise,
        &mut c.success,
        &mut c.warning,
        &mut c.danger,
    ]
}

/// Which way the colour in `s` steps in [`settle`] (`true`: lighter): the
/// way its failing pair asks (`asked`), unless it was turned. One at the
/// end of that way (black, white: white's lightness `l` reads as a hair
/// under 1 through `OKLab`) with its pair still failing is turned, and keeps
/// the other way from then on (Greptile on #483): words darker than a dark
/// ground cannot be darkened to read, so they are lightened. `None` when
/// it does not step now; with whether it was turned now (a move).
fn way(turned: &mut Vec<(Slot, bool)>, s: Slot, asked: bool, l: f64) -> (Option<bool>, bool) {
    let lighter = turned
        .iter()
        .find(|(slot, _)| *slot == s)
        .map_or(asked, |(_, way)| *way);
    let at_end = if lighter { l >= 1.0 - 1e-4 } else { l <= 1e-4 };
    if !at_end {
        return (Some(lighter), false);
    }
    if turned.iter().any(|(slot, _)| *slot == s) {
        return (None, false);
    }
    turned.push((s, !lighter));
    (None, true)
}

/// A theme settled (ADR 0283, 0378): every pair the check holds it to
/// that still does not read has the colour in it that may move (the
/// words, else the ground; the ground first when it is a fill under words
/// that a surface holds) moved a step in lightness, away from the other,
/// until none is left or nothing more can move. First the roles (`fixed`
/// ones never move), with the terminal grown again from them each step
/// when `regrow`; then the terminal's own, when `ansi_moves`. The base and
/// the surfaces never move.
///
/// `anchored` (the Appearance choices, ADR 0378): each colour that moves
/// is made again from its own hue and chroma before the first step, only
/// its lightness changed, so rounding to bytes and the sRGB limit at one
/// step never carry into the next and its hue stays; chroma drops only
/// where sRGB cannot hold it at that lightness (review on #465). A
/// theme grown from seeds steps from where it is, as before.
pub(crate) fn settle(
    t: &mut Theme,
    fixed: [bool; 13],
    ansi_moves: bool,
    regrow: bool,
    anchored: bool,
) {
    // Only roles read as words or as a fill under words move: never the
    // surfaces the whole theme is stepped from.
    let role_slots: Vec<Slot> = (4..13).filter(|&i| !fixed[i]).map(Slot::Role).collect();
    let ansi_slots: Vec<Slot> = if ansi_moves {
        ANSI_TEXT_INDEXES.iter().map(|&i| Slot::Ansi(i)).collect()
    } else {
        Vec::new()
    };
    let mode = t.variant;
    // Each moved colour's own OKLCH before its first step, with the
    // lightness it has been stepped to (`anchored` only).
    let mut anchors: Vec<(Slot, seed::Lch)> = Vec::new();
    // The colours turned at the end of their first way ([`way`]).
    let mut turned: Vec<(Slot, bool)> = Vec::new();
    // A colour drawn from the terminal's (the editor's diff fills) can
    // still fail once the terminal has moved, after the roles were done:
    // with `anchored`, both are settled again until a round moves nothing.
    let rounds = if anchored { 4 } else { 1 };
    for _ in 0..rounds {
        let mut any = false;
        for slots in [role_slots.clone(), ansi_slots.clone()] {
            for _ in 0..120 {
                let get = |t: &mut Theme, s: Slot| match s {
                    Slot::Role(i) => *roles_mut(&mut t.colors)[i],
                    Slot::Ansi(i) => t.terminal.ansi[i],
                };
                let pairs = contrast_pairs(t);
                // Words read on a ground that never moves (a surface) are
                // what that ground holds them to; a fill under the same
                // words (a selection) moves itself to read under them,
                // never the words (Greptile on #483: words that read on
                // the raised surface and fail a white selection were
                // stepped back and forth, and the selection stayed
                // unreadable).
                let on_surface: Vec<Rgb> = pairs
                    .iter()
                    .filter(|(_, b, _)| !slots.iter().any(|s| get(t, *s) == *b))
                    .map(|(f, _, _)| *f)
                    .collect();
                let failing: Vec<(Rgb, Rgb)> = pairs
                    .into_iter()
                    .filter(|(f, b, w)| pair_contrast(t, *f, *b, *w) < MIN_TEXT_CONTRAST)
                    .map(|(f, b, _)| (f, b))
                    .collect();
                let mut plan: Vec<(Slot, bool)> = Vec::new();
                for (f, b) in failing {
                    let lighter = f.luminance() >= b.luminance();
                    let words = slots
                        .iter()
                        .find(|s| get(t, **s) == f)
                        .map(|s| (*s, lighter));
                    let ground = slots
                        .iter()
                        .find(|s| get(t, **s) == b)
                        .map(|s| (*s, !lighter));
                    let pick = if ground.is_some() && on_surface.contains(&f) {
                        ground
                    } else {
                        words.or(ground)
                    };
                    if let Some(p) = pick
                        && !plan.iter().any(|(s, _)| *s == p.0)
                    {
                        plan.push(p);
                    }
                }
                let mut moved = false;
                for (s, lighter) in plan {
                    let now = get(t, s);
                    let l_now = anchors
                        .iter()
                        .find(|(a, _)| *a == s)
                        .map_or_else(|| seed::to_oklch(now).l, |(_, lch)| lch.l);
                    let (lighter, turned_now) = way(&mut turned, s, lighter, l_now);
                    moved |= turned_now;
                    let Some(lighter) = lighter else { continue };
                    let step = if lighter { 0.01 } else { -0.01 };
                    let next = if anchored {
                        let i = if let Some(i) = anchors.iter().position(|(a, _)| *a == s) {
                            i
                        } else {
                            anchors.push((s, seed::to_oklch(now)));
                            anchors.len() - 1
                        };
                        let was = anchors[i].1.l;
                        anchors[i].1.l = (was + step).clamp(0.0, 1.0);
                        // A step too small to change a byte still counts.
                        moved |= (anchors[i].1.l - was).abs() > f64::EPSILON;
                        seed::from_oklch(anchors[i].1)
                    } else {
                        let mut l = seed::to_oklch(now);
                        l.l = (l.l + step).clamp(0.0, 1.0);
                        seed::from_oklch(l)
                    };
                    if next != now {
                        moved = true;
                        match s {
                            Slot::Role(i) => *roles_mut(&mut t.colors)[i] = next,
                            Slot::Ansi(i) => t.terminal.ansi[i] = next,
                        }
                    }
                }
                if regrow && matches!(slots.first(), Some(Slot::Role(_))) {
                    t.terminal = seed::terminal(&t.colors, mode);
                }
                if !moved {
                    break;
                }
                any = true;
            }
        }
        if !any {
            break;
        }
    }
}

/// Where the built-in themes' pictures were installed before each theme
/// was one folder (ADR 0400). The package keeps a link there to each
/// picture for one release, for a choice saved with its old path; a
/// theme's `wallpaper = "<stem>.jpg"` finds the built-in picture of that
/// name in its theme's folder ([`builtin_picture`]).
pub const WALLPAPER_DIR: &str = "/usr/share/simurvan/wallpapers";

/// The built-in picture `<stem>.jpg` (`valley.jpg`), as installed in its
/// theme's folder (ADR 0400); `None` when no built-in theme has it.
pub fn builtin_picture(file: &str) -> Option<String> {
    let stem = file.strip_suffix(".jpg")?;
    BUILTIN_PICTURES.iter().find_map(|(theme, files)| {
        files.iter().find_map(|f| {
            safe::picture_file(f)
                .filter(|(_, s)| *s == stem)
                .map(|_| format!("{}/{theme}/wallpapers/{f}", background::SHARE_THEMES))
        })
    })
}

#[derive(Debug, thiserror::Error)]
pub enum ThemeError {
    #[error("theme parse error: {0}")]
    Parse(#[from] Box<toml::de::Error>),
    /// A person's own theme file could not be read (ADR 0252).
    #[error("{path}: {why}")]
    Read { path: String, why: String },
    /// A theme's `theme.json` broke its rules (ADR 0354), every field said.
    #[error("{path}:\n{errors}")]
    Manifest { path: String, errors: String },
    /// A person's own theme names itself other than its file (ADR 0252).
    #[error("{path}: name = \"{name}\" must be the file's name, {stem}")]
    Name {
        path: String,
        name: String,
        stem: String,
    },
}

/// One accessibility or consistency problem.
#[derive(Debug, Clone, PartialEq)]
pub struct Issue {
    pub message: String,
}

impl Theme {
    /// Parse a theme file: a `theme.toml` (one that says its `schema`), or
    /// a `colors.toml` from before.
    ///
    /// # Errors
    /// Fails on malformed TOML, unknown keys or bad colors.
    pub fn from_toml_str(s: &str) -> Result<Self, ThemeError> {
        // One reader for both (ADR 0400): a file that says its `schema` is
        // a theme.toml and is read as one ([`spec::parse`]), wherever it
        // is; any other is a colors.toml from before.
        let table: toml::Table = toml::from_str(s).map_err(|e| ThemeError::Parse(Box::new(e)))?;
        if table.contains_key("schema") {
            return spec::parse(s).map_err(|why| ThemeError::Read {
                path: THEME_FILE.into(),
                why,
            });
        }
        toml::from_str(s).map_err(|e| ThemeError::Parse(Box::new(e)))
    }

    /// The focused window's border (Hyprland `active_border`).
    pub fn active_border(&self) -> Rgb {
        self.colors.accent
    }

    /// The other windows' border: the theme's hairline.
    pub fn inactive_border(&self) -> Rgb {
        self.colors.border
    }

    /// The theme settled again after the Appearance page put its choices
    /// on it (ADR 0378), with the same lightness-only steps a theme grown
    /// from seeds is settled by: a chosen accent (`accent`: it and its
    /// soft fill may move) and Glass ([`Theme::glass`]: every word and the
    /// terminal's colours may move, since they are read on see-through
    /// surfaces). Only what does not read moves; the base, the surfaces,
    /// the border and every hue stay.
    pub fn settle_choices(&mut self, accent: bool) {
        let glass = self.glass;
        let mut fixed = [true; 13];
        if accent {
            fixed[7] = false;
            fixed[8] = false;
        }
        if glass {
            for f in fixed.iter_mut().skip(4) {
                *f = false;
            }
        }
        settle(self, fixed, glass, false, true);
    }

    /// A theme worn though some of its words do not read (ADR 0399): every
    /// word, fill under words and terminal colour that fails its ground is
    /// stepped in lightness by the settle ADR 0378 uses for the Appearance
    /// choices, until it reads. The base, the surfaces and the border never
    /// move, and a theme that reads is left exactly as it is. Whether
    /// anything moved.
    pub fn lift_unreadable(&mut self) -> bool {
        if !readability::any_failing(self) {
            return false;
        }
        let before = (self.colors.clone(), self.terminal.ansi);
        let mut fixed = [true; 13];
        for f in fixed.iter_mut().skip(4) {
            *f = false;
        }
        settle(self, fixed, true, false, true);
        (self.colors.clone(), self.terminal.ansi) != before
    }

    /// Check contrast and consistency. An empty result means the theme is
    /// shippable.
    pub fn check(&self) -> Vec<Issue> {
        let c = &self.colors;
        let mut out = Vec::new();
        let backgrounds = grounds(self);
        let texts = [
            ("text", c.text),
            ("subtext", c.subtext),
            ("muted", c.muted),
            ("accent", c.accent),
            ("turquoise", c.turquoise),
            ("success", c.success),
            ("warning", c.warning),
            ("danger", c.danger),
        ];
        let ansi = ANSI_TEXT_INDEXES
            .iter()
            .filter_map(|&i| self.terminal.ansi.get(i).map(|c| (i, *c)));
        for (i, t) in ansi {
            for (bn, b, window) in &backgrounds {
                let b = *b;
                let r = pair_contrast(self, t, b, *window);
                if r < MIN_TEXT_CONTRAST {
                    out.push(Issue {
                        message: format!(
                            "{}: ansi {i} {t} on {bn} {b} is {r:.2}:1, needs {MIN_TEXT_CONTRAST}:1",
                            self.name
                        ),
                    });
                }
            }
        }
        for (tn, t) in texts {
            for (bn, b, window) in &backgrounds {
                let b = *b;
                let r = pair_contrast(self, t, b, *window);
                if r < MIN_TEXT_CONTRAST {
                    out.push(Issue {
                        message: format!(
                            "{}: {tn} {t} on {bn} {b} is {r:.2}:1, needs {MIN_TEXT_CONTRAST}:1",
                            self.name
                        ),
                    });
                }
            }
        }
        if drawn_contrast(self, c.text, c.accent_soft) < MIN_TEXT_CONTRAST {
            out.push(Issue {
                message: format!(
                    "{}: text on accent_soft (selection) is unreadable",
                    self.name
                ),
            });
        }
        // The editor's own pairs (ADR 0235): every highlight group that
        // draws text, on the background it is drawn on.
        out.extend(crate::nvim::issues(self));
        // Every other app's (ADR 0237): GTK, btop, bat, fzf, LazyGit, mpv.
        out.extend(crate::apps::issues(self));
        out.extend(self.rule_issues());
        out
    }

    /// The rules other than the words' contrast (ADR 0378, 0381): the
    /// focused border is seen, the variant matches the colours, the
    /// picture's path can be written, the corners nest.
    pub fn rule_issues(&self) -> Vec<Issue> {
        let c = &self.colors;
        let mut out = Vec::new();
        // The focused window's border is how it is told from the others
        // (WCAG 1.4.11, ADR 0378). The others' border is a hairline on
        // purpose and is not held to it: the focused one is what is found.
        let active = self.active_border();
        let r = active.contrast(c.base);
        if r < MIN_NON_TEXT_CONTRAST {
            out.push(Issue {
                message: format!(
                    "{}: active window border {active} on base {} is {r:.2}:1, needs {MIN_NON_TEXT_CONTRAST}:1",
                    self.name, c.base
                ),
            });
        }
        let light_bg = c.base.luminance() > c.text.luminance();
        if light_bg != (self.variant == Variant::Light) {
            out.push(Issue {
                message: format!("{}: variant does not match its colors", self.name),
            });
        }
        // A picture whose path cannot be written into a config as it is
        // is not shown (ADR 0283); say so rather than leave it unexplained.
        if let Some(p) = self.picture_path()
            && !safe::path_ok(&p)
        {
            out.push(Issue {
                message: format!(
                    "{}: picture {} has characters that cannot be written safely into the lock screen's config (only letters, digits and / . _ - +), so it is not shown",
                    self.name,
                    p.escape_debug()
                ),
            });
        }
        if self.shape.radius_control > self.shape.radius_window {
            out.push(Issue {
                message: format!("{}: radius_control is larger than radius_window", self.name),
            });
        }
        out
    }
}

/// The themes' earlier names (ADR 0231: every theme has an English name
/// anyone can say), still read from a `system.toml` or an Appearance
/// choice written before, so an upgrade never stops on its theme.
pub const RENAMED: [(&str, &str); 3] = [
    ("shab", "night"),
    ("chini", "porcelain"),
    ("lajvard", "lapis"),
];

/// A theme's name now: an earlier name becomes the theme's name, any other
/// name stays as it is.
pub fn canonical(name: &str) -> &str {
    RENAMED
        .iter()
        .find(|(old, _)| *old == name)
        .map_or(name, |(_, new)| new)
}

/// Load a built-in theme by name (an earlier name too).
pub fn builtin(name: &str) -> Option<Result<Theme, ThemeError>> {
    let name = canonical(name);
    BUILTIN.iter().find(|(n, _)| *n == name).map(|(n, src)| {
        let mut t = Theme::from_toml_str(src)?;
        t.pictures = BUILTIN_PICTURES
            .iter()
            .find(|(b, _)| b == n)
            .map(|(_, files)| {
                files
                    .iter()
                    .filter(|f| safe::picture_file(f).is_some())
                    .map(|f| format!("{}/{n}/wallpapers/{f}", background::SHARE_THEMES))
                    .collect()
            })
            .unwrap_or_default();
        Ok(t)
    })
}

/// The folder of a person's own themes (ADR 0252):
/// `$XDG_CONFIG_HOME/simurvan/themes`, else `~/.config/simurvan/themes`.
pub fn own_dir() -> Option<PathBuf> {
    own_dir_from(
        std::env::var_os("XDG_CONFIG_HOME").map(PathBuf::from),
        std::env::var_os("HOME").map(PathBuf::from),
    )
}

/// [`own_dir`] from the two variables; a relative value is ignored, as the
/// XDG spec says and as system.toml's own lookup does.
pub fn own_dir_from(xdg: Option<PathBuf>, home: Option<PathBuf>) -> Option<PathBuf> {
    let config = xdg
        .filter(|p| p.is_absolute())
        .or_else(|| home.filter(|p| p.is_absolute()).map(|h| h.join(".config")))?;
    Some(config.join("simurvan").join("themes"))
}

/// A theme's text with one more top-level string key (ADR 0283), written
/// from its parsed table; its comments are not kept.
///
/// # Errors
/// The text is not TOML, or the result cannot be written.
pub fn with_key(src: &str, key: &str, value: &str) -> Result<String, ThemeError> {
    let mut t: toml::Table = toml::from_str(src).map_err(|e| ThemeError::Parse(Box::new(e)))?;
    t.insert(key.to_owned(), toml::Value::String(value.to_owned()));
    toml::to_string(&t).map_err(|e| ThemeError::Read {
        path: COLORS_FILE.into(),
        why: e.to_string(),
    })
}

/// A theme's text with a new name, name as shown and words (ADR 0252),
/// written from its parsed table: for a file whose lines cannot be edited
/// one by one (a value over several lines). Its comments are not kept.
///
/// # Errors
/// The text is not TOML, or the result cannot be written.
pub fn retitled(src: &str, name: &str, shown: &str, words: &str) -> Result<String, ThemeError> {
    let mut t: toml::Table = toml::from_str(src).map_err(|e| ThemeError::Parse(Box::new(e)))?;
    for (k, v) in [
        ("name", name),
        ("display_name", shown),
        ("description", words),
    ] {
        t.insert(k.to_owned(), toml::Value::String(v.to_owned()));
    }
    toml::to_string(&t).map_err(|e| ThemeError::Read {
        path: format!("{name}.toml"),
        why: e.to_string(),
    })
}

/// A name a person's own theme may have (ADR 0252, 0354): a theme's name
/// ([`safe::name_ok`]) that is no built-in theme's earlier name. A
/// built-in theme's own name is allowed: the person's theme wears over it.
pub fn own_name_ok(name: &str) -> bool {
    safe::name_ok(name) && !RENAMED.iter().any(|(old, _)| *old == name)
}

/// Whether a built-in theme has this name (an earlier one too).
pub fn is_builtin(name: &str) -> bool {
    let name = canonical(name);
    BUILTIN.iter().any(|(n, _)| *n == name)
}

/// A theme folder: one holding `theme.toml`, `theme.json` or `colors.toml`.
pub fn is_theme_folder(p: &Path) -> bool {
    p.join(THEME_FILE).is_file()
        || p.join(manifest::MANIFEST_FILE).is_file()
        || p.join(COLORS_FILE).is_file()
}

/// The names of a person's own themes in `dir`, sorted (ADR 0252, 0283):
/// every folder `<name>/` holding `colors.toml`, and every single file
/// `<name>.toml` from before, whose name may be one.
pub fn own_names_in(dir: &Path) -> Vec<String> {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut names: Vec<String> = entries
        .filter_map(Result::ok)
        .filter_map(|e| {
            let p = e.path();
            if is_theme_folder(&p) {
                let n = p.file_name()?.to_str()?.to_owned();
                return own_name_ok(&n).then_some(n);
            }
            if p.extension()? != "toml" || !p.is_file() {
                return None;
            }
            let stem = p.file_stem()?.to_str()?.to_owned();
            own_name_ok(&stem).then_some(stem)
        })
        .collect();
    names.sort();
    names.dedup();
    names
}

/// Whether `share` holds an installed theme `name` (ADR 0418): a theme
/// folder a package put beside the built-in ones, of a name a theme may
/// have and no built-in's (the built-in themes' own folders are installed
/// there too, and stay the built-in ones).
pub fn is_installed_in(share: &Path, name: &str) -> bool {
    own_name_ok(name) && !is_builtin(name) && is_theme_folder(&share.join(name))
}

/// The names of the installed themes in `share` ([`is_installed_in`]),
/// sorted: those of simurvan-themes in `/usr/share/simurvan/themes/`.
pub fn installed_names_in(share: &Path) -> Vec<String> {
    let Ok(entries) = std::fs::read_dir(share) else {
        return Vec::new();
    };
    let mut names: Vec<String> = entries
        .filter_map(Result::ok)
        .filter_map(|e| e.file_name().into_string().ok())
        .filter(|n| is_installed_in(share, n))
        .collect();
    names.sort();
    names
}

/// An installed theme from `share` by name (ADR 0418), read as a theme
/// folder is; `None` when `share` has none of that name.
pub fn installed_in(share: &Path, name: &str) -> Option<Result<Theme, ThemeError>> {
    is_installed_in(share, name).then(|| Theme::from_folder(&share.join(name)))
}

/// Every place a theme is (ADR 0418), the one answer the CLI and the
/// shell's list (`theme list --json --watch`) read: one's own folder
/// ([`own_dir`]: folders dropped in, `theme new`, `theme install`) and
/// the installed themes' folder ([`background::share_themes`]: the
/// built-in themes' folders and every theme a package installs beside
/// them), with the built-in themes embedded in the program.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Roots {
    /// One's own themes, when there is a home to keep them in.
    pub own: Option<PathBuf>,
    /// The installed themes.
    pub share: PathBuf,
}

impl Roots {
    /// The roots of this session: `$XDG_CONFIG_HOME/simurvan/themes` and
    /// `SIMURVAN_SHARE_THEMES`, else `/usr/share/simurvan/themes`.
    pub fn here() -> Self {
        Self {
            own: own_dir(),
            share: background::share_themes(),
        }
    }

    /// The installed themes' names ([`installed_names_in`]).
    pub fn installed(&self) -> Vec<String> {
        installed_names_in(&self.share)
    }

    /// Every theme's name, each once, in the room's order: the built-in
    /// themes ([`ROOM_ORDER`]), then the installed ones, then one's own
    /// (one's own of a shipped theme's name is worn in that theme's place,
    /// ADR 0354), then the imported ones, last, in their own section
    /// (ADR 0420): Simurvan's own themes always come first.
    pub fn names(&self) -> Vec<String> {
        let mut names: Vec<String> = ROOM_ORDER.iter().map(|n| (*n).to_owned()).collect();
        names.extend(self.installed());
        if let Some(own) = &self.own {
            let (imported, mine): (Vec<String>, Vec<String>) = own_names_in(own)
                .into_iter()
                .partition(|n| import::origin_of(&own.join(n)).is_some());
            for n in mine.into_iter().chain(imported) {
                if !names.contains(&n) {
                    names.push(n);
                }
            }
        }
        names
    }

    /// Whether `name` is an imported theme ([`import::origin_of`]).
    pub fn is_imported(&self, name: &str) -> bool {
        self.own
            .as_ref()
            .is_some_and(|d| own_name_ok(name) && import::origin_of(&d.join(name)).is_some())
    }

    /// Whether `name` is a theme the system ships: built in, or installed.
    pub fn ships(&self, name: &str) -> bool {
        is_builtin(name) || is_installed_in(&self.share, name)
    }

    /// A theme by name as it is worn ([`resolve_in_with`]).
    pub fn resolve(&self, name: &str, strict: bool) -> Option<Result<Resolved, ThemeError>> {
        resolve_in_with(self.own.as_deref(), Some(&self.share), name, strict)
    }
}

/// A theme the system ships, by name (ADR 0418): the built-in one (an
/// earlier name too), else the one installed in `share`.
pub fn shipped_in(share: Option<&Path>, name: &str) -> Option<Result<Theme, ThemeError>> {
    builtin(name).or_else(|| share.and_then(|s| installed_in(s, name)))
}

/// Folders in `dir` that hold a theme but whose name a theme cannot have
/// (`Forest Night/`): passed over by [`own_names_in`], said by `theme list`
/// so the person knows to rename the folder (ADR 0398).
pub fn misnamed_in(dir: &Path) -> Vec<String> {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut out: Vec<String> = entries
        .filter_map(Result::ok)
        .filter_map(|e| {
            let n = e.file_name().to_string_lossy().into_owned();
            (!n.starts_with('.') && is_theme_folder(&e.path()) && !own_name_ok(&n)).then_some(n)
        })
        .collect();
    out.sort();
    out
}

/// The most a theme's `colors.toml` or an override file may weigh.
const MAX_FILE: u64 = 512 * 1024;

/// A theme's own file, checked as every file of a theme is: a regular
/// file, small, text.
///
/// # Errors
/// It is not one, saying why.
pub fn read_small(path: &Path) -> Result<String, ThemeError> {
    let shown = || path.display().to_string();
    let meta = std::fs::symlink_metadata(path).map_err(|e| ThemeError::Read {
        path: shown(),
        why: e.to_string(),
    })?;
    if !meta.is_file() {
        return Err(ThemeError::Read {
            path: shown(),
            why: "is not a regular file".into(),
        });
    }
    if meta.len() > MAX_FILE {
        return Err(ThemeError::Read {
            path: shown(),
            why: format!("is {} bytes, at most {MAX_FILE}", meta.len()),
        });
    }
    let text = std::fs::read_to_string(path).map_err(|e| ThemeError::Read {
        path: shown(),
        why: e.to_string(),
    })?;
    if text.contains('\0') {
        return Err(ThemeError::Read {
            path: shown(),
            why: "holds a NUL byte".into(),
        });
    }
    Ok(text)
}

/// The apps whose whole file a theme's `override/` may give (ADR 0283),
/// by the file's name there: data only, files those apps read as colours
/// and nothing else.
pub const OVERRIDABLE: [(Target, &str); 6] = [
    (Target::Btop, "btop.theme"),
    (Target::Bat, "bat.tmTheme"),
    (Target::Gtk4, "gtk4.css"),
    (Target::Gtk3, "gtk3.css"),
    (Target::Zed, "zed.json"),
    (Target::Qt, "qt.conf"),
];

/// Why a theme may not give an app's file in `override/` (ADR 0283): the
/// app's config can run something, or is the shell's own.
pub fn not_overridable(t: Target) -> Option<&'static str> {
    Some(match t {
        Target::Hyprland => "Hyprland's config is Lua, which runs",
        Target::Nvim => "Neovim's colour scheme is Lua, which runs",
        Target::Hyprlock => "hyprlock's config can run commands",
        Target::Foot => "foot's config can name a program to run",
        Target::Fuzzel => "fuzzel's config can name a program to run",
        Target::Mako => "mako's config can run a command on a click",
        Target::Quickshell => "the shell's colours are only ever written by simurvan",
        Target::Fzf => "fzf's options can bind keys to commands",
        Target::Lazygit => "LazyGit's config can define commands to run",
        Target::Lazydocker => "lazydocker's config can define commands to run",
        Target::Mpv => "mpv's config can load scripts and run commands",
        Target::Imv => "imv's config can bind keys to commands",
        Target::Qutebrowser => "qutebrowser's config is Python, which runs",
        Target::Btop | Target::Bat | Target::Gtk4 | Target::Gtk3 | Target::Zed | Target::Qt => {
            return None;
        }
    })
}

/// The files of a theme folder's `override/` (ADR 0283), each checked:
/// a regular file, named for a data-only app, small, text.
///
/// # Errors
/// A file that may not be there, saying why.
pub fn read_overrides(folder: &Path) -> Result<Vec<(Target, String)>, ThemeError> {
    let dir = folder.join("override");
    let Ok(meta) = std::fs::symlink_metadata(&dir) else {
        return Ok(Vec::new());
    };
    let refuse = |p: &Path, why: String| ThemeError::Read {
        path: p.display().to_string(),
        why,
    };
    if !meta.is_dir() {
        return Err(refuse(&dir, "must be a folder".into()));
    }
    let mut out = Vec::new();
    let mut entries: Vec<PathBuf> = std::fs::read_dir(&dir)
        .map_err(|e| refuse(&dir, e.to_string()))?
        .filter_map(Result::ok)
        .map(|e| e.path())
        .collect();
    entries.sort();
    for p in entries {
        let file = p
            .file_name()
            .and_then(|f| f.to_str())
            .unwrap_or_default()
            .to_owned();
        if let Some((t, _)) = OVERRIDABLE.iter().find(|(_, f)| *f == file) {
            out.push((*t, read_small(&p)?));
            continue;
        }
        let stem = file.split('.').next().unwrap_or_default();
        let why = Target::from_name(stem)
            .and_then(not_overridable)
            .map_or_else(
                || {
                    format!(
                        "is not a file a theme can give; override/ takes only {}",
                        OVERRIDABLE.map(|(_, f)| f).join(", ")
                    )
                },
                |why| format!("refused: {why}; a theme carries data only"),
            );
        return Err(refuse(&p, why));
    }
    Ok(out)
}

/// The pictures of a theme folder's `wallpapers/` as full paths, in their
/// order (ADR 0283): `<n>-<stem>.jpg`, `.png` or `.webp` (ADR 0421),
/// regular files; a PNG or WebP only when it is a still within its caps
/// ([`still::check_file`]).
///
/// # Errors
/// A file there that is not one.
pub fn read_pictures(folder: &Path) -> Result<Vec<String>, ThemeError> {
    let dir = folder.join("wallpapers");
    let Ok(rd) = std::fs::read_dir(&dir) else {
        return Ok(Vec::new());
    };
    // Anything else in wallpapers/ (a picture named otherwise, a link, a
    // note) is passed over, never the theme refused for it (ADR 0398);
    // `theme check` says what was passed over ([`passed_over`]).
    let mut found = Vec::new();
    for e in rd.filter_map(Result::ok) {
        let p = e.path();
        let file = e.file_name().to_string_lossy().into_owned();
        let regular = std::fs::symlink_metadata(&p).is_ok_and(|m| m.is_file());
        if let Some((n, _)) =
            safe::picture_file(&file).filter(|_| regular && still::check_file(&p).is_ok())
        {
            found.push((n, file, p.display().to_string()));
        }
    }
    found.sort();
    Ok(found.into_iter().map(|(_, _, p)| p).collect())
}

/// What a theme folder holds that the theme does not use (ADR 0398), each
/// with how to make it count: a picture in `wallpapers/` named otherwise
/// than `<n>-<name>.jpg` (`.png`, `.webp`), a link, or a PNG or WebP that
/// is no still within its caps (ADR 0421). Said by `theme check`, never a
/// reason to leave the theme out.
pub fn passed_over(folder: &Path) -> Vec<String> {
    let Ok(rd) = std::fs::read_dir(folder.join("wallpapers")) else {
        return Vec::new();
    };
    let mut out: Vec<String> = rd
        .filter_map(Result::ok)
        .filter_map(|e| {
            let file = e.file_name().to_string_lossy().into_owned();
            let regular = std::fs::symlink_metadata(e.path()).is_ok_and(|m| m.is_file());
            match (safe::picture_file(&file), regular) {
                (Some(_), true) => still::check_file(&e.path())
                    .err()
                    .map(|why| format!("wallpapers/{file}: not used, {why}")),
                (Some(_), false) => Some(format!(
                    "wallpapers/{file}: not used, a picture is a file of its own, not a link"
                )),
                (None, _) if file.starts_with('.') => None,
                (None, _) => Some(format!(
                    "wallpapers/{file}: not used; a picture is named <n>-<name>.jpg (or .png, .webp), such as 1-forest.jpg (lowercase letters, digits and dashes)"
                )),
            }
        })
        .collect();
    out.sort();
    out
}

/// The endings a theme's preview may have (ADR 0404), in the order one is
/// taken when a folder holds several.
pub const PREVIEW_ENDINGS: [&str; 4] = ["png", "jpg", "jpeg", "webp"];

/// Whether `name` is a preview's file name: `preview.<ending>` with an
/// ending from [`PREVIEW_ENDINGS`], in any case (ADR 0404). The rank of
/// its ending, PNG first, when it is.
#[must_use]
pub fn preview_rank(name: &str) -> Option<usize> {
    let (stem, ending) = name.rsplit_once('.')?;
    if !stem.eq_ignore_ascii_case("preview") {
        return None;
    }
    PREVIEW_ENDINGS
        .iter()
        .position(|e| ending.eq_ignore_ascii_case(e))
}

/// The preview in a theme `folder` (ADR 0404): the file (never a link or
/// a folder) named `preview.png`, `.jpg`, `.jpeg` or `.webp` in any case,
/// PNG first when there are several, then by name, so the same folder
/// always gives the same picture.
#[must_use]
pub fn preview_in(folder: &Path) -> Option<PathBuf> {
    std::fs::read_dir(folder)
        .ok()?
        .filter_map(Result::ok)
        .filter(|e| e.file_type().is_ok_and(|t| t.is_file()))
        .filter_map(|e| {
            let name = e.file_name().into_string().ok()?;
            Some((preview_rank(&name)?, name))
        })
        .min()
        .map(|(_, name)| folder.join(name))
}

impl Theme {
    /// A theme folder (ADR 0283): `theme.toml` (ADR 0381), else
    /// `theme.json`, else `colors.toml`; its pictures, its preview
    /// ([`preview_in`]) and its `override/`. The folder's name is the
    /// theme's, whatever `name` its file says (ADR 0398).
    ///
    /// # Errors
    /// The folder cannot be read, or anything in it is not as it must be.
    pub fn from_folder(folder: &Path) -> Result<Self, ThemeError> {
        let shown = folder.display().to_string();
        let stem = folder
            .file_name()
            .and_then(|f| f.to_str())
            .unwrap_or_default()
            .to_owned();
        let json = folder.join(manifest::MANIFEST_FILE);
        let spec_file = folder.join(THEME_FILE);
        let (file, mut t) = if std::fs::symlink_metadata(&spec_file).is_ok_and(|m| m.is_file()) {
            let text = read_small(&spec_file)?;
            let t = spec::parse(&text).map_err(|why| ThemeError::Read {
                path: spec_file.display().to_string(),
                why,
            })?;
            (spec_file, t)
        } else if std::fs::symlink_metadata(&json).is_ok_and(|m| m.is_file()) {
            let text = read_small(&json)?;
            let errors = |e: Vec<manifest::FieldError>| ThemeError::Manifest {
                path: json.display().to_string(),
                errors: manifest::joined(&e),
            };
            let t = manifest::parse(&text)
                .map_err(errors)?
                .to_theme()
                .map_err(errors)?;
            (json, t)
        } else {
            let file = folder.join(COLORS_FILE);
            let text = read_small(&file)?;
            let t = Self::from_toml_str(&text)?;
            (file, t)
        };
        // The folder's name is the theme's (ADR 0398): a folder renamed,
        // or copied under another name, is that theme at once; the
        // `name` written in its file is not asked to follow.
        t.name = stem;
        t.pictures = read_pictures(folder)?;
        // A video's films must be in the folder, as its still must be
        // (ADR 0355); a missing one is the manifest's mistake, said.
        if let Some(manifest::Background::Video { intro, looped, .. }) =
            t.manifest.as_ref().map(|m| &m.background)
        {
            for (key, film) in [("intro", intro), ("loop", looped)] {
                if let Some(f) = film
                    && !background::inside(folder, &folder.join(f))
                {
                    return Err(ThemeError::Manifest {
                        path: file.display().to_string(),
                        errors: format!("background.{key}: {f} is not in the theme's folder"),
                    });
                }
            }
        }
        if let Some(
            manifest::Background::Still { path: Some(p) }
            | manifest::Background::Video { path: Some(p), .. },
        ) = t.manifest.as_ref().map(|m| &m.background)
        {
            let first = folder.join(p).display().to_string();
            if !std::fs::symlink_metadata(&first).is_ok_and(|m| m.is_file()) {
                return Err(ThemeError::Manifest {
                    path: file.display().to_string(),
                    errors: format!("background.path: {p} is not in the theme's folder"),
                });
            }
            // Held to the same still check as `wallpapers/`: one that is
            // no still is left unused, never put back first (review on
            // #518).
            if still::check_file(Path::new(&first)).is_ok() {
                t.pictures.retain(|x| *x != first);
                t.pictures.insert(0, first);
            }
        }

        t.preview = preview_in(folder).map(|p| p.display().to_string());
        t.overrides = read_overrides(folder)?;
        t.dir = Some(PathBuf::from(shown));
        t.source = Some(file);
        Ok(t)
    }
}

/// Where a person's own theme is kept (ADR 0252, 0283, 0354).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OwnSource {
    /// `<dir>/<name>/`, holding `theme.toml`, `theme.json` or `colors.toml`.
    Folder(PathBuf),
    /// `<dir>/<name>.toml`, a single file from before.
    File(PathBuf),
}

/// The one answer to where a person's own theme `name` is in `dir`, used
/// by lookup and by removal alike: a theme folder comes before a single
/// file of the same name; a folder with no theme file in it is no theme.
/// `None` for a name one's own theme may not have.
pub fn own_source(dir: &Path, name: &str) -> Option<OwnSource> {
    if !own_name_ok(name) {
        return None;
    }
    let folder = dir.join(name);
    if is_theme_folder(&folder) {
        return Some(OwnSource::Folder(folder));
    }
    let file = dir.join(format!("{name}.toml"));
    std::fs::symlink_metadata(&file)
        .is_ok_and(|m| m.is_file())
        .then_some(OwnSource::File(file))
}

/// A person's own theme from `dir` by name (ADR 0252, 0283), `None` when
/// it has neither a folder nor a single file there ([`own_source`]).
pub fn own_in(dir: &Path, name: &str) -> Option<Result<Theme, ThemeError>> {
    let path = match own_source(dir, name)? {
        OwnSource::Folder(folder) => return Some(Theme::from_folder(&folder)),
        OwnSource::File(file) => file,
    };
    let shown = path.display().to_string();
    Some(read_small(&path).and_then(|text| {
        let mut t = Theme::from_toml_str(&text)?;
        if t.name != name {
            return Err(ThemeError::Name {
                path: shown,
                name: t.name,
                stem: name.to_owned(),
            });
        }
        t.dir = Some(dir.to_path_buf());
        t.source = Some(path.clone());
        Ok(t)
    }))
}

/// A theme by name (ADR 0252, 0354), as [`resolve`] finds it.
pub fn find(name: &str) -> Option<Result<Theme, ThemeError>> {
    resolve(name).map(|r| r.map(|r| r.theme))
}

/// A theme found by name (ADR 0354).
#[derive(Debug, Clone)]
pub struct Resolved {
    pub theme: Theme,
    /// The person's own theme, worn over the one the system ships of its
    /// name (built-in or installed, ADR 0418).
    pub over_builtin: bool,
    /// Why the person's theme of a shipped theme's name was not used, when
    /// it was not: the shipped one is, never a broken desktop.
    pub own_error: Option<String>,
    /// The person's theme is worn although it fails the check (ADR 0381):
    /// its worst pair, to be shown ("Forest Night: muted on raised is
    /// 3.9:1 in the terminal, needs 4.5:1").
    pub notice: Option<String>,
}

/// A theme by name, in `$XDG_CONFIG_HOME/simurvan/themes` first, worn even
/// when it fails the check, else the one the system ships: built in, or
/// installed in [`background::share_themes`] ([`resolve_in`]).
pub fn resolve(name: &str) -> Option<Result<Resolved, ThemeError>> {
    resolve_with(name, false)
}

/// [`resolve`], strictly when `strict` (system.toml `theme.strict`,
/// ADR 0381): a theme of one's own that fails the check is not worn.
pub fn resolve_with(name: &str, strict: bool) -> Option<Result<Resolved, ThemeError>> {
    Roots::here().resolve(name, strict)
}

/// A theme by name (ADR 0354, 0381, 0418): the person's own in `own` first
/// when it reads, worn even when it fails the check, with a notice naming
/// its worst pair; else the one the system ships of that name
/// ([`shipped_in`]: the built-in one, an earlier name too, else the one
/// installed in `share`).
pub fn resolve_in(
    own: Option<&Path>,
    share: Option<&Path>,
    name: &str,
) -> Option<Result<Resolved, ThemeError>> {
    resolve_in_with(own, share, name, false)
}

/// [`resolve_in`]; when `strict`, a theme of one's own that fails the
/// check is not worn either: the shipped one of its name is, with the
/// reason the person's was not used. A broken theme of one's own that no
/// shipped theme stands behind is an error.
pub fn resolve_in_with(
    own: Option<&Path>,
    share: Option<&Path>,
    name: &str,
    strict: bool,
) -> Option<Result<Resolved, ThemeError>> {
    let name = canonical(name);
    let mine = own.and_then(|d| own_in(d, name));
    let shipped_too = is_builtin(name) || share.is_some_and(|s| is_installed_in(s, name));
    let why = match mine {
        None => None,
        Some(Ok(t)) => {
            let issues = t.check();
            if issues.is_empty() || !strict {
                let notice = (!issues.is_empty()).then(|| {
                    readability::notice(&t).unwrap_or_else(|| {
                        issues
                            .iter()
                            .map(|i| i.message.clone())
                            .next()
                            .unwrap_or_default()
                    })
                });
                return Some(Ok(Resolved {
                    theme: t,
                    over_builtin: shipped_too,
                    own_error: None,
                    notice,
                }));
            }
            let text = issues
                .into_iter()
                .map(|i| i.message)
                .collect::<Vec<_>>()
                .join("\n");
            if !shipped_too {
                return Some(Err(ThemeError::Read {
                    path: t
                        .source
                        .map_or_else(|| name.to_owned(), |p| p.display().to_string()),
                    why: text,
                }));
            }
            Some(text)
        }
        Some(Err(e)) => {
            if !shipped_too {
                return Some(Err(e));
            }
            Some(e.to_string())
        }
    };
    shipped_in(share, name).map(|r| {
        r.map(|theme| Resolved {
            theme,
            over_builtin: false,
            own_error: why,
            notice: None,
        })
    })
}

impl Theme {
    /// The theme's picture as a full path, before it is checked: its
    /// folder's first picture (ADR 0283); else the one its file names,
    /// beside it when it is there, else among the installed pictures
    /// (ADR 0231, 0252).
    pub fn picture_path(&self) -> Option<String> {
        // A manifest's still with no path is the base colour (ADR 0354):
        // the folder's pictures stay the theme's (a copy keeps them, the
        // Appearance page can still choose one), but none is its own.
        // A video's still is chosen the same way (ADR 0355).
        // A theme.toml without [background] keeps its pictures (ADR 0381).
        let background_written = self.spec.as_ref().is_none_or(|s| s.background_written);
        if let Some(
            manifest::Background::Still { path: None }
            | manifest::Background::Video { path: None, .. },
        ) = self.manifest.as_ref().map(|m| &m.background)
            && background_written
        {
            return None;
        }
        if let Some(first) = self.pictures.first() {
            return Some(first.clone());
        }
        let w = self.wallpaper.as_deref()?;
        if let Some(dir) = &self.dir {
            let beside = dir.join(w);
            if beside.is_file() {
                // A PNG or WebP beside the file that is no still is none
                // (ADR 0421): the theme's colour, never a bomb to decode.
                return still::check_file(&beside)
                    .is_ok()
                    .then(|| beside.display().to_string());
            }
        }
        Some(builtin_picture(w).unwrap_or_else(|| format!("{WALLPAPER_DIR}/{w}")))
    }

    /// The theme's picture as the shell and the lock screen are given it:
    /// [`Self::picture_path`] when it can be written into a config as it
    /// is ([`safe::path_ok`]), else none (the base colour).
    pub fn wallpaper_path(&self) -> Option<String> {
        self.picture_path().filter(|p| safe::path_ok(p))
    }

    /// Every picture of the theme's own, in order, each a path the shell
    /// may show (the same check as [`Theme::wallpaper_path`]): what the
    /// wallpaper changer offers for this theme (ADR 0405). The picture it
    /// shows comes first even when its file names it (beside the file, or
    /// a built-in's) rather than its folder holding it, and only once.
    #[must_use]
    pub fn picture_paths(&self) -> Vec<String> {
        let mut out: Vec<String> = self.wallpaper_path().into_iter().collect();
        for p in &self.pictures {
            if safe::path_ok(p) && !out.contains(p) {
                out.push(p.clone());
            }
        }
        out
    }

    /// The whole text an override gives for `target` (ADR 0283), if any.
    pub fn override_for(&self, target: Target) -> Option<&str> {
        self.overrides
            .iter()
            .find(|(t, _)| *t == target)
            .map(|(_, s)| s.as_str())
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::panic, clippy::unwrap_used)]
    use super::*;

    fn own_dir_with(files: &[(&str, &str)]) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "simurvan-own-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or_default()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        for (name, text) in files {
            let p = dir.join(name);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(p, text).unwrap();
        }
        dir
    }
    fn renamed(src: &str, to: &str) -> String {
        src.replace("name = \"night\"", &format!("name = \"{to}\""))
    }

    // ADR 0252: a person's own theme is one file in their folder.
    #[test]
    fn an_own_theme_is_read_from_its_file_and_named_by_it() {
        let night = builtin("night").unwrap().unwrap();
        let src = BUILTIN.iter().find(|(n, _)| *n == "night").unwrap().1;
        let dir = own_dir_with(&[
            ("forest-night.toml", &renamed(src, "forest-night")),
            ("misnamed.toml", &renamed(src, "other")),
            ("Bad Name.toml", &renamed(src, "bad")),
            ("notes.txt", "not a theme"),
        ]);
        assert_eq!(own_names_in(&dir), ["forest-night", "misnamed"]);
        let t = own_in(&dir, "forest-night").unwrap().unwrap();
        assert_eq!(t.colors, night.colors);
        assert_eq!(t.dir.as_deref(), Some(dir.as_path()));
        assert!(matches!(
            own_in(&dir, "misnamed"),
            Some(Err(ThemeError::Name { .. }))
        ));
        assert!(own_in(&dir, "missing").is_none());
        assert!(own_in(&dir, "../forest-night").is_none());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn an_own_theme_may_take_a_built_in_name_but_no_earlier_one() {
        for (n, _) in BUILTIN {
            assert!(own_name_ok(n), "{n}");
        }
        for (old, _) in RENAMED {
            assert!(!own_name_ok(old), "{old}");
        }
        for bad in [
            "",
            "Forest",
            "-a",
            "a-",
            "a b",
            "a/b",
            "a.b",
            &"a".repeat(33),
        ] {
            assert!(!own_name_ok(bad), "{bad:?}");
        }
        for good in ["forest", "forest-night", "f2", &"a".repeat(32)] {
            assert!(own_name_ok(good), "{good:?}");
        }
    }

    // Greptile on #301: a relative XDG_CONFIG_HOME is ignored, as the XDG
    // spec says, so a theme never depends on the working folder.
    #[test]
    fn own_themes_never_live_under_a_relative_folder() {
        let p = |s: &str| Some(PathBuf::from(s));
        assert_eq!(own_dir_from(p("/c"), p("/h")), p("/c/simurvan/themes"));
        assert_eq!(
            own_dir_from(p("rel"), p("/h")),
            p("/h/.config/simurvan/themes")
        );
        assert_eq!(
            own_dir_from(p(""), p("/h")),
            p("/h/.config/simurvan/themes")
        );
        assert_eq!(own_dir_from(p("rel"), p("also-rel")), None);
        assert_eq!(own_dir_from(None, None), None);
    }

    // ADR 0252: its picture beside its file, else one Simurvan installs.
    #[test]
    fn an_own_themes_picture_is_beside_it_or_one_of_ours() {
        let src = BUILTIN.iter().find(|(n, _)| *n == "night").unwrap().1;
        let with = |w: &str| {
            renamed(src, "mine").replace(
                "variant = \"dark\"",
                &format!("variant = \"dark\"\nwallpaper = \"{w}\""),
            )
        };
        let dir = own_dir_with(&[("mine.toml", &with("mine.jpg")), ("mine.jpg", "jpeg")]);
        let t = own_in(&dir, "mine").unwrap().unwrap();
        assert_eq!(
            t.wallpaper_path().unwrap(),
            dir.join("mine.jpg").display().to_string()
        );
        std::fs::write(dir.join("mine.toml"), with("valley.jpg")).unwrap();
        let t = own_in(&dir, "mine").unwrap().unwrap();
        // ADR 0400: a built-in picture's name is found in its theme's folder.
        assert_eq!(
            t.wallpaper_path().unwrap(),
            "/usr/share/simurvan/themes/valley/wallpapers/1-valley.jpg"
        );
        let b = builtin("sunset").unwrap().unwrap();
        assert_eq!(
            b.wallpaper_path().unwrap(),
            "/usr/share/simurvan/themes/sunset/wallpapers/1-sunset.jpg"
        );
        assert_eq!(builtin("night").unwrap().unwrap().wallpaper_path(), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    // ADR 0405: the pictures the wallpaper changer offers for a theme hold
    // the one it shows even when its file names it (beside the file, or a
    // built-in's), first and only once; a folder's are its own, in order.
    #[test]
    fn a_themes_pictures_hold_the_one_it_shows_once() {
        let src = BUILTIN.iter().find(|(n, _)| *n == "night").unwrap().1;
        let with = |w: &str| {
            renamed(src, "mine").replace(
                "variant = \"dark\"",
                &format!("variant = \"dark\"\nwallpaper = \"{w}\""),
            )
        };
        let dir = own_dir_with(&[
            ("mine.toml", &with("mine.jpg")),
            ("mine.jpg", "jpeg"),
            ("forest/colors.toml", &renamed(src, "forest")),
            ("forest/wallpapers/2-mist.jpg", "jpeg"),
            ("forest/wallpapers/1-forest.jpg", "jpeg"),
        ]);
        let mine = own_in(&dir, "mine").unwrap().unwrap();
        assert_eq!(
            mine.picture_paths(),
            [dir.join("mine.jpg").display().to_string()]
        );
        std::fs::write(dir.join("mine.toml"), with("valley.jpg")).unwrap();
        let mine = own_in(&dir, "mine").unwrap().unwrap();
        assert_eq!(
            mine.picture_paths(),
            ["/usr/share/simurvan/themes/valley/wallpapers/1-valley.jpg"]
        );
        let forest = own_in(&dir, "forest").unwrap().unwrap();
        let pics: Vec<String> = ["1-forest.jpg", "2-mist.jpg"]
            .iter()
            .map(|f| dir.join("forest/wallpapers").join(f).display().to_string())
            .collect();
        assert_eq!(forest.picture_paths(), pics);
        for name in ["sunset", "valley"] {
            let b = builtin(name).unwrap().unwrap();
            let shown = b.wallpaper_path().unwrap();
            let p = b.picture_paths();
            assert_eq!(p.first(), Some(&shown), "{name}");
            assert_eq!(p.iter().filter(|x| **x == shown).count(), 1, "{name}");
        }
        let night = builtin("night").unwrap().unwrap();
        assert_eq!(night.picture_paths(), Vec::<String>::new());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    // ADR 0283: a theme is a folder; its pictures are its wallpapers/ in
    // order, the first its own; a single file from before still reads.
    #[test]
    fn an_own_theme_is_a_folder_and_its_first_picture_is_its_own() {
        let src = BUILTIN.iter().find(|(n, _)| *n == "night").unwrap().1;
        let dir = own_dir_with(&[
            ("forest/colors.toml", &renamed(src, "forest")),
            ("forest/wallpapers/2-mist.jpg", "jpeg"),
            ("forest/wallpapers/10-late.jpg", "jpeg"),
            ("forest/wallpapers/1-forest.jpg", "jpeg"),
            ("forest/preview.png", "png"),
            ("old.toml", &renamed(src, "old")),
            ("both/colors.toml", &renamed(src, "both")),
            ("both.toml", &renamed(src, "other")),
            ("misnamed/colors.toml", &renamed(src, "elsewhere")),
            ("empty/notes.txt", "no colours"),
        ]);
        assert_eq!(own_names_in(&dir), ["both", "forest", "misnamed", "old"]);
        let t = own_in(&dir, "forest").unwrap().unwrap();
        let pics: Vec<String> = ["1-forest.jpg", "2-mist.jpg", "10-late.jpg"]
            .iter()
            .map(|f| dir.join("forest/wallpapers").join(f).display().to_string())
            .collect();
        assert_eq!(t.pictures, pics);
        assert_eq!(t.wallpaper_path().as_deref(), Some(pics[0].as_str()));
        assert_eq!(
            t.preview,
            Some(dir.join("forest/preview.png").display().to_string())
        );
        assert_eq!(t.dir, Some(dir.join("forest")));
        let old = own_in(&dir, "old").unwrap().unwrap();
        assert_eq!(old.dir.as_deref(), Some(dir.as_path()));
        // The folder comes before a file of the same name.
        assert_eq!(own_in(&dir, "both").unwrap().unwrap().name, "both");
        // ADR 0398: a folder's name is its theme's, whatever its file says.
        assert_eq!(own_in(&dir, "misnamed").unwrap().unwrap().name, "misnamed");
        assert!(own_in(&dir, "empty").is_none());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// ADR 0404: a theme's picture in the switcher is its `preview` when it
    /// has one: `preview.png`, `.jpg`, `.jpeg` or `.webp`, in any case,
    /// PNG first when there are several; a link or a folder of that name,
    /// or any other ending, is none.
    #[test]
    fn a_preview_is_png_jpeg_or_webp_in_any_case_png_first() {
        let src = BUILTIN.iter().find(|(n, _)| *n == "night").unwrap().1;
        let cases: [(&[&str], Option<&str>); 7] = [
            (&["preview.png"], Some("preview.png")),
            (&["Preview.JPG"], Some("Preview.JPG")),
            (&["PREVIEW.jpeg"], Some("PREVIEW.jpeg")),
            (&["preview.webp"], Some("preview.webp")),
            (
                &["preview.webp", "preview.jpg", "Preview.png"],
                Some("Preview.png"),
            ),
            (&["preview.webp", "preview.JPEG"], Some("preview.JPEG")),
            (&["preview.gif", "preview.png.txt", "my-preview.png"], None),
        ];
        for (files, want) in cases {
            let mut all = vec![("forest/colors.toml".to_owned(), renamed(src, "forest"))];
            all.extend(
                files
                    .iter()
                    .map(|f| (format!("forest/{f}"), "img".to_owned())),
            );
            let refs: Vec<(&str, &str)> =
                all.iter().map(|(a, b)| (a.as_str(), b.as_str())).collect();
            let dir = own_dir_with(&refs);
            let t = own_in(&dir, "forest").unwrap().unwrap();
            assert_eq!(
                t.preview,
                want.map(|w| dir.join("forest").join(w).display().to_string()),
                "{files:?}"
            );
            std::fs::remove_dir_all(&dir).unwrap();
        }
        // A folder, or a link, named like a preview is none.
        let dir = own_dir_with(&[
            ("forest/colors.toml", &renamed(src, "forest")),
            ("forest/preview.png/x", "x"),
            ("elsewhere.png", "img"),
        ]);
        std::os::unix::fs::symlink(dir.join("elsewhere.png"), dir.join("forest/preview.jpg"))
            .unwrap();
        assert_eq!(own_in(&dir, "forest").unwrap().unwrap().preview, None);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// ADR 0398: a folder that holds a theme under a name a theme cannot
    /// have is passed over, and named so it can be renamed.
    #[test]
    fn a_misnamed_folder_is_passed_over_and_named() {
        let src = BUILTIN.iter().find(|(n, _)| *n == "night").unwrap().1;
        let dir = own_dir_with(&[
            ("Forest Night/colors.toml", &renamed(src, "forest")),
            ("moss/colors.toml", &renamed(src, "moss")),
            (".install-1/x/colors.toml", &renamed(src, "x")),
            ("notes/readme.txt", "not a theme"),
        ]);
        assert_eq!(own_names_in(&dir), ["moss"]);
        assert_eq!(misnamed_in(&dir), ["Forest Night"]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_picture_not_named_as_a_picture_is_passed_over_and_said() {
        let src = BUILTIN.iter().find(|(n, _)| *n == "night").unwrap().1;
        for bad in [
            "forest.jpg",
            "1-Forest.jpg",
            "1-a b.jpg",
            "1-x.gif",
            "1-x.jpeg",
            "x-1.jpg",
        ] {
            let dir = own_dir_with(&[
                ("forest/colors.toml", &renamed(src, "forest")),
                (&format!("forest/wallpapers/{bad}"), "jpeg"),
            ]);
            // ADR 0398: the theme is not refused for it; it is passed over,
            // and `theme check` says how to name it.
            let t = own_in(&dir, "forest").unwrap().unwrap();
            assert!(t.pictures.is_empty(), "{bad}: {:?}", t.pictures);
            let said = passed_over(&dir.join("forest")).join("\n");
            assert!(
                said.contains(bad) && said.contains("<n>-<name>.jpg"),
                "{bad}: {said}"
            );
            std::fs::remove_dir_all(&dir).unwrap();
        }
    }

    /// A background the theme's file names is held to the same still check
    /// as `wallpapers/`: one that moves or is too large is left unused,
    /// never put back first (review on #518).
    #[test]
    fn a_named_background_that_is_no_still_is_left_unused() {
        use crate::still::tests::png_of;
        let toml = "schema = 1\nname = \"forest\"\nvariant = \"dark\"\n\n[seed]\nbase = \"#1a1b26\"\ntext = \"#c0caf5\"\naccent = \"#7aa2f7\"\n\n[background]\nkind = \"still\"\npath = \"wallpapers/2-moving.png\"\n";
        let dir = own_dir_with(&[("forest/theme.toml", toml)]);
        let w = dir.join("forest/wallpapers");
        std::fs::create_dir_all(&w).unwrap();
        std::fs::write(w.join("1-forest.jpg"), b"jpeg").unwrap();
        std::fs::write(
            w.join("2-moving.png"),
            png_of(64, 64, &[(b"acTL", &[0; 8])]),
        )
        .unwrap();
        let t = own_in(&dir, "forest").unwrap().unwrap();
        let names: Vec<&str> = t
            .pictures
            .iter()
            .map(|p| p.rsplit('/').next().unwrap())
            .collect();
        assert_eq!(names, ["1-forest.jpg"]);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// ADR 0421: a PNG or WebP still in `wallpapers/` is a picture like a
    /// JPEG, in its place; one that moves, is too large or is not the kind
    /// its ending says is passed over and said, never the theme refused.
    #[test]
    fn a_png_or_webp_still_is_a_picture_and_a_bad_one_is_passed_over() {
        use crate::still::tests::{png_of, webp_extended, webp_lossy};
        let src = BUILTIN.iter().find(|(n, _)| *n == "night").unwrap().1;
        let dir = own_dir_with(&[("forest/colors.toml", &renamed(src, "forest"))]);
        let w = dir.join("forest/wallpapers");
        std::fs::create_dir_all(&w).unwrap();
        std::fs::write(w.join("1-forest.jpg"), b"jpeg").unwrap();
        std::fs::write(w.join("2-sea.png"), png_of(3840, 2160, &[])).unwrap();
        std::fs::write(w.join("3-dune.webp"), webp_lossy(1920, 1080)).unwrap();
        std::fs::write(
            w.join("4-moving.png"),
            png_of(64, 64, &[(b"acTL", &[0; 8])]),
        )
        .unwrap();
        std::fs::write(w.join("5-moving.webp"), webp_extended(64, 64, true)).unwrap();
        std::fs::write(w.join("6-huge.png"), png_of(40_000, 40_000, &[])).unwrap();
        std::fs::write(w.join("7-fake.webp"), b"a JPEG really, never a WebP").unwrap();
        let t = own_in(&dir, "forest").unwrap().unwrap();
        let names: Vec<&str> = t
            .pictures
            .iter()
            .map(|p| p.rsplit('/').next().unwrap())
            .collect();
        assert_eq!(names, ["1-forest.jpg", "2-sea.png", "3-dune.webp"]);
        let said = passed_over(&dir.join("forest"));
        assert_eq!(said.len(), 4, "{said:?}");
        for (file, why) in [
            ("4-moving.png", "moving PNG"),
            ("5-moving.webp", "moving WebP"),
            ("6-huge.png", "40000x40000"),
            ("7-fake.webp", "not a WebP"),
        ] {
            assert!(
                said.iter().any(|l| l.contains(file) && l.contains(why)),
                "{file}: {said:?}"
            );
        }
        std::fs::remove_dir_all(&dir).unwrap();
        // Named by the theme's file beside it: a still is its picture; one
        // that moves is none (the colour), not a path to decode.
        let mine = renamed(src, "mine").replace(
            "variant = \"dark\"",
            "variant = \"dark\"\nwallpaper = \"mine.png\"",
        );
        let dir = own_dir_with(&[("mine.toml", &mine)]);
        std::fs::write(dir.join("mine.png"), png_of(800, 600, &[])).unwrap();
        let t = own_in(&dir, "mine").unwrap().unwrap();
        assert_eq!(
            t.picture_path(),
            Some(dir.join("mine.png").display().to_string())
        );
        std::fs::write(dir.join("mine.png"), png_of(8, 8, &[(b"acTL", &[0; 8])])).unwrap();
        let t = own_in(&dir, "mine").unwrap().unwrap();
        assert_eq!(t.picture_path(), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    // ADR 0283: override/ gives whole files for data-only apps; anything
    // that can run is refused, and says why.
    #[test]
    fn override_takes_data_only_files_and_refuses_the_rest() {
        let src = BUILTIN.iter().find(|(n, _)| *n == "night").unwrap().1;
        let dir = own_dir_with(&[
            ("forest/colors.toml", &renamed(src, "forest")),
            ("forest/override/btop.theme", "theme[main_bg]=\"#000000\"\n"),
            ("forest/override/bat.tmTheme", "<plist/>\n"),
        ]);
        let t = own_in(&dir, "forest").unwrap().unwrap();
        assert_eq!(
            crate::render::render(&t, Target::Btop),
            "theme[main_bg]=\"#000000\"\n"
        );
        assert_eq!(crate::render::render(&t, Target::Bat), "<plist/>\n");
        let night = builtin("night").unwrap().unwrap();
        assert_eq!(
            crate::render::render(&t, Target::Foot).replace("forest", "night"),
            crate::render::render(&night, Target::Foot)
        );
        std::fs::remove_dir_all(&dir).unwrap();
        for (bad, says) in [
            ("hyprland.lua", "Lua, which runs"),
            ("hyprlock.conf", "run commands"),
            ("nvim.lua", "Lua, which runs"),
            ("qutebrowser.py", "Python"),
            ("mpv.conf", "scripts"),
            ("fzf", "bind keys"),
            ("notes.txt", "override/ takes only"),
        ] {
            let dir = own_dir_with(&[
                ("forest/colors.toml", &renamed(src, "forest")),
                (&format!("forest/override/{bad}"), "x"),
            ]);
            let e = own_in(&dir, "forest").unwrap().unwrap_err().to_string();
            assert!(e.contains(says) && e.contains(bad), "{bad}: {e}");
            std::fs::remove_dir_all(&dir).unwrap();
        }
        for t in Target::ALL {
            let data = OVERRIDABLE.iter().any(|(o, _)| *o == t);
            assert_eq!(not_overridable(t).is_none(), data, "{}", t.name());
        }
    }

    #[test]
    fn an_override_that_is_a_link_or_holds_nul_is_refused() {
        let src = BUILTIN.iter().find(|(n, _)| *n == "night").unwrap().1;
        let dir = own_dir_with(&[
            ("forest/colors.toml", &renamed(src, "forest")),
            ("forest/override/btop.theme", "a\0b"),
        ]);
        assert!(own_in(&dir, "forest").unwrap().is_err());
        std::fs::remove_file(dir.join("forest/override/btop.theme")).unwrap();
        std::os::unix::fs::symlink("/etc/passwd", dir.join("forest/override/btop.theme")).unwrap();
        assert!(own_in(&dir, "forest").unwrap().is_err());
        std::fs::remove_dir_all(&dir).unwrap();
    }

    // ADR 0283: every string a theme gives is refused before any renderer
    // sees it, so a hostile one never reaches the lock screen's config.
    #[test]
    fn a_theme_with_hostile_strings_is_not_read() {
        let src = BUILTIN.iter().find(|(n, _)| *n == "night").unwrap().1;
        let lines = [
            (
                r#"display_name = "Night""#,
                r#"display_name = "N\"]] os.execute(\"x\")""#,
            ),
            (r#"display_name = "Night""#, r#"display_name = "a\nb""#),
            (
                r#"description = "Night, saffron""#,
                r#"description = "$simurvan_base""#,
            ),
            (
                r#"description = "Night, saffron""#,
                r#"description = "a <b> & c""#,
            ),
            (
                r#"variant = "dark""#,
                "variant = \"dark\"\nwallpaper = \"x.jpg\\npath = /etc/shadow\"",
            ),
            (
                r#"variant = "dark""#,
                "variant = \"dark\"\nwallpaper = \"../../etc/x.jpg\"",
            ),
            (r#"name = "night""#, r#"name = "night\n$x""#),
        ];
        for (from, to) in lines {
            let bad = src.replace(from, to);
            assert_ne!(bad, src, "{to}");
            assert!(Theme::from_toml_str(&bad).is_err(), "{to}");
        }
    }

    // ADR 0283: a picture whose full path could break a config is not
    // given to the shell or the lock screen, and the check says why.
    #[test]
    fn a_picture_path_with_config_syntax_is_not_shown() {
        let mut t = builtin("night").unwrap().unwrap();
        t.pictures = vec!["/home/a b/$x\n/1-x.jpg".into()];
        assert_eq!(t.wallpaper_path(), None);
        assert!(crate::render::render(&t, Target::Hyprlock).contains("$simurvan_wallpaper = \n"));
        assert!(
            t.check()
                .iter()
                .any(|i| i.message.contains("cannot be written safely"))
        );
    }

    // ADR 0252, 0283: a pull request adds a folder to themes/; it must be
    // listed, with its pictures, and hold nothing else.
    #[test]
    fn every_theme_folder_in_the_repository_is_built_in() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../themes");
        let mut folders: Vec<String> = std::fs::read_dir(&dir)
            .unwrap()
            .filter_map(Result::ok)
            .map(|e| {
                assert!(
                    e.path().is_dir(),
                    "{}: themes/ holds folders only",
                    e.path().display()
                );
                e.file_name().to_string_lossy().into_owned()
            })
            .collect();
        folders.sort();
        let mut built: Vec<String> = BUILTIN.iter().map(|(n, _)| (*n).to_owned()).collect();
        built.sort();
        assert_eq!(
            folders, built,
            "add each themes/<name>/ to BUILTIN and BUILTIN_PICTURES (docs/THEMES.md)"
        );
        let mut order: Vec<String> = ROOM_ORDER.iter().map(|n| (*n).to_owned()).collect();
        order.sort();
        assert_eq!(order, built, "ROOM_ORDER names every built-in theme once");
        let mut stems = Vec::new();
        for (n, files) in BUILTIN_PICTURES {
            let folder = dir.join(n);
            let t = Theme::from_folder(&folder).unwrap_or_else(|e| panic!("{n}: {e}"));
            let on_disk: Vec<String> = t
                .pictures
                .iter()
                .map(|p| p.rsplit('/').next().unwrap().to_owned())
                .collect();
            assert_eq!(
                on_disk, files,
                "themes/{n}/wallpapers/ and BUILTIN_PICTURES"
            );
            assert!(
                t.overrides.is_empty(),
                "{n}: a built-in theme renders every file itself"
            );
            assert_eq!(t.colors, builtin(n).unwrap().unwrap().colors);
            // Every colour written out, so a built-in theme never changes
            // when the way seeds grow does (ADR 0283).
            let src = BUILTIN.iter().find(|(b, _)| *b == n).unwrap().1;
            let raw: toml::Table = toml::from_str(src).unwrap();
            let colors = raw.get("colors").and_then(toml::Value::as_table);
            assert_eq!(colors.map(toml::Table::len), Some(13), "{n}: all 13 roles");
            assert!(
                raw.get("terminal").and_then(|t| t.get("ansi")).is_some(),
                "{n}: its 16 terminal colours"
            );
            // ADR 0400: a built-in theme's folder is laid out as one's own:
            // theme.toml and the folders a theme keeps its files in, one
            // file for its colours, nothing scattered beside it.
            for e in std::fs::read_dir(&folder).unwrap().filter_map(Result::ok) {
                let f = e.file_name().to_string_lossy().into_owned();
                assert!(
                    [
                        THEME_FILE,
                        "wallpapers",
                        "backgrounds",
                        "override",
                        "preview.png"
                    ]
                    .contains(&f.as_str())
                        || f.starts_with("intro.")
                        || f.starts_with("loop."),
                    "themes/{n}/{f} is not part of a theme"
                );
            }
            for f in files {
                let (_, stem) = safe::picture_file(f).unwrap();
                assert!(!stems.contains(&stem), "{stem}.jpg is two themes' picture");
                stems.push(stem);
            }
        }
        assert!(
            BUILTIN
                .iter()
                .zip(BUILTIN_PICTURES)
                .all(|((a, _), (b, _))| *a == b)
        );
    }

    #[test]
    fn contrast_extremes() {
        let black = Rgb(0, 0, 0);
        let white = Rgb(255, 255, 255);
        assert!((black.contrast(white) - 21.0).abs() < 1e-9);
        assert!((white.contrast(white) - 1.0).abs() < 1e-9);
    }

    #[test]
    fn hex_parsing() {
        assert_eq!("#1D44C2".parse::<Rgb>(), Ok(Rgb(0x1D, 0x44, 0xC2)));
        assert!("1D44C2".parse::<Rgb>().is_err());
        assert!("#1D44C".parse::<Rgb>().is_err());
        assert!("#GGGGGG".parse::<Rgb>().is_err());
        assert_eq!(Rgb(0x1D, 0x44, 0xC2).to_string(), "#1D44C2");
    }

    #[test]
    fn under_glass_every_builtin_reads_on_its_see_through_surfaces() {
        // ADR 0378: at the old opacity (0.70 dark) muted on Night was
        // 1.9:1 over white; at Glass's opacity now every word reads on
        // every surface over white and over black once settled, and only
        // words move, by lightness alone.
        for (name, _) in BUILTIN {
            let plain = builtin(name).unwrap().unwrap();
            let mut glassy = plain.clone();
            glassy.glass = true;
            glassy.settle_choices(false);
            let issues = glassy.check();
            assert!(issues.is_empty(), "{name} under Glass: {issues:?}");
            let (before, after) = (&plain.colors, &glassy.colors);
            assert_eq!(
                (before.base, before.surface, before.raised, before.border),
                (after.base, after.surface, after.raised, after.border),
                "{name}: the grounds stay"
            );
            for (was, now) in [
                (before.text, after.text),
                (before.subtext, after.subtext),
                (before.muted, after.muted),
                (before.accent, after.accent),
                (before.danger, after.danger),
            ] {
                let (old, new) = (seed::to_oklch(was), seed::to_oklch(now));
                if was != now && old.c > 0.02 {
                    let dh = ((new.h - old.h + 540.0) % 360.0 - 180.0).abs();
                    assert!(dh < 6.0, "{name}: {was} -> {now} kept its hue");
                }
            }
            // Off, nothing is checked on glass and nothing moves.
            let mut off = plain.clone();
            off.settle_choices(false);
            assert_eq!(off.colors, plain.colors, "{name}");
        }
    }

    #[test]
    fn under_glass_the_apps_pairs_read_with_the_window_see_through() {
        // Greptile on #465 (ADR 0378): an application window is
        // see-through words and all, so Night's danger on the editor's
        // diagnostic tint read 5.3:1 whole but 4.2:1 over white at the
        // unfocused window's 0.9. Every editor and app pair, both colours
        // blended, reads once settled.
        let a = GLASS_WINDOW_INACTIVE;
        for (name, _) in BUILTIN {
            let mut glassy = builtin(name).unwrap().unwrap();
            glassy.glass = true;
            glassy.settle_choices(false);
            let pairs = crate::nvim::pairs(&glassy)
                .into_iter()
                .chain(crate::apps::pairs(&glassy));
            for (what, f, b) in pairs {
                for back in [Rgb(255, 255, 255), Rgb(0, 0, 0)] {
                    let r = f.over(back, a).contrast(b.over(back, a));
                    assert!(r >= MIN_TEXT_CONTRAST, "{name}: {what} over {back}: {r:.2}");
                }
            }
        }
    }

    #[test]
    fn settling_the_choices_keeps_each_colours_own_hue() {
        // CodeRabbit on #465 (ADR 0378): each step read the colour back
        // from its bytes, so rounding and the sRGB limit carried from step
        // to step and Lapis's accent drifted from 267.0 to 269.7 degrees.
        // Now every moved colour is its first hue and chroma at the new
        // lightness, chroma lost only where sRGB cannot hold it.
        for (name, _) in BUILTIN {
            let plain = builtin(name).unwrap().unwrap();
            let mut glassy = plain.clone();
            glassy.glass = true;
            glassy.settle_choices(false);
            let pairs = roles_mut(&mut plain.colors.clone())
                .map(|c| *c)
                .into_iter()
                .zip(roles_mut(&mut glassy.colors.clone()).map(|c| *c));
            for (was, now) in pairs.filter(|(was, now)| was != now) {
                let (old, new) = (seed::to_oklch(was), seed::to_oklch(now));
                let want = seed::from_oklch(seed::Lch { l: new.l, ..old });
                let gap = |a: Rgb, b: Rgb| {
                    [a.0.abs_diff(b.0), a.1.abs_diff(b.1), a.2.abs_diff(b.2)]
                        .into_iter()
                        .max()
                        .unwrap_or(0)
                };
                assert!(
                    gap(now, want) <= 1,
                    "{name}: {was} -> {now}, its own hue and chroma at that lightness is {want}"
                );
            }
        }
    }

    #[test]
    fn the_focused_windows_border_is_held_to_three_to_one() {
        // WCAG 1.4.11 (ADR 0378): the focused window's border on the base.
        let mut t = builtin("night").unwrap().unwrap();
        assert_eq!(t.check(), Vec::<Issue>::new());
        assert_eq!(t.active_border(), t.colors.accent);
        assert_eq!(t.inactive_border(), t.colors.border);
        t.colors.accent = t.colors.border;
        let issues = t.check();
        assert!(
            issues
                .iter()
                .any(|i| i.message.contains("active window border")
                    && i.message.contains("needs 3:1")),
            "{issues:?}"
        );
    }

    #[test]
    fn a_colour_over_another_is_blended_by_bytes() {
        let w = Rgb(255, 255, 255);
        assert_eq!(Rgb(0, 0, 0).over(w, 1.0), Rgb(0, 0, 0));
        assert_eq!(Rgb(0, 0, 0).over(w, 0.0), w);
        assert_eq!(Rgb(0, 100, 200).over(w, 0.5), Rgb(128, 178, 228));
    }
}
