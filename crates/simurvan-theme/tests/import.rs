//! ADR 0420: catalog themes imported as Simurvan themes, on fixtures that
//! mirror real ones (tests/fixtures/import/README.md says where each comes
//! from and its licence). No network: every file here is in the tree.
//!
//! Each fixture's theme.toml per mode and its import report are golden:
//! `expected/<fixture>.<name>.toml` and `expected/<fixture>.report.txt`.
//! When a change means to change them, write them again and say so in
//! its ADR: `SIMURVAN_GOLDEN_WRITE=1 cargo test -p simurvan-theme --test import`.
//!
//! The catalog-wide tally (docs/theme-import-contrast.md) is made from a
//! downloaded catalog, never in CI:
//! `SIMURVAN_CATALOG_JSON=catalog.json cargo test -p simurvan-theme --test import -- --ignored`.
#![allow(clippy::expect_used, clippy::panic, clippy::unwrap_used)]

use simurvan_theme::import::palette::{self, LIGHT_MARKER, PALETTE_FILES};
use simurvan_theme::import::plan::{self, Entry, Kind, Plan};
use simurvan_theme::import::{About, Contrast, Converted, catalog, convert, report};
use simurvan_theme::{Variant, is_builtin, readability, spec};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

fn root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/import")
}

fn entries(dir: &Path, palette_file: &str) -> Vec<Entry> {
    let Ok(text) = std::fs::read_to_string(dir.join("files.txt")) else {
        return vec![Entry {
            path: palette_file.to_owned(),
            size: std::fs::metadata(dir.join(palette_file)).unwrap().len(),
            kind: Kind::File { exec: false },
        }];
    };
    text.lines()
        .map(|l| {
            let mut it = l.splitn(3, ' ');
            let (k, size, path) = (it.next().unwrap(), it.next().unwrap(), it.next().unwrap());
            Entry {
                path: path.to_owned(),
                size: size.parse().unwrap(),
                kind: match k {
                    "f" => Kind::File { exec: false },
                    "x" => Kind::File { exec: true },
                    "l" => Kind::Symlink,
                    "s" => Kind::Submodule,
                    other => panic!("kind {other}"),
                },
            }
        })
        .collect()
}

struct Imported {
    converted: Vec<Converted>,
    plan: Plan,
}

fn import(name: &str) -> Imported {
    let dir = root().join(name);
    let file = PALETTE_FILES
        .iter()
        .find(|f| dir.join(f).is_file())
        .unwrap_or_else(|| panic!("{name}: no palette"));
    let text = std::fs::read_to_string(dir.join(file)).unwrap();
    let list = entries(&dir, file);
    let light = list.iter().any(|e| e.path == LIGHT_MARKER);
    let src = palette::read(file, &text, light).unwrap_or_else(|e| panic!("{name}: {e}"));
    let modes: Vec<Variant> = src.palettes.iter().map(|p| p.mode).collect();
    let plan = plan::plan(&list, &modes).unwrap_or_else(|e| panic!("{name}: {e}"));
    assert_eq!(plan.palette, *file, "{name}");
    let about = About {
        slug: name.to_owned(),
        title: None,
        description: None,
        author: None,
        origin: format!("Imported: {name} (test fixture)"),
    };
    let converted = convert(&about, &src, &|n| is_builtin(n)).unwrap();
    Imported { converted, plan }
}

fn golden(file: &str, got: &str) {
    let path = root().join("expected").join(file);
    if std::env::var_os("SIMURVAN_GOLDEN_WRITE").is_some() {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, got).unwrap();
        return;
    }
    let want = std::fs::read_to_string(&path).unwrap_or_else(|_| {
        panic!(
            "{} missing; write it with SIMURVAN_GOLDEN_WRITE=1",
            path.display()
        )
    });
    assert_eq!(got, want, "{file} differs from the golden copy");
}

const FIXTURES: [&str; 9] = [
    "aetheria",
    "ayaka",
    "blackturq",
    "forest-night",
    "harbordark",
    "one-dark-pro",
    "supertheme",
    "thegreek",
    "two-modes",
];

#[test]
fn every_fixture_converts_to_a_theme_that_reads_as_worn() {
    for name in FIXTURES {
        let im = import(name);
        let mut reports = String::new();
        for c in &im.converted {
            let a = &c.adapted;
            // A plain schema 1 theme.toml that Simurvan reads.
            let mut t = spec::parse(&a.theme_toml).unwrap_or_else(|e| panic!("{name}: {e}"));
            // Worn as the desktop wears it (ADR 0399): every pair reads.
            t.lift_unreadable();
            assert!(
                !readability::any_failing(&t),
                "{name}/{}: still unreadable",
                a.name
            );
            assert!(
                !matches!(c.contrast, Contrast::Short { .. }),
                "{name}: {:?}",
                c.contrast
            );
            // Simurvan's own shapes: nothing structural is taken.
            assert!(!a.theme_toml.contains("[shape]"), "{name}");
            golden(&format!("{name}.{}.toml", a.name), &a.theme_toml);
            reports.push_str(&report(c, &im.plan));
            reports.push('\n');
        }
        golden(&format!("{name}.report.txt"), &reports);
    }
}

#[test]
fn a_supertheme_brings_colours_pictures_and_films_only() {
    let im = import("supertheme");
    let left: BTreeMap<&str, &str> = im
        .plan
        .left_out
        .iter()
        .map(|(p, w)| (p.as_str(), w.as_str()))
        .collect();
    for (path, why) in [
        ("screensaver/screensaver.frag", "shader"),
        ("neovim.lua", "code"),
        ("backgrounds/4-elsewhere.jpg", "link"),
        ("vendor/plugin", "another repository"),
        ("icons/apps/terminal.svg", "Appearance page"),
        ("fonts/Tape.ttf", "fonts"),
        ("startup.ogg", "sounds"),
        ("backgrounds/1-tape.png", "never converted"),
        ("colors.toml", "theme.toml is the palette read"),
    ] {
        let got = left
            .get(path)
            .unwrap_or_else(|| panic!("{path} not left out: {left:?}"));
        assert!(got.contains(why), "{path}: {got}");
    }
    assert_eq!(im.plan.exec_dropped, ["backgrounds/3-tape.jpg"]);
    let notes: Vec<String> = im.converted[0]
        .adapted
        .notes
        .iter()
        .filter(|n| !n.kept)
        .map(|n| n.what.clone())
        .collect();
    for s in [
        "[bar]",
        "[desktop]",
        "[lock]",
        "[windows]",
        "[hyprland]",
        "[icons]",
        "[cursors]",
        "[shell]",
    ] {
        assert!(notes.iter().any(|n| n == s), "{s} not said: {notes:?}");
    }
    let dst: Vec<&str> = im.plan.takes[&Variant::Dark]
        .iter()
        .map(|t| t.dst.as_str())
        .collect();
    assert_eq!(dst, ["preview.png", "README.md", "wallpapers/1-tape.jpg"]);
}

#[test]
fn a_two_mode_theme_is_two_themes_each_with_its_own_pictures() {
    let im = import("two-modes");
    let names: Vec<&str> = im
        .converted
        .iter()
        .map(|c| c.adapted.name.as_str())
        .collect();
    assert_eq!(names, ["two-modes", "two-modes-light"]);
    let dark: Vec<&str> = im.plan.takes[&Variant::Dark]
        .iter()
        .map(|t| t.dst.as_str())
        .collect();
    assert_eq!(
        dark,
        [
            "preview.png",
            "LICENSE",
            "wallpapers/1-night.jpg",
            "backgrounds/intros/night.mp4",
            "backgrounds/loops/night.mp4",
            "wallpapers/2-shared-hills.jpg"
        ]
    );
    let light: Vec<&str> = im.plan.takes[&Variant::Light]
        .iter()
        .map(|t| t.dst.as_str())
        .collect();
    assert_eq!(
        light,
        [
            "preview.png",
            "LICENSE",
            "wallpapers/1-morning.jpg",
            "wallpapers/2-shared-hills.jpg"
        ]
    );
}

#[test]
fn a_terminal_only_theme_and_a_numbered_palette_are_read() {
    let ayaka = import("ayaka");
    assert!(ayaka.converted[0].adapted.theme_toml.contains("[terminal]"));
    let aetheria = import("aetheria");
    // colorN only: the accent is its own key, the roles come from colorN.
    assert!(
        aetheria.converted[0]
            .adapted
            .theme_toml
            .contains("accent      = \"#BE3F50\"")
    );
    let thegreek = import("thegreek");
    assert_eq!(thegreek.converted[0].adapted.mode, Variant::Light);
}

#[test]
fn a_film_tied_to_no_picture_is_said() {
    let im = import("blackturq");
    assert!(
        im.plan
            .left_out
            .iter()
            .any(|(p, w)| p == "backgrounds/blackturq-motion-loop.mp4" && w.contains("outside")),
        "{:?}",
        im.plan.left_out
    );
}

/// The tally over a whole catalog, for docs/theme-import-contrast.md.
#[test]
#[ignore = "needs a downloaded catalog: SIMURVAN_CATALOG_JSON=<catalog.json>"]
fn catalog_tally() {
    let path = std::env::var("SIMURVAN_CATALOG_JSON").expect("SIMURVAN_CATALOG_JSON");
    let json = std::fs::read_to_string(path).unwrap();
    let c = catalog::parse(&json, &simurvan_theme::import::source::catalog_base()).unwrap();
    let mut tally: BTreeMap<(&str, &str), usize> = BTreeMap::new();
    for e in &c.entries {
        let mode = match e.mode {
            Variant::Dark => "dark",
            Variant::Light => "light",
        };
        let got = e.contrast(&|n| is_builtin(n));
        if let Ok(Contrast::Short { worst }) = &got {
            println!("short\t{}\t{worst}", e.slug);
        }
        let word = got.map_or("no name", |c| c.word());
        *tally.entry((mode, word)).or_default() += 1;
    }
    println!("entries {} left out {}", c.entries.len(), c.left_out);
    for ((mode, word), n) in &tally {
        println!("{mode}\t{word}\t{n}");
    }
}
