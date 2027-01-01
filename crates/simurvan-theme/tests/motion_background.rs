//! Moving backgrounds (ADR 0355): the one decision table shared with the
//! shell, the built-in themes' manifests and their looks, films found in a
//! theme's folder without being named, and the plan the shell is given.

#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::too_many_lines,
    clippy::float_cmp,
    clippy::many_single_char_names
)]

use serde_json::Value;
use simurvan_theme::background::{self, Kind};
use simurvan_theme::manifest::{self, Background};
use simurvan_theme::motion::{self, MotionInput, MotionMode, MotionPrefs};
use simurvan_theme::{Theme, render};
use std::path::Path;

const TABLE: &str = include_str!("../../../tests/data/motion_decide.json");

fn prefs_from(v: &Value) -> MotionPrefs {
    let u = |k: &str| u8::try_from(v[k].as_u64().unwrap()).unwrap();
    MotionPrefs {
        fps: u("fps"),
        scale: v["scale"].as_f64().unwrap(),
        battery_fps: u("battery_fps"),
        battery_scale: v["battery_scale"].as_f64().unwrap(),
        still_below_percent: u("still_below_percent"),
    }
}

#[test]
fn one_table_for_rust_and_the_shell() {
    let t: Value = serde_json::from_str(TABLE).unwrap();
    let base = prefs_from(&t["prefs"]);
    assert_eq!(
        base,
        MotionPrefs::default(),
        "the table's prefs are the defaults"
    );
    let cases = t["cases"].as_array().unwrap();
    assert!(cases.len() >= 15);
    for c in cases {
        let name = c["name"].as_str().unwrap();
        let p = c.get("prefs").map_or(base, prefs_from);
        let i = &c["input"];
        let b = |k: &str| i.get(k).and_then(Value::as_bool).unwrap_or(false);
        for k in i.as_object().unwrap().keys() {
            assert!(
                [
                    "on_battery",
                    "battery_percent",
                    "power_saver",
                    "reduced_motion",
                    "still_chosen",
                    "covered",
                    "locked_or_idle",
                    "battery_full_motion"
                ]
                .contains(&k.as_str()),
                "{name}: unknown input {k}"
            );
        }
        let input = MotionInput {
            on_battery: b("on_battery"),
            battery_percent: i
                .get("battery_percent")
                .and_then(Value::as_u64)
                .map(|x| u8::try_from(x).unwrap()),
            power_saver: b("power_saver"),
            reduced_motion: b("reduced_motion"),
            still_chosen: b("still_chosen"),
            covered: b("covered"),
            locked_or_idle: b("locked_or_idle"),
            battery_full_motion: b("battery_full_motion"),
        };
        let got = motion::decide(&p, &input);
        let w = &c["want"];
        match w["mode"].as_str().unwrap() {
            "moving" => match got {
                MotionMode::Moving { fps, scale } => {
                    assert_eq!(u64::from(fps), w["fps"].as_u64().unwrap(), "{name}");
                    assert!(
                        (scale - w["scale"].as_f64().unwrap()).abs() < 1e-9,
                        "{name}"
                    );
                }
                other => panic!("{name}: got {other:?}"),
            },
            "frozen" => assert_eq!(got, MotionMode::Frozen, "{name}"),
            "still" => assert_eq!(got, MotionMode::Still, "{name}"),
            "stopped" => assert_eq!(got, MotionMode::Stopped, "{name}"),
            m => panic!("{name}: unknown mode {m}"),
        }
    }
}

#[test]
fn built_in_looks_are_saman_s_mapping() {
    // ADR 0363: every built-in loop stays at 15 frames a second; Saman's
    // measurement found the moving wallpaper within noise of the still, so
    // fewer frames (a change in how it looks) were not taken.
    let want = [
        ("lapis", "lajvard-night", 0.5, 15),
        ("porcelain", "chini-tiles", 0.75, 15),
        ("night", "abrisham-silk", 0.5, 15),
    ];
    let moving = simurvan_theme::BUILTIN
        .iter()
        .filter(|(n, _)| background::builtin_manifest_in(None, n).is_some())
        .count();
    assert_eq!(moving, want.len());
    for (name, shader, scale, fps) in want {
        let m = background::builtin_manifest_in(None, name).expect(name);
        assert_eq!(m.name, name);
        match &m.background {
            Background::Shader {
                shader: s, intro, ..
            } => {
                assert_eq!(s, shader, "{name}");
                assert!((intro.seconds - 2.4).abs() < 1e-9, "{name}: 2.4 s intro");
            }
            other => panic!("{name}: {other:?}"),
        }
        assert_eq!(m.motion.fps, fps, "{name}");
        assert!((m.motion.scale - scale).abs() < 1e-9, "{name}");
        assert_eq!(m.motion.battery_fps, 5, "{name}");
        assert!((m.motion.battery_scale - 1.0 / 3.0).abs() < 1e-9, "{name}");
        // The manifest's colours are the built-in's, exactly: one look.
        let builtin = simurvan_theme::builtin(name).unwrap().unwrap();
        let grown = m.to_theme().unwrap();
        assert_eq!(
            serde_json::to_value(&builtin.colors).unwrap(),
            serde_json::to_value(&grown.colors).unwrap(),
            "themes/{name}/theme.toml: [background]'s theme is the same theme"
        );
        assert_eq!(builtin.variant, grown.variant, "{name}");
        // The plan the shell gets for the built-in.
        let plan = background::plan_in(&builtin, None);
        match plan.kind {
            Kind::Shader { shader: s, .. } => assert_eq!(s, shader),
            other => panic!("{name}: {other:?}"),
        }
    }
    let sunset = simurvan_theme::builtin("sunset").unwrap().unwrap();
    assert_eq!(background::plan_in(&sunset, None).kind, Kind::Still);
}

#[test]
fn installed_manifest_first_embedded_as_fallback() {
    let share = tempfile::tempdir().unwrap();
    // ADR 0400: the installed folder's theme.toml first.
    let toml = simurvan_theme::BUILTIN
        .iter()
        .find(|(n, _)| *n == "night")
        .unwrap()
        .1
        .replace("fps = 15", "fps = 12");
    std::fs::create_dir_all(share.path().join("night")).unwrap();
    std::fs::write(share.path().join("night/theme.toml"), &toml).unwrap();
    let m = background::builtin_manifest_in(Some(share.path()), "night").unwrap();
    assert_eq!(m.motion.fps, 12, "the installed theme.toml is read");
    std::fs::remove_file(share.path().join("night/theme.toml")).unwrap();
    // For one release, a theme.json installed before (ADR 0355).
    let night = NIGHT_JSON;
    let slower = night.replace("\"fps\": 15", "\"fps\": 10");
    std::fs::create_dir_all(share.path().join("night")).unwrap();
    std::fs::write(share.path().join("night/theme.json"), &slower).unwrap();
    let m = background::builtin_manifest_in(Some(share.path()), "night").unwrap();
    assert_eq!(m.motion.fps, 10, "the installed copy is read");
    // A broken or foreign installed copy falls back to the embedded one.
    std::fs::write(share.path().join("night/theme.json"), "{ broken").unwrap();
    let m = background::builtin_manifest_in(Some(share.path()), "night").unwrap();
    assert_eq!(m.motion.fps, 15);
    let foreign = night.replace("\"name\": \"night\"", "\"name\": \"lapis\"");
    std::fs::write(share.path().join("night/theme.json"), foreign).unwrap();
    let m = background::builtin_manifest_in(Some(share.path()), "night").unwrap();
    assert_eq!(m.name, "night");
    assert!(background::builtin_manifest_in(Some(share.path()), "sunset").is_none());
}

/// Night's theme.json as it was installed before ADR 0400.
const NIGHT_JSON: &str = include_str!("fixtures/night.theme.json");

fn video_manifest(bg: &str) -> String {
    let night = NIGHT_JSON;
    let mut v: Value = serde_json::from_str(night).unwrap();
    v["name"] = Value::from("mine");
    v["background"] = serde_json::from_str(bg).unwrap();
    v.to_string()
}

#[test]
fn video_kind_is_checked() {
    let ok = manifest::parse(&video_manifest(
        r#"{"kind":"video","intro":"intro.mp4","loop":"films/loop.webm"}"#,
    ))
    .unwrap();
    assert_eq!(
        ok.background,
        Background::Video {
            intro: Some("intro.mp4".into()),
            looped: Some("films/loop.webm".into()),
            path: None
        }
    );
    // Round trip.
    let again = manifest::parse(&ok.to_json()).unwrap();
    assert_eq!(again.background, ok.background);
    let loop_only =
        manifest::parse(&video_manifest(r#"{"kind":"video","loop":"loop.mkv"}"#)).unwrap();
    assert!(matches!(
        loop_only.background,
        Background::Video { intro: None, .. }
    ));
    for (bg, field) in [
        (r#"{"kind":"video"}"#, "background.loop"),
        (r#"{"kind":"video","loop":"loop.gif"}"#, "background.loop"),
        (
            r#"{"kind":"video","loop":"../loop.mp4"}"#,
            "background.loop",
        ),
        (
            r#"{"kind":"video","loop":"/tmp/loop.mp4"}"#,
            "background.loop",
        ),
        (
            r#"{"kind":"video","intro":".hidden.mp4"}"#,
            "background.intro",
        ),
        (
            r#"{"kind":"video","loop":"loop.mp4","shader":"chini-tiles"}"#,
            "background.shader",
        ),
        (
            r#"{"kind":"shader","shader":"chini-tiles","loop":"loop.mp4"}"#,
            "background.loop",
        ),
        (r#"{"kind":"still","loop":"loop.mp4"}"#, "background.loop"),
        (r#"{"kind":"film"}"#, "background.kind"),
    ] {
        let e = manifest::parse(&video_manifest(bg)).expect_err(bg);
        assert!(e.iter().any(|f| f.path == field), "{bg}: {e:?}");
    }
    assert!(manifest::video_path_ok("backgrounds/loops/forest.MP4"));
    assert!(!manifest::video_path_ok("loop"));
}

fn own_theme(dir: &Path, bg: &str) -> std::path::PathBuf {
    let folder = dir.join("mine");
    std::fs::create_dir_all(&folder).unwrap();
    std::fs::write(folder.join("theme.json"), video_manifest(bg)).unwrap();
    folder
}

fn touch(p: &Path) {
    std::fs::create_dir_all(p.parent().unwrap()).unwrap();
    std::fs::write(p, b"film").unwrap();
}

#[test]
fn films_are_found_without_being_named() {
    let dir = tempfile::tempdir().unwrap();
    // A copy of Night (a shader) with films dropped in: the films play.
    let folder = own_theme(dir.path(), r#"{"kind":"shader","shader":"abrisham-silk"}"#);
    let t = Theme::from_folder(&folder).unwrap();
    assert!(matches!(
        background::plan_in(&t, None).kind,
        Kind::Shader { .. }
    ));
    touch(&folder.join("intro.mp4"));
    touch(&folder.join("loop.webm"));
    let t = Theme::from_folder(&folder).unwrap();
    let plan = background::plan_in(&t, None);
    assert_eq!(plan.kind, Kind::Video, "a film comes before a shader");
    assert_eq!(
        plan.films.intro.as_deref(),
        Some(folder.join("intro.mp4").to_str().unwrap())
    );
    assert_eq!(
        plan.films.looped.as_deref(),
        Some(folder.join("loop.webm").to_str().unwrap())
    );
    // mp4 before webm before mkv.
    touch(&folder.join("loop.mkv"));
    touch(&folder.join("loop.mp4"));
    let plan = background::plan_in(&Theme::from_folder(&folder).unwrap(), None);
    assert!(plan.films.looped.unwrap().ends_with("loop.mp4"));
    // A link is never a film.
    std::fs::remove_file(folder.join("intro.mp4")).unwrap();
    std::os::unix::fs::symlink("/etc/hostname", folder.join("intro.mp4")).unwrap();
    let plan = background::plan_in(&Theme::from_folder(&folder).unwrap(), None);
    assert_eq!(plan.films.intro, None);
}

#[test]
fn films_for_one_picture_match_its_stem() {
    let dir = tempfile::tempdir().unwrap();
    let folder = own_theme(dir.path(), r#"{"kind":"still"}"#);
    // A picture with a number: films are named for its stem.
    touch(&folder.join("wallpapers/1-forest.jpg"));
    touch(&folder.join("backgrounds/loops/forest.mp4"));
    touch(&folder.join("backgrounds/intros/forest.webm"));
    touch(&folder.join("backgrounds/loops/desert.mp4")); // no such picture
    let t = Theme::from_folder(&folder).unwrap();
    let plan = background::plan_in(&t, None);
    assert_eq!(plan.kind, Kind::Video);
    assert!(plan.films.is_empty());
    let forest = plan.films_by_stem.get("forest").expect("forest's films");
    assert!(
        forest
            .looped
            .as_deref()
            .unwrap()
            .ends_with("backgrounds/loops/forest.mp4")
    );
    assert!(
        forest
            .intro
            .as_deref()
            .unwrap()
            .ends_with("backgrounds/intros/forest.webm")
    );
    assert!(!plan.films_by_stem.contains_key("desert"));
    assert_eq!(
        background::picture_stem("/x/wallpapers/12-sea-cliff.jpg").unwrap(),
        "sea-cliff"
    );
    assert_eq!(
        background::picture_stem("/usr/share/simurvan/wallpapers/forest.jpg").unwrap(),
        "forest"
    );
}

/// Greptile on #416: the films a picture plays, chosen once in Rust as the
/// shell's `MotionLogic.films()` chooses them: the picture's own (by its
/// stem), else the theme's own over the theme's own picture (ADR 0414),
/// else none.
#[test]
fn the_film_a_picture_plays_is_chosen_as_the_shell_chooses_it() {
    let dir = tempfile::tempdir().unwrap();
    let folder = own_theme(dir.path(), r#"{"kind":"still"}"#);
    touch(&folder.join("wallpapers/1-forest.jpg"));
    touch(&folder.join("wallpapers/2-sea.jpg"));
    touch(&folder.join("backgrounds/loops/forest.mp4"));
    let t = Theme::from_folder(&folder).unwrap();
    let plan = background::plan_in(&t, None);
    let forest = folder.join("wallpapers/1-forest.jpg");
    let sea = folder.join("wallpapers/2-sea.jpg");
    assert_eq!(
        plan.films_for(forest.to_str()),
        plan.films_by_stem.get("forest"),
        "a picture's own film first"
    );
    assert_eq!(plan.films_for(sea.to_str()), None, "no theme film: none");
    assert_eq!(plan.films_for(None), None);
    touch(&folder.join("intro.mp4"));
    let plan = background::plan_in(&Theme::from_folder(&folder).unwrap(), None);
    // This theme's still has no path: its own picture is its colour, so
    // its film plays there, and never over a picture chosen (ADR 0414).
    assert_eq!(plan.picture, None);
    assert_eq!(
        plan.films_for(sea.to_str()),
        None,
        "the theme's own plays over the theme's own picture alone"
    );
    assert_eq!(plan.films_for(None), Some(&plan.films));
    assert_eq!(
        plan.films_for(forest.to_str()),
        plan.films_by_stem.get("forest"),
        "the theme's own never covers a picture with its own"
    );
}

/// ADR 0414 (Saman, 2027-01-01, on his own Tokyo Night): a theme's own
/// film plays over the theme's own picture alone. Another of its pictures,
/// chosen on the Appearance page or in the wallpaper changer, is shown
/// still; a picture with a film of its own still plays that.
#[test]
fn the_theme_film_plays_over_its_own_picture_alone() {
    let dir = tempfile::tempdir().unwrap();
    let folder = dir.path().join("mine");
    for f in [
        "wallpapers/1-moonlit-canal.jpg",
        "wallpapers/3-snow-gate.jpg",
        "wallpapers/4-lantern-lane.jpg",
        "backgrounds/loops/lantern-lane.mp4",
        "loop.mp4",
    ] {
        touch(&folder.join(f));
    }
    std::fs::write(
        folder.join("theme.json"),
        video_manifest(r#"{"kind":"still","path":"wallpapers/1-moonlit-canal.jpg"}"#),
    )
    .unwrap();
    let t = Theme::from_folder(&folder).unwrap();
    let plan = background::plan_in(&t, None);
    let canal = folder.join("wallpapers/1-moonlit-canal.jpg");
    let snow = folder.join("wallpapers/3-snow-gate.jpg");
    let lantern = folder.join("wallpapers/4-lantern-lane.jpg");
    assert_eq!(plan.picture.as_deref(), canal.to_str());
    assert_eq!(plan.films_for(canal.to_str()), Some(&plan.films));
    assert_eq!(plan.films_for(None), Some(&plan.films));
    assert_eq!(
        plan.films_for(snow.to_str()),
        None,
        "a chosen picture is still"
    );
    assert_eq!(plan.films_for(Some("/home/u/Pictures/sea.jpg")), None);
    assert_eq!(
        plan.films_for(lantern.to_str()),
        plan.films_by_stem.get("lantern-lane"),
        "a picture's own film still plays"
    );
    let (bg, _) = plan.to_json();
    assert_eq!(bg["picture"].as_str(), canal.to_str(), "the shell is told");
}

#[test]
fn a_named_film_wins_and_must_be_there() {
    let dir = tempfile::tempdir().unwrap();
    let folder = own_theme(dir.path(), r#"{"kind":"video","loop":"films/sea.mp4"}"#);
    let e = Theme::from_folder(&folder).unwrap_err().to_string();
    assert!(e.contains("background.loop"), "{e}");
    touch(&folder.join("films/sea.mp4"));
    touch(&folder.join("loop.mp4")); // found, but the manifest names another
    let plan = background::plan_in(&Theme::from_folder(&folder).unwrap(), None);
    assert_eq!(plan.kind, Kind::Video);
    assert!(plan.films.looped.unwrap().ends_with("films/sea.mp4"));
    assert_eq!(plan.films.intro, None);
}

#[test]
fn a_built_in_s_installed_folder_may_hold_films() {
    let share = tempfile::tempdir().unwrap();
    touch(&share.path().join("lapis/loop.mp4"));
    let lapis = simurvan_theme::builtin("lapis").unwrap().unwrap();
    let plan = background::plan_in(&lapis, Some(share.path()));
    assert_eq!(plan.kind, Kind::Video);
}

#[test]
fn the_shell_is_given_the_plan() {
    let lapis = simurvan_theme::builtin("lapis").unwrap().unwrap();
    let text = render::render(&lapis, render::Target::Quickshell);
    let v: Value = serde_json::from_str(&text).unwrap();
    assert_eq!(v["background"]["kind"], "shader");
    assert_eq!(v["background"]["shader"], "lajvard-night");
    assert_eq!(v["background"]["intro_seconds"], 2.4);
    assert_eq!(v["background"]["period"], 48.0);
    assert!(v["background"]["params"]["nebula"].is_number());
    assert_eq!(v["background"]["films"]["loop"], "");
    assert!(v["background"]["films_by_stem"].is_object());
    assert_eq!(v["motion"]["fps"], 15);
    assert_eq!(v["motion"]["battery_fps"], 5);
    let sunset = simurvan_theme::builtin("sunset").unwrap().unwrap();
    let v: Value =
        serde_json::from_str(&render::render(&sunset, render::Target::Quickshell)).unwrap();
    assert_eq!(v["background"]["kind"], "still");
}

#[test]
fn films_never_come_from_outside_the_folder() {
    // Greptile on #415: a linked folder on the way out is no film either.
    let dir = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    touch(&outside.path().join("sea.mp4"));
    touch(&outside.path().join("loops/forest.mp4"));
    let folder = own_theme(dir.path(), r#"{"kind":"video","loop":"films/sea.mp4"}"#);
    std::os::unix::fs::symlink(outside.path(), folder.join("films")).unwrap();
    let e = Theme::from_folder(&folder).unwrap_err().to_string();
    assert!(e.contains("background.loop"), "{e}");
    let folder = own_theme(
        &dir.path().join("b"),
        r#"{"kind":"still","path":"wallpapers/1-forest.jpg"}"#,
    );
    touch(&folder.join("wallpapers/1-forest.jpg"));
    std::os::unix::fs::symlink(outside.path(), folder.join("backgrounds")).unwrap();
    let plan = background::plan_in(&Theme::from_folder(&folder).unwrap(), None);
    assert!(plan.films_by_stem.is_empty(), "{plan:?}");
    assert_eq!(plan.kind, Kind::Still);
}
