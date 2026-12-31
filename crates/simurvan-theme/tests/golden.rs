//! ADR 0283: moving the built-in themes into folders, and growing themes
//! from seeds, changed nothing a built-in theme renders. `golden.tsv` holds
//! the SHA-256 of every target's text for every built-in theme as rendered
//! on main before ADR 0283 (commit f964436d); each must be the same, byte
//! for byte.
//!
//! ADR 0400: the built-in themes' pictures moved into their own folders;
//! [`as_before`] writes that one path back as it was before hashing.
//!
//! When a later change means to change what a renderer writes, make the
//! file again from that change and say so in its ADR:
//! `SIMURVAN_GOLDEN_WRITE=1 cargo test -p simurvan-theme --test golden`.
#![allow(clippy::expect_used, clippy::panic, clippy::unwrap_used)]

use sha2::{Digest, Sha256};
use simurvan_theme::render::{Target, render};
use simurvan_theme::{BUILTIN, BUILTIN_PICTURES, WALLPAPER_DIR, background, builtin};
use std::fmt::Write as _;

fn sums() -> Vec<(String, String)> {
    let mut out = Vec::new();
    for (name, _) in BUILTIN {
        let t = builtin(name).unwrap().unwrap();
        for target in Target::ALL {
            let digest = Sha256::digest(as_before(name, &render(&t, target)).as_bytes());
            let mut hex = String::new();
            for b in digest {
                let _ = write!(hex, "{b:02x}");
            }
            out.push((format!("{name}.{}", target.name()), hex));
        }
    }
    out.sort();
    out
}

/// ADR 0400 moved each built-in theme's pictures into its own folder
/// (`/usr/share/simurvan/themes/<name>/wallpapers/<n>-<stem>.jpg`); the
/// files name the picture there. Written back as the path they had
/// (`/usr/share/simurvan/wallpapers/<stem>.jpg`, a link to it for one
/// release), every byte else must be as before: the move to `theme.toml`
/// and one folder changed nothing but where the picture is.
fn as_before(name: &str, text: &str) -> String {
    let mut out = text.to_owned();
    for (theme, files) in BUILTIN_PICTURES {
        if theme != name {
            continue;
        }
        for f in files {
            let Some(stem) = background::picture_stem(f) else {
                continue;
            };
            out = out.replace(
                &format!("{}/{theme}/wallpapers/{f}", background::SHARE_THEMES),
                &format!("{WALLPAPER_DIR}/{stem}.jpg"),
            );
        }
    }
    out
}

#[test]
fn every_built_in_theme_renders_every_target_as_before() {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/golden.tsv");
    let now = sums();
    if std::env::var_os("SIMURVAN_GOLDEN_WRITE").is_some() {
        let mut text = String::new();
        for (k, v) in &now {
            let _ = writeln!(text, "{k}\t{v}");
        }
        std::fs::write(&path, text).unwrap();
        return;
    }
    let golden: Vec<(String, String)> = std::fs::read_to_string(&path)
        .unwrap()
        .lines()
        .map(|l| {
            let (k, v) = l.split_once('\t').unwrap();
            (k.to_owned(), v.to_owned())
        })
        .collect();
    assert_eq!(golden.len(), 10 * Target::ALL.len());
    let changed: Vec<&str> = golden
        .iter()
        .zip(&now)
        .filter(|(g, n)| g != n)
        .map(|(g, _)| g.0.as_str())
        .collect();
    assert_eq!(golden.len(), now.len());
    assert!(changed.is_empty(), "rendered differently: {changed:?}");
}
