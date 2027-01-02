//! Themes from another desktop's catalog, imported (ADR 0420).
//!
//! An import layer, not a second format: a catalog theme is read (its
//! palette file, [`palette`]), made into a plain Simurvan `theme.toml`
//! ([`adapt`]), and installed as a folder of one's own with only the files
//! a theme is made of ([`plan`]). From then on it is a Simurvan theme like
//! any other: grown in OKLCH, checked for contrast and worn lifted where it
//! does not read (ADR 0399), listed in the switcher in a section of its
//! own under [`source::LABEL`]. Simurvan's own themes stay first and the
//! default; an imported theme never takes a shipped theme's name.
//!
//! Everything here is pure: the CLI fetches, writes and asks.

pub mod adapt;
pub mod brand;
pub mod catalog;
pub mod palette;
pub mod plan;
pub mod source;

use crate::{Theme, Variant};
use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::path::Path;

/// The folder inside an imported theme that says it was imported: its
/// origin (the catalog entry and the commit), the original palette file and
/// the import report. Hidden, so nothing that lists a theme's files sees it.
pub const ORIGIN_DIR: &str = ".import";
/// The origin file in [`ORIGIN_DIR`].
pub const ORIGIN_FILE: &str = "origin.toml";
/// The report in [`ORIGIN_DIR`].
pub const REPORT_FILE: &str = "report.txt";

/// Where an imported theme came from: `.import/origin.toml` in its folder.
/// It is what makes a theme of one's own an imported one (listed in its
/// own section, updated by `theme update`), and what proves it unchanged:
/// the SHA-256 of every file the import wrote.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Origin {
    /// Its name in the catalog.
    pub slug: String,
    /// `https://github.com/<owner>/<repo>`.
    pub repo: String,
    /// The commit it was installed from.
    pub commit: String,
    pub title: Option<String>,
    pub author: Option<String>,
    pub author_url: Option<String>,
    /// As the repository states it; `None` when it states none.
    pub license: Option<String>,
    /// The palette file it was read from.
    pub palette: String,
    /// Each file the import wrote, relative, with its SHA-256.
    pub files: BTreeMap<String, String>,
}

impl Origin {
    /// The origin file's text.
    ///
    /// # Errors
    /// It cannot be written as TOML (never, for what the import holds).
    pub fn to_toml(&self) -> Result<String, String> {
        toml::to_string(self).map_err(|e| e.to_string())
    }

    /// An origin file's text, read.
    ///
    /// # Errors
    /// It is not an origin file.
    pub fn from_toml(text: &str) -> Result<Self, String> {
        let o: Self = toml::from_str(text).map_err(|e| e.message().to_owned())?;
        // The repository is kept for credit only; `theme update` fetches
        // from the catalog's entry, never from this file.
        if !catalog::commit_ok(&o.commit) || !catalog::slug_ok(&o.slug) {
            return Err("not a commit and name the import writes".into());
        }
        Ok(o)
    }
}

/// The origin of the theme in `folder`, when it was imported: its
/// `.import/origin.toml`, a regular file that reads. A folder without one
/// is a theme of one's own, never replaced by `theme update`.
pub fn origin_of(folder: &Path) -> Option<Origin> {
    let file = folder.join(ORIGIN_DIR).join(ORIGIN_FILE);
    let meta = std::fs::symlink_metadata(&file).ok()?;
    if !meta.is_file() || meta.len() > 256 * 1024 {
        return None;
    }
    Origin::from_toml(&std::fs::read_to_string(&file).ok()?).ok()
}

/// Why a theme cannot be imported.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum ImportError {
    /// The theme has no `theme.toml`, `colors.toml` or `alacritty.toml`.
    #[error("the theme has no palette (theme.toml, colors.toml or alacritty.toml)")]
    NoPalette,
    /// Its palette file does not read.
    #[error("{file}: {why}")]
    Palette { file: String, why: String },
    /// Its palette lacks a colour everything else is read against.
    #[error("{file}: no {key} colour")]
    MissingColour { file: String, key: String },
    /// A path in it is not one a theme may hold.
    #[error("{path}: {why}")]
    Unsafe { path: String, why: String },
    /// It would download more than a theme may.
    #[error("the theme would download {bytes} bytes, more than the {max} a theme may")]
    TooLarge { bytes: u64, max: u64 },
    /// A file says it is of a version or form this reader does not know:
    /// refused whole, never half imported.
    #[error("{what}: version {version} is not one this Simurvan reads")]
    UnknownVersion { what: String, version: String },
    /// Its colours cannot be made to read, even lifted with only its seeds
    /// written and every other colour grown: refused, never worn unreadable.
    #[error("{name}: its colours cannot be made to read ({worst})")]
    Unreadable { name: String, worst: String },
    /// Nothing of a Simurvan name is left of its catalog name.
    #[error("`{slug}` gives no theme name")]
    Name { slug: String },
}

/// How an imported theme reads, by Simurvan's one rule (4.5:1 for every
/// word, docs/THEME-SPEC.md), as it is worn.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Contrast {
    /// Every pair reads as the theme wrote it.
    Reads,
    /// Some pairs did not read; the theme is worn lifted, in lightness only,
    /// and every pair then reads (ADR 0399). The worst pair before, said.
    Lifted { worst: String },
    /// Even lifted, some pair does not read (never expected): said, still
    /// worn, as any theme of one's own.
    Short { worst: String },
}

impl Contrast {
    /// One word for the report and the tally.
    pub fn word(&self) -> &'static str {
        match self {
            Self::Reads => "reads",
            Self::Lifted { .. } => "lifted",
            Self::Short { .. } => "short",
        }
    }
}

/// The contrast of a `theme.toml` made by [`adapt::adapt`].
///
/// # Errors
/// The text does not read as a theme (a bug in the adapter: every output
/// is tested to read).
pub fn contrast(theme_toml: &str) -> Result<Contrast, String> {
    let mut t: Theme = crate::spec::parse(theme_toml)?;
    // The same measure the desktop wears a theme by (ADR 0399): a theme
    // with no failing pair is worn as written; one with some is worn
    // lifted ([`Theme::lift_unreadable`]), its worst pair said.
    if !crate::readability::any_failing(&t) {
        return Ok(Contrast::Reads);
    }
    let worst = crate::readability::notice(&t).unwrap_or_default();
    t.lift_unreadable();
    Ok(if crate::readability::any_failing(&t) {
        Contrast::Short { worst }
    } else {
        Contrast::Lifted { worst }
    })
}

/// One converted mode of an imported theme, with what the check found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Converted {
    pub adapted: adapt::Adapted,
    pub contrast: Contrast,
}

/// The catalog's words about a theme, as the caller has them.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct About {
    pub slug: String,
    pub title: Option<String>,
    pub description: Option<String>,
    pub author: Option<String>,
    /// The line saying where it came from, written atop its `theme.toml`.
    pub origin: String,
}

/// Every mode of palette `src` as a Simurvan theme: the one to start in
/// named for the slug, a second mode named `<slug>-light` or `<slug>-dark`.
/// `taken` says a name a shipped theme has.
///
/// # Errors
/// No name can be made ([`adapt::local_name`]), an output does not read
/// as a theme, or its colours cannot be made to read even with only its
/// seeds written ([`ImportError::Unreadable`]).
pub fn convert(
    about: &About,
    src: &palette::Source,
    taken: &dyn Fn(&str) -> bool,
) -> Result<Vec<Converted>, ImportError> {
    let mut out: Vec<Converted> = Vec::new();
    for (i, p) in src.palettes.iter().enumerate() {
        // A name this conversion gave already is taken too, so two modes
        // never share a folder (review on #516).
        let given = |n: &str| taken(n) || out.iter().any(|c| c.adapted.name == n);
        let name = adapt::local_name(&about.slug, (i > 0).then_some(p.mode), &given)?;
        // The theme's own title; without one, Simurvan's default (the
        // name's words with capitals, docs/THEME-SPEC.md).
        let title = about.title.clone().or_else(|| src.meta.name.clone());
        let title = match (title, i > 0) {
            (Some(t), true) => Some(format!(
                "{t} {}",
                match p.mode {
                    Variant::Light => "Light",
                    Variant::Dark => "Dark",
                }
            )),
            (t, _) => t,
        };
        let description = about
            .description
            .clone()
            .or_else(|| src.meta.description.clone());
        let mut with_author = src.clone();
        if with_author.meta.author.is_none() {
            with_author.meta.author.clone_from(&about.author);
        }
        // Written as given first; a colour that cannot be made to read,
        // even lifted, is grown instead, a step at a time, so no imported
        // theme is worn unreadable.
        let mut written = adapt::Written::All;
        let (adapted, contrast) = loop {
            let adapted = adapt::adapt(
                &name,
                title.as_deref(),
                description.as_deref(),
                &with_author,
                p,
                &about.origin,
                written,
            );
            let contrast = contrast(&adapted.theme_toml).map_err(|why| ImportError::Palette {
                file: src.file.to_owned(),
                why,
            })?;
            match (contrast, written.less()) {
                (Contrast::Short { .. }, Some(less)) => written = less,
                // Even with only its seeds written it does not read:
                // refused, never imported unreadable (review on #516).
                (Contrast::Short { worst }, None) => {
                    return Err(ImportError::Unreadable {
                        name: name.clone(),
                        worst,
                    });
                }
                (contrast, _) => break (adapted, contrast),
            }
        };
        out.push(Converted { adapted, contrast });
    }
    Ok(out)
}

/// The import report of one theme: what was kept and how, what was left
/// out and why, and how it reads. Plain text, saved in the theme's
/// [`ORIGIN_DIR`] and printed by `simurvan theme install`.
pub fn report(c: &Converted, plan: &plan::Plan) -> String {
    let mut s = String::new();
    let a = &c.adapted;
    let _ = writeln!(
        s,
        "{} ({})",
        a.name,
        match a.mode {
            Variant::Dark => "dark",
            Variant::Light => "light",
        }
    );
    let _ = writeln!(s, "\nKept:");
    for n in a.notes.iter().filter(|n| n.kept) {
        let _ = writeln!(s, "  {}: {}", n.what, n.how);
    }
    if let Some(list) = plan.takes.get(&a.mode) {
        for t in list {
            let _ = writeln!(s, "  {}: {}", t.src, t.dst);
        }
    }
    let left: Vec<String> = a
        .notes
        .iter()
        .filter(|n| !n.kept)
        .map(|n| format!("  {}: {}", n.what, n.how))
        .chain(plan.left_out.iter().map(|(p, why)| format!("  {p}: {why}")))
        .chain(
            plan.exec_dropped
                .iter()
                .map(|p| format!("  {p}: its executable bit (written 0644)")),
        )
        .collect();
    if !left.is_empty() {
        let _ = writeln!(s, "\nLeft out:");
        for l in left {
            let _ = writeln!(s, "{l}");
        }
    }
    let _ = writeln!(s, "\nReadability:");
    match &c.contrast {
        Contrast::Reads => {
            let _ = writeln!(s, "  every pair reads at 4.5:1 as written");
        }
        Contrast::Lifted { worst } => {
            let _ = writeln!(
                s,
                "  worn lifted in lightness so every pair reads; before, {worst}"
            );
        }
        Contrast::Short { worst } => {
            let _ = writeln!(s, "  some pairs do not read even lifted: {worst}");
        }
    }
    s
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::panic)]
    use super::*;

    #[test]
    fn a_two_mode_theme_becomes_two_themes_named_for_it() {
        let src = palette::read(
            "theme.toml",
            "[theme]\nmode = \"dark\"\n[dark.colors]\nbackground = \"#1a1b26\"\nforeground = \"#c0caf5\"\naccent = \"#7aa2f7\"\n[light.colors]\nbackground = \"#e1e2e7\"\nforeground = \"#3760bf\"\naccent = \"#2e7de9\"\n",
            false,
        )
        .unwrap();
        let about = About {
            slug: "night-city".into(),
            title: Some("Night City".into()),
            origin: "test".into(),
            ..About::default()
        };
        let out = convert(&about, &src, &|_| false).unwrap();
        let names: Vec<&str> = out.iter().map(|c| c.adapted.name.as_str()).collect();
        assert_eq!(names, ["night-city", "night-city-light"]);
        assert!(
            out[1]
                .adapted
                .theme_toml
                .contains("display_name = \"Night City Light\"")
        );
        assert!(out[1].adapted.theme_toml.contains("variant = \"light\""));
    }

    #[test]
    fn a_theme_that_does_not_read_is_lifted_and_said() {
        let src = palette::read(
            "colors.toml",
            "background = \"#101010\"\nforeground = \"#C0C0C0\"\naccent = \"#3A3A7A\"\nred = \"#602020\"\n",
            false,
        )
        .unwrap();
        let about = About {
            slug: "dim".into(),
            origin: "test".into(),
            ..About::default()
        };
        let c = &convert(&about, &src, &|_| false).unwrap()[0];
        assert!(
            matches!(c.contrast, Contrast::Lifted { .. }),
            "{:?}",
            c.contrast
        );
        let plan = plan::plan(
            &[plan::Entry {
                path: "colors.toml".into(),
                size: 1,
                kind: plan::Kind::File { exec: true },
            }],
            &[Variant::Dark],
        )
        .unwrap();
        let r = report(c, &plan);
        assert!(r.contains("worn lifted"), "{r}");
        assert!(r.contains("colors.toml: its executable bit"), "{r}");
    }

    /// A palette whose colours cannot be made to read even with only its
    /// seeds written is refused, never imported unreadable (review on #516).
    #[test]
    fn a_palette_that_cannot_read_even_grown_is_refused() {
        let src = palette::read(
            "colors.toml",
            "background = \"#707070\"\nforeground = \"#ffffff\"\naccent = \"#808080\"\n",
            false,
        )
        .unwrap();
        let about = About {
            slug: "mid-grey".into(),
            origin: "test".into(),
            ..About::default()
        };
        let got = convert(&about, &src, &|_| false);
        assert!(
            matches!(got, Err(ImportError::Unreadable { ref name, .. }) if name == "mid-grey"),
            "{got:?}"
        );
    }

    /// A slug whose first mode's name already ends as the second mode's
    /// would gives two names, never one folder for both (review on #516).
    #[test]
    fn two_modes_never_share_a_name() {
        let src = palette::read(
            "theme.toml",
            "[theme]\nmode = \"dark\"\n[dark.colors]\nbackground = \"#1a1b26\"\nforeground = \"#c0caf5\"\naccent = \"#7aa2f7\"\n[light.colors]\nbackground = \"#e1e2e7\"\nforeground = \"#3760bf\"\naccent = \"#2e7de9\"\n",
            false,
        )
        .unwrap();
        let about = About {
            slug: format!("{}-light", "a".repeat(26)),
            origin: "test".into(),
            ..About::default()
        };
        let out = convert(&about, &src, &|_| false).unwrap();
        let names: Vec<&str> = out.iter().map(|c| c.adapted.name.as_str()).collect();
        assert_eq!(names.len(), 2);
        assert_ne!(names[0], names[1], "{names:?}");
    }
}
