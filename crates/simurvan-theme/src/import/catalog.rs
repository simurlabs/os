//! The catalog, read (ADR 0420): its themes as entries, searched,
//! filtered and sorted, each with how it will read once imported.
//!
//! The catalog is one JSON file (`catalog.json` under
//! [`super::source::catalog_base`]): every theme's name, artist, tags,
//! palette, preview addresses, the repository and the commit the catalog
//! checked. An entry that is not as it must be (a slug or commit of the
//! wrong form, a repository not on GitHub over https) is left out, never
//! half used. What an entry will look like in Simurvan, and whether it
//! reads, is known from its palette alone, before anything is installed:
//! the same [`super::convert`] the install runs.

use super::palette::{Palette, Source, colour};
use super::{About, Contrast, ImportError};
use crate::{Rgb, Variant};
use serde_json::Value;
use std::collections::BTreeMap;

/// One theme in the catalog.
#[derive(Debug, Clone, PartialEq)]
pub struct Entry {
    /// Its name in the catalog, the name it is installed by.
    pub slug: String,
    pub title: String,
    pub artist: String,
    /// The artist's own page, when the catalog gives one on GitHub.
    pub artist_url: Option<String>,
    pub description: Option<String>,
    pub mode: Variant,
    pub hue: String,
    pub tags: Vec<String>,
    pub stars: u64,
    /// When it was listed, `YYYY-MM-DD`.
    pub added: String,
    /// `https://github.com/<owner>/<repo>`.
    pub repo: String,
    /// The commit the catalog checked, 40 hex digits.
    pub commit: String,
    pub license: Option<String>,
    /// How many pictures and what they weigh, as the catalog says.
    pub pictures: u64,
    /// How many of them are JPEG, PNG or WebP, the pictures an import takes
    /// as they are (ADR 0421; the rest are left out, never converted);
    /// `None` when the catalog does not list the files.
    pub still_pictures: Option<u64>,
    pub bytes: u64,
    pub has_film: bool,
    pub supertheme: bool,
    /// The 480 px and 1200 px previews.
    pub thumb: Option<String>,
    pub preview: Option<String>,
    pub palette: Palette,
}

/// How the catalog is sorted.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Sort {
    /// Most stars first.
    Stars,
    /// Newest listed first.
    Newest,
    /// By name.
    Name,
}

impl Sort {
    /// `stars`, `newest` or `name`.
    pub fn from_word(w: &str) -> Option<Self> {
        match w {
            "stars" => Some(Self::Stars),
            "newest" => Some(Self::Newest),
            "name" => Some(Self::Name),
            _ => None,
        }
    }
}

/// The catalog's parts that are not themes, kept for what they say.
#[derive(Debug, Clone, PartialEq)]
pub struct Catalog {
    pub entries: Vec<Entry>,
    /// How many entries were left out for not being as they must be.
    pub left_out: usize,
}

/// A slug as the catalog and its own client take one.
pub fn slug_ok(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 64
        && s.starts_with(|c: char| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_')
        && s.chars().all(|c| {
            c.is_ascii_lowercase() || c.is_ascii_digit() || matches!(c, '.' | '_' | '+' | '-')
        })
}

/// A commit id: 40 lowercase hex digits.
pub fn commit_ok(s: &str) -> bool {
    s.len() == 40
        && s.chars()
            .all(|c| c.is_ascii_digit() || ('a'..='f').contains(&c))
}

/// A repository the import fetches from: `https://github.com/<owner>/<repo>`
/// with plain parts, so nothing in it reads as a git option or another
/// transport.
pub fn repo_ok(s: &str) -> bool {
    let Some(rest) = s.strip_prefix("https://github.com/") else {
        return false;
    };
    let parts: Vec<&str> = rest.trim_end_matches(".git").split('/').collect();
    parts.len() == 2
        && parts.iter().all(|p| {
            !p.is_empty()
                && !p.starts_with(['-', '.'])
                && p.len() <= 100
                && p.chars()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.'))
        })
}

/// A preview address the catalog may give: https, under its own host's
/// `previews/`, then only plain parts (letters, digits, `-`, `_`, `.`, none
/// empty or led by a dot), so the path a preview is cached under can never
/// start anywhere but the cache (review on #516).
fn image_url(v: Option<&Value>, base: &str) -> Option<String> {
    let s = v?.as_str()?;
    let rest = s.strip_prefix(base)?.strip_prefix("/previews/")?;
    let plain = |p: &str| {
        !p.is_empty()
            && !p.starts_with('.')
            && p.chars()
                .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.'))
    };
    rest.split('/').all(plain).then(|| s.to_owned())
}

fn text(v: Option<&Value>) -> Option<String> {
    v.and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
}

/// Whether every key of `v` named here is of the type given, when there:
/// the catalog's schema, held strictly, so an entry of another shape is
/// left out whole rather than half read.
fn typed(v: &Value) -> bool {
    let is = |k: &str, f: fn(&Value) -> bool| v.get(k).is_none_or(|x| x.is_null() || f(x));
    v.is_object()
        && ["slug", "name", "repo", "commit", "mode"]
            .iter()
            .all(|k| v.get(*k).is_some_and(Value::is_string))
        && v.get("colors").is_some_and(Value::is_object)
        && matches!(
            v.get("mode").and_then(Value::as_str),
            Some("dark" | "light")
        )
        && is("description", Value::is_string)
        && is("license", Value::is_string)
        && is("hue", Value::is_string)
        && is("added_at", Value::is_string)
        && is("stars", Value::is_u64)
        && is("supertheme", Value::is_boolean)
        && is("has_video", Value::is_boolean)
        && is("tags", |t| {
            t.as_array().is_some_and(|a| a.iter().all(Value::is_string))
        })
        && is("installed_files", |t| {
            t.as_array().is_some_and(|a| a.iter().all(Value::is_string))
        })
        && is("author", |a| {
            a.is_string() || a.get("login").is_some_and(Value::is_string)
        })
        && is("backgrounds", Value::is_object)
        && is("preview", Value::is_object)
}

/// One entry, or `None` when it is not as it must be.
fn entry(v: &Value, base: &str) -> Option<Entry> {
    if !typed(v) {
        return None;
    }
    let slug = text(v.get("slug"))?;
    let commit = text(v.get("commit"))?;
    let repo = text(v.get("repo"))?;
    if !slug_ok(&slug) || !commit_ok(&commit) || !repo_ok(&repo) {
        return None;
    }
    let mode = if v.get("mode").and_then(Value::as_str) == Some("light") {
        Variant::Light
    } else {
        Variant::Dark
    };
    let mut keys: BTreeMap<String, Rgb> = BTreeMap::new();
    for (k, c) in v.get("colors")?.as_object()? {
        if let Some(c) = c.as_str().and_then(colour) {
            keys.insert(k.clone(), c);
        }
    }
    if !keys.contains_key("background") || !keys.contains_key("foreground") {
        return None;
    }
    let artist = v
        .get("author")
        .and_then(|a| a.get("login").or(Some(a)))
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_owned();
    let artist_url = v
        .get("author")
        .and_then(|a| a.get("url"))
        .and_then(Value::as_str)
        .filter(|u| {
            u.strip_prefix("https://github.com/").is_some_and(|l| {
                !l.is_empty() && l.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
            })
        })
        .map(str::to_owned);
    let still_pictures = v.get("installed_files").and_then(Value::as_array).map(|a| {
        a.iter()
            .filter_map(Value::as_str)
            .filter(|f| {
                let l = f.to_ascii_lowercase();
                let parts: Vec<&str> = l.split('/').collect();
                let shallow = matches!(
                    parts.as_slice(),
                    ["backgrounds", _] | ["backgrounds", "light" | "dark", _]
                );
                shallow
                    && std::path::Path::new(&l)
                        .extension()
                        .and_then(|e| e.to_str())
                        .is_some_and(|e| matches!(e, "jpg" | "jpeg" | "png" | "webp"))
            })
            .count() as u64
    });
    let preview = v.get("preview");
    let bg = v.get("backgrounds");
    Some(Entry {
        title: text(v.get("name")).unwrap_or_else(|| slug.clone()),
        slug,
        artist,
        artist_url,
        description: text(v.get("description")),
        mode,
        hue: text(v.get("hue")).unwrap_or_default(),
        tags: v
            .get("tags")
            .and_then(Value::as_array)
            .map(|t| t.iter().filter_map(|x| text(Some(x))).collect())
            .unwrap_or_default(),
        stars: v.get("stars").and_then(Value::as_u64).unwrap_or(0),
        added: text(v.get("added_at")).unwrap_or_default(),
        repo,
        commit,
        license: text(v.get("license")),
        pictures: bg
            .and_then(|b| b.get("count"))
            .and_then(Value::as_u64)
            .unwrap_or(0),
        still_pictures,
        bytes: bg
            .and_then(|b| b.get("total_bytes"))
            .and_then(Value::as_u64)
            .unwrap_or(0),
        has_film: bg
            .and_then(|b| b.get("has_video"))
            .and_then(Value::as_bool)
            .or_else(|| v.get("has_video").and_then(Value::as_bool))
            .unwrap_or(false),
        supertheme: v
            .get("supertheme")
            .and_then(Value::as_bool)
            .unwrap_or(false),
        thumb: image_url(preview.and_then(|p| p.get("thumb")), base)
            .or_else(|| image_url(v.get("thumb"), base)),
        preview: image_url(preview.and_then(|p| p.get("src")), base),
        palette: Palette { mode, keys },
    })
}

/// Reads the catalog's JSON; `base` is the address its previews must be
/// under ([`super::source::catalog_base`], or the stand-in tests use).
///
/// # Errors
/// It is not JSON, says a schema other than
/// [`super::source::CATALOG_SCHEMA`] (refused whole), or has no list of
/// themes.
pub fn parse(json: &str, base: &str) -> Result<Catalog, ImportError> {
    let bad = |why: String| ImportError::Palette {
        file: "catalog.json".into(),
        why,
    };
    let v: Value = serde_json::from_str(json).map_err(|e| bad(e.to_string()))?;
    let schema = v.get("schema_version").and_then(Value::as_u64);
    if schema != Some(super::source::CATALOG_SCHEMA) {
        return Err(ImportError::UnknownVersion {
            what: "catalog.json schema_version".into(),
            version: v
                .get("schema_version")
                .map_or_else(|| "none".to_owned(), ToString::to_string),
        });
    }
    let list = v
        .get("themes")
        .and_then(Value::as_array)
        .ok_or_else(|| bad("no list of themes".into()))?;
    let mut entries = Vec::new();
    let mut left_out = 0;
    for t in list {
        match entry(t, base) {
            Some(e) if !entries.iter().any(|x: &Entry| x.slug == e.slug) => entries.push(e),
            _ => left_out += 1,
        }
    }
    Ok(Catalog { entries, left_out })
}

impl Entry {
    /// What the import knows of it before it is installed.
    pub fn about(&self) -> About {
        About {
            slug: self.slug.clone(),
            title: Some(self.title.clone()),
            description: self.description.clone(),
            author: (!self.artist.is_empty()).then(|| self.artist.clone()),
            origin: format!("Imported: {} at {}", self.slug, self.commit),
        }
    }

    /// How it will read once imported: its palette through the same
    /// conversion and check the install runs.
    ///
    /// # Errors
    /// No name can be made of its slug.
    pub fn contrast(&self, taken: &dyn Fn(&str) -> bool) -> Result<Contrast, ImportError> {
        let src = Source {
            file: "colors.toml",
            meta: super::palette::Meta::default(),
            palettes: vec![self.palette.clone()],
            sections: BTreeMap::new(),
            unread: Vec::new(),
        };
        match super::convert(&self.about(), &src, taken) {
            Ok(c) => Ok(c.into_iter().next().map_or(Contrast::Reads, |c| c.contrast)),
            // The badge says it will not read; the install refuses it.
            Err(ImportError::Unreadable { worst, .. }) => Ok(Contrast::Short { worst }),
            Err(e) => Err(e),
        }
    }

    /// Whether every word of `query` is in its name, slug, artist, hue or
    /// tags (case and accents as typed; a colour is found by its hue).
    pub fn matches(&self, query: &str) -> bool {
        let hay = format!(
            "{} {} {} {} {}",
            self.title,
            self.slug,
            self.artist,
            self.hue,
            self.tags.join(" ")
        )
        .to_lowercase();
        query
            .to_lowercase()
            .split_whitespace()
            .all(|w| hay.contains(w))
    }
}

/// The entries that match `query` (every one when empty) and `mode`, in
/// `sort`'s order, ties by name.
pub fn search<'a>(
    entries: &'a [Entry],
    query: &str,
    mode: Option<Variant>,
    sort: Sort,
) -> Vec<&'a Entry> {
    let mut out: Vec<&Entry> = entries
        .iter()
        .filter(|e| mode.is_none_or(|m| e.mode == m) && e.matches(query))
        .collect();
    out.sort_by(|a, b| {
        let by = match sort {
            Sort::Stars => b.stars.cmp(&a.stars),
            Sort::Newest => b.added.cmp(&a.added),
            Sort::Name => std::cmp::Ordering::Equal,
        };
        by.then_with(|| a.title.to_lowercase().cmp(&b.title.to_lowercase()))
            .then_with(|| a.slug.cmp(&b.slug))
    });
    out
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::panic)]
    use super::*;

    const BASE: &str = "https://example.org/v1";

    fn catalog() -> Catalog {
        let json = r##"{"schema_version":1,"themes":[
          {"slug":"harbor-night","name":"Harbor Night","author":{"login":"ana"},"mode":"dark","hue":"blue","tags":["sea","calm"],"stars":40,"added_at":"2026-10-01",
           "repo":"https://github.com/ana/harbor-night","commit":"0123456789abcdef0123456789abcdef01234567","license":"MIT",
           "colors":{"background":"#1b1b1b","foreground":"#efebdc","accent":"#e75a50"},
           "backgrounds":{"count":4,"total_bytes":16586894,"has_video":false},
           "preview":{"src":"https://example.org/v1/previews/harbor-night/0123/1200.webp","thumb":"https://example.org/v1/previews/harbor-night/0123/480.webp"}},
          {"slug":"paper","name":"Paper","author":{"login":"bo"},"mode":"light","hue":"orange","tags":[],"stars":3,"added_at":"2026-12-20",
           "repo":"https://github.com/bo/paper","commit":"fedcba9876543210fedcba9876543210fedcba98",
           "colors":{"background":"#f4f1e8","foreground":"#2a2a2a","accent":"#b5541c"},
           "preview":{"thumb":"https://elsewhere.org/x.webp"}},
          {"slug":"../evil","name":"Evil","repo":"https://github.com/x/y","commit":"0123456789abcdef0123456789abcdef01234567","colors":{"background":"#000000","foreground":"#ffffff"}},
          {"slug":"badrepo","name":"Bad","repo":"ext::sh -c id","commit":"0123456789abcdef0123456789abcdef01234567","colors":{"background":"#000000","foreground":"#ffffff"}},
          {"slug":"shortsha","name":"Short","repo":"https://github.com/x/y","commit":"0123","colors":{"background":"#000000","foreground":"#ffffff"}}
        ]}"##;
        parse(json, BASE).unwrap()
    }

    #[test]
    fn entries_not_as_they_must_be_are_left_out() {
        let c = catalog();
        let slugs: Vec<&str> = c.entries.iter().map(|e| e.slug.as_str()).collect();
        assert_eq!(slugs, ["harbor-night", "paper"]);
        assert_eq!(c.left_out, 3);
        assert_eq!(c.entries[0].artist, "ana");
        assert_eq!(c.entries[0].bytes, 16_586_894);
        // A preview off the catalog's own host is not taken.
        assert_eq!(c.entries[1].thumb, None);
        assert!(
            c.entries[0]
                .thumb
                .as_deref()
                .unwrap()
                .ends_with("/480.webp")
        );
    }

    #[test]
    fn search_by_name_artist_colour_and_tag_with_mode_and_sort() {
        let c = catalog();
        let slugs = |q: &str, m: Option<Variant>, s: Sort| -> Vec<String> {
            search(&c.entries, q, m, s)
                .iter()
                .map(|e| e.slug.clone())
                .collect()
        };
        assert_eq!(slugs("harbor", None, Sort::Stars), ["harbor-night"]);
        assert_eq!(slugs("ANA", None, Sort::Stars), ["harbor-night"]);
        assert_eq!(slugs("blue sea", None, Sort::Stars), ["harbor-night"]);
        assert_eq!(slugs("orange", None, Sort::Stars), ["paper"]);
        assert_eq!(slugs("", Some(Variant::Light), Sort::Stars), ["paper"]);
        assert_eq!(slugs("", None, Sort::Stars), ["harbor-night", "paper"]);
        assert_eq!(slugs("", None, Sort::Newest), ["paper", "harbor-night"]);
        assert_eq!(
            slugs("nothing-like-it", None, Sort::Name),
            Vec::<String>::new()
        );
    }

    #[test]
    fn the_badge_is_known_before_install() {
        let c = catalog();
        for e in &c.entries {
            assert!(e.contrast(&|_| false).is_ok());
        }
    }

    #[test]
    fn a_catalog_of_another_schema_is_refused_whole_and_odd_entries_left_out() {
        for json in [r#"{"themes":[]}"#, r#"{"schema_version":2,"themes":[]}"#] {
            assert!(
                matches!(parse(json, BASE), Err(ImportError::UnknownVersion { .. })),
                "{json}"
            );
        }
        let odd = r##"{"schema_version":1,"themes":[{"slug":"a","name":"A","repo":"https://github.com/a/a","commit":"0123456789abcdef0123456789abcdef01234567","mode":"dark","stars":"many","colors":{"background":"#000000","foreground":"#ffffff"}}]}"##;
        let c = parse(odd, BASE).unwrap();
        assert_eq!(c.entries, Vec::new());
        assert_eq!(c.left_out, 1);
    }

    #[test]
    fn repositories_that_could_be_a_git_option_are_refused() {
        for bad in [
            "http://github.com/a/b",
            "https://github.com/-u/b",
            "https://github.com/a",
            "https://github.com/a/b/c",
            "https://gitlab.com/a/b",
            "ext::sh",
            "https://github.com/a/b c",
        ] {
            assert!(!repo_ok(bad), "{bad}");
        }
        assert!(repo_ok("https://github.com/ana/some-theme"));
        assert!(repo_ok("https://github.com/a/b.git"));
    }

    /// A preview address is taken only as plain parts under the catalog's
    /// own `previews/`: an empty part (a doubled slash), a dot part, a
    /// backslash, a query or an escape would let the cache path it is
    /// saved under start somewhere else (review on #516).
    #[test]
    fn a_preview_address_is_plain_parts_under_previews() {
        let url = |s: &str| image_url(Some(&Value::String(s.to_owned())), BASE);
        for bad in [
            "https://example.org/v1/previews//home/alice/.config/autostart/x.desktop",
            "https://example.org/v1/previews/",
            "https://example.org/v1/previews/a//b.webp",
            "https://example.org/v1/previews/./a.webp",
            "https://example.org/v1/previews/a/./b.webp",
            "https://example.org/v1/previews/a/",
            "https://example.org/v1/previews/a\\b.webp",
            "https://example.org/v1/previews/a.webp?x=/etc",
            "https://example.org/v1/previews/a.webp#/etc",
            "https://example.org/v1/previews/%2Fetc%2Fpasswd",
            "https://example.org/v1/previews/.hidden/a.webp",
        ] {
            assert_eq!(url(bad), None, "{bad}");
        }
        assert!(url("https://example.org/v1/previews/harbor-night/0123/480.webp").is_some());
    }
}
