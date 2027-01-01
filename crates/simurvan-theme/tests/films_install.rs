//! A theme's films travel with it (ADR 0357): `theme install` and
//! `theme new --from` carry `intro.*`, `loop.*`, the per-picture
//! `backgrounds/intros|loops/<stem>.*` and any film the manifest names,
//! under the same rules as every other file (no link, no path out of the
//! folder, nothing executable), with an ending from the allow-list, the
//! container a film must be, and a size cap said in plain words.

#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]

use simurvan_theme::install;
use std::path::{Path, PathBuf};

/// The first bytes of an MP4 (`ftyp` box) and of a WebM/Matroska (EBML).
const MP4: &[u8] = b"\0\0\0\x18ftypisom\0\0\x02\0isomiso2";
const MKV: &[u8] = b"\x1a\x45\xdf\xa3\x9f\x42\x86\x81\x01";

fn put(dir: &Path, rel: &str, bytes: &[u8]) {
    let p = dir.join(rel);
    std::fs::create_dir_all(p.parent().unwrap()).unwrap();
    std::fs::write(p, bytes).unwrap();
}

fn manifest(name: &str, background: &str) -> String {
    format!(
        r##"{{
  "schema": 1,
  "name": "{name}",
  "display_name": "Films",
  "version": "1.0.0",
  "author": "Someone",
  "variant": "dark",
  "seed": {{ "accent": "#D9B66C", "base": "#16244F", "text": "#EEF1F8" }},
  "background": {background}
}}"##
    )
}

fn theme_with_films(dir: &Path) {
    put(
        dir,
        "theme.json",
        manifest("films", r#"{"kind":"still"}"#).as_bytes(),
    );
    put(dir, "wallpapers/1-forest.jpg", b"jpg");
    put(dir, "intro.mp4", MP4);
    put(dir, "loop.webm", MKV);
    put(dir, "backgrounds/intros/forest.mp4", MP4);
    put(dir, "backgrounds/loops/forest.mkv", MKV);
}

#[test]
fn install_carries_a_themes_films() {
    let src = tempfile::tempdir().unwrap();
    theme_with_films(src.path());
    let files = install::check_tree(src.path()).unwrap();
    for f in [
        "intro.mp4",
        "loop.webm",
        "backgrounds/intros/forest.mp4",
        "backgrounds/loops/forest.mkv",
    ] {
        assert!(files.contains(&PathBuf::from(f)), "{f}: {files:?}");
    }
    let into = tempfile::tempdir().unwrap();
    let dest = into.path().join("films");
    std::fs::create_dir(&dest).unwrap();
    install::import(src.path(), &dest).unwrap();
    assert_eq!(std::fs::read(dest.join("loop.webm")).unwrap(), MKV);
    assert_eq!(
        std::fs::read(dest.join("backgrounds/intros/forest.mp4")).unwrap(),
        MP4
    );
}

#[test]
fn a_film_the_manifest_names_comes_along() {
    let src = tempfile::tempdir().unwrap();
    put(
        src.path(),
        "theme.json",
        manifest(
            "named",
            r#"{"kind":"video","intro":"films/start.mp4","loop":"films/round.webm"}"#,
        )
        .as_bytes(),
    );
    put(src.path(), "films/start.mp4", MP4);
    put(src.path(), "films/round.webm", MKV);
    let files = install::check_tree(src.path()).unwrap();
    assert!(
        files.contains(&PathBuf::from("films/start.mp4")),
        "{files:?}"
    );
    assert!(
        files.contains(&PathBuf::from("films/round.webm")),
        "{files:?}"
    );
    // A film nobody names, somewhere films are not found, is not a theme's.
    put(src.path(), "films/stray.mp4", MP4);
    let why = install::check_tree(src.path()).unwrap_err();
    assert!(why.contains("films/stray.mp4"), "{why}");
}

#[test]
fn a_film_with_another_ending_or_body_is_refused() {
    for (rel, bytes, said) in [
        ("intro.avi", MP4, "intro.avi"),
        // review on #416: the wallpaper finds films by lowercase endings
        // only, so a capital one would be carried and never played.
        ("intro.MP4", MP4, "intro.MP4"),
        ("backgrounds/loops/forest.WebM", MKV, "forest.WebM"),
        ("loop.mov", MP4, "loop.mov"),
        ("backgrounds/loops/Forest.mp4", MP4, "Forest.mp4"),
        ("backgrounds/loops/x/forest.mp4", MP4, "forest.mp4"),
        // An ending that says film over a body that is not one.
        ("intro.mp4", b"#!/bin/sh\necho hi\n", "not an MP4"),
        ("loop.webm", MP4, "not a WebM"),
    ] {
        let src = tempfile::tempdir().unwrap();
        put(
            src.path(),
            "theme.json",
            manifest("bad", r#"{"kind":"still"}"#).as_bytes(),
        );
        put(src.path(), rel, bytes);
        let into = tempfile::tempdir().unwrap();
        let dest = into.path().join("bad");
        std::fs::create_dir(&dest).unwrap();
        // Refused by the strict look a copy is checked with...
        let why = install::check_tree(src.path()).unwrap_err();
        assert!(why.contains(said), "{rel}: {why}");
        // ...and left out of an install, which goes on (ADR 0398).
        let l = install::import(src.path(), &dest).unwrap();
        assert!(!dest.join(rel).exists(), "{rel} was copied");
        assert!(
            l.left_out.iter().any(|w| w.contains(said)),
            "{rel}: {:?}",
            l.left_out
        );
    }
}

#[test]
fn a_film_over_its_cap_is_refused_in_plain_words() {
    let src = tempfile::tempdir().unwrap();
    put(
        src.path(),
        "theme.json",
        manifest("big", r#"{"kind":"still"}"#).as_bytes(),
    );
    let f = std::fs::File::create(src.path().join("loop.mp4")).unwrap();
    f.set_len(install::MAX_FILM + 1).unwrap();
    let why = install::check_tree(src.path()).unwrap_err();
    assert!(why.contains("loop.mp4"), "{why}");
    assert!(
        why.contains("MiB"),
        "the cap in words a person reads: {why}"
    );
}

#[test]
fn a_linked_film_or_films_folder_is_refused() {
    let src = tempfile::tempdir().unwrap();
    put(
        src.path(),
        "theme.json",
        manifest("link", r#"{"kind":"still"}"#).as_bytes(),
    );
    let elsewhere = tempfile::tempdir().unwrap();
    put(elsewhere.path(), "forest.mp4", MP4);
    std::fs::create_dir_all(src.path().join("backgrounds")).unwrap();
    std::os::unix::fs::symlink(elsewhere.path(), src.path().join("backgrounds/loops")).unwrap();
    let why = install::check_tree(src.path()).unwrap_err();
    assert!(why.contains("symbolic link"), "{why}");
    let src = tempfile::tempdir().unwrap();
    put(
        src.path(),
        "theme.json",
        manifest("link", r#"{"kind":"still"}"#).as_bytes(),
    );
    std::os::unix::fs::symlink(
        elsewhere.path().join("forest.mp4"),
        src.path().join("intro.mp4"),
    )
    .unwrap();
    assert!(install::check_tree(src.path()).is_err());
}

/// `theme new --from` a theme that has films: the films a copy carries
/// are the ones `install` would carry, each a regular file inside the
/// folder; the manifest is copied as it is, so the names in it still find
/// them.
#[test]
fn a_copy_lists_the_films_it_carries() {
    let src = tempfile::tempdir().unwrap();
    theme_with_films(src.path());
    let films = install::film_files(src.path()).unwrap();
    assert_eq!(
        films,
        vec![
            PathBuf::from("backgrounds/intros/forest.mp4"),
            PathBuf::from("backgrounds/loops/forest.mkv"),
            PathBuf::from("intro.mp4"),
            PathBuf::from("loop.webm"),
        ]
    );
    let into = tempfile::tempdir().unwrap();
    for f in &films {
        install::copy_file(src.path(), into.path(), f).unwrap();
    }
    assert_eq!(std::fs::read(into.path().join("intro.mp4")).unwrap(), MP4);
}

/// review on #416: a small file's cap is said in a unit that is not zero.
#[test]
fn a_small_cap_is_said_in_kib() {
    let src = tempfile::tempdir().unwrap();
    put(
        src.path(),
        "theme.json",
        manifest("big", r#"{"kind":"still"}"#).as_bytes(),
    );
    let f = std::fs::File::create(src.path().join("README.md")).unwrap();
    f.set_len(install::MAX_FILE + 1).unwrap();
    let why = install::check_tree(src.path()).unwrap_err();
    assert!(why.contains("512 KiB"), "{why}");
    assert!(!why.contains("0 MiB"), "{why}");
}

/// review on #416: a film folder that cannot be read is said, never
/// passed over: a copy that left out a film its theme plays would say it
/// succeeded. Only a folder that is not there is no films.
#[test]
fn a_film_folder_that_cannot_be_read_is_said() {
    use std::os::unix::fs::PermissionsExt;
    let src = tempfile::tempdir().unwrap();
    theme_with_films(src.path());
    let loops = src.path().join("backgrounds/loops");
    std::fs::set_permissions(&loops, std::fs::Permissions::from_mode(0o111)).unwrap();
    // Root reads any folder; the case does not arise there.
    let readable = std::fs::read_dir(&loops).is_ok();
    let got = install::film_files(src.path());
    std::fs::set_permissions(&loops, std::fs::Permissions::from_mode(0o755)).unwrap();
    if readable {
        return;
    }
    let why = got.unwrap_err();
    assert!(why.contains("backgrounds/loops"), "{why}");
    // A theme with no film folders at all has no films there, and no error.
    let bare = tempfile::tempdir().unwrap();
    put(
        bare.path(),
        "theme.json",
        manifest("bare", r#"{"kind":"still"}"#).as_bytes(),
    );
    assert_eq!(
        install::film_files(bare.path()).unwrap(),
        Vec::<PathBuf>::new()
    );
}

/// ADR 0398 (Saman, 2026-12-31): an install never refuses a theme for what
/// else its folder holds. Notes, a GIF preview, a script, a link and a
/// picture named otherwise are left out and said; the theme's own files,
/// a JPEG preview among them (ADR 0404), are copied, an executable bit
/// dropped, and nothing is ever run.
#[test]
fn an_install_copies_the_theme_and_leaves_out_the_rest() {
    use std::os::unix::fs::PermissionsExt as _;
    let src = tempfile::tempdir().unwrap();
    put(
        src.path(),
        "theme.toml",
        b"name = \"moss\"\n\n[seed]\nbase = \"#141A17\"\ntext = \"#E6EEE8\"\naccent = \"#7FD1A0\"\n",
    );
    put(src.path(), "wallpapers/1-moss.jpg", b"jpeg");
    put(src.path(), "wallpapers/moss-big.jpg", b"jpeg");
    put(src.path(), "NOTES.md", b"my notes");
    put(src.path(), "preview.jpg", b"jpeg");
    put(src.path(), "preview.gif", b"gif");
    put(src.path(), "tools/make.sh", b"#!/bin/sh\necho hi\n");
    put(src.path(), "README.md", b"words");
    std::os::unix::fs::symlink("/etc/passwd", src.path().join("LICENSE")).unwrap();
    // A picture marked executable by the stick it came on.
    std::fs::set_permissions(
        src.path().join("wallpapers/1-moss.jpg"),
        std::fs::Permissions::from_mode(0o755),
    )
    .unwrap();
    let into = tempfile::tempdir().unwrap();
    let dest = into.path().join("moss");
    std::fs::create_dir(&dest).unwrap();
    let l = install::import(src.path(), &dest).unwrap();
    assert_eq!(
        l.files,
        [
            PathBuf::from("README.md"),
            PathBuf::from("preview.jpg"),
            PathBuf::from("theme.toml"),
            PathBuf::from("wallpapers/1-moss.jpg"),
        ]
    );
    let said = l.left_out.join("\n");
    for f in [
        "NOTES.md",
        "preview.gif",
        "tools/make.sh",
        "LICENSE",
        "wallpapers/moss-big.jpg",
    ] {
        assert!(said.contains(f), "{f} not said: {said}");
        assert!(
            std::fs::symlink_metadata(dest.join(f)).is_err(),
            "{f} copied"
        );
    }
    let mode = std::fs::metadata(dest.join("wallpapers/1-moss.jpg"))
        .unwrap()
        .permissions()
        .mode();
    assert_eq!(mode & 0o777, 0o644);
    // The theme itself reads, under its folder's name.
    let t = simurvan_theme::Theme::from_folder(&dest).unwrap();
    assert_eq!(t.name, "moss");
    assert_eq!(t.pictures.len(), 1);
    assert_eq!(
        t.preview,
        Some(dest.join("preview.jpg").display().to_string())
    );
}
