//! Every string a theme gives is data, never config (ADR 0283).
//!
//! A theme's name, its name as shown, its words, its pictures' file names
//! and the paths built from them are written into the apps' configs:
//! hyprlang, Lua, CSS, XML, JSON, INI, Python. Rather than trust each
//! renderer to escape each one, a theme whose strings hold anything but
//! plain words is not read at all: no quote, backslash, `$`, `#`, `;`,
//! brace, angle bracket, control character or line break can reach a
//! renderer. This closes the class of the hyprlock wallpaper injection
//! found in the 2026-12-20 review.

/// The most a theme's name as shown may hold, in characters.
pub const MAX_DISPLAY_NAME: usize = 32;
/// The most a theme's words may hold, in characters.
pub const MAX_DESCRIPTION: usize = 60;

/// A theme's name: a lowercase letter, then lowercase letters, digits or
/// single dashes, at most 32, not ending in a dash.
pub fn name_ok(name: &str) -> bool {
    name.len() <= 32
        && name.chars().next().is_some_and(|c| c.is_ascii_lowercase())
        && name
            .chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
        && !name.ends_with('-')
        && !name.contains("--")
}

/// Plain words: letters and digits of any script, single spaces and
/// `- , . ( ) ! ?`, and the zero-width non-joiner Persian writes with;
/// nothing at either end but a letter, a digit or a closing mark.
///
/// # Errors
/// What is wrong with `s`, in a few words.
pub fn words_ok(s: &str, max: usize) -> Result<(), String> {
    let n = s.chars().count();
    if n == 0 {
        return Err("is empty".into());
    }
    if n > max {
        return Err(format!("is {n} characters, at most {max}"));
    }
    if let Some(bad) = s.chars().find(|c| {
        !(c.is_alphanumeric()
            || matches!(
                c,
                ' ' | '-' | ',' | '.' | '(' | ')' | '!' | '?' | '\u{200C}'
            ))
    }) {
        return Err(format!(
            "holds {bad:?}; only letters, digits, spaces and - , . ( ) ! ? are kept"
        ));
    }
    if s.starts_with(' ') || s.ends_with(' ') || s.contains("  ") {
        return Err("has a space at an end or two together".into());
    }
    Ok(())
}

/// A picture named by `wallpaper` in a theme's file: a plain `.jpg`,
/// `.png` or `.webp` name (letters, digits, `-`, `_`, `.`; ADR 0421), never
/// a path.
pub fn wallpaper_key_ok(w: &str) -> bool {
    let Some((stem, _)) = crate::still::split(w) else {
        return false;
    };
    !stem.is_empty()
        && w.len() <= 64
        && stem
            .chars()
            .next()
            .is_some_and(|c| c.is_ascii_alphanumeric())
        && stem
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.'))
        && !stem.contains("..")
}

/// A picture in a theme folder's `wallpapers/`: `<n>-<stem>.jpg` (or
/// `.png`, `.webp`; ADR 0421), `n` its place (1 is the theme's own), `stem`
/// lowercase letters, digits and dashes. Gives the place and the stem.
pub fn picture_file(f: &str) -> Option<(u32, &str)> {
    let (rest, _) = crate::still::split(f)?;
    let (n, stem) = rest.split_once('-')?;
    if n.is_empty() || n.len() > 3 || !n.chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    if stem.is_empty()
        || stem.len() > 48
        || !stem
            .chars()
            .next()
            .is_some_and(|c| c.is_ascii_alphanumeric())
        || !stem
            .chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
    {
        return None;
    }
    Some((n.parse().ok()?, stem))
}

/// A path that may be written into a config as it is: absolute, and only
/// ASCII letters, digits and `/ . _ - +`, with no `..` part. A picture
/// whose path is not one is not shown (the base colour is), and `simurvan
/// theme check` says why.
pub fn path_ok(p: &str) -> bool {
    p.starts_with('/')
        && p.len() <= 512
        && p.chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '/' | '.' | '_' | '-' | '+'))
        && !p.split('/').any(|part| part == "..")
}

#[cfg(test)]
mod tests {
    use super::*;

    // ADR 0283: hostile values never reach a renderer.
    #[test]
    fn hostile_names_are_refused() {
        for bad in [
            "",
            "Night",
            "a b",
            "a/b",
            "a.b",
            "-a",
            "a-",
            "a--b",
            "a\"b",
            "a$b",
            "a\nb",
            "ä",
            &"a".repeat(33),
        ] {
            assert!(!name_ok(bad), "{bad:?}");
        }
        for good in ["night", "forest-night", "f2", &"a".repeat(32)] {
            assert!(name_ok(good), "{good:?}");
        }
    }

    #[test]
    fn hostile_words_are_refused() {
        for bad in [
            "",
            " Night",
            "Night ",
            "a  b",
            "x\"]]",
            "d */ e",
            "a <b> & c",
            "line\nbreak",
            "tab\there",
            "$simurvan_base",
            "# comment",
            "a; b",
            "{x}",
            "back\\slash",
            "it's",
            "`cmd`",
            "\u{202E}rtl override",
            "\u{0}",
            &"a".repeat(MAX_DISPLAY_NAME + 1),
        ] {
            assert!(words_ok(bad, MAX_DISPLAY_NAME).is_err(), "{bad:?}");
        }
        for good in [
            "Night",
            "Ember dusk, coral",
            "Sea-teal, honey",
            "Forest (night)!",
            "شب‌تاب",
            "Nacht 2",
        ] {
            assert!(words_ok(good, MAX_DISPLAY_NAME).is_ok(), "{good:?}");
        }
    }

    #[test]
    fn hostile_picture_names_are_refused() {
        for bad in [
            "../etc/passwd.jpg",
            "/usr/share/x.jpg",
            "soar.gif",
            "soar.jpeg",
            "soar.PNG",
            "../x.png",
            "",
            ".jpg",
            "a b.jpg",
            ".hidden.jpg",
            "a..b.jpg",
            "x\n$y.jpg",
            "x\".jpg",
        ] {
            assert!(!wallpaper_key_ok(bad), "{bad:?}");
        }
        assert!(wallpaper_key_ok("valley.jpg"));
        assert!(wallpaper_key_ok("Forest_2.night.jpg"));
        // PNG and WebP beside JPEG (ADR 0421).
        assert!(wallpaper_key_ok("soar.png"));
        assert!(wallpaper_key_ok("soar.webp"));
        for bad in [
            "soar.jpg",
            "1-.jpg",
            "-soar.jpg",
            "1-Soar.jpg",
            "1-so ar.jpg",
            "1-soar.gif",
            "1-soar.PNG",
            "1-soar.jpeg",
            "1234-soar.jpg",
            "a-soar.jpg",
            "1-../x.jpg",
            "1-$x.jpg",
        ] {
            assert_eq!(picture_file(bad), None, "{bad:?}");
        }
        assert_eq!(picture_file("1-soar.jpg"), Some((1, "soar")));
        assert_eq!(picture_file("12-soar-wide.jpg"), Some((12, "soar-wide")));
        assert_eq!(picture_file("2-soar.png"), Some((2, "soar")));
        assert_eq!(picture_file("3-soar.webp"), Some((3, "soar")));
    }

    #[test]
    fn a_path_with_config_syntax_in_it_is_refused() {
        for bad in [
            "rel/x.jpg",
            "/home/a b/x.jpg",
            "/home/a\n$x/x.jpg",
            "/home/a#b/x.jpg",
            "/home/\"/x.jpg",
            "/home/../etc/x.jpg",
            "/home/a;b/x.jpg",
        ] {
            assert!(!path_ok(bad), "{bad:?}");
        }
        assert!(path_ok("/usr/share/simurvan/wallpapers/soar.jpg"));
        assert!(path_ok(
            "/home/saman/.config/simurvan/themes/forest/wallpapers/1-forest.jpg"
        ));
    }
}
