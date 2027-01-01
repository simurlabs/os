//! theme.json v1 (ADR 0354): the manifest's checks, a person's theme over
//! a built-in one, the generator and the moving-wallpaper power rules.

#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::too_many_lines,
    clippy::assert_is_empty
)]

use simurvan_theme::generate;
use simurvan_theme::manifest::{self, Background};
use simurvan_theme::motion::{self, MotionInput, MotionMode, MotionPrefs};
use simurvan_theme::{Rgb, Variant};
use std::path::Path;

const GOOD: &str = r##"{
  "schema": 1,
  "name": "lajvard-night",
  "display_name": "Lajvard Night",
  "version": "1.0.0",
  "author": "Simurvan",
  "variant": "dark",
  "seed": { "accent": "#D9B66C", "base": "#16244F", "text": "#EEF1F8" },
  "colors": { "accent": "#D9B66C" },
  "background": {
    "kind": "shader",
    "shader": "lajvard-night",
    "params": { "density": 1.0, "nebula": 0.34, "speed": 1.0 },
    "intro": { "style": "kindle", "seconds": 2.4 },
    "period": 48,
    "still_at": 6.0
  },
  "motion": { "fps": 15, "scale": 0.5 }
}"##;

fn with(field: &str, value: &str) -> String {
    with_src(GOOD, field, value)
}

fn with_src(src: &str, field: &str, value: &str) -> String {
    let mut v: serde_json::Value = serde_json::from_str(src).unwrap();
    let mut at = &mut v;
    let parts: Vec<&str> = field.split('.').collect();
    for p in &parts[..parts.len() - 1] {
        at = at.get_mut(*p).unwrap();
    }
    let last = parts[parts.len() - 1];
    if value == "<gone>" {
        at.as_object_mut().unwrap().remove(last);
    } else {
        at[last] = serde_json::from_str(value).unwrap();
    }
    v.to_string()
}

fn errors(text: &str) -> Vec<String> {
    match manifest::parse(text) {
        Ok(m) => match m.to_theme() {
            Ok(_) => Vec::new(),
            Err(e) => e.iter().map(ToString::to_string).collect(),
        },
        Err(e) => e.iter().map(ToString::to_string).collect(),
    }
}

#[test]
fn a_good_manifest_reads_and_becomes_a_theme() {
    let m = manifest::parse(GOOD).unwrap();
    assert_eq!(m.name, "lajvard-night");
    assert_eq!(m.version, "1.0.0");
    assert!(matches!(m.background, Background::Shader { .. }));
    let t = m.to_theme().unwrap();
    assert_eq!(t.name, "lajvard-night");
    assert_eq!(t.variant, Variant::Dark);
    assert!(t.check().is_empty(), "{:?}", t.check());
    assert!(t.colors.text.contrast(t.colors.base) >= 7.0);
}

#[test]
fn every_error_names_its_field() {
    let cases = [
        ("schema", "2", "schema: "),
        ("name", "\"Bad Name\"", "name: "),
        ("version", "\"1.0\"", "version: "),
        ("version", "\"01.0.0\"", "version: "),
        ("display_name", "\"a;rm -rf\"", "display_name: "),
        ("author", "\"$(x)\"", "author: "),
        ("variant", "\"dim\"", "variant: "),
        ("seed.accent", "\"red\"", "seed.accent: "),
        ("seed.base", "<gone>", "seed.base: "),
        ("colors.nope", "\"#000000\"", "colors.nope: "),
        // ADR 0355 made `video` a kind; an unknown one is still refused.
        ("background.kind", "\"film\"", "background.kind: "),
        ("background.shader", "\"my-own\"", "background.shader: "),
        (
            "background.params.speed",
            "9",
            "background.params.speed: must be 0.25–2",
        ),
        (
            "background.params.glitter",
            "1",
            "background.params.glitter: ",
        ),
        ("background.period", "1", "background.period: "),
        ("background.still_at", "99", "background.still_at: "),
        (
            "background.intro.seconds",
            "30",
            "background.intro.seconds: ",
        ),
        (
            "background.intro.style",
            "\"spin\"",
            "background.intro.style: ",
        ),
        ("motion.fps", "120", "motion.fps: "),
        ("motion.scale", "0", "motion.scale: "),
        ("motion.battery_fps", "60", "motion.battery_fps: "),
        (
            "motion.still_below_percent",
            "101",
            "motion.still_below_percent: ",
        ),
        ("extra", "1", "extra: "),
        // Greptile on #414: a present but empty string is checked too.
        ("version", "\"\"", "version: "),
        ("author", "\"\"", "author: "),
        ("display_name", "\"\"", "display_name: "),
        ("name", "\"\"", "name: "),
    ];
    for (field, value, want) in cases {
        let got = errors(&with(field, value));
        assert!(
            got.iter().any(|e| e.starts_with(want)),
            "{field}={value}: wanted `{want}…`, got {got:?}"
        );
    }
}

// ADR 0381: a manifest that reads is no longer refused for how it reads;
// the check says it, with the pair and its fix, and the theme is worn
// with a notice (or refused when system.toml's theme.strict is on).
#[test]
fn unreadable_colours_are_said_by_the_check_not_refused_at_load() {
    let text = with("seed.text", "\"#16244F\"");
    let text = with_in(&text, "colors.text", "\"#1A2852\"");
    assert!(errors(&text).is_empty(), "{:?}", errors(&text));
    let t = manifest::parse(&text).unwrap().to_theme().unwrap();
    assert!(!t.check().is_empty());
    let failing = simurvan_theme::readability::failing(&t);
    assert!(
        failing
            .iter()
            .any(|f| f.role_pair().starts_with("text on ") && f.ratio < 4.5),
        "{failing:?}"
    );
    assert!(!simurvan_theme::readability::high_readability(&t));
}

fn with_in(src: &str, field: &str, value: &str) -> String {
    let mut v: serde_json::Value = serde_json::from_str(src).unwrap();
    let (obj, key) = field.split_once('.').unwrap();
    v[obj][key] = serde_json::from_str(value).unwrap();
    v.to_string()
}

#[test]
fn a_still_background_names_a_picture_in_the_folder() {
    let still = r#"{"kind":"still","path":"wallpapers/1-forest.jpg"}"#;
    assert!(errors(&with("background", still)).is_empty());
    for bad in [
        r#"{"kind":"still","path":"/etc/passwd"}"#,
        r#"{"kind":"still","path":"wallpapers/../../x.jpg"}"#,
        r#"{"kind":"still","path":"wallpapers/1-a b.jpg"}"#,
    ] {
        let got = errors(&with("background", bad));
        assert!(
            got.iter().any(|e| e.starts_with("background.path: ")),
            "{bad}: {got:?}"
        );
    }
    let colour = r#"{"kind":"still"}"#;
    assert!(errors(&with("background", colour)).is_empty());
}

#[test]
fn a_manifest_written_reads_back_the_same() {
    let m = manifest::parse(GOOD).unwrap();
    let again = manifest::parse(&m.to_json()).unwrap();
    assert_eq!(m, again);
}

fn write(dir: &Path, rel: &str, text: &str) {
    let p = dir.join(rel);
    std::fs::create_dir_all(p.parent().unwrap()).unwrap();
    std::fs::write(p, text).unwrap();
}

fn named(name: &str, display: &str) -> String {
    let t = with("name", &format!("\"{name}\""));
    with_src(&t, "display_name", &format!("\"{display}\""))
}

#[test]
fn a_persons_theme_of_a_built_in_name_wears_over_it() {
    let own = tempfile::tempdir().unwrap();
    write(own.path(), "night/theme.json", &named("night", "My Night"));
    let r = simurvan_theme::resolve_in(Some(own.path()), None, "night")
        .unwrap()
        .unwrap();
    assert_eq!(r.theme.display_name, "My Night");
    assert!(r.over_builtin);
    assert!(r.own_error.is_none());
    assert_eq!(simurvan_theme::own_names_in(own.path()), vec!["night"]);
}

#[test]
fn a_broken_override_falls_back_to_the_built_in_and_says_why() {
    let own = tempfile::tempdir().unwrap();
    let broken = with_src(&named("night", "My Night"), "background.params.speed", "9");
    write(own.path(), "night/theme.json", &broken);
    let r = simurvan_theme::resolve_in(Some(own.path()), None, "night")
        .unwrap()
        .unwrap();
    assert_eq!(r.theme.display_name, "Night");
    assert!(r.theme.dir.is_none(), "the built-in one");
    let why = r.own_error.unwrap();
    assert!(
        why.contains("background.params.speed: must be 0.25–2"),
        "{why}"
    );
}

#[test]
fn a_broken_theme_of_ones_own_without_a_built_in_is_an_error() {
    let own = tempfile::tempdir().unwrap();
    write(
        own.path(),
        "forest/theme.json",
        &with_src(&named("forest", "Forest"), "version", "\"x\""),
    );
    let r = simurvan_theme::resolve_in(Some(own.path()), None, "forest").unwrap();
    assert!(r.is_err());
}

#[test]
fn colors_toml_themes_keep_working_beside_manifests() {
    let own = tempfile::tempdir().unwrap();
    let src = simurvan_theme::BUILTIN
        .iter()
        .find(|(n, _)| *n == "sunset")
        .unwrap()
        .1
        .replace("name = \"sunset\"", "name = \"dusk\"");
    write(own.path(), "dusk/colors.toml", &src);
    let r = simurvan_theme::resolve_in(Some(own.path()), None, "dusk")
        .unwrap()
        .unwrap();
    assert_eq!(r.theme.name, "dusk");
    assert!(!r.over_builtin);
    // A folder with both reads theme.json.
    write(own.path(), "dusk/theme.json", &named("dusk", "Dusk Two"));
    let r = simurvan_theme::resolve_in(Some(own.path()), None, "dusk")
        .unwrap()
        .unwrap();
    assert_eq!(r.theme.display_name, "Dusk Two");
}

/// ADR 0398: the folder's name is the theme's, whatever its file says, so
/// a folder renamed or copied under another name is that theme at once.
#[test]
fn a_manifest_named_otherwise_than_its_folder_takes_the_folders_name() {
    let own = tempfile::tempdir().unwrap();
    write(own.path(), "forest/theme.json", &named("other", "Other"));
    let r = simurvan_theme::resolve_in(Some(own.path()), None, "forest")
        .unwrap()
        .unwrap();
    assert_eq!(r.theme.name, "forest");
    assert_eq!(r.theme.display_name, "Other");
    assert!(simurvan_theme::resolve_in(Some(own.path()), None, "other").is_none());
}

fn lcg(state: &mut u64) -> u8 {
    *state = state
        .wrapping_mul(6_364_136_223_846_793_005)
        .wrapping_add(1);
    (*state >> 33).to_le_bytes()[0]
}

#[test]
fn every_seed_grows_a_theme_that_reads() {
    let mut s = 7_u64;
    for i in 0..300 {
        let seed = Rgb(lcg(&mut s), lcg(&mut s), lcg(&mut s));
        let variant = if i % 2 == 0 {
            Variant::Dark
        } else {
            Variant::Light
        };
        let m = generate::from_seed("grown", seed, None, variant);
        let t = m
            .to_theme()
            .unwrap_or_else(|e| panic!("{seed} {variant:?}: {e:?}"));
        let c = &t.colors;
        for g in [c.base, c.surface, c.raised] {
            assert!(
                c.text.contrast(g) >= 7.0,
                "{seed}: text {}",
                c.text.contrast(g)
            );
            assert!(c.accent.contrast(g) >= 4.5, "{seed}: accent");
        }
        assert!(t.check().is_empty(), "{seed}: {:?}", t.check());
    }
}

#[test]
fn an_image_gives_its_most_vivid_colour_as_the_accent() {
    // Mostly dark blue, a fifth saffron, a little grey.
    let mut px = vec![Rgb(0x16, 0x24, 0x4F); 600];
    px.extend(vec![Rgb(0xD9, 0xB6, 0x6C); 200]);
    px.extend(vec![Rgb(0x80, 0x80, 0x80); 200]);
    let (accent, base) = generate::seeds_from_pixels(&px);
    assert!(accent.contrast(Rgb(0xD9, 0xB6, 0x6C)) < 1.2, "{accent}");
    assert!(base.contrast(Rgb(0x16, 0x24, 0x4F)) < 1.3, "{base}");
    let m = generate::from_seed("img", accent, Some(base), Variant::Dark);
    assert!(m.to_theme().is_ok());
    assert_eq!(
        generate::seeds_from_pixels(&[]),
        generate::seeds_from_pixels(&[])
    );
}

#[test]
fn the_moving_wallpaper_follows_the_power_rules() {
    let p = MotionPrefs::default();
    let plugged = MotionInput::default();
    let battery = |pct: u8| MotionInput {
        on_battery: true,
        battery_percent: Some(pct),
        ..MotionInput::default()
    };
    let table: Vec<(&str, MotionInput, MotionMode)> = vec![
        (
            "plugged in",
            plugged,
            MotionMode::Moving {
                fps: 15,
                scale: 0.5,
            },
        ),
        (
            "battery 80%",
            battery(80),
            MotionMode::Moving {
                fps: 5,
                scale: 1.0 / 3.0,
            },
        ),
        (
            "battery 20%",
            battery(20),
            MotionMode::Moving {
                fps: 5,
                scale: 1.0 / 3.0,
            },
        ),
        ("battery 19%", battery(19), MotionMode::Still),
        (
            "battery, level unknown",
            MotionInput {
                on_battery: true,
                ..MotionInput::default()
            },
            MotionMode::Moving {
                fps: 5,
                scale: 1.0 / 3.0,
            },
        ),
        (
            "power saver",
            MotionInput {
                power_saver: true,
                ..MotionInput::default()
            },
            MotionMode::Still,
        ),
        (
            "reduce motion",
            MotionInput {
                reduced_motion: true,
                ..MotionInput::default()
            },
            MotionMode::Still,
        ),
        (
            "still chosen",
            MotionInput {
                still_chosen: true,
                ..MotionInput::default()
            },
            MotionMode::Still,
        ),
        (
            "covered",
            MotionInput {
                covered: true,
                ..MotionInput::default()
            },
            MotionMode::Frozen,
        ),
        (
            "covered on battery",
            MotionInput {
                covered: true,
                ..battery(50)
            },
            MotionMode::Frozen,
        ),
        (
            "locked",
            MotionInput {
                locked_or_idle: true,
                ..MotionInput::default()
            },
            MotionMode::Stopped,
        ),
        (
            "locked, power saver",
            MotionInput {
                locked_or_idle: true,
                power_saver: true,
                ..MotionInput::default()
            },
            MotionMode::Stopped,
        ),
    ];
    for (what, input, want) in table {
        assert_eq!(motion::decide(&p, &input), want, "{what}");
    }
}

/// Greptile on #414: `SemVer` 2.0.0's own rules, pre-release and build.
#[test]
fn versions_follow_semver() {
    for good in [
        "1.0.0",
        "0.1.0",
        "10.20.30",
        "1.0.0-rc-1",
        "1.0.0-alpha.1",
        "1.0.0-0.3.7",
        "1.0.0+build.1",
        "1.0.0-beta+exp.sha.5114f85",
    ] {
        assert!(manifest::version_ok(good), "{good}");
    }
    for bad in [
        "",
        "1",
        "1.0",
        "01.0.0",
        "1.0.0-",
        "1.0.0-a..b",
        "1.0.0-01",
        "1.0.0+",
        "1.0.0+a..b",
        "1.0.0-a_b",
        "1.0.0 ",
        "v1.0.0",
    ] {
        assert!(!manifest::version_ok(bad), "{bad}");
    }
}

/// Greptile on #414: a still with no path is the base colour, even with
/// pictures in the folder.
#[test]
fn a_still_without_a_path_is_the_base_colour() {
    let own = tempfile::tempdir().unwrap();
    write(
        own.path(),
        "forest/theme.json",
        &with_src(
            &named("forest", "Forest"),
            "background",
            r#"{"kind":"still"}"#,
        ),
    );
    write(own.path(), "forest/wallpapers/1-forest.jpg", "x");
    let t = simurvan_theme::resolve_in(Some(own.path()), None, "forest")
        .unwrap()
        .unwrap()
        .theme;
    assert_eq!(t.picture_path(), None);
    // Greptile on #414: the folder's pictures stay the theme's, so a copy
    // keeps them; only what is shown follows the manifest.
    assert_eq!(t.pictures.len(), 1);
    write(
        own.path(),
        "forest/theme.json",
        &with_src(
            &named("forest", "Forest"),
            "background",
            r#"{"kind":"still","path":"wallpapers/1-forest.jpg"}"#,
        ),
    );
    let t = simurvan_theme::resolve_in(Some(own.path()), None, "forest")
        .unwrap()
        .unwrap()
        .theme;
    assert!(
        t.picture_path()
            .unwrap()
            .ends_with("/forest/wallpapers/1-forest.jpg")
    );
}

/// Greptile on #414: an earlier name finds one's own theme of the name it
/// became.
#[test]
fn an_earlier_name_finds_ones_own_over_the_built_in() {
    let own = tempfile::tempdir().unwrap();
    write(own.path(), "night/theme.json", &named("night", "My Night"));
    let r = simurvan_theme::resolve_in(Some(own.path()), None, "shab")
        .unwrap()
        .unwrap();
    assert_eq!(r.theme.display_name, "My Night");
    assert!(r.over_builtin);
}

/// review on #414: a path part that is not UTF-8 is refused, never
/// dropped before the allow-list (`wallpapers/<?>/1-a.jpg` is no
/// `wallpapers/1-a.jpg`).
#[test]
fn a_path_part_that_is_not_utf8_is_refused() {
    use std::ffi::OsStr;
    use std::os::unix::ffi::OsStrExt as _;
    let src = tempfile::tempdir().unwrap();
    write(src.path(), "theme.json", &named("odd", "Odd"));
    let bad = src
        .path()
        .join("wallpapers")
        .join(OsStr::from_bytes(b"\xff"));
    std::fs::create_dir_all(&bad).unwrap();
    std::fs::write(bad.join("1-a.jpg"), b"x").unwrap();
    let why = simurvan_theme::install::check_tree(src.path()).unwrap_err();
    assert!(why.contains("refused"), "{why}");
}

/// review on #414: an install reads each file once, through the handle
/// it checked (no link followed, regular, not executable, within its
/// size), and the copy it made is what is checked again and kept: a
/// source changed after the look cannot slip past it.
#[test]
fn an_import_copies_only_what_it_checked_and_checks_the_copy() {
    use std::os::unix::fs::PermissionsExt as _;
    let src = tempfile::tempdir().unwrap();
    write(src.path(), "theme.json", &named("calm", "Calm"));
    write(src.path(), "wallpapers/1-calm.jpg", "jpg");
    write(src.path(), "README.md", "words");
    let into = tempfile::tempdir().unwrap();
    let dest = into.path().join("calm");
    std::fs::create_dir(&dest).unwrap();
    let files = simurvan_theme::install::import(src.path(), &dest)
        .unwrap()
        .files;
    assert_eq!(
        files,
        simurvan_theme::install::check_tree(&dest).unwrap(),
        "the copy holds exactly what was imported"
    );
    for f in &files {
        let mode = std::fs::metadata(dest.join(f))
            .unwrap()
            .permissions()
            .mode();
        assert_eq!(mode & 0o777, 0o644, "{}", f.display());
    }
    // A file over its size is refused while it is read, whatever its
    // size looked like before.
    let big = tempfile::tempdir().unwrap();
    write(big.path(), "theme.json", &named("big", "Big"));
    std::fs::write(
        big.path().join("README.md"),
        vec![b'a'; usize::try_from(simurvan_theme::install::MAX_FILE).unwrap() + 1],
    )
    .unwrap();
    let dest = into.path().join("big");
    std::fs::create_dir(&dest).unwrap();
    // ADR 0398: a file over its size is left out, and said; the theme
    // is installed without it.
    let l = simurvan_theme::install::import(big.path(), &dest).unwrap();
    assert!(!dest.join("README.md").exists());
    assert!(l.left_out.iter().any(|w| w.contains("README.md")), "{l:?}");
    // A link is refused, never followed.
    let link = tempfile::tempdir().unwrap();
    write(link.path(), "theme.json", &named("link", "Link"));
    std::os::unix::fs::symlink("/etc/passwd", link.path().join("README.md")).unwrap();
    let dest = into.path().join("link");
    std::fs::create_dir(&dest).unwrap();
    let l = simurvan_theme::install::import(link.path(), &dest).unwrap();
    assert!(std::fs::symlink_metadata(dest.join("README.md")).is_err());
    assert!(
        l.left_out.iter().any(|w| w.contains("symbolic link")),
        "{l:?}"
    );
}

/// review on #414: where a person's own theme is, as one answer that
/// lookup and removal both use: a folder holding a theme file, else the
/// single `<name>.toml`; a folder with no theme file in it is not one.
#[test]
fn a_persons_theme_is_found_in_one_place() {
    use simurvan_theme::OwnSource;
    let dir = tempfile::tempdir().unwrap();
    write(dir.path(), "stray/notes.txt", "keep");
    let night = simurvan_theme::BUILTIN
        .iter()
        .find(|(n, _)| *n == "night")
        .map(|(_, s)| s.replace("name = \"night\"", "name = \"stray\""))
        .unwrap();
    write(dir.path(), "stray.toml", &night);
    assert_eq!(
        simurvan_theme::own_source(dir.path(), "stray"),
        Some(OwnSource::File(dir.path().join("stray.toml")))
    );
    write(dir.path(), "stray/theme.json", &named("stray", "Stray"));
    assert_eq!(
        simurvan_theme::own_source(dir.path(), "stray"),
        Some(OwnSource::Folder(dir.path().join("stray")))
    );
    assert_eq!(simurvan_theme::own_source(dir.path(), "none"), None);
}
