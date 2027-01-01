//! theme.toml, schema 1 (ADR 0381, docs/THEME-SPEC.md): three seeds are a
//! whole theme, a written value is kept exactly, `[background]` and
//! `[motion]` mean what they meant in theme.json, a migrated theme renders
//! every app's file byte for byte as before, `theme check` says each
//! failing pair with its nearest fix, and a theme that does not read is
//! worn with a notice unless the setting is strict.

#![allow(
    clippy::unwrap_used,
    clippy::expect_used,
    clippy::panic,
    clippy::too_many_lines
)]

use simurvan_theme::manifest::{self, Background};
use simurvan_theme::readability::{self, Slot};
use simurvan_theme::render::{Target, render};
use simurvan_theme::{BUILTIN, Rgb, Theme, Variant, spec};
use std::path::Path;

const LEVEL_1: &str = r##"name = "forest-night"

[seed]
base   = "#141A17"
text   = "#E6EEE8"
accent = "#7FD1A0"
"##;

fn put(dir: &Path, rel: &str, text: &str) {
    let p = dir.join(rel);
    std::fs::create_dir_all(p.parent().unwrap()).unwrap();
    std::fs::write(p, text).unwrap();
}

// Saman's bar: a name and three colours are a whole theme, every one of
// the nineteen app files made from them (regression for ADR 0381).
#[test]
fn level_1_is_a_whole_theme_and_renders_all_nineteen_files() {
    let t = spec::parse(LEVEL_1).unwrap();
    assert_eq!(t.display_name, "Forest Night", "made from the name");
    assert_eq!(t.variant, Variant::Dark, "plain from the seeds");
    assert!(t.check().is_empty(), "{:?}", t.check());
    assert_eq!(Target::ALL.len(), 19);
    for target in Target::ALL {
        let text = render(&t, target);
        assert!(text.len() > 40, "{}: {text}", target.name());
    }
    // Light, from its seeds alone.
    let light = spec::parse(
        "name = \"paper\"\n[seed]\nbase = \"#F4F1EA\"\ntext = \"#22201C\"\naccent = \"#2F6FB0\"\n",
    )
    .unwrap();
    assert_eq!(light.variant, Variant::Light);
    assert!(light.check().is_empty(), "{:?}", light.check());
    // The same three colours grow the same theme as colors.toml's [seed].
    let old = Theme::from_toml_str(
        "name = \"forest-night\"\ndisplay_name = \"Forest Night\"\n[seed]\nbase = \"#141A17\"\ntext = \"#E6EEE8\"\naccent = \"#7FD1A0\"\nmode = \"dark\"\n",
    )
    .unwrap();
    assert_eq!(old.colors, t.colors);
    assert_eq!(old.terminal, t.terminal);
}

#[test]
fn a_written_value_is_kept_exactly_and_only_the_rest_grows() {
    let text = format!(
        "{LEVEL_1}\n[colors]\nsurface = \"#1A221E\"\ndanger = \"#E8806F\"\n\n[shape]\nradius_window = 10\nborder_width = 2\n"
    );
    let t = spec::parse(&text).unwrap();
    assert_eq!(t.colors.surface, Rgb(0x1A, 0x22, 0x1E));
    assert_eq!(t.colors.danger, Rgb(0xE8, 0x80, 0x6F));
    assert_eq!(t.shape.radius_window, 10);
    assert_eq!(t.shape.border_width, 2);
    assert_eq!(t.shape.radius_control, 0, "Simurvan's own when left out");
    let s = t.spec.as_ref().unwrap();
    assert!(s.wrote(Slot::Role("danger")));
    assert!(!s.wrote(Slot::Role("muted")));
    assert!(!s.wrote(Slot::Ansi(1)));
    // A whole palette with no seed; the terminal grows from it.
    let night = BUILTIN.iter().find(|(n, _)| *n == "night").unwrap().1;
    let mut table: toml::Table = toml::from_str(night).unwrap();
    table.remove("terminal");
    table.remove("shape");
    let full = spec::parse(&toml::to_string(&table).unwrap()).unwrap();
    let b = simurvan_theme::builtin("night").unwrap().unwrap();
    assert_eq!(full.colors, b.colors, "every role as written");
    assert!(full.check().is_empty(), "{:?}", full.check());
}

#[test]
fn what_is_wrong_is_said_with_its_key() {
    for (text, says) in [
        (format!("schema = 2\n{LEVEL_1}"), "schema: must be 1"),
        (format!("{LEVEL_1}colour = 1\n"), "unknown field"),
        (LEVEL_1.replace("forest-night", "Forest"), "name: "),
        (
            "name = \"x\"\n[colors]\nbase = \"#000000\"\ntext = \"#FFFFFF\"\n".to_owned(),
            "[colors] is missing",
        ),
        (format!("{LEVEL_1}variant = \"dim\"\n"), "variant"),
        (
            format!("version = \"1.0\"\n{LEVEL_1}"),
            "version: must be a version",
        ),
        (
            format!(
                "{LEVEL_1}\n[background]\nkind = \"shader\"\nshader = \"lajvard-night\"\n[background.params]\nspeed = 9\n"
            ),
            "background.params.speed: must be 0.25–2",
        ),
        (format!("{LEVEL_1}\n[motion]\nfps = 120\n"), "motion.fps: "),
    ] {
        let e = spec::parse(&text).map(|_| ()).unwrap_err();
        assert!(e.contains(says), "{says}: {e}");
    }
}

// [background] and [motion] are theme.json's tables, moved unchanged in
// meaning: read by the same reader into the same values.
#[test]
fn background_and_motion_mean_what_they_meant_in_theme_json() {
    let json = r##"{"schema":1,"name":"x","display_name":"X","version":"1.0.0","author":"A",
      "variant":"dark","seed":{"accent":"#D9B66C","base":"#16244F","text":"#EEF1F8"},
      "background":{"kind":"shader","shader":"abrisham-silk","params":{"ribbons":3},
        "intro":{"style":"fade","seconds":1.5},"period":30,"still_at":4},
      "motion":{"fps":12,"battery_scale":0.5}}"##;
    let m = manifest::parse(json).unwrap();
    let toml_text = format!(
        "{LEVEL_1}\n[background]\nkind = \"shader\"\nshader = \"abrisham-silk\"\nperiod = 30\nstill_at = 4\n[background.params]\nribbons = 3\n[background.intro]\nstyle = \"fade\"\nseconds = 1.5\n\n[motion]\nfps = 12\nbattery_scale = 0.5\n"
    );
    let t = spec::parse(&toml_text).unwrap();
    let got = t.manifest.as_ref().unwrap();
    assert_eq!(got.background, m.background);
    assert_eq!(got.motion, m.motion);
    let plan = simurvan_theme::background::plan_in(&t, None);
    assert!(matches!(
        plan.kind,
        simurvan_theme::background::Kind::Shader { .. }
    ));
}

// Without [background] a theme.toml keeps its folder's first picture, as
// colors.toml does (in theme.json no background is the base colour).
#[test]
fn without_a_background_the_first_picture_is_the_themes() {
    let dir = tempfile::tempdir().unwrap();
    let folder = dir.path().join("forest-night");
    put(
        &folder,
        "theme.toml",
        &format!("{LEVEL_1}\n[motion]\nfps = 10\n"),
    );
    put(&folder, "wallpapers/1-forest.jpg", "jpg");
    let t = Theme::from_folder(&folder).unwrap();
    assert!(t.wallpaper_path().unwrap().ends_with("1-forest.jpg"));
    put(
        &folder,
        "theme.toml",
        &format!("{LEVEL_1}\n[background]\nkind = \"still\"\n"),
    );
    let t = Theme::from_folder(&folder).unwrap();
    assert_eq!(t.wallpaper_path(), None, "a written still with no path");
}

/// Night as it was shipped before ADR 0400: its colors.toml, and the look
/// its theme.json gave it.
const NIGHT_COLORS: &str = include_str!("fixtures/night.colors.toml");
const NIGHT_JSON: &str = include_str!("fixtures/night.theme.json");

fn night_from_before() -> Theme {
    let mut t = Theme::from_toml_str(NIGHT_COLORS).unwrap();
    t.manifest = Some(Box::new(manifest::parse(NIGHT_JSON).unwrap()));
    t
}

/// ADR 0400: every built-in theme is a theme.toml already, which needs no
/// seed and passes its checks; and Night from before (colors.toml and
/// theme.json) migrates to a theme.toml that writes every app's file byte
/// for byte as the built-in Night does now. (`golden.rs` holds every
/// built-in's files to the sums they had before.)
#[test]
fn every_built_in_migrates_to_a_theme_toml_that_renders_byte_identical_files() {
    for (name, _) in BUILTIN {
        let as_shipped = simurvan_theme::builtin(name).unwrap().unwrap();
        assert!(
            as_shipped.check().is_empty(),
            "{name}: built-ins always pass"
        );
        let spec = as_shipped
            .spec
            .as_ref()
            .unwrap_or_else(|| panic!("{name}: a theme.toml"));
        // A full palette needs no seed; none is written.
        assert!(spec.seed.is_none(), "{name}");
        // And it is stable: migrating is not done twice.
        assert!(spec::migrate(&as_shipped, None).is_err(), "{name}");
    }
    let as_shipped = simurvan_theme::builtin("night").unwrap().unwrap();
    let text = spec::migrate(&night_from_before(), Some(NIGHT_COLORS)).unwrap();
    let mut new = spec::parse(&text).unwrap_or_else(|e| panic!("night: {e}\n{text}"));
    // Its pictures are its folder's, as a built-in's are its list's.
    new.pictures.clone_from(&as_shipped.pictures);
    for target in Target::ALL {
        assert_eq!(
            render(&as_shipped, target),
            render(&new, target),
            "night: {}",
            target.name()
        );
    }
    assert_eq!(spec::first_difference(&as_shipped, &new), None);
}

#[test]
fn a_theme_json_theme_migrates_to_byte_identical_files() {
    // Seeds and two written roles; text grown from its seed (lifted to
    // 7:1 by theme.json's own rule), the rest grown; a still picture.
    let json = r##"{"schema":1,"name":"dusk","display_name":"Dusk","version":"1.2.0","author":"Saman",
      "variant":"dark","seed":{"accent":"#E8A87C","base":"#1B1D2B","text":"#D8D4E0"},
      "colors":{"accent":"#E8A87C","turquoise":"#6FC3C9"},
      "background":{"kind":"still"},
      "motion":{"fps":10}}"##;
    for (case, extra) in [("still", ""), ("picture", "wallpapers/1-dusk.jpg")] {
        let dir = tempfile::tempdir().unwrap();
        let folder = dir.path().join("dusk");
        let json = if extra.is_empty() {
            json.to_owned()
        } else {
            put(&folder, extra, "jpg");
            json.replace(
                r#""background":{"kind":"still"}"#,
                &format!(r#""background":{{"kind":"still","path":"{extra}"}}"#),
            )
        };
        put(&folder, "theme.json", &json);
        let old = Theme::from_folder(&folder).unwrap();
        let text = spec::migrate(&old, None).unwrap();
        put(&folder, "theme.toml", &text);
        let new = Theme::from_folder(&folder).unwrap();
        assert!(new.spec.is_some(), "{case}: theme.toml is read first");
        for target in Target::ALL {
            assert_eq!(
                render(&old, target),
                render(&new, target),
                "{case}: {}",
                target.name()
            );
        }
        assert_eq!(new.manifest.as_ref().unwrap().author, "Saman");
        assert!(text.contains("version = \"1.2.0\""), "{text}");
    }
}

#[test]
fn a_seeded_colors_toml_migrates_with_its_seeds_and_byte_identical_files() {
    let src = "name = \"moss\"\ndisplay_name = \"Moss\"\nwallpaper = \"valley.jpg\"\n[seed]\nbase = \"#1E2420\"\ntext = \"#E0E6DF\"\naccent = \"#9CCB6E\"\nsecond = \"#7FB8D6\"\nmode = \"dark\"\n[colors]\nmuted = \"#8E968C\"\n[shape]\nradius_window = 8\nradius_control = 4\nborder_width = 1\nshadow = \"soft\"\n";
    let old = Theme::from_toml_str(src).unwrap();
    let text = spec::migrate(&old, Some(src)).unwrap();
    let new = spec::parse(&text).unwrap();
    assert_eq!(spec::first_difference(&old, &new), None, "{text}");
    let s = new.spec.as_ref().unwrap();
    assert_eq!(s.seed.unwrap().second, Some(Rgb(0x7F, 0xB8, 0xD6)));
    assert!(s.wrote(Slot::Role("muted")));
    assert!(text.contains("radius_window = 8"));
    assert!(text.contains("wallpaper = \"valley.jpg\""));
}

/// A Level 1 theme with one written colour that does not read.
fn faint() -> String {
    format!("{LEVEL_1}\n[colors]\n# quiet, as I like it\nmuted = \"#4A524D\" # my muted\n")
}

#[test]
fn check_says_each_failing_pair_where_it_is_drawn_and_its_fix() {
    let t = spec::parse(&faint()).unwrap();
    assert_ne!(t.check(), [] as [simurvan_theme::Issue; 0]);
    let failing = readability::failing(&t);
    let worst = failing
        .iter()
        .find(|f| f.fg_slot == Some(Slot::Role("muted")))
        .expect("muted fails");
    assert!(worst.ratio < 4.5 && (worst.need - 4.5).abs() < f64::EPSILON);
    assert!(
        worst.role_pair().starts_with("muted on "),
        "{}",
        worst.role_pair()
    );
    assert!(
        worst.places.iter().any(|(app, _)| app == "the shell")
            && worst.places.iter().any(|(app, _)| app != "the shell"),
        "{:?}",
        worst.places
    );
    let fix = worst.fix.unwrap();
    assert_eq!(fix.slot, Slot::Role("muted"));
    assert_eq!(fix.from, Rgb(0x4A, 0x52, 0x4D));
    assert!(fix.to.contrast(worst.bg) >= 4.5);
    // Lightness only: its chroma (and so its hue) kept.
    let (a, b) = (
        simurvan_theme::seed::to_oklch(fix.from),
        simurvan_theme::seed::to_oklch(fix.to),
    );
    assert!((a.c - b.c).abs() < 0.01, "{} {}", a.c, b.c);
    // The notice names the worst pair, its ratio and its app.
    let n = readability::notice(&t).unwrap();
    assert!(n.starts_with("Forest Night: muted on "), "{n}");
    assert!(n.contains(":1 in ") && n.ends_with("needs 4.5:1"), "{n}");
}

#[test]
fn fixes_are_written_into_the_file_keeping_its_comments() {
    let mut text = faint();
    for _ in 0..12 {
        let t = spec::parse(&text).unwrap();
        let fixes = readability::fixes(&t);
        if fixes.is_empty() {
            break;
        }
        let v: Vec<_> = fixes.iter().map(|f| (f.slot, f.to)).collect();
        text = spec::with_values(&text, &v, &t.terminal.ansi).unwrap();
    }
    let t = spec::parse(&text).unwrap();
    assert!(t.check().is_empty(), "{:?}\n{text}", t.check());
    assert!(text.contains("# quiet, as I like it"), "{text}");
    assert!(text.contains("\" # my muted"), "{text}");
    assert!(!text.contains("#4A524D"), "{text}");
    // A role not yet written goes into [colors]; a terminal colour into
    // the whole ansi array, made where there was none.
    let out = spec::with_values(
        LEVEL_1,
        &[
            (Slot::Role("warning"), Rgb(1, 2, 3)),
            (Slot::Ansi(4), Rgb(4, 5, 6)),
        ],
        &spec::parse(LEVEL_1).unwrap().terminal.ansi,
    )
    .unwrap();
    let t = spec::parse(&out).unwrap();
    assert_eq!(t.colors.warning, Rgb(1, 2, 3));
    assert_eq!(t.terminal.ansi[4], Rgb(4, 5, 6));
    // An ansi array already there is changed in place.
    let again =
        spec::with_values(&out, &[(Slot::Ansi(4), Rgb(7, 8, 9))], &t.terminal.ansi).unwrap();
    assert_eq!(again.matches("[terminal]").count(), 1, "{again}");
    assert_eq!(spec::parse(&again).unwrap().terminal.ansi[4], Rgb(7, 8, 9));
}

#[test]
fn a_seed_that_does_nothing_is_said() {
    let night = BUILTIN.iter().find(|(n, _)| *n == "night").unwrap().1;
    let mut table: toml::Table = toml::from_str(night).unwrap();
    let mut seed = toml::Table::new();
    for (k, v) in [
        ("base", "#14171D"),
        ("text", "#ECE6D8"),
        ("accent", "#D9B66C"),
    ] {
        seed.insert(k.into(), toml::Value::String(v.into()));
    }
    table.insert("seed".into(), toml::Value::Table(seed));
    let t = spec::parse(&toml::to_string(&table).unwrap()).unwrap();
    let w = readability::seed_warnings(&t);
    assert!(
        w.iter().any(|w| w.contains("[seed] changes nothing")),
        "{w:?}"
    );
    // TH-10: a written base that is not the seed's.
    let t = spec::parse(&format!("{LEVEL_1}\n[colors]\nbase = \"#202826\"\n")).unwrap();
    let w = readability::seed_warnings(&t);
    assert!(w.iter().any(|w| w.contains("is not [seed] base")), "{w:?}");
    assert_eq!(
        readability::seed_warnings(&spec::parse(LEVEL_1).unwrap()),
        [] as [String; 0]
    );
    // theme.json's decorative seeds too (TH-6): Night's manifest from
    // before ADR 0400.
    assert_ne!(
        readability::seed_warnings(&night_from_before()),
        [] as [String; 0]
    );
}

#[test]
fn a_theme_that_does_not_read_is_worn_with_a_notice_unless_strict() {
    let own = tempfile::tempdir().unwrap();
    let mine = faint().replace("forest-night", "night");
    put(own.path(), "night/theme.toml", &mine);
    put(
        own.path(),
        "pale/theme.toml",
        &faint().replace("forest-night", "pale"),
    );
    let r = simurvan_theme::resolve_in(Some(own.path()), None, "night")
        .unwrap()
        .unwrap();
    assert!(r.theme.spec.is_some(), "yours, as you wrote it");
    assert_eq!(r.theme.colors.muted, Rgb(0x4A, 0x52, 0x4D), "kept exactly");
    assert!(r.own_error.is_none());
    let n = r.notice.unwrap();
    assert!(n.contains("muted on"), "{n}");
    // Strict: today's behaviour, the built-in one with the reason.
    let r = simurvan_theme::resolve_in_with(Some(own.path()), None, "night", true)
        .unwrap()
        .unwrap();
    assert!(r.theme.dir.is_none() && r.notice.is_none());
    assert!(r.own_error.unwrap().contains("muted"));
    assert!(
        simurvan_theme::resolve_in_with(Some(own.path()), None, "pale", true)
            .unwrap()
            .is_err()
    );
    let r = simurvan_theme::resolve_in(Some(own.path()), None, "pale")
        .unwrap()
        .unwrap();
    assert!(r.notice.is_some());
    // A theme that passes has no notice, strict or not.
    put(
        own.path(),
        "fine/theme.toml",
        &LEVEL_1.replace("forest-night", "fine"),
    );
    for strict in [false, true] {
        let r = simurvan_theme::resolve_in_with(Some(own.path()), None, "fine", strict)
            .unwrap()
            .unwrap();
        assert!(r.notice.is_none() && r.own_error.is_none());
    }
}

// One bar for every format: text at 7:1 is a badge, not a refusal.
#[test]
fn body_text_at_seven_is_a_badge_for_every_format() {
    let json = r##"{"schema":1,"name":"soft","display_name":"Soft","version":"1.0.0","author":"A",
      "variant":"dark","seed":{"accent":"#D9B66C","base":"#16244F","text":"#EEF1F8"},
      "colors":{"text":"#9A9EAB"}}"##;
    let t = manifest::parse(json).unwrap().to_theme().unwrap();
    let r = t.colors.text.contrast(t.colors.base);
    assert!((4.5..7.0).contains(&r), "{r}");
    assert!(!readability::high_readability(&t));
    let lifted =
        manifest::parse(&json.replace(r##""colors":{"text":"#9A9EAB"}"##, r#""colors":{}"#))
            .unwrap()
            .to_theme()
            .unwrap();
    assert!(readability::high_readability(&lifted));
}

#[test]
fn install_carries_a_theme_toml_and_the_films_its_background_names() {
    let src = tempfile::tempdir().unwrap();
    put(
        src.path(),
        "theme.toml",
        &format!("{LEVEL_1}\n[background]\nkind = \"video\"\nloop = \"films/dusk.mp4\"\n"),
    );
    std::fs::create_dir_all(src.path().join("films")).unwrap();
    std::fs::write(
        src.path().join("films/dusk.mp4"),
        b"\0\0\0\x18ftypisom\0\0\x02\0isomiso2",
    )
    .unwrap();
    let files = simurvan_theme::install::check_tree(src.path()).unwrap();
    assert!(
        files.iter().any(|f| f == Path::new("theme.toml")),
        "{files:?}"
    );
    assert!(
        files.iter().any(|f| f == Path::new("films/dusk.mp4")),
        "{files:?}"
    );
    let b = spec::background_of(&std::fs::read_to_string(src.path().join("theme.toml")).unwrap());
    assert!(matches!(b, Some(Background::Video { .. })));
}

#[test]
fn the_pairs_said_are_the_pairs_checked_under_glass_too() {
    // `theme check` and the notice read `readability::pairs`; the check and
    // the settling must hold the very same pairs, Glass's see-through
    // grounds and windows included (ADR 0378, 0381).
    let mut themes: Vec<Theme> = BUILTIN
        .iter()
        .map(|(n, _)| simurvan_theme::builtin(n).unwrap().unwrap())
        .collect();
    themes.push(spec::parse(&faint()).unwrap());
    let mut failing_under_glass = 0;
    for mut t in themes {
        for glass in [false, true] {
            t.glass = glass;
            let said = readability::pairs(&t)
                .iter()
                .filter(|p| p.contrast(&t) < simurvan_theme::MIN_TEXT_CONTRAST)
                .count();
            let checked = t.check().len() - t.rule_issues().len();
            assert_eq!(said, checked, "{} glass {glass}", t.name);
            if glass && said > 0 {
                failing_under_glass += 1;
                let f = readability::failing(&t);
                assert!(
                    f.iter()
                        .flat_map(|f| &f.places)
                        .any(|p| p.1.contains("under Glass") || p.0 != "the shell"),
                    "{}: {f:?}",
                    t.name
                );
            }
        }
    }
    assert!(failing_under_glass > 0, "no theme exercised Glass's pairs");
}

#[test]
fn a_fix_keeps_the_note_after_a_literal_string() {
    // TOML's literal strings, 'like this', are colours too: the note after
    // one stays when --fix writes the colour (Greptile on #466).
    use std::fmt::Write as _;
    let mut sixteen = String::new();
    for i in 0..16 {
        let _ = writeln!(sixteen, "  '#{i:02X}{i:02X}{i:02X}', # n{i}");
    }
    let text = format!(
        "{LEVEL_1}\n[colors]\nmuted = '#4A524D' # keep this note\n\n[terminal]\nansi = [ # the sixteen\n{sixteen}]\n"
    );
    let t = spec::parse(&text).unwrap();
    let mut ansi = t.terminal.ansi;
    ansi[4] = Rgb(4, 5, 6);
    let out = spec::with_values(
        &text,
        &[
            (Slot::Role("muted"), Rgb(0x87, 0x90, 0x8B)),
            (Slot::Ansi(4), Rgb(4, 5, 6)),
        ],
        &ansi,
    )
    .unwrap();
    assert!(
        out.contains("muted = \"#87908B\" # keep this note"),
        "{out}"
    );
    assert!(out.contains("'#040506', # n4"), "{out}");
    assert!(
        out.contains("# the sixteen") && out.contains("# n15"),
        "{out}"
    );
    let t = spec::parse(&out).unwrap();
    assert_eq!(t.colors.muted, Rgb(0x87, 0x90, 0x8B));
    assert_eq!(t.terminal.ansi[4], Rgb(4, 5, 6));
}

/// A theme whose `[terminal] ansi` is `sixteen` (a line each), with a note
/// above the array and on its first line; --fix sets colour 4 and must
/// change it in place, every note kept (Greptile on #466).
fn fix_ansi_4(sixteen: &str) -> String {
    let text = format!(
        "{LEVEL_1}\n[terminal]\n# the terminal's own\nansi = [ # it's ours ]\n{sixteen}]\n"
    );
    let t = spec::parse(&text).unwrap();
    let mut ansi = t.terminal.ansi;
    ansi[4] = Rgb(4, 5, 6);
    let out = spec::with_values(&text, &[(Slot::Ansi(4), Rgb(4, 5, 6))], &ansi).unwrap();
    assert!(
        out.contains("# the terminal's own") && out.contains("ansi = [ # it's ours ]"),
        "{out}"
    );
    let t = spec::parse(&out).unwrap();
    assert_eq!(t.terminal.ansi[4], Rgb(4, 5, 6), "{out}");
    assert_eq!(t.terminal.ansi[15], Rgb(15, 15, 15), "{out}");
    out
}

fn sixteen(line: impl Fn(usize) -> String) -> String {
    (0..16).map(|i| line(i) + "\n").collect()
}

#[test]
fn a_fix_keeps_every_note_when_an_ansi_note_has_an_apostrophe() {
    // An apostrophe or a bracket in a note is not a quote or the array's
    // end: the note runs to its line's end, whatever it says.
    let out = fix_ansi_4(&sixteen(|i| {
        format!("  \"#{i:02X}{i:02X}{i:02X}\", # it's n{i} [{i}]")
    }));
    assert!(out.contains("\"#040506\", # it's n4 [4]"), "{out}");
    assert!(out.contains("# it's n15 [15]"), "{out}");
}

#[test]
fn a_fix_leaves_a_colour_written_in_a_note_alone() {
    // A colour named in a note is part of the note, not one of the sixteen;
    // the `#` that starts a colour inside a string is not a note.
    let out = fix_ansi_4(&sixteen(|i| {
        format!("  '#{i:02X}{i:02X}{i:02X}', # not \"#FFFFFF\" or '#000000'")
    }));
    assert!(
        out.contains("'#040506', # not \"#FFFFFF\" or '#000000'"),
        "{out}"
    );
    assert_eq!(
        out.matches("# not \"#FFFFFF\" or '#000000'").count(),
        16,
        "{out}"
    );
}

#[test]
fn a_fix_reads_escapes_in_a_basic_string() {
    // A basic string may spell a colour with escapes; it is one string,
    // ended by its own unescaped quote, and is written back plainly.
    let out = fix_ansi_4(&sixteen(|i| {
        format!("  \"\\u0023{i:02X}{i:02X}{i:02X}\", # n{i} \"quoted\"")
    }));
    assert!(out.contains("\"#040506\", # n4 \"quoted\""), "{out}");
    assert!(out.contains("\"#030303\", # n3 \"quoted\""), "{out}");
    assert!(!out.contains("u0023"), "{out}");
    assert!(out.contains("# n15 \"quoted\""), "{out}");
}
