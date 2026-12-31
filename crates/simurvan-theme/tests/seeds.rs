//! ADR 0283: a theme grown from a few seeds passes `simurvan theme check`.
#![allow(clippy::expect_used, clippy::panic, clippy::unwrap_used)]

use simurvan_theme::{BUILTIN, Rgb, Theme, Variant, builtin};

/// Night as a colors.toml, as it was shipped before ADR 0400.
const NIGHT_COLORS: &str = include_str!("fixtures/night.colors.toml");

fn seeded(base: &str, text: &str, accent: &str, mode: &str, extra: &str) -> String {
    format!(
        "name = \"grown\"\ndisplay_name = \"Grown\"\n\n[seed]\nbase = \"{base}\"\ntext = \"{text}\"\naccent = \"{accent}\"\nmode = \"{mode}\"\n{extra}"
    )
}

fn issues(t: &Theme) -> Vec<String> {
    t.check().into_iter().map(|i| i.message).collect()
}

// Every built-in theme's own base, text and accent (and its second voice
// and danger) grow a theme that passes, in its mode.
#[test]
fn the_seeds_of_every_built_in_theme_grow_a_theme_that_passes() {
    for (name, _) in BUILTIN {
        let b = builtin(name).unwrap().unwrap();
        let c = &b.colors;
        let mode = if b.variant == Variant::Dark {
            "dark"
        } else {
            "light"
        };
        for extra in [
            String::new(),
            format!("second = \"{}\"\ndanger = \"{}\"\n", c.turquoise, c.danger),
        ] {
            let src = seeded(
                &c.base.to_string(),
                &c.text.to_string(),
                &c.accent.to_string(),
                mode,
                &extra,
            );
            let t = Theme::from_toml_str(&src).unwrap_or_else(|e| panic!("{name}: {e}"));
            assert_eq!(t.variant, b.variant);
            assert_eq!(t.colors.base, c.base, "{name}: the base seed is the base");
            assert!(issues(&t).is_empty(), "{name} {extra:?}: {:#?}", issues(&t));
        }
    }
}

// Seeds a person might pick from a picture, too weak to read as they are,
// are moved in lightness until they read.
#[test]
fn weak_seeds_are_moved_in_lightness_until_they_read() {
    for (base, text, accent, mode) in [
        ("#101418", "#8899AA", "#203040", "dark"),
        ("#000000", "#FFFFFF", "#0000FF", "dark"),
        ("#2B1B3D", "#E8D8F0", "#7A3CA0", "dark"),
        ("#F4F1EA", "#7A7A7A", "#F5C542", "light"),
        ("#FFFFFF", "#000000", "#FFFF00", "light"),
        ("#E9F2EC", "#2E4034", "#4CAF50", "light"),
    ] {
        let t = Theme::from_toml_str(&seeded(base, text, accent, mode, "")).unwrap();
        assert!(
            issues(&t).is_empty(),
            "{base} {text} {accent}: {:#?}",
            issues(&t)
        );
    }
}

// A value written in [colors] or [terminal] wins over what seeds grow.
#[test]
fn an_explicit_value_wins_over_the_seeds() {
    let src = seeded(
        "#14171D",
        "#ECE6D8",
        "#D9B66C",
        "dark",
        "\n[colors]\nmuted = \"#9A9588\"\nsurface = \"#1A1D24\"\n",
    );
    let t = Theme::from_toml_str(&src).unwrap();
    assert_eq!(t.colors.muted, "#9A9588".parse::<Rgb>().unwrap());
    assert_eq!(t.colors.surface, "#1A1D24".parse::<Rgb>().unwrap());
    // Night's colors.toml from before the built-ins were theme.toml
    // (ADR 0400): its [terminal] is the last table in it.
    let night = NIGHT_COLORS;
    let ansi = &night[night.find("[terminal]").unwrap()..];
    let t = Theme::from_toml_str(&format!(
        "{}\n{ansi}",
        seeded("#14171D", "#ECE6D8", "#D9B66C", "dark", "")
    ))
    .unwrap();
    assert_eq!(t.terminal, builtin("night").unwrap().unwrap().terminal);
}

#[test]
fn a_theme_without_seeds_still_names_every_role() {
    // A colors.toml from before (ADR 0400: the built-ins are theme.toml).
    let night = NIGHT_COLORS;
    let e = Theme::from_toml_str(&night.replace("muted       = \"#9A9588\"\n", ""))
        .unwrap_err()
        .to_string();
    assert!(e.contains("muted") && e.contains("[seed]"), "{e}");
    let e = Theme::from_toml_str(&night.replace("variant = \"dark\"\n", ""))
        .unwrap_err()
        .to_string();
    assert!(e.contains("variant"), "{e}");
}

#[test]
fn a_mode_that_disagrees_with_the_variant_is_refused() {
    let src = seeded("#14171D", "#ECE6D8", "#D9B66C", "dark", "")
        .replace("display_name", "variant = \"light\"\ndisplay_name");
    assert!(Theme::from_toml_str(&src).is_err());
    let src = seeded("#14171D", "#ECE6D8", "#D9B66C", "dark", "").replace("mode = \"dark\"\n", "");
    assert!(Theme::from_toml_str(&src).is_err(), "a seed names its mode");
}

#[test]
fn growing_is_the_same_every_time() {
    let src = seeded("#181A26", "#E7E2E0", "#E8B79A", "dark", "");
    assert_eq!(
        Theme::from_toml_str(&src).unwrap(),
        Theme::from_toml_str(&src).unwrap()
    );
}

// Accents all round the hue circle, on a dark and a light base: each grows
// a theme that passes.
#[test]
fn accents_of_every_hue_grow_a_theme_that_passes() {
    let accents = [
        "#E06C75", "#E5A04B", "#D8C356", "#98C379", "#4FB89A", "#56B6C2", "#5A8DEE", "#7B6CF0",
        "#B07CE8", "#E070C0", "#9AA0A6", "#C8553D",
    ];
    for (base, text, mode) in [
        ("#1B1D23", "#E6E1D6", "dark"),
        ("#F7F4EE", "#24262E", "light"),
    ] {
        for accent in accents {
            let t = Theme::from_toml_str(&seeded(base, text, accent, mode, "")).unwrap();
            assert!(issues(&t).is_empty(), "{mode} {accent}: {:#?}", issues(&t));
        }
    }
}
