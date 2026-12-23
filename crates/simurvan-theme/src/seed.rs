//! A theme grown from a few seeds (ADR 0283).
//!
//! `[seed]` names three colours (`base`, `text`, `accent`), two more if the
//! person wants them (`second`, the project colour, and `danger`) and the
//! theme's `mode`. Every role the theme leaves out of `[colors]`, and the
//! terminal's sixteen colours when it gives no `[terminal]`, is grown from
//! them in OKLCH: hue and chroma come from the seeds, lightness is stepped
//! from the base. Then each colour that is read as text has its lightness
//! moved, and only its lightness, until it meets the contrast rules of
//! `simurvan theme check`. A value written in `[colors]` or `[terminal]` is
//! kept exactly as written.

use crate::{Colors, MIN_TEXT_CONTRAST, Rgb, Terminal, Variant};
use serde::{Deserialize, Serialize};

/// The seeds of a theme (ADR 0283).
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Seed {
    /// The back of everything: `base`, and the surfaces stepped from it.
    pub base: Rgb,
    /// Words: `text`, and the quieter `subtext` and `muted`.
    pub text: Rgb,
    /// What is chosen: `accent`, and the fill behind it.
    pub accent: Rgb,
    /// The second voice (`turquoise`, a project's colour); a turquoise of
    /// the accent's strength when not given.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub second: Option<Rgb>,
    /// What cannot be undone; a red of the accent's strength when not given.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub danger: Option<Rgb>,
    /// `dark` (light words on a dark base) or `light`.
    pub mode: Variant,
}

/// Every colour role, each one given or not (ADR 0283): `[colors]` in a
/// theme that has seeds may name any of them, or none.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PartialColors {
    pub base: Option<Rgb>,
    pub surface: Option<Rgb>,
    pub raised: Option<Rgb>,
    pub border: Option<Rgb>,
    pub text: Option<Rgb>,
    pub subtext: Option<Rgb>,
    pub muted: Option<Rgb>,
    pub accent: Option<Rgb>,
    pub accent_soft: Option<Rgb>,
    pub turquoise: Option<Rgb>,
    pub success: Option<Rgb>,
    pub warning: Option<Rgb>,
    pub danger: Option<Rgb>,
}

impl PartialColors {
    /// All thirteen, when every one is given.
    pub fn complete(&self) -> Option<Colors> {
        Some(Colors {
            base: self.base?,
            surface: self.surface?,
            raised: self.raised?,
            border: self.border?,
            text: self.text?,
            subtext: self.subtext?,
            muted: self.muted?,
            accent: self.accent?,
            accent_soft: self.accent_soft?,
            turquoise: self.turquoise?,
            success: self.success?,
            warning: self.warning?,
            danger: self.danger?,
        })
    }

    /// The roles not given, by name.
    pub fn missing(&self) -> Vec<&'static str> {
        [
            ("base", self.base),
            ("surface", self.surface),
            ("raised", self.raised),
            ("border", self.border),
            ("text", self.text),
            ("subtext", self.subtext),
            ("muted", self.muted),
            ("accent", self.accent),
            ("accent_soft", self.accent_soft),
            ("turquoise", self.turquoise),
            ("success", self.success),
            ("warning", self.warning),
            ("danger", self.danger),
        ]
        .into_iter()
        .filter_map(|(n, v)| v.is_none().then_some(n))
        .collect()
    }
}

/// A colour in OKLCH: lightness 0..=1, chroma, hue in degrees.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Lch {
    pub l: f64,
    pub c: f64,
    pub h: f64,
}

fn to_linear(v: u8) -> f64 {
    let c = f64::from(v) / 255.0;
    if c <= 0.040_45 {
        c / 12.92
    } else {
        ((c + 0.055) / 1.055).powf(2.4)
    }
}

fn from_linear(v: f64) -> f64 {
    if v <= 0.003_130_8 {
        12.92 * v
    } else {
        1.055 * v.powf(1.0 / 2.4) - 0.055
    }
}

/// OKLCH of an sRGB colour (Björn Ottosson's `OKLab`).
#[allow(clippy::many_single_char_names)] // the formulas' own names
pub fn to_oklch(c: Rgb) -> Lch {
    let (r, g, b) = (to_linear(c.0), to_linear(c.1), to_linear(c.2));
    let l = 0.412_221_470_8 * r + 0.536_332_536_3 * g + 0.051_445_992_9 * b;
    let m = 0.211_903_498_2 * r + 0.680_699_545_1 * g + 0.107_396_956_6 * b;
    let s = 0.088_302_461_9 * r + 0.281_718_837_6 * g + 0.629_978_700_5 * b;
    let (l, m, s) = (l.cbrt(), m.cbrt(), s.cbrt());
    let ll = 0.210_454_255_3 * l + 0.793_617_785 * m - 0.004_072_046_8 * s;
    let a = 1.977_998_495_1 * l - 2.428_592_205 * m + 0.450_593_709_9 * s;
    let bb = 0.025_904_037_1 * l + 0.782_771_766_2 * m - 0.808_675_766 * s;
    let h = bb.atan2(a).to_degrees();
    Lch {
        l: ll,
        c: a.hypot(bb),
        h: if h < 0.0 { h + 360.0 } else { h },
    }
}

/// Linear sRGB of an OKLCH colour, possibly outside 0..=1.
#[allow(clippy::many_single_char_names)] // the formulas' own names
fn linear_of(c: Lch) -> [f64; 3] {
    let (a, b) = (c.c * c.h.to_radians().cos(), c.c * c.h.to_radians().sin());
    let l = c.l + 0.396_337_777_4 * a + 0.215_803_757_3 * b;
    let m = c.l - 0.105_561_345_8 * a - 0.063_854_172_8 * b;
    let s = c.l - 0.089_484_177_5 * a - 1.291_485_548 * b;
    let (l, m, s) = (l * l * l, m * m * m, s * s * s);
    [
        4.076_741_662_1 * l - 3.307_711_591_3 * m + 0.230_969_929_2 * s,
        -1.268_438_004_6 * l + 2.609_757_401_1 * m - 0.341_319_396_5 * s,
        -0.004_196_086_3 * l - 0.703_418_614_7 * m + 1.707_614_701 * s,
    ]
}

fn in_gamut(c: Lch) -> bool {
    linear_of(c)
        .iter()
        .all(|v| (-1e-6..=1.0 + 1e-6).contains(v))
}

/// The sRGB colour of an OKLCH one; a colour outside sRGB keeps its
/// lightness and hue and loses chroma until it fits.
pub fn from_oklch(c: Lch) -> Rgb {
    let mut c = Lch {
        l: c.l.clamp(0.0, 1.0),
        c: c.c.max(0.0),
        h: c.h,
    };
    if !in_gamut(c) {
        let (mut lo, mut hi) = (0.0, c.c);
        for _ in 0..24 {
            let mid = f64::midpoint(lo, hi);
            if in_gamut(Lch { c: mid, ..c }) {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        c.c = lo;
    }
    let byte = |v: f64| {
        let x = (from_linear(v.clamp(0.0, 1.0)) * 255.0).round();
        // In 0..=255 after the clamp; the cast cannot truncate.
        #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
        let b = x.clamp(0.0, 255.0) as u8;
        b
    };
    let [r, g, b] = linear_of(c);
    Rgb(byte(r), byte(g), byte(b))
}

/// A little over the rule, so a colour that just reaches it still does
/// after another tool rounds it.
const MARGIN: f64 = 0.02;

/// `start` with its lightness moved toward `light` (true: lighter) until
/// it reads on every one of `grounds`; as far as it can go when it never
/// does (the check then says so).
pub fn readable(start: Lch, grounds: &[Rgb], light: bool) -> Rgb {
    let mut c = start;
    loop {
        let rgb = from_oklch(c);
        let ok = grounds
            .iter()
            .all(|g| rgb.contrast(*g) >= MIN_TEXT_CONTRAST + MARGIN);
        let at_end = if light { c.l >= 1.0 } else { c.l <= 0.0 };
        if ok || at_end {
            return rgb;
        }
        c.l = (c.l + if light { 0.005 } else { -0.005 }).clamp(0.0, 1.0);
    }
}

/// `start` with its lightness moved toward `light` until `fg` reads on it.
fn ground_for(start: Lch, fg: Rgb, light: bool) -> Rgb {
    let mut c = start;
    loop {
        let rgb = from_oklch(c);
        let at_end = if light { c.l >= 1.0 } else { c.l <= 0.0 };
        if fg.contrast(rgb) >= MIN_TEXT_CONTRAST + MARGIN || at_end {
            return rgb;
        }
        c.l = (c.l + if light { 0.005 } else { -0.005 }).clamp(0.0, 1.0);
    }
}

fn lerp(a: f64, b: f64, t: f64) -> f64 {
    a + (b - a) * t
}

/// The hues the status colours and the terminal take when no seed names
/// them, in OKLCH degrees.
const HUE_RED: f64 = 28.0;
const HUE_GREEN: f64 = 150.0;
const HUE_YELLOW: f64 = 80.0;
const HUE_BLUE: f64 = 255.0;
const HUE_MAGENTA: f64 = 325.0;
const HUE_CYAN: f64 = 190.0;

/// Every colour role of a theme with seeds: the ones `given` as written,
/// the rest grown from `seed` (ADR 0283).
pub fn colors(seed: &Seed, given: &PartialColors) -> Colors {
    let dark = seed.mode == Variant::Dark;
    // Toward the words: lighter on a dark theme, darker on a light one.
    let up = if dark { 1.0 } else { -1.0 };
    let b = to_oklch(seed.base);
    let step = |dl: f64| {
        from_oklch(Lch {
            l: b.l + up * dl,
            ..b
        })
    };
    let base = given.base.unwrap_or(seed.base);
    let surface = given.surface.unwrap_or_else(|| step(0.025));
    let raised = given.raised.unwrap_or_else(|| step(0.06));
    let border = given.border.unwrap_or_else(|| step(0.14));
    let grounds = [base, surface, raised];
    let as_text = |c: Lch| readable(c, &grounds, dark);

    let t = to_oklch(seed.text);
    let text = given.text.unwrap_or_else(|| as_text(t));
    let tl = to_oklch(text);
    let quieter = |k: f64| Lch {
        l: lerp(tl.l, b.l, k),
        c: lerp(tl.c, b.c, k),
        h: tl.h,
    };
    let subtext = given.subtext.unwrap_or_else(|| as_text(quieter(0.22)));
    let muted = given.muted.unwrap_or_else(|| as_text(quieter(0.4)));

    let a = to_oklch(seed.accent);
    let accent = given.accent.unwrap_or_else(|| as_text(a));
    let al = to_oklch(accent);
    let accent_soft = given.accent_soft.unwrap_or_else(|| {
        ground_for(
            Lch {
                l: b.l + up * 0.1,
                c: (a.c * 0.4).min(0.06),
                h: a.h,
            },
            text,
            !dark,
        )
    });
    // The other voices take the accent's strength, within reason.
    let strength = a.c.clamp(0.07, 0.14);
    let voice = |h: f64| Lch {
        l: al.l,
        c: strength,
        h,
    };
    let turquoise = given
        .turquoise
        .unwrap_or_else(|| as_text(seed.second.map_or_else(|| voice(HUE_CYAN), to_oklch)));
    let success = given.success.unwrap_or_else(|| as_text(voice(HUE_GREEN)));
    let warning = given.warning.unwrap_or_else(|| as_text(voice(HUE_YELLOW)));
    let danger = given
        .danger
        .unwrap_or_else(|| as_text(seed.danger.map_or_else(|| voice(HUE_RED), to_oklch)));
    Colors {
        base,
        surface,
        raised,
        border,
        text,
        subtext,
        muted,
        accent,
        accent_soft,
        turquoise,
        success,
        warning,
        danger,
    }
}

/// The terminal's sixteen colours grown from a theme's roles (ADR 0283):
/// red, green and yellow are danger, success and warning, cyan is the
/// second voice, blue and magenta take the accent's strength; the bright
/// ones a step toward the words. Every one read as text reads on every
/// background.
pub fn terminal(c: &Colors, mode: Variant) -> Terminal {
    let dark = mode == Variant::Dark;
    let up = if dark { 1.0 } else { -1.0 };
    let grounds = [c.base, c.surface, c.raised];
    let strength = to_oklch(c.accent).c.clamp(0.07, 0.14);
    let al = to_oklch(c.accent).l;
    let blue = readable(
        Lch {
            l: al,
            c: strength,
            h: HUE_BLUE,
        },
        &grounds,
        dark,
    );
    let magenta = readable(
        Lch {
            l: al,
            c: strength,
            h: HUE_MAGENTA,
        },
        &grounds,
        dark,
    );
    let normal = [c.danger, c.success, c.warning, blue, magenta, c.turquoise];
    let bright = normal.map(|x| {
        let l = to_oklch(x);
        readable(
            Lch {
                l: l.l + up * 0.06,
                ..l
            },
            &grounds,
            dark,
        )
    });
    let (black, white, bright_white) = if dark {
        (c.raised, c.subtext, c.text)
    } else {
        (c.text, c.raised, c.surface)
    };
    Terminal {
        ansi: [
            black,
            normal[0],
            normal[1],
            normal[2],
            normal[3],
            normal[4],
            normal[5],
            white,
            c.muted,
            bright[0],
            bright[1],
            bright[2],
            bright[3],
            bright[4],
            bright[5],
            bright_white,
        ],
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::expect_used)]
    use super::*;

    #[test]
    fn oklch_goes_there_and_back() {
        for hex in [
            "#000000", "#FFFFFF", "#14171D", "#D9B66C", "#1D44C2", "#B3261E", "#5FC4B8",
        ] {
            let c: Rgb = hex.parse().unwrap();
            assert_eq!(from_oklch(to_oklch(c)), c, "{hex}");
        }
        let w = to_oklch(Rgb(255, 255, 255));
        assert!((w.l - 1.0).abs() < 1e-3 && w.c < 1e-3);
    }

    #[test]
    fn a_colour_outside_srgb_keeps_its_lightness_and_hue() {
        let c = from_oklch(Lch {
            l: 0.7,
            c: 0.5,
            h: 150.0,
        });
        let back = to_oklch(c);
        assert!((back.l - 0.7).abs() < 0.01, "{back:?}");
        assert!((back.h - 150.0).abs() < 2.0, "{back:?}");
    }

    #[test]
    fn readable_moves_lightness_only_until_it_reads() {
        let bg: Rgb = "#14171D".parse().unwrap();
        let dim = to_oklch("#3A4A70".parse().unwrap());
        let r = readable(dim, &[bg], true);
        assert!(r.contrast(bg) >= MIN_TEXT_CONTRAST);
        let rl = to_oklch(r);
        assert!((rl.h - dim.h).abs() < 3.0, "{rl:?} {dim:?}");
        assert!(rl.l > dim.l);
    }
}
