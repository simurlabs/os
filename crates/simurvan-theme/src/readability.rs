//! How a theme reads (ADR 0381): every pair of words on a ground that the
//! check holds to 4.5:1, where each is drawn, which of the theme's colours
//! each side is, and the nearest change, in lightness only, that makes a
//! failing pair read. One bar for every format: 4.5:1 for every word;
//! body text at 7:1 on every ground earns the "high readability" badge.
//!
//! The pairs are the very ones [`crate::Theme::check`] and the settling of
//! grown colours use, in the same order, so what `simurvan theme check`
//! says is what the check decides.

use crate::manifest::MIN_BODY_CONTRAST;
use crate::seed;
use crate::spec::{self, ROLES};
use crate::{ANSI_TEXT_INDEXES, MIN_TEXT_CONTRAST, Rgb, Theme};
use std::fmt;

/// One of a theme's colours an author can write: a role, or a terminal
/// colour by its index.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Slot {
    Role(&'static str),
    Ansi(usize),
}

impl fmt::Display for Slot {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Role(r) => f.write_str(r),
            Self::Ansi(i) => write!(f, "ansi {i}"),
        }
    }
}

impl Slot {
    /// Its value in `t`.
    pub fn of(self, t: &Theme) -> Option<Rgb> {
        match self {
            Self::Role(r) => spec::role_in(&t.colors, r),
            Self::Ansi(i) => t.terminal.ansi.get(i).copied(),
        }
    }

    /// Where it is written in `theme.toml`.
    pub fn key(self) -> String {
        match self {
            Self::Role(r) => format!("colors.{r}"),
            Self::Ansi(i) => format!("terminal.ansi[{i}]"),
        }
    }
}

/// One pair the check holds to 4.5:1.
#[derive(Debug, Clone, PartialEq)]
pub struct Pair {
    /// The app it is drawn in: "the shell", "the terminal", "Neovim",
    /// "GTK", "btop", …
    pub app: String,
    /// What it is there: "muted on raised", "Comment on a float".
    pub what: String,
    pub fg: Rgb,
    pub bg: Rgb,
    /// Also drawn in an application window, which under Glass is
    /// see-through words and all ([`crate::drawn_contrast`], ADR 0378);
    /// `false` for a ground already made see-through by [`crate::grounds`].
    pub window: bool,
    /// The words' colour, when the pair says it rather than leaves it to
    /// be found by value (the terminal's own pairs).
    fg_slot: Option<Slot>,
}

impl Pair {
    /// Its contrast as it is drawn (ADR 0378).
    pub fn contrast(&self, t: &Theme) -> f64 {
        if self.window {
            crate::drawn_contrast(t, self.fg, self.bg)
        } else {
            self.fg.contrast(self.bg)
        }
    }
}

/// The roles words are drawn in.
const WORDS: [&str; 8] = [
    "text",
    "subtext",
    "muted",
    "accent",
    "turquoise",
    "success",
    "warning",
    "danger",
];
/// The roles words are drawn on.
const GROUNDS: [&str; 5] = ["base", "surface", "raised", "border", "accent_soft"];

/// Every pair, in the order the check and the settling read them: each
/// word role and terminal colour on every ground of [`crate::grounds`]
/// (base, surface and raised, and under Glass each over white and over
/// black, ADR 0378); text on a selection; Neovim's; every other app's.
pub fn pairs(t: &Theme) -> Vec<Pair> {
    let c = &t.colors;
    let mut out = Vec::new();
    let mut push =
        |app: &str, what: String, fg: Rgb, bg: Rgb, window: bool, fg_slot: Option<Slot>| {
            out.push(Pair {
                app: app.to_owned(),
                what,
                fg,
                bg,
                window,
                fg_slot,
            });
        };
    for (gn, g, window) in crate::grounds(t) {
        for wn in WORDS {
            if let Some(w) = spec::role_in(c, wn) {
                push(
                    "the shell",
                    format!("{wn} on {gn}"),
                    w,
                    g,
                    window,
                    Some(Slot::Role(wn)),
                );
            }
        }
        for i in ANSI_TEXT_INDEXES {
            if let Some(a) = t.terminal.ansi.get(i) {
                push(
                    "the terminal",
                    format!("ansi {i} on {gn}"),
                    *a,
                    g,
                    window,
                    Some(Slot::Ansi(i)),
                );
            }
        }
    }
    push(
        "the shell",
        "text on accent_soft (a selection)".into(),
        c.text,
        c.accent_soft,
        true,
        Some(Slot::Role("text")),
    );
    for (what, f, b) in crate::nvim::pairs(t) {
        push("Neovim", what, f, b, true, None);
    }
    for (what, f, b) in crate::apps::pairs(t) {
        let (app, rest) = what.split_once(' ').unwrap_or((what.as_str(), ""));
        push(app, rest.to_owned(), f, b, true, None);
    }
    out
}

/// The slot holding `c`: grounds first for a ground, words first for
/// words; then the terminal's colours.
fn slot_of(t: &Theme, c: Rgb, ground: bool) -> Option<Slot> {
    let roles = if ground {
        GROUNDS.iter().chain(WORDS.iter())
    } else {
        WORDS.iter().chain(GROUNDS.iter())
    };
    roles
        .copied()
        .find(|r| spec::role_in(&t.colors, r) == Some(c))
        .map(Slot::Role)
        .or_else(|| t.terminal.ansi.iter().position(|a| *a == c).map(Slot::Ansi))
}

/// A change to one colour, in lightness only.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Fix {
    pub slot: Slot,
    pub from: Rgb,
    pub to: Rgb,
}

/// A role pair below 4.5:1 and every place it is drawn.
#[derive(Debug, Clone, PartialEq)]
pub struct Failing {
    pub fg: Rgb,
    pub bg: Rgb,
    pub fg_slot: Option<Slot>,
    pub bg_slot: Option<Slot>,
    pub ratio: f64,
    pub need: f64,
    /// (app, what) for each place, in the check's order.
    pub places: Vec<(String, String)>,
    /// The nearest lightness-only change that makes it read, when one does.
    pub fix: Option<Fix>,
}

impl Failing {
    /// "muted on raised", or the place's own words when a side is a mix of
    /// the theme's colours rather than one of them.
    pub fn role_pair(&self) -> String {
        match (self.fg_slot, self.bg_slot) {
            (Some(f), Some(b)) => format!("{f} on {b}"),
            (Some(f), None) => self
                .places
                .first()
                .map_or_else(|| format!("{f} on {}", self.bg), |p| p.1.clone()),
            (None, Some(b)) => format!("{} on {b}", self.fg),
            (None, None) => self
                .places
                .first()
                .map_or_else(|| format!("{} on {}", self.fg, self.bg), |p| p.1.clone()),
        }
    }

    /// Where it is drawn: the first few places, then how many more.
    pub fn where_drawn(&self) -> String {
        let shown: Vec<String> = self
            .places
            .iter()
            .take(3)
            .map(|(app, what)| format!("{app} ({what})"))
            .collect();
        let more = self.places.len().saturating_sub(3);
        if more == 0 {
            shown.join(", ")
        } else {
            format!("{}, and {more} more", shown.join(", "))
        }
    }
}

/// Every role pair below the bar, the worst first.
pub fn failing(t: &Theme) -> Vec<Failing> {
    let mut out: Vec<Failing> = Vec::new();
    for p in pairs(t) {
        let ratio = p.contrast(t);
        if ratio >= MIN_TEXT_CONTRAST {
            continue;
        }
        let fg_slot = p.fg_slot.or_else(|| slot_of(t, p.fg, false));
        let bg_slot = slot_of(t, p.bg, true);
        if let Some(f) = out
            .iter_mut()
            .find(|f| f.fg == p.fg && f.bg == p.bg && f.fg_slot == fg_slot)
        {
            f.places.push((p.app, p.what));
            continue;
        }
        let fix = fix_for(fg_slot, bg_slot, p.fg, p.bg).filter(|x| fixed_reads(t, &p, *x));
        out.push(Failing {
            fg: p.fg,
            bg: p.bg,
            fg_slot,
            bg_slot,
            ratio,
            need: MIN_TEXT_CONTRAST,
            places: vec![(p.app, p.what)],
            fix,
        });
    }
    out.sort_by(|a, b| a.ratio.total_cmp(&b.ratio));
    out
}

/// Whether `fix` makes `p` read as it is drawn: under Glass a window's
/// words are see-through too (ADR 0378), which the lightness search on
/// the opaque pair alone does not see. A fix that does not is not said.
fn fixed_reads(t: &Theme, p: &Pair, fix: Fix) -> bool {
    let mut q = p.clone();
    if q.fg == fix.from {
        q.fg = fix.to;
    } else {
        q.bg = fix.to;
    }
    q.contrast(t) >= MIN_TEXT_CONTRAST
}

fn is_ground(s: Slot) -> bool {
    matches!(s, Slot::Role("base" | "surface" | "raised" | "border"))
}

/// The side to change: the words, unless they are a ground (text drawn in
/// the base colour on a fill), then the fill; never a surface the whole
/// theme stands on.
fn fix_for(fg_slot: Option<Slot>, bg_slot: Option<Slot>, fg: Rgb, bg: Rgb) -> Option<Fix> {
    let (slot, from, other) = match (fg_slot, bg_slot) {
        (Some(f), _) if !is_ground(f) => (f, fg, bg),
        (_, Some(b)) if !is_ground(b) => (b, bg, fg),
        _ => return None,
    };
    nearest(from, &[other]).map(|to| Fix { slot, from, to })
}

/// The colour nearest `from` in lightness, hue and chroma kept, that reads
/// at 4.5:1 on each of `others`: lighter or darker, whichever is the
/// smaller step.
pub fn nearest(from: Rgb, others: &[Rgb]) -> Option<Rgb> {
    let start = seed::to_oklch(from);
    let reads = |c: Rgb| others.iter().all(|o| c.contrast(*o) >= MIN_TEXT_CONTRAST);
    [true, false]
        .into_iter()
        .map(|lighter| seed::readable(start, others, lighter))
        .filter(|c| reads(*c))
        .min_by(|a, b| {
            let d = |c: &Rgb| (seed::to_oklch(*c).l - start.l).abs();
            d(a).total_cmp(&d(b))
        })
}

/// The fixes `simurvan theme check --fix` writes: one per colour, each the
/// nearest that reads on everything it failed on.
pub fn fixes(t: &Theme) -> Vec<Fix> {
    let mut want: Vec<(Slot, Rgb, Vec<Rgb>)> = Vec::new();
    for f in failing(t) {
        let Some(fix) = f.fix else { continue };
        let other = if Some(fix.slot) == f.fg_slot && fix.from == f.fg {
            f.bg
        } else {
            f.fg
        };
        match want.iter_mut().find(|w| w.0 == fix.slot) {
            Some(w) => w.2.push(other),
            None => want.push((fix.slot, fix.from, vec![other])),
        }
    }
    want.into_iter()
        .filter_map(|(slot, from, others)| {
            nearest(from, &others)
                .or_else(|| {
                    // Not one colour for every ground: the worst one's.
                    others.first().and_then(|o| nearest(from, &[*o]))
                })
                .map(|to| Fix { slot, from, to })
        })
        .filter(|f| f.from != f.to)
        .collect()
}

/// The worst pair, as the desktop says it when a theme is worn anyway
/// (ADR 0381): "Forest Night: muted on raised is 3.9:1 in the terminal,
/// needs 4.5:1".
pub fn notice(t: &Theme) -> Option<String> {
    let f = failing(t).into_iter().next()?;
    let app = f.places.first().map_or("", |p| p.0.as_str()).to_owned();
    Some(format!(
        "{}: {} is {:.1}:1 in {app}, needs {}:1",
        t.display_name,
        f.role_pair(),
        floor1(f.ratio),
        f.need
    ))
}

/// A ratio rounded down to one place, so 4.49 is never shown as 4.5.
fn floor1(r: f64) -> f64 {
    (r * 10.0).floor() / 10.0
}

/// Body text at 7:1 on base, surface and raised: the "high readability"
/// badge (ADR 0381), said, never required.
pub fn high_readability(t: &Theme) -> bool {
    let c = &t.colors;
    [c.base, c.surface, c.raised]
        .iter()
        .all(|g| c.text.contrast(*g) >= MIN_BODY_CONTRAST)
}

/// Seeds that do less than they seem to (TH-6, TH-10): a `[seed]` with
/// every role written beside it changes nothing; a written base that is
/// not the seed's leaves the surfaces grown from the seed's.
pub fn seed_warnings(t: &Theme) -> Vec<String> {
    let mut out = Vec::new();
    let (seed_base, written_base, written) = if let Some(s) = &t.spec {
        let Some(sd) = s.seed else { return out };
        let n = ROLES
            .iter()
            .filter(|r| spec::role_of(&s.colors, r).is_some())
            .count();
        (sd.base, s.colors.base, n)
    } else if let Some(m) = &t.manifest {
        (m.seed.base, m.colors.get("base").copied(), m.colors.len())
    } else {
        return out;
    };
    if written == ROLES.len() {
        out.push(format!(
            "{}: [seed] changes nothing: all {} roles are written in [colors], so none is grown from it; leave out the roles you want grown, or leave out [seed]",
            t.name,
            ROLES.len()
        ));
    } else if let Some(b) = written_base
        && b != seed_base
    {
        out.push(format!(
            "{}: [colors] base {b} is not [seed] base {seed_base}; surface, raised and border are grown from the seed's base, so make the two one",
            t.name
        ));
    }
    out
}
