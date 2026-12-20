//! Theme model and accessibility checks.
//!
//! A theme is a small TOML file of semantic color tokens and shape values.
//! Components never use raw colors; they use tokens (`text`, `accent`, ...),
//! so every theme works everywhere. [`Theme::check`] enforces that every text
//! token reaches WCAG AA contrast on every background token.

use serde::{Deserialize, Serialize};
use std::fmt;
use std::path::{Path, PathBuf};
use std::str::FromStr;

pub mod apps;
pub mod nvim;
pub mod render;

/// Themes shipped with Simurvan, embedded at build time.
pub const BUILTIN: [(&str, &str); 10] = [
    ("calm", include_str!("../../../themes/calm.toml")),
    ("valley", include_str!("../../../themes/valley.toml")),
    ("porcelain", include_str!("../../../themes/porcelain.toml")),
    ("sunrise", include_str!("../../../themes/sunrise.toml")),
    ("lapis", include_str!("../../../themes/lapis.toml")),
    ("soar", include_str!("../../../themes/soar.toml")),
    ("dawn", include_str!("../../../themes/dawn.toml")),
    ("night", include_str!("../../../themes/night.toml")),
    ("sunset", include_str!("../../../themes/sunset.toml")),
    ("lagoon", include_str!("../../../themes/lagoon.toml")),
];

/// WCAG 2.x AA minimum for normal text.
pub const MIN_TEXT_CONTRAST: f64 = 4.5;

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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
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
#[serde(deny_unknown_fields)]
pub struct Theme {
    pub name: String,
    pub display_name: String,
    pub variant: Variant,
    /// A few words on the theme's look (ADR 0251), shown under its name
    /// in the Themes room: "Ember dusk, coral".
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    /// The theme's own picture (ADR 0231): a file name in
    /// `/usr/share/simurvan/wallpapers`, shown on the desktop when the
    /// person chose none. A theme without one shows its base colour.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wallpaper: Option<String>,
    pub colors: Colors,
    pub shape: Shape,
    pub terminal: Terminal,
    /// The folder a person's own theme was read from (ADR 0252); `None`
    /// for a built-in theme. Its picture is looked for there first.
    #[serde(skip)]
    pub dir: Option<PathBuf>,
}

/// Where the themes' pictures are installed.
pub const WALLPAPER_DIR: &str = "/usr/share/simurvan/wallpapers";

#[derive(Debug, thiserror::Error)]
pub enum ThemeError {
    #[error("theme parse error: {0}")]
    Parse(#[from] Box<toml::de::Error>),
    /// A person's own theme file could not be read (ADR 0252).
    #[error("{path}: {why}")]
    Read { path: String, why: String },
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
    /// Parse a theme file.
    ///
    /// # Errors
    /// Fails on malformed TOML, unknown keys or bad colors.
    pub fn from_toml_str(s: &str) -> Result<Self, ThemeError> {
        toml::from_str(s).map_err(|e| ThemeError::Parse(Box::new(e)))
    }

    /// Check contrast and consistency. An empty result means the theme is
    /// shippable.
    pub fn check(&self) -> Vec<Issue> {
        let c = &self.colors;
        let mut out = Vec::new();
        let backgrounds = [
            ("base", c.base),
            ("surface", c.surface),
            ("raised", c.raised),
        ];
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
            for (bn, b) in backgrounds {
                let r = t.contrast(b);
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
            for (bn, b) in backgrounds {
                let r = t.contrast(b);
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
        if c.text.contrast(c.accent_soft) < MIN_TEXT_CONTRAST {
            out.push(Issue {
                message: format!(
                    "{}: text on accent_soft (selection) is unreadable",
                    self.name
                ),
            });
        }
        let light_bg = c.base.luminance() > c.text.luminance();
        if light_bg != (self.variant == Variant::Light) {
            out.push(Issue {
                message: format!("{}: variant does not match its colors", self.name),
            });
        }
        if let Some(w) = &self.wallpaper {
            let plain = !w.is_empty()
                && std::path::Path::new(w)
                    .extension()
                    .is_some_and(|e| e == "jpg")
                && w.chars()
                    .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_' || c == '.')
                && !w.starts_with('.');
            if !plain {
                out.push(Issue {
                    message: format!(
                        "{}: wallpaper `{w}` must be a plain .jpg file name, beside the theme's file or in {WALLPAPER_DIR}",
                        self.name
                    ),
                });
            }
        }
        // The editor's own pairs (ADR 0235): every highlight group that
        // draws text, on the background it is drawn on.
        out.extend(crate::nvim::issues(self));
        // Every other app's (ADR 0237): GTK, btop, bat, fzf, LazyGit, mpv.
        out.extend(crate::apps::issues(self));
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
    BUILTIN
        .iter()
        .find(|(n, _)| *n == name)
        .map(|(_, src)| Theme::from_toml_str(src))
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

/// A name a person's own theme may have (ADR 0252): a lowercase letter,
/// then lowercase letters, digits or dashes, at most 32, and no built-in
/// theme's name (an earlier one included).
pub fn own_name_ok(name: &str) -> bool {
    let mut chars = name.chars();
    chars.next().is_some_and(|c| c.is_ascii_lowercase())
        && name.len() <= 32
        && name
            .chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
        && !name.ends_with('-')
        && !BUILTIN.iter().any(|(n, _)| *n == name)
        && !RENAMED.iter().any(|(old, _)| *old == name)
}

/// The names of a person's own themes in `dir`, sorted: every
/// `<name>.toml` whose name may be one (ADR 0252).
pub fn own_names_in(dir: &Path) -> Vec<String> {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut names: Vec<String> = entries
        .filter_map(Result::ok)
        .filter_map(|e| {
            let p = e.path();
            if p.extension()? != "toml" || !p.is_file() {
                return None;
            }
            let stem = p.file_stem()?.to_str()?.to_owned();
            own_name_ok(&stem).then_some(stem)
        })
        .collect();
    names.sort();
    names
}

/// A person's own theme from `dir` by name (ADR 0252), `None` when it has
/// no file there. The file names itself: its `name` is the file's.
pub fn own_in(dir: &Path, name: &str) -> Option<Result<Theme, ThemeError>> {
    if !own_name_ok(name) {
        return None;
    }
    let path = dir.join(format!("{name}.toml"));
    if !path.is_file() {
        return None;
    }
    let shown = path.display().to_string();
    let text = match std::fs::read_to_string(&path) {
        Ok(t) => t,
        Err(e) => {
            return Some(Err(ThemeError::Read {
                path: shown,
                why: e.to_string(),
            }));
        }
    };
    Some(Theme::from_toml_str(&text).and_then(|mut t| {
        if t.name != name {
            return Err(ThemeError::Name {
                path: shown,
                name: t.name,
                stem: name.to_owned(),
            });
        }
        t.dir = Some(dir.to_path_buf());
        Ok(t)
    }))
}

/// A theme by name (ADR 0252): a built-in one (an earlier name too), else
/// one of the person's own.
pub fn find(name: &str) -> Option<Result<Theme, ThemeError>> {
    builtin(name).or_else(|| own_in(&own_dir()?, name))
}

impl Theme {
    /// The theme's picture as a full path (ADR 0231, 0252): a person's own
    /// theme's picture beside its file when it is there, else the
    /// installed pictures' folder (so their theme can wear one of ours).
    pub fn wallpaper_path(&self) -> Option<String> {
        let w = self.wallpaper.as_deref()?;
        if let Some(dir) = &self.dir {
            let beside = dir.join(w);
            if beside.is_file() {
                return Some(beside.display().to_string());
            }
        }
        Some(format!("{WALLPAPER_DIR}/{w}"))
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
            std::fs::write(dir.join(name), text).unwrap();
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
    fn an_own_theme_never_takes_a_built_in_name() {
        for (n, _) in BUILTIN {
            assert!(!own_name_ok(n), "{n}");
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
        assert_eq!(
            t.wallpaper_path().unwrap(),
            format!("{WALLPAPER_DIR}/valley.jpg")
        );
        let b = builtin("sunset").unwrap().unwrap();
        assert_eq!(
            b.wallpaper_path().unwrap(),
            format!("{WALLPAPER_DIR}/sunset.jpg")
        );
        assert_eq!(builtin("night").unwrap().unwrap().wallpaper_path(), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    // ADR 0252: a pull request adds a file to themes/; it must be listed.
    #[test]
    fn every_theme_file_in_the_repository_is_built_in() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../themes");
        let mut files: Vec<String> = std::fs::read_dir(&dir)
            .unwrap()
            .filter_map(Result::ok)
            .filter_map(|e| {
                let p = e.path();
                (p.extension()? == "toml").then(|| p.file_stem()?.to_str().map(str::to_owned))?
            })
            .collect();
        files.sort();
        let mut built: Vec<String> = BUILTIN.iter().map(|(n, _)| (*n).to_owned()).collect();
        built.sort();
        assert_eq!(
            files, built,
            "add each themes/<name>.toml to BUILTIN (docs/THEMES.md)"
        );
        for (n, src) in BUILTIN {
            let t = Theme::from_toml_str(src).unwrap();
            assert_eq!(t.name, n, "themes/{n}.toml names itself {}", t.name);
        }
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
}
