//! ADR 0358: the login screen's accent record. The greeter (the user
//! `greeter`, no homes) reads one tiny, root-owned record of colours; these
//! tests hold its schema, its contrast guard and how it is written.

#![allow(clippy::expect_used, clippy::unwrap_used)]

use simurvan_theme::Rgb;
use simurvan_theme::greeter_accent::{
    self as ga, FILE, GILT, MAX_BYTES, MIN_LIGHT_CONTRAST, MIN_MARK_CONTRAST, NIGHT, SAFFRON,
};
use std::os::unix::fs::{MetadataExt, PermissionsExt};

fn rgb(s: &str) -> Rgb {
    s.parse().expect("hex")
}

#[test]
fn a_readable_accent_is_kept_and_gets_a_readable_light() {
    for hex in ["#7AA2F7", "#E0995A", "#9ECE6A", "#C0A0FF", "#FFFFFF"] {
        let r = ga::record(rgb(hex));
        assert_eq!(r.accent, rgb(hex), "{hex} kept");
        assert!(!r.fallback, "{hex} is not a fallback");
        assert!(r.accent.contrast(NIGHT) >= MIN_MARK_CONTRAST, "{hex} mark");
        assert!(
            r.light.contrast(NIGHT) >= MIN_LIGHT_CONTRAST,
            "{hex}: light {} on the night is {:.2}",
            r.light,
            r.light.contrast(NIGHT)
        );
    }
}

#[test]
fn an_accent_that_fails_contrast_on_the_night_falls_back_to_saffron() {
    // Dark blue, the night itself, near-black red: under 3:1 on #1A1D24.
    for hex in ["#1F3A93", "#1A1D24", "#401010", "#000000", "#3B4252"] {
        assert!(rgb(hex).contrast(NIGHT) < MIN_MARK_CONTRAST, "{hex} is dim");
        let r = ga::record(rgb(hex));
        assert_eq!(r.accent, SAFFRON, "{hex} falls back");
        assert_eq!(r.light, GILT, "{hex} falls back to gilt");
        assert!(r.fallback);
    }
}

#[test]
fn saffron_is_todays_look_exactly() {
    let r = ga::record(SAFFRON);
    assert_eq!((r.accent, r.light), (SAFFRON, GILT));
    assert!(!r.fallback);
    // The palette is the login screen's (shell/greeter/Zafaran.js).
    assert_eq!(SAFFRON.to_string(), "#D9B66C");
    assert_eq!(GILT.to_string(), "#F0D79C");
    assert_eq!(NIGHT.to_string(), "#1A1D24");
}

#[test]
fn the_record_is_one_fixed_line() {
    let r = ga::record(rgb("#7aa2f7"));
    let j = ga::to_json(&r);
    assert!(j.starts_with("{\"version\":1,\"accent\":\"#7AA2F7\",\"light\":\"#"));
    assert!(j.ends_with("\"}\n"));
    assert!(j.len() <= MAX_BYTES);
    assert_eq!(ga::parse(j.as_bytes()), Some(r));
}

#[test]
fn parse_refuses_anything_but_the_fixed_schema() {
    let good = ga::to_json(&ga::record(rgb("#7AA2F7")));
    assert!(ga::parse(good.as_bytes()).is_some());
    let bad: Vec<String> = vec![
        String::new(),
        "{}".into(),
        good.replace("\"version\":1", "\"version\":2"),
        good.replace("#7AA2F7", "#7aa2f7"),
        good.replace("#7AA2F7", "red"),
        good.replace("#7AA2F7", "#7AA2F"),
        good.replace("#7AA2F7", "#7AA2F7\",\"path\":\"/home/x"),
        good.replace('{', "{ "),
        good.replace('\n', "\n\n"),
        format!("{good}{}", " ".repeat(MAX_BYTES)),
        // A record whose accent fails contrast is not one the helper writes.
        "{\"version\":1,\"accent\":\"#1F3A93\",\"light\":\"#FFFFFF\"}\n".into(),
        // Nor one whose light is unreadable.
        "{\"version\":1,\"accent\":\"#7AA2F7\",\"light\":\"#7AA2F7\"}\n".into(),
    ];
    for b in &bad {
        assert_eq!(ga::parse(b.as_bytes()), None, "refused: {b:?}");
    }
}

#[test]
fn write_is_atomic_0644_and_replaces() {
    let t = tempfile::tempdir().expect("tmp");
    let dir = t.path().join("greeter-accent");
    let r = ga::write(&dir, rgb("#7AA2F7")).expect("write");
    let path = dir.join(FILE);
    let bytes = std::fs::read(&path).expect("read");
    assert_eq!(ga::parse(&bytes), Some(r));
    let m = std::fs::metadata(&path).expect("meta");
    assert_eq!(m.permissions().mode() & 0o777, 0o644);
    let d = std::fs::metadata(&dir).expect("dir");
    assert_eq!(d.permissions().mode() & 0o777, 0o755);
    // The next person's accent replaces it; nothing else is left behind.
    let r2 = ga::write(&dir, rgb("#1F3A93")).expect("write 2");
    assert!(r2.fallback);
    let back = ga::parse(&std::fs::read(&path).expect("read")).expect("parse");
    assert_eq!((back.accent, back.light), (r2.accent, r2.light));
    let names: Vec<_> = std::fs::read_dir(&dir)
        .expect("ls")
        .map(|e| e.expect("e").file_name())
        .collect();
    assert_eq!(names, vec![std::ffi::OsString::from(FILE)]);
    assert_eq!(std::fs::metadata(&path).expect("m").uid(), d.uid());
}

#[test]
fn write_refuses_a_linked_or_open_directory_and_a_linked_file() {
    let t = tempfile::tempdir().expect("tmp");
    let real = t.path().join("real");
    std::fs::create_dir(&real).expect("mk");
    let link = t.path().join("link");
    std::os::unix::fs::symlink(&real, &link).expect("ln");
    assert!(ga::write(&link, rgb("#7AA2F7")).is_err(), "linked dir");

    let open = t.path().join("open");
    std::fs::create_dir(&open).expect("mk");
    std::fs::set_permissions(&open, std::fs::Permissions::from_mode(0o777)).expect("chmod");
    assert!(
        ga::write(&open, rgb("#7AA2F7")).is_err(),
        "writable by others"
    );

    let d = t.path().join("d");
    std::fs::create_dir(&d).expect("mk");
    std::fs::set_permissions(&d, std::fs::Permissions::from_mode(0o755)).expect("chmod");
    let target = t.path().join("elsewhere");
    std::os::unix::fs::symlink(&target, d.join(FILE)).expect("ln");
    // The link is replaced by the record (rename), never followed.
    ga::write(&d, rgb("#7AA2F7")).expect("write over link");
    assert!(!target.exists(), "the link's target was never written");
    assert!(
        !std::fs::symlink_metadata(d.join(FILE))
            .expect("m")
            .file_type()
            .is_symlink()
    );
}

#[test]
fn parse_hex_arg_is_strict() {
    assert_eq!(ga::parse_arg("#7AA2F7"), Some(rgb("#7AA2F7")));
    assert_eq!(ga::parse_arg("#7aa2f7"), Some(rgb("#7AA2F7")));
    for bad in [
        "7AA2F7",
        "#7AA2F",
        "#7AA2F7 ",
        "#GGGGGG",
        "",
        "#7AA2F7\n",
        "--dir=/",
    ] {
        assert_eq!(ga::parse_arg(bad), None, "{bad:?}");
    }
}
