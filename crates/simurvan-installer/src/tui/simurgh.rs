//! Saman's Simurgh (docs/assets/simurgh), drawn from its 1-bit mask in
//! quadrant sub-cells (ADR 0084), and the legend it tells across the
//! install: thirty birds (si morgh) fly to Qaf and become the Simurgh.
//!
//! * [`gather`]: on every screen of the journey the bird is the outline of
//!   itself, and each step brings more of the thirty birds home: each flies
//!   in, lands as a cluster of feathers that lights up, and stays. While the
//!   install runs, the next one breathes with the progress.
//! * [`flap`]: a finished install, and the whole Simurgh beats its wings
//!   three times where it is (ADR 0085): it never moves from its place. It
//!   gathers itself (wings a little lower, chest up, light running in to its
//!   heart), then three full beats, the first the largest and slowest: the
//!   wing turns about its shoulder from a soft root, raised high with its
//!   long feathers splayed apart at the top of each beat and a light running
//!   out along them, beaten down and back with its tips trailing and seen a
//!   little end-on (shorter along its span, never flattened), the far wing
//!   showing behind it in shadow; the body rises a little against each
//!   downstroke, the head follows, the tail fans open with each beat a
//!   little late. Then the wing rises slowly back into the logo's pose with
//!   a small settle, and the tail closes last. Then [`glow`]: a wave of
//!   light from its head to its tail.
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
/// Frames of the flap after a finished install, at 33 ms (30 a second):
/// 3 s from the bird at rest to the bird at rest again.
pub const FLAP_FRAMES: usize = 90;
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

/// The flap's key frames and the wing's turn at each (degrees about the
/// shoulder from the logo's pose; above 0 raised, below 0 beaten down):
/// it gathers itself, then three beats, each up (raised as far as the room
/// above the bird allows, [`raise_for`], times the second number) and down, the first the largest and
/// slowest, each a little smaller and quicker; from the last downstroke
/// the wing rises slowly back to rest ([`fold`]).
const GATHER: f32 = 7.0;
const BEATS: [(f32, f32, f32, f32); 3] = [
    // (top, raise of the most, bottom, turn at the bottom)
    (15.0, 1.0, 25.0, -72.0),
    (32.0, 0.85, 40.0, -60.0),
    (46.0, 0.7, 53.0, -52.0),
];
/// The wing a little lowered as it gathers itself.
const GATHERED: f32 = -14.0;
/// Where the wing has risen back to rest.
const FOLDED: f32 = FLAP_FRAMES as f32;

struct Mask {
    w: usize,
    h: usize,
    ink: Vec<bool>,
    /// Each coarse cell's bird, numbered in the order they come home.
    bird: Vec<u8>,
    cw: usize,
    /// Each bird's centre, in mask pixels, by number.
    centres: Vec<(f32, f32)>,
    /// Every coarse cell with ink, its centre (for the posed bird's box).
    pts: Vec<(f32, f32)>,
    /// The tail's direction from its root, radians (the middle of its fan).
    tail_axis: f32,
    /// The wing's direction from the shoulder, radians (the middle of its
    /// feathers).
    wing_axis: f32,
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
            wing_axis: 0.0,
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
        let shoulder = m.shoulder();
        let wing: Vec<(f32, f32)> = m
            .pts
            .iter()
            .filter(|p| m.part(p.0, p.1) == Part::Wing)
            .copied()
            .collect();
        let w = mean(&wing);
        m.wing_axis = (w.1 - shoulder.1).atan2(w.0 - shoulder.0);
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

    /// The part a point belongs to while the bird flaps: as
    /// [`Mask::part`], and the underside of the wing's lowest feather,
    /// which dips below the line the landing folds the wing on, is wing
    /// too.
    fn flap_part(&self, x: f32, y: f32) -> Part {
        let w = self.wf();
        match self.part(x, y) {
            Part::Body if y < 0.455 * w && x >= 0.40 * w && x < 0.62 * w => Part::Wing,
            p => p,
        }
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
    /// The far wing, seen behind the body and the near wing as it beats.
    Far,
}

/// How the bird holds itself.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Pose {
    /// The wing's hinge, as the cosine of its angle seen from the side: 1
    /// raised as in the logo, near 0 edge-on, below 0 beaten down (the
    /// stopped install's landing).
    pub wing: f32,
    /// The wing turned about the shoulder, degrees (below 0: lifted back).
    pub lift: f32,
    /// The tail turned about its root, degrees.
    pub tail: f32,
    /// The body's height about the feet (below 1: crouched; above 1: the
    /// chest up).
    pub crouch: f32,
    /// The whole bird turned about its middle, degrees (below 0: nose up).
    pub bank: f32,
    /// The tail's feathers fanned about its root: 0 closed as in the logo,
    /// 1 spread to twice its angle.
    pub fan: f32,
    /// The flap (ADR 0085): the wing turned about its shoulder, degrees,
    /// from a soft root (none of it at the shoulder, all of it a seventh of
    /// the bird out), so it stays joined to the body: above 0 raised higher
    /// than in the logo, below 0 beaten down and back.
    pub stroke: f32,
    /// How far the wing's outer feathers trail its turn, degrees (above 0:
    /// higher than the wing), more toward their tips.
    pub trail: f32,
    /// The wing's long feathers splayed apart about the shoulder (0 as in
    /// the logo), more toward their tips, on the side away from the head.
    pub splay: f32,
    /// The wing's length along its span as it is seen (1 as in the logo,
    /// less seen a little end-on): shorter along the span, never flattened
    /// across it.
    pub span: f32,
    /// How far the far wing shows apart from the near one (0: hidden
    /// exactly behind it).
    pub far: f32,
    /// The head turned about the neck, degrees (below 0: lifted), more
    /// toward the crest and the beak.
    pub head: f32,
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
        stroke: 0.0,
        trail: 0.0,
        splay: 0.0,
        span: 1.0,
        far: 0.0,
        head: 0.0,
    };

    /// Whether the flap's own motions are in it (else it is drawn as ADR
    /// 0084 drew it, the same to the sub-cell).
    fn flapping(&self) -> bool {
        self.stroke != 0.0
            || self.trail != 0.0
            || self.splay != 0.0
            || (self.span - 1.0).abs() > f32::EPSILON
            || self.far != 0.0
            || self.head != 0.0
    }

    /// The near wing's motion, or the far wing's: a little higher and more
    /// forward, smaller (farther away), as far apart as `far`.
    fn wing_motion(&self, far: bool) -> WingMotion {
        if far {
            WingMotion {
                stroke: self.stroke + 15.0 * self.far,
                trail: self.trail,
                splay: self.splay * 0.8,
                span: self.span * (1.0 - 0.14 * self.far),
            }
        } else {
            WingMotion {
                stroke: self.stroke,
                trail: self.trail,
                splay: self.splay,
                span: self.span,
            }
        }
    }
}

/// One wing's part of a [`Pose`].
#[derive(Debug, Clone, Copy)]
struct WingMotion {
    stroke: f32,
    trail: f32,
    splay: f32,
    span: f32,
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
/// The wing's soft root (in mask widths from the shoulder): none of the
/// stroke at the first, all of it from the second.
const ROOT: (f32, f32) = (0.03, 0.15);
/// Where the outer feathers begin to trail and where they all do.
const TIPS: (f32, f32) = (0.18, 0.55);
/// Where the long feathers begin to splay apart and where they all do.
const FINGERS: (f32, f32) = (0.15, 0.5);
/// The neck the head turns about, and how its turn grows out from it (in
/// mask widths).
const NECK: (f32, f32) = (0.80, 0.47);
const NECK_REACH: (f32, f32) = (0.04, 0.2);

/// 0 below `a`, 1 from `b`, eased between.
fn between(v: f32, (a, b): (f32, f32)) -> f32 {
    let t = ((v - a) / (b - a)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// The head: what of the body turns with it.
fn in_head(m: &Mask, x: f32, y: f32) -> bool {
    x >= 0.76 * m.wf() && y < 0.405 * m.wf()
}

/// How far a wing point `r` (mask pixels) from the shoulder is turned.
fn wing_turn(m: &Mask, w: &WingMotion, r: f32) -> f32 {
    let r = r / m.wf();
    w.stroke * between(r, ROOT) + w.trail * between(r, TIPS)
}

/// How much a wing point `r` from the shoulder, `off` from the wing's
/// middle line, is splayed: its angle from that line grows by this on the
/// side away from the head (the feathers nearer the head, the highest,
/// stay as they are).
fn splayed(m: &Mask, w: &WingMotion, r: f32, off: f32) -> f32 {
    if off < 0.0 {
        1.0 + w.splay * between(r / m.wf(), FINGERS)
    } else {
        1.0
    }
}

/// A point of the wing (mask pixels from the shoulder) as `w` poses it:
/// seen shorter along its span, splayed, then turned about the shoulder
/// from its soft root out. Each step keeps or scales the distance from the
/// shoulder, so [`wing_back`] undoes it exactly.
fn wing_out(m: &Mask, w: &WingMotion, d: (f32, f32)) -> (f32, f32) {
    let a = m.wing_axis;
    let (ax, ay) = (a.cos(), a.sin());
    let u = (d.0 * ax + d.1 * ay) * w.span;
    let v = -d.0 * ay + d.1 * ax;
    let d = (u * ax - v * ay, u * ay + v * ax);
    let r = d.0.hypot(d.1);
    let off = wrap(d.1.atan2(d.0) - a);
    let b = a + off * splayed(m, w, r, off);
    rot((r * b.cos(), r * b.sin()), wing_turn(m, w, r))
}

/// [`wing_out`] the other way.
fn wing_back(m: &Mask, w: &WingMotion, d: (f32, f32)) -> (f32, f32) {
    let a = m.wing_axis;
    let r = d.0.hypot(d.1);
    let d = rot(d, -wing_turn(m, w, r));
    let off = wrap(d.1.atan2(d.0) - a);
    let b = a + off / splayed(m, w, r, off);
    let d = (r * b.cos(), r * b.sin());
    let (ax, ay) = (a.cos(), a.sin());
    let u = (d.0 * ax + d.1 * ay) / w.span.max(0.2);
    let v = -d.0 * ay + d.1 * ax;
    (u * ax - v * ay, u * ay + v * ax)
}

/// How far a point `r` (mask pixels) from the neck turns with the head.
fn head_turn(m: &Mask, pose: &Pose, r: f32) -> f32 {
    pose.head * between(r / m.wf(), NECK_REACH)
}

/// The point of the mask that lands at `q` (mask pixels, the bird's own
/// frame) in `pose`, if any: each part is mapped back by its own motion.
fn source(m: &Mask, pose: &Pose, q: (f32, f32)) -> Option<(f32, f32, Part)> {
    let c = (m.wf() / 2.0, m.h as f32 / 2.0);
    let r = rot((q.0 - c.0, q.1 - c.1), -pose.bank);
    let (x, y) = (r.0 + c.0, r.1 + c.1);
    let feet = m.h as f32;
    let y = feet + (y - feet) / pose.crouch.max(0.2);
    if pose.flapping() {
        return flapped(m, pose, (x, y));
    }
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
    tail_source(m, pose, (x, y))
}

fn tail_source(m: &Mask, pose: &Pose, (x, y): (f32, f32)) -> Option<(f32, f32, Part)> {
    let t = m.tail_root();
    let r = fanned(m, rot((x - t.0, y - t.1), -pose.tail), pose.fan, false);
    let src = (t.0 + r.0, t.1 + r.1);
    (m.part(src.0, src.1) == Part::Tail && m.ink(src.0, src.1)).then_some((
        src.0,
        src.1,
        Part::Tail,
    ))
}

/// [`source`] while it flaps, from front to back: the near wing, the body
/// (the head turned on its neck), the tail, the far wing.
fn flapped(m: &Mask, pose: &Pose, (x, y): (f32, f32)) -> Option<(f32, f32, Part)> {
    let s = m.shoulder();
    let wing = |far: bool| {
        let d = wing_back(m, &pose.wing_motion(far), (x - s.0, y - s.1));
        let src = (s.0 + d.0, s.1 + d.1);
        (m.flap_part(src.0, src.1) == Part::Wing && m.ink(src.0, src.1)).then_some(src)
    };
    if let Some(src) = wing(false) {
        return Some((src.0, src.1, Part::Wing));
    }
    let n = (NECK.0 * m.wf(), NECK.1 * m.wf());
    let d = (x - n.0, y - n.1);
    let h = rot(d, -head_turn(m, pose, d.0.hypot(d.1)));
    let head = (n.0 + h.0, n.1 + h.1);
    let body = |p: (f32, f32)| m.flap_part(p.0, p.1) == Part::Body && m.ink(p.0, p.1);
    // Inside the head's reach the turned head; outside it the body as it
    // is, and the head where it has turned out over it.
    let hit = if in_head(m, x, y) {
        body(head).then_some(head)
    } else if in_head(m, head.0, head.1) && body(head) {
        Some(head)
    } else {
        body((x, y)).then_some((x, y))
    };
    if let Some(p) = hit {
        return Some((p.0, p.1, Part::Body));
    }
    if let Some(t) = tail_source(m, pose, (x, y)) {
        return Some(t);
    }
    if pose.far > 0.0 {
        return wing(true).map(|src| (src.0, src.1, Part::Far));
    }
    None
}

/// Where a point of the mask is in `pose` ([`source`] the other way), and
/// for a wing's point while it flaps, where the far wing's is too.
fn posed(m: &Mask, pose: &Pose, p: (f32, f32)) -> [Option<(f32, f32)>; 2] {
    let flap = pose.flapping();
    let s = m.shoulder();
    let mut far = None;
    let part = if flap {
        m.flap_part(p.0, p.1)
    } else {
        m.part(p.0, p.1)
    };
    let (x, y) = match part {
        Part::Body | Part::Far => {
            if flap && in_head(m, p.0, p.1) {
                let n = (NECK.0 * m.wf(), NECK.1 * m.wf());
                let d = (p.0 - n.0, p.1 - n.1);
                let h = rot(d, head_turn(m, pose, d.0.hypot(d.1)));
                (n.0 + h.0, n.1 + h.1)
            } else {
                p
            }
        }
        Part::Wing if flap => {
            let d = (p.0 - s.0, p.1 - s.1);
            let o = wing_out(m, &pose.wing_motion(false), d);
            if pose.far > 0.0 {
                let f = wing_out(m, &pose.wing_motion(true), d);
                far = Some((s.0 + f.0, s.1 + f.1));
            }
            (s.0 + o.0, s.1 + o.1)
        }
        Part::Wing => {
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
    let whole = |(x, y): (f32, f32)| {
        let feet = m.h as f32;
        let y = feet + (y - feet) * pose.crouch;
        let c = (m.wf() / 2.0, m.h as f32 / 2.0);
        let r = rot((x - c.0, y - c.1), pose.bank);
        (r.0 + c.0, r.1 + c.1)
    };
    [Some(whole((x, y))), far.map(whole)]
}

/// The bird into `c` at `p` in `pose`, each covered sub-cell in the tone
/// `shade` gives its source point (mask pixels) and bird; a sub-cell only
/// partly covered is a step darker, so the edge is shaded, not stepped.
fn draw(c: &mut Canvas, p: Place, pose: &Pose, shade: &dyn Fn(f32, f32, usize) -> u8) {
    paint(c, p, pose, 0.0, &|x, y, b, _| shade(x, y, b));
}

/// A sub-cell as sampled: how many of its six samples are covered, the
/// point of the mask (and its part) at its middle, and whether that has
/// moved from where it is at rest.
type Sample = (usize, (f32, f32, Part), bool);

/// [`draw`], each sub-cell's tone from its source point, bird and part.
/// Every sub-cell is sampled at six points mapped back through the pose
/// exactly (fractions of a sub-cell included), so the bird moves smoothly;
/// with true colour a sub-cell it only touches lights the cell's ground by
/// `soft` of what it covers (0: not at all, as at rest).
fn paint(
    c: &mut Canvas,
    p: Place,
    pose: &Pose,
    soft: f32,
    shade: &dyn Fn(f32, f32, usize, Part) -> u8,
) {
    let m = mask();
    let k = p.k();
    let (cw, ch) = c.size();
    let still = *pose == Pose::REST;
    let wide = 2.0 * f32::from(p.cols);
    let tall = p.sub_rows();
    let (bx0, by0, bx1, by1) = if still {
        (p.x - 1.0, p.y - 1.0, p.x + wide + 1.0, p.y + tall + 1.0)
    } else if pose.flapping() {
        // Every inked point of the mask taken through the pose, with a
        // coarse cell's reach around it.
        let mut b = (f32::MAX, f32::MAX, f32::MIN, f32::MIN);
        for q in &m.pts {
            for (x, y) in posed(m, pose, *q).into_iter().flatten() {
                b = (b.0.min(x), b.1.min(y), b.2.max(x), b.3.max(y));
            }
        }
        let reach = COARSE as f32;
        (
            p.x + (b.0 - reach) / k,
            p.y + (b.1 - reach) / (2.0 * k),
            p.x + (b.2 + reach) / k,
            p.y + (b.3 + reach) / (2.0 * k),
        )
    } else {
        let (mx, my) = (wide * 0.3, tall * 0.45);
        (p.x - mx, p.y - my, p.x + wide + mx, p.y + tall + my)
    };
    let x0 = bx0.floor().max(0.0) as usize;
    let y0 = by0.floor().max(0.0) as usize;
    let x1 = (bx1.ceil().max(0.0) as usize).min(cw).max(x0);
    let y1 = (by1.ceil().max(0.0) as usize).min(ch).max(y0);
    let bw = x1 - x0;
    // Each sub-cell: how many of its samples are covered, by which part,
    // from which point of the mask, and whether what covers it has moved
    // from where it is at rest.
    let mut at: Vec<Option<Sample>> = vec![None; bw * (y1 - y0)];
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
                            first = Some((src, dist(q, (src.0, src.1)) > 1.5 * k));
                        }
                    }
                }
            }
            if let Some((src, moved)) = first {
                at[(sy - y0) * bw + (sx - x0)] = Some((hits, src, moved));
            }
        }
    }
    // The near wing, where it has moved over the body or the tail, is cut
    // out of them by a hairline of night: its feathers read over what is
    // behind them.
    let cut = |sx: usize, sy: usize| {
        let near = |x: usize, y: usize| {
            (x >= x0 && x < x1 && y >= y0 && y < y1)
                .then(|| at[(y - y0) * bw + (x - x0)])
                .flatten()
                .is_some_and(|(h, src, moved)| h >= 3 && moved && src.2 == Part::Wing)
        };
        pose.flapping()
            && (near(sx + 1, sy)
                || near(sx.wrapping_sub(1), sy)
                || near(sx, sy + 1)
                || near(sx, sy.wrapping_sub(1)))
    };
    for sy in y0..y1 {
        for sx in x0..x1 {
            let Some((hits, src, _)) = at[(sy - y0) * bw + (sx - x0)] else {
                continue;
            };
            if src.2 != Part::Wing && cut(sx, sy) {
                continue;
            }
            let mut tone = shade(src.0, src.1, m.bird(src.0, src.1), src.2);
            if tone == NONE {
                continue;
            }
            if hits < 3 {
                if soft > 0.0 {
                    c.touch(sx, sy, tone, soft * hits as f32 / 6.0);
                }
                continue;
            }
            // A wing beaten below the shoulder shows its underside, in
            // shadow: it reads apart from the body and the tail behind it.
            if src.2 == Part::Wing && pose.wing < 0.1 && tone > GHOST {
                tone = tone.min(EMBERED);
            }
            if hits < 5 && tone > DIM {
                if soft > 0.0 {
                    c.touch(sx, sy, tone, soft * hits as f32 / 6.0);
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

/// `t` eased in and out over 0 to 1, as a pendulum swings.
fn swing(t: f32) -> f32 {
    let t = t.clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// The fold from the last downstroke back to rest at `u` (0 to 1): no
/// speed to begin with, fastest a third of the way, then slowly in, with a
/// small rise past rest and back (as much as `raise` allows) to settle.
fn fold(u: f32, raise: f32) -> f32 {
    let u = u.clamp(0.0, 1.0);
    let left = (1.0 - u).powi(3) * (1.0 + 3.0 * u);
    let settle = 0.3 * raise.min(6.0) * (PI * ((u - 0.68) / 0.32).clamp(0.0, 1.0)).sin().powi(2);
    BEATS[2].3 * left + settle
}

/// The wing's turn at frame `t` of the flap (degrees from the logo's
/// pose), its tops raised by up to `raise`.
fn stroke_at(t: f32, raise: f32) -> f32 {
    if t <= 0.0 || t >= FOLDED {
        return 0.0;
    }
    let mut keys = [(0.0, 0.0); 8];
    keys[1] = (GATHER, GATHERED);
    for (i, (top, of, bottom, down)) in BEATS.iter().enumerate() {
        keys[2 + 2 * i] = (*top, raise * of);
        keys[3 + 2 * i] = (*bottom, *down);
    }
    let last = keys[7].0;
    if t >= last {
        return fold((t - last) / (FOLDED - last), raise);
    }
    let i = keys.partition_point(|k| k.0 <= t).clamp(1, 7);
    let ((t0, v0), (t1, v1)) = (keys[i - 1], keys[i]);
    v0 + (v1 - v0) * swing((t - t0) / (t1 - t0))
}

/// How far down the wing is beaten at `stroke` (0 at rest, 1 at the
/// first beat's bottom).
fn down(stroke: f32) -> f32 {
    (stroke / BEATS[0].3).clamp(0.0, 1.0)
}

/// Where the wing's tips point at frame `t` (degrees, as the stroke):
/// they follow the wing on a soft spring, trailing it as it turns and
/// flicking past it as it stops, at the top and the bottom of each beat.
fn tips(n: usize, raise: f32) -> f32 {
    tips_through(n, raise)[n]
}

/// [`tips`] at every frame up to `n`.
fn tips_through(n: usize, raise: f32) -> Vec<f32> {
    const STEPS: usize = 4;
    let omega = TAU / 6.5;
    let damping = 2.0 * 0.5 * omega;
    let (mut at, mut speed) = (0.0f32, 0.0f32);
    let dt = 1.0 / STEPS as f32;
    let mut out = Vec::with_capacity(n + 1);
    for i in 0..=n * STEPS {
        if i % STEPS == 0 {
            out.push(at);
        }
        let s = stroke_at(i as f32 * dt, raise);
        speed += (omega * omega * (s - at) - damping * speed) * dt;
        at += speed * dt;
    }
    out
}

/// One frame of the flap: how the bird holds itself, how bright it is (0
/// to 1: the light it gathers and the glow at the top of each beat) and
/// the light running out along the wing (how far, in mask widths from the
/// shoulder; none when below 0).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Beat {
    pub pose: Pose,
    pub light: f32,
    pub run: f32,
}

/// Frame `n` of the flap with its tops raised by up to `raise` degrees:
/// every part follows the wing's turn, some a little late, as a body and
/// feathers do; frame 0 and every frame from [`FLAP_FRAMES`] are the bird at
/// rest.
pub fn beat(n: usize, raise: f32) -> Beat {
    beat_with(n, raise, tips(n.min(FLAP_FRAMES), raise))
}

/// [`beat`], the wing's tips pointing at `tip`.
fn beat_with(n: usize, raise: f32, tip: f32) -> Beat {
    let t = n as f32;
    if n == 0 || t >= FOLDED {
        return Beat {
            pose: Pose::REST,
            light: 0.0,
            run: -1.0,
        };
    }
    let at = |late: f32| stroke_at(t - late, raise);
    let s = at(0.0);
    // How much of the flap is in it: none at rest, all through the beats.
    let whole = swing(t / 8.0) * (1.0 - swing((t - 54.0) / 30.0));
    let top = |v: f32| swing((v - GATHERED) / (raise - GATHERED).max(1.0));
    let gathering = swing(t / GATHER) * (1.0 - swing((t - GATHER) / 6.0));
    // The chest lifts as it gathers itself and against each downstroke,
    // a little late, and settles once more as the wing comes home.
    let after = t - 66.0;
    let settle = if after > 0.0 {
        -0.006 * (-after / 7.0).exp() * (TAU * after / 14.0).sin() * (1.0 - swing((t - 80.0) / 9.0))
    } else {
        0.0
    };
    let bob = down(at(1.5)) * whole + 0.5 * gathering - 0.3 * top(at(1.5)) * whole;
    let tail_in = swing((t - 2.0) / 10.0) * (1.0 - swing((t - 70.0) / 20.0));
    let pose = Pose {
        stroke: s,
        trail: (tip - s) * (1.0 - swing((t - 80.0) / 9.0)),
        splay: 0.8 * whole * top(at(0.5)).powi(2),
        span: 1.0 - 0.16 * whole * (PI * down(s)).sin(),
        far: 0.9 * whole,
        head: -4.0 * (down(at(3.0)) * whole + 0.4 * gathering),
        crouch: 1.0 + 0.022 * bob + settle,
        fan: tail_in * (0.32 + 0.4 * down(at(3.5))),
        tail: tail_in * 5.0 * (down(at(4.0)) - 0.35),
        ..Pose::REST
    };
    // The light: gathered as it readies itself, a glow at the top of each
    // beat (the first the brightest), fading as it folds.
    let mut light = 0.45 * gathering + 0.3 * whole;
    let mut run = -1.0f32;
    for (i, (peak, ..)) in BEATS.iter().enumerate() {
        let d = (t - peak) / 3.0;
        light = light.max((1.0 - 0.12 * i as f32) * (-d * d).exp());
        // Out along the wing from its root to its tips over the upstroke.
        let u = (t - (peak - 5.0)) / 7.0;
        if (0.0..=1.0).contains(&u) {
            run = 0.08 + 0.55 * u;
        }
    }
    Beat {
        pose,
        light: light.clamp(0.0, 1.0) * (1.0 - swing((t - 60.0) / 22.0)),
        run,
    }
}

/// The highest any frame of the flap reaches with its tops raised by
/// `raise` (mask pixels above the logo's own top, below 0; a fraction of a
/// pixel is none).
#[cfg(test)]
fn flap_top(raise: f32) -> f32 {
    let m = mask();
    let s = m.shoulder();
    // Only the wing's outer half can rise past the logo's top.
    let outer: Vec<(f32, f32)> = m
        .pts
        .iter()
        .filter(|q| m.flap_part(q.0, q.1) == Part::Wing && dist(**q, s) > 0.3 * m.wf())
        .copied()
        .collect();
    let tips = tips_through(FLAP_FRAMES, raise);
    let mut top = f32::MAX;
    for (n, tip) in tips.iter().enumerate() {
        let pose = beat_with(n, raise, *tip).pose;
        for q in &outer {
            for p in posed(m, &pose, *q).into_iter().flatten() {
                top = top.min(p.1);
            }
        }
    }
    let rest = m.pts.iter().map(|q| q.1).fold(f32::MAX, f32::min);
    (top - rest + 0.5).min(0.0)
}

/// How high the wing is raised at the top of a beat for a bird at `home`:
/// 12 degrees above the logo's pose where there is room above it (two sub-cells
/// at most), less where there is not, so nothing is drawn above the room
/// it has.
pub fn raise_for(home: Place) -> f32 {
    let room = home.y.min(2.0) * 2.0 * home.k();
    RAISES
        .iter()
        .zip(RAISE_TOPS)
        .find(|(_, top)| *top >= -room)
        .map_or(RAISES[RAISES.len() - 1], |(r, _)| *r)
}

/// The raises tried, highest first, and how far above the logo's top each
/// flap reaches ([`flap_top`], worked out once here so no frame waits on
/// it; a test checks them).
const RAISES: [f32; 10] = [12.0, 10.0, 8.0, 6.0, 4.0, 2.0, 0.0, -2.0, -4.0, -6.0];
const RAISE_TOPS: [f32; 10] = [
    -15.28, -13.25, -11.11, -8.84, -6.47, -3.79, -1.21, 0.0, 0.0, 0.0,
];

/// The sub-cells (left, top, right, bottom; the last two past the end) the
/// flap of a bird at `home` may draw in on a `size` canvas: its own box,
/// a fifth of its width either side, up to two sub-cells above it and two
/// below it, never past the screen.
#[cfg(test)]
pub fn flap_room(home: Place, (w, h): (usize, usize)) -> (usize, usize, usize, usize) {
    let wide = 2.0 * f32::from(home.cols);
    let x0 = (home.x - wide * 0.2).max(0.0) as usize;
    let x1 = ((home.x + wide * 1.2).ceil() as usize).min(w);
    let y0 = (home.y - 2.0).max(0.0) as usize;
    let y1 = ((home.y + home.sub_rows()).ceil() as usize + 2).min(h);
    (x0, y0, x1, y1)
}

/// Frame `n` of the flap of a bird at `home` (at rest, all thirty birds
/// home): it beats its wings three times where it is and comes back to
/// rest, as it was. With true colour a glow swells around it at the top of
/// each beat and its edges are soft.
pub fn flap(c: &mut Canvas, home: Place, n: usize, tick: usize) {
    let b = beat(n.min(FLAP_FRAMES), raise_for(home));
    if b.pose == Pose::REST {
        mark(c, home, tick, LIGHT);
        return;
    }
    let m = mask();
    let s = m.shoulder();
    c.bloom = 0.1 + 0.45 * b.light;
    let pose = b.pose;
    let soft = swing(n as f32 / 4.0) * swing((FOLDED - n as f32) / 6.0);
    paint(c, home, &pose, soft, &|x, y, _, part| {
        let gold = shimmer(x, y, tick, 1);
        let r = dist((x, y), s) / m.wf();
        match part {
            // The far wing, in shadow behind.
            Part::Far => EMBERED,
            Part::Wing => {
                // A glow at the top of each beat, brightest at the tips,
                // and a light running out along the feathers before it.
                let mut t = gold;
                if b.light > 0.55 || (b.run >= 0.0 && r > b.run - 0.1 && r < b.run + 0.04) {
                    t = t.max(BRIGHT);
                }
                if b.light > 0.88 && r > 0.4 {
                    t = LIGHT;
                }
                t
            }
            _ => {
                if b.light > 0.7 {
                    gold.max(BRIGHT)
                } else {
                    gold
                }
            }
        }
    });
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
        ..Pose::REST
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

    /// The screens the flap is checked on.
    const SCREENS: [(u16, u16); 5] = [(80, 25), (100, 34), (120, 40), (160, 50), (240, 67)];

    fn flap_canvas(w: u16, h: u16, n: usize, tick: usize) -> Canvas {
        let mut c = canvas(w, h);
        flap(&mut c, top(w, h), n, tick);
        c
    }

    /// The canvas as the screen shows it, cell by cell (true colour or
    /// the console).
    fn cells_of(c: &Canvas, w: u16, h: u16, rgb: bool) -> ratatui::buffer::Buffer {
        let mut buf = ratatui::buffer::Buffer::empty(Rect::new(0, 0, w, h));
        c.paint(&mut buf, rgb);
        buf
    }

    #[test]
    fn the_flap_begins_and_ends_as_the_bird_at_rest_cell_for_cell() {
        for (w, h) in SCREENS {
            let home = top(w, h);
            for tick in [0, 7, 40] {
                let mut rest = canvas(w, h);
                mark(&mut rest, home, tick, LIGHT);
                for n in [0, FLAP_FRAMES, FLAP_FRAMES + 9] {
                    let c = flap_canvas(w, h, n, tick);
                    assert_eq!(shot(&c), shot(&rest), "{w}x{h} frame {n}");
                    for rgb in [false, true] {
                        assert_eq!(
                            cells_of(&c, w, h, rgb),
                            cells_of(&rest, w, h, rgb),
                            "{w}x{h} frame {n} rgb {rgb}"
                        );
                    }
                }
            }
            // In between, it beats its wings.
            assert_ne!(
                shot(&flap_canvas(w, h, 25, 0)),
                shot(&flap_canvas(w, h, 0, 0))
            );
        }
    }

    #[test]
    fn the_bird_never_leaves_its_place() {
        let m = mask();
        let body: Vec<(f32, f32)> = m
            .pts
            .iter()
            .filter(|p| m.flap_part(p.0, p.1) == Part::Body && !in_head(m, p.0, p.1))
            .copied()
            .collect();
        let middle = |pose: &Pose| {
            let at: Vec<(f32, f32)> = body.iter().filter_map(|p| posed(m, pose, *p)[0]).collect();
            mean(&at)
        };
        let rest = middle(&Pose::REST);
        for (w, h) in SCREENS {
            let home = top(w, h);
            let raise = raise_for(home);
            for n in 0..=FLAP_FRAMES + 3 {
                let pose = beat(n, raise).pose;
                // Its feet stay where they are; the body only rises and
                // sinks a little over them, never across.
                let feet = (0.7 * m.wf(), m.h as f32);
                assert_eq!(posed(m, &pose, feet)[0], Some(feet), "frame {n}");
                let at = middle(&pose);
                assert!((at.0 - rest.0).abs() < 1e-3, "{w}x{h} frame {n}: {at:?}");
                let lifted = (at.1 - rest.1).abs() / (2.0 * home.k());
                assert!(lifted <= 2.0, "{w}x{h} frame {n}: {lifted} sub-cells");
            }
        }
    }

    #[test]
    fn it_beats_its_wings_three_times_the_first_the_largest() {
        let raise = raise_for(top(160, 50));
        let strokes: Vec<f32> = (0..=FLAP_FRAMES)
            .map(|n| beat(n, raise).pose.stroke)
            .collect();
        // The tops of the beats: the wing at its highest, well above where
        // it was beaten down to on either side.
        let tops: Vec<usize> = (1..FLAP_FRAMES)
            .filter(|n| strokes[*n] >= strokes[n - 1] && strokes[*n] > strokes[n + 1])
            .filter(|n| {
                let low = |r: &[f32]| r.iter().copied().fold(f32::MAX, f32::min);
                strokes[*n] - low(&strokes[..*n]) > 20.0 && strokes[*n] - low(&strokes[*n..]) > 20.0
            })
            .collect();
        assert_eq!(tops.len(), 3, "{tops:?} {strokes:?}");
        // Each beat down a little less deep and a little quicker than the
        // last.
        let bottoms: Vec<f32> = BEATS.iter().map(|b| strokes[b.2 as usize]).collect();
        assert!(
            bottoms[0] < bottoms[1] && bottoms[1] < bottoms[2],
            "{bottoms:?}"
        );
        assert!(bottoms[0] < -60.0, "a full beat: {bottoms:?}");
        let long = |i: usize| BEATS[i].2 - if i == 0 { GATHER } else { BEATS[i - 1].2 };
        assert!(long(0) > long(1) && long(1) > long(2));
        // Gathered first: the wing a little lowered and the chest up.
        let g = beat(GATHER as usize, raise).pose;
        assert!(g.stroke < -8.0 && g.crouch > 1.0, "{g:?}");
        // Splayed at the top of each beat, closed again at the bottom.
        for (top, _, bottom, _) in BEATS {
            assert!(beat(top as usize, raise).pose.splay > 0.4);
            assert!(beat(bottom as usize, raise).pose.splay < 0.1);
        }
        // Smooth: no frame turns the wing much further than the last.
        for w in strokes.windows(2) {
            assert!((w[1] - w[0]).abs() < 22.0, "{strokes:?}");
        }
    }

    #[test]
    fn the_tail_fans_with_each_beat_and_closes_last() {
        let raise = raise_for(top(160, 50));
        let frames: Vec<Pose> = (0..=FLAP_FRAMES + 5).map(|n| beat(n, raise).pose).collect();
        assert_eq!(frames[0].fan, 0.0);
        for (n, f) in frames.iter().enumerate().skip(FLAP_FRAMES) {
            assert_eq!(*f, Pose::REST, "frame {n}");
        }
        for (n, f) in frames
            .iter()
            .enumerate()
            .take(BEATS[2].2 as usize + 1)
            .skip(10)
        {
            assert!(f.fan > 0.15, "spread through the beats: frame {n} {f:?}");
        }
        // Wider just after each downstroke than at the top before it.
        for (top, _, bottom, _) in BEATS {
            assert!(frames[bottom as usize + 3].fan > frames[top as usize].fan + 0.05);
        }
        // It closes after the wing is home.
        let last = |f: &dyn Fn(&Pose) -> bool| frames.iter().rposition(f).unwrap_or(0);
        let wing = last(&|p| p.stroke.abs() > 0.5);
        let tail = last(&|p| p.fan > 0.002);
        assert!(tail > wing, "tail {tail} after wing {wing}");
        // A fanned tail is drawn wider than a closed one.
        let width = |fan: f32| {
            let mut c = canvas(80, 40);
            let p = Simurgh::fitting(40, 30).expect("fits").at(20, 4);
            draw(&mut c, p, &Pose { fan, ..Pose::REST }, &|_, _, _| GOLD);
            c.lit()
        };
        assert!(width(1.0) > width(0.0) + 20);
    }

    /// Sub-cells of the near wing alone in `pose`.
    fn wing_cells(pose: &Pose) -> usize {
        let mut c = canvas(120, 60);
        let p = Simurgh::fitting(48, 30).expect("fits").at(36, 12);
        paint(&mut c, p, pose, 0.0, &|_, _, _, part| {
            if part == Part::Wing { GOLD } else { NONE }
        });
        c.lit()
    }

    #[test]
    fn the_wing_is_never_squashed() {
        // Turned and seen a little end-on, never flattened: in every frame
        // the near wing covers most of what it covers at rest.
        let rest = wing_cells(&Pose::REST);
        let raise = raise_for(top(160, 50));
        for n in 0..=FLAP_FRAMES {
            let pose = beat(n, raise).pose;
            let now = wing_cells(&pose);
            assert!(
                now * 100 >= rest * 72,
                "frame {n}: {now} of {rest} ({pose:?})"
            );
            // Far from it, it would not cover more and more either.
            assert!(now * 100 <= rest * 140, "frame {n}: {now} of {rest}");
        }
        // Its turn is undone exactly: every wing point maps back home.
        let m = mask();
        let pose = beat(BEATS[0].0 as usize + 4, raise).pose;
        let s = m.shoulder();
        for q in m.pts.iter().filter(|q| m.flap_part(q.0, q.1) == Part::Wing) {
            let d = (q.0 - s.0, q.1 - s.1);
            let w = pose.wing_motion(false);
            let back = wing_back(m, &w, wing_out(m, &w, d));
            assert!(dist(back, d) < 1e-2, "{q:?}");
        }
    }

    #[test]
    fn every_frame_of_the_flap_keeps_to_its_room_and_its_time() {
        for (w, h) in SCREENS {
            let home = top(w, h);
            let size = (usize::from(w) * 2, usize::from(h) * 2);
            let (x0, y0, x1, y1) = flap_room(home, size);
            for n in 0..=FLAP_FRAMES {
                let began = std::time::Instant::now();
                let c = flap_canvas(w, h, n, n);
                let _ = cells_of(&c, w, h, true);
                let took = began.elapsed();
                assert!(
                    took < std::time::Duration::from_millis(60),
                    "{w}x{h} frame {n}: {took:?}"
                );
                let (cw, ch) = c.size();
                for y in 0..ch {
                    for x in 0..cw {
                        if c.get(x, y) != NONE {
                            assert!(
                                (x0..x1).contains(&x) && (y0..y1).contains(&y),
                                "{w}x{h} frame {n}: ({x}, {y}) out of {:?}",
                                (x0, y0, x1, y1)
                            );
                        }
                    }
                }
                assert_eq!(
                    shot(&c),
                    shot(&flap_canvas(w, h, n, n)),
                    "the same every time"
                );
            }
        }
    }

    #[test]
    fn the_raises_reach_as_high_as_worked_out() {
        for (r, top) in RAISES.iter().zip(RAISE_TOPS) {
            assert!((flap_top(*r) - top).abs() < 0.05, "{r}: {}", flap_top(*r));
        }
    }

    #[test]
    fn the_wing_rises_only_as_high_as_there_is_room() {
        // Under the screen's top edge (80x25) it is raised no higher than
        // the logo's own top; with room above it, higher.
        let tight = top(80, 25);
        assert_eq!(tight.y, 0.0);
        assert!(flap_top(raise_for(tight)) >= 0.0);
        let roomy = top(160, 50);
        assert!(raise_for(roomy) > raise_for(tight));
        let room = roomy.y.min(2.0) * 2.0 * roomy.k();
        assert!(flap_top(raise_for(roomy)) >= -room);
    }

    #[test]
    fn the_top_of_each_beat_glows() {
        let raise = raise_for(top(160, 50));
        for (top, ..) in BEATS {
            let b = beat(top as usize, raise);
            assert!(b.light > 0.7, "{b:?}");
        }
        assert!(beat(BEATS[0].2 as usize, raise).light < 0.6);
        let home = top(160, 50);
        let lights = |n| {
            shot(&flap_canvas(160, 50, n, 0))
                .into_iter()
                .filter(|t| *t >= BRIGHT)
                .count()
        };
        let mut rest = canvas(160, 50);
        mark(&mut rest, home, 0, LIGHT);
        let at_rest = shot(&rest).into_iter().filter(|t| *t >= BRIGHT).count();
        assert!(lights(BEATS[0].0 as usize) > at_rest + 20);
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
