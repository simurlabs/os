//! Saman's Simurgh (docs/assets/simurgh), drawn from its 1-bit mask in
//! quadrant sub-cells (ADR 0084), and the legend it tells across the
//! install: thirty birds (si morgh) fly to Qaf and become the Simurgh.
//!
//! * [`gather`]: on every screen of the journey the bird is the outline of
//!   itself, and each step brings more of the thirty birds home: each flies
//!   in, lands as a cluster of feathers that lights up, and stays. While the
//!   install runs, the next one breathes with the progress.
//! * [`soar`]: a finished install, and the whole Simurgh flies a loop
//!   that stays on the screen (ADR 0085): it crouches, leaps with three full
//!   wing beats (up, through, down: the wing is a plane hinged on the
//!   shoulder, seen from the side), dives down one side, sweeps across the
//!   bottom (nearer, a little larger), climbs the other side beating its
//!   wings, turning about where its way across changes, and comes home
//!   rising a little into a flare, its tail fanned wide as a brake; it lands
//!   on the same sub-cells it left, sinks under its weight, springs back and
//!   folds wings and tail. Then [`glow`]: a wave of light from its head to
//!   its tail.
//! * [`land`]: a stopped install, and it does not fly. It folds its wings,
//!   settles a little lower, its gold cools to a dim amber, and the feathers
//!   that were still on their way drift down.
//! * [`mark`]: the bird at rest, every feather home.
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
/// Frames of the soar after a finished install, at 33 ms (30 a second):
/// 4 s from the crouch to the bird settled where it took off.
pub const SOAR_FRAMES: usize = 120;
/// Frames of the light that runs through the bird once it is home.
pub const GLOW_FRAMES: usize = 18;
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

/// The soar's key frames: the crouch ends and it leaps, one wing beat
/// lasts, it flares before home, its feet touch, it is still.
const CROUCH: f32 = 10.0;
const BEAT: f32 = 8.0;
const BEATS: f32 = 3.0;
const FLARE: f32 = 16.0;
const TOUCH: f32 = 94.0;
const STILL: f32 = SOAR_FRAMES as f32 - 3.0;
/// Most the bird pitches along its path, and how much nearer (larger) it
/// is at the bottom of its loop.
const PITCH_MAX: f32 = 28.0;
const NEARER: f32 = 0.12;
/// Frames the bird takes to turn about.
const TURN: f32 = 8.0;

struct Mask {
    w: usize,
    h: usize,
    ink: Vec<bool>,
    /// Each coarse cell's bird, numbered in the order they come home.
    bird: Vec<u8>,
    cw: usize,
    /// Each bird's centre, in mask pixels, by number.
    centres: Vec<(f32, f32)>,
    /// Every coarse cell with ink, its centre (for a carried bird's box).
    pts: Vec<(f32, f32)>,
    /// The tail's direction from its root, radians (the middle of its fan).
    tail_axis: f32,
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
        let mut m = Self {
            w,
            h,
            ink,
            bird,
            cw,
            centres,
            pts,
            tail_axis: 0.0,
        };
        let root = m.tail_root();
        let tail: Vec<(f32, f32)> = m
            .pts
            .iter()
            .filter(|p| m.part(p.0, p.1) == Part::Tail)
            .copied()
            .collect();
        let t = mean(&tail);
        m.tail_axis = (t.1 - root.1).atan2(t.0 - root.0);
        m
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
    /// The tail's feathers fanned about its root: 0 closed as in the logo,
    /// 1 spread to twice its angle.
    pub fan: f32,
}

impl Pose {
    /// The logo itself.
    pub const REST: Self = Self {
        wing: 1.0,
        lift: 0.0,
        tail: 0.0,
        crouch: 1.0,
        bank: 0.0,
        fan: 0.0,
    };
}

/// The angle `a` brought into -pi to pi.
fn wrap(a: f32) -> f32 {
    (a + PI).rem_euclid(TAU) - PI
}

/// A point about the tail's root fanned by `fan` (`open`) or the other way
/// (`!open`): its angle from the tail's middle line grows by 1 + `fan`.
fn fanned(m: &Mask, d: (f32, f32), fan: f32, open: bool) -> (f32, f32) {
    if fan <= 0.0 {
        return d;
    }
    let r = d.0.hypot(d.1);
    let off = wrap(d.1.atan2(d.0) - m.tail_axis);
    let k = 1.0 + fan;
    let off = if open { off * k } else { off / k };
    let a = m.tail_axis + off;
    (r * a.cos(), r * a.sin())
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
    let r = fanned(m, rot((x - t.0, y - t.1), -pose.tail), pose.fan, false);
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
            let r = rot(fanned(m, (p.0 - t.0, p.1 - t.1), pose.fan, true), pose.tail);
            (t.0 + r.0, t.1 + r.1)
        }
    };
    let feet = m.h as f32;
    let y = feet + (y - feet) * pose.crouch;
    let c = (m.wf() / 2.0, m.h as f32 / 2.0);
    let r = rot((x - c.0, y - c.1), pose.bank);
    (r.0 + c.0, r.1 + c.1)
}

/// How the whole bird is carried from its place: moved by (`dx`, `dy`)
/// sub-cells, `scale` times its size (nearer is larger), turned to face the
/// way it flies (`face` 1 as in the logo, -1 the other way, between the two
/// seen narrower as it turns), pitched `pitch` degrees along its path
/// (above 0: nose down). The pitch is the bird's own, so it does not jump
/// as the bird turns about.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Carry {
    pub dx: f32,
    pub dy: f32,
    pub scale: f32,
    pub face: f32,
    pub pitch: f32,
}

impl Carry {
    /// Where it was drawn: nothing moved.
    pub const HOME: Self = Self {
        dx: 0.0,
        dy: 0.0,
        scale: 1.0,
        face: 1.0,
        pitch: 0.0,
    };

    /// A point of the bird's own frame (mask pixels from its middle) on
    /// the screen, in sub-cells from the place's middle.
    fn out(&self, k: f32, d: (f32, f32)) -> (f32, f32) {
        let r = rot((d.0 / k, d.1 / k), self.pitch);
        (
            self.dx + r.0 * self.face * self.scale,
            self.dy + r.1 * self.scale / 2.0,
        )
    }

    /// [`Carry::out`] the other way.
    fn back(&self, k: f32, s: (f32, f32)) -> (f32, f32) {
        let v = (
            (s.0 - self.dx) / (away(self.face, 0.03) * self.scale),
            2.0 * (s.1 - self.dy) / self.scale,
        );
        let r = rot(v, -self.pitch);
        (r.0 * k, r.1 * k)
    }
}

/// The box (sub-cells: left, top, right, bottom) the bird at `p` in `pose`
/// carried by `carry` can draw in: every inked point of the mask taken
/// there, with a coarse cell's reach around it.
pub fn carried_box(p: Place, pose: &Pose, carry: &Carry) -> (f32, f32, f32, f32) {
    let m = mask();
    let k = p.k();
    let mid = (p.x + f32::from(p.cols), p.y + p.sub_rows() / 2.0);
    let c = (m.wf() / 2.0, m.h as f32 / 2.0);
    let mut b = (f32::MAX, f32::MAX, f32::MIN, f32::MIN);
    for q in &m.pts {
        let s = posed(m, pose, *q);
        let o = carry.out(k, (s.0 - c.0, s.1 - c.1));
        let (x, y) = (mid.0 + o.0, mid.1 + o.1);
        b = (b.0.min(x), b.1.min(y), b.2.max(x), b.3.max(y));
    }
    let reach = (COARSE as f32 / k) * carry.scale;
    (
        b.0 - reach,
        b.1 - reach / 2.0,
        b.2 + reach,
        b.3 + reach / 2.0,
    )
}

/// The bird into `c` at `p` in `pose`, each covered sub-cell in the tone
/// `shade` gives its source point (mask pixels) and bird; a sub-cell only
/// partly covered is a step darker, so the edge is shaded, not stepped.
fn draw(c: &mut Canvas, p: Place, pose: &Pose, shade: &dyn Fn(f32, f32, usize) -> u8) {
    draw_carried(c, p, pose, &Carry::HOME, shade);
}

/// [`draw`], the whole bird carried by `carry`. Every sub-cell is sampled
/// at six points mapped back exactly (fractions of a sub-cell included),
/// so the bird moves, turns and grows smoothly; with true colour a
/// sub-cell it only touches lights the cell's ground a little.
fn draw_carried(
    c: &mut Canvas,
    p: Place,
    pose: &Pose,
    carry: &Carry,
    shade: &dyn Fn(f32, f32, usize) -> u8,
) {
    let m = mask();
    let k = p.k();
    let (cw, ch) = c.size();
    let home = *carry == Carry::HOME;
    let still = home && *pose == Pose::REST;
    let wide = 2.0 * f32::from(p.cols);
    let tall = p.sub_rows();
    let (bx0, by0, bx1, by1) = if still {
        (p.x - 1.0, p.y - 1.0, p.x + wide + 1.0, p.y + tall + 1.0)
    } else if home {
        let (mx, my) = (wide * 0.3, tall * 0.45);
        (p.x - mx, p.y - my, p.x + wide + mx, p.y + tall + my)
    } else {
        carried_box(p, pose, carry)
    };
    let x0 = bx0.floor().max(0.0) as usize;
    let y0 = by0.floor().max(0.0) as usize;
    let x1 = (bx1.ceil().max(0.0) as usize).min(cw);
    let y1 = (by1.ceil().max(0.0) as usize).min(ch);
    let mid = (p.x + f32::from(p.cols), p.y + tall / 2.0);
    let centre = (m.wf() / 2.0, m.h as f32 / 2.0);
    for sy in y0..y1 {
        for sx in x0..x1 {
            let mut hits = 0;
            let mut first = None;
            for oy in SY {
                for ox in SX {
                    let q = if home {
                        ((sx as f32 + ox - p.x) * k, (sy as f32 + oy - p.y) * 2.0 * k)
                    } else {
                        let b = carry.back(k, (sx as f32 + ox - mid.0, sy as f32 + oy - mid.1));
                        (centre.0 + b.0, centre.1 + b.1)
                    };
                    if let Some(src) = source(m, pose, q) {
                        hits += 1;
                        if first.is_none() || (ox - 0.5).abs() + (oy - 0.5).abs() < 0.5 {
                            first = Some(src);
                        }
                    }
                }
            }
            let Some(src) = first else { continue };
            let mut tone = shade(src.0, src.1, m.bird(src.0, src.1));
            if tone == NONE {
                continue;
            }
            if hits < 3 {
                if !home {
                    c.touch(sx, sy, tone, hits as f32 / 6.0);
                }
                continue;
            }
            // A wing beaten below the shoulder shows its underside, in
            // shadow: it reads apart from the body and the tail behind it.
            if src.2 == Part::Wing && pose.wing < 0.1 && tone > GHOST {
                tone = tone.min(EMBERED);
            }
            if hits < 5 && tone > DIM {
                if !home {
                    c.touch(sx, sy, tone, hits as f32 / 6.0);
                }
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

/// `t` eased in and out, with no speed at either end (0 to 1).
fn smooth(t: f32) -> f32 {
    let t = t.clamp(0.0, 1.0);
    t * t * t * (t * (6.0 * t - 15.0) + 10.0)
}

/// The loop the bird flies, through these points, as fractions of its
/// half width (across, from home) and of its depth (down, from home): it
/// leaves home to the right, dives down the right side, sweeps across the
/// bottom (nearest), climbs the left side with its wings beating, and
/// comes back to home from the left, rising a little into it.
const LOOP: [(f32, f32); 12] = [
    (0.0, 0.0),
    (0.30, 0.05),
    (0.72, 0.22),
    (0.96, 0.52),
    (0.80, 0.86),
    (0.30, 1.0),
    (-0.30, 1.0),
    (-0.80, 0.86),
    (-0.97, 0.52),
    (-0.74, 0.20),
    (-0.34, 0.09),
    (0.0, 0.0),
];

/// The soar's path: points along the loop (sub-cells across, sub-cells
/// times two down, so a step is as long on the screen either way) and the
/// distance flown to each.
struct Path {
    at: Vec<(f32, f32)>,
    run: Vec<f32>,
}

/// A centripetal Catmull-Rom segment from `p1` to `p2` at `t`.
fn catmull(p0: (f32, f32), p1: (f32, f32), p2: (f32, f32), p3: (f32, f32), t: f32) -> (f32, f32) {
    let knot = |a: (f32, f32), b: (f32, f32)| dist(a, b).sqrt().max(1e-3);
    let (t0, t1) = (0.0, knot(p0, p1));
    let t2 = t1 + knot(p1, p2);
    let t3 = t2 + knot(p2, p3);
    let u = t1 + (t2 - t1) * t;
    let lerp = |a: (f32, f32), b: (f32, f32), ta: f32, tb: f32| {
        let w = (u - ta) / (tb - ta);
        (a.0 + (b.0 - a.0) * w, a.1 + (b.1 - a.1) * w)
    };
    let a1 = lerp(p0, p1, t0, t1);
    let a2 = lerp(p1, p2, t1, t2);
    let a3 = lerp(p2, p3, t2, t3);
    let b1 = lerp(a1, a2, t0, t2);
    let b2 = lerp(a2, a3, t1, t3);
    lerp(b1, b2, t1, t2)
}

impl Path {
    fn new(half: f32, deep: f32) -> Self {
        let p: Vec<(f32, f32)> = LOOP.iter().map(|(x, y)| (x * half, y * deep)).collect();
        let n = p.len();
        let get = |i: isize| -> (f32, f32) {
            if i < 0 {
                (2.0 * p[0].0 - p[1].0, 2.0 * p[0].1 - p[1].1)
            } else if i as usize >= n {
                (2.0 * p[n - 1].0 - p[n - 2].0, 2.0 * p[n - 1].1 - p[n - 2].1)
            } else {
                p[i as usize]
            }
        };
        let mut at = vec![p[0]];
        for i in 0..n - 1 {
            let i = i as isize;
            for s in 1..=48 {
                at.push(catmull(
                    get(i - 1),
                    get(i),
                    get(i + 1),
                    get(i + 2),
                    s as f32 / 48.0,
                ));
            }
        }
        let mut run = vec![0.0];
        for w in at.windows(2) {
            let last = run.last().copied().unwrap_or(0.0);
            run.push(last + dist(w[0], w[1]));
        }
        Self { at, run }
    }

    fn len(&self) -> f32 {
        self.run.last().copied().unwrap_or(0.0)
    }

    /// Where the bird is `s` along the path, and which way it flies.
    fn at(&self, s: f32) -> ((f32, f32), (f32, f32)) {
        let s = s.clamp(0.0, self.len());
        let i = self
            .run
            .partition_point(|r| *r < s)
            .clamp(1, self.at.len() - 1);
        let (a, b) = (self.at[i - 1], self.at[i]);
        let seg = (self.run[i] - self.run[i - 1]).max(1e-6);
        let w = ((s - self.run[i - 1]) / seg).clamp(0.0, 1.0);
        let p = (a.0 + (b.0 - a.0) * w, a.1 + (b.1 - a.1) * w);
        // The way it flies, over a little of the path either side, so it
        // turns smoothly from one sample to the next.
        let reach = (self.len() * 0.012).max(0.5);
        let (s0, s1) = ((s - reach).max(0.0), (s + reach).min(self.len()));
        let f = |s: f32| {
            let i = self
                .run
                .partition_point(|r| *r < s)
                .clamp(1, self.at.len() - 1);
            let (a, b) = (self.at[i - 1], self.at[i]);
            let seg = (self.run[i] - self.run[i - 1]).max(1e-6);
            let w = ((s - self.run[i - 1]) / seg).clamp(0.0, 1.0);
            (a.0 + (b.0 - a.0) * w, a.1 + (b.1 - a.1) * w)
        };
        let (q0, q1) = (f(s0), f(s1));
        let d = (q1.0 - q0.0, q1.1 - q0.1);
        let l = d.0.hypot(d.1).max(1e-6);
        (p, (d.0 / l, d.1 / l))
    }
}

/// How far along the loop the bird is at `t` (0 leap to 1 touch), 0 to 1:
/// it leaps off at a third of its speed, is up to speed within the first
/// beats, faster down the dive and over the bottom, slower up the climb,
/// and brakes to nothing as it flares into home.
fn flown(t: f32) -> f32 {
    const STEPS: usize = 240;
    let speed = |t: f32| {
        let start = 0.3 + 0.7 * smooth(t / 0.14);
        let dive = 1.0 + 0.22 * (PI * ((t - 0.12) / 0.5).clamp(0.0, 1.0)).sin();
        let climb = 1.0 - 0.12 * (PI * ((t - 0.6) / 0.22).clamp(0.0, 1.0)).sin();
        let brake = ((1.0 - t) / 0.2).clamp(0.0, 1.0);
        start * dive * climb * brake.powf(0.85)
    };
    let t = t.clamp(0.0, 1.0);
    let step = 1.0 / STEPS as f32;
    let (mut total, mut upto) = (0.0, 0.0);
    for i in 0..STEPS {
        let (a, b) = (i as f32 * step, (i + 1) as f32 * step);
        let v = f32::midpoint(speed(a), speed(b)) * step;
        total += v;
        if b <= t {
            upto += v;
        } else if a < t {
            upto += v * (t - a) / step;
        }
    }
    if total <= 0.0 {
        t
    } else {
        (upto / total).clamp(0.0, 1.0)
    }
}

/// Where the soar has room for its loop: its half width and depth
/// (sub-cells across, sub-cells times two down) on a `size` canvas from
/// `home`, the bird kept off the last row (the keys). None where the screen
/// is too small for it: the bird then stays home.
fn room(home: Place, (w, h): (usize, usize)) -> Option<(f32, f32)> {
    let half_w = f32::from(home.cols);
    let half_h = home.sub_rows();
    // How far the bird reaches from its middle, pitched and nearer.
    let (s, c) = PITCH_MAX.to_radians().sin_cos();
    let grow = (1.0 + NEARER) * 1.08;
    let ext_x = (half_w * c + half_h * s) * grow;
    let ext_y = (half_w * s + half_h * c) * grow;
    let mid = (home.x + half_w, home.y + half_h / 2.0);
    let floor = h as f32 - 2.0;
    let half = (mid.0 - ext_x - 1.0)
        .min(w as f32 - mid.0 - ext_x - 1.0)
        .min(half_w * 4.6);
    let deep = (2.0 * (floor - mid.1) - ext_y - 2.0).min(half_h * 2.0 * 2.6);
    (half >= half_w * 1.6 && deep >= half_h * 2.0 * 1.1).then_some((half, deep))
}

/// The soar can be flown from `home` on a `size` canvas (else the bird
/// stays home and the screen goes straight to its settled state).
pub fn can_soar(home: Place, size: (usize, usize)) -> bool {
    room(home, size).is_some()
}

/// How the bird is at one frame of the soar.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Moment {
    pub pose: Pose,
    pub carry: Carry,
}

impl Moment {
    const HOME: Self = Self {
        pose: Pose::REST,
        carry: Carry::HOME,
    };
}

/// After its feet touch: how far it has sunk under its own weight (0 to
/// 1, a little below 0 as it springs back), dying away to nothing by
/// [`STILL`].
fn settle(n: f32) -> (f32, f32) {
    let tau = (n - TOUCH).max(0.0);
    let left = 1.0 - smooth(tau / (STILL - TOUCH));
    let spring = (-(tau) / 4.2).exp() * (TAU * tau / 11.0).sin();
    (spring * left, left)
}

/// Every frame of the soar from `home` on a `size` canvas, from its first
/// (the bird at home, as it was) to its last (the same): what each part
/// does follows from the frame before, so they are worked out in order.
#[allow(
    clippy::too_many_lines,
    reason = "one frame's every part, in the order each follows from the last"
)]
pub fn soar_frames(home: Place, size: (usize, usize)) -> Vec<Moment> {
    let Some((half, deep)) = room(home, size) else {
        return vec![Moment::HOME; SOAR_FRAMES + 1];
    };
    let path = Path::new(half, deep);
    let air = TOUCH - CROUCH;
    let mut out = Vec::with_capacity(SOAR_FRAMES + 1);
    let (mut beat, mut fan, mut pitch_lag) = (0.0f32, 0.0f32, 0.0f32);
    let mut last: Option<(f32, f32)> = None;
    // Where it is and which way it flies, frame by frame.
    let track: Vec<((f32, f32), (f32, f32))> = (0..=SOAR_FRAMES)
        .map(|i| {
            let n = i as f32;
            if n > CROUCH && n < TOUCH {
                path.at(flown((n - CROUCH) / air) * path.len())
            } else {
                ((0.0, 0.0), (1.0, 0.0))
            }
        })
        .collect();
    // Where it turns about: the frames where its way across changes sign.
    let turns: Vec<usize> = track
        .windows(2)
        .enumerate()
        .filter(|(_, w)| w[0].1.0.signum() != w[1].1.0.signum())
        .map(|(i, _)| i + 1)
        .collect();
    for i in 0..=SOAR_FRAMES {
        let n = i as f32;
        if i == 0 || n >= STILL {
            out.push(Moment::HOME);
            continue;
        }
        let ((px, py), (tx, ty)) = track[i];
        let crouch_t = smooth(n / CROUCH);
        let flare = smooth((n - (TOUCH - FLARE)) / FLARE) * f32::from(n < TOUCH);
        let (sink, remain) = settle(n);
        // It faces the way it flies, and where that changes it turns about
        // in [`TURN`] frames, seen narrower halfway (as a bird turning on a
        // ring seen from the side).
        let face = turns
            .iter()
            .find(|c| (n - **c as f32).abs() < TURN / 2.0)
            .map_or(tx.signum(), |c| {
                let before = track[c - 1].1.0.signum();
                let u = (n - (*c as f32 - TURN / 2.0)) / TURN;
                before * (PI * smooth(u)).cos()
            });
        let face = if n <= CROUCH || n >= TOUCH { 1.0 } else { face };
        let along = ty.atan2(tx.abs()).to_degrees().clamp(-PITCH_MAX, PITCH_MAX) * 0.8;
        let pitch = if n <= CROUCH {
            6.0 * crouch_t
        } else if n < TOUCH {
            let launch = smooth((n - CROUCH) / 6.0);
            let p = along * launch + 6.0 * (1.0 - launch);
            p * (1.0 - flare) - 11.0 * flare
        } else {
            -11.0 * remain * (1.0 - sink.max(0.0) * 0.6)
        };
        let scale = 1.0 + NEARER * (py / deep.max(1.0)).clamp(0.0, 1.0);
        // The wings: three full beats to leave, then beating where it
        // climbs and held, a little lowered, where it glides or dives.
        let beats_end = CROUCH + BEAT * BEATS;
        let want = if n <= CROUCH {
            0.0
        } else if n < beats_end {
            1.0
        } else if n < TOUCH - FLARE + 2.0 {
            (-ty * 2.4).clamp(0.0, 1.0)
        } else {
            0.0
        };
        beat += (want - beat) * 0.3;
        if n < beats_end && n > CROUCH {
            beat = 1.0;
        }
        let phi = TAU * ((n - CROUCH).max(0.0) / BEAT);
        let glide = if n > CROUCH && n < TOUCH {
            (1.0 - beat) * (1.0 - flare)
        } else {
            0.0
        };
        let wing = 1.0 - beat * 0.72 * (1.0 - phi.cos()) - 0.1 * glide;
        let lift = -10.0 * crouch_t * f32::from(n <= CROUCH)
            + beat * (5.0 * phi.cos() - 7.0 * phi.sin().max(0.0))
            + 2.0 * glide
            - 15.0 * flare
            - 15.0 * remain * f32::from(n >= TOUCH);
        // The tail: it trails each beat a little late and swings against
        // the turn of the body; it fans as it climbs, turns and above all
        // as it brakes, then folds as the bird settles.
        let turn = (pitch - pitch_lag).abs() + last.map_or(0.0, |(f, _)| (face - f).abs() * 12.0);
        pitch_lag += (pitch - pitch_lag) * 0.35;
        let want_fan = if n <= CROUCH {
            0.25 * crouch_t
        } else if n < TOUCH {
            (0.18 * beat + (turn / 10.0).min(0.3) + 0.75 * flare).min(0.75)
        } else {
            remain
        };
        fan += (want_fan - fan) * 0.28;
        let fan_now = if n >= TOUCH {
            fan.min(remain.powf(0.8))
        } else {
            fan
        };
        let tail = beat * 9.0 * (phi - 1.1).sin() + 0.6 * (pitch_lag - pitch)
            - 7.0 * flare
            - 7.0 * remain * f32::from(n >= TOUCH);
        let crouch = if n <= CROUCH {
            1.0 - 0.08 * crouch_t
        } else if n < TOUCH {
            1.0 - 0.08 * (1.0 - smooth((n - CROUCH) / 4.0))
        } else {
            1.0 - 0.07 * sink
        };
        let dy_touch = if n >= TOUCH { 1.6 * sink } else { 0.0 };
        last = Some((face, pitch));
        out.push(Moment {
            pose: Pose {
                wing,
                lift,
                tail,
                crouch,
                bank: 0.0,
                fan: fan_now.max(0.0),
            },
            carry: Carry {
                dx: px,
                dy: py / 2.0 + dy_touch,
                scale,
                face,
                pitch,
            },
        });
    }
    keep_on(home, size, &mut out);
    out
}

/// Each frame moved back onto the screen where any of it would leave it
/// (the edges and the keys' row): by just as much as it would, so the
/// path bends smoothly along the edge instead of being cut.
fn keep_on(home: Place, (w, h): (usize, usize), frames: &mut [Moment]) {
    for f in frames.iter_mut() {
        if f.carry == Carry::HOME && f.pose == Pose::REST {
            continue;
        }
        let b = carried_box(home, &f.pose, &f.carry);
        let floor = h as f32 - 2.0;
        let mut d = (0.0, 0.0);
        if b.0 < 0.0 {
            d.0 = -b.0;
        } else if b.2 > w as f32 {
            d.0 = w as f32 - b.2;
        }
        if b.1 < 0.0 {
            d.1 = -b.1;
        } else if b.3 > floor {
            d.1 = floor - b.3;
        }
        f.carry.dx += d.0;
        f.carry.dy += d.1;
    }
}

/// Feathers shed on the way: two from the wing's tip on each of the first
/// beats' downstrokes, three from the tail as it brakes. Each drifts back
/// from where it left, falls a little and fades over its life; none is
/// left by the time the bird is still.
fn shed(home: Place, frames: &[Moment], n: usize, c: &mut Canvas) {
    let m = mask();
    let k = home.k();
    let mid = (
        home.x + f32::from(home.cols),
        home.y + home.sub_rows() / 2.0,
    );
    let centre = (m.wf() / 2.0, m.h as f32 / 2.0);
    let (cw, ch) = c.size();
    let mut born: Vec<(usize, (f32, f32), u32)> = Vec::new();
    for b in 0..BEATS as usize {
        let at = (CROUCH + BEAT * b as f32 + BEAT * 0.5) as usize;
        born.push((at, (0.43, 0.03), b as u32 * 2));
        born.push((at + 1, (0.30, 0.10), b as u32 * 2 + 1));
    }
    let brake = (TOUCH - FLARE * 0.5) as usize;
    for (i, e) in [(0.03, 0.80), (0.22, 0.93), (0.12, 0.88)]
        .iter()
        .enumerate()
    {
        born.push((brake + i * 2, *e, 20 + i as u32));
    }
    for (at, (fx, fy), seed) in born {
        let life = 11.0 + hash(seed + 5) * 5.0;
        let Some(age) = n.checked_sub(at).map(|a| a as f32) else {
            continue;
        };
        if age >= life || at >= frames.len() {
            continue;
        }
        let f = frames[at];
        let p = posed(m, &f.pose, (fx * m.wf(), fy * m.wf()));
        let o = f.carry.out(k, (p.0 - centre.0, p.1 - centre.1));
        let v = (
            -0.25 * f.carry.face + (hash(seed + 9) - 0.5) * 0.4,
            0.3 + hash(seed + 13) * 0.25,
        );
        let x = mid.0 + o.0 + v.0 * age + 0.6 * (age * 0.5 + seed as f32).sin();
        let y = mid.1 + o.1 + v.1 * age + 0.012 * age * age;
        let tone = match age / life {
            a if a < 0.2 => LIGHT,
            a if a < 0.45 => BRIGHT,
            a if a < 0.7 => GOLD,
            _ => DIM,
        };
        if x >= 0.0 && y >= 0.0 && (x as usize) < cw && y < ch as f32 - 2.0 {
            c.put(x as i32, y as i32, tone);
        }
    }
}

/// Frame `n` of the soar from `home` (the bird at rest at the top, all
/// thirty birds home): it crouches, leaps with three full beats, flies its
/// loop around the screen and comes back to land where it was, as it was.
/// Fast stretches leave a faint after-image of the frame before.
pub fn soar(c: &mut Canvas, home: Place, n: usize, tick: usize) {
    let frames = soar_frames(home, c.size());
    let n = n.min(SOAR_FRAMES);
    let f = frames[n];
    let gold = |x: f32, y: f32, _| shimmer(x, y, tick, 1);
    if f == Moment::HOME {
        mark(c, home, tick, LIGHT);
        return;
    }
    let before = frames[n.saturating_sub(1)];
    let moved = (f.carry.dx - before.carry.dx).hypot(2.0 * (f.carry.dy - before.carry.dy));
    c.bloom = (0.15 + moved / 10.0).min(0.45);
    if moved > 2.5 && before != Moment::HOME {
        let trail = Carry {
            dx: before.carry.dx + (f.carry.dx - before.carry.dx) * 0.35,
            dy: before.carry.dy + (f.carry.dy - before.carry.dy) * 0.35,
            ..before.carry
        };
        draw_carried(c, home, &before.pose, &trail, &|_, _, _| DIM);
    }
    draw_carried(c, home, &f.pose, &f.carry, &gold);
    shed(home, &frames, n, c);
}

/// Frame `k` of the light that runs through the bird once it is home: a
/// soft wave of light from its head to the tips of its tail, and (with true
/// colour) a glow that swells around it and fades. Its last frame is the
/// bird at rest.
pub fn glow(c: &mut Canvas, home: Place, k: usize, tick: usize) {
    let m = mask();
    let head = (0.93 * m.wf(), 0.27 * m.wf());
    let tip = (0.02 * m.wf(), 0.86 * m.wf());
    let axis = (tip.0 - head.0, tip.1 - head.1);
    let len2 = axis.0 * axis.0 + axis.1 * axis.1;
    let t = k.min(GLOW_FRAMES) as f32 / GLOW_FRAMES as f32;
    let wave = -0.3 + 1.75 * smooth(t);
    c.bloom = (PI * t).sin() * 0.7;
    draw(c, home, &Pose::REST, &|x, y, _| {
        let u = ((x - head.0) * axis.0 + (y - head.1) * axis.1) / len2;
        let base = shimmer(x, y, tick, 1);
        match (u - wave).abs() {
            d if d < 0.09 => LIGHT,
            d if d < 0.22 => base.max(BRIGHT),
            d if d < 0.3 => base.max(GOLD),
            _ => base,
        }
    });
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
        fan: 0.0,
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

    /// The bird where it rests at the top of the screen, as on *Done*.
    fn top(w: u16, h: u16) -> Place {
        let s = Simurgh::fitting(w.min(48), (h - 2) / 3).expect("a bird fits");
        s.at((w - s.width()) / 2, u16::from(h > 32))
    }

    fn soar_shot(w: u16, h: u16, n: usize, tick: usize) -> Vec<u8> {
        let mut c = canvas(w, h);
        soar(&mut c, top(w, h), n, tick);
        shot(&c)
    }

    #[test]
    fn the_soar_begins_and_ends_as_the_bird_at_home_to_the_sub_cell() {
        for (w, h) in [(80u16, 25u16), (100, 34), (160, 50), (240, 67)] {
            let home = top(w, h);
            assert!(
                can_soar(home, (usize::from(w) * 2, usize::from(h) * 2)),
                "{w}x{h}"
            );
            for tick in [0, 7, 40] {
                let mut rest = canvas(w, h);
                mark(&mut rest, home, tick, LIGHT);
                assert_eq!(
                    soar_shot(w, h, 0, tick),
                    shot(&rest),
                    "{w}x{h}: first frame"
                );
                assert_eq!(
                    soar_shot(w, h, SOAR_FRAMES, tick),
                    shot(&rest),
                    "{w}x{h}: last frame"
                );
                assert_eq!(soar_shot(w, h, SOAR_FRAMES + 9, tick), shot(&rest));
            }
            // In between, it has left home.
            assert_ne!(soar_shot(w, h, SOAR_FRAMES / 2, 0), soar_shot(w, h, 0, 0));
        }
    }

    #[test]
    fn every_frame_of_the_soar_stays_on_the_screen_and_in_time() {
        for (w, h) in [(80u16, 25u16), (120, 40), (160, 50), (240, 67)] {
            let home = top(w, h);
            let size = (usize::from(w) * 2, usize::from(h) * 2);
            let frames = soar_frames(home, size);
            assert_eq!(frames.len(), SOAR_FRAMES + 1);
            for (n, f) in frames.iter().enumerate() {
                let b = carried_box(home, &f.pose, &f.carry);
                assert!(
                    b.0 >= 0.0 && b.1 >= 0.0 && b.2 <= size.0 as f32 && b.3 <= size.1 as f32 - 2.0
                        || *f == Moment::HOME,
                    "{w}x{h} frame {n}: {b:?}"
                );
                let began = std::time::Instant::now();
                let mut c = canvas(w, h);
                soar(&mut c, home, n, n);
                let mut buf = ratatui::buffer::Buffer::empty(Rect::new(0, 0, w, h));
                c.paint(&mut buf, true);
                let took = began.elapsed();
                assert!(
                    took < std::time::Duration::from_millis(60),
                    "{w}x{h} frame {n}: {took:?}"
                );
                // Nothing on the keys' row, at the bottom.
                let (cw, ch) = c.size();
                assert!((0..cw).all(|x| c.get(x, ch - 1) == NONE && c.get(x, ch - 2) == NONE));
                let mut again = canvas(w, h);
                soar(&mut again, home, n, n);
                assert_eq!(shot(&c), shot(&again), "frame {n} is the same every time");
            }
        }
    }

    #[test]
    fn the_soar_flies_a_loop_round_the_screen_and_turns_about() {
        let (w, h) = (160u16, 50u16);
        let home = top(w, h);
        let frames = soar_frames(home, (320, 100));
        let deep = frames.iter().map(|f| f.carry.dy).fold(0.0, f32::max);
        assert!(deep > home.sub_rows() * 1.2, "down the screen: {deep}");
        let right = frames.iter().map(|f| f.carry.dx).fold(0.0, f32::max);
        let left = frames.iter().map(|f| f.carry.dx).fold(0.0, f32::min);
        assert!(right > f32::from(home.cols) * 2.0 && left < -f32::from(home.cols) * 2.0);
        // Out to the right facing right, back along the bottom facing left,
        // home facing right again.
        let i = frames
            .iter()
            .enumerate()
            .max_by(|a, b| a.1.carry.dy.total_cmp(&b.1.carry.dy))
            .map(|(i, _)| i)
            .expect("a deepest frame");
        assert!(frames[i].carry.face < -0.9, "{:?}", frames[i].carry);
        assert!(frames[i].carry.scale > 1.05, "nearer at the bottom");
        assert!(frames[SOAR_FRAMES - 6].carry.face > 0.99);
        // Smooth: no frame jumps from the one before.
        for p in frames.windows(2) {
            let (a, b) = (p[0].carry, p[1].carry);
            let step = (b.dx - a.dx).hypot(2.0 * (b.dy - a.dy));
            assert!(step < f32::from(home.cols) * 0.35, "{a:?} {b:?}");
            assert!((b.pitch - a.pitch).abs() < 7.0, "{a:?} {b:?}");
            assert!((b.face - a.face).abs() < 0.8, "{a:?} {b:?}");
            assert!((b.scale - a.scale).abs() < 0.02);
        }
    }

    #[test]
    fn the_wings_beat_to_leave_and_the_tail_fans_then_folds() {
        let frames = soar_frames(top(160, 50), (320, 100));
        let at = |n: f32| frames[n as usize].pose;
        assert_eq!(at(0.0), Pose::REST);
        assert!(
            at(CROUCH).crouch < 0.95 && at(CROUCH).lift < -8.0,
            "crouched, wings lifted"
        );
        for b in 0..3 {
            let start = CROUCH + BEAT * b as f32;
            assert!(
                at(start + BEAT / 2.0).wing < -0.3,
                "beat {b} down: {:?}",
                at(start + BEAT / 2.0)
            );
            assert!(at(start + BEAT).wing > 0.9, "beat {b} up");
        }
        // The tail spreads as it flies and above all as it brakes, closed at
        // rest.
        let fans: Vec<f32> = frames.iter().map(|f| f.pose.fan).collect();
        assert!(fans[0] == 0.0 && fans[SOAR_FRAMES] == 0.0);
        assert!(fans[(CROUCH + 12.0) as usize] > 0.1, "{fans:?}");
        let flare = fans[(TOUCH - 3.0) as usize];
        assert!(flare > 0.5, "fanned wide as it brakes: {flare}");
        assert!(
            frames[(TOUCH - 3.0) as usize].carry.pitch < -5.0,
            "nose up, braking"
        );
        // It folds as the bird settles, and is still for the last frames.
        assert!(fans[(STILL - 1.0) as usize] < 0.1);
        for f in frames.iter().skip(STILL as usize) {
            assert_eq!(*f, Moment::HOME);
        }
        // A fanned tail is wider than a closed one.
        let width = |fan: f32| {
            let mut c = canvas(80, 40);
            let p = Simurgh::fitting(40, 30).expect("fits").at(20, 4);
            draw(&mut c, p, &Pose { fan, ..Pose::REST }, &|_, _, _| GOLD);
            c.lit()
        };
        assert!(width(1.0) > width(0.0) + 20);
    }

    #[test]
    fn a_small_screen_keeps_the_bird_home() {
        let p = Simurgh::fitting(20, 10).expect("fits").at(10, 0);
        assert!(!can_soar(p, (60, 24)));
        assert!(soar_frames(p, (60, 24)).iter().all(|f| *f == Moment::HOME));
    }

    #[test]
    fn the_light_runs_through_the_bird_once_home() {
        let home = top(160, 50);
        let mut rest = canvas(160, 50);
        mark(&mut rest, home, 3, LIGHT);
        let frame = |k| {
            let mut c = canvas(160, 50);
            glow(&mut c, home, k, 3);
            c
        };
        assert_eq!(
            shot(&frame(GLOW_FRAMES)),
            shot(&rest),
            "it ends as the bird at rest"
        );
        let mid = frame(GLOW_FRAMES / 2);
        assert!(mid.bloom > 0.5);
        let light = |c: &Canvas| {
            shot(c)
                .into_iter()
                .map(|t| usize::from(t == LIGHT))
                .sum::<usize>()
        };
        assert!(light(&mid) > light(&rest) + 20, "a wave of light");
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
