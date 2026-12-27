//! The Fonts room (ADR 0339): `simurvan font list` and `simurvan font set`.
//!
//! `list` reads fontconfig (`fc-list`) and offers only the families that
//! can write the whole interface: basic Latin, proportional (the code
//! font stays `JetBrains Mono`), no emoji, colour, symbol or icon font, and
//! an upright Regular and a Bold at normal width, so normal and strong
//! text both draw. One entry per family; a width or weight family of its
//! own (Display, Condensed, Light...) is a variant, not a choice. The font
//! in use always stays, marked when it would not have been offered.
//!
//! `set` keeps the choice in `~/.config/fontconfig/conf.d/60-simurvan-fonts.conf`,
//! the one file every program reads: the chosen interface font then
//! Vazirmatn (Persian) for sans-serif, the code font for monospace.

use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE};
use serde::Serialize;
use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

pub const DEFAULT_INTERFACE: &str = "Inter";
pub const DEFAULT_MONO: &str = "JetBrains Mono";
pub const PERSIAN: &str = "Vazirmatn";
const CONF_NAME: &str = "60-simurvan-fonts.conf";

/// What `fc-list` is asked for, one face a line.
const FC_FORMAT: &str = "%{family[0]}\t%{spacing}\t%{weight}\t%{width}\t%{slant}\t%{color}\n";

/// Words that make a family a width, weight or style cut of another.
const VARIANT_WORDS: [&str; 20] = [
    "display",
    "condensed",
    "cond",
    "narrow",
    "compressed",
    "extended",
    "light",
    "thin",
    "extralight",
    "demi",
    "semibold",
    "medium",
    "extrabold",
    "black",
    "heavy",
    "caps",
    "slanted",
    "unslanted",
    "italic",
    "oblique",
];
/// Words that make a family a symbol, icon or emoji font.
const SYMBOL_WORDS: [&str; 9] = [
    "symbol",
    "symbols",
    "emoji",
    "icons",
    "icon",
    "awesome",
    "dingbats",
    "math",
    "wingdings",
];

/// One face as fontconfig reports it.
#[derive(Debug, Clone, PartialEq)]
pub struct Face {
    pub family: String,
    /// 0 proportional, 90 dual, 100 mono, 110 charcell.
    pub spacing: u32,
    /// fontconfig weights, a single value or a variable font's range.
    pub weight: (f64, f64),
    pub width: (f64, f64),
    /// 0 roman, 100 italic, 110 oblique.
    pub slant: u32,
    pub color: bool,
}

/// One entry of `font list --json`.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Entry {
    pub family: String,
    /// Installed since the room last looked.
    pub fresh: bool,
    /// Whether it passes every rule (false only for the font in use).
    pub fits: bool,
}

#[derive(Debug, Serialize)]
struct Listing {
    fonts: Vec<Entry>,
    interface: String,
    mono: String,
}

fn range(s: &str) -> Option<(f64, f64)> {
    let s = s.trim();
    if let Some(inner) = s.strip_prefix('[').and_then(|r| r.strip_suffix(']')) {
        let mut it = inner.split_whitespace().map(str::parse::<f64>);
        let a = it.next()?.ok()?;
        let b = it.next()?.ok()?;
        return Some((a.min(b), a.max(b)));
    }
    let v = s.parse::<f64>().ok()?;
    Some((v, v))
}

/// Parse `fc-list --format FC_FORMAT`; a line that does not read is left out.
#[must_use]
pub fn parse_faces(text: &str) -> Vec<Face> {
    text.lines()
        .filter_map(|line| {
            let f: Vec<&str> = line.split('\t').collect();
            if f.len() < 6 || f[0].trim().is_empty() {
                return None;
            }
            Some(Face {
                family: f[0].trim().to_string(),
                spacing: f[1].trim().parse().unwrap_or(0),
                weight: range(f[2])?,
                width: range(f[3]).unwrap_or((100.0, 100.0)),
                slant: f[4].trim().parse().unwrap_or(0),
                color: f[5].trim().eq_ignore_ascii_case("true"),
            })
        })
        .collect()
}

fn words(family: &str) -> impl Iterator<Item = String> + '_ {
    family
        .split(|c: char| c.is_whitespace() || c == '-')
        .filter(|w| !w.is_empty())
        .map(str::to_ascii_lowercase)
}

/// A symbol, icon or emoji font, by its name.
#[must_use]
pub fn is_symbol_name(family: &str) -> bool {
    words(family).any(|w| SYMBOL_WORDS.contains(&w.as_str()))
}

/// A width, weight or style cut named as a family of its own.
#[must_use]
pub fn is_variant_name(family: &str) -> bool {
    words(family)
        .skip(1)
        .any(|w| VARIANT_WORDS.contains(&w.as_str()))
}

fn has(r: (f64, f64), v: f64) -> bool {
    r.0 <= v && v <= r.1
}

/// An upright face at normal width carrying weight `w`.
fn upright(faces: &[&Face], w: f64) -> bool {
    faces
        .iter()
        .any(|f| f.slant == 0 && has(f.width, 100.0) && has(f.weight, w))
}

/// Whether a family, all its faces given, can be the interface font.
/// The faces are those fontconfig says cover English (`:lang=en`).
#[must_use]
pub fn fits(family: &str, faces: &[&Face]) -> bool {
    if faces.is_empty() || is_symbol_name(family) || is_variant_name(family) {
        return false;
    }
    if faces.iter().any(|f| f.color || f.spacing >= 100) {
        return false;
    }
    upright(faces, 80.0) && (upright(faces, 200.0) || upright(faces, 180.0))
}

/// The families to offer, by name, deduplicated; `in_use` always stays.
#[must_use]
pub fn choose(faces: &[Face], in_use: &str, seen: Option<&BTreeSet<String>>) -> Vec<Entry> {
    let mut by: BTreeMap<String, Vec<&Face>> = BTreeMap::new();
    for f in faces {
        by.entry(f.family.clone()).or_default().push(f);
    }
    let mut out: Vec<Entry> = by
        .iter()
        .filter(|(name, fs)| fits(name, fs))
        .map(|(name, _)| Entry {
            family: name.clone(),
            fresh: false,
            fits: true,
        })
        .collect();
    if !in_use.is_empty() && !out.iter().any(|e| e.family == in_use) {
        out.push(Entry {
            family: in_use.to_string(),
            fresh: false,
            fits: false,
        });
    }
    for e in &mut out {
        e.fresh = seen.is_some_and(|s| !s.contains(&e.family));
    }
    out.sort_by(|a, b| {
        a.family
            .to_lowercase()
            .cmp(&b.family.to_lowercase())
            .then(a.family.cmp(&b.family))
    });
    out.dedup_by(|a, b| a.family == b.family);
    out
}

#[must_use]
pub fn xml_escape(s: &str) -> String {
    let mut o = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => o.push_str("&amp;"),
            '<' => o.push_str("&lt;"),
            '>' => o.push_str("&gt;"),
            '"' => o.push_str("&quot;"),
            '\'' => o.push_str("&apos;"),
            _ => o.push(c),
        }
    }
    o
}

fn xml_unescape(s: &str) -> String {
    s.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
        .replace("&amp;", "&")
}

/// The fontconfig file for this choice.
#[must_use]
pub fn render_conf(interface: &str, mono: &str) -> String {
    let i = xml_escape(interface);
    let m = xml_escape(mono);
    let p = PERSIAN;
    format!(
        "<?xml version=\"1.0\"?>\n<!DOCTYPE fontconfig SYSTEM \"urn:fontconfig:fonts.dtd\">\n\
<!-- Simurvan's fonts (ADR 0339), written by the Fonts room; change them there. -->\n\
<fontconfig>\n  <alias>\n    <family>sans-serif</family>\n    <prefer>\n      <family>{i}</family>\n      <family>{p}</family>\n    </prefer>\n  </alias>\n\
  <alias>\n    <family>monospace</family>\n    <prefer>\n      <family>{m}</family>\n      <family>{p}</family>\n    </prefer>\n  </alias>\n</fontconfig>\n"
    )
}

/// The first preferred family for `generic` in a file this room wrote.
#[must_use]
pub fn read_choice(conf: &str, generic: &str) -> Option<String> {
    let at = conf.find(&format!("<family>{generic}</family>"))?;
    let rest = &conf[at..];
    let prefer = rest.find("<prefer>")?;
    let rest = &rest[prefer..];
    let open = rest.find("<family>")? + "<family>".len();
    let close = rest[open..].find("</family>")?;
    let v = xml_unescape(rest[open..open + close].trim());
    (!v.is_empty()).then_some(v)
}

/// Write `text` to `path` through a temporary file in the same folder.
pub fn write_atomic(path: &Path, text: &str) -> std::io::Result<()> {
    let dir = path.parent().unwrap_or_else(|| Path::new("."));
    std::fs::create_dir_all(dir)?;
    let name = path
        .file_name()
        .map_or_else(|| "simurvan".into(), |n| n.to_string_lossy().into_owned());
    let tmp = dir.join(format!(".{name}.{}.tmp", std::process::id()));
    std::fs::write(&tmp, text)?;
    std::fs::rename(&tmp, path).inspect_err(|_| {
        let _ = std::fs::remove_file(&tmp);
    })
}

fn base(var: &str, fallback: &str) -> Option<PathBuf> {
    std::env::var_os(var)
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(fallback)))
}

/// `$XDG_CONFIG_HOME/fontconfig/conf.d/60-simurvan-fonts.conf`.
#[must_use]
pub fn conf_path() -> Option<PathBuf> {
    base("XDG_CONFIG_HOME", ".config").map(|b| b.join("fontconfig").join("conf.d").join(CONF_NAME))
}

/// `$XDG_STATE_HOME/simurvan/fonts-seen`.
#[must_use]
pub fn seen_path() -> Option<PathBuf> {
    base("XDG_STATE_HOME", ".local/state").map(|b| b.join("simurvan").join("fonts-seen"))
}

/// The interface and code fonts now: the room's file, else the defaults.
#[must_use]
pub fn current() -> (String, String) {
    current_in(conf_path().as_deref())
}

/// `simurvan font current [--json]`: the fonts in use, reading only the
/// room's file, so the shell can show them at its start without listing
/// every font or marking any as seen (review on #401).
pub fn current_cmd(json: bool) -> ExitCode {
    let (interface, mono) = current();
    let text = if json {
        serde_json::json!({ "interface": interface, "mono": mono }).to_string()
    } else {
        format!("interface: {interface}\nmono: {mono}")
    };
    match crate::emit(&text) {
        Ok(()) => ExitCode::SUCCESS,
        Err(c) => c,
    }
}

fn current_in(path: Option<&Path>) -> (String, String) {
    choice_of(
        &path
            .and_then(|p| std::fs::read_to_string(p).ok())
            .unwrap_or_default(),
    )
}

fn choice_of(conf: &str) -> (String, String) {
    (
        read_choice(conf, "sans-serif").unwrap_or_else(|| DEFAULT_INTERFACE.into()),
        read_choice(conf, "monospace").unwrap_or_else(|| DEFAULT_MONO.into()),
    )
}

/// The choice kept in `path` for a write: the defaults only when there is
/// no file; a file that cannot be read stops the write, so a choice is
/// never lost to a default (review on #401).
fn current_for_write(path: &Path) -> std::io::Result<(String, String)> {
    match std::fs::read_to_string(path) {
        Ok(conf) => Ok(choice_of(&conf)),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(choice_of("")),
        Err(e) => Err(e),
    }
}

fn fc_faces(pattern: &str) -> Result<Vec<Face>, String> {
    let out = Command::new("fc-list")
        .args([pattern, "--format", FC_FORMAT])
        .output()
        .map_err(|e| format!("could not run fc-list: {e}"))?;
    if !out.status.success() {
        return Err("fc-list failed".into());
    }
    Ok(parse_faces(&String::from_utf8_lossy(&out.stdout)))
}

fn installed(family: &str) -> Result<bool, String> {
    let all = fc_faces(":")?;
    Ok(all.iter().any(|f| f.family == family))
}

/// `simurvan font list [--json]`.
pub fn list(json: bool) -> ExitCode {
    let faces = match fc_faces(":lang=en") {
        Ok(f) => f,
        Err(e) => {
            eprintln!("error: {e}");
            return ExitCode::from(EXIT_FAILED);
        }
    };
    let (interface, mono) = current();
    let seen_file = seen_path();
    let seen: Option<BTreeSet<String>> = seen_file
        .as_ref()
        .and_then(|p| std::fs::read_to_string(p).ok())
        .map(|t| {
            t.lines()
                .map(str::to_string)
                .filter(|l| !l.is_empty())
                .collect()
        });
    let fonts = choose(&faces, &interface, seen.as_ref());
    if let Some(p) = &seen_file {
        let mut all: BTreeSet<String> = seen.unwrap_or_default();
        all.extend(fonts.iter().map(|e| e.family.clone()));
        let text: String = all.iter().fold(String::new(), |mut t, f| {
            t.push_str(f);
            t.push('\n');
            t
        });
        if let Err(e) = write_atomic(p, &text) {
            eprintln!(
                "warning: could not keep the fonts seen in {}: {e}",
                p.display()
            );
        }
    }
    let text = if json {
        let l = Listing {
            fonts,
            interface,
            mono,
        };
        serde_json::to_string(&l).unwrap_or_else(|_| "{}".into())
    } else {
        fonts
            .iter()
            .map(|e| {
                let mark = if e.family == interface { "* " } else { "  " };
                format!("{mark}{}", e.family)
            })
            .collect::<Vec<_>>()
            .join("\n")
    };
    match crate::emit(&text) {
        Ok(()) => ExitCode::SUCCESS,
        Err(c) => c,
    }
}

/// `simurvan font set --interface F` / `--mono F`.
pub fn set(interface: Option<&str>, mono: Option<&str>) -> ExitCode {
    set_at(conf_path(), interface, mono)
}

fn set_at(path: Option<PathBuf>, interface: Option<&str>, mono: Option<&str>) -> ExitCode {
    if interface.is_none() && mono.is_none() {
        eprintln!("error: give --interface FAMILY or --mono FAMILY");
        return ExitCode::from(EXIT_USAGE);
    }
    for f in [interface, mono].into_iter().flatten() {
        match installed(f) {
            Ok(true) => {}
            Ok(false) => {
                eprintln!("error: {f} is not installed");
                return ExitCode::from(EXIT_USAGE);
            }
            Err(e) => {
                eprintln!("error: {e}");
                return ExitCode::from(EXIT_FAILED);
            }
        }
    }
    let Some(path) = path else {
        eprintln!("error: no HOME or XDG_CONFIG_HOME to keep the fonts in");
        return ExitCode::from(EXIT_IO);
    };
    let (cur_i, cur_m) = match current_for_write(&path) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("error: could not read {}: {e}", path.display());
            return ExitCode::from(EXIT_IO);
        }
    };
    let text = render_conf(interface.unwrap_or(&cur_i), mono.unwrap_or(&cur_m));
    if let Err(e) = write_atomic(&path, &text) {
        eprintln!("error: could not write {}: {e}", path.display());
        return ExitCode::from(EXIT_IO);
    }
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::unwrap_used,
        reason = "a test fails loudly on a broken fixture"
    )]
    use super::*;

    const SAMPLE: &str = "Inter\t\t80\t100\t0\tFalse\n\
Inter\t\t200\t100\t0\tFalse\n\
Inter\t\t80\t100\t100\tFalse\n\
Inter Display\t\t80\t100\t0\tFalse\n\
Inter Display\t\t200\t100\t0\tFalse\n\
DejaVu Sans Mono\t100\t80\t100\t0\tFalse\n\
DejaVu Sans Mono\t100\t200\t100\t0\tFalse\n\
Noto Color Emoji\t\t80\t100\t0\tTrue\n\
Standard Symbols PS\t\t80\t100\t0\tFalse\n\
Standard Symbols PS\t\t200\t100\t0\tFalse\n\
Latin Modern Math\t\t80\t100\t0\tFalse\n\
Light Only\t\t50\t100\t0\tFalse\n\
Narrow Sans\t\t80\t75\t0\tFalse\n\
Narrow Sans\t\t200\t75\t0\tFalse\n\
No Bold\t\t80\t100\t0\tFalse\n\
Italic Only\t\t80\t100\t100\tFalse\n\
Italic Only\t\t200\t100\t100\tFalse\n\
Roboto Flex\t\t[0 210]\t[25 151]\t0\tFalse\n\
DejaVu Sans\t\t80\t100\t0\tFalse\n\
DejaVu Sans\t\t200\t100\t0\tFalse\n\
DejaVu Sans\t\t200\t100\t0\tFalse\n\
broken line\n";

    fn names(e: &[Entry]) -> Vec<&str> {
        e.iter().map(|x| x.family.as_str()).collect()
    }

    #[test]
    fn parses_faces_and_ranges() {
        let f = parse_faces(SAMPLE);
        assert_eq!(f.len(), 21, "the broken line is left out");
        assert_eq!(f[0].weight, (80.0, 80.0));
        assert_eq!(f[5].spacing, 100);
        assert!(f[7].color);
        let flex = f.iter().find(|x| x.family == "Roboto Flex").unwrap();
        assert_eq!(flex.weight, (0.0, 210.0));
        assert_eq!(flex.width, (25.0, 151.0));
    }

    #[test]
    fn offers_only_fonts_that_write_the_interface() {
        let faces = parse_faces(SAMPLE);
        let got = choose(&faces, "Inter", None);
        assert_eq!(names(&got), ["DejaVu Sans", "Inter", "Roboto Flex"]);
        assert!(got.iter().all(|e| e.fits && !e.fresh));
    }

    #[test]
    fn monospace_is_not_offered() {
        let faces = parse_faces(SAMPLE);
        let fs: Vec<&Face> = faces
            .iter()
            .filter(|f| f.family == "DejaVu Sans Mono")
            .collect();
        assert!(!fits("DejaVu Sans Mono", &fs));
    }

    #[test]
    fn colour_symbol_icon_and_emoji_fonts_are_not_offered() {
        for n in [
            "Noto Color Emoji",
            "Standard Symbols PS",
            "Latin Modern Math",
            "Font Awesome 6 Free",
            "Material Icons",
            "Dingbats",
        ] {
            let f = Face {
                family: n.into(),
                spacing: 0,
                weight: (80.0, 210.0),
                width: (100.0, 100.0),
                slant: 0,
                color: false,
            };
            assert!(!fits(n, &[&f, &f]), "{n}");
        }
        let colour = Face {
            family: "Plain".into(),
            spacing: 0,
            weight: (80.0, 210.0),
            width: (100.0, 100.0),
            slant: 0,
            color: true,
        };
        assert!(!fits("Plain", &[&colour]), "a colour font");
    }

    #[test]
    fn needs_an_upright_regular_and_bold_at_normal_width() {
        let faces = parse_faces(SAMPLE);
        for n in ["Light Only", "Narrow Sans", "No Bold", "Italic Only"] {
            let fs: Vec<&Face> = faces.iter().filter(|f| f.family == n).collect();
            assert!(!fits(n, &fs), "{n}");
        }
    }

    #[test]
    fn one_entry_per_family_and_no_cut_as_its_own_family() {
        let faces = parse_faces(SAMPLE);
        let got = choose(&faces, "Inter", None);
        assert_eq!(got.iter().filter(|e| e.family == "DejaVu Sans").count(), 1);
        assert!(!names(&got).contains(&"Inter Display"));
        assert!(is_variant_name("Noto Sans Display"));
        assert!(is_variant_name("Nimbus Sans Narrow"));
        assert!(
            !is_variant_name("Display"),
            "a one-word family is its own name"
        );
        assert!(!is_variant_name("Noto Sans"));
    }

    #[test]
    fn the_font_in_use_stays_marked() {
        let faces = parse_faces(SAMPLE);
        let got = choose(&faces, "Inter Display", None);
        let e = got.iter().find(|e| e.family == "Inter Display").unwrap();
        assert!(!e.fits, "kept, marked as not offered");
        let got = choose(&faces, "Inter", None);
        assert_eq!(got.iter().filter(|e| e.family == "Inter").count(), 1);
    }

    #[test]
    fn fresh_is_what_was_not_seen() {
        let faces = parse_faces(SAMPLE);
        let seen: BTreeSet<String> = ["Inter".to_string()].into();
        let got = choose(&faces, "Inter", Some(&seen));
        assert!(!got.iter().find(|e| e.family == "Inter").unwrap().fresh);
        assert!(
            got.iter()
                .find(|e| e.family == "DejaVu Sans")
                .unwrap()
                .fresh
        );
        assert!(
            choose(&faces, "Inter", None).iter().all(|e| !e.fresh),
            "the first look marks nothing new"
        );
    }

    #[test]
    fn escapes_and_reads_back() {
        assert_eq!(
            xml_escape("A&B <C> \"d\" 'e'"),
            "A&amp;B &lt;C&gt; &quot;d&quot; &apos;e&apos;"
        );
        let c = render_conf("Tom & Jerry <Sans>", "JetBrains Mono");
        assert!(c.contains("<family>Tom &amp; Jerry &lt;Sans&gt;</family>"));
        assert!(c.contains("<family>Vazirmatn</family>"));
        assert_eq!(
            read_choice(&c, "sans-serif").as_deref(),
            Some("Tom & Jerry <Sans>")
        );
        assert_eq!(
            read_choice(&c, "monospace").as_deref(),
            Some("JetBrains Mono")
        );
        assert_eq!(read_choice("", "sans-serif"), None);
    }

    #[test]
    fn writes_atomically_leaving_no_temp() {
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join("fontconfig/conf.d").join(CONF_NAME);
        write_atomic(&p, "one").unwrap();
        write_atomic(&p, "two").unwrap();
        assert_eq!(std::fs::read_to_string(&p).unwrap(), "two");
        let left: Vec<_> = std::fs::read_dir(p.parent().unwrap()).unwrap().collect();
        assert_eq!(left.len(), 1, "only the file itself");
    }

    #[test]
    fn set_refuses_a_family_not_installed() {
        if Command::new("fc-list").arg("--version").output().is_err() {
            return;
        }
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join("fontconfig/conf.d").join(CONF_NAME);
        let code = set_at(Some(p.clone()), Some("No Such Family Simurvan 0339"), None);
        assert_eq!(code, ExitCode::from(EXIT_USAGE));
        assert!(!p.exists(), "nothing written");
    }

    #[test]
    fn set_keeps_the_other_kind() {
        let Ok(faces) = fc_faces(":") else { return };
        let Some(real) = faces.first().map(|f| f.family.clone()) else {
            return;
        };
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join("fontconfig/conf.d").join(CONF_NAME);
        write_atomic(&p, &render_conf("Inter", "Old Mono")).unwrap();
        assert_eq!(
            set_at(Some(p.clone()), Some(&real), None),
            ExitCode::SUCCESS
        );
        assert_eq!(current_in(Some(&p)), (real, "Old Mono".to_string()));
    }

    #[test]
    fn a_write_keeps_the_defaults_only_for_a_missing_file_and_stops_on_an_unreadable_one() {
        let dir = tempfile::tempdir().unwrap();
        let missing = dir.path().join("none.conf");
        assert_eq!(
            current_for_write(&missing).unwrap(),
            (DEFAULT_INTERFACE.to_string(), DEFAULT_MONO.to_string())
        );
        let kept = dir.path().join("kept.conf");
        write_atomic(&kept, &render_conf("Utopia", "Old Mono")).unwrap();
        assert_eq!(
            current_for_write(&kept).unwrap(),
            ("Utopia".to_string(), "Old Mono".to_string())
        );
        // A folder where the file should be cannot be read as one: the
        // write stops rather than forget the code font.
        let folder = dir.path().join("folder.conf");
        std::fs::create_dir(&folder).unwrap();
        assert!(current_for_write(&folder).is_err());
    }
}
