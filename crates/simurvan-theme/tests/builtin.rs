#![allow(clippy::expect_used, clippy::panic, clippy::unwrap_used)]

use simurvan_theme::{BUILTIN, Theme, Variant, builtin};

/// Porcelain's file: the tests below change its colours, which they name.
fn porcelain_src() -> &'static str {
    BUILTIN
        .iter()
        .find(|(n, _)| *n == "porcelain")
        .map(|(_, s)| *s)
        .expect("porcelain is built in")
}

#[test]
fn every_builtin_theme_parses_and_passes_accessibility() {
    for (name, src) in BUILTIN {
        let theme = Theme::from_toml_str(src).unwrap_or_else(|e| panic!("{name}: {e}"));
        assert_eq!(theme.name, name, "file name and theme name must match");
        let issues = theme.check();
        assert_eq!(issues.len(), 0, "{issues:#?}");
    }
}

#[test]
fn there_is_one_light_and_one_dark_default() {
    let porcelain = builtin("porcelain").expect("exists").expect("parses");
    let lapis = builtin("lapis").expect("exists").expect("parses");
    assert_eq!(porcelain.variant, Variant::Light);
    assert_eq!(lapis.variant, Variant::Dark);
}

#[test]
fn low_contrast_is_caught() {
    let src = porcelain_src().replace("#5D6785", "#B0B6C4");
    let theme = Theme::from_toml_str(&src).expect("parses");
    assert!(theme.check().iter().any(|i| i.message.contains("muted")));
}

#[test]
fn unknown_keys_are_rejected() {
    let src = porcelain_src().replace("[shape]", "[shape]\nglow = 1");
    assert!(Theme::from_toml_str(&src).is_err());
}

#[test]
fn low_contrast_terminal_color_is_caught() {
    let src = porcelain_src().replace("\"#7B2E8F\"", "\"#E0C8EA\"");
    let theme = Theme::from_toml_str(&src).expect("parses");
    assert!(theme.check().iter().any(|i| i.message.contains("ansi 5")));
}

#[test]
fn terminal_needs_sixteen_colors() {
    let src = porcelain_src().replace("\"#08585A\", \"#FFFDF8\"", "\"#08585A\"");
    assert!(Theme::from_toml_str(&src).is_err());
}

/// A JPEG's size from its first start-of-frame marker.
fn jpeg_size(bytes: &[u8]) -> Option<(u16, u16)> {
    if bytes.get(..2)? != [0xFF, 0xD8] {
        return None;
    }
    let mut i = 2;
    while i + 9 < bytes.len() {
        if bytes[i] != 0xFF {
            return None;
        }
        let marker = bytes[i + 1];
        let len = u16::from_be_bytes([bytes[i + 2], bytes[i + 3]]) as usize;
        if matches!(marker, 0xC0..=0xC3 | 0xC5..=0xC7 | 0xC9..=0xCB | 0xCD..=0xCF) {
            let h = u16::from_be_bytes([bytes[i + 5], bytes[i + 6]]);
            let w = u16::from_be_bytes([bytes[i + 7], bytes[i + 8]]);
            return Some((w, h));
        }
        i += 2 + len;
    }
    None
}

#[test]
fn every_theme_picture_is_shipped_at_4k_and_every_shipped_picture_is_a_themes() {
    // ADR 0283: a built-in theme's pictures are in its folder.
    let themes = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../themes");
    let mut with = Vec::new();
    for (name, files) in simurvan_theme::BUILTIN_PICTURES {
        for file in files {
            let path = themes.join(name).join("wallpapers").join(file);
            let bytes = std::fs::read(&path).unwrap_or_else(|e| panic!("{name}: {file}: {e}"));
            assert_eq!(
                jpeg_size(&bytes),
                Some((3840, 2160)),
                "{name}: {file} must be a 3840x2160 JPEG"
            );
        }
        if !files.is_empty() {
            with.push(name);
        }
        let theme = builtin(name).expect("exists").expect("parses");
        assert_eq!(theme.pictures.len(), files.len(), "{name}");
    }
    for new in [
        "soar", "calm", "sunrise", "lagoon", "valley", "dawn", "sunset",
    ] {
        assert!(with.contains(&new), "{new} has its picture");
    }
    assert!(
        !std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../wallpapers")
            .exists(),
        "pictures live in their theme's folder (ADR 0283)"
    );
}

#[test]
fn a_wallpaper_that_is_not_a_plain_picture_name_is_refused() {
    // ADR 0283: refused when the theme is read, not only by the check;
    // `.jpg`, `.png` and `.webp` are picture names (ADR 0421).
    for bad in [
        "../etc/passwd.jpg",
        "/usr/share/x.jpg",
        "soar.gif",
        "soar.jpeg",
        "../soar.png",
        "",
        ".jpg",
        "a b.jpg",
    ] {
        let src = porcelain_src().replace(
            "variant = \"light\"",
            &format!("variant = \"light\"\nwallpaper = \"{bad}\""),
        );
        let e = Theme::from_toml_str(&src).expect_err(bad).to_string();
        assert!(e.contains("wallpaper"), "{bad:?}: {e}");
    }
    for good in ["porcelain-2.jpg", "porcelain-2.png", "porcelain-2.webp"] {
        let src = porcelain_src().replace(
            "variant = \"light\"",
            &format!("variant = \"light\"\nwallpaper = \"{good}\""),
        );
        let issues = Theme::from_toml_str(&src).expect(good).check();
        assert_eq!(issues, Vec::new(), "{good}");
    }
}

#[test]
fn every_theme_has_an_english_name_and_the_earlier_names_still_load() {
    for (name, src) in BUILTIN {
        let theme = Theme::from_toml_str(src).expect("parses");
        assert!(name.chars().all(|c| c.is_ascii_lowercase()), "{name}");
        assert_eq!(theme.name, name);
    }
    for (old, new) in simurvan_theme::RENAMED {
        assert!(
            BUILTIN.iter().all(|(n, _)| *n != old),
            "{old} is no longer a name"
        );
        let theme = builtin(old)
            .expect("an earlier name loads")
            .expect("parses");
        assert_eq!(theme.name, new);
        assert_eq!(simurvan_theme::canonical(old), new);
    }
    assert_eq!(simurvan_theme::canonical("sunset"), "sunset");
    assert_eq!(simurvan_theme::canonical("nope"), "nope");
}
