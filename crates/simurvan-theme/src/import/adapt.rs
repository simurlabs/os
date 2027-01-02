//! From an imported palette to a Simurvan `theme.toml` (ADR 0420).
//!
//! The import is a reader, never a second format: what comes out is a
//! plain schema 1 `theme.toml` (docs/THEME-SPEC.md), grown and checked as
//! every theme is. The mapping is one table, [`ROLES`], written out in the
//! ADR and in docs/THEMES.md:
//!
//! - the three seeds are the palette's `background`, `foreground` and
//!   `accent` (else `blue`, else `color4`), with `cyan` as the second voice
//!   and `red` as danger;
//! - the roles with a meaning of their own in the palette are written:
//!   base, text, accent, `accent_soft` (`selection`), turquoise (`cyan`),
//!   success (`green`), warning (`yellow`) and danger (`red`);
//! - surface, raised, border, subtext and muted are grown in OKLCH from the
//!   seeds, as for any theme with seeds;
//! - the terminal's sixteen colours are written as the palette's own
//!   terminal draws them, when the palette has every one;
//! - nothing else: every section beyond the palette (window layout,
//!   corners, the bar, the lock screen, icons and the rest) is left out
//!   and said, so Simurvan's own structure and shapes stay as they are.
//!
//! Readability is then the check's, as for every theme (ADR 0399): a
//! written colour that does not read is worn lifted in lightness only and
//! said, never refused.

use super::ImportError;
use super::palette::{Palette, Source};
use crate::{Rgb, Variant, safe};
use std::collections::BTreeMap;
use std::fmt::Write as _;

/// Each role written, with the palette keys it is read from, first found.
pub const ROLES: [(&str, &[&str]); 8] = [
    ("base", &["background"]),
    ("text", &["foreground"]),
    ("accent", &["accent", "blue", "color4"]),
    ("accent_soft", &["selection"]),
    ("turquoise", &["cyan", "color6"]),
    ("success", &["green", "color2"]),
    ("warning", &["yellow", "color3"]),
    ("danger", &["red", "color1"]),
];

/// The roles grown from the seeds, never written.
pub const GROWN: [&str; 5] = ["surface", "raised", "border", "subtext", "muted"];

/// The terminal's sixteen colours, each from the first palette key found:
/// as the catalog's own terminal template draws them (black is the
/// background, white the words, bright black `muted`, bright white
/// `bright_foreground`), the numbered `colorN` where a name is missing.
pub const ANSI: [&[&str]; 16] = [
    &["background", "color0"],
    &["red", "color1"],
    &["green", "color2"],
    &["yellow", "color3"],
    &["blue", "color4"],
    &["magenta", "color5"],
    &["cyan", "color6"],
    &["foreground", "color7"],
    &["muted", "color8"],
    &["bright_red", "color9", "red", "color1"],
    &["bright_green", "color10", "green", "color2"],
    &["bright_yellow", "color11", "yellow", "color3"],
    &["bright_blue", "color12", "blue", "color4"],
    &["bright_magenta", "color13", "magenta", "color5"],
    &["bright_cyan", "color14", "cyan", "color6"],
    &["bright_foreground", "color15", "foreground"],
];

/// How much of the palette is written as it is; the rest is grown from the
/// seeds. The import starts at [`Written::All`] and steps down only when a
/// written colour cannot be made to read even lifted (ADR 0420), so every
/// imported theme reads as worn.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Written {
    /// Every role of [`ROLES`] and the terminal's colours.
    All,
    /// As [`Written::All`], `accent_soft` grown: a selection colour the
    /// words cannot be read on.
    NoSelection,
    /// As [`Written::NoSelection`], the terminal's colours grown.
    NoTerminal,
    /// Only the seeds: every other colour grown.
    Seeds,
}

impl Written {
    /// The next step down, if any.
    pub fn less(self) -> Option<Self> {
        match self {
            Self::All => Some(Self::NoSelection),
            Self::NoSelection => Some(Self::NoTerminal),
            Self::NoTerminal => Some(Self::Seeds),
            Self::Seeds => None,
        }
    }
}

/// What became of one part of the theme: kept (and how) or left out (and
/// why). The import report is a list of these.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Note {
    pub what: String,
    pub kept: bool,
    pub how: String,
}

impl Note {
    fn kept(what: impl Into<String>, how: impl Into<String>) -> Self {
        Self {
            what: what.into(),
            kept: true,
            how: how.into(),
        }
    }
    fn left(what: impl Into<String>, why: impl Into<String>) -> Self {
        Self {
            what: what.into(),
            kept: false,
            how: why.into(),
        }
    }
}

/// A theme made from one mode of an imported palette.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Adapted {
    /// Its Simurvan name, the folder it is installed in.
    pub name: String,
    pub mode: Variant,
    /// The whole `theme.toml`.
    pub theme_toml: String,
    pub notes: Vec<Note>,
}

/// The Simurvan name for catalog entry `slug`: lowercase letters, digits
/// and single dashes (`_` and `.` become dashes), a letter first (`01` is
/// `theme-01`), at most 32 characters; `-light` or `-dark` after it for a
/// theme's second mode. A name a theme Simurvan ships already has
/// (`taken`) gets `-imported` after it, so an import never wears over
/// Simurvan's own.
///
/// # Errors
/// Nothing of a name is left (`slug` has no letter or digit).
pub fn local_name(
    slug: &str,
    mode_suffix: Option<Variant>,
    taken: &dyn Fn(&str) -> bool,
) -> Result<String, ImportError> {
    let mut s = String::new();
    for c in slug.chars() {
        let c = c.to_ascii_lowercase();
        if c.is_ascii_lowercase() || c.is_ascii_digit() {
            s.push(c);
        } else if !s.ends_with('-') && !s.is_empty() {
            s.push('-');
        }
    }
    let mut s = s.trim_end_matches('-').to_owned();
    if s.is_empty() {
        return Err(ImportError::Name {
            slug: slug.to_owned(),
        });
    }
    if !s.starts_with(|c: char| c.is_ascii_lowercase()) {
        s.insert_str(0, "theme-");
    }
    let suffix = match mode_suffix {
        Some(Variant::Light) => "-light",
        Some(Variant::Dark) => "-dark",
        None => "",
    };
    let fit = |base: &str, tail: &str| {
        let room = 32usize.saturating_sub(tail.len());
        let cut: String = base.chars().take(room).collect();
        format!("{}{tail}", cut.trim_end_matches('-'))
    };
    let mut name = fit(&s, suffix);
    if taken(&name) || !crate::own_name_ok(&name) {
        name = fit(&s, &format!("{suffix}-imported"));
    }
    if crate::own_name_ok(&name) && !taken(&name) {
        Ok(name)
    } else {
        Err(ImportError::Name {
            slug: slug.to_owned(),
        })
    }
}

/// Words as Simurvan keeps them ([`safe::words_ok`]): each character that
/// is not one it keeps becomes a space, spaces are made single, and the
/// words are cut at a word to fit `max`. `None` when nothing is left.
pub fn plain(s: &str, max: usize) -> Option<String> {
    let kept: String = s
        .chars()
        .map(|c| {
            if c.is_alphanumeric() || matches!(c, '-' | ',' | '.' | '(' | ')' | '!' | '?') {
                c
            } else {
                ' '
            }
        })
        .collect();
    let mut out = String::new();
    for w in kept.split_whitespace() {
        let next = if out.is_empty() {
            w.to_owned()
        } else {
            format!("{out} {w}")
        };
        if next.chars().count() > max {
            break;
        }
        out = next;
    }
    let out = out
        .trim_end_matches(|c: char| !c.is_alphanumeric() && c != ')' && c != '!' && c != '?')
        .to_owned();
    safe::words_ok(&out, max).is_ok().then_some(out)
}

fn first(p: &Palette, keys: &[&str]) -> Option<(Rgb, String)> {
    keys.iter()
        .find_map(|k| p.get(k).map(|c| (c, (*k).to_owned())))
}

fn quoted(v: &str) -> String {
    toml::Value::String(v.to_owned()).to_string()
}

/// Why each section a theme adds beyond its palette is left out. An
/// imported theme brings colours, pictures and films only: Simurvan's bar,
/// windows, lock screen, launcher and the rest keep their own structure,
/// layout, shapes and behaviour, recoloured by the roles (ADR 0420). No
/// section is taken, so each is said in the report with its reason.
pub fn section_reason(section: &str) -> &'static str {
    let top = section
        .trim_start_matches("dark.")
        .trim_start_matches("light.")
        .split('.')
        .next()
        .unwrap_or_default();
    match top {
        "hyprland" => "window layout, corners, borders, gaps and motion are Simurvan's own",
        "terminal" => "the terminal's glass, blur and font are set on the Appearance page",
        "shell" => "the shell is drawn from the 13 roles",
        "bar" | "dock" | "desktop" => "the bar and desktop keep Simurvan's own layout",
        "lock" => "the lock screen keeps Simurvan's own, drawn from the picture and roles",
        "windows" => "windows keep Simurvan's own frames",
        "icons" | "cursors" | "branding" => {
            "icon, cursor and logo sets are chosen on the Appearance page"
        }
        "keyboard" | "browser" => "every app's colours are written from the roles",
        "neovim" | "vscode" => {
            "editors are coloured from the roles; nothing of theirs is installed"
        }
        "screensaver" | "splash" => "no screensaver or splash is taken from a theme",
        "theme" => "not a key Simurvan reads",
        _ => "not known here",
    }
}

/// One mode of an imported theme as a Simurvan `theme.toml`, named
/// `name` and shown as `display`, with what came of each part noted.
/// `origin` is the comment line that says where it came from.
#[allow(clippy::too_many_lines)]
pub fn adapt(
    name: &str,
    display: Option<&str>,
    description: Option<&str>,
    src: &Source,
    palette: &Palette,
    origin: &str,
    written: Written,
) -> Adapted {
    let mut notes = Vec::new();
    let p = palette;
    let mut s = String::new();
    let _ = writeln!(s, "# {origin}");
    let _ = writeln!(
        s,
        "# Made by the import (docs/THEMES.md); `simurvan theme update` leaves it be once changed."
    );
    s.push('\n');
    let _ = writeln!(s, "schema = 1");
    let _ = writeln!(s, "name = {}", quoted(name));
    if let Some(d) = display.and_then(|d| plain(d, 32)) {
        let _ = writeln!(s, "display_name = {}", quoted(&d));
    }
    if let Some(d) = description.and_then(|d| plain(d, 60)) {
        let _ = writeln!(s, "description = {}", quoted(&d));
    }
    if let Some(a) = src.meta.author.as_deref().and_then(|a| plain(a, 48)) {
        let _ = writeln!(s, "author = {}", quoted(&a));
    }
    let variant = match p.mode {
        Variant::Dark => "dark",
        Variant::Light => "light",
    };
    let _ = writeln!(s, "variant = \"{variant}\"");

    // Seeds: base, text and accent always (the reader made sure of the
    // first two); the second voice and danger when the palette has them.
    let base = p.get("background").unwrap_or(Rgb(0, 0, 0));
    let text = p.get("foreground").unwrap_or(Rgb(255, 255, 255));
    let accent = first(p, &["accent", "blue", "color4"]);
    let _ = writeln!(s, "\n[seed]");
    let _ = writeln!(s, "base   = \"{base}\"");
    let _ = writeln!(s, "text   = \"{text}\"");
    let _ = writeln!(s, "accent = \"{}\"", accent.as_ref().map_or(text, |a| a.0));
    if let Some((c, _)) = first(p, &["cyan", "color6"]) {
        let _ = writeln!(s, "second = \"{c}\"");
    }
    if let Some((c, _)) = first(p, &["red", "color1"]) {
        let _ = writeln!(s, "danger = \"{c}\"");
    }

    let _ = writeln!(s, "\n[colors]");
    for (role, keys) in ROLES {
        let grown_instead = match role {
            "base" | "text" | "accent" => false,
            "accent_soft" => written >= Written::NoSelection,
            _ => written >= Written::Seeds,
        };
        if grown_instead && let Some((c, from)) = first(p, keys) {
            notes.push(Note::kept(
                from,
                format!("{role} grown from the seeds: {c} could not be made to read"),
            ));
            continue;
        }
        match first(p, keys) {
            Some((c, from)) => {
                let _ = writeln!(s, "{role:<11} = \"{c}\"");
                notes.push(Note::kept(from, format!("{role} {c}")));
            }
            None => notes.push(Note::kept(
                format!("(no {})", keys.join(" or ")),
                format!("{role} grown from the seeds"),
            )),
        }
    }
    notes.push(Note::kept(
        "background, foreground and accent",
        format!("{} grown from them in OKLCH", GROWN.join(", ")),
    ));

    let ansi: Option<Vec<Rgb>> = ANSI
        .iter()
        .map(|keys| first(p, keys).map(|x| x.0))
        .collect();
    let ansi: Option<Vec<Rgb>> = if written >= Written::NoTerminal && ansi.is_some() {
        notes.push(Note::kept(
            "the terminal's 16 colours",
            "[terminal] grown from the roles: some could not be made to read",
        ));
        None
    } else {
        if ansi.is_none() {
            notes.push(Note::kept(
                "the terminal's 16 colours (not all given)",
                "[terminal] grown from the roles",
            ));
        }
        ansi
    };
    if let Some(a) = ansi {
        let _ = writeln!(s, "\n[terminal]\nansi = [");
        for row in a.chunks(8) {
            let cells: Vec<String> = row.iter().map(|c| format!("\"{c}\"")).collect();
            let _ = writeln!(s, "    {},", cells.join(", "));
        }
        let _ = writeln!(s, "]");
        notes.push(Note::kept(
            "the terminal's 16 colours",
            "[terminal] ansi, as written",
        ));
    }

    // What a supertheme adds beyond this, each part said.
    let mut sections: BTreeMap<String, &'static str> = BTreeMap::new();
    for k in src.sections.keys() {
        let mode_other = match p.mode {
            Variant::Dark => "light.",
            Variant::Light => "dark.",
        };
        if k.starts_with(mode_other) {
            continue;
        }
        sections.insert(format!("[{k}]"), section_reason(k));
    }
    for (what, why) in sections {
        notes.push(Note::left(what, why));
    }
    for u in &src.unread {
        notes.push(Note::left(u.clone(), "not a colour this reader takes"));
    }
    Adapted {
        name: name.to_owned(),
        mode: p.mode,
        theme_toml: s,
        notes,
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::panic)]
    use super::*;
    use crate::import::palette;

    #[test]
    fn names_follow_simurvans_rule_and_never_take_a_shipped_one() {
        let none = |_: &str| false;
        assert_eq!(local_name("giants", None, &none).unwrap(), "giants");
        assert_eq!(local_name("01", None, &none).unwrap(), "theme-01");
        assert_eq!(local_name("black_arch", None, &none).unwrap(), "black-arch");
        assert_eq!(
            local_name("elmegga.rubi-oled", None, &none).unwrap(),
            "elmegga-rubi-oled"
        );
        assert_eq!(
            local_name("tokyo", Some(Variant::Light), &none).unwrap(),
            "tokyo-light"
        );
        let shipped = |n: &str| n == "sunset" || n == "porcelain";
        assert_eq!(
            local_name("sunset", None, &shipped).unwrap(),
            "sunset-imported"
        );
        let long = "a-very-long-theme-name-that-fills-32";
        let n = local_name(long, Some(Variant::Dark), &shipped).unwrap();
        assert!(n.len() <= 32 && n.ends_with("-dark"), "{n}");
        assert!(local_name("...", None, &none).is_err());
    }

    #[test]
    fn words_are_kept_as_simurvan_keeps_them() {
        assert_eq!(
            plain(
                "Standing on the shoulders of giants — a warm sepia theme",
                60
            )
            .as_deref(),
            Some("Standing on the shoulders of giants a warm sepia theme")
        );
        assert_eq!(plain("VHS 80", 32).as_deref(), Some("VHS 80"));
        assert_eq!(plain("—", 32), None);
        let long = plain(&"word ".repeat(30), 60).unwrap();
        assert!(long.chars().count() <= 60);
    }

    #[test]
    fn the_written_theme_reads_as_a_simurvan_theme() {
        let src = palette::read(
            "theme.toml",
            "[theme]\nname = \"Rewind\"\nauthor = \"someone\"\n[colors]\nbackground = \"#121212\"\nforeground = \"#D4D4D4\"\naccent = \"#C73838\"\nred = \"#B83232\"\n[hyprland]\nrounding = 40\nborder_size = 1\ngaps_in = 3\n[bar]\nposition = \"bottom\"\n",
            false,
        )
        .unwrap();
        let a = adapt(
            "rewind",
            Some("Rewind"),
            Some("Be kind, rewind"),
            &src,
            &src.palettes[0],
            "test",
            Written::All,
        );
        let t =
            crate::spec::parse(&a.theme_toml).unwrap_or_else(|e| panic!("{e}\n{}", a.theme_toml));
        assert_eq!(t.colors.accent.to_string(), "#C73838");
        assert_eq!(t.colors.danger.to_string(), "#B83232");
        // Shapes stay Simurvan's own: nothing of [hyprland] is taken.
        assert_eq!(t.shape, crate::Shape::default());
        assert!(!a.theme_toml.contains("[shape]"));
        let left: Vec<&str> = a
            .notes
            .iter()
            .filter(|n| !n.kept)
            .map(|n| n.what.as_str())
            .collect();
        assert!(left.contains(&"[bar]"), "{left:?}");
        assert!(left.contains(&"[hyprland]"), "{left:?}");
    }
}
