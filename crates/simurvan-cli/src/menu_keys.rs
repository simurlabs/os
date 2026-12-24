//! The menu's search keys in every language (ADR 0303).
//!
//! The menu finds an app by what you mean, whatever language or script you
//! type in and whatever language the app is shown in. Everything slow is
//! done here, once, when the list of apps or the keyboard layouts change,
//! never on a key: the menu's search (`shell/services/MenuText.js`) only
//! walks what this writes.
//!
//! For each app it gathers every name it has in every language
//! (`Name[xx]`, `GenericName[xx]`, `Keywords[xx]`, `X-GNOME-FullName[xx]`)
//! and writes three kinds of key: the names folded (one form for letters
//! people type interchangeably), the names in Latin letters (any script,
//! by `any_ascii`), and a sound skeleton of those Latin letters, so
//! "فایرفاکس", "faierfox" and "firefox" meet. For each keyboard layout of
//! xkeyboard-config it writes which Latin key types each letter, so text
//! typed on the wrong layout is read as the keys that were pressed. And it
//! writes the Latin letters of every letter those layouts and names hold,
//! for the query side.
//!
//! The folding here and `fold` in `MenuText.js` are one rule written
//! twice; `tests/menu_search_test.sh` holds them to each other.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::fmt::Write as _;
use std::path::{Path, PathBuf};

use unicode_normalization::UnicodeNormalization;

/// Bumped when the file's shape changes; the menu reads only its own.
pub const VERSION: u32 = 1;

// ---- Folding -----------------------------------------------------------

/// Marks that are optional over letters: Latin, Greek and Cyrillic
/// accents, Hebrew points, Arabic vowel marks, Syriac points. Marks that
/// are part of the letter (Indic vowel signs, the Japanese voicing marks,
/// Thaana's vowels) stay. The same ranges are in `MenuText.js`.
const OPTIONAL_MARKS: &[(u32, u32)] = &[
    (0x0300, 0x036F),
    (0x0483, 0x0489),
    (0x0591, 0x05BD),
    (0x05BF, 0x05BF),
    (0x05C1, 0x05C2),
    (0x05C4, 0x05C5),
    (0x05C7, 0x05C7),
    (0x0610, 0x061A),
    (0x064B, 0x065F),
    (0x0670, 0x0670),
    (0x06D6, 0x06DC),
    (0x06DF, 0x06E4),
    (0x06E7, 0x06E8),
    (0x06EA, 0x06ED),
    (0x0730, 0x074A),
    (0x1AB0, 0x1AFF),
    (0x1DC0, 0x1DFF),
    (0x20D0, 0x20FF),
    (0xFE20, 0xFE2F),
];

/// The zero of every run of ten decimal digits (Unicode 17, category Nd)
/// that NFKD leaves alone; the others are ASCII after NFKD. The same list
/// is in `MenuText.js`; `tests/menu_search_test.sh` holds both to Unicode.
const DIGIT_ZEROS: &[u32] = &[
    0x0660, 0x06F0, 0x07C0, 0x0966, 0x09E6, 0x0A66, 0x0AE6, 0x0B66, 0x0BE6, 0x0C66, 0x0CE6, 0x0D66,
    0x0DE6, 0x0E50, 0x0ED0, 0x0F20, 0x1040, 0x1090, 0x17E0, 0x1810, 0x1946, 0x19D0, 0x1A80, 0x1A90,
    0x1B50, 0x1BB0, 0x1C40, 0x1C50, 0xA620, 0xA8D0, 0xA900, 0xA9D0, 0xA9F0, 0xAA50, 0xABF0,
    0x104A0, 0x10D30, 0x10D40, 0x11066, 0x110F0, 0x11136, 0x111D0, 0x112F0, 0x11450, 0x114D0,
    0x11650, 0x116C0, 0x116D0, 0x116DA, 0x11730, 0x118E0, 0x11950, 0x11BF0, 0x11C50, 0x11D50,
    0x11DA0, 0x11DE0, 0x11F50, 0x16130, 0x16A60, 0x16AC0, 0x16B50, 0x16D70, 0x1E140, 0x1E2F0,
    0x1E4F0, 0x1E5F1, 0x1E950,
];

fn optional_mark(c: char) -> bool {
    let u = c as u32;
    OPTIONAL_MARKS.iter().any(|&(a, b)| (a..=b).contains(&u))
}

fn digit(c: char) -> Option<char> {
    let u = c as u32;
    DIGIT_ZEROS
        .iter()
        .find(|&&z| (z..z + 10).contains(&u))
        .and_then(|&z| char::from_digit(u - z, 10))
}

/// Letters people type for one another: the Arabic and Persian yeh and
/// kaf, alef with or without hamza, teh marbuta and heh, Hebrew final
/// forms, the Greek final sigma.
fn unify(c: char) -> &'static str {
    match c {
        '\u{064A}' | '\u{0649}' | '\u{0626}' => "\u{06CC}",
        '\u{0643}' => "\u{06A9}",
        '\u{0629}' | '\u{06C0}' => "\u{0647}",
        '\u{0623}' | '\u{0625}' | '\u{0622}' | '\u{0671}' => "\u{0627}",
        '\u{0624}' => "\u{0648}",
        '\u{05DA}' => "\u{05DB}",
        '\u{05DD}' => "\u{05DE}",
        '\u{05DF}' => "\u{05E0}",
        '\u{05E3}' => "\u{05E4}",
        '\u{05E5}' => "\u{05E6}",
        '\u{03C2}' => "\u{03C3}",
        // The zero-width non-joiner and joiner part words; tatweel only
        // stretches a line.
        '\u{200C}' | '\u{200D}' => " ",
        _ => "",
    }
}

fn unified(c: char) -> bool {
    matches!(
        c,
        '\u{064A}'
            | '\u{0649}'
            | '\u{0626}'
            | '\u{0643}'
            | '\u{0629}'
            | '\u{06C0}'
            | '\u{0623}'
            | '\u{0625}'
            | '\u{0622}'
            | '\u{0671}'
            | '\u{0624}'
            | '\u{05DA}'
            | '\u{05DD}'
            | '\u{05DF}'
            | '\u{05E3}'
            | '\u{05E5}'
            | '\u{03C2}'
            | '\u{200C}'
            | '\u{200D}'
            | '\u{0640}'
    )
}

/// One form for what people mean the same: compatibility forms decomposed
/// (NFKD), lower case, optional marks dropped, composed again (NFC), the
/// interchangeable letters as one, every script's digits as ASCII digits.
pub fn fold(s: &str) -> String {
    let lowered: String = s
        .nfkd()
        .flat_map(char::to_lowercase)
        .filter(|&c| !optional_mark(c))
        .collect();
    let mut out = String::with_capacity(lowered.len());
    for c in lowered.nfc() {
        if unified(c) {
            out.push_str(unify(c));
        } else if let Some(d) = digit(c) {
            out.push(d);
        } else {
            out.push(c);
        }
    }
    out
}

/// The Latin letters of any text, folded.
pub fn latin(s: &str) -> String {
    let mut out = String::new();
    let mut start = true;
    for c in s.chars() {
        let l = letter_latin(c);
        // A letter with no Latin letters of its own opening a word is its
        // vowel (the Persian and Arabic alef: اوبسیدین is "awbsydyn"; the
        // Hebrew alef, read as a mark: אובסידיאן is "avvsydy'n").
        if start && c.is_alphabetic() && !l.chars().any(|x| x.is_ascii_alphanumeric()) {
            out.push('a');
        } else {
            out.push_str(&l);
        }
        start = !c.is_alphanumeric();
    }
    out
}

/// One letter in Latin letters, alone (the table the menu reads a query
/// by, letter by letter).
fn letter_latin(c: char) -> String {
    fold(&any_ascii::any_ascii(&c.to_string()))
}

/// The sound of a word in Latin letters: its consonants, the first letter
/// kept, and an opening vowel kept as `a` whichever vowel it is (scripts
/// write it differently: "obsidian" and "absydyn" are both "absdn").
/// "firefox", "fayrfaks" and "faierfox" are all "frfks"; "wi-fi" and
/// "way fay" are "w f".
pub fn skeleton(latin: &str) -> String {
    let mut words = Vec::new();
    // A mark a letter reads as (the Hebrew alef's ') is not a break.
    let latin = latin.replace(['\'', '`'], "");
    for w in latin.split(|c: char| !c.is_ascii_alphanumeric()) {
        if w.is_empty() {
            continue;
        }
        let w = w
            .replace("ph", "f")
            .replace("ck", "k")
            .replace('x', "ks")
            .replace(['q', 'c'], "k")
            // Letters scripts write for one another: b and v (Hebrew ב,
            // Greek β), s and z.
            .replace('v', "b")
            .replace('z', "s");
        let mut out = String::new();
        for (i, c) in w.chars().enumerate() {
            if i > 0 && matches!(c, 'a' | 'e' | 'i' | 'o' | 'u' | 'y' | 'w' | 'h') {
                continue;
            }
            if out.ends_with(c) {
                continue;
            }
            out.push(if i == 0 && matches!(c, 'a' | 'e' | 'i' | 'o' | 'u') {
                'a'
            } else {
                c
            });
        }
        words.push(out);
    }
    words.join(" ")
}

// ---- Apps ----------------------------------------------------------------

/// The keys an app is found by.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct AppKeys {
    /// Every name, folded, in the script it is written in.
    pub names: BTreeSet<String>,
    /// Every name in Latin letters, where that differs.
    pub latin: BTreeSet<String>,
    /// The sound skeleton of every name.
    pub sounds: BTreeSet<String>,
}

const NAME_KEYS: &[&str] = &["Name", "GenericName", "Keywords", "X-GNOME-FullName"];

/// Every name a desktop entry has, in every language.
pub fn entry_names(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut in_entry = false;
    for line in text.lines() {
        let line = line.trim();
        if line.starts_with('[') {
            in_entry = line == "[Desktop Entry]";
            continue;
        }
        if !in_entry || line.starts_with('#') {
            continue;
        }
        let Some((k, v)) = line.split_once('=') else {
            continue;
        };
        let base = k.trim().split('[').next().unwrap_or("");
        if !NAME_KEYS.contains(&base) {
            continue;
        }
        // Read the desktop file's escapes (`\s` and the rest) as the app
        // list does, so a name is searched as it is shown.
        let v = crate::defaults::unescape(v.trim());
        if base == "Keywords" {
            out.extend(
                v.split(';')
                    .map(str::trim)
                    .filter(|w| !w.is_empty())
                    .map(String::from),
            );
        } else if !v.is_empty() {
            out.push(v);
        }
    }
    out
}

pub fn app_keys(names: &[String]) -> AppKeys {
    let mut k = AppKeys::default();
    for n in names {
        let f = fold(n);
        let l = latin(n);
        let s = skeleton(&l);
        if !s.is_empty() {
            k.sounds.insert(s);
        }
        if l != f && !l.is_empty() {
            k.latin.insert(l);
        }
        if !f.is_empty() {
            k.names.insert(f);
        }
    }
    k
}

/// Every desktop entry the menu can show, by its id: the path under
/// `applications/` with `/` as `-` and no `.desktop`, the first data
/// directory winning, as Quickshell names them.
pub fn desktop_files(data_dirs: &[PathBuf]) -> BTreeMap<String, PathBuf> {
    let mut out = BTreeMap::new();
    for dir in data_dirs {
        let root = dir.join("applications");
        let mut stack = vec![root.clone()];
        while let Some(d) = stack.pop() {
            let Ok(rd) = std::fs::read_dir(&d) else {
                continue;
            };
            for e in rd.flatten() {
                let p = e.path();
                if p.is_dir() {
                    stack.push(p);
                } else if p.extension().is_some_and(|x| x == "desktop") {
                    let Ok(rel) = p.strip_prefix(&root) else {
                        continue;
                    };
                    let rel = rel.to_string_lossy();
                    let id = rel
                        .strip_suffix(".desktop")
                        .unwrap_or(&rel)
                        .replace('/', "-");
                    out.entry(id).or_insert(p);
                }
            }
        }
    }
    out
}

// ---- Keyboard layouts ------------------------------------------------------

/// One `xkb_symbols` block of a symbols file.
#[derive(Debug, Default)]
struct Block {
    name: String,
    default: bool,
    includes: Vec<(String, Option<String>)>,
    keys: Vec<(String, Vec<String>)>,
}

fn strip_comments(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut it = s.chars().peekable();
    let mut in_str = false;
    while let Some(c) = it.next() {
        if in_str {
            out.push(c);
            if c == '"' {
                in_str = false;
            }
            continue;
        }
        match c {
            '"' => {
                in_str = true;
                out.push(c);
            }
            '/' if it.peek() == Some(&'/') => {
                for d in it.by_ref() {
                    if d == '\n' {
                        out.push('\n');
                        break;
                    }
                }
            }
            '/' if it.peek() == Some(&'*') => {
                it.next();
                let mut prev = ' ';
                for d in it.by_ref() {
                    if prev == '*' && d == '/' {
                        break;
                    }
                    prev = d;
                }
            }
            '#' => {
                for d in it.by_ref() {
                    if d == '\n' {
                        out.push('\n');
                        break;
                    }
                }
            }
            _ => out.push(c),
        }
    }
    out
}

/// "latin(type4)+inet(evdev)" as its parts.
fn include_parts(spec: &str) -> Vec<(String, Option<String>)> {
    spec.split(['+', '|'])
        .filter(|p| !p.trim().is_empty())
        .map(|p| {
            let p = p.trim();
            let p = p.split(':').next().unwrap_or(p);
            match p.split_once('(') {
                Some((f, v)) => (f.to_string(), Some(v.trim_end_matches(')').to_string())),
                None => (p.to_string(), None),
            }
        })
        .collect()
}

/// The symbols of a key statement's body: the bracket list that is not a
/// `type[...]` or `symbols[...]` index, Group1's when the groups are named.
fn key_symbols(body: &str) -> Vec<String> {
    let b = body.as_bytes();
    let mut first = None;
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'[' {
            let end = body[i..].find(']').map_or(b.len(), |e| i + e);
            let prev = body[..i].trim_end();
            let indexed = prev.ends_with(|c: char| c.is_ascii_alphanumeric() || c == '_');
            if !indexed {
                let named = prev.trim_end_matches('=').trim_end();
                let group1 =
                    named.ends_with("symbols[Group1]") || named.ends_with("symbols[group1]");
                let list: Vec<String> = body[i + 1..end]
                    .split(',')
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty())
                    .collect();
                if group1 {
                    return list;
                }
                if first.is_none() {
                    first = Some(list);
                }
            }
            i = end;
        }
        i += 1;
    }
    first.unwrap_or_default()
}

fn parse_symbols(text: &str) -> Vec<Block> {
    let text = strip_comments(text);
    let mut out = Vec::new();
    let mut rest = text.as_str();
    while let Some(at) = rest.find("xkb_symbols") {
        let flags = rest[..at].rsplit(['}', ';']).next().unwrap_or("");
        let after = &rest[at + "xkb_symbols".len()..];
        let Some(q1) = after.find('"') else { break };
        let Some(q2) = after[q1 + 1..].find('"') else {
            break;
        };
        let name = after[q1 + 1..q1 + 1 + q2].to_string();
        let Some(open) = after.find('{') else { break };
        let mut depth = 0usize;
        let mut close = after.len();
        for (i, c) in after[open..].char_indices() {
            match c {
                '{' => depth += 1,
                '}' => {
                    depth -= 1;
                    if depth == 0 {
                        close = open + i;
                        break;
                    }
                }
                _ => {}
            }
        }
        let body = &after[open + 1..close.min(after.len())];
        let mut block = Block {
            name,
            default: flags.split_whitespace().any(|w| w == "default"),
            ..Block::default()
        };
        // Statements end with ';' outside braces.
        let mut depth = 0i32;
        let mut start = 0;
        for (i, c) in body.char_indices() {
            match c {
                '{' => depth += 1,
                '}' => depth -= 1,
                ';' if depth == 0 => {
                    statement(body[start..i].trim(), &mut block);
                    start = i + 1;
                }
                _ => {}
            }
        }
        statement(body[start..].trim(), &mut block);
        out.push(block);
        rest = &after[(close + 1).min(after.len())..];
    }
    out
}

fn statement(st: &str, block: &mut Block) {
    // An include takes no ';' of its own: it ends at its closing quote, and
    // what follows on is the next statement.
    if let Some(spec) = st
        .strip_prefix("include")
        .or_else(|| st.strip_prefix("augment"))
    {
        let spec = spec.trim_start();
        let Some(body) = spec.strip_prefix('"') else {
            return;
        };
        let Some(end) = body.find('"') else { return };
        block.includes.extend(include_parts(&body[..end]));
        statement(body[end + 1..].trim(), block);
        return;
    }
    let st = st
        .trim_start_matches("replace")
        .trim_start_matches("override")
        .trim_start();
    let Some(k) = st.strip_prefix("key") else {
        return;
    };
    let k = k.trim_start();
    let Some(lt) = k.strip_prefix('<') else {
        return;
    };
    let Some(gt) = lt.find('>') else { return };
    let code = lt[..gt].to_string();
    let Some(open) = lt.find('{') else { return };
    let close = lt.rfind('}').unwrap_or(lt.len());
    let syms = key_symbols(&lt[open + 1..close.max(open + 1)]);
    if !syms.is_empty() {
        block.keys.push((code, syms));
    }
}

/// Keysym names to the letter they type, from xkbcommon's own table (the
/// xkeysym crate, and the names it leaves out in `keysym_aliases.txt`).
fn keysym_chars() -> HashMap<&'static str, char> {
    let mut m = HashMap::new();
    // The legacy keysyms, and the named ones in the Unicode range
    // (Farsi_yeh, Arabic_keheh and the like are 0x01000000 + their letter).
    for raw in (0..=0xFFFFu32).chain(0x0100_0000..=0x0100_FFFF) {
        let k = xkeysym::Keysym::new(raw);
        if let (Some(n), Some(c)) = (k.name(), k.key_char()) {
            m.entry(n.trim_start_matches("XK_")).or_insert(c);
        }
    }
    for line in include_str!("keysym_aliases.txt")
        .lines()
        .filter(|l| !l.starts_with('#'))
    {
        let Some((name, value)) = line.split_once(' ') else {
            continue;
        };
        let Some(raw) = value
            .strip_prefix("0x")
            .and_then(|h| u32::from_str_radix(h, 16).ok())
        else {
            continue;
        };
        if let Some(c) = xkeysym::Keysym::new(raw).key_char() {
            m.entry(name).or_insert(c);
        }
    }
    m
}

fn sym_char(sym: &str, table: &HashMap<&'static str, char>) -> Option<char> {
    if let Some(hex) = sym
        .strip_prefix('U')
        .filter(|h| h.len() >= 4 && h.chars().all(|c| c.is_ascii_hexdigit()))
    {
        return u32::from_str_radix(hex, 16).ok().and_then(char::from_u32);
    }
    if let Some(hex) = sym.strip_prefix("0x") {
        let v = u32::from_str_radix(hex, 16).ok()?;
        return xkeysym::Keysym::new(v).key_char();
    }
    if sym.chars().count() == 1 {
        return sym.chars().next();
    }
    table.get(sym).copied()
}

/// What each key of a layout types, by key code, after its includes.
fn resolve(
    dir: &Path,
    file: &str,
    variant: Option<&str>,
    cache: &mut HashMap<String, Vec<Block>>,
    depth: u32,
) -> BTreeMap<String, Vec<String>> {
    let mut out = BTreeMap::new();
    if depth > 12 || file.contains("..") || file.contains('/') {
        return out;
    }
    if !cache.contains_key(file) {
        let text = std::fs::read_to_string(dir.join(file)).unwrap_or_default();
        cache.insert(file.to_string(), parse_symbols(&text));
    }
    let blocks = &cache[file];
    let block = match variant {
        Some(v) => blocks.iter().position(|b| b.name == v),
        None => blocks
            .iter()
            .position(|b| b.default)
            .or(if blocks.is_empty() { None } else { Some(0) }),
    };
    let Some(bi) = block else { return out };
    let includes = cache[file][bi].includes.clone();
    for (f, v) in includes {
        out.extend(resolve(dir, &f, v.as_deref(), cache, depth + 1));
    }
    // `any` (or `NoSymbol`) at a level keeps what an include put there.
    for (code, syms) in &cache[file][bi].keys {
        let old = out.remove(code).unwrap_or_default();
        let merged = (0..syms.len().max(old.len()))
            .map(|i| match syms.get(i).map(String::as_str) {
                Some("any" | "NoSymbol") | None => old.get(i).cloned().unwrap_or_default(),
                Some(s) => s.to_string(),
            })
            .collect();
        out.insert(code.clone(), merged);
    }
    out
}

fn latin_letter(c: char) -> bool {
    let u = c as u32;
    u < 0x0250 || (0x1E00..=0x1EFF).contains(&u)
}

/// For each layout of xkeyboard-config whose letters are not Latin: what
/// US English types with the same key and level as each of its letters
/// (`a` for ش, `H` for آ on the Persian keys), for the first two levels.
pub fn layout_keys(
    symbols: &Path,
    variants: &[(String, String)],
) -> BTreeMap<String, BTreeMap<char, char>> {
    let table = keysym_chars();
    let mut cache = HashMap::new();
    let us = resolve(symbols, "us", None, &mut cache, 0);
    let mut out = BTreeMap::new();
    let Ok(rd) = std::fs::read_dir(symbols) else {
        return out;
    };
    let mut files: Vec<String> = rd
        .flatten()
        .filter(|e| e.path().is_file())
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .collect();
    files.sort();
    for f in files {
        let keys = resolve(symbols, &f, None, &mut cache, 0);
        if let Some(map) = key_table(&keys, &us, &table) {
            out.insert(f, map);
        }
    }
    // The variants the user types with, as `layout(variant)`: Persian
    // phonetic puts its letters on other keys than the default block.
    for (layout, variant) in variants {
        if variant.is_empty() || layout.contains(['/', '.']) || variant.contains(['/', '.']) {
            continue;
        }
        let keys = resolve(symbols, layout, Some(variant), &mut cache, 0);
        if let Some(map) = key_table(&keys, &us, &table) {
            out.insert(format!("{layout}({variant})"), map);
        }
    }
    out
}

/// One layout's letters to what US English types with the same key and
/// level; `None` for a layout with too few letters of its own to read.
fn key_table(
    keys: &BTreeMap<String, Vec<String>>,
    us: &BTreeMap<String, Vec<String>>,
    table: &HashMap<&'static str, char>,
) -> Option<BTreeMap<char, char>> {
    let mut map = BTreeMap::new();
    // The first level of every key before the second, so a shifted
    // letter never takes the key of an unshifted one. Keyed by the
    // letter as typed (lower case), not folded: ؤ and و are different
    // keys even though they fold alike.
    for level in 0..2 {
        for (code, syms) in keys {
            let Some(base) = us.get(code) else { continue };
            let (Some(s), Some(b)) = (syms.get(level), base.get(level)) else {
                continue;
            };
            let (Some(c), Some(bc)) = (sym_char(s, table), sym_char(b, table)) else {
                continue;
            };
            if !c.is_alphabetic() || latin_letter(c) || !bc.is_ascii_graphic() {
                continue;
            }
            let mut lower = c.to_lowercase();
            let (Some(lc), None) = (lower.next(), lower.next()) else {
                continue;
            };
            map.entry(lc).or_insert(bc);
        }
    }
    (map.len() >= 10).then_some(map)
}

// ---- The file --------------------------------------------------------------

fn json_str(s: &str, out: &mut String) {
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            c if (c as u32) < 0x20 => {
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
    }
    out.push('"');
}

fn json_list<'a>(it: impl Iterator<Item = &'a String>, out: &mut String) {
    out.push('[');
    for (i, s) in it.enumerate() {
        if i > 0 {
            out.push(',');
        }
        json_str(s, out);
    }
    out.push(']');
}

/// The whole file the menu reads: `{ v, apps: { id: { n, l, s } },
/// layouts: { layout: { letter: key } }, latin: { letter: letters } }`.
pub fn build(
    apps: &BTreeMap<String, AppKeys>,
    layouts: &BTreeMap<String, BTreeMap<char, char>>,
) -> String {
    let mut letters = BTreeSet::new();
    for m in layouts.values() {
        letters.extend(m.keys().copied());
    }
    for k in apps.values() {
        for n in &k.names {
            letters.extend(n.chars().filter(|c| !c.is_ascii()));
        }
    }
    let mut out = String::new();
    let _ = write!(out, "{{\"v\":{VERSION},\"apps\":{{");
    for (i, (id, k)) in apps.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        json_str(id, &mut out);
        out.push_str(":{\"n\":");
        json_list(k.names.iter(), &mut out);
        out.push_str(",\"l\":");
        json_list(k.latin.iter(), &mut out);
        out.push_str(",\"s\":");
        json_list(k.sounds.iter(), &mut out);
        out.push('}');
    }
    out.push_str("},\"layouts\":{");
    for (i, (name, m)) in layouts.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        json_str(name, &mut out);
        out.push_str(":{");
        for (j, (c, k)) in m.iter().enumerate() {
            if j > 0 {
                out.push(',');
            }
            json_str(&c.to_string(), &mut out);
            out.push(':');
            json_str(&k.to_string(), &mut out);
        }
        out.push('}');
    }
    out.push_str("},\"latin\":{");
    let mut first = true;
    let mut seen = HashSet::new();
    for c in letters {
        // A letter with no Latin letters of its own (the Persian alef reads
        // as a vowel any_ascii leaves out) is kept as "": it is read, as
        // nothing, rather than left in another script.
        let l = letter_latin(c);
        if !seen.insert(c) {
            continue;
        }
        if !first {
            out.push(',');
        }
        first = false;
        json_str(&c.to_string(), &mut out);
        out.push(':');
        json_str(&l, &mut out);
    }
    out.push_str("}}\n");
    out
}

/// Where the data directories are, as the XDG spec says.
pub fn data_dirs() -> Vec<PathBuf> {
    let mut v = Vec::new();
    let home = std::env::var_os("HOME").map(PathBuf::from);
    match std::env::var_os("XDG_DATA_HOME").filter(|s| !s.is_empty()) {
        Some(d) => v.push(PathBuf::from(d)),
        None => {
            if let Some(h) = &home {
                v.push(h.join(".local/share"));
            }
        }
    }
    let dirs = std::env::var("XDG_DATA_DIRS")
        .ok()
        .filter(|s| !s.is_empty());
    for d in dirs
        .as_deref()
        .unwrap_or("/usr/local/share:/usr/share")
        .split(':')
    {
        if !d.is_empty() {
            v.push(PathBuf::from(d));
        }
    }
    v
}

/// The default place of the file: `$XDG_CACHE_HOME/simurvan/menu-keys.json`.
pub fn default_out() -> Option<PathBuf> {
    match std::env::var_os("XDG_CACHE_HOME").filter(|s| !s.is_empty()) {
        Some(d) => Some(PathBuf::from(d).join("simurvan/menu-keys.json")),
        None => std::env::var_os("HOME")
            .map(|h| PathBuf::from(h).join(".cache/simurvan/menu-keys.json")),
    }
}

/// Every app's keys from these data directories.
pub fn all_apps(dirs: &[PathBuf]) -> BTreeMap<String, AppKeys> {
    desktop_files(dirs)
        .into_iter()
        .filter_map(|(id, p)| {
            std::fs::read_to_string(&p)
                .ok()
                .map(|t| (id, app_keys(&entry_names(&t))))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]
    use super::*;

    #[test]
    fn a_translated_name_is_read_with_its_desktop_file_escapes() {
        // Greptile on #360: `Name[de]=Foo\sBar` must be found by "Foo Bar".
        let names =
            entry_names("[Desktop Entry]\nName=Foo\nName[de]=Foo\\sBar\nKeywords=a\\sb;c\\\\d;\n");
        assert_eq!(names, vec!["Foo", "Foo Bar", "a b", "c\\d"]);
    }

    #[test]
    fn folding_makes_one_form_of_what_people_type_alike() {
        assert_eq!(fold("Files"), "files");
        assert_eq!(fold("كيبورد"), "کیبورد");
        assert_eq!(fold("۱۲٣"), "123");
        assert_eq!(fold("می\u{200C}خواهم"), "می خواهم");
        assert_eq!(fold("Café"), "cafe");
        assert_eq!(fold("ﻓﺎﻳﺮﻓﺎﻛﺲ"), "فایرفاکس");
        assert_eq!(fold("مَدرَسة"), "مدرسه");
        assert_eq!(fold("אָלֶף"), "אלפ");
        assert_eq!(fold("ΟΔΟΣ"), "οδοσ");
        assert_eq!(fold("ＦＩＲＥＦＯＸ"), "firefox");
        // A vowel sign that is part of the letter stays.
        assert_eq!(fold("किताब"), "किताब");
        assert_eq!(fold("が"), "が");
    }

    #[test]
    fn any_script_reads_in_latin_letters() {
        assert_eq!(latin("Firefox"), "firefox");
        assert_eq!(latin("Файрфокс"), "fayrfoks");
        assert_eq!(skeleton(&latin("Файрфокс")), "frfks");
        assert_ne!(latin("फ़ायरफ़ॉक्स"), "");
        assert_ne!(latin("火狐"), "");
    }

    #[test]
    fn the_sound_skeleton_meets_across_scripts() {
        let fx = skeleton("firefox");
        assert_eq!(fx, "frfks");
        assert_eq!(skeleton(&latin("فایرفاکس")), fx);
        assert_eq!(skeleton(&latin("فايرفوكس")), fx);
        assert_eq!(skeleton("faierfox"), fx);
        assert_eq!(skeleton("wi-fi"), skeleton(&latin("وای فای")));
        // An opening vowel, however a script writes it.
        let ob = skeleton("obsidian");
        assert_eq!(ob, "absdn");
        assert_eq!(skeleton(&latin("اوبسیدین")), ob);
        assert_eq!(skeleton(&latin("ابسیدین")), ob);
        assert_eq!(skeleton(&latin("обсидиан")), ob);
        assert_eq!(skeleton(&latin("אובסידיאן")), ob);
        assert_eq!(
            latin("اوبسیدین"),
            "awbsydyn",
            "the opening alef is its vowel"
        );
        assert!(
            !latin("فایرفاکس").contains("aa"),
            "a mid-word alef is unchanged"
        );
    }

    #[test]
    fn every_name_in_every_language_is_read() {
        let t = "[Desktop Entry]\nName=Firefox\nName[ar]=فايرفوكس\nName[fa]=فایرفاکس\nGenericName[ru]=Веб-браузер\nKeywords[de]=Internet;WWW;\nComment=Not a name\n[Desktop Action new]\nName=New Window\n";
        let n = entry_names(t);
        assert_eq!(
            n,
            [
                "Firefox",
                "فايرفوكس",
                "فایرفاکس",
                "Веб-браузер",
                "Internet",
                "WWW"
            ]
        );
        let k = app_keys(&n);
        assert!(k.names.contains("فایرفاکس") && k.names.contains("firefox"));
        assert!(k.sounds.contains("frfks"));
    }

    #[test]
    fn symbols_files_are_read_with_their_includes() {
        let dir = tempfile::tempdir().expect("tempdir");
        std::fs::write(
            dir.path().join("us"),
            "default partial alphanumeric_keys\nxkb_symbols \"basic\" {\n  include \"latin\"\n  name[Group1]= \"English (US)\";\n};\n",
        )
        .expect("us");
        std::fs::write(
            dir.path().join("latin"),
            "default xkb_symbols \"basic\" {\n key <AC01> { [ a, A ] };\n key <AC02> { [ s, S ] };\n key <AC03> { [ d, D ] };\n key <AC07> { [ j, J ] };\n key <AD01> { [ q, Q ] }; // comment\n key <AD02> { [ w, W ] };\n key <AD03> { [ e, E ] };\n key <AD04> { [ r, R ] };\n key <AD05> { [ t, T ] };\n key <AD06> { [ y, Y ] };\n key <AD07> { [ u, U ] };\n key <AD08> { [ i, I ] };\n key <AD09> { [ o, O ] };\n};\n",
        )
        .expect("latin");
        std::fs::write(
            dir.path().join("ir"),
            "default partial alphanumeric_keys\nxkb_symbols \"pes\" {\n include \"ir(base)\"\n};\npartial xkb_symbols \"base\" {\n key <AC01> { type[Group1]=\"FOUR_LEVEL\", [ Arabic_sheen, Arabic_hamzaonyeh ] };\n key <AC02> { symbols[Group1]= [ U0633, Arabic_kasra ] };\n key <AD01> { [ Arabic_dad, Arabic_sukun ] };\n key <AD02> { [ Arabic_sad ] };\n key <AD03> { [ Arabic_theh ] };\n key <AD04> { [ Arabic_qaf ] };\n key <AD05> { [ Arabic_feh ] };\n key <AD06> { [ Arabic_ghain ] };\n key <AD07> { [ Arabic_ain ] };\n key <AD08> { [ Arabic_heh ] };\n key <AC07> { [ Arabic_tehmarbuta ] };\n key <AD09> { [ Arabic_khah ] };\n};\npartial xkb_symbols \"phon\" {\n include \"ir(base)\"\n key <AC01> { [ Arabic_alef ] };\n};\n",
        )
        .expect("ir");
        // `any` keeps the included symbol (the Greek layout's own form).
        std::fs::write(
            dir.path().join("gr"),
            "default partial alphanumeric_keys\nxkb_symbols \"basic\" {\n include \"gr(simple)\"\n key <AC01> {[ any, any, U2015 ]};\n include \"level3(ralt_switch)\"\n};\npartial xkb_symbols \"simple\" {\n key <AC01> {[ Greek_alpha, Greek_ALPHA ]};\n key <AC02> {[ Greek_sigma, Greek_SIGMA ]};\n key <AC03> {[ Greek_delta, Greek_DELTA ]};\n key <AD01> {[ semicolon, colon ]};\n key <AD02> {[ Greek_finalsmallsigma, Greek_SIGMA ]};\n key <AD03> {[ Greek_epsilon, Greek_EPSILON ]};\n key <AD04> {[ Greek_rho, Greek_RHO ]};\n key <AD05> {[ Greek_tau, Greek_TAU ]};\n key <AD06> {[ Greek_upsilon, Greek_UPSILON ]};\n key <AD07> {[ Greek_theta, Greek_THETA ]};\n key <AD08> {[ Greek_iota, Greek_IOTA ]};\n key <AD09> {[ Greek_omicron, Greek_OMICRON ]};\n};\n",
        )
        .expect("gr");
        let l = layout_keys(dir.path(), &[("ir".into(), "phon".into())]);
        assert_eq!(l["gr"].get(&'α'), Some(&'a'));
        assert_eq!(l["gr"].get(&'σ'), Some(&'s'));
        assert_eq!(l["gr"].get(&'ς'), Some(&'w'));
        let ir = &l["ir"];
        // A variant the user types with gets a table of its own.
        assert_eq!(l["ir(phon)"].get(&'ا'), Some(&'a'));
        assert_eq!(l["ir(phon)"].get(&'ش'), None);
        assert_eq!(ir.get(&'ا'), None);
        // ة and ه fold alike but are two keys.
        assert_eq!(ir.get(&'ه'), Some(&'i'));
        assert_eq!(
            ir.get(&'ئ'),
            Some(&'A'),
            "the second level is the shifted key"
        );
        assert_eq!(ir.get(&'ة'), Some(&'j'));
        assert_eq!(ir.get(&'ش'), Some(&'a'));
        assert_eq!(ir.get(&'س'), Some(&'s'));
        assert_eq!(ir.get(&'ض'), Some(&'q'));
        assert!(!l.contains_key("us"), "a Latin layout needs no table");
    }

    #[test]
    fn the_file_is_json_the_menu_reads() {
        let mut apps = BTreeMap::new();
        apps.insert(
            "firefox".to_string(),
            app_keys(&["Firefox".into(), "فایرفاکس".into()]),
        );
        let mut layouts = BTreeMap::new();
        layouts.insert("ir".to_string(), BTreeMap::from([('ش', 'a')]));
        let s = build(&apps, &layouts);
        let v: serde_json::Value = serde_json::from_str(&s).expect("json");
        assert_eq!(v["v"], VERSION);
        assert_eq!(v["apps"]["firefox"]["s"][0], "frfks");
        assert_eq!(v["layouts"]["ir"]["ش"], "a");
        assert!(
            v["latin"]["ش"]
                .as_str()
                .is_some_and(|l| l.starts_with("sh"))
        );
    }

    #[test]
    fn ids_are_quickshells() {
        let dir = tempfile::tempdir().expect("tempdir");
        let a = dir.path().join("a/applications/kde");
        let b = dir.path().join("b/applications");
        std::fs::create_dir_all(&a).expect("a");
        std::fs::create_dir_all(&b).expect("b");
        std::fs::write(a.join("dolphin.desktop"), "[Desktop Entry]\nName=Dolphin\n").expect("w");
        std::fs::write(b.join("firefox.desktop"), "[Desktop Entry]\nName=Firefox\n").expect("w");
        std::fs::write(
            b.join("org.telegram.desktop.desktop"),
            "[Desktop Entry]\nName=Telegram\n",
        )
        .expect("w");
        std::fs::write(
            dir.path().join("a/applications/firefox.desktop"),
            "[Desktop Entry]\nName=Mine\n",
        )
        .expect("w");
        let f = desktop_files(&[dir.path().join("a"), dir.path().join("b")]);
        assert!(f.contains_key("kde-dolphin"));
        assert!(
            f.contains_key("org.telegram.desktop"),
            "only the last .desktop goes"
        );
        assert!(f["firefox"].starts_with(dir.path().join("a")));
    }
}
