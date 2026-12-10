//! Saman's Simurgh (docs/assets/simurgh), drawn from its 1-bit mask in
//! quadrant sub-cells (ADR 0084), and the legend it tells across the
//! install: thirty birds (si morgh) fly to Qaf and become the Simurgh.
//!
//! * [`gather`]: on every screen of the journey the bird is the outline of
//!   itself, and each step brings more of the thirty birds home: each flies
//!   in, lands as a cluster of feathers that lights up, and stays. While the
//!   install runs, the next one breathes with the progress.
//! * [`fly`]: a finished install, and the whole Simurgh takes off: it
//!   crouches, beats its wings three times (up, through, down: the wing is
//!   a plane hinged on the shoulder, seen from the side), the tail trailing
//!   each beat, climbs on an eased banking arc and leaves at the top,
//!   feathers of light falling behind it.
//! * [`land`]: a stopped install, and it does not fly. It folds its wings,
//!   settles a little lower, its gold cools to a dim amber, and the feathers
//!   that were still on their way drift down.
//! * [`mark`]: the bird at rest, small, where a screen wants only a mark.
//!
//! Every frame is a pure function of its number: nothing here waits, holds
//! a key or keeps state, so a frame is the same in a test as on a screen.

#![allow(
    clippy::cast_precision_loss,
    clippy::cast_possible_truncation,
    clippy::cast_sign_loss,
    clippy::cast_possible_wrap,
    clippy::many_single_char_names,
    reason = "sub-cell geometry: small counts and coordinates, converted on purpose, \
              named as in the drawing (x, y, a point p, the mask m)"
)]

use super::canvas::{BRIGHT, Canvas, DIM, EMBERED, GHOST, GOLD, LIGHT, NONE};
use std::f32::consts::{PI, TAU};
use std::sync::OnceLock;

/// The bird as a 1-bit mask, one row per line in hexadecimal
/// (`packaging/simurgh/cells.py --mask`).
const MASK: &str = include_str!("simurgh-mask.txt");

/// The thirty birds.
pub const BIRDS: usize = 30;
/// Frames one bird takes to fly in and land.
pub const ARRIVE: usize = 16;
/// Frames between two birds setting off together.
const STAGGER: usize = 3;
/// Frames of the take-off (60 ms each: 3 s).
pub const FLY_FRAMES: usize = 50;
/// Frames of the landing (1.8 s).
pub const LAND_FRAMES: usize = 30;
/// Frames for one pass of the light over the gold.
const SWEEP: usize = 84;
/// Where a sub-cell is sampled: two across, three down (it is twice as
/// tall as it is wide).
const SX: [f32; 2] = [0.25, 0.75];
const SY: [f32; 3] = [1.0 / 6.0, 0.5, 5.0 / 6.0];
/// The widths the bird is drawn at, in cells, largest first.
const WIDTHS: [u16; 9] = [60, 48, 40, 34, 28, 24, 20, 16, 12];
/// Mask pixels per side of a cluster cell (the thirty birds are found on
/// this coarser grid).
const COARSE: usize = 4;

/// The take-off's key frames.
const CROUCH_END: f32 = 8.0;
const BEAT: f32 = 8.0;
const BEATS: f32 = 3.0;
const EXIT: f32 = 46.0;

struct Mask {
    w: usize,
    h: usize,
    ink: Vec<bool>,
    /// Each coarse cell's bird, numbered in the order they come home.
    bird: Vec<u8>,
    cw: usize,
    /// Each bird's centre, in mask pixels, by number.
    centres: Vec<(f32, f32)>,
}

fn mask() -> &'static Mask {
    static M: OnceLock<Mask> = OnceLock::new();
    M.get_or_init(Mask::load)
}

fn dist(a: (f32, f32), b: (f32, f32)) -> f32 {
    (a.0 - b.0).hypot(a.1 - b.1)
}

fn mean(p: &[(f32, f32)]) -> (f32, f32) {
    let n = p.len().max(1) as f32;
    let (x, y) = p.iter().fold((0.0, 0.0), |s, q| (s.0 + q.0, s.1 + q.1));
    (x / n, y / n)
}

/// Smooth noise in 0 to 1 at (`x`, `y`): a lattice of hashed values,
/// blended.
fn noise(x: f32, y: f32) -> f32 {
    let (xi, yi) = (x.floor(), y.floor());
    let (fx, fy) = (x - xi, y - yi);
    let at = |dx: f32, dy: f32| {
        let (a, b) = ((xi + dx) as i32, (yi + dy) as i32);
        hash((a as u32).wrapping_mul(374_761_393) ^ (b as u32).wrapping_mul(668_265_263))
    };
    let s = |t: f32| t * t * (3.0 - 2.0 * t);
    let top = at(0.0, 0.0) + (at(1.0, 0.0) - at(0.0, 0.0)) * s(fx);
    let bottom = at(0.0, 1.0) + (at(1.0, 1.0) - at(0.0, 1.0)) * s(fx);
    top + (bottom - top) * s(fy)
}

impl Mask {
    fn load() -> Self {
        let rows: Vec<&str> = MASK.lines().filter(|l| !l.trim().is_empty()).collect();
        let w = rows.first().map_or(0, |r| r.trim().len() * 4);
        let h = rows.len();
        let mut ink = vec![false; w * h];
        for (y, r) in rows.iter().enumerate() {
            for (i, ch) in r.trim().chars().enumerate() {
                let v = ch.to_digit(16).unwrap_or(0);
                for b in 0..4 {
                    if v & (8 >> b) != 0 && i * 4 + b < w {
                        ink[y * w + i * 4 + b] = true;
                    }
                }
            }
        }
        let (cw, ch) = (w.div_ceil(COARSE), h.div_ceil(COARSE));
        let centre = |c: usize| (c * COARSE) as f32 + COARSE as f32 / 2.0;
        let mut pts = Vec::new();
        for cy in 0..ch {
            for cx in 0..cw {
                let any = (0..COARSE).any(|dy| {
                    (0..COARSE).any(|dx| {
                        let (x, y) = (cx * COARSE + dx, cy * COARSE + dy);
                        x < w && y < h && ink[y * w + x]
                    })
                });
                if any {
                    pts.push((centre(cx), centre(cy)));
                }
            }
        }
        // The thirty birds are thirty bands of feathers, from the heart out
        // to the tips of the wing and the tail, each as many feathers as the
        // next; a little noise makes the edge between gathered and not a
        // ragged line of feathers, not a ring.
        let heart = mean(&pts);
        let reach = pts.iter().map(|p| dist(*p, heart)).fold(1.0, f32::max);
        let field =
            |x: f32, y: f32| 0.82 * dist((x, y), heart) / reach + 0.18 * noise(x / 22.0, y / 22.0);
        let mut ranked: Vec<f32> = pts.iter().map(|p| field(p.0, p.1)).collect();
        ranked.sort_by(f32::total_cmp);
        let band = |v: f32| {
            let below = ranked.partition_point(|r| *r < v);
            (below * BIRDS / ranked.len().max(1)).min(BIRDS - 1)
        };
        let mut bird = vec![0u8; cw * ch];
        for cy in 0..ch {
            for cx in 0..cw {
                bird[cy * cw + cx] = u8::try_from(band(field(centre(cx), centre(cy)))).unwrap_or(0);
            }
        }
        // Where each bird lands: the feather of its band farthest towards
        // its own direction (the golden angle apart, so they come from all
        // round).
        let centres: Vec<(f32, f32)> = (0..BIRDS)
            .map(|b| {
                let a = b as f32 * 2.399_963;
                let (dx, dy) = (a.cos(), a.sin());
                pts.iter()
                    .filter(|p| band(field(p.0, p.1)) == b)
                    .copied()
                    .max_by(|p, q| {
                        let s = |p: &(f32, f32)| (p.0 - heart.0) * dx + (p.1 - heart.1) * dy;
                        s(p).total_cmp(&s(q))
                    })
                    .unwrap_or(heart)
            })
            .collect();
        Self {
            w,
            h,
            ink,
            bird,
            cw,
            centres,
        }
    }

    fn ink(&self, x: f32, y: f32) -> bool {
        if x < 0.0 || y < 0.0 {
            return false;
        }
        let (x, y) = (x as usize, y as usize);
        x < self.w && y < self.h && self.ink[y * self.w + x]
    }

    fn bird(&self, x: f32, y: f32) -> usize {
        let cx = (x.max(0.0) as usize / COARSE).min(self.cw.saturating_sub(1));
        let cy = y.max(0.0) as usize / COARSE;
        self.bird
            .get(cy * self.cw + cx)
            .map_or(0, |b| usize::from(*b))
    }

    fn wf(&self) -> f32 {
        self.w as f32
    }

    /// The shoulder the wing is hinged on, and the root of the tail.
    fn shoulder(&self) -> (f32, f32) {
        (0.708 * self.wf(), 0.437 * self.wf())
    }

    fn tail_root(&self) -> (f32, f32) {
        (0.625 * self.wf(), 0.594 * self.wf())
    }

    fn part(&self, x: f32, y: f32) -> Part {
        let w = self.wf();
        if y < 0.417 * w && x < 0.75 * w {
            Part::Wing
        } else if y >= 0.583 * w && x < 0.625 * w {
            Part::Tail
        } else {
            Part::Body
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Part {
    Body,
    Wing,
    Tail,
}

/// How the bird holds itself.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Pose {
    /// The wing's hinge, as the cosine of its angle seen from the side: 1
    /// raised as in the logo, near 0 edge-on, below 0 beaten down.
    pub wing: f32,
    /// The wing turned about the shoulder, degrees (below 0: lifted back).
    pub lift: f32,
    /// The tail turned about its root, degrees.
    pub tail: f32,
    /// The body's height about the feet (below 1: crouched).
    pub crouch: f32,
    /// The whole bird turned about its middle, degrees (below 0: nose up).
    pub bank: f32,
}

impl Pose {
    /// The logo itself.
    pub const REST: Self = Self {
        wing: 1.0,
        lift: 0.0,
        tail: 0.0,
        crouch: 1.0,
        bank: 0.0,
    };
}

/// Where the bird is drawn: its top left in sub-cells of the canvas, and
/// its width in cells.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Place {
    pub x: f32,
    pub y: f32,
    pub cols: u16,
}

impl Place {
    /// Mask pixels per sub-cell, across (a sub-cell is twice as tall).
    fn k(&self) -> f32 {
        mask().wf() / (2.0 * f32::from(self.cols.max(1)))
    }

    /// The bird's height in sub-cells.
    fn sub_rows(&self) -> f32 {
        mask().h as f32 / (2.0 * self.k())
    }

    fn screen_at(self, m: (f32, f32)) -> (f32, f32) {
        let k = self.k();
        (self.x + m.0 / k, self.y + m.1 / (2.0 * k))
    }
}

/// The bird's height in cells at `cols` wide.
pub fn rows_for(cols: u16) -> u16 {
    let m = mask();
    let sub = m.h as f32 * f32::from(cols) / m.wf();
    (sub / 2.0).ceil() as u16
}

/// A size to draw the bird at.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Simurgh {
    cols: u16,
}

impl Simurgh {
    /// The largest bird that fits `cols` x `rows` cells.
    pub fn fitting(cols: u16, rows: u16) -> Option<Self> {
        WIDTHS
            .iter()
            .find(|w| **w <= cols && rows_for(**w) <= rows)
            .map(|w| Self { cols: *w })
    }

    pub fn width(self) -> u16 {
        self.cols
    }

    pub fn height(self) -> u16 {
        rows_for(self.cols)
    }

    /// Drawn with its top left at cell (`x`, `y`) of the canvas.
    pub fn at(self, x: u16, y: u16) -> Place {
        Place {
            x: f32::from(x) * 2.0,
            y: f32::from(y) * 2.0,
            cols: self.cols,
        }
    }
}

fn rot(p: (f32, f32), deg: f32) -> (f32, f32) {
    let (s, c) = deg.to_radians().sin_cos();
    (p.0 * c - p.1 * s, p.0 * s + p.1 * c)
}

/// `v` away from 0 by at least `min`, its sign kept.
fn away(v: f32, min: f32) -> f32 {
    if v.abs() >= min {
        v
    } else if v < 0.0 {
        -min
    } else {
        min
    }
}

/// The wing's spread across as it turns: a wing seen edge-on looks a
/// little shorter.
fn spread(wing: f32) -> f32 {
    0.85 + 0.15 * wing.abs()
}

/// The point of the mask that lands at `q` (mask pixels, the bird's own
/// frame) in `pose`, if any: each part is mapped back by its own motion.
fn source(m: &Mask, pose: &Pose, q: (f32, f32)) -> Option<(f32, f32, Part)> {
    let c = (m.wf() / 2.0, m.h as f32 / 2.0);
    let r = rot((q.0 - c.0, q.1 - c.1), -pose.bank);
    let (x, y) = (r.0 + c.0, r.1 + c.1);
    let feet = m.h as f32;
    let y = feet + (y - feet) / pose.crouch.max(0.2);
    if m.part(x, y) == Part::Body && m.ink(x, y) {
        return Some((x, y, Part::Body));
    }
    let s = m.shoulder();
    let w = rot((x - s.0, y - s.1), -pose.lift);
    let src = (
        s.0 + w.0 / spread(pose.wing),
        s.1 + w.1 / away(pose.wing, 0.06),
    );
    if m.part(src.0, src.1) == Part::Wing && m.ink(src.0, src.1) {
        return Some((src.0, src.1, Part::Wing));
    }
    let t = m.tail_root();
    let r = rot((x - t.0, y - t.1), -pose.tail);
    let src = (t.0 + r.0, t.1 + r.1);
    if m.part(src.0, src.1) == Part::Tail && m.ink(src.0, src.1) {
        return Some((src.0, src.1, Part::Tail));
    }
    None
}

/// Where a point of the mask is in `pose`: [`source`] the other way.
fn posed(m: &Mask, pose: &Pose, p: (f32, f32)) -> (f32, f32) {
    let (x, y) = match m.part(p.0, p.1) {
        Part::Body => p,
        Part::Wing => {
            let s = m.shoulder();
            let w = ((p.0 - s.0) * spread(pose.wing), (p.1 - s.1) * pose.wing);
            let w = rot(w, pose.lift);
            (s.0 + w.0, s.1 + w.1)
        }
        Part::Tail => {
            let t = m.tail_root();
            let r = rot((p.0 - t.0, p.1 - t.1), pose.tail);
            (t.0 + r.0, t.1 + r.1)
        }
    };
    let feet = m.h as f32;
    let y = feet + (y - feet) * pose.crouch;
    let c = (m.wf() / 2.0, m.h as f32 / 2.0);
    let r = rot((x - c.0, y - c.1), pose.bank);
    (r.0 + c.0, r.1 + c.1)
}

/// The bird into `c` at `p` in `pose`, each covered sub-cell in the tone
/// `shade` gives its source point (mask pixels) and bird; a sub-cell only
/// partly covered is a step darker, so the edge is shaded, not stepped.
fn draw(c: &mut Canvas, p: Place, pose: &Pose, shade: &dyn Fn(f32, f32, usize) -> u8) {
    let m = mask();
    let k = p.k();
    let (cw, ch) = c.size();
    let still = *pose == Pose::REST;
    let wide = 2.0 * f32::from(p.cols);
    let tall = p.sub_rows();
    let (mx, my) = if still {
        (1.0, 1.0)
    } else {
        (wide * 0.3, tall * 0.45)
    };
    let x0 = (p.x - mx).floor().max(0.0) as usize;
    let y0 = (p.y - my).floor().max(0.0) as usize;
    let x1 = ((p.x + wide + mx).ceil().max(0.0) as usize).min(cw);
    let y1 = ((p.y + tall + my).ceil().max(0.0) as usize).min(ch);
    for sy in y0..y1 {
        for sx in x0..x1 {
            let mut hits = 0;
            let mut first = None;
            for oy in SY {
                for ox in SX {
                    let q = ((sx as f32 + ox - p.x) * k, (sy as f32 + oy - p.y) * 2.0 * k);
                    if let Some(src) = source(m, pose, q) {
                        hits += 1;
                        if first.is_none() || (ox - 0.5).abs() + (oy - 0.5).abs() < 0.5 {
                            first = Some(src);
                        }
                    }
                }
            }
            if hits < 3 {
                continue;
            }
            let Some(src) = first else { continue };
            let mut tone = shade(src.0, src.1, m.bird(src.0, src.1));
            if tone == NONE {
                continue;
            }
            // A wing beaten below the shoulder shows its underside, in
            // shadow: it reads apart from the body and the tail behind it.
            if src.2 == Part::Wing && pose.wing < 0.1 && tone > GHOST {
                tone = tone.min(EMBERED);
            }
            if hits < 5 && tone > DIM {
                tone -= 1;
            }
            c.put(sx as i32, sy as i32, tone);
        }
    }
}

/// The light passing over the gold at frame `tick`, `speed` times as fast.
fn shimmer(x: f32, y: f32, tick: usize, speed: usize) -> u8 {
    let w = mask().wf();
    let diag = x + 0.55 * y;
    let span = w * 1.55 + 120.0;
    let light = ((tick * speed) % SWEEP) as f32 / SWEEP as f32 * span - 60.0;
    let d = diag - light;
    match d {
        d if d.abs() < 7.0 => LIGHT,
        d if d.abs() < 16.0 => BRIGHT,
        d if d < -16.0 && d > -34.0 => EMBERED,
        _ => GOLD,
    }
}

fn ease_in_out(t: f32) -> f32 {
    let t = t.clamp(0.0, 1.0);
    if t < 0.5 {
        4.0 * t * t * t
    } else {
        1.0 - (-2.0 * t + 2.0).powi(3) / 2.0
    }
}

fn ease_out(t: f32) -> f32 {
    1.0 - (1.0 - t.clamp(0.0, 1.0)).powi(3)
}

/// A number from `seed` in 0 to 1, the same every time.
fn hash(seed: u32) -> f32 {
    let mut x = seed.wrapping_mul(0x9E37_79B9) ^ 0x85EB_CA6B;
    x ^= x >> 15;
    x = x.wrapping_mul(0x2C1B_3C6D);
    x ^= x >> 12;
    x = x.wrapping_mul(0x297A_2D39);
    x ^= x >> 15;
    (x & 0xFFFF) as f32 / 65535.0
}

/// The journey's bird: `lit` of the thirty home, those from `from` on
/// still flying in for the first frames after the screen came (`since`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Gather {
    pub lit: usize,
    pub from: usize,
    pub since: usize,
    /// While installing: how far (of 1000) the next bird is on its way;
    /// it breathes in the outline as it comes.
    pub breath: Option<u16>,
    pub tick: usize,
}

/// One of the small birds on its way, in sub-cells: wings up, level,
/// down, level, by `phase`.
fn small_bird(c: &mut Canvas, at: (f32, f32), phase: usize, tone: u8) {
    const UP: [(i32, i32); 5] = [(-2, -1), (2, -1), (-1, 0), (1, 0), (0, 1)];
    const LEVEL: [(i32, i32); 5] = [(-2, 0), (-1, 0), (1, 0), (2, 0), (0, 1)];
    const DOWN: [(i32, i32); 5] = [(0, -1), (-1, 0), (1, 0), (-2, 1), (2, 1)];
    let shape = match phase % 4 {
        0 => &UP,
        2 => &DOWN,
        _ => &LEVEL,
    };
    let (x, y) = (at.0.round() as i32, at.1.round() as i32);
    for (dx, dy) in shape {
        c.put(x + dx, y + dy, tone);
    }
}

/// Frames since bird `b` landed, if it has.
fn landed(g: &Gather, b: usize) -> Option<usize> {
    let from = g.from.min(g.lit);
    if b < from {
        return Some(usize::MAX);
    }
    if b >= g.lit {
        return None;
    }
    let end = (b - from) * STAGGER + ARRIVE;
    g.since.checked_sub(end)
}

/// The journey: what has gathered in gold, the rest its outline, the birds
/// of this step flying in.
pub fn gather(c: &mut Canvas, p: Place, g: &Gather) {
    let breath = g.breath.map(|b| {
        let pulse = {
            let t = (g.tick % 36) as f32 / 36.0;
            1.0 - (2.0 * t - 1.0).abs()
        };
        (1.0 + f32::from(b.min(1000)) / 1000.0 * 2.0 + pulse * 0.8).round() as u8
    });
    draw(c, p, &Pose::REST, &|x, y, b| match landed(g, b) {
        Some(0 | 1) => LIGHT,
        Some(2..=5) => BRIGHT,
        Some(_) => shimmer(x, y, g.tick, 1),
        None if b == g.lit => breath.unwrap_or(GHOST).clamp(GHOST, GOLD),
        None => GHOST,
    });
    c.hollow();
    let m = mask();
    let from = g.from.min(g.lit);
    let (cw, ch) = c.size();
    let mid = p.x + f32::from(p.cols);
    for (b, centre) in m.centres.iter().enumerate().take(g.lit).skip(from) {
        let start = (b - from) * STAGGER;
        if g.since < start || g.since >= start + ARRIVE {
            continue;
        }
        let t = (g.since - start) as f32 / ARRIVE as f32;
        let end = p.screen_at(*centre);
        let side = if b % 2 == 0 { -1.0 } else { 1.0 };
        let reach = f32::from(p.cols) * 1.3 + 18.0 + (b * 13 % 17) as f32;
        let s = (
            (mid + side * reach).clamp(2.0, cw as f32 - 3.0),
            (end.1 - 10.0 - (b * 7 % 11) as f32).clamp(2.0, ch as f32 - 3.0),
        );
        let k = (f32::midpoint(s.0, end.0), s.1.min(end.1) - 12.0);
        let u = ease_out(t);
        let at = (
            (1.0 - u).powi(2) * s.0 + 2.0 * (1.0 - u) * u * k.0 + u * u * end.0,
            (1.0 - u).powi(2) * s.1 + 2.0 * (1.0 - u) * u * k.1 + u * u * end.1,
        );
        let tone = if t > 0.8 { BRIGHT } else { GOLD };
        if t > 0.88 {
            c.put(at.0.round() as i32, at.1.round() as i32, LIGHT);
        } else {
            small_bird(c, at, g.since / 2 + b, tone);
        }
    }
}

/// The bird at rest, every feather home, at most as bright as `fade`.
pub fn mark(c: &mut Canvas, p: Place, tick: usize, fade: u8) {
    draw(c, p, &Pose::REST, &|x, y, _| {
        shimmer(x, y, tick, 1).min(fade)
    });
}

/// The take-off's pose at frame `n` (fractions between frames are fine).
pub fn flight_pose(n: f32) -> Pose {
    if n < CROUCH_END {
        let a = ease_in_out(n / CROUCH_END);
        return Pose {
            wing: 1.0,
            lift: -9.0 * a,
            tail: 4.0 * a,
            crouch: 1.0 - 0.07 * a,
            bank: 2.0 * a,
        };
    }
    let s = climb(n);
    let bank = -10.0 * (PI * s).sin() - 2.0 * s;
    let beats_end = CROUCH_END + BEAT * BEATS;
    if n < beats_end {
        let phi = (n - CROUCH_END) / BEAT;
        let spring = (-(n - CROUCH_END) / 2.5).exp();
        return Pose {
            wing: 0.3 + 0.7 * (TAU * phi).cos(),
            lift: -9.0 * spring + 6.0 * (TAU * phi).cos() - 8.0 * (TAU * phi).sin().max(0.0),
            tail: 12.0 * (TAU * phi - 1.1).sin() + 4.0 * spring,
            crouch: 1.0 + 0.05 * spring * (TAU * phi * 0.5).cos(),
            bank,
        };
    }
    let g = ease_in_out((n - beats_end) / 6.0);
    let tail_end = 12.0 * (TAU * BEATS - 1.1).sin();
    Pose {
        wing: 1.0 - 0.45 * g + 0.04 * (n * 0.9).sin(),
        lift: 8.0 - 10.0 * g,
        tail: tail_end * (1.0 - g) + 3.0 * g,
        crouch: 1.0,
        bank,
    }
}

/// How far the climb is at frame `n`, 0 to 1.
fn climb(n: f32) -> f32 {
    ((n - CROUCH_END) / (EXIT - CROUCH_END)).clamp(0.0, 1.0)
}

/// Where the bird is at frame `n` of the take-off from `home`: it lifts
/// off with its three beats (eased in and out, each beat a small lift of
/// its own), then glides up and away, faster and faster, on a banking arc
/// to the right until it has left the top.
pub fn flight_place(home: Place, n: f32) -> Place {
    if n < CROUCH_END {
        return home;
    }
    let beats_end = CROUCH_END + BEAT * BEATS;
    let lift = home.sub_rows() * 0.75;
    let gone = home.y + home.sub_rows() * 1.25 + 6.0;
    let (y, x) = if n < beats_end {
        let t = (n - CROUCH_END) / (beats_end - CROUCH_END);
        let bob = 1.4 * (TAU * (n - CROUCH_END) / BEAT).cos() * (1.0 - t) - 1.4 * (1.0 - t);
        (lift * ease_in_out(t) - bob, 6.0 * ease_in_out(t))
    } else {
        let t = ((n - beats_end) / (EXIT - beats_end)).clamp(0.0, 1.0);
        let up = t * t * (0.6 + 0.4 * t);
        (lift + (gone - lift) * up, 6.0 + 22.0 * t * t)
    };
    Place {
        x: home.x + x,
        y: home.y - y,
        cols: home.cols,
    }
}

/// The light around the bird at frame `n`: it gathers in the crouch and
/// eases off as it climbs.
pub fn flight_bloom(n: f32) -> f32 {
    if n < CROUCH_END {
        ease_in_out(n / CROUCH_END)
    } else {
        (1.0 - (n - CROUCH_END) / 14.0).clamp(0.0, 1.0)
    }
}

/// Points the falling feathers leave from: the wing's tip, the tail's
/// two tips, the plume's end (fractions of the mask's width).
const EMITTERS: [(f32, f32); 4] = [(0.43, 0.03), (0.03, 0.80), (0.22, 0.93), (0.82, 0.74)];

/// A feather of the trail: where it is and its tone at frame `n`.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Feather {
    pub x: f32,
    pub y: f32,
    pub tone: u8,
}

/// The trail's feathers alive at frame `n`: each left an emitter at its
/// own frame, drifts with its own speed under a little gravity and fades
/// over its own life.
pub fn trail(home: Place, n: usize) -> Vec<Feather> {
    let m = mask();
    let mut out = Vec::new();
    let first = 10usize;
    let last = 40usize;
    for s in first..=last.min(n) {
        for (e, (fx, fy)) in EMITTERS.iter().enumerate() {
            let seed = (s * 7 + e) as u32;
            if hash(seed) < 0.3 {
                continue;
            }
            let life = 10.0 + hash(seed + 101) * 8.0;
            let age = (n - s) as f32;
            if age >= life {
                continue;
            }
            let sf = s as f32;
            let pose = flight_pose(sf);
            let at = flight_place(home, sf).screen_at(posed(m, &pose, (fx * m.wf(), fy * m.wf())));
            let v = (
                (hash(seed + 7) - 0.5) * 0.5 - 0.35,
                0.1 + hash(seed + 13) * 0.3,
            );
            let g = 0.025;
            let f = age / life;
            out.push(Feather {
                x: at.0 + v.0 * age,
                y: at.1 + v.1 * age + 0.5 * g * age * age,
                tone: match f {
                    f if f < 0.2 => LIGHT,
                    f if f < 0.45 => BRIGHT,
                    f if f < 0.7 => GOLD,
                    f if f < 0.85 => EMBERED,
                    _ => DIM,
                },
            });
        }
    }
    out
}

/// The most feathers the trail ever has at once.
#[cfg(test)]
pub const TRAIL_MAX: usize = EMITTERS.len() * 18;

/// The bird at its full size for the flight: as large as the screen
/// gives it room for (about half its height), in the middle of the screen,
/// the sky around it empty.
pub fn grown(home: Place, (w, h): (usize, usize)) -> Place {
    let room_h = h as f32 * 0.55;
    let cols = WIDTHS
        .iter()
        .copied()
        .find(|c| {
            let p = Place { cols: *c, ..home };
            *c <= home.cols.max(48) && 2.0 * f32::from(*c) <= w as f32 && p.sub_rows() <= room_h
        })
        .unwrap_or(home.cols)
        .max(home.cols);
    let big = Place { cols, ..home };
    Place {
        x: (w as f32 / 2.0 - f32::from(cols)).round(),
        y: ((h as f32 - big.sub_rows()) * 0.55).max(0.0).round(),
        cols,
    }
}

/// The bird growing from `home` to `big` over the crouch, the screen
/// emptied around it (it comes forward before it flies), whole sub-cells
/// at a time.
fn growing(home: Place, big: Place, n: f32) -> Place {
    let t = ease_in_out(n / CROUCH_END);
    let lerp = |a: f32, b: f32| a + (b - a) * t;
    Place {
        x: lerp(home.x, big.x).round(),
        y: lerp(home.y, big.y).round(),
        cols: lerp(f32::from(home.cols), f32::from(big.cols)).round() as u16,
    }
}

/// Frame `n` of the take-off from `home` (where the journey's bird was).
pub fn fly(c: &mut Canvas, home: Place, n: usize, tick: usize) {
    let nf = n as f32;
    let bloom = flight_bloom(nf);
    c.bloom = bloom;
    let big = grown(home, c.size());
    if nf < EXIT + 1.0 {
        let pose = flight_pose(nf);
        let place = if nf < CROUCH_END {
            growing(home, big, nf)
        } else {
            flight_place(big, nf)
        };
        let m = mask();
        let heart = mean(&m.centres);
        draw(c, place, &pose, &|x, y, _| {
            let t = shimmer(x, y, tick, 2);
            let near = dist((x, y), heart) < m.wf() * (0.12 + 0.2 * bloom);
            if near && bloom > 0.45 {
                t.max(BRIGHT)
            } else {
                t
            }
        });
    }
    for f in trail(big, n) {
        c.put(f.x.round() as i32, f.y.round() as i32, f.tone);
    }
}

/// The landing's pose at frame `n`.
pub fn landing_pose(n: f32) -> Pose {
    let e = ease_in_out(n / 18.0);
    Pose {
        wing: 1.0 - 0.86 * e,
        lift: 8.0 * e,
        tail: -4.0 * e,
        crouch: 1.0 - 0.03 * e,
        bank: 4.0 * e,
    }
}

/// Frame `n` of a stopped install's landing, `lit` birds home.
pub fn land(c: &mut Canvas, home: Place, lit: usize, n: usize, tick: usize) {
    let nf = n.min(LAND_FRAMES) as f32;
    let pose = landing_pose(nf);
    let place = Place {
        y: home.y + ease_out(nf / 22.0),
        ..home
    };
    let cool = ((nf - 6.0) / 12.0).clamp(0.0, 1.0);
    draw(c, place, &pose, &|x, y, b| {
        if b >= lit {
            return GHOST;
        }
        let seed = (x as u32).wrapping_mul(73_856_093) ^ (y as u32).wrapping_mul(19_349_663);
        if hash(seed) < cool {
            EMBERED
        } else if n < 6 {
            shimmer(x, y, tick, 1)
        } else {
            GOLD
        }
    });
    c.hollow();
    // The birds that were still on their way drift down and go.
    let m = mask();
    for i in 0..10usize {
        let b = lit + i;
        if b >= m.centres.len() || n >= LAND_FRAMES - 2 + i % 3 {
            continue;
        }
        let at = home.screen_at(m.centres[b]);
        let x = at.0 + 2.0 * (nf * 0.22 + i as f32).sin();
        let y = at.1 + 0.08 * nf + 0.003 * nf * nf;
        // They come to rest on the ground under the bird, not past it.
        if y > home.y + home.sub_rows() {
            continue;
        }
        let tone = match n {
            0..=9 => GOLD,
            10..=17 => EMBERED,
            18..=23 => DIM,
            _ => GHOST,
        };
        c.put(x.round() as i32, y.round() as i32, tone);
    }
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its fixture cannot be made"
    )]
    use super::*;
    use ratatui::layout::Rect;

    fn canvas(w: u16, h: u16) -> Canvas {
        Canvas::new(Rect::new(0, 0, w, h))
    }

    /// Sub-cells set, and their tones, as one comparable list.
    fn shot(c: &Canvas) -> Vec<u8> {
        let (w, h) = c.size();
        (0..h)
            .flat_map(|y| (0..w).map(move |x| (x, y)))
            .map(|(x, y)| c.get(x, y))
            .collect()
    }

    fn home(w: u16, h: u16) -> Place {
        let s = Simurgh::fitting(w.min(48), h / 2).expect("a bird fits");
        s.at((w - s.width()) / 2, h / 2 - s.height() / 2)
    }

    #[test]
    fn the_mask_is_thirty_birds_from_the_heart_out() {
        let m = mask();
        assert_eq!((m.w, m.h), (256, 246));
        assert_eq!(m.centres.len(), BIRDS);
        // Every bird has its feathers, about as many as the others.
        let mut count = [0usize; BIRDS];
        for y in (0..m.h).step_by(COARSE) {
            for x in (0..m.w).step_by(COARSE) {
                if m.ink(x as f32 + 1.0, y as f32 + 1.0) {
                    count[m.bird(x as f32 + 1.0, y as f32 + 1.0)] += 1;
                }
            }
        }
        let (lo, hi) = (count.iter().min(), count.iter().max());
        assert!(lo.is_some_and(|l| *l > 0), "{count:?}");
        assert!(
            lo.zip(hi).is_some_and(|(l, h)| h / l.max(&1) < 4),
            "{count:?}"
        );
        // The first home sit nearer the heart than the last.
        let heart = (m.wf() * 0.55, m.h as f32 * 0.5);
        let near = |b: usize| dist(m.centres[b], heart);
        assert!(near(0) < near(BIRDS - 1));
    }

    #[test]
    fn the_largest_bird_that_fits_is_drawn_and_none_when_nothing_fits() {
        let big = Simurgh::fitting(160, 50).map(Simurgh::width);
        let small = Simurgh::fitting(40, 14).map(Simurgh::width);
        assert!(big > small && small.is_some(), "{big:?} {small:?}");
        assert!(Simurgh::fitting(10, 4).is_none());
        let s = Simurgh::fitting(40, 14).expect("fits");
        assert!(s.width() <= 40 && s.height() <= 14);
    }

    #[test]
    fn each_bird_home_lights_more_of_the_simurgh() {
        let p = Simurgh::fitting(34, 20).expect("fits").at(4, 2);
        let lit = |n| {
            let mut c = canvas(44, 24);
            gather(
                &mut c,
                p,
                &Gather {
                    lit: n,
                    from: n,
                    since: 999,
                    breath: None,
                    tick: 0,
                },
            );
            (c.lit(), shot(&c).iter().filter(|t| **t != NONE).count())
        };
        let (none, rim) = lit(0);
        assert_eq!(none, 0, "only the outline");
        let mut last = 0;
        for n in [2, 5, 8, 11, 14, 17, 20, 25, 30] {
            let (l, s) = lit(n);
            assert!(l > last, "{n}: {l} after {last}");
            assert!(s >= rim, "the outline stays drawn");
            last = l;
        }
        let (_, whole) = lit(30);
        assert_eq!(last, whole, "all thirty home: every sub-cell gold");
        assert!(rim < whole, "what has not gathered is its rim alone");
    }

    #[test]
    fn the_birds_of_a_step_fly_in_then_land() {
        let p = Simurgh::fitting(34, 20).expect("fits").at(30, 4);
        let at = |since| {
            let mut c = canvas(100, 30);
            gather(
                &mut c,
                p,
                &Gather {
                    lit: 8,
                    from: 5,
                    since,
                    breath: None,
                    tick: 0,
                },
            );
            c
        };
        let settled = at(999);
        let first = at(0);
        assert!(
            first.lit() < settled.lit(),
            "not home yet on the first frame"
        );
        // Flying: gold beyond the bird's own box.
        let (w, _) = first.size();
        let outside = |c: &Canvas| {
            (0..60)
                .flat_map(|y| (0..w).map(move |x| (x, y)))
                .filter(|(x, _)| *x < 60 || *x > 130)
                .filter(|(x, y)| c.get(*x, *y) > GHOST)
                .count()
        };
        assert!(outside(&at(4)) > 0, "a small bird on its way");
        assert_eq!(outside(&settled), 0);
        assert_eq!(shot(&at(2 * STAGGER + ARRIVE + 6)), shot(&settled));
    }

    #[test]
    fn the_take_off_hits_its_key_poses() {
        let p = flight_pose(0.0);
        assert_eq!((p.wing, p.crouch), (1.0, 1.0), "starts as the logo");
        assert!(flight_pose(CROUCH_END - 0.5).crouch < 0.95, "anticipation");
        assert!(flight_pose(CROUCH_END - 0.5).lift < -8.0, "wings lifted");
        for beat in 0..3 {
            let b = CROUCH_END + BEAT * beat as f32;
            assert!(flight_pose(b).wing > 0.95, "beat {beat} up");
            assert!(
                (flight_pose(b + BEAT / 4.0).wing - 0.3).abs() < 0.01,
                "beat {beat} through"
            );
            assert!(flight_pose(b + BEAT / 2.0).wing < -0.35, "beat {beat} down");
        }
        // The tail follows the wing, a little late.
        let lag = flight_pose(CROUCH_END + 1.0).tail - flight_pose(CROUCH_END + 3.0).tail;
        assert!(lag.abs() > 1.0);
        // It climbs all the way, never back down, and leaves at the top.
        let home = home(160, 50);
        let mut y = flight_place(home, CROUCH_END).y;
        for n in (CROUCH_END as usize + BEAT as usize)..=EXIT as usize {
            let now = flight_place(home, n as f32).y;
            assert!(now <= y + 1.5, "{n}: {now} after {y}");
            y = now;
        }
        assert!(y + home.sub_rows() < 0.0, "gone at the top: {y}");
        assert!(flight_place(home, EXIT).x > home.x, "it banks to the right");
    }

    #[test]
    fn every_frame_of_the_flight_stays_on_the_screen_and_in_time() {
        for (w, h) in [(80u16, 25u16), (160, 50)] {
            let home = home(w, h);
            let mut before = None;
            for n in 0..=FLY_FRAMES + 2 {
                let began = std::time::Instant::now();
                let mut c = canvas(w, h);
                fly(&mut c, home, n, n);
                let mut buf = ratatui::buffer::Buffer::empty(Rect::new(0, 0, w, h));
                c.paint(&mut buf, false);
                let took = began.elapsed();
                assert!(
                    took < std::time::Duration::from_millis(60),
                    "{w}x{h} frame {n}: {took:?}"
                );
                let trail = trail(home, n);
                assert!(trail.len() <= TRAIL_MAX, "{n}: {}", trail.len());
                let again = {
                    let mut c = canvas(w, h);
                    fly(&mut c, home, n, n);
                    shot(&c)
                };
                assert_eq!(shot(&c), again, "frame {n} is the same every time");
                if n == 0 {
                    let mut rest = canvas(w, h);
                    mark(&mut rest, home, 0, LIGHT);
                    let shape = |s: Vec<u8>| s.iter().map(|t| *t != NONE).collect::<Vec<_>>();
                    assert_eq!(
                        shape(shot(&c)),
                        shape(shot(&rest)),
                        "frame 0 is the bird at rest"
                    );
                }
                before = Some(c.lit());
            }
            assert!(
                before.is_some_and(|l| l <= TRAIL_MAX),
                "only feathers left at the end"
            );
            let mut gone = canvas(w, h);
            fly(&mut gone, home, FLY_FRAMES, 0);
            assert!(gone.lit() <= TRAIL_MAX);
        }
    }

    #[test]
    fn a_stopped_install_folds_cools_and_lies_still() {
        let home = home(160, 50);
        let frame = |n| {
            let mut c = canvas(160, 50);
            land(&mut c, home, 20, n, n);
            c
        };
        let first = shot(&frame(0));
        assert!(first.contains(&GOLD), "gold at first");
        let end = shot(&frame(LAND_FRAMES));
        assert!(end.iter().all(|t| *t <= EMBERED), "cooled to a dim amber");
        assert!(end.contains(&EMBERED));
        assert_eq!(end, shot(&frame(LAND_FRAMES + 40)), "still once landed");
        assert!(landing_pose(LAND_FRAMES as f32).wing < 0.2, "wings folded");
        for n in 0..=LAND_FRAMES {
            let began = std::time::Instant::now();
            let _ = frame(n);
            assert!(began.elapsed() < std::time::Duration::from_millis(60));
        }
    }
}
