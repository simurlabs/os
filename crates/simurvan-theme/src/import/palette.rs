//! Reading an imported theme's palette (ADR 0420): its `theme.toml`, else
//! its `colors.toml`, else its `alacritty.toml`, as data only.
//!
//! Each file is read as TOML and only its colours and a few words are
//! taken; nothing in it is run, and a key this reader does not know is
//! passed over. The result is one [`Palette`] per mode the theme has, each
//! a map of the catalog's canonical keys ([`KEYS`]) to colours.

use super::ImportError;
use crate::{Rgb, Variant};
use std::collections::BTreeMap;

/// The palette files, in the order one is read when a theme has several:
/// the newer `theme.toml` first, the terminal's file only when there is no
/// other.
pub const PALETTE_FILES: [&str; 3] = ["theme.toml", "colors.toml", "alacritty.toml"];

/// The file whose presence says a theme is light.
pub const LIGHT_MARKER: &str = "light.mode";

/// The canonical palette keys the adapter reads ([`super::adapt`]), each
/// with the older short name it may be written under. `colorN` (0 to 15)
/// is read too, as the numbered terminal colours.
pub const KEYS: [(&str, Option<&str>); 29] = [
    ("accent", None),
    ("selection", None),
    ("muted", None),
    ("background", Some("bg")),
    ("dark_background", Some("dark_bg")),
    ("darker_background", Some("darker_bg")),
    ("lighter_background", Some("lighter_bg")),
    ("foreground", Some("fg")),
    ("dark_foreground", Some("dark_fg")),
    ("light_foreground", Some("light_fg")),
    ("bright_foreground", Some("bright_fg")),
    ("red", None),
    ("green", None),
    ("yellow", None),
    ("blue", None),
    ("magenta", None),
    ("cyan", None),
    ("orange", None),
    ("brown", None),
    ("bright_red", None),
    ("bright_green", None),
    ("bright_yellow", None),
    ("bright_blue", None),
    ("bright_magenta", None),
    ("bright_cyan", None),
    ("cursor", None),
    ("selection_foreground", None),
    ("selection_background", None),
    ("white", None),
];

/// The words a theme gives about itself.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Meta {
    pub name: Option<String>,
    pub author: Option<String>,
    pub description: Option<String>,
}

/// One mode's palette: canonical keys ([`KEYS`], `color0`..`color15`) to
/// colours, alpha dropped.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Palette {
    pub mode: Variant,
    pub keys: BTreeMap<String, Rgb>,
}

impl Palette {
    /// A key's colour, by its canonical name.
    pub fn get(&self, key: &str) -> Option<Rgb> {
        self.keys.get(key).copied()
    }
}

/// What a palette file gives.
#[derive(Debug, Clone, PartialEq)]
pub struct Source {
    /// The file it was read from, one of [`PALETTE_FILES`].
    pub file: &'static str,
    pub meta: Meta,
    /// One palette per mode, the one to start in first.
    pub palettes: Vec<Palette>,
    /// Top-level tables beyond the palette (`[hyprland]`, `[bar]`, ...),
    /// each with its value: what a supertheme adds, for the adapter to map
    /// or to report as left out.
    pub sections: BTreeMap<String, toml::Value>,
    /// Keys whose value is no colour this reader takes, each said.
    pub unread: Vec<String>,
}

/// A colour as the catalog's themes write it: `#rrggbb`, `#rrggbbaa`,
/// `#rgb`, `rgb(rrggbb)`, `rgba(rrggbbaa)` or `0xrrggbb`; the alpha is
/// dropped, as the palette loses it where it is drawn.
pub fn colour(s: &str) -> Option<Rgb> {
    let s = s.trim();
    let hex = s
        .strip_prefix('#')
        .or_else(|| s.strip_prefix("0x"))
        .or_else(|| s.strip_prefix("0X"))
        .or_else(|| {
            s.strip_prefix("rgba(")
                .or_else(|| s.strip_prefix("rgb("))
                .and_then(|h| h.strip_suffix(')'))
        })?;
    if !hex.chars().all(|c| c.is_ascii_hexdigit()) {
        return None;
    }
    let full = match hex.len() {
        3 => hex.chars().flat_map(|c| [c, c]).collect::<String>(),
        6 | 8 => hex[..6].to_owned(),
        _ => return None,
    };
    format!("#{full}").parse().ok()
}

/// The canonical name of a palette key, or `None` for a key the adapter
/// does not read.
fn canonical(key: &str) -> Option<String> {
    if let Some((k, _)) = KEYS
        .iter()
        .find(|(k, short)| *k == key || *short == Some(key))
    {
        return Some((*k).to_owned());
    }
    let n: u8 = key.strip_prefix("color")?.parse().ok()?;
    (n < 16 && key == format!("color{n}")).then(|| key.to_owned())
}

/// Reads a flat table of colours into `keys`: canonical names over the
/// older short ones, a value naming another key of the same table taken
/// from it (one step), anything else said in `unread`.
fn colours_into(
    table: &toml::Table,
    keys: &mut BTreeMap<String, Rgb>,
    unread: &mut Vec<String>,
    at: &str,
) {
    let mut short: BTreeMap<String, Rgb> = BTreeMap::new();
    // References by the key's own form: a canonical key's before a short
    // alias's, so canonical over short holds for references too.
    let mut refs: Vec<(String, String)> = Vec::new();
    let mut short_refs: Vec<(String, String)> = Vec::new();
    for (k, v) in table {
        let Some(name) = canonical(k) else {
            continue;
        };
        let Some(text) = v.as_str() else {
            unread.push(format!("{at}{k}: not a colour"));
            continue;
        };
        match colour(text) {
            Some(c) if name == *k => {
                keys.insert(name, c);
            }
            Some(c) => {
                short.insert(name, c);
            }
            None if canonical(text.trim()).is_some() => {
                let r = (name.clone(), text.trim().to_owned());
                if name == *k {
                    refs.push(r);
                } else {
                    short_refs.push(r);
                }
            }
            None => unread.push(format!("{at}{k}: `{text}` is not a colour")),
        }
    }
    // Canonical colours, then canonical references (read against the
    // canonical colours, else the short ones), then short colours, then
    // short references.
    let mut resolve = |refs: Vec<(String, String)>,
                       keys: &mut BTreeMap<String, Rgb>,
                       short: &BTreeMap<String, Rgb>| {
        for (name, target) in refs {
            let target = canonical(&target).unwrap_or(target);
            match keys.get(&target).or_else(|| short.get(&target)).copied() {
                Some(c) => {
                    keys.entry(name).or_insert(c);
                }
                None => unread.push(format!("{at}{name}: names `{target}`, which has no colour")),
            }
        }
    };
    resolve(refs, keys, &short);
    for (name, c) in &short {
        keys.entry(name.clone()).or_insert(*c);
    }
    resolve(short_refs, keys, &short);
}

/// The mode a palette is in when nothing says: light when its background
/// is lighter than its words.
fn inferred(keys: &BTreeMap<String, Rgb>) -> Option<Variant> {
    let bg = keys.get("background")?;
    let fg = keys.get("foreground")?;
    Some(if bg.luminance() > fg.luminance() {
        Variant::Light
    } else {
        Variant::Dark
    })
}

fn mode_word(v: Option<&toml::Value>) -> Option<Variant> {
    match v?.as_str()? {
        "dark" => Some(Variant::Dark),
        "light" => Some(Variant::Light),
        _ => None,
    }
}

fn words(t: &toml::Table, key: &str) -> Option<String> {
    t.get(key)
        .and_then(toml::Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
}

/// A palette that has the two colours everything else is read against.
fn complete(file: &str, p: Palette) -> Result<Palette, ImportError> {
    for key in ["background", "foreground"] {
        if !p.keys.contains_key(key) {
            return Err(ImportError::MissingColour {
                file: file.to_owned(),
                key: key.to_owned(),
            });
        }
    }
    Ok(p)
}

fn parse(file: &'static str, text: &str) -> Result<toml::Table, ImportError> {
    toml::from_str(text).map_err(|e| ImportError::Palette {
        file: file.to_owned(),
        why: e.message().to_owned(),
    })
}

/// Reads `text`, the file `file` (one of [`PALETTE_FILES`]); `light` when
/// the theme holds [`LIGHT_MARKER`].
///
/// # Errors
/// The file is not TOML, is not a palette file, or lacks a background or
/// foreground colour in a mode it has.
pub fn read(file: &str, text: &str, light: bool) -> Result<Source, ImportError> {
    versioned(file, text)?;
    match file {
        "theme.toml" => read_theme(text),
        "colors.toml" => read_colors(text, light),
        "alacritty.toml" => read_terminal(text, light),
        other => Err(ImportError::Palette {
            file: other.to_owned(),
            why: "not a palette file".into(),
        }),
    }
}

/// The keys a file would carry to say it is of a versioned form. The
/// palette files this reader knows carry none; one that does is of a form
/// it cannot know, and is refused whole (a Simurvan `theme.toml`, with its
/// `schema`, is refused here too: it is installed as it is, not imported).
const VERSION_KEYS: [&str; 4] = ["schema", "schema_version", "format", "format_version"];

/// Refuses a palette file that says it is of a version ([`VERSION_KEYS`]),
/// at its top or in `[theme]`.
fn versioned(file: &str, text: &str) -> Result<(), ImportError> {
    let Ok(t) = toml::from_str::<toml::Table>(text) else {
        return Ok(());
    };
    let head = t.get("theme").and_then(toml::Value::as_table);
    for k in VERSION_KEYS {
        if let Some(v) = t.get(k).or_else(|| head.and_then(|h| h.get(k))) {
            return Err(ImportError::UnknownVersion {
                what: format!("{file} {k}"),
                version: v.to_string(),
            });
        }
    }
    Ok(())
}

/// `colors.toml`: one flat palette, `mode` in it or the marker file.
fn read_colors(text: &str, light: bool) -> Result<Source, ImportError> {
    const FILE: &str = "colors.toml";
    let t = parse(FILE, text)?;
    let mut keys = BTreeMap::new();
    let mut unread = Vec::new();
    colours_into(&t, &mut keys, &mut unread, "");
    let mode = mode_word(t.get("mode"))
        .or(light.then_some(Variant::Light))
        .or_else(|| inferred(&keys))
        .unwrap_or(Variant::Dark);
    let p = complete(FILE, Palette { mode, keys })?;
    Ok(Source {
        file: FILE,
        meta: Meta::default(),
        palettes: vec![p],
        sections: BTreeMap::new(),
        unread,
    })
}

/// `theme.toml`: `[theme]` words and the mode to start in, `[colors]` for
/// both modes with `[dark.colors]` and `[light.colors]` over it, and the
/// other tables kept for the adapter.
#[allow(clippy::too_many_lines)]
fn read_theme(text: &str) -> Result<Source, ImportError> {
    const FILE: &str = "theme.toml";
    let t = parse(FILE, text)?;
    let head = t.get("theme").and_then(toml::Value::as_table);
    let meta = head.map_or_else(Meta::default, |h| Meta {
        name: words(h, "name"),
        author: words(h, "author"),
        description: words(h, "description"),
    });
    let start = mode_word(head.and_then(|h| h.get("mode")));
    let mut unread = Vec::new();
    let mut common = BTreeMap::new();
    if let Some(c) = t.get("colors").and_then(toml::Value::as_table) {
        colours_into(c, &mut common, &mut unread, "colors.");
    }
    let mut palettes = Vec::new();
    for (word, mode) in [("dark", Variant::Dark), ("light", Variant::Light)] {
        let Some(c) = t
            .get(word)
            .and_then(toml::Value::as_table)
            .and_then(|m| m.get("colors"))
            .and_then(toml::Value::as_table)
        else {
            continue;
        };
        let mut keys = common.clone();
        let mut own = BTreeMap::new();
        colours_into(c, &mut own, &mut unread, &format!("{word}.colors."));
        keys.extend(own);
        palettes.push(complete(FILE, Palette { mode, keys })?);
    }
    // `[colors]` alone is a palette of its own mode, when it is whole and
    // no `[dark.colors]`/`[light.colors]` is of that mode already.
    if common.contains_key("background") && common.contains_key("foreground") {
        let mode = if palettes.is_empty() {
            start.or_else(|| inferred(&common)).unwrap_or(Variant::Dark)
        } else {
            inferred(&common).unwrap_or(Variant::Dark)
        };
        if !palettes.iter().any(|p| p.mode == mode) {
            palettes.push(Palette {
                mode,
                keys: common.clone(),
            });
        }
    }
    let known = t.contains_key("colors")
        || ["dark", "light"].iter().any(|m| {
            t.get(*m)
                .and_then(toml::Value::as_table)
                .is_some_and(|x| x.contains_key("colors"))
        });
    if !known {
        return Err(ImportError::UnknownVersion {
            what: FILE.to_owned(),
            version: "without [colors], [dark.colors] or [light.colors]".to_owned(),
        });
    }
    if palettes.is_empty() {
        return Err(ImportError::MissingColour {
            file: FILE.to_owned(),
            key: if common.contains_key("background") {
                "foreground".to_owned()
            } else {
                "background".to_owned()
            },
        });
    }
    // The mode to start in first.
    if let Some(s) = start
        && let Some(i) = palettes.iter().position(|p| p.mode == s)
    {
        palettes.swap(0, i);
    }
    let mut sections = BTreeMap::new();
    for (k, v) in &t {
        match k.as_str() {
            "theme" | "colors" => {}
            "dark" | "light" => {
                if let Some(m) = v.as_table() {
                    for (sub, sv) in m {
                        if sub != "colors" {
                            sections.insert(format!("{k}.{sub}"), sv.clone());
                        }
                    }
                }
            }
            _ => {
                sections.insert(k.clone(), v.clone());
            }
        }
    }
    if let Some(h) = head {
        for k in h.keys() {
            if !matches!(k.as_str(), "name" | "author" | "description" | "mode") {
                sections.insert(format!("theme.{k}"), h[k].clone());
            }
        }
    }
    Ok(Source {
        file: FILE,
        meta,
        palettes,
        sections,
        unread,
    })
}

/// `alacritty.toml`, for a theme with no other palette: only its
/// `[colors]` tables are read, into the canonical keys the terminal's
/// colours stand for; every other table in it (a program to start, a
/// font) is passed over and never used.
fn read_terminal(text: &str, light: bool) -> Result<Source, ImportError> {
    const FILE: &str = "alacritty.toml";
    let t = parse(FILE, text)?;
    let colors = t.get("colors").and_then(toml::Value::as_table);
    let sub = |name: &str| {
        colors
            .and_then(|c| c.get(name))
            .and_then(toml::Value::as_table)
    };
    let mut keys = BTreeMap::new();
    let mut unread = Vec::new();
    let mut take = |table: Option<&toml::Table>, pairs: &[(&str, &str)], at: &str| {
        let Some(table) = table else { return };
        for (from, to) in pairs {
            if let Some(s) = table.get(*from).and_then(toml::Value::as_str) {
                match colour(s) {
                    Some(c) => {
                        keys.insert((*to).to_owned(), c);
                    }
                    None => unread.push(format!("colors.{at}.{from}: `{s}` is not a colour")),
                }
            }
        }
    };
    take(
        sub("primary"),
        &[("background", "background"), ("foreground", "foreground")],
        "primary",
    );
    let names = [
        "black", "red", "green", "yellow", "blue", "magenta", "cyan", "white",
    ];
    let normal: Vec<(&str, String)> = names
        .iter()
        .enumerate()
        .map(|(i, n)| (*n, format!("color{i}")))
        .collect();
    let bright: Vec<(&str, String)> = names
        .iter()
        .enumerate()
        .map(|(i, n)| (*n, format!("color{}", i + 8)))
        .collect();
    let normal: Vec<(&str, &str)> = normal.iter().map(|(a, b)| (*a, b.as_str())).collect();
    let bright: Vec<(&str, &str)> = bright.iter().map(|(a, b)| (*a, b.as_str())).collect();
    take(sub("normal"), &normal, "normal");
    take(sub("bright"), &bright, "bright");
    take(
        sub("selection"),
        &[("background", "selection")],
        "selection",
    );
    take(sub("cursor"), &[("cursor", "cursor")], "cursor");
    let mode = if light {
        Variant::Light
    } else {
        inferred(&keys).unwrap_or(Variant::Dark)
    };
    let p = complete(FILE, Palette { mode, keys })?;
    Ok(Source {
        file: FILE,
        meta: Meta::default(),
        palettes: vec![p],
        sections: BTreeMap::new(),
        unread,
    })
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::panic)]
    use super::*;

    fn rgb(s: &str) -> Rgb {
        s.parse().unwrap_or(Rgb(1, 2, 3))
    }

    #[test]
    fn colours_in_every_form_the_themes_write() {
        assert_eq!(colour("#1a1b26"), Some(rgb("#1A1B26")));
        assert_eq!(colour("#1a1b26ee"), Some(rgb("#1A1B26")));
        assert_eq!(colour("#abc"), Some(rgb("#AABBCC")));
        assert_eq!(colour("rgb(61afef)"), Some(rgb("#61AFEF")));
        assert_eq!(colour("rgba(61afefff)"), Some(rgb("#61AFEF")));
        assert_eq!(colour("0x282c34"), Some(rgb("#282C34")));
        for bad in ["", "red", "#12345", "#ggg", "rgb(1,2,3)", "accent"] {
            assert_eq!(colour(bad), None, "{bad}");
        }
    }

    #[test]
    fn colors_toml_canonical_over_short_and_references_followed() {
        let s = read(
            "colors.toml",
            "bg = \"#000000\"\nbackground = \"#101010\"\nfg = \"#eeeeee\"\naccent = \"#ff0000\"\nblue = \"accent\"\nhyprland_active_border = \"rgba(ffffffee) 45deg\"\n",
            false,
        );
        let Ok(s) = s else {
            panic!("{s:?}");
        };
        let p = &s.palettes[0];
        assert_eq!(p.get("background"), Some(rgb("#101010")));
        assert_eq!(p.get("foreground"), Some(rgb("#EEEEEE")));
        assert_eq!(p.get("blue"), Some(rgb("#FF0000")));
        assert_eq!(p.mode, Variant::Dark);
        assert!(s.unread.is_empty(), "{:?}", s.unread);
    }

    #[test]
    fn the_marker_file_makes_a_palette_light() {
        let s = read(
            "colors.toml",
            "background = \"#101010\"\nforeground = \"#eeeeee\"\n",
            true,
        );
        assert_eq!(s.map(|s| s.palettes[0].mode).ok(), Some(Variant::Light));
    }

    #[test]
    fn a_palette_without_a_background_is_refused() {
        let e = read("colors.toml", "foreground = \"#eeeeee\"\n", false);
        assert!(
            matches!(e, Err(ImportError::MissingColour { ref key, .. }) if key == "background"),
            "{e:?}"
        );
    }

    #[test]
    fn theme_toml_gives_one_palette_per_mode_the_start_first() {
        let text = "[theme]\nname = \"Two\"\nmode = \"light\"\n\n[colors]\naccent = \"#7aa2f7\"\n\n[hyprland]\nrounding = 8\n\n[dark.colors]\nbackground = \"#1a1b26\"\nforeground = \"#a9b1d6\"\n\n[light.colors]\nbackground = \"#e1e2e7\"\nforeground = \"#3760bf\"\n\n[light.terminal]\nopacity = 0.98\n";
        let Ok(s) = read("theme.toml", text, false) else {
            panic!("does not read");
        };
        let modes: Vec<Variant> = s.palettes.iter().map(|p| p.mode).collect();
        assert_eq!(modes, [Variant::Light, Variant::Dark]);
        assert_eq!(s.palettes[1].get("accent"), Some(rgb("#7AA2F7")));
        assert_eq!(s.meta.name.as_deref(), Some("Two"));
        assert!(s.sections.contains_key("hyprland"));
        assert!(s.sections.contains_key("light.terminal"));
    }

    #[test]
    fn a_file_of_an_unknown_version_or_form_is_refused_whole() {
        for (file, text) in [
            (
                "theme.toml",
                "schema = 1\nname = \"x\"\n[seed]\nbase = \"#000000\"\n",
            ),
            (
                "theme.toml",
                "[theme]\nformat_version = 2\n[colors]\nbackground = \"#000000\"\nforeground = \"#ffffff\"\n",
            ),
            (
                "colors.toml",
                "schema_version = 5\nbackground = \"#000000\"\nforeground = \"#ffffff\"\n",
            ),
            (
                "theme.toml",
                "[theme]\nname = \"x\"\n[palette]\nbg = \"#000000\"\n",
            ),
        ] {
            let r = read(file, text, false);
            assert!(
                matches!(r, Err(ImportError::UnknownVersion { .. })),
                "{text}: {r:?}"
            );
        }
    }

    #[test]
    fn alacritty_toml_gives_its_colours_and_nothing_else() {
        let text = "[terminal.shell]\nprogram = \"/bin/evil\"\n[colors.primary]\nbackground = '#1a0d2e'\nforeground = '#d4a5ff'\n[colors.normal]\nblue = \"#8b9aff\"\n[colors.bright]\nblack = \"#543a6e\"\n";
        let Ok(s) = read("alacritty.toml", text, false) else {
            panic!("does not read");
        };
        let p = &s.palettes[0];
        assert_eq!(p.get("color4"), Some(rgb("#8B9AFF")));
        assert_eq!(p.get("color8"), Some(rgb("#543A6E")));
        assert!(s.sections.is_empty());
        assert!(!p.keys.contains_key("program"));
    }

    /// A canonical key naming another colour still wins over its short
    /// alias (review on #516).
    #[test]
    fn a_canonical_reference_wins_over_a_short_colour() {
        let s = read(
            "colors.toml",
            "bg = \"#000000\"\nbackground = \"red\"\nred = \"#112233\"\nforeground = \"#eeeeee\"\nfg = \"#111111\"\n",
            false,
        );
        let Ok(s) = s else {
            panic!("{s:?}");
        };
        let p = &s.palettes[0];
        assert_eq!(p.get("background"), Some(rgb("#112233")));
        assert_eq!(p.get("foreground"), Some(rgb("#EEEEEE")));
        assert!(s.unread.is_empty(), "{:?}", s.unread);
    }
}
