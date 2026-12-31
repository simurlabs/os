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
        let key = (p.app.clone(), p.what.clone());
        let fix = fix_for(fg_slot, bg_slot, p.fg, p.bg)
            .and_then(|x| verified(t, x, std::slice::from_ref(&key)));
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

/// Whether some pair is below the bar: [`failing`] without the fixes.
pub fn any_failing(t: &Theme) -> bool {
    pairs(t).iter().any(|p| p.contrast(t) < MIN_TEXT_CONTRAST)
}

/// `t` with `slot` set to `v`, every colour drawn from it drawn again
/// (a pair's ground may be a mix of its own words, such as Neovim's
/// `DiffDelete`: danger on a soft fill of danger).
fn with_slot(t: &Theme, slot: Slot, v: Rgb) -> Theme {
    let mut u = t.clone();
    match slot {
        Slot::Role(r) => {
            if let Some(i) = ROLES.iter().position(|x| *x == r) {
                *crate::roles_mut(&mut u.colors)[i] = v;
            }
        }
        Slot::Ansi(i) => {
            if let Some(a) = u.terminal.ansi.get_mut(i) {
                *a = v;
            }
        }
    }
    u
}

/// Whether every pair named by `keys` (app, what) reads in `t` as it is
/// drawn, Glass included (ADR 0378).
fn keys_read(t: &Theme, keys: &[(String, String)]) -> bool {
    let ps = pairs(t);
    keys.iter().all(|(app, what)| {
        ps.iter()
            .filter(|p| p.app == *app && p.what == *what)
            .all(|p| p.contrast(t) >= MIN_TEXT_CONTRAST)
    })
}

/// `fix`, proven on the theme as it would be drawn with it (ADR 0399):
/// the pairs named by `keys` read once the colour is changed and every
/// colour drawn from it is drawn again. The lightness search reads the
/// pair as it was, so where the ground is drawn from the words (Neovim's
/// `DiffDelete`, a soft fill of danger under danger) the colour it found
/// still failed (#FF8298 at 4.43:1); then the search goes on, on the
/// theme as drawn, to the nearest lightness that does read. `None` when
/// none does.
fn verified(t: &Theme, fix: Fix, keys: &[(String, String)]) -> Option<Fix> {
    if keys_read(&with_slot(t, fix.slot, fix.to), keys) {
        return Some(fix);
    }
    let start = seed::to_oklch(fix.from);
    let mut best: Option<(f64, Rgb)> = None;
    for lighter in [true, false] {
        let mut c = start;
        for _ in 0..200 {
            c.l = (c.l + if lighter { 0.005 } else { -0.005 }).clamp(0.0, 1.0);
            let rgb = seed::from_oklch(c);
            if keys_read(&with_slot(t, fix.slot, rgb), keys) {
                let d = (c.l - start.l).abs();
                if best.is_none_or(|(b, _)| d < b) {
                    best = Some((d, rgb));
                }
                break;
            }
            if c.l <= 0.0 || c.l >= 1.0 {
                break;
            }
        }
    }
    best.map(|(_, to)| Fix { to, ..fix })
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
    // (slot, colour now, grounds it failed on, where it was drawn)
    type Want = (Slot, Rgb, Vec<Rgb>, Vec<(String, String)>);
    let mut want: Vec<Want> = Vec::new();
    for f in failing(t) {
        let Some(fix) = f.fix else { continue };
        let other = if Some(fix.slot) == f.fg_slot && fix.from == f.fg {
            f.bg
        } else {
            f.fg
        };
        match want.iter_mut().find(|w| w.0 == fix.slot) {
            Some(w) => {
                w.2.push(other);
                w.3.extend(f.places.iter().cloned());
            }
            None => want.push((fix.slot, fix.from, vec![other], f.places.clone())),
        }
    }
    want.into_iter()
        .filter_map(|(slot, from, others, keys)| {
            let to = nearest(from, &others).or_else(|| {
                // Not one colour for every ground: the worst one's.
                others.first().and_then(|o| nearest(from, &[*o]))
            })?;
            // Proven on the theme as drawn with it (ADR 0399); else the
            // plain answer stays, and the next round of --fix goes on.
            Some(verified(t, Fix { slot, from, to }, &keys).unwrap_or(Fix { slot, from, to }))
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

#[cfg(test)]
mod derived_ground_tests {
    #![allow(clippy::expect_used, clippy::panic, clippy::unwrap_used)]
    use super::*;

    /// Sibling review, 2026-12-31 (ADR 0399): Neovim's `DiffDelete` draws
    /// danger on a soft fill of danger (danger over surface at 22 %, 14 %
    /// on a light theme). The fix said for it kept that fill as it was,
    /// so the colour it gave still failed once drawn (#FF8298 at 4.43:1).
    /// Every fix said is proven on the theme as drawn with it.
    #[test]
    fn a_fix_for_words_on_their_own_fill_reads_once_drawn() {
        let mut t = crate::builtin("night").unwrap().unwrap();
        // A danger that fails on its own soft fill.
        t.colors.danger = "#C0505A".parse().unwrap();
        let failing = failing(&t);
        let delete = failing
            .iter()
            .find(|f| f.places.iter().any(|p| p.1.contains("DiffDelete")))
            .expect("DiffDelete fails with a dim danger");
        // What the search on the pair as it was gives (the fix said before
        // ADR 0399) does not read once the fill is drawn from it.
        let plain =
            fix_for(delete.fg_slot, delete.bg_slot, delete.fg, delete.bg).expect("a plain fix");
        let drawn = with_slot(&t, plain.slot, plain.to);
        assert!(
            pairs(&drawn)
                .iter()
                .filter(|p| p.what.contains("DiffDelete"))
                .any(|p| p.contrast(&drawn) < MIN_TEXT_CONTRAST),
            "the plain fix {} reads: the case no longer shows the bug",
            plain.to
        );
        let fix = delete.fix.expect("a fix is said");
        assert_ne!(fix.to, plain.to);
        let after = with_slot(&t, fix.slot, fix.to);
        let ps = pairs(&after);
        for (app, what) in &delete.places {
            for p in ps.iter().filter(|p| p.app == *app && p.what == *what) {
                assert!(
                    p.contrast(&after) >= MIN_TEXT_CONTRAST,
                    "{app} {what}: {} -> {} is {:.2}:1",
                    fix.from,
                    fix.to,
                    p.contrast(&after)
                );
            }
        }
        // And --fix's writes read too, wherever danger was failing.
        let mut fixed = t.clone();
        for f in fixes(&t) {
            fixed = with_slot(&fixed, f.slot, f.to);
        }
        assert!(
            !failing_names(&fixed)
                .iter()
                .any(|w| w.contains("DiffDelete")),
            "{:?}",
            failing_names(&fixed)
        );
    }

    fn failing_names(t: &Theme) -> Vec<String> {
        pairs(t)
            .into_iter()
            .filter(|p| p.contrast(t) < MIN_TEXT_CONTRAST)
            .map(|p| format!("{} {}", p.app, p.what))
            .collect()
    }

    /// ADR 0399: a theme whose words do not read is worn lifted until
    /// they do; one that reads is worn exactly as it is.
    #[test]
    fn a_theme_that_does_not_read_is_worn_lifted() {
        for (name, _) in crate::BUILTIN {
            let t = crate::builtin(name).unwrap().unwrap();
            let mut u = t.clone();
            assert!(!u.lift_unreadable(), "{name} moved");
            assert_eq!(u.colors, t.colors, "{name}");
        }
        let mut t = crate::builtin("night").unwrap().unwrap();
        t.colors.muted = "#4A524D".parse().unwrap();
        assert!(any_failing(&t));
        assert!(t.lift_unreadable());
        assert!(!any_failing(&t), "{:?}", failing_names(&t));
        assert_eq!(t.colors.base, "#14171D".parse().unwrap());
        assert_ne!(t.colors.muted, "#4A524D".parse().unwrap());
    }

    /// Greptile on #483: words darker than a dark ground cannot be
    /// darkened to read (black is as dark as it goes), so they are turned
    /// and lightened until they read; and words lighter than a light
    /// ground are darkened. Before, Night with black hints was worn with
    /// them black, though it said they were lifted.
    #[test]
    fn words_at_the_end_of_their_way_are_turned_until_they_read() {
        for (name, muted) in [("night", "#000000"), ("porcelain", "#FFFFFF")] {
            let mut t = crate::builtin(name).unwrap().unwrap();
            let base = t.colors.base;
            t.colors.muted = muted.parse().unwrap();
            assert!(any_failing(&t), "{name}");
            assert!(t.lift_unreadable(), "{name}");
            assert!(!any_failing(&t), "{name}: {:?}", failing_names(&t));
            assert_eq!(t.colors.base, base, "{name}: the base never moves");
        }
    }

    /// Greptile on #483: a fill under words that no colour of the words
    /// can read on as well as on the surfaces (Night's selection made
    /// white: light words fail it, dark words fail the raised surface)
    /// moves itself; before, the words were stepped back and forth and
    /// the selection stayed unreadable.
    #[test]
    fn a_fill_moves_when_its_words_cannot_read_on_both() {
        for (name, soft) in [("night", "#FFFFFF"), ("porcelain", "#000000")] {
            let mut t = crate::builtin(name).unwrap().unwrap();
            let base = t.colors.base;
            let raised = t.colors.raised;
            t.colors.accent_soft = soft.parse().unwrap();
            assert!(any_failing(&t), "{name}");
            assert!(t.lift_unreadable(), "{name}");
            assert!(!any_failing(&t), "{name}: {:?}", failing_names(&t));
            assert_ne!(
                t.colors.accent_soft,
                soft.parse().unwrap(),
                "{name}: the fill moved"
            );
            assert_eq!(
                (t.colors.base, t.colors.raised),
                (base, raised),
                "{name}: the surfaces never move"
            );
        }
    }
}
