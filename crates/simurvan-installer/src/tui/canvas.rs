//! Quadrant sub-cells (ADR 0084): a canvas twice as wide and twice as tall
//! as the cells under it, painted with the console font's quadrant glyphs
//! (`packaging/console-font/make.py` adds them). The Simurgh is drawn here,
//! so it moves by half a cell and its edges are shaded, not stepped.
//!
//! Each sub-cell holds a tone on one gold ramp. A cell takes one colour, so
//! a cell whose sub-cells differ is drawn in the brighter ones (a ghost
//! sub-cell beside a lit one is left out) at their mean tone.

use super::theme::{EMBER, GILT, HAIRLINE, LINEN, NIGHT, PALETTE, SAFFRON};
use ratatui::buffer::Buffer;
use ratatui::layout::Rect;
use ratatui::style::Color;

/// Nothing drawn.
pub const NONE: u8 = 0;
/// The outline of what has not gathered yet.
pub const GHOST: u8 = 1;
/// The gold ramp, darkest to brightest.
pub const DIM: u8 = 2;
pub const EMBERED: u8 = 3;
pub const GOLD: u8 = 4;
pub const BRIGHT: u8 = 5;
pub const LIGHT: u8 = 6;

/// Each tone in RGB (a terminal with true colour) and as the console slot
/// it falls back to: Simurvan's own palette, set by `theme::set_palette`.
pub const RAMP: [(u8, u8, u8, Color); 7] = [
    (0x1A, 0x1D, 0x24, NIGHT),
    (0x34, 0x3A, 0x46, HAIRLINE),
    (0x6E, 0x5B, 0x37, EMBER),
    (0xA8, 0x89, 0x4A, EMBER),
    (0xD9, 0xB6, 0x6C, SAFFRON),
    (0xF0, 0xD7, 0x9C, GILT),
    (0xFB, 0xF0, 0xD4, LINEN),
];

/// The quadrant glyph for sub-cells set as bits: upper left 1, upper
/// right 2, lower left 4, lower right 8.
pub const QUADRANT: [&str; 16] = [
    " ", "\u{2598}", "\u{259D}", "\u{2580}", "\u{2596}", "\u{258C}", "\u{259E}", "\u{259B}",
    "\u{2597}", "\u{259A}", "\u{2590}", "\u{259C}", "\u{2584}", "\u{2599}", "\u{259F}", "\u{2588}",
];

/// The colour of a tone: RGB, or the console slot.
pub fn colour(tone: u8, rgb: bool) -> Color {
    let (r, g, b, slot) = RAMP[usize::from(tone.min(LIGHT))];
    if rgb { Color::Rgb(r, g, b) } else { slot }
}

/// Sub-cells over `area`, in its own coordinates (0,0 its top left).
#[derive(Debug, Clone)]
pub struct Canvas {
    pub area: Rect,
    w: usize,
    h: usize,
    tone: Vec<u8>,
    /// How much of each sub-cell a moving bird only touches (0 to 1), and
    /// in which tone: true colour lights the cell's ground by it, so a
    /// moving edge is smooth rather than stepped (the console shows none).
    soft: Vec<(u8, f32)>,
    /// Light around the bird, RGB only (0 none).
    pub bloom: f32,
    /// Edges drawn in the bird's own tone, not a step darker: Welcome's
    /// still bird, whose silhouette reads cleaner flat (ADR 0177).
    pub crisp: bool,
}

impl Canvas {
    pub fn new(area: Rect) -> Self {
        let w = usize::from(area.width) * 2;
        let h = usize::from(area.height) * 2;
        Self {
            area,
            w,
            h,
            tone: vec![NONE; w * h],
            soft: Vec::new(),
            bloom: 0.0,
            crisp: false,
        }
    }

    /// Sub-cells across and down.
    pub fn size(&self) -> (usize, usize) {
        (self.w, self.h)
    }

    /// Sets a sub-cell to `tone` unless it already holds a brighter one;
    /// off the canvas, nothing.
    pub fn put(&mut self, x: i32, y: i32, tone: u8) {
        let (Ok(x), Ok(y)) = (usize::try_from(x), usize::try_from(y)) else {
            return;
        };
        if x < self.w && y < self.h {
            let t = &mut self.tone[y * self.w + x];
            *t = (*t).max(tone);
        }
    }

    /// A sub-cell a moving bird covers `cover` of (0 to 1), in `tone`.
    pub fn touch(&mut self, x: usize, y: usize, tone: u8, cover: f32) {
        if x >= self.w || y >= self.h {
            return;
        }
        if self.soft.is_empty() {
            self.soft = vec![(NONE, 0.0); self.w * self.h];
        }
        let s = &mut self.soft[y * self.w + x];
        let v = f32::from(tone) * cover;
        if v > f32::from(s.0) * s.1 {
            *s = (tone, cover.clamp(0.0, 1.0));
        }
    }

    pub fn get(&self, x: usize, y: usize) -> u8 {
        if x < self.w && y < self.h {
            self.tone[y * self.w + x]
        } else {
            NONE
        }
    }

    /// The ghost as its outline: a ghost sub-cell with something on all
    /// four sides is left out (two deep), so what has not gathered yet is drawn as
    /// its rim, the logo's own inner lines included.
    pub fn hollow(&mut self) {
        let inner: Vec<usize> = (0..self.h)
            .flat_map(|y| (0..self.w).map(move |x| (x, y)))
            .filter(|(x, y)| {
                self.tone[y * self.w + x] == GHOST
                    && *x > 1
                    && *y > 1
                    && [1, 2].iter().all(|d| {
                        self.get(x - d, *y) != NONE
                            && self.get(x + d, *y) != NONE
                            && self.get(*x, y - d) != NONE
                            && self.get(*x, y + d) != NONE
                    })
            })
            .map(|(x, y)| y * self.w + x)
            .collect();
        for i in inner {
            self.tone[i] = NONE;
        }
    }

    /// The bird's silhouette made clean for a still picture (ADR 0177):
    /// at a small size the logo's finest inner lines become single
    /// sub-cells of night, which read as specks, not lines, and its finest
    /// tips as crumbs of gold apart from it. Every empty sub-cell with gold
    /// on three or four sides, and every small pocket of night that gold
    /// closes in, is filled in the dimmest gold around it, but those
    /// `keep` keeps (the eye); then every crumb of one or two lit
    /// sub-cells is put out.
    #[allow(
        clippy::many_single_char_names,
        reason = "x and y, w and h, and the frame are the usual names here"
    )]
    pub fn close_pinholes(&mut self, keep: &dyn Fn(usize, usize) -> bool) {
        // Pockets of night the gold closes in are a few sub-cells at most.
        const POCKET: usize = 6;
        let (w, h) = (self.w, self.h);
        let lit = |t: u8| t > GHOST;
        let around = |x: usize, y: usize| {
            [
                (x.wrapping_sub(1), y),
                (x + 1, y),
                (x, y.wrapping_sub(1)),
                (x, y + 1),
            ]
            .into_iter()
            .filter(move |&(x, y)| x < w && y < h)
        };
        // Night with gold on three sides or four.
        let mut fill = Vec::new();
        for y in 0..h {
            for x in 0..w {
                if self.tone[y * w + x] != NONE || keep(x, y) {
                    continue;
                }
                let t: Vec<u8> = around(x, y)
                    .map(|(x, y)| self.tone[y * w + x])
                    .filter(|t| lit(*t))
                    .collect();
                if t.len() >= 3 {
                    fill.push((x, y, t.iter().copied().min().unwrap_or(GOLD)));
                }
            }
        }
        for (x, y, t) in fill {
            self.tone[y * w + x] = t;
        }
        // Pockets of night the gold closes in: what night cannot reach
        // from the canvas's edge.
        let mut seen = vec![false; w * h];
        for start in 0..w * h {
            if seen[start] || lit(self.tone[start]) {
                continue;
            }
            let mut part = vec![start];
            seen[start] = true;
            let (mut i, mut edge, mut kept, mut ground) = (0, false, false, LIGHT);
            while i < part.len() {
                let (x, y) = (part[i] % w, part[i] / w);
                i += 1;
                edge |= x == 0 || y == 0 || x + 1 == w || y + 1 == h;
                kept |= keep(x, y);
                for (nx, ny) in around(x, y) {
                    let j = ny * w + nx;
                    let t = self.tone[j];
                    if lit(t) {
                        ground = ground.min(t);
                    } else if !seen[j] {
                        seen[j] = true;
                        part.push(j);
                    }
                }
            }
            if !edge && !kept && part.len() <= POCKET {
                for j in part {
                    self.tone[j] = ground;
                }
            }
        }
        // Crumbs: lit sub-cells touching (corners too) one other at most.
        let mut seen = vec![false; w * h];
        for start in 0..w * h {
            if seen[start] || !lit(self.tone[start]) {
                continue;
            }
            let mut part = vec![start];
            seen[start] = true;
            let mut i = 0;
            while i < part.len() {
                let (x, y) = (part[i] % w, part[i] / w);
                i += 1;
                for dy in 0..3 {
                    for dx in 0..3 {
                        let (nx, ny) = ((x + dx).wrapping_sub(1), (y + dy).wrapping_sub(1));
                        if nx < w && ny < h && !seen[ny * w + nx] && lit(self.tone[ny * w + nx]) {
                            seen[ny * w + nx] = true;
                            part.push(ny * w + nx);
                        }
                    }
                }
            }
            if part.len() <= 2 {
                for j in part {
                    self.tone[j] = NONE;
                }
            }
        }
    }

    /// Sub-cells drawn brighter than a ghost.
    #[cfg(test)]
    pub fn lit(&self) -> usize {
        self.tone.iter().filter(|t| **t > GHOST).count()
    }

    /// The canvas into `buf`: each cell with anything on it takes its
    /// quadrant glyph and tone; the rest of the screen is left as it was.
    pub fn paint(&self, buf: &mut Buffer, rgb: bool) {
        let clip = self.area.intersection(buf.area);
        for cy in 0..usize::from(self.area.height) {
            for cx in 0..usize::from(self.area.width) {
                let t = [
                    self.get(2 * cx, 2 * cy),
                    self.get(2 * cx + 1, 2 * cy),
                    self.get(2 * cx, 2 * cy + 1),
                    self.get(2 * cx + 1, 2 * cy + 1),
                ];
                let top = t.iter().copied().max().unwrap_or(NONE);
                if top == NONE {
                    continue;
                }
                let floor = if top > GHOST { DIM } else { GHOST };
                let (mut bits, mut sum, mut n) = (0usize, 0u32, 0u32);
                for (i, v) in t.iter().enumerate() {
                    if *v >= floor {
                        bits |= 1 << i;
                        sum += u32::from(*v);
                        n += 1;
                    }
                }
                let tone = u8::try_from((sum + n / 2) / n.max(1)).unwrap_or(top);
                let (Ok(x), Ok(y)) = (u16::try_from(cx), u16::try_from(cy)) else {
                    continue;
                };
                let (x, y) = (self.area.x + x, self.area.y + y);
                if !clip.contains((x, y).into()) {
                    continue;
                }
                let cell = &mut buf[(x, y)];
                cell.set_symbol(QUADRANT[bits]);
                if rgb {
                    // The exact mean of the tones, between two of the ramp.
                    #[allow(clippy::cast_precision_loss, reason = "four tones")]
                    let mean = sum as f32 / n.max(1) as f32;
                    cell.set_fg(ramp(mean));
                } else {
                    cell.set_fg(colour(tone, rgb));
                }
            }
        }
        if rgb && !self.soft.is_empty() {
            self.paint_soft(buf);
        }
        if rgb && self.bloom > 0.0 {
            self.paint_bloom(buf);
        }
    }

    /// The sub-cells a moving bird only touches, as the ground of their
    /// cell lit a little toward their tone (RGB only).
    fn paint_soft(&self, buf: &mut Buffer) {
        for cy in 0..usize::from(self.area.height) {
            for cx in 0..usize::from(self.area.width) {
                let (mut lit, mut tone) = (0.0f32, NONE);
                for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                    let (x, y) = (2 * cx + dx, 2 * cy + dy);
                    if self.get(x, y) > GHOST {
                        continue;
                    }
                    let (t, c) = self.soft[y * self.w + x];
                    if t > GHOST && c > 0.0 {
                        lit += c / 4.0;
                        tone = tone.max(t);
                    }
                }
                if lit <= 0.0 {
                    continue;
                }
                let (Ok(x), Ok(y)) = (u16::try_from(cx), u16::try_from(cy)) else {
                    continue;
                };
                let (x, y) = (self.area.x + x, self.area.y + y);
                if !buf.area.contains((x, y).into()) {
                    continue;
                }
                let cell = &mut buf[(x, y)];
                if matches!(cell.bg, Color::Indexed(0) | Color::Reset)
                    || cell.bg == Color::Rgb(0x1A, 0x1D, 0x24)
                {
                    let to = RAMP[usize::from(tone.min(LIGHT))];
                    cell.set_bg(mix((0x1A, 0x1D, 0x24), (to.0, to.1, to.2), lit * 0.55));
                }
            }
        }
    }

    /// A soft warm light behind the bird (RGB only: the console paints a
    /// background only from its first eight slots).
    fn paint_bloom(&self, buf: &mut Buffer) {
        let (cw, ch) = (usize::from(self.area.width), usize::from(self.area.height));
        // Lit sub-cells per cell, then a box blur five cells wide, three tall.
        let mut lit = vec![0u32; cw * ch];
        for y in 0..self.h {
            for x in 0..self.w {
                if self.tone[y * self.w + x] > GHOST {
                    lit[(y / 2) * cw + x / 2] += 1;
                }
            }
        }
        let (rx, ry) = (3usize, 2usize);
        let area = (2 * rx + 1) * (2 * ry + 1) * 4;
        for cy in 0..ch {
            for cx in 0..cw {
                let mut s = 0u32;
                for y in cy.saturating_sub(ry)..=(cy + ry).min(ch - 1) {
                    for x in cx.saturating_sub(rx)..=(cx + rx).min(cw - 1) {
                        s += lit[y * cw + x];
                    }
                }
                if s == 0 {
                    continue;
                }
                #[allow(
                    clippy::cast_precision_loss,
                    reason = "counts of a few hundred sub-cells"
                )]
                let f = (s as f32 / area as f32).min(1.0) * self.bloom.clamp(0.0, 1.0);
                let (Ok(x), Ok(y)) = (u16::try_from(cx), u16::try_from(cy)) else {
                    continue;
                };
                let (x, y) = (self.area.x + x, self.area.y + y);
                if !buf.area.contains((x, y).into()) {
                    continue;
                }
                let cell = &mut buf[(x, y)];
                if matches!(cell.bg, Color::Indexed(0) | Color::Reset) {
                    cell.set_bg(mix((0x1A, 0x1D, 0x24), (0x4A, 0x3C, 0x22), f * 0.9));
                }
            }
        }
    }
}

/// A tone between two of the ramp's (`t` 0 to [`LIGHT`]), in RGB.
fn ramp(t: f32) -> Color {
    let t = t.clamp(0.0, f32::from(LIGHT));
    #[allow(
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss,
        reason = "0 to 6"
    )]
    let lo = t.floor() as usize;
    let hi = (lo + 1).min(usize::from(LIGHT));
    let (a, b) = (RAMP[lo], RAMP[hi]);
    #[allow(clippy::cast_precision_loss, reason = "0 to 6")]
    let f = t - lo as f32;
    mix((a.0, a.1, a.2), (b.0, b.1, b.2), f)
}

/// `a` toward `b` by `f` (0 to 1).
fn mix(a: (u8, u8, u8), b: (u8, u8, u8), f: f32) -> Color {
    let m = |a: u8, b: u8| {
        let v = f32::from(a) + (f32::from(b) - f32::from(a)) * f.clamp(0.0, 1.0);
        #[allow(
            clippy::cast_possible_truncation,
            clippy::cast_sign_loss,
            reason = "clamped to 0..=255"
        )]
        let v = v.round().clamp(0.0, 255.0) as u8;
        v
    };
    Color::Rgb(m(a.0, b.0), m(a.1, b.1), m(a.2, b.2))
}

/// Every console slot in `buf` as the RGB Simurvan's palette gives it: a
/// terminal with true colour then shows exactly what the console shows.
pub fn to_rgb(buf: &mut Buffer) {
    let rgb = |c: Color| match c {
        Color::Indexed(n) if usize::from(n) < PALETTE.len() => {
            let hex = PALETTE[usize::from(n)].1;
            let byte = |i: usize| u8::from_str_radix(&hex[i..i + 2], 16).unwrap_or(0);
            Color::Rgb(byte(0), byte(2), byte(4))
        }
        other => other,
    };
    for cell in &mut buf.content {
        cell.fg = rgb(cell.fg);
        cell.bg = rgb(cell.bg);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_cell_takes_the_quadrants_set_in_their_mean_tone() {
        let mut c = Canvas::new(Rect::new(0, 0, 2, 1));
        c.put(0, 0, GOLD);
        c.put(1, 1, LIGHT);
        c.put(2, 0, GHOST);
        c.put(-1, 0, GOLD);
        c.put(9, 9, GOLD);
        let mut buf = Buffer::empty(Rect::new(0, 0, 2, 1));
        c.paint(&mut buf, false);
        assert_eq!(buf[(0, 0)].symbol(), "\u{259A}");
        assert_eq!(buf[(0, 0)].fg, GILT, "mean of gold and light");
        assert_eq!(buf[(1, 0)].symbol(), "\u{2598}");
        assert_eq!(buf[(1, 0)].fg, HAIRLINE);
    }

    #[test]
    fn a_ghost_beside_gold_is_left_out_of_the_cell() {
        let mut c = Canvas::new(Rect::new(0, 0, 1, 1));
        c.put(0, 0, GOLD);
        c.put(1, 0, GHOST);
        let mut buf = Buffer::empty(Rect::new(0, 0, 1, 1));
        c.paint(&mut buf, false);
        assert_eq!(buf[(0, 0)].symbol(), "\u{2598}");
    }

    #[test]
    fn true_colour_draws_the_consoles_own_values() {
        let mut buf = Buffer::empty(Rect::new(0, 0, 1, 1));
        buf[(0, 0)].set_fg(SAFFRON).set_bg(NIGHT);
        to_rgb(&mut buf);
        assert_eq!(buf[(0, 0)].fg, Color::Rgb(0xD9, 0xB6, 0x6C));
        assert_eq!(buf[(0, 0)].bg, Color::Rgb(0x1A, 0x1D, 0x24));
        assert_eq!(colour(GOLD, true), Color::Rgb(0xD9, 0xB6, 0x6C));
        for t in GHOST..=LIGHT {
            assert!(
                matches!(colour(t, false), Color::Indexed(n) if usize::from(n) < 16),
                "{t}"
            );
        }
    }

    #[test]
    fn every_quadrant_is_drawn_by_its_bits() {
        for (bits, g) in QUADRANT.iter().enumerate() {
            let mut c = Canvas::new(Rect::new(0, 0, 1, 1));
            for i in 0..4 {
                if bits & (1 << i) != 0 {
                    c.put(i % 2, i / 2, GOLD);
                }
            }
            let mut buf = Buffer::empty(Rect::new(0, 0, 1, 1));
            c.paint(&mut buf, false);
            assert_eq!(buf[(0, 0)].symbol(), *g, "{bits}");
        }
    }
}
