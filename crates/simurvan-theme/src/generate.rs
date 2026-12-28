//! A whole theme from one colour, or from a picture (ADR 0354).
//!
//! From one seed colour: the base takes the seed's hue at a fixed
//! lightness (dark 0.20, light 0.97) and a little of its chroma, the text
//! sits at the far end of lightness in the same hue, and the seed is the
//! accent; [`crate::manifest::Manifest::to_theme`] then grows every other
//! role (ADR 0283) and holds text to 7:1 and every other word to 4.5:1.
//! From a picture: its pixels are clustered in `OKLab` (k-means, five
//! clusters); the most vivid cluster of any weight becomes the accent and
//! the darkest gives the base its hue.

use crate::manifest::{Background, Manifest, Seeds};
use crate::motion::MotionPrefs;
use crate::seed::{Lch, from_oklch, to_oklch};
use crate::{Rgb, Variant};
use std::collections::BTreeMap;

/// A theme's name as shown, from its name: "forest-night" is "Forest Night".
pub fn shown_name(name: &str) -> String {
    name.split('-')
        .filter(|w| !w.is_empty())
        .map(|w| {
            let mut c = w.chars();
            c.next()
                .map(|f| f.to_ascii_uppercase().to_string() + c.as_str())
                .unwrap_or_default()
        })
        .collect::<Vec<_>>()
        .join(" ")
}

/// The manifest of a theme grown from `seed` (the accent); `base_hint`,
/// when given, lends the base its hue and some chroma.
pub fn from_seed(name: &str, seed: Rgb, base_hint: Option<Rgb>, variant: Variant) -> Manifest {
    let s = to_oklch(seed);
    let h = base_hint.map_or(s, to_oklch);
    let dark = variant == Variant::Dark;
    let base = from_oklch(Lch {
        l: if dark { 0.20 } else { 0.97 },
        c: (h.c * 0.5).min(if dark { 0.04 } else { 0.02 }),
        h: h.h,
    });
    let text = from_oklch(Lch {
        l: if dark { 0.95 } else { 0.22 },
        c: (s.c * 0.15).min(0.02),
        h: s.h,
    });
    Manifest {
        name: name.to_owned(),
        display_name: shown_name(name),
        version: "1.0.0".into(),
        author: "You".into(),
        variant,
        seed: Seeds {
            accent: seed,
            base,
            text,
        },
        colors: BTreeMap::new(),
        background: Background::Still { path: None },
        motion: MotionPrefs::default(),
    }
}

#[derive(Clone, Copy)]
struct Lab {
    l: f64,
    a: f64,
    b: f64,
}

fn lab(c: Rgb) -> Lab {
    let x = to_oklch(c);
    let (sin, cos) = x.h.to_radians().sin_cos();
    Lab {
        l: x.l,
        a: x.c * cos,
        b: x.c * sin,
    }
}

fn rgb(x: Lab) -> Rgb {
    let h = x.b.atan2(x.a).to_degrees();
    from_oklch(Lch {
        l: x.l,
        c: x.a.hypot(x.b),
        h: if h < 0.0 { h + 360.0 } else { h },
    })
}

fn dist(p: Lab, q: Lab) -> f64 {
    (p.l - q.l).powi(2) + (p.a - q.a).powi(2) + (p.b - q.b).powi(2)
}

/// The accent and the base seeds of a picture's pixels: `OKLab` k-means
/// with five clusters started at lightness quantiles (so the same picture
/// always gives the same theme). Night and saffron when there are none.
#[allow(clippy::cast_precision_loss)] // pixel counts far below 2^52
pub fn seeds_from_pixels(pixels: &[Rgb]) -> (Rgb, Rgb) {
    if pixels.is_empty() {
        return (Rgb(0xD9, 0xB6, 0x6C), Rgb(0x14, 0x17, 0x1D));
    }
    let mut pts: Vec<Lab> = pixels.iter().map(|c| lab(*c)).collect();
    pts.sort_by(|p, q| p.l.total_cmp(&q.l));
    let k = 5.min(pts.len());
    let n = pts.len();
    let mut centres: Vec<Lab> = (0..k).map(|i| pts[(2 * i + 1) * n / (2 * k)]).collect();
    let mut weight = vec![0_usize; k];
    for _ in 0..12 {
        let mut sum = vec![(0.0, 0.0, 0.0); k];
        weight = vec![0; k];
        for p in &pts {
            let j = (0..k)
                .min_by(|&x, &y| dist(*p, centres[x]).total_cmp(&dist(*p, centres[y])))
                .unwrap_or(0);
            sum[j].0 += p.l;
            sum[j].1 += p.a;
            sum[j].2 += p.b;
            weight[j] += 1;
        }
        for j in 0..k {
            if weight[j] > 0 {
                let w = weight[j] as f64;
                centres[j] = Lab {
                    l: sum[j].0 / w,
                    a: sum[j].1 / w,
                    b: sum[j].2 / w,
                };
            }
        }
    }
    let alive: Vec<usize> = (0..k).filter(|&j| weight[j] * 50 >= n).collect();
    let chroma = |j: &usize| centres[*j].a.hypot(centres[*j].b);
    let accent = alive
        .iter()
        .max_by(|x, y| chroma(x).total_cmp(&chroma(y)))
        .map_or(centres[0], |&j| centres[j]);
    let base = alive
        .iter()
        .min_by(|x, y| centres[**x].l.total_cmp(&centres[**y].l))
        .map_or(centres[0], |&j| centres[j]);
    (rgb(accent), rgb(base))
}
