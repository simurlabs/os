//! `simurvan emoji index` (ADR 0330): every emoji the system's font can
//! draw, in the order and groups Unicode gives them, each with its English
//! name, its five skin tones where it has them, and the words people use
//! for it in English and in the person's own languages. The shell's Emoji
//! tab reads it once and searches it itself.
//!
//! The data is the system's: `emoji-test.txt` from the unicode-emoji
//! package and the CLDR annotations from unicode-cldr-annotations. Nothing
//! is bundled, so an update of those packages is an update of the tab.

use serde_json::{Value, json};
use std::collections::HashMap;
use std::path::Path;

/// Where the unicode-emoji package puts the list.
pub const EMOJI_TEST: &str = "/usr/share/unicode/emoji/emoji-test.txt";
/// Where the unicode-cldr-annotations package puts the words, one file per
/// language.
pub const ANNOTATIONS: &str = "/usr/share/unicode/cldr/common/annotations";
/// The font the shell draws emoji with.
pub const FONT: &str = "Noto Color Emoji";

/// The keyboard layouts whose language is not their own code, as the
/// CLDR language that layout is typed in. A layout not here is looked up
/// by its own code (de, fr, ru…), and a code with no annotations adds no
/// language.
const LAYOUT_LANGUAGE: [(&str, &str); 38] = [
    ("us", "en"),
    ("gb", "en"),
    ("au", "en"),
    ("ca", "fr"),
    ("ir", "fa"),
    ("af", "ps"),
    ("ara", "ar"),
    ("eg", "ar"),
    ("iq", "ar"),
    ("ma", "ar"),
    ("sy", "ar"),
    ("il", "he"),
    ("ua", "uk"),
    ("by", "be"),
    ("gr", "el"),
    ("jp", "ja"),
    ("kr", "ko"),
    ("cn", "zh"),
    ("tw", "zh_Hant"),
    ("se", "sv"),
    ("dk", "da"),
    ("cz", "cs"),
    ("ee", "et"),
    ("rs", "sr"),
    ("si", "sl"),
    ("pk", "ur"),
    ("in", "hi"),
    ("bd", "bn"),
    ("br", "pt"),
    ("latam", "es"),
    ("at", "de"),
    ("ch", "de"),
    ("be", "nl"),
    ("vn", "vi"),
    ("kz", "kk"),
    ("ge", "ka"),
    ("am", "hy"),
    ("al", "sq"),
];

/// The CLDR languages for the person: English first, then each layout's
/// and each locale's language, once each.
pub fn languages(layouts: &[String], locales: &[String]) -> Vec<String> {
    let mut out = vec!["en".to_string()];
    let mut push = |l: String| {
        if !l.is_empty() && !out.contains(&l) {
            out.push(l);
        }
    };
    for layout in layouts {
        let code = layout.trim().to_ascii_lowercase();
        let lang = LAYOUT_LANGUAGE
            .iter()
            .find(|(k, _)| *k == code)
            .map_or(code.clone(), |(_, v)| (*v).to_string());
        push(lang);
    }
    for locale in locales {
        // fa_IR.UTF-8 -> fa; C and POSIX are no language.
        let l = locale.split(['_', '.', '@']).next().unwrap_or("");
        if l != "C" && l != "POSIX" {
            push(l.to_ascii_lowercase());
        }
    }
    out
}

/// The code points a font draws, from fontconfig's `%{charset}` (hex
/// ranges, "20 23 30-39 a9").
#[derive(Debug, Default)]
pub struct Charset(Vec<(u32, u32)>);

impl Charset {
    pub fn parse(text: &str) -> Self {
        let mut ranges = Vec::new();
        for part in text.split_whitespace() {
            let (a, b) = part.split_once('-').unwrap_or((part, part));
            if let (Ok(a), Ok(b)) = (u32::from_str_radix(a, 16), u32::from_str_radix(b, 16)) {
                ranges.push((a, b));
            }
        }
        Self(ranges)
    }
    fn has(&self, c: u32) -> bool {
        self.0.iter().any(|&(a, b)| a <= c && c <= b)
    }
    /// Every code point of `e` but the joiner and the emoji selector: a
    /// sequence the font has no glyph for at all is never offered.
    fn draws(&self, e: &str) -> bool {
        e.chars()
            .map(u32::from)
            .filter(|&c| c != 0x200D && c != 0xFE0F)
            .all(|c| self.has(c))
    }
}

fn tone(c: char) -> Option<usize> {
    let c = u32::from(c);
    (0x1F3FB..=0x1F3FF)
        .contains(&c)
        .then(|| (c - 0x1F3FB) as usize)
}

/// The emoji without its skin tones and selectors: the same emoji in every
/// tone, and the key the annotations are found by.
fn plain(e: &str) -> String {
    e.chars()
        .filter(|&c| c != '\u{FE0F}' && tone(c).is_none())
        .collect()
}

fn unescape(t: &str) -> String {
    t.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
        .replace("&amp;", "&")
}

/// One annotations file: for each emoji (by [`plain`]), its name and its
/// words, lower case.
fn annotations(xml: &str) -> HashMap<String, (String, Vec<String>)> {
    let mut out: HashMap<String, (String, Vec<String>)> = HashMap::new();
    for line in xml.lines() {
        let line = line.trim();
        let Some(rest) = line.strip_prefix("<annotation cp=\"") else {
            continue;
        };
        let Some((cp, rest)) = rest.split_once('"') else {
            continue;
        };
        let Some((attrs, rest)) = rest.split_once('>') else {
            continue;
        };
        let Some((text, _)) = rest.split_once("</annotation>") else {
            continue;
        };
        let text = unescape(text).to_lowercase();
        // "↑↑↑" is CLDR's "as the parent locale": nothing of its own.
        if text.is_empty() || text == "↑↑↑" {
            continue;
        }
        let entry = out.entry(plain(&unescape(cp))).or_default();
        if attrs.contains("type=\"tts\"") {
            entry.0 = text;
        } else {
            entry.1 = text
                .split('|')
                .map(|w| w.trim().to_string())
                .filter(|w| !w.is_empty())
                .collect();
        }
    }
    out
}

/// The index from `emoji-test.txt` (`test`), the annotations files of
/// `langs` (`read(lang)`, English first), and the font's code points
/// (`font`; `None` offers everything).
pub fn index(
    test: &str,
    read: &dyn Fn(&str) -> Option<String>,
    langs: &[String],
    font: Option<&Charset>,
) -> Value {
    let mut groups: Vec<Value> = Vec::new();
    let mut emoji: Vec<Value> = Vec::new();
    let mut by_plain: HashMap<String, usize> = HashMap::new();
    let mut group: Option<usize> = None;
    for line in test.lines() {
        if let Some(name) = line.strip_prefix("# group: ") {
            // Components (the tones and hair alone) are parts, not emoji.
            group = (name != "Component").then(|| {
                groups.push(json!({ "name": name, "icon": "" }));
                groups.len() - 1
            });
            continue;
        }
        let Some(g) = group else { continue };
        let Some((cps, rest)) = line.split_once(';') else {
            continue;
        };
        if line.starts_with('#') || !rest.trim_start().starts_with("fully-qualified") {
            continue;
        }
        let Some((_, comment)) = rest.split_once('#') else {
            continue;
        };
        let Some(e) = cps
            .split_whitespace()
            .map(|h| u32::from_str_radix(h, 16).ok().and_then(char::from_u32))
            .collect::<Option<String>>()
        else {
            continue;
        };
        if font.is_some_and(|f| !f.draws(&e)) {
            continue;
        }
        // "😀 E1.0 grinning face": the name is after the version.
        let name = comment
            .trim()
            .splitn(3, ' ')
            .nth(2)
            .unwrap_or("")
            .to_string();
        let tones: Vec<usize> = e.chars().filter_map(tone).collect();
        if tones.is_empty() {
            by_plain.insert(plain(&e), emoji.len());
            if groups[g]["icon"] == "" {
                groups[g]["icon"] = json!(e);
            }
            emoji.push(json!({ "e": e, "g": g, "n": name, "k": [] }));
        } else if tones.iter().all(|&t| t == tones[0]) {
            // One tone throughout: that tone of the emoji it is. Mixed
            // tones (two people, two tones) stay out of the grid.
            if let Some(&i) = by_plain.get(&plain(&e)) {
                if emoji[i].get("v").is_none() {
                    emoji[i]["v"] = json!(["", "", "", "", ""]);
                }
                emoji[i]["v"][tones[0]] = json!(e);
            }
        }
    }
    // A tone the list lacks is the emoji itself.
    for item in &mut emoji {
        if let Some(v) = item.get_mut("v").and_then(Value::as_array_mut)
            && v.iter().any(|t| t == "")
        {
            item.as_object_mut().map(|o| o.remove("v"));
        }
    }
    let mut found = Vec::new();
    for lang in langs {
        let Some(xml) = read(lang) else { continue };
        found.push(lang.clone());
        let words = annotations(&xml);
        for item in &mut emoji {
            let key = plain(item["e"].as_str().unwrap_or(""));
            let Some((name, kw)) = words.get(&key) else {
                continue;
            };
            let own = item["n"].as_str().unwrap_or("").to_string();
            let Some(k) = item["k"].as_array_mut() else {
                continue;
            };
            for w in std::iter::once(name).chain(kw.iter()) {
                if !w.is_empty() && *w != own && !k.iter().any(|x| x == w.as_str()) {
                    k.push(json!(w));
                }
            }
        }
    }
    json!({ "langs": found, "groups": groups, "emoji": emoji })
}

fn font_charset() -> Option<Charset> {
    let out = std::process::Command::new("fc-list")
        .args(["--format", "%{charset}\n", &format!(":family={FONT}")])
        .output()
        .ok()?;
    let text = String::from_utf8_lossy(&out.stdout);
    let first = text.lines().find(|l| !l.trim().is_empty())?;
    Some(Charset::parse(first))
}

pub fn index_cmd(layouts: &[String]) -> std::process::ExitCode {
    let Ok(test) = std::fs::read_to_string(EMOJI_TEST) else {
        let line = json!({ "missing": "unicode-emoji" });
        return match crate::emit(&format!("{line}\n")) {
            Ok(()) => std::process::ExitCode::SUCCESS,
            Err(code) => code,
        };
    };
    let locales: Vec<String> = ["LC_ALL", "LC_MESSAGES", "LANG"]
        .iter()
        .filter_map(|v| std::env::var(v).ok())
        .collect();
    let langs = languages(layouts, &locales);
    let dir = Path::new(ANNOTATIONS);
    let read = |l: &str| std::fs::read_to_string(dir.join(format!("{l}.xml"))).ok();
    let v = index(&test, &read, &langs, font_charset().as_ref());
    match crate::emit(&format!("{v}\n")) {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(code) => code,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const TEST: &str = "\
# group: Smileys & Emotion
# subgroup: face-smiling
1F600                                                  ; fully-qualified     # 😀 E1.0 grinning face
263A FE0F                                              ; fully-qualified     # ☺️ E0.6 smiling face
263A                                                   ; unqualified         # ☺ E0.6 smiling face
# group: People & Body
1F44D                                                  ; fully-qualified     # 👍 E0.6 thumbs up
1F44D 1F3FB                                            ; fully-qualified     # 👍🏻 E1.0 thumbs up: light skin tone
1F44D 1F3FC                                            ; fully-qualified     # 👍🏼 E1.0 thumbs up: medium-light skin tone
1F44D 1F3FD                                            ; fully-qualified     # 👍🏽 E1.0 thumbs up: medium skin tone
1F44D 1F3FE                                            ; fully-qualified     # 👍🏾 E1.0 thumbs up: medium-dark skin tone
1F44D 1F3FF                                            ; fully-qualified     # 👍🏿 E1.0 thumbs up: dark skin tone
261D FE0F                                              ; fully-qualified     # ☝️ E0.6 index pointing up
261D 1F3FB                                             ; fully-qualified     # ☝🏻 E1.0 index pointing up: light skin tone
1F9D1 1F3FB 200D 1F91D 200D 1F9D1 1F3FC                ; fully-qualified     # 🧑🏻‍🤝‍🧑🏼 E12.1 people holding hands: light skin tone, medium-light skin tone
# group: Component
1F3FB                                                  ; component           # 🏻 E1.0 light skin tone
# group: Animals & Nature
1F431                                                  ; fully-qualified     # 🐱 E0.6 cat face
1FAE9                                                  ; fully-qualified     # 🫩 E16.0 face with bags under eyes
";

    fn xml(lang: &str) -> Option<String> {
        match lang {
            "en" => Some(
                r#"<annotation cp="😀">face | grin | grinning face</annotation>
<annotation cp="😀" type="tts">grinning face</annotation>
<annotation cp="👍">+1 | good | like</annotation>
<annotation cp="👍" type="tts">thumbs up</annotation>
<annotation cp="🐱">cat | face &amp; pet</annotation>"#
                    .into(),
            ),
            "fa" => Some(
                r#"<annotation cp="🐱">گربه | صورت</annotation>
<annotation cp="🐱" type="tts">صورت گربه</annotation>
<annotation cp="☺">↑↑↑</annotation>"#
                    .into(),
            ),
            _ => None,
        }
    }

    fn run(font: Option<&Charset>) -> Value {
        let langs = vec!["en".to_string(), "fa".to_string(), "xx".to_string()];
        index(TEST, &xml, &langs, font)
    }

    #[test]
    fn groups_and_order() {
        let v = run(None);
        let names: Vec<&str> = v["groups"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|g| g["name"].as_str())
            .collect();
        assert_eq!(
            names,
            ["Smileys & Emotion", "People & Body", "Animals & Nature"]
        );
        assert_eq!(v["groups"][1]["icon"], "👍");
        let all: Vec<&str> = v["emoji"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|e| e["e"].as_str())
            .collect();
        // Fully qualified only, no component, no mixed tones.
        assert_eq!(all, ["😀", "☺️", "👍", "☝️", "🐱", "🫩"]);
        assert_eq!(v["emoji"][0]["n"], "grinning face");
        assert_eq!(v["langs"], json!(["en", "fa"]));
    }

    #[test]
    fn tones() {
        let v = run(None);
        assert_eq!(v["emoji"][2]["v"], json!(["👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"]));
        // Only one tone listed: no tones offered rather than a gap.
        assert!(v["emoji"][3].get("v").is_none());
        assert!(v["emoji"][0].get("v").is_none());
    }

    #[test]
    fn words_in_every_language() {
        let v = run(None);
        // The name itself is not repeated; the rest once each.
        assert_eq!(v["emoji"][0]["k"], json!(["face", "grin"]));
        assert_eq!(
            v["emoji"][4]["k"],
            json!(["cat", "face & pet", "صورت گربه", "گربه", "صورت"])
        );
        // "↑↑↑" adds nothing.
        assert_eq!(v["emoji"][1]["k"], json!([]));
    }

    #[test]
    fn only_what_the_font_draws() {
        let font = Charset::parse("263a 261d 1f44d 1f600 1f3fb-1f3ff 1f431");
        let all: Vec<String> = run(Some(&font))["emoji"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|e| e["e"].as_str().map(String::from))
            .collect();
        assert_eq!(all, ["😀", "☺️", "👍", "☝️", "🐱"]);
    }

    #[test]
    fn the_persons_languages() {
        let l = |a: &[&str], b: &[&str]| {
            languages(
                &a.iter().map(|s| (*s).to_string()).collect::<Vec<_>>(),
                &b.iter().map(|s| (*s).to_string()).collect::<Vec<_>>(),
            )
        };
        assert_eq!(l(&["us", "ir"], &["fa_IR.UTF-8"]), ["en", "fa"]);
        assert_eq!(l(&["de", "ua"], &["C.UTF-8", "POSIX"]), ["en", "de", "uk"]);
        assert_eq!(l(&[], &[]), ["en"]);
    }
}
