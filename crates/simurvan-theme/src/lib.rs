//! Theme model and accessibility checks.
//!
//! A theme is a small TOML file of semantic color tokens and shape values.
//! Components never use raw colors; they use tokens (`text`, `accent`, ...),
//! so every theme works everywhere. [`Theme::check`] enforces that every text
//! token reaches WCAG AA contrast on every background token.

use serde::{Deserialize, Serialize};
use std::fmt;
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
}

/// Where the themes' pictures are installed.
pub const WALLPAPER_DIR: &str = "/usr/share/simurvan/wallpapers";

#[derive(Debug, thiserror::Error)]
pub enum ThemeError {
    #[error("theme parse error: {0}")]
    Parse(#[from] Box<toml::de::Error>),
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
                        "{}: wallpaper `{w}` must be a plain .jpg file name in {WALLPAPER_DIR}",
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

#[cfg(test)]
mod tests {
    use super::*;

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
