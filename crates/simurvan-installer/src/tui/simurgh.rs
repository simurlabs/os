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
//!   downstroke, the head follows, and the whole tail stands up: every
//!   plume lifted and straightened from its root out, held up firm through
//!   the beats (lifted most on each downstroke), its tips a few frames
//!   behind the root. Then the wing rises slowly back into the logo's pose
//!   with a small settle, and the tail eases back down into its own curve.
//!   Then [`glow`]: a wave of light from its head to its tail.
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
const WIDTHS: [u16; 11] = [84, 72, 60, 48, 40, 34, 28, 24, 20, 16, 12];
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
    /// The tail's plumes, each a spine from the body out to its tip
    /// ([`Plume`]).
    plumes: Vec<Plume>,
    /// Each mask pixel of the tail: the plume it belongs to (none: not
    /// the tail), and whether it is at that plume's root, where all the
    /// plumes are one and none of them bends (high bit).
    plume_of: Vec<u8>,
    /// The tail's inked feathers past its root, four points to a pixel,
    /// each where it lies along its plume.
    feathers: Vec<Feather>,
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
            plumes: Vec::new(),
            plume_of: Vec::new(),
            feathers: Vec::new(),
            wing_axis: 0.0,
        };
        m.stand_plumes();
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

    /// The tail's plumes ([`PLUMES`]), which plume each pixel of the tail
    /// belongs to, and where along it each of its inked feathers lies.
    fn stand_plumes(&mut self) {
        let (w, h) = (self.w, self.h);
        self.plumes = PLUMES
            .iter()
            .zip(PLUME_ROOTS)
            .zip(PLUME_DRAW_IN)
            .map(|((p, root), draw_in)| Plume::new(self.wf(), p, root, draw_in))
            .collect();
        self.plume_of = vec![NO_PLUME; w * h];
        // Each pixel of the tail goes to the plume whose spine passes
        // nearest it: every point of every spine claims the pixels round it
        // that no nearer point has.
        let reach = PLUME_REACH * self.wf();
        let mut least = vec![f32::MAX; w * h];
        let mut nearest = vec![0u16; w * h];
        let span = reach.ceil() as isize;
        for (k, plume) in self.plumes.iter().enumerate() {
            for (i, q) in plume.rest.iter().enumerate() {
                let (cx, cy) = (q.0 as isize, q.1 as isize);
                for y in (cy - span).max(0)..=(cy + span).min(h as isize - 1) {
                    for x in (cx - span).max(0)..=(cx + span).min(w as isize - 1) {
                        let (fx, fy) = (x as f32 + 0.5, y as f32 + 0.5);
                        let px = y as usize * w + x as usize;
                        let d = dist((fx, fy), *q);
                        if d <= reach && d < least[px] && self.in_tail(fx, fy) {
                            least[px] = d;
                            nearest[px] = i as u16;
                            let root = plume.s[i] <= plume.sep;
                            self.plume_of[px] = k as u8 | if root { AT_ROOT } else { 0 };
                        }
                    }
                }
            }
        }
        // Where each inked feather past the root lies along its plume's
        // spine: four points of each pixel, so a plume stood up is drawn
        // whole ([`Stood`]).
        for (px, v) in self.plume_of.iter().enumerate() {
            if *v == NO_PLUME || v & AT_ROOT != 0 || !self.ink[px] {
                continue;
            }
            let k = usize::from(*v);
            let plume = &self.plumes[k];
            let i = usize::from(nearest[px]);
            let stretches = i.saturating_sub(3)..(i + 3).min(plume.rest.len() - 1);
            for (ox, oy) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
                let p = ((px % w) as f32 + ox, (px / w) as f32 + oy);
                let at = nearest_in(&plume.rest, p, stretches.clone());
                self.feathers.push(Feather {
                    px: px as u32,
                    k: k as u8,
                    i: at.i as u16,
                    t: at.t,
                    v: at.v,
                });
            }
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

    /// The part a point belongs to while the bird flaps: as
    /// [`Mask::part`], and the underside of the wing's lowest feather,
    /// which dips below the line the landing folds the wing on, is wing
    /// too.
    fn flap_part(&self, x: f32, y: f32) -> Part {
        let w = self.wf();
        if self.plume(x, y).is_some() {
            return Part::Tail;
        }
        match self.part(x, y) {
            Part::Body if y < 0.455 * w && x >= 0.40 * w && x < 0.62 * w => Part::Wing,
            Part::Tail => Part::Body,
            p => p,
        }
    }

    /// Whether a point belongs to the tail while it flaps: the tail as
    /// [`Mask::part`] has it, and the lower plume's end, which sweeps on
    /// under the body.
    fn in_tail(&self, x: f32, y: f32) -> bool {
        let w = self.wf();
        self.part(x, y) == Part::Tail || (y >= 0.70 * w && x >= 0.58 * w)
    }

    /// The plume an inked point of the tail belongs to, and whether it is
    /// at the tail's root (where it never bends).
    fn plume(&self, x: f32, y: f32) -> Option<(usize, bool)> {
        if x < 0.0 || y < 0.0 {
            return None;
        }
        let (x, y) = (x as usize, y as usize);
        if x >= self.w || y >= self.h {
            return None;
        }
        let v = self.plume_of[y * self.w + x];
        (v != NO_PLUME).then_some((usize::from(v & !AT_ROOT), v & AT_ROOT != 0))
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
    /// The tail stood up (ADR 0085): each plume lifted and straightened
    /// from its root out, as much as this at each station along it (0 as
    /// in the logo, 1 held up firm), the tips a little behind the root.
    pub stand: [f32; STATIONS],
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
        stand: [0.0; STATIONS],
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
            || self.stand.iter().any(|s| *s != 0.0)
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

/// The tail's plumes as the logo draws them, each a spine from the body
/// out to its tip (mask pixels, the mask 256 wide), with the heading each
/// stretch of it turns to when the tail stands up (degrees; 0 to the right,
/// 90 down): the outer plume, the middle one (on round under the body to
/// its end at the bottom right), the inner one and the short one by the
/// body. Stood up, each curls less and is held higher: lifted and
/// straighter, never drooping; the big middle one uncurls its whole loop
/// and its streamer into one long plume out behind, as the outer one does
/// ([`PLUME_DRAW_IN`]).
const PLUMES: [&[(f32, f32, f32)]; 4] = [
    &[
        (156.0, 150.0, 176.0),
        (130.0, 153.0, 179.0),
        (100.0, 156.0, 184.0),
        (72.0, 159.0, 190.0),
        (48.0, 164.0, 191.0),
        (28.0, 174.0, 186.0),
        (14.0, 190.0, 177.0),
        (8.0, 206.0, 166.0),
        (9.0, 222.0, 156.0),
        (13.0, 234.0, 148.0),
        (19.0, 243.0, 0.0),
    ],
    &[
        (156.0, 154.0, 168.0),
        (130.0, 160.0, 170.0),
        (104.0, 163.0, 170.0),
        (82.0, 167.0, 168.0),
        (62.0, 174.0, 166.0),
        (48.0, 184.0, 165.0),
        (39.0, 197.0, 164.0),
        (36.0, 212.0, 163.0),
        (40.0, 226.0, 162.0),
        (50.0, 235.0, 161.0),
        (64.0, 239.0, 160.0),
        (80.0, 238.0, 159.0),
        (96.0, 232.0, 158.0),
        (112.0, 222.0, 157.0),
        (128.0, 211.0, 156.0),
        (146.0, 201.0, 155.0),
        (162.0, 193.0, 154.0),
        (178.0, 189.0, 153.0),
        (193.0, 189.0, 152.0),
        (204.0, 193.0, 151.0),
        (211.0, 199.0, 150.0),
        (216.0, 207.0, 0.0),
    ],
    &[
        (156.0, 156.0, 168.0),
        (130.0, 163.0, 166.0),
        (110.0, 166.0, 162.0),
        (94.0, 171.0, 158.0),
        (82.0, 178.0, 154.0),
        (73.0, 188.0, 150.0),
        (68.0, 200.0, 146.0),
        (66.0, 214.0, 0.0),
    ],
    &[
        (150.0, 160.0, 158.0),
        (136.0, 166.0, 148.0),
        (124.0, 174.0, 138.0),
        (116.0, 182.0, 124.0),
        (112.0, 190.0, 0.0),
    ],
];
/// How far along each plume (mask pixels) it is one with the others at
/// the tail's root and does not bend; it bends from there, fully a
/// [`BEND_IN`] further on.
const PLUME_ROOTS: [f32; 4] = [70.0, 52.0, 47.0, 14.0];
const BEND_IN: f32 = 30.0;
/// How much of its length each plume keeps when it is stood up, its loop
/// and its streamer straightened out behind: as much as `.0` up to `.2`
/// along it (mask pixels), as much as `.1` from `.3` on, eased between.
/// The big middle plume is far longer than the room behind the bird, so
/// stood up it is seen end-on, drawn in toward the body (its streamer the
/// most, its loop less, where it leaves the others not at all), and drawn
/// in early as it rises, so it never sweeps down out of the room as it
/// uncurls; the others keep their whole length.
const PLUME_DRAW_IN: [(f32, f32, f32, f32); 4] = [
    (1.0, 1.0, 0.0, 1.0),
    (1.0, 0.2, 100.0, 220.0),
    (1.0, 1.0, 0.0, 1.0),
    (1.0, 1.0, 0.0, 1.0),
];
/// How far into its stand a stretch is drawn in fully ([`PLUME_DRAW_IN`]).
const DRAWN_IN: f32 = 0.2;
/// How far from its spine a point may be and still be of a plume (mask
/// widths).
const PLUME_REACH: f32 = 0.05;
/// The tail lifted about its root as it stands up (degrees, the outer
/// plumes rising).
const TAIL_LIFT: f32 = 9.0;
/// Where along a plume (0 at its root, 1 at its tip) the tail's stand is
/// set: the tips follow the root a little late ([`stand_through`]).
pub const STATIONS: usize = 5;
const NO_PLUME: u8 = 0x7f;
const AT_ROOT: u8 = 0x80;
/// Spine points between two of the logo's.
const PLUME_STEPS: usize = 6;

/// One plume of the tail: its spine at rest, a point every few pixels on
/// a smooth curve through the logo's, how far along it each is, and how
/// far each stretch turns when the tail stands up.
struct Plume {
    rest: Vec<(f32, f32)>,
    /// Arc length at each point.
    s: Vec<f32>,
    /// Each stretch's heading at rest and its turn stood up (radians).
    heading: Vec<f32>,
    turn: Vec<f32>,
    /// Where it begins to bend (mask pixels along it), and how far on it
    /// bends fully.
    sep: f32,
    bend_in: f32,
    /// How much of its length each stretch keeps stood up.
    keep: Vec<f32>,
}

/// A point of an inked pixel of the tail past its root: the pixel, its
/// plume, and where it lies along it (as [`Near`]).
#[derive(Debug, Clone, Copy)]
struct Feather {
    px: u32,
    k: u8,
    i: u16,
    t: f32,
    v: f32,
}

/// The point of a spine nearest a point: on which stretch, how far along
/// it (0 to 1), how far to the side (above 0: to the stretch's right as it
/// runs), and how far away.
#[derive(Debug, Clone, Copy)]
struct Near {
    i: usize,
    t: f32,
    v: f32,
    d: f32,
}

impl Plume {
    fn new(w: f32, keys: &[(f32, f32, f32)], root: f32, draw_in: (f32, f32, f32, f32)) -> Self {
        let k = w / 256.0;
        let at = |i: isize| {
            let i = i.clamp(0, keys.len() as isize - 1) as usize;
            (keys[i].0 * k, keys[i].1 * k)
        };
        let key_heading = |i: usize| {
            let (a, b) = (at(i as isize), at(i as isize + 1));
            (b.1 - a.1).atan2(b.0 - a.0)
        };
        // How far each of the logo's stretches turns stood up: the first
        // the short way round, each next as much more as its heading and
        // its target differ from the last's, so a plume that curls right
        // round (the big middle one) uncurls all the way, never back the
        // other way.
        let mut key_turn: Vec<f32> = vec![wrap(keys[0].2.to_radians() - key_heading(0))];
        for i in 1..keys.len() - 1 {
            let target = wrap(keys[i].2.to_radians() - keys[i - 1].2.to_radians());
            let curl = wrap(key_heading(i) - key_heading(i - 1));
            key_turn.push(key_turn[i - 1] + target - curl);
        }
        let mut rest = Vec::new();
        let mut along = Vec::new();
        for i in 0..keys.len() - 1 {
            let (p0, p1, p2, p3) = (
                at(i as isize - 1),
                at(i as isize),
                at(i as isize + 1),
                at(i as isize + 2),
            );
            for j in 0..PLUME_STEPS {
                let u = j as f32 / PLUME_STEPS as f32;
                let cr = |a: f32, b: f32, c: f32, d: f32| {
                    0.5 * (2.0 * b
                        + (c - a) * u
                        + (2.0 * a - 5.0 * b + 4.0 * c - d) * u * u
                        + (3.0 * b - a - 3.0 * c + d) * u * u * u)
                };
                rest.push((cr(p0.0, p1.0, p2.0, p3.0), cr(p0.1, p1.1, p2.1, p3.1)));
                along.push(i as f32 + u);
            }
        }
        rest.push(at(keys.len() as isize - 1));
        along.push((keys.len() - 1) as f32);
        let mut s = vec![0.0];
        for w in rest.windows(2) {
            s.push(s[s.len() - 1] + dist(w[0], w[1]));
        }
        let heading = rest
            .windows(2)
            .map(|w| (w[1].1 - w[0].1).atan2(w[1].0 - w[0].0))
            .collect();
        // Each stretch turns as the logo's around it do, eased from one to
        // the next.
        let turn = along
            .windows(2)
            .map(|a| {
                let c = f32::midpoint(a[0], a[1]) - 0.5;
                let i = c.floor().clamp(0.0, (key_turn.len() - 1) as f32) as usize;
                let j = (i + 1).min(key_turn.len() - 1);
                let f = (c - i as f32).clamp(0.0, 1.0);
                key_turn[i] + (key_turn[j] - key_turn[i]) * f
            })
            .collect();
        let (most, least, from, to) = draw_in;
        let keep = s
            .windows(2)
            .map(|a| {
                let mid = f32::midpoint(a[0], a[1]);
                most + (least - most) * between(mid, (from * k, to * k))
            })
            .collect();
        Self {
            rest,
            s,
            heading,
            turn,
            sep: root * k,
            bend_in: BEND_IN * k,
            keep,
        }
    }

    fn length(&self) -> f32 {
        self.s[self.s.len() - 1]
    }

    /// The spine as `stand` holds it: each stretch past the root turned by
    /// its share of its stood-up turn (as much as the stand at its place
    /// along the plume), each as long as at rest (or drawn in as much as
    /// [`PLUME_DRAW_IN`] says, early in its share), so the plume keeps its
    /// taper and stays joined at its root.
    fn stood(&self, stand: &[f32; STATIONS]) -> Vec<(f32, f32)> {
        let len = self.length();
        let mut out = Vec::with_capacity(self.rest.len());
        out.push(self.rest[0]);
        for i in 0..self.heading.len() {
            let mid = f32::midpoint(self.s[i], self.s[i + 1]);
            let share =
                between(mid, (self.sep, self.sep + self.bend_in)) * station(stand, mid / len);
            let a = self.heading[i] + share * self.turn[i];
            let drawn = 1.0 - (1.0 - (share / DRAWN_IN).min(1.0)).powi(2);
            let l = (self.s[i + 1] - self.s[i]) * (1.0 - drawn * (1.0 - self.keep[i]));
            let p = out[i];
            out.push((p.0 + l * a.cos(), p.1 + l * a.sin()));
        }
        out
    }
}

/// The point of `spine` nearest `p`, the last
/// stretch running on past the tip: the nearest of every
/// few points first, then every stretch around it.
fn nearest(spine: &[(f32, f32)], p: (f32, f32)) -> Near {
    const STRIDE: usize = 3;
    let d2 = |q: &(f32, f32)| (q.0 - p.0).powi(2) + (q.1 - p.1).powi(2);
    let mut at = 0;
    let mut least = f32::MAX;
    for i in (0..spine.len()).step_by(STRIDE) {
        let d = d2(&spine[i]);
        if d < least {
            least = d;
            at = i;
        }
    }
    let from = at.saturating_sub(2 * STRIDE);
    let to = (at + 2 * STRIDE).min(spine.len() - 1);
    nearest_in(spine, p, from..to)
}

/// [`nearest`] among the stretches `stretches` of `spine`.
fn nearest_in(spine: &[(f32, f32)], p: (f32, f32), stretches: std::ops::Range<usize>) -> Near {
    let mut best = Near {
        i: 0,
        t: 0.0,
        v: 0.0,
        d: f32::MAX,
    };
    let last = spine.len() - 2;
    for i in stretches {
        let (a, b) = (spine[i], spine[i + 1]);
        let (dx, dy) = (b.0 - a.0, b.1 - a.1);
        let l2 = (dx * dx + dy * dy).max(1e-6);
        let mut t = ((p.0 - a.0) * dx + (p.1 - a.1) * dy) / l2;
        t = t.max(0.0);
        if i < last {
            t = t.min(1.0);
        }
        let q = (a.0 + t * dx, a.1 + t * dy);
        let d = dist(p, q);
        if d < best.d {
            let l = l2.sqrt();
            best = Near {
                i,
                t,
                v: ((p.0 - q.0) * -dy + (p.1 - q.1) * dx) / l,
                d,
            };
        }
    }
    best
}

/// The point `at` (a stretch, how far along it, how far to its side) on
/// `spine`.
fn on_spine(spine: &[(f32, f32)], at: &Near) -> (f32, f32) {
    let (a, b) = (spine[at.i], spine[at.i + 1]);
    let (dx, dy) = (b.0 - a.0, b.1 - a.1);
    let l = dx.hypot(dy).max(1e-6);
    (
        a.0 + at.t * dx + at.v * -dy / l,
        a.1 + at.t * dy + at.v * dx / l,
    )
}

/// The tail's stand at `u` along a plume (0 at its root, 1 at its tip),
/// between its stations.
fn station(stand: &[f32; STATIONS], u: f32) -> f32 {
    let f = u.clamp(0.0, 1.0) * (STATIONS - 1) as f32;
    let i = (f.floor() as usize).min(STATIONS - 2);
    stand[i] + (stand[i + 1] - stand[i]) * (f - i as f32)
}

/// A stretch of a spine: where it begins, where it runs, and its side.
type Stretch = ((f32, f32), (f32, f32), (f32, f32));

/// The plumes' spines stood up, and the tail drawn into a grid of mask
/// pixels: in each, the inked pixel of the tail (past its root) that lands
/// there, so a point finds its feather at once.
struct Stood {
    spines: Vec<Vec<(f32, f32)>>,
    /// The grid's top left (mask pixels) and its size.
    at: (isize, isize),
    cols: usize,
    rows: usize,
    /// Each pixel's feather, one past its index in the mask (0: none).
    landed: Vec<u32>,
}

impl Stood {
    fn new(m: &Mask, stand: &[f32; STATIONS]) -> Self {
        #[cfg(test)]
        STOOD_UP.with(|n| n.set(n.get() + 1));
        let spines: Vec<Vec<(f32, f32)>> = m.plumes.iter().map(|p| p.stood(stand)).collect();
        // Each stretch of each spine: where it begins, where it runs, and
        // its side.
        let frames: Vec<Vec<Stretch>> = spines
            .iter()
            .map(|sp| {
                sp.windows(2)
                    .map(|w| {
                        let d = (w[1].0 - w[0].0, w[1].1 - w[0].1);
                        let l = d.0.hypot(d.1).max(1e-6);
                        (w[0], d, (-d.1 / l, d.0 / l))
                    })
                    .collect()
            })
            .collect();
        let reach = PLUME_REACH * m.wf() + 2.0;
        let mut b = (f32::MAX, f32::MAX, f32::MIN, f32::MIN);
        for q in spines.iter().flatten() {
            b = (b.0.min(q.0), b.1.min(q.1), b.2.max(q.0), b.3.max(q.1));
        }
        let at = (
            (b.0 - reach).floor() as isize,
            (b.1 - reach).floor() as isize,
        );
        let cols = (b.2 + reach).ceil() as isize - at.0 + 1;
        let rows = (b.3 + reach).ceil() as isize - at.1 + 1;
        let (cols, rows) = (cols.max(1) as usize, rows.max(1) as usize);
        let mut landed = vec![0u32; cols * rows];
        for f in &m.feathers {
            let (o, d, n) = frames[usize::from(f.k)][usize::from(f.i)];
            let x = o.0 + f.t * d.0 + f.v * n.0;
            let y = o.1 + f.t * d.1 + f.v * n.1;
            let (gx, gy) = (x.floor() as isize - at.0, y.floor() as isize - at.1);
            if gx >= 0 && gy >= 0 && (gx as usize) < cols && (gy as usize) < rows {
                landed[gy as usize * cols + gx as usize] = f.px + 1;
            }
        }
        Self {
            spines,
            at,
            cols,
            rows,
            landed,
        }
    }

    /// The inked pixel of the tail (past its root) that lands at `q`.
    fn feather_at(&self, m: &Mask, q: (f32, f32)) -> Option<(f32, f32)> {
        let gx = q.0.floor() as isize - self.at.0;
        let gy = q.1.floor() as isize - self.at.1;
        if gx < 0 || gy < 0 || gx as usize >= self.cols || gy as usize >= self.rows {
            return None;
        }
        let v = self.landed[gy as usize * self.cols + gx as usize];
        (v > 0).then(|| {
            let px = (v - 1) as usize;
            ((px % m.w) as f32 + 0.5, (px / m.w) as f32 + 0.5)
        })
    }
}

thread_local! {
    /// The plumes last stood up on this thread, and the stand they were
    /// stood up for.
    static LAST_STOOD: std::cell::RefCell<Option<([f32; STATIONS], std::rc::Rc<Stood>)>> =
        const { std::cell::RefCell::new(None) };
}

#[cfg(test)]
thread_local! {
    /// How many times this thread has stood the plumes up ([`Stood::new`]):
    /// what a frame pays for its tail, counted.
    static STOOD_UP: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

/// Forgets the plumes stood up on this thread, so the next frame stands
/// its tail up itself, as every new frame of the flap does.
#[cfg(test)]
fn forget_stood() {
    LAST_STOOD.with(|last| *last.borrow_mut() = None);
}

/// The plumes stood up as `stand` holds them, worked out once per stand
/// (each frame samples its points many times).
fn stood_spines(m: &Mask, stand: &[f32; STATIONS]) -> std::rc::Rc<Stood> {
    use std::rc::Rc;
    LAST_STOOD.with(|last| {
        let mut last = last.borrow_mut();
        if let Some((s, stood)) = last.as_ref()
            && s.map(f32::to_bits) == stand.map(f32::to_bits)
        {
            return Rc::clone(stood);
        }
        let stood = Rc::new(Stood::new(m, stand));
        *last = Some((*stand, Rc::clone(&stood)));
        stood
    })
}

/// Where a point of the tail (mask pixels) is with the tail stood up as
/// `stand` holds it (before it is lifted about its root).
fn plume_out(m: &Mask, stand: &[f32; STATIONS], p: (f32, f32)) -> (f32, f32) {
    let Some((k, root)) = m.plume(p.0, p.1) else {
        return p;
    };
    if root || stand.iter().all(|s| *s == 0.0) {
        return p;
    }
    let plume = &m.plumes[k];
    let at = nearest(&plume.rest, p);
    on_spine(&stood_spines(m, stand).spines[k], &at)
}

/// The tail stood up as `pose` holds it, if it is.
fn stood_for(m: &Mask, pose: &Pose) -> Option<std::rc::Rc<Stood>> {
    pose.stand
        .iter()
        .any(|s| *s != 0.0)
        .then(|| stood_spines(m, &pose.stand))
}

/// [`plume_out`] the other way: the inked point of the tail drawn at `q`,
/// if any.
fn plume_back(m: &Mask, stood: Option<&Stood>, q: (f32, f32)) -> Option<(f32, f32)> {
    let ink = |p: (f32, f32)| m.ink(p.0, p.1);
    match (m.plume(q.0, q.1), stood) {
        (Some((_, root)), _) if (root || stood.is_none()) && ink(q) => return Some(q),
        (_, None) => return None,
        _ => {}
    }
    stood?.feather_at(m, q)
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
/// frame) in `pose`, if any: each part is mapped back by its own motion
/// (`stood`: the tail as it holds it, [`stood_for`]).
fn source(m: &Mask, pose: &Pose, stood: Option<&Stood>, q: (f32, f32)) -> Option<(f32, f32, Part)> {
    let c = (m.wf() / 2.0, m.h as f32 / 2.0);
    let r = rot((q.0 - c.0, q.1 - c.1), -pose.bank);
    let (x, y) = (r.0 + c.0, r.1 + c.1);
    let feet = m.h as f32;
    let y = feet + (y - feet) / pose.crouch.max(0.2);
    if pose.flapping() {
        return flapped(m, pose, stood, (x, y));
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
    tail_source(m, pose, stood, (x, y))
}

fn tail_source(
    m: &Mask,
    pose: &Pose,
    stood: Option<&Stood>,
    (x, y): (f32, f32),
) -> Option<(f32, f32, Part)> {
    let t = m.tail_root();
    let r = rot((x - t.0, y - t.1), -pose.tail);
    let src = (t.0 + r.0, t.1 + r.1);
    if pose.flapping() {
        return plume_back(m, stood, src).map(|p| (p.0, p.1, Part::Tail));
    }
    (m.part(src.0, src.1) == Part::Tail && m.ink(src.0, src.1)).then_some((
        src.0,
        src.1,
        Part::Tail,
    ))
}

/// [`source`] while it flaps, from front to back: the near wing, the body
/// (the head turned on its neck), the tail, the far wing.
fn flapped(
    m: &Mask,
    pose: &Pose,
    stood: Option<&Stood>,
    (x, y): (f32, f32),
) -> Option<(f32, f32, Part)> {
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
    if let Some(t) = tail_source(m, pose, stood, (x, y)) {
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
            let p = if flap {
                plume_out(m, &pose.stand, p)
            } else {
                p
            };
            let r = rot((p.0 - t.0, p.1 - t.1), pose.tail);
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
    let stood = stood_for(m, pose);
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
                    if let Some(src) = source(m, pose, stood.as_deref(), q) {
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
            if hits < 5 && tone > DIM && !c.crisp {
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

/// How firmly the tail is held up at frame `t` as the wing drives it (0
/// at rest, 1 held up as far as it goes): it rises as the bird gathers
/// itself, is held up through the beats, lifted most on each downstroke
/// (when the body rises), and eases down as the wing folds home.
fn stand_drive(t: f32, raise: f32) -> f32 {
    let held = swing((t - 2.0) / 12.0) * (1.0 - swing((t - 58.0) / 24.0));
    held * (0.76 + 0.24 * down(stroke_at(t - 1.5, raise)))
}

/// The tail's stand at each station along its plumes at every frame up to
/// `n`: each station follows the drive on a soft spring, those further out
/// later and looser (the tips a few frames behind the root, a little past
/// it and back), all of it home by the last frame.
fn stand_through(n: usize, raise: f32) -> Vec<[f32; STATIONS]> {
    const STEPS: usize = 4;
    let dt = 1.0 / STEPS as f32;
    let mut at = [0.0f32; STATIONS];
    let mut speed = [0.0f32; STATIONS];
    let mut out = Vec::with_capacity(n + 1);
    for i in 0..=n * STEPS {
        let t = i as f32 * dt;
        if i % STEPS == 0 {
            let home = 1.0 - swing((t - 80.0) / 9.0);
            out.push(at.map(|a| if t >= FOLDED { 0.0 } else { a * home }));
        }
        for j in 0..STATIONS {
            let f = j as f32 / (STATIONS - 1) as f32;
            let omega = TAU / (8.0 + 5.0 * f);
            let damping = 2.0 * (0.75 - 0.2 * f) * omega;
            let goal = stand_drive(t - 2.5 * f, raise);
            speed[j] += (omega * omega * (goal - at[j]) - damping * speed[j]) * dt;
            at[j] += speed[j] * dt;
        }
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
    let n2 = n.min(FLAP_FRAMES);
    beat_with(n, raise, tips(n2, raise), stand_through(n2, raise)[n2])
}

/// [`beat`], the wing's tips pointing at `tip`.
fn beat_with(n: usize, raise: f32, tip: f32, stand: [f32; STATIONS]) -> Beat {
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
    let pose = Pose {
        stroke: s,
        trail: (tip - s) * (1.0 - swing((t - 80.0) / 9.0)),
        splay: 0.8 * whole * top(at(0.5)).powi(2),
        span: 1.0 - 0.16 * whole * (PI * down(s)).sin(),
        far: 0.9 * whole,
        head: -4.0 * (down(at(3.0)) * whole + 0.4 * gathering),
        crouch: 1.0 + 0.022 * bob + settle,
        stand,
        tail: TAIL_LIFT * stand[0],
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
    let stands = stand_through(FLAP_FRAMES, raise);
    let mut top = f32::MAX;
    for (n, tip) in tips.iter().enumerate() {
        let pose = beat_with(n, raise, *tip, stands[n]).pose;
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

/// Frames of Welcome's arrival (ADR 0177): one wave of light over the
/// whole bird, 1.8 s at the journey's 60 ms a frame. From here on the bird
/// is still.
pub const WAVE_FRAMES: usize = 30;

/// The bird's eye, in mask pixels: the one gap in the gold that is kept
/// open when Welcome's pinholes are filled.
fn eye() -> (f32, f32) {
    let w = mask().wf();
    (0.837 * w, 0.263 * w)
}

/// Where a point of the mask lies from the head (0) to the tips of the
/// tail (1): the axis the light runs along.
fn head_to_tail(x: f32, y: f32) -> f32 {
    let w = mask().wf();
    let head = (0.93 * w, 0.27 * w);
    let tip = (0.02 * w, 0.86 * w);
    let axis = (tip.0 - head.0, tip.1 - head.1);
    ((x - head.0) * axis.0 + (y - head.1) * axis.1) / (axis.0 * axis.0 + axis.1 * axis.1)
}

/// The bird's tone at rest on Welcome: gold, lit a little at the head and
/// the crest of the wing, deepening to ember at the tips of the plumes.
/// It never moves, so the title screen is calm once the wave has passed.
fn still_tone(x: f32, y: f32) -> u8 {
    let w = mask().wf();
    let u = head_to_tail(x, y);
    // The wing's upper edge and the head catch the light.
    let crest = y < 0.16 * w || (x > 0.82 * w && y < 0.36 * w);
    if u < 0.1 || crest {
        BRIGHT
    } else if u > 0.86 {
        EMBERED
    } else {
        GOLD
    }
}

/// Frame `n` of Welcome's bird (ADR 0177): the Simurgh whole and at rest,
/// never the thirty birds. It is there from the first frame in ember, and
/// one wave of light runs over it from its head to its tail, leaving it in
/// its gold; from [`WAVE_FRAMES`] on, every frame is the same.
pub fn arrive(c: &mut Canvas, home: Place, n: usize) {
    let t = n.min(WAVE_FRAMES) as f32 / WAVE_FRAMES as f32;
    let wave = -0.2 + 1.45 * smooth(t);
    c.crisp = true;
    c.bloom = if n < WAVE_FRAMES {
        (PI * t).sin() * 0.5
    } else {
        0.0
    };
    draw(c, home, &Pose::REST, &|x, y, _| {
        let rest = still_tone(x, y);
        if n >= WAVE_FRAMES {
            return rest;
        }
        let d = head_to_tail(x, y) - wave;
        match d {
            d if d.abs() < 0.05 => LIGHT,
            d if d.abs() < 0.13 => BRIGHT.max(rest),
            d if d > 0.0 => EMBERED,
            _ => rest,
        }
    });
    // The eye stays open.
    let eye = home.screen_at(eye());
    c.close_pinholes(&|x, y| {
        (x as f32 + 0.5 - eye.0).abs() < 1.6 && (y as f32 + 0.5 - eye.1).abs() < 1.6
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

    /// What a frame may take to draw in a test build (ADR 0084 decision 7).
    const FRAME_BUDGET: std::time::Duration = std::time::Duration::from_millis(60);

    /// Runs of a frame timed, at most, before its fastest is taken.
    const TIMED_RUNS: usize = 5;

    /// How long this thread has waited, ready, for a CPU the other tests
    /// or programs held (the second field of `schedstat`, in nanoseconds).
    /// Zero where the kernel does not say: then a run is its wall time.
    fn waited_for_a_cpu() -> std::time::Duration {
        std::fs::read_to_string("/proc/thread-self/schedstat")
            .ok()
            .and_then(|s| s.split_whitespace().nth(1)?.parse().ok())
            .map_or(std::time::Duration::ZERO, std::time::Duration::from_nanos)
    }

    /// What `draw` takes at its fastest, and what it drew. A frame is pure
    /// (ADR 0084 decision 7): it draws the same every time. Each run
    /// starts cold, with no plumes stood up on its thread ([`forget_stood`]),
    /// as each new frame of the flap does in the installer, so every run
    /// does the frame's whole work and what one run takes beyond another
    /// is the machine's, never the frame's. Each run is its wall time less
    /// the time its thread waited for a CPU (tests run side by side), and
    /// the fastest of a few is taken (what else preempts a run, the host
    /// of a shared runner too, only ever adds to it). A frame slow in
    /// itself, its work or anything it waits on, is slow in every run. It
    /// stops at the first run within [`FRAME_BUDGET`].
    fn frame_time<T>(draw: impl FnMut() -> T) -> (std::time::Duration, T) {
        frame_time_within(FRAME_BUDGET, draw)
    }

    /// [`frame_time`], stopping at the first run within `budget`. A zero
    /// budget is never met, so every timed run is made whatever the
    /// clock reads.
    fn frame_time_within<T>(
        budget: std::time::Duration,
        mut draw: impl FnMut() -> T,
    ) -> (std::time::Duration, T) {
        let mut fastest = std::time::Duration::MAX;
        let mut drawn = None;
        for _ in 0..TIMED_RUNS {
            forget_stood();
            let waited = waited_for_a_cpu();
            let began = std::time::Instant::now();
            let frame = std::hint::black_box(draw());
            let took = began.elapsed();
            let waited = waited_for_a_cpu().saturating_sub(waited);
            fastest = fastest.min(took.saturating_sub(waited));
            drawn = Some(frame);
            if fastest < budget {
                break;
            }
        }
        (fastest, drawn.expect("a frame is drawn at least once"))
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

    /// Plume `k` of the tail as `pose` holds it: its inked points.
    fn plume_points(pose: &Pose, k: usize) -> Vec<(f32, f32)> {
        let m = mask();
        m.pts
            .iter()
            .filter(|q| m.ink(q.0, q.1) && m.plume(q.0, q.1).is_some_and(|(j, _)| j == k))
            .filter_map(|q| posed(m, pose, *q)[0])
            .collect()
    }

    /// How straight plume `k`'s free end (its outer half, past its root)
    /// is as `stand` holds it: straight across over along it as it is
    /// drawn (1: a straight line; less, the more it curls).
    fn straightness(k: usize, stand: &[f32; STATIONS]) -> f32 {
        let p = &mask().plumes[k];
        let spine = p.stood(stand);
        let from = p.s.partition_point(|s| *s <= p.sep.max(0.5 * p.length()));
        let tip = spine.len() - 1;
        let along: f32 = spine[from..].windows(2).map(|w| dist(w[0], w[1])).sum();
        dist(spine[from], spine[tip]) / along
    }

    /// How far plume `k` turns, all told, from where it bends to its tip
    /// as `stand` holds it (radians: its loop and its streamer too; 0 for
    /// a straight plume).
    fn curl(k: usize, stand: &[f32; STATIONS]) -> f32 {
        let p = &mask().plumes[k];
        let spine = p.stood(stand);
        let from = p.s.partition_point(|s| *s <= p.sep);
        let heading: Vec<f32> = spine[from..]
            .windows(2)
            .map(|w| (w[1].1 - w[0].1).atan2(w[1].0 - w[0].0))
            .collect();
        heading.windows(2).map(|h| wrap(h[1] - h[0]).abs()).sum()
    }

    #[test]
    fn the_whole_tail_stands_up_through_the_beats_and_comes_home() {
        let m = mask();
        let raise = raise_for(top(160, 50));
        let frames: Vec<Pose> = (0..=FLAP_FRAMES + 5).map(|n| beat(n, raise).pose).collect();
        assert_eq!(frames[0], Pose::REST);
        for (n, f) in frames.iter().enumerate().skip(FLAP_FRAMES) {
            assert_eq!(*f, Pose::REST, "frame {n}");
        }
        assert_eq!(m.plumes.len(), 4);
        // Every plume, all through the beats: held higher than at rest and
        // straighter (its free end curls less).
        for k in 0..m.plumes.len() {
            let low = mean(&plume_points(&Pose::REST, k)).1;
            let curled = straightness(k, &[0.0; STATIONS]);
            let beating = frames
                .iter()
                .enumerate()
                .take(BEATS[2].2 as usize + 1)
                .skip(BEATS[0].0 as usize);
            for (n, f) in beating {
                let high = mean(&plume_points(f, k)).1;
                assert!(high < low - 2.0, "plume {k} frame {n}: {high} of {low}");
                let now = straightness(k, &f.stand);
                assert!(
                    1.0 - now < 0.85 * (1.0 - curled),
                    "plume {k} frame {n}: straight {now} of {curled}"
                );
            }
        }
        // The big tail opens out as the small upper plume does: the loop
        // under the body and the streamer to the bottom right (the middle
        // plume) and the inner plume inside the loop uncurl, all through
        // the beats, at least as far as the outer plume does (how much of
        // its turning from where it bends to its tip is left), the middle
        // one to under half its curl.
        let outer = curl(0, &[0.0; STATIONS]);
        for k in [1, 2] {
            let curled = curl(k, &[0.0; STATIONS]);
            let beating = frames
                .iter()
                .enumerate()
                .take(BEATS[2].2 as usize + 1)
                .skip(BEATS[0].0 as usize);
            for (n, f) in beating {
                let left = curl(k, &f.stand) / curled;
                let small = curl(0, &f.stand) / outer;
                assert!(left <= small, "plume {k} frame {n}: curl {left} of {small}");
                if k == 1 {
                    assert!(left < 0.45, "plume 1 frame {n}: curl {left}");
                }
            }
        }
        // The tips follow the root a few frames late; nothing jumps.
        let held = |j: usize| frames.iter().position(|f| f.stand[j] > 0.5).unwrap_or(0);
        assert!(
            held(STATIONS - 1) >= held(0) + 2,
            "{} {}",
            held(0),
            held(STATIONS - 1)
        );
        for w in frames.windows(2) {
            for j in 0..STATIONS {
                assert!(
                    (w[1].stand[j] - w[0].stand[j]).abs() < 0.12,
                    "{:?}",
                    w[1].stand
                );
            }
        }
        // Lifted most on the downstrokes, and home by the last frame.
        for (top, _, bottom, _) in BEATS {
            let lifted = |n: usize| frames[n].stand[0];
            assert!(
                lifted(bottom as usize + 2) > lifted(top as usize),
                "{top} {bottom}"
            );
        }
        assert!(frames[FLAP_FRAMES - 1].stand.iter().all(|s| s.abs() < 0.02));
        // A stood-up plume is drawn whole: wherever it keeps its length,
        // every point of it maps back exactly to where it was at rest (no
        // tear where it leaves the body); where the big plume is drawn in,
        // several of its feathers land on one spot, and the one drawn
        // there is one of its own that lands there too (in the same pixel:
        // its middle within two pixels of the spot).
        let pose = frames[BEATS[0].2 as usize].stand;
        let stood = stood_spines(m, &pose);
        for q in m.pts.iter().map(|q| (q.0 + 0.5, q.1 + 0.5)) {
            let Some((k, _)) = m.plume(q.0, q.1).filter(|_| m.ink(q.0, q.1)) else {
                continue;
            };
            let out = plume_out(m, &pose, q);
            let back = plume_back(m, Some(&stood), out);
            let plume = &m.plumes[k];
            let kept = plume.keep[nearest(&plume.rest, q).i] >= 1.0;
            let own = |b: (f32, f32)| {
                m.plume(b.0, b.1).is_some_and(|(j, _)| j == k)
                    && dist(plume_out(m, &pose, b), out) < 2.0
            };
            assert!(
                back.is_some_and(|b| if kept { dist(b, q) < 1.5 } else { own(b) }),
                "{q:?} {out:?} {back:?}"
            );
        }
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
    fn every_timed_run_of_a_flap_frame_stands_its_tail_up_itself() {
        // In the installer every flap frame has a stand of its own, so
        // each pays for standing the tail up. A timed run that found it
        // stood up by the run before took less than the frame takes, and
        // the fastest of them hid a slow `Stood::new` from the budget
        // (audit RV-INST-1).
        let n = BEATS[0].2 as usize;
        assert!(beat(n, raise_for(top(80, 25))).pose.stand[0] != 0.0);
        let stood_up = || STOOD_UP.with(std::cell::Cell::get);
        let mut per_run = Vec::new();
        // No run is within a zero budget, so every timed run is made. A
        // sleep past the budget did not force that: the time a thread
        // waited for a CPU, taken off each run, can overlap the sleep on
        // a busy machine, so a run could read as within the budget.
        let _ = frame_time_within(std::time::Duration::ZERO, || {
            let before = stood_up();
            let c = flap_canvas(80, 25, n, n);
            per_run.push(stood_up() - before);
            c
        });
        assert_eq!(per_run, [1; TIMED_RUNS]);
    }

    #[test]
    fn every_frame_of_the_flap_keeps_to_its_room_and_its_time() {
        for (w, h) in SCREENS {
            let home = top(w, h);
            let size = (usize::from(w) * 2, usize::from(h) * 2);
            let (x0, y0, x1, y1) = flap_room(home, size);
            for n in 0..=FLAP_FRAMES {
                let (took, c) = frame_time(|| {
                    let c = flap_canvas(w, h, n, n);
                    let _ = cells_of(&c, w, h, true);
                    c
                });
                assert!(
                    took < FRAME_BUDGET,
                    "{w}x{h} frame {n}: {took:?} at its fastest"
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
            let (took, _) = frame_time(|| frame(n));
            assert!(took < FRAME_BUDGET, "frame {n}: {took:?} at its fastest");
        }
    }
}
