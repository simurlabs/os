//! Which files of an imported theme are taken, and where they go
//! (ADR 0420): an allowlist of kinds, decided from the file list alone,
//! before a byte is downloaded.
//!
//! The list comes from the theme's repository at the commit the catalog
//! checked (each entry's path, size and kind as git records them). A
//! theme is data here: its palette file, its pictures, its films, its
//! preview, and its licence and readme, which travel with its art.
//! Everything else is left out and said: code of any kind (shaders
//! included, which Simurvan never takes from a theme), other apps'
//! configs (Simurvan writes every app's file from the roles), fonts,
//! icons, cursors and sounds. A link or a submodule is never followed; an
//! executable bit is never kept (every file is written 0644). A path that
//! climbs out of the theme refuses the whole theme: no honest repository
//! holds one.

use super::ImportError;
use super::palette::{LIGHT_MARKER, PALETTE_FILES};
use crate::Variant;
use crate::manifest::VIDEO_EXTENSIONS;
use std::collections::BTreeMap;

/// The most a palette file, a licence or a readme may weigh.
pub const MAX_TEXT: u64 = 512 * 1024;
/// The most a theme may download in all.
pub const MAX_TOTAL: u64 = 512 * 1024 * 1024;
/// The most pictures one theme brings; the rest are said.
pub const MAX_PICTURES: usize = 24;
/// The most files one installed theme holds ([`crate::install::MAX_FILES`]).
pub const MAX_FILES: usize = crate::install::MAX_FILES;

/// What git records a path as.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    /// A file; `exec` when its executable bit is set.
    File {
        exec: bool,
    },
    Symlink,
    Submodule,
}

/// One path in the theme's repository.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub path: String,
    pub size: u64,
    pub kind: Kind,
}

/// How a taken file is written.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum How {
    /// Byte for byte.
    Copy,
}

/// One file taken.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Take {
    pub src: String,
    /// Its place in the installed theme's folder, relative.
    pub dst: String,
    pub how: How,
    pub size: u64,
}

/// What is taken for one mode's theme, and what is left out.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Plan {
    /// The palette file to read, one of [`PALETTE_FILES`].
    pub palette: String,
    /// The theme holds [`LIGHT_MARKER`].
    pub light_marker: bool,
    /// Files written into each mode's theme, by mode.
    pub takes: BTreeMap<Variant, Vec<Take>>,
    /// Paths left out, each with why.
    pub left_out: Vec<(String, String)>,
    /// Every byte to download (each source once).
    pub download: u64,
    /// An executable bit was found and will not be kept.
    pub exec_dropped: Vec<String>,
}

/// The pictures a theme's still may be: JPEG, PNG or WebP (ADR 0283,
/// 0421), kept byte for byte (`.jpeg` is only renamed `.jpg`). A theme's
/// art is never changed; a PNG or WebP that moves or is too large is left
/// out when it is installed ([`crate::still`]), never converted.
const PICTURE_ENDINGS: [&str; 4] = ["jpg", "jpeg", "png", "webp"];
/// Pictures the import sees but does not take, for the report.
const OTHER_PICTURES: [&str; 2] = ["gif", "svg"];

/// The ending a kept picture is written with: `.jpeg` is `.jpg`.
fn kept_ending(src: &str) -> &'static str {
    match ending(src).as_deref() {
        Some("png") => "png",
        Some("webp") => "webp",
        _ => "jpg",
    }
}

fn ending(path: &str) -> Option<String> {
    let file = path.rsplit('/').next()?;
    let (_, e) = file.rsplit_once('.')?;
    Some(e.to_ascii_lowercase())
}

/// The file name without its folder and ending.
fn stem_of(path: &str) -> &str {
    let file = path.rsplit('/').next().unwrap_or(path);
    file.rsplit_once('.').map_or(file, |(s, _)| s)
}

/// A picture's stem as Simurvan names pictures (`<n>-<stem>.jpg`, ADR 0283):
/// lowercase letters, digits and single dashes, at most 40, with a number
/// the source led with (`01-dawn`, `1_dawn`) taken off, since the import
/// numbers the pictures itself.
pub fn picture_stem(src: &str) -> String {
    let raw = stem_of(src);
    let mut s = String::new();
    for c in raw.chars() {
        let c = c.to_ascii_lowercase();
        if c.is_ascii_lowercase() || c.is_ascii_digit() {
            s.push(c);
        } else if !s.is_empty() && !s.ends_with('-') {
            s.push('-');
        }
    }
    let s = s.trim_end_matches('-');
    // A leading number and its dash are the source's order, not its name.
    let s = match s.split_once('-') {
        Some((n, rest)) if n.chars().all(|c| c.is_ascii_digit()) && !rest.is_empty() => rest,
        _ => s,
    };
    let cut: String = s.chars().take(40).collect();
    let cut = cut.trim_end_matches('-').to_owned();
    if cut.is_empty() {
        "picture".to_owned()
    } else {
        cut
    }
}

/// A path as git gives it, refused when it could leave the theme's folder.
fn checked(path: &str) -> Result<(), ImportError> {
    let bad = path.is_empty()
        || path.len() > 400
        || path.starts_with('/')
        || path.contains('\\')
        || path.chars().any(char::is_control)
        || path
            .split('/')
            .any(|p| p.is_empty() || p == "." || p == "..");
    if bad {
        Err(ImportError::Unsafe {
            path: path.escape_debug().to_string(),
            why: "a path that leaves the theme's folder".into(),
        })
    } else {
        Ok(())
    }
}

/// Why a file that is no kind the import takes is left out.
fn why_not(path: &str) -> &'static str {
    let e = ending(path).unwrap_or_default();
    let top = path.split('/').next().unwrap_or_default();
    if matches!(
        e.as_str(),
        "lua" | "sh" | "bash" | "py" | "js" | "qml" | "so" | "exe" | "rb" | "pl" | "bin"
    ) {
        return "code; nothing in a theme is run";
    }
    if matches!(e.as_str(), "frag" | "vert" | "glsl") {
        return "a shader; Simurvan never takes GPU code from a theme";
    }
    match top {
        "icons" | "cursors" => return "icon and cursor sets are chosen on the Appearance page",
        "fonts" => return "fonts are not installed from a theme",
        "screensaver" | "splash" => return "no screensaver or splash is taken from a theme",
        _ => {}
    }
    if matches!(e.as_str(), "mp3" | "ogg" | "wav") {
        return "sounds are not taken from a theme";
    }
    if matches!(e.as_str(), "ttf" | "otf" | "ttc") {
        return "fonts are not installed from a theme";
    }
    if e == "toml" || e == "theme" || e == "conf" || e == "json" || e == "ini" || e == "tpl" {
        return "another app's file; Simurvan writes every app's file from the roles";
    }
    "not a kind of file the import takes"
}

/// Which of two films for one picture is kept: this order, `.m4v` last
/// (it is written as `.mp4`, so a real `.mp4` goes first).
const FILM_ORDER: [&str; 4] = ["mp4", "webm", "mkv", "m4v"];

fn film_rank(e: &str) -> usize {
    FILM_ORDER
        .iter()
        .position(|x| *x == e)
        .unwrap_or(FILM_ORDER.len())
}

fn film_ending(e: &str) -> Option<&'static str> {
    if e == "m4v" {
        // The same container as .mp4 (ISO base media); written as .mp4.
        return Some("mp4");
    }
    VIDEO_EXTENSIONS.iter().copied().find(|v| *v == e)
}

/// Decides every path in `entries` for the modes `modes` (the first is the
/// one to start in; each gets its own theme).
///
/// # Errors
/// A path leaves the folder; the theme has no palette file; or what it
/// would download is over [`MAX_TOTAL`].
#[allow(clippy::too_many_lines)]
pub fn plan(entries: &[Entry], modes: &[Variant]) -> Result<Plan, ImportError> {
    for e in entries {
        checked(&e.path)?;
    }
    let file = |p: &str| {
        entries
            .iter()
            .find(|e| e.path == p && matches!(e.kind, Kind::File { .. }))
    };
    let palette = PALETTE_FILES
        .iter()
        .find(|p| file(p).is_some_and(|e| e.size <= MAX_TEXT))
        .ok_or(ImportError::NoPalette)?;
    let light_marker = file(LIGHT_MARKER).is_some();
    // One preview: the first by Simurvan's order (ADR 0404), PNG first,
    // of those within the cap (an oversized one never costs a smaller
    // one its place).
    let preview = entries
        .iter()
        .filter(|e| {
            matches!(e.kind, Kind::File { .. })
                && !e.path.contains('/')
                && e.size <= crate::install::MAX_PICTURE
        })
        .filter_map(|e| Some((crate::preview_rank(&e.path)?, e.path.clone())))
        .min()
        .map(|(_, p)| p);
    let mut left_out = Vec::new();
    let mut exec_dropped = Vec::new();
    let mut takes: BTreeMap<Variant, Vec<Take>> = modes.iter().map(|m| (*m, Vec::new())).collect();
    let mut download = 0u64;
    let mut seen_src: Vec<String> = Vec::new();
    let mut count = |src: &str, size: u64, download: &mut u64| {
        if !seen_src.iter().any(|s| s == src) {
            seen_src.push(src.to_owned());
            *download += size;
        }
    };
    if let Some(e) = file(palette) {
        count(&e.path, e.size, &mut download);
    }

    // Pictures: backgrounds/ for every mode, backgrounds/<mode>/ for one.
    let mut pictures: BTreeMap<Variant, Vec<&Entry>> = BTreeMap::new();
    // Films by the source stem of the picture they belong to.
    let mut films: BTreeMap<(String, &'static str), &Entry> = BTreeMap::new();

    for e in entries {
        let p = e.path.as_str();
        let exec = match e.kind {
            Kind::Symlink => {
                left_out.push((p.to_owned(), "a link; never followed".to_owned()));
                continue;
            }
            Kind::Submodule => {
                left_out.push((p.to_owned(), "another repository; never fetched".to_owned()));
                continue;
            }
            Kind::File { exec } => exec,
        };
        let e_end = ending(p).unwrap_or_default();
        let parts: Vec<&str> = p.split('/').collect();
        // A picture or film named for another desktop's brand is left out
        // before a byte of it is fetched (ADR 0420); copies under other
        // names are found once fetched (`brand::Marks`).
        if parts.first() == Some(&"backgrounds") && parts.len() > 1 && super::brand::named(p) {
            left_out.push((p.to_owned(), super::brand::WHY.to_owned()));
            continue;
        }
        let mut keep = false;
        match parts.as_slice() {
            [f] if PALETTE_FILES.contains(f) || *f == LIGHT_MARKER => {
                if *f == *palette || *f == LIGHT_MARKER {
                    keep = true;
                } else {
                    left_out.push((p.to_owned(), format!("{palette} is the palette read")));
                    continue;
                }
            }
            [f] if crate::preview_rank(f).is_some() => {
                if e.size > crate::install::MAX_PICTURE {
                    left_out.push((p.to_owned(), "over 16 MiB".to_owned()));
                    continue;
                }
                if preview.as_deref() != Some(*f) {
                    left_out.push((p.to_owned(), "another preview; one is kept".to_owned()));
                    continue;
                }
                for list in takes.values_mut() {
                    list.push(Take {
                        src: p.to_owned(),
                        dst: format!("preview.{e_end}"),
                        how: How::Copy,
                        size: e.size,
                    });
                }
                count(p, e.size, &mut download);
                keep = true;
            }
            [f] if matches!(
                f.to_ascii_uppercase().as_str(),
                "LICENSE" | "LICENSE.MD" | "LICENSE.TXT" | "COPYING" | "README" | "README.MD"
            ) =>
            {
                if e.size > MAX_TEXT {
                    left_out.push((p.to_owned(), "over 512 KiB".to_owned()));
                    continue;
                }
                for list in takes.values_mut() {
                    list.push(Take {
                        src: p.to_owned(),
                        dst: (*f).to_owned(),
                        how: How::Copy,
                        size: e.size,
                    });
                }
                count(p, e.size, &mut download);
                keep = true;
            }
            ["backgrounds", f] if PICTURE_ENDINGS.contains(&e_end.as_str()) => {
                let _ = f;
                for m in modes {
                    pictures.entry(*m).or_default().push(e);
                }
                keep = true;
            }
            ["backgrounds", m @ ("light" | "dark"), _]
                if PICTURE_ENDINGS.contains(&e_end.as_str()) =>
            {
                let mode = if *m == "light" {
                    Variant::Light
                } else {
                    Variant::Dark
                };
                if modes.contains(&mode) {
                    pictures.entry(mode).or_default().push(e);
                    keep = true;
                } else {
                    left_out.push((
                        p.to_owned(),
                        format!("a picture for the {m} mode, which this theme does not have"),
                    ));
                    continue;
                }
            }
            ["backgrounds", kind @ ("intros" | "loops"), _] => {
                match film_ending(&e_end) {
                    Some(_) if e.size > crate::install::MAX_FILM => {
                        left_out.push((p.to_owned(), "a film over 128 MiB".to_owned()));
                        continue;
                    }
                    Some(_) => {
                        let k: &'static str = if *kind == "intros" { "intros" } else { "loops" };
                        // One film per picture and kind: the first by
                        // FILM_ORDER, whatever the list's order; the other
                        // is said.
                        let slot = films.entry((stem_of(p).to_owned(), k)).or_insert(e);
                        if !std::ptr::eq(*slot, e) {
                            let held = ending(&slot.path).unwrap_or_default();
                            if film_rank(&e_end) < film_rank(&held) {
                                let other = std::mem::replace(slot, e);
                                left_out.push((
                                    other.path.clone(),
                                    format!("another film for the same picture; {p} is kept"),
                                ));
                            } else {
                                left_out.push((
                                    p.to_owned(),
                                    format!(
                                        "another film for the same picture; {} is kept",
                                        slot.path
                                    ),
                                ));
                                continue;
                            }
                        }
                        keep = true;
                    }
                    None => {
                        left_out.push((p.to_owned(), "a film in a container Simurvan does not play (.mp4, .m4v, .webm, .mkv)".to_owned()));
                        continue;
                    }
                }
            }
            ["backgrounds", .., _] if OTHER_PICTURES.contains(&e_end.as_str()) => {
                left_out.push((
                    p.to_owned(),
                    "a GIF or SVG picture; Simurvan's pictures are JPEG, PNG or WebP and a theme's art is never converted".to_owned(),
                ));
                continue;
            }
            ["backgrounds", ..] if film_ending(&e_end).is_some() => {
                left_out.push((
                    p.to_owned(),
                    "a film outside backgrounds/intros and backgrounds/loops, tied to no picture"
                        .to_owned(),
                ));
                continue;
            }
            _ => {}
        }
        if !keep {
            left_out.push((p.to_owned(), why_not(p).to_owned()));
            continue;
        }
        if exec {
            exec_dropped.push(p.to_owned());
        }
    }

    // Each mode's pictures, in the source's order, numbered from 1, each
    // with its films; until the folder is full.
    let mut film_taken: Vec<String> = Vec::new();
    for (mode, list) in &mut pictures {
        list.sort_by(|a, b| a.path.cmp(&b.path));
        let Some(out) = takes.get_mut(mode) else {
            continue;
        };
        let mut stems: Vec<String> = Vec::new();
        let mut n = 0usize;
        for e in list.iter() {
            let cap = crate::install::MAX_PICTURE;
            if e.size > cap {
                left_out.push((e.path.clone(), "a picture over 16 MiB".to_owned()));
                continue;
            }
            let src_stem = stem_of(&e.path).to_owned();
            let mut filmed: Vec<(&Entry, &'static str)> = Vec::new();
            for k in ["intros", "loops"] {
                if let Some(f) = films.get(&(src_stem.clone(), k)) {
                    filmed.push((f, k));
                }
            }
            if n >= MAX_PICTURES || out.len() + 1 + filmed.len() + 2 > MAX_FILES {
                left_out.push((
                    e.path.clone(),
                    format!("beyond the first {n} pictures a theme brings"),
                ));
                continue;
            }
            n += 1;
            let mut stem = picture_stem(&e.path);
            let base = stem.clone();
            let mut i = 2;
            while stems.contains(&stem) {
                stem = format!("{base}-{i}");
                i += 1;
            }
            stems.push(stem.clone());
            out.push(Take {
                src: e.path.clone(),
                dst: format!("wallpapers/{n}-{stem}.{}", kept_ending(&e.path)),
                how: How::Copy,
                size: e.size,
            });
            count(&e.path, e.size, &mut download);
            for (f, k) in filmed {
                let end = film_ending(&ending(&f.path).unwrap_or_default()).unwrap_or("mp4");
                out.push(Take {
                    src: f.path.clone(),
                    dst: format!("backgrounds/{k}/{stem}.{end}"),
                    how: How::Copy,
                    size: f.size,
                });
                count(&f.path, f.size, &mut download);
                film_taken.push(f.path.clone());
            }
        }
    }
    for ((_, _), f) in films {
        if !film_taken.contains(&f.path) && !left_out.iter().any(|(p, _)| *p == f.path) {
            left_out.push((
                f.path.clone(),
                "a film with no picture of its name to play over".to_owned(),
            ));
        }
    }
    if download > MAX_TOTAL {
        return Err(ImportError::TooLarge {
            bytes: download,
            max: MAX_TOTAL,
        });
    }
    left_out.sort();
    left_out.dedup();
    Ok(Plan {
        palette: (*palette).to_owned(),
        light_marker,
        takes,
        left_out,
        download,
        exec_dropped,
    })
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::panic)]
    use super::*;

    fn f(path: &str, size: u64) -> Entry {
        Entry {
            path: path.to_owned(),
            size,
            kind: Kind::File { exec: false },
        }
    }

    fn dsts(p: &Plan, m: Variant) -> Vec<String> {
        p.takes[&m].iter().map(|t| t.dst.clone()).collect()
    }

    /// A picture or film named for another desktop's brand is left out
    /// before it is fetched, said as a brand wallpaper; the others are
    /// numbered as if it were never there. The name is read from
    /// `import::source`, the one place it is kept.
    #[test]
    fn a_picture_named_for_the_brand_is_left_out_before_it_is_fetched() {
        let n = super::super::source::registry_name();
        let entries = [
            f("colors.toml", 900),
            f(&format!("backgrounds/1-{n}.png"), 4000),
            f("backgrounds/2-dawn.jpg", 3000),
            f(
                &format!("backgrounds/dark/{}-styled.webp", n.to_uppercase()),
                5000,
            ),
            f(&format!("backgrounds/intros/1-{n}.mp4"), 6000),
        ];
        let p = plan(&entries, &[Variant::Dark]).unwrap();
        assert_eq!(dsts(&p, Variant::Dark), ["wallpapers/1-dawn.jpg"]);
        for path in [
            format!("backgrounds/1-{n}.png"),
            format!("backgrounds/dark/{}-styled.webp", n.to_uppercase()),
            format!("backgrounds/intros/1-{n}.mp4"),
        ] {
            assert!(
                p.left_out
                    .contains(&(path.clone(), super::super::brand::WHY.to_owned())),
                "{path}: {:?}",
                p.left_out
            );
        }
        assert_eq!(p.download, 900 + 3000);
    }

    #[test]
    fn pictures_are_numbered_and_named_and_films_follow_their_picture() {
        let entries = [
            f("colors.toml", 900),
            f("preview.png", 1000),
            f("LICENSE", 100),
            f("backgrounds/01-Winding_Road.jpeg", 2000),
            f("backgrounds/03-poster.webp", 2500),
            f("backgrounds/02-dawn.jpg", 3000),
            f("backgrounds/intros/01-Winding_Road.mp4", 5000),
            f("backgrounds/loops/01-Winding_Road.m4v", 6000),
            f("backgrounds/loops/orphan.mp4", 7000),
            f("neovim.lua", 10),
            f("screensaver/screensaver.frag", 10),
            f("shell.toml", 10),
        ];
        let p = plan(&entries, &[Variant::Dark]).unwrap();
        assert_eq!(p.palette, "colors.toml");
        assert_eq!(
            dsts(&p, Variant::Dark),
            [
                "preview.png",
                "LICENSE",
                "wallpapers/1-winding-road.jpg",
                "backgrounds/intros/winding-road.mp4",
                "backgrounds/loops/winding-road.mp4",
                "wallpapers/2-dawn.jpg",
                // A WebP still kept as it is (ADR 0421).
                "wallpapers/3-poster.webp",
            ]
        );
        // Every picture is copied byte for byte, a WebP one too.
        assert!(p.takes[&Variant::Dark].iter().all(|t| t.how == How::Copy));
        let left: Vec<&str> = p.left_out.iter().map(|(p, _)| p.as_str()).collect();
        assert_eq!(
            left,
            [
                "backgrounds/loops/orphan.mp4",
                "neovim.lua",
                "screensaver/screensaver.frag",
                "shell.toml"
            ]
        );
        assert_eq!(
            p.download,
            900 + 1000 + 100 + 2000 + 2500 + 3000 + 5000 + 6000
        );
    }

    #[test]
    fn links_submodules_and_exec_bits_are_never_kept() {
        let entries = [
            f("colors.toml", 10),
            Entry {
                path: "backgrounds/1-evil.jpg".into(),
                size: 10,
                kind: Kind::Symlink,
            },
            Entry {
                path: "backgrounds/2-run.jpg".into(),
                size: 10,
                kind: Kind::File { exec: true },
            },
            Entry {
                path: "vendor".into(),
                size: 0,
                kind: Kind::Submodule,
            },
        ];
        let p = plan(&entries, &[Variant::Dark]).unwrap();
        assert_eq!(dsts(&p, Variant::Dark), ["wallpapers/1-run.jpg"]);
        assert_eq!(p.exec_dropped, ["backgrounds/2-run.jpg"]);
        assert_eq!(p.left_out.len(), 2);
    }

    #[test]
    fn a_path_that_climbs_out_refuses_the_theme() {
        for bad in [
            "../x.jpg",
            "backgrounds/../../x.jpg",
            "/etc/passwd",
            "a//b",
            "a\\b",
            "a\nb",
        ] {
            let r = plan(&[f("colors.toml", 1), f(bad, 1)], &[Variant::Dark]);
            assert!(matches!(r, Err(ImportError::Unsafe { .. })), "{bad}: {r:?}");
        }
    }

    #[test]
    fn oversized_files_are_left_out_and_too_much_in_all_refuses() {
        let big = crate::install::MAX_PICTURE + 1;
        let p = plan(
            &[
                f("colors.toml", 1),
                f("backgrounds/1-big.jpg", big),
                f("backgrounds/2-fine.jpg", 9),
            ],
            &[Variant::Dark],
        )
        .unwrap();
        assert_eq!(dsts(&p, Variant::Dark), ["wallpapers/1-fine.jpg"]);
        assert!(
            p.left_out
                .iter()
                .any(|(p, w)| p == "backgrounds/1-big.jpg" && w.contains("16 MiB"))
        );
        let many: Vec<Entry> = std::iter::once(f("colors.toml", 1))
            .chain((0..20).map(|i| f(&format!("backgrounds/intros/{i}.mp4"), 100 * 1024 * 1024)))
            .chain((0..20).map(|i| f(&format!("backgrounds/{i}.jpg"), 1)))
            .collect();
        assert!(matches!(
            plan(&many, &[Variant::Dark]),
            Err(ImportError::TooLarge { .. })
        ));
    }

    #[test]
    fn no_palette_no_theme_and_the_newer_palette_wins() {
        assert!(matches!(
            plan(&[f("backgrounds/1.jpg", 1)], &[Variant::Dark]),
            Err(ImportError::NoPalette)
        ));
        let p = plan(
            &[
                f("alacritty.toml", 1),
                f("colors.toml", 1),
                f("theme.toml", 1),
            ],
            &[Variant::Dark],
        )
        .unwrap();
        assert_eq!(p.palette, "theme.toml");
    }

    #[test]
    fn each_mode_takes_its_own_pictures_and_the_shared_ones() {
        let p = plan(
            &[
                f("theme.toml", 1),
                f("backgrounds/shared.jpg", 1),
                f("backgrounds/light/day.jpg", 1),
                f("backgrounds/dark/night.jpg", 1),
            ],
            &[Variant::Light, Variant::Dark],
        )
        .unwrap();
        assert_eq!(
            dsts(&p, Variant::Light),
            ["wallpapers/1-day.jpg", "wallpapers/2-shared.jpg"]
        );
        assert_eq!(
            dsts(&p, Variant::Dark),
            ["wallpapers/1-night.jpg", "wallpapers/2-shared.jpg"]
        );
    }

    #[test]
    fn picture_stems_follow_the_naming_rule() {
        assert_eq!(
            picture_stem("backgrounds/01-Alan_Turing.jpg"),
            "alan-turing"
        );
        assert_eq!(
            picture_stem("backgrounds/aetheria-1-4k@.jpg"),
            "aetheria-1-4k"
        );
        assert_eq!(picture_stem("backgrounds/BG1.jpg"), "bg1");
        assert_eq!(picture_stem("backgrounds/7.jpg"), "7");
        assert_eq!(picture_stem("backgrounds/@@.jpg"), "picture");
        for s in [
            "01-Alan_Turing.jpg",
            "aetheria-1-4k@.jpg",
            "BG1.jpg",
            "@@.png",
        ] {
            let file = format!("1-{}.jpg", picture_stem(s));
            assert!(crate::safe::picture_file(&file).is_some(), "{file}");
        }
    }

    /// The preview kept is the best-ranked one within the cap, so an
    /// oversized PNG does not cost a small JPEG its place (review on #516).
    #[test]
    fn the_preview_kept_is_the_best_one_within_the_cap() {
        let big = crate::install::MAX_PICTURE + 1;
        let p = plan(
            &[
                f("colors.toml", 10),
                f("preview.png", big),
                f("preview.jpg", 100),
            ],
            &[Variant::Dark],
        )
        .unwrap();
        assert_eq!(dsts(&p, Variant::Dark), ["preview.jpg"]);
        assert!(
            p.left_out
                .iter()
                .any(|(s, w)| s == "preview.png" && w.contains("16 MiB")),
            "{:?}",
            p.left_out
        );
    }

    /// Two films for one picture in two containers: one is kept by a
    /// fixed order (.mp4, .webm, .mkv, then .m4v), whatever the list's
    /// order, and the other is said (review on #516).
    #[test]
    fn of_two_films_for_one_picture_one_is_kept_and_the_other_said() {
        for order in [
            [
                "backgrounds/loops/scene.webm",
                "backgrounds/loops/scene.mp4",
            ],
            [
                "backgrounds/loops/scene.mp4",
                "backgrounds/loops/scene.webm",
            ],
        ] {
            let p = plan(
                &[
                    f("colors.toml", 10),
                    f("backgrounds/scene.jpg", 100),
                    f(order[0], 100),
                    f(order[1], 100),
                ],
                &[Variant::Dark],
            )
            .unwrap();
            let takes = &p.takes[&Variant::Dark];
            let films: Vec<&str> = takes
                .iter()
                .filter(|t| t.dst.starts_with("backgrounds/"))
                .map(|t| t.src.as_str())
                .collect();
            assert_eq!(films, ["backgrounds/loops/scene.mp4"], "{order:?}");
            assert!(
                p.left_out
                    .iter()
                    .any(|(s, w)| s == "backgrounds/loops/scene.webm" && w.contains("another film")),
                "{:?}",
                p.left_out
            );
        }
    }
}
