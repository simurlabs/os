//! Time zones by country, and console keymaps, as lists to pick from
//! (ADR 0024 decisions 2 and 3). Read from the live ISO's own tzdata and
//! kbd, so the list always matches the zones and keymaps that exist.

use std::path::Path;

/// One row of the region list: a country and one of its zones.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Zone {
    pub country: String,
    /// ISO 3166 two-letter code.
    pub code: String,
    pub city: String,
    /// The tz name (`Asia/Tehran`).
    pub zone: String,
    /// Other names people type for the country.
    pub aliases: &'static [&'static str],
}

impl Zone {
    /// `Iran — Tehran (Asia/Tehran)`, or `UTC`.
    pub fn label(&self) -> String {
        if self.code.is_empty() {
            self.zone.clone()
        } else {
            format!("{} \u{2014} {} ({})", self.country, self.city, self.zone)
        }
    }
}

fn aliases(code: &str) -> &'static [&'static str] {
    match code {
        "IR" => &["persia", "\u{627}\u{6cc}\u{631}\u{627}\u{646}"],
        "US" => &["usa", "america"],
        "GB" => &["uk", "england", "britain"],
        "AE" => &["uae", "emirates", "dubai"],
        "DE" => &["deutschland"],
        "NL" => &["holland"],
        "KR" => &["korea"],
        "CZ" => &["czechia"],
        "TR" => &["turkiye"],
        _ => &[],
    }
}

/// Fold what people do not type: case, the accents of Latin letters, and
/// the `_` and `/` of zone names.
pub fn fold(s: &str) -> String {
    s.chars()
        .flat_map(char::to_lowercase)
        .map(|c| match c {
            '\u{e0}'..='\u{e5}' => 'a',
            '\u{e7}' => 'c',
            '\u{e8}'..='\u{eb}' => 'e',
            '\u{ec}'..='\u{ef}' => 'i',
            '\u{f1}' => 'n',
            '\u{f2}'..='\u{f6}' | '\u{f8}' => 'o',
            '\u{f9}'..='\u{fc}' => 'u',
            '\u{fd}' | '\u{ff}' => 'y',
            '_' | '/' | '-' => ' ',
            other => other,
        })
        .collect()
}

/// The time zone a console keymap most likely means, offline: the capital's
/// zone of the one country that keyboard belongs to (`de` -> Berlin, `ir`
/// -> Tehran). None for keyboards used across many zones (`us`) or not
/// tied to one country; the list then starts at UTC.
pub fn guess_zone(keymap: &str) -> Option<&'static str> {
    let base = keymap.split(['-', '_']).next().unwrap_or(keymap);
    let swiss = keymap.contains("CH");
    Some(match base {
        _ if swiss => "Europe/Zurich",
        "de" => "Europe/Berlin",
        "fr" => "Europe/Paris",
        "ir" => "Asia/Tehran",
        "uk" => "Europe/London",
        "it" => "Europe/Rome",
        "es" => "Europe/Madrid",
        "ru" => "Europe/Moscow",
        "trq" | "trf" | "tr" => "Europe/Istanbul",
        "jp106" => "Asia/Tokyo",
        "pl" | "pl2" => "Europe/Warsaw",
        "br" => "America/Sao_Paulo",
        "pt" => "Europe/Lisbon",
        "sv" | "se" => "Europe/Stockholm",
        "no" => "Europe/Oslo",
        "dk" => "Europe/Copenhagen",
        "fi" => "Europe/Helsinki",
        "nl" => "Europe/Amsterdam",
        "be" => "Europe/Brussels",
        "cz" => "Europe/Prague",
        "hu" => "Europe/Budapest",
        "gr" => "Europe/Athens",
        "il" => "Asia/Jerusalem",
        "ua" => "Europe/Kyiv",
        "ro" => "Europe/Bucharest",
        "sk" => "Europe/Bratislava",
        "bg" => "Europe/Sofia",
        "et" | "ee" => "Europe/Tallinn",
        "lt" => "Europe/Vilnius",
        "lv" => "Europe/Riga",
        "is" => "Atlantic/Reykjavik",
        "hr" | "croat" => "Europe/Zagreb",
        "slovene" | "si" => "Europe/Ljubljana",
        _ => return None,
    })
}

/// The time zone a hardware clock kept in local time means, offline once
/// the system clock is right: `offset_min` is the hardware clock minus UTC.
/// Only offsets one zone owns (Iran, Afghanistan, India, Nepal, Myanmar);
/// a whole-hour offset is shared by too many to guess.
pub fn guess_zone_from_offset(offset_min: i64) -> Option<&'static str> {
    const OWNED: [(i64, &str); 5] = [
        (210, "Asia/Tehran"),
        (270, "Asia/Kabul"),
        (330, "Asia/Kolkata"),
        (345, "Asia/Kathmandu"),
        (390, "Asia/Yangon"),
    ];
    OWNED
        .iter()
        .find(|(m, _)| (offset_min - m).abs() <= 2)
        .map(|(_, z)| *z)
}

/// The hardware clock's offset from UTC in minutes, when the system clock
/// has been set from the network (systemd-timesyncd's flag file) and the
/// RTC is readable; `None` otherwise.
pub fn rtc_offset(root: &Path) -> Option<i64> {
    if !root.join("run/systemd/timesync/synchronized").exists() {
        return None;
    }
    let rtc: i64 = std::fs::read_to_string(root.join("sys/class/rtc/rtc0/since_epoch"))
        .ok()?
        .trim()
        .parse()
        .ok()?;
    let now = i64::try_from(
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .ok()?
            .as_secs(),
    )
    .ok()?;
    Some((rtc - now) / 60)
}

/// The region list from `zoneinfo`'s `iso3166.tab` and `zone1970.tab`: UTC
/// first, then one row per country and zone, by country then city. A zone
/// shared by several countries appears under each.
pub fn zones(zoneinfo: &Path) -> Vec<Zone> {
    let mut out = vec![Zone {
        country: String::new(),
        code: String::new(),
        city: String::new(),
        zone: "UTC".into(),
        aliases: &["utc", "gmt"],
    }];
    let names = std::fs::read_to_string(zoneinfo.join("iso3166.tab")).unwrap_or_default();
    let country = |code: &str| {
        names
            .lines()
            .filter(|l| !l.starts_with('#'))
            .find_map(|l| {
                let (c, n) = l.split_once('\t')?;
                (c == code).then(|| n.trim().to_owned())
            })
            .unwrap_or_else(|| code.to_owned())
    };
    let tab = std::fs::read_to_string(zoneinfo.join("zone1970.tab")).unwrap_or_default();
    let mut rows = Vec::new();
    for l in tab.lines().filter(|l| !l.starts_with('#')) {
        let f: Vec<&str> = l.split('\t').collect();
        let (Some(codes), Some(zone)) = (f.first(), f.get(2)) else {
            continue;
        };
        // A zone named here must exist as a file: the installer links it.
        if !zoneinfo.join(zone).is_file() {
            continue;
        }
        let city = zone.rsplit('/').next().unwrap_or(zone).replace('_', " ");
        for code in codes.split(',') {
            rows.push(Zone {
                country: country(code),
                code: code.to_owned(),
                city: city.clone(),
                zone: (*zone).to_owned(),
                aliases: aliases(code),
            });
        }
    }
    rows.sort_by(|a, b| (fold(&a.country), &a.city).cmp(&(fold(&b.country), &b.city)));
    out.extend(rows);
    out
}

/// The rows matching `query`, best first: a country (or alias) that starts
/// with it, then a city that does, then anything containing it (country,
/// code, city, zone). An empty query keeps the list as it is.
pub fn filter(zones: &[Zone], query: &str) -> Vec<usize> {
    let q = fold(query.trim());
    if q.is_empty() {
        return (0..zones.len()).collect();
    }
    let mut ranked: Vec<(u8, usize)> = Vec::new();
    for (i, z) in zones.iter().enumerate() {
        let country = fold(&z.country);
        let city = fold(&z.city);
        let zone = fold(&z.zone);
        let rank = if country.starts_with(&q)
            || z.aliases.iter().any(|a| fold(a).starts_with(&q))
            || fold(&z.code) == q
        {
            0
        } else if city.starts_with(&q) {
            1
        } else if country.contains(&q) || city.contains(&q) || zone.contains(&q) {
            2
        } else {
            continue;
        };
        ranked.push((rank, i));
    }
    ranked.sort_unstable();
    ranked.into_iter().map(|(_, i)| i).collect()
}

/// Layouts most people look for, shown first.
const COMMON: [&str; 10] = [
    "us", "uk", "de", "fr", "es", "it", "ru", "tr", "br-abnt2", "dvorak",
];

/// The console keymaps under `kbd` (`/usr/share/kbd/keymaps`), common
/// layouts first, then the rest by name; never the `include` fragments.
pub fn keymaps(kbd: &Path) -> Vec<String> {
    let mut found = Vec::new();
    let mut stack = vec![kbd.to_path_buf()];
    while let Some(d) = stack.pop() {
        let Ok(rd) = std::fs::read_dir(&d) else {
            continue;
        };
        for e in rd.flatten() {
            let p = e.path();
            let name = e.file_name().to_string_lossy().into_owned();
            if p.is_dir() {
                if name != "include" {
                    stack.push(p);
                }
            } else if let Some(n) = name
                .strip_suffix(".map.gz")
                .or_else(|| name.strip_suffix(".map"))
            {
                found.push(n.to_owned());
            }
        }
    }
    found.sort();
    found.dedup();
    let mut out: Vec<String> = COMMON
        .iter()
        .filter(|c| found.iter().any(|f| f == *c))
        .map(|c| (*c).to_owned())
        .collect();
    out.extend(found.into_iter().filter(|f| !COMMON.contains(&f.as_str())));
    out
}

/// The keymaps containing `query` (folded), those starting with it first.
pub fn filter_keymaps(maps: &[String], query: &str) -> Vec<usize> {
    let q = fold(query.trim());
    let mut v: Vec<(bool, usize)> = maps
        .iter()
        .enumerate()
        .filter(|(_, m)| fold(m).contains(&q))
        .map(|(i, m)| (!fold(m).starts_with(&q), i))
        .collect();
    v.sort_by_key(|(later, _)| *later);
    v.into_iter().map(|(_, i)| i).collect()
}

/// Where systemd keeps the console keymap -> XKB layout table (the same
/// table `localectl` uses).
pub const KBD_MODEL_MAP: &str = "/usr/share/systemd/kbd-model-map";

/// The graphical keyboard layout of a console keymap: what the login
/// screen and the desktop (Hyprland) use, so a password typed on the
/// console during the install is typed the same way after it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Xkb {
    pub layout: String,
    pub variant: String,
}

/// A name safe to write into a Lua string and a config line.
fn xkb_name(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 64
        && s.chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | ','))
}

/// The layout for `keymap` in a `kbd-model-map` table (`console layout
/// model variant options` per line, `-` for none), or `None` when the
/// table has no line for it, or a line that is not a plain name. Where
/// a line names several layouts (`ru` is `us,ru`), the first one that is
/// not `us` is taken, with its variant; [`keyboard_lua`] puts US English
/// back in front of a layout that does not type Latin (ADR 0030).
pub fn xkb_for(table: &str, keymap: &str) -> Option<Xkb> {
    table
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
        .find_map(|l| {
            let f: Vec<&str> = l.split_whitespace().collect();
            if f.len() < 4 || f[0] != keymap {
                return None;
            }
            let none = |v: &str| {
                if v == "-" {
                    String::new()
                } else {
                    v.to_owned()
                }
            };
            let layouts: Vec<&str> = f[1].split(',').collect();
            let variants: Vec<String> = none(f[3]).split(',').map(str::to_owned).collect();
            let i = layouts.iter().position(|l| *l != "us").unwrap_or(0);
            let layout = (*layouts.get(i)?).to_owned();
            let variant = variants.get(i).cloned().unwrap_or_default();
            (xkb_name(&layout) && (variant.is_empty() || xkb_name(&variant)))
                .then_some(Xkb { layout, variant })
        })
}

/// The keymaps of `maps` that have a graphical layout in `table`, in
/// their order: the only ones the installer offers, so the keyboard
/// chosen is the same on the console, at the disk's passphrase, on the
/// login screen and on the desktop.
pub fn with_xkb(maps: Vec<String>, table: &str) -> Vec<String> {
    maps.into_iter()
        .filter(|m| xkb_for(table, m).is_some())
        .collect()
}

/// XKB layouts whose first level types the Latin letters a password is
/// typed with (ADR 0030): every Latin layout `kbd-model-map` names. A
/// layout not listed is taken as not Latin, which only adds US English in
/// front of it: never a machine where the password cannot be typed.
const LATIN: &[&str] = &[
    "be", "br", "ca", "ch", "cz", "de", "dk", "ee", "es", "fi", "fr", "gb", "hr", "hu", "ie", "is",
    "it", "jp", "kr", "latam", "lt", "lv", "nl", "no", "pl", "pt", "ro", "se", "si", "sk", "tr",
    "us",
];

/// Whether `layout` with `variant` types Latin letters at its first level.
/// Serbian is Cyrillic unless a Latin variant is chosen.
pub fn types_latin(layout: &str, variant: &str) -> bool {
    LATIN.contains(&layout) || (layout == "rs" && variant.starts_with("latin"))
}

/// The time zone whose install adds the Persian layout (ADR 0078): a
/// machine set up in Iran types Persian too; anyone else gets only the
/// keyboard they chose.
pub const PERSIAN_ZONE: &str = "Asia/Tehran";

/// The XKB option that switches layouts with Alt+Shift, written only where
/// there is more than one layout to switch to (ADR 0078): with one layout
/// it would only turn Alt+Shift into a group switch that goes nowhere.
pub const GROUP_TOGGLE: &str = "grp:alt_shift_toggle";

/// `/etc/simurvan/keyboard.lua`: the layout chosen at install, read by
/// the login screen, the lock screen and the desktop after their defaults
/// (ADR 0030). The first layout is the one a password is typed with, so
/// it always types Latin: a Latin choice comes first, any other comes
/// after US English. Persian follows only when the time zone chosen at
/// install is [`PERSIAN_ZONE`] (ADR 0078); Alt+Shift switches layouts
/// only when there are two or more.
pub fn keyboard_lua(x: &Xkb, timezone: &str) -> String {
    let mut layouts: Vec<(&str, &str)> = Vec::new();
    if !types_latin(&x.layout, &x.variant) {
        layouts.push(("us", ""));
    }
    layouts.push((&x.layout, &x.variant));
    if timezone == PERSIAN_ZONE && x.layout != "ir" {
        layouts.push(("ir", ""));
    }
    let layout = layouts
        .iter()
        .map(|(l, _)| *l)
        .collect::<Vec<_>>()
        .join(",");
    let variant_line = if x.variant.is_empty() {
        String::new()
    } else {
        let variant = layouts
            .iter()
            .map(|(_, v)| *v)
            .collect::<Vec<_>>()
            .join(",");
        format!("        kb_variant = \"{variant}\",\n")
    };
    let options = if layouts.len() > 1 { GROUP_TOGGLE } else { "" };
    format!(
        "-- Written by simurvan-installer: the keyboard chosen at install, the\n\
         -- same as KEYMAP in /etc/vconsole.conf. Read by the login screen and the\n\
         -- desktop after their defaults; change both together. The first layout\n\
         -- types Latin, as the password does (ADR 0030); Alt+Shift switches\n\
         -- layouts only when there are two or more (ADR 0078).\n\
         hl.config({{\n    input = {{\n        kb_layout = \"{layout}\",\n{variant_line}        kb_options = \"{options}\",\n    }},\n}})\n"
    )
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;

    fn tzdata(t: &Path) {
        let w = |p: &str, s: &str| {
            let p = t.join(p);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(t)).is_ok());
            assert!(std::fs::write(p, s).is_ok());
        };
        w(
            "iso3166.tab",
            "# comment\nIR\tIran\nUS\tUnited States\nDE\tGermany\nCH\tSwitzerland\nCI\tC\u{f4}te d'Ivoire\n",
        );
        w(
            "zone1970.tab",
            "#codes\tcoordinates\tTZ\tcomments\nIR\t+3540+05126\tAsia/Tehran\nUS\t+404251-0740023\tAmerica/New_York\tEastern (most areas)\nUS\t+340308-1181434\tAmerica/Los_Angeles\tPacific\nCH,DE\t+4723+00832\tEurope/Zurich\tBüsingen\nDE\t+5230+01322\tEurope/Berlin\nCI,BF\t+0519-00402\tAfrica/Abidjan\nXX\t+0000+00000\tEurope/Nowhere\n",
        );
        for z in [
            "Asia/Tehran",
            "America/New_York",
            "America/Los_Angeles",
            "Europe/Zurich",
            "Europe/Berlin",
            "Africa/Abidjan",
            "UTC",
        ] {
            w(z, "TZif");
        }
    }

    #[test]
    fn typing_iran_finds_tehran_first_in_any_spelling() {
        let t = tempfile::tempdir().expect("temp dir");
        tzdata(t.path());
        let z = zones(t.path());
        assert_eq!(z[0].zone, "UTC");
        for q in [
            "Iran",
            "iran",
            "IR",
            "ir",
            "persia",
            "tehran",
            "Asia/Teh",
            "\u{627}\u{6cc}\u{631}\u{627}\u{646}",
        ] {
            let f = filter(&z, q);
            assert_eq!(
                f.first().map(|i| z[*i].zone.as_str()),
                Some("Asia/Tehran"),
                "{q}"
            );
        }
        assert_eq!(
            z[filter(&z, "Iran")[0]].label(),
            "Iran \u{2014} Tehran (Asia/Tehran)"
        );
    }

    #[test]
    fn countries_with_many_zones_and_zones_with_many_countries() {
        let t = tempfile::tempdir().expect("temp dir");
        tzdata(t.path());
        let z = zones(t.path());
        let us: Vec<&str> = filter(&z, "united states")
            .iter()
            .map(|i| z[*i].city.as_str())
            .collect();
        assert_eq!(us, ["Los Angeles", "New York"]);
        // Zurich is listed under Germany and Switzerland.
        assert_eq!(z.iter().filter(|r| r.zone == "Europe/Zurich").count(), 2);
        // Accents are not needed; a zone missing from zoneinfo is not offered.
        assert!(
            filter(&z, "cote")
                .iter()
                .any(|i| z[*i].zone == "Africa/Abidjan")
        );
        assert!(!z.iter().any(|r| r.zone == "Europe/Nowhere"));
        assert_eq!(filter(&z, "atlantis"), Vec::<usize>::new());
        assert_eq!(filter(&z, "").len(), z.len());
    }

    const MAP: &str = "# Console  XKB layout  XKB model  XKB variant  XKB options\n\
        us  us  pc105+inet  -  terminate:ctrl_alt_bksp\n\
        uk  gb  pc105+inet  -  terminate:ctrl_alt_bksp\n\
        de-latin1-nodeadkeys  de  pc105  nodeadkeys  terminate:ctrl_alt_bksp\n\
        ru  us,ru  pc105  ,  terminate:ctrl_alt_bksp,grp:shift_toggle\n\
        bad  de\"x  pc105  -  -\n";

    #[test]
    fn graphical_layout_of_a_console_keymap() {
        let x = |l: &str, v: &str| {
            Some(Xkb {
                layout: l.into(),
                variant: v.into(),
            })
        };
        assert_eq!(xkb_for(MAP, "us"), x("us", ""));
        assert_eq!(xkb_for(MAP, "uk"), x("gb", ""));
        assert_eq!(xkb_for(MAP, "de-latin1-nodeadkeys"), x("de", "nodeadkeys"));
        // A line of two layouts: the one that is not US English.
        assert_eq!(xkb_for(MAP, "ru"), x("ru", ""));
        // Not in the table, or not a plain name: never offered.
        assert_eq!(xkb_for(MAP, "fr"), None);
        assert_eq!(xkb_for(MAP, "bad"), None);
        assert_eq!(xkb_for(MAP, "u"), None);
        let maps = vec!["us".to_owned(), "fr".into(), "uk".into(), "bad".into()];
        assert_eq!(with_xkb(maps, MAP), vec!["us".to_owned(), "uk".into()]);
    }

    fn lua_in(l: &str, v: &str, zone: &str) -> String {
        keyboard_lua(
            &Xkb {
                layout: l.into(),
                variant: v.into(),
            },
            zone,
        )
    }

    #[test]
    fn keyboard_lua_keeps_persian_second_in_tehran() {
        let us = lua_in("us", "", "Asia/Tehran");
        assert!(us.contains("kb_layout = \"us,ir\""), "{us}");
        assert!(!us.contains("kb_variant"), "{us}");
        assert!(us.contains("kb_options = \"grp:alt_shift_toggle\""), "{us}");
        let de = lua_in("de", "nodeadkeys", "Asia/Tehran");
        assert!(de.contains("kb_layout = \"de,ir\""), "{de}");
        assert!(de.contains("kb_variant = \"nodeadkeys,\""), "{de}");
        assert!(de.contains("kb_options = \"grp:alt_shift_toggle\""), "{de}");
    }

    #[test]
    fn outside_tehran_only_the_chosen_keyboard_and_no_toggle() {
        // ADR 0078: someone installing in Berlin, New York or UTC never
        // gets Persian, and with one layout Alt+Shift switches nothing.
        for zone in ["UTC", "Europe/Berlin", "America/New_York", "Asia/Dubai", ""] {
            let de = lua_in("de", "nodeadkeys", zone);
            assert!(de.contains("kb_layout = \"de\","), "{zone}: {de}");
            assert!(de.contains("kb_variant = \"nodeadkeys\","), "{zone}: {de}");
            assert!(de.contains("kb_options = \"\","), "{zone}: {de}");
            let us = lua_in("us", "", zone);
            assert!(us.contains("kb_layout = \"us\","), "{zone}: {us}");
            assert!(us.contains("kb_options = \"\","), "{zone}: {us}");
        }
        // Only the exact zone: a look-alike is not Tehran.
        assert!(lua_in("us", "", "asia/tehran").contains("kb_layout = \"us\","));
        assert!(lua_in("us", "", "Asia/Tehran ").contains("kb_layout = \"us\","));
    }

    #[test]
    fn a_layout_that_is_not_latin_comes_after_us_english() {
        let lua = |l: &str, v: &str| lua_in(l, v, "Asia/Tehran");
        assert!(lua("ru", "").contains("kb_layout = \"us,ru,ir\""));
        assert!(lua("ir", "").contains("kb_layout = \"us,ir\""));
        let bg = lua("bg", "phonetic");
        assert!(bg.contains("kb_layout = \"us,bg,ir\""), "{bg}");
        assert!(bg.contains("kb_variant = \",phonetic,\""), "{bg}");
        assert!(lua("rs", "").contains("kb_layout = \"us,rs,ir\""));
        assert!(lua("rs", "latin").contains("kb_layout = \"rs,ir\""));
        assert!(lua("il", "").contains("kb_layout = \"us,il,ir\""));
        // Outside Tehran a layout that is not Latin still comes after US
        // English (ADR 0030), with nothing after it, and the two switch.
        let lua = |l: &str, v: &str| lua_in(l, v, "UTC");
        let ru = lua("ru", "");
        assert!(ru.contains("kb_layout = \"us,ru\","), "{ru}");
        assert!(ru.contains("kb_options = \"grp:alt_shift_toggle\""), "{ru}");
        // Persian chosen anywhere is still Persian after US English.
        assert!(lua("ir", "").contains("kb_layout = \"us,ir\","));
        let bg = lua("bg", "phonetic");
        assert!(bg.contains("kb_layout = \"us,bg\","), "{bg}");
        assert!(bg.contains("kb_variant = \",phonetic\","), "{bg}");
        assert!(lua("rs", "latin").contains("kb_layout = \"rs\","));
        assert!(lua("il", "").contains("kb_layout = \"us,il\","));
    }

    /// systemd's kbd-model-map (src/locale/kbd-model-map, 2026-12-02): the
    /// layout and variant columns of every line.
    const SYSTEMD_LAYOUTS: &str = "ara,us -;be -;bg,us ,phonetic;bg,us -;br -;by,us -;ca -;\
        ch de_nodeadkeys;ch fr;cz qwerty;cz,us -;cz,us qwerty,;de -;de nodeadkeys;dk -;ee -;\
        es -;es dvorak;fi -;fr -;fr latin9;gb -;ge,us -;gr,us -;hr -;hu -;hu qwerty;ie -;il -;\
        is -;it -;jp -;kh,us -;kr -;kz,us -;latam -;lt -;lv apostrophe;lv tilde;mk,us -;nl -;\
        no -;pl -;pt -;ro -;ro cedilla;ro std;ro std_cedilla;rs -;rs latin;ru,us -;se -;si -;\
        sk -;sk qwerty;tj -;tr -;ua,us -;us -;us dvorak;us dvorak-alt-intl;us intl";

    /// Layouts whose first level is not Latin, by the script they type.
    const NOT_LATIN: &[&str] = &[
        "ara", "bg", "by", "ge", "gr", "il", "kh", "kz", "mk", "ru", "tj", "ua",
    ];

    #[test]
    fn every_keyboard_systemd_offers_has_a_latin_first_layout() {
        let mut seen = 0;
        for entry in SYSTEMD_LAYOUTS.split(';') {
            let Some((layouts, variants)) = entry.trim().split_once(' ') else {
                continue;
            };
            let line = format!("k {layouts} pc105 {variants} -\n");
            let Some(xkb) = xkb_for(&line, "k") else {
                continue;
            };
            seen += 1;
            for zone in [PERSIAN_ZONE, "UTC"] {
                let lua = keyboard_lua(&xkb, zone);
                let first = lua
                    .split("kb_layout = \"")
                    .nth(1)
                    .and_then(|r| r.split([',', '"']).next())
                    .unwrap_or_default()
                    .to_owned();
                let cyrillic_serbian = xkb.layout == "rs" && !xkb.variant.starts_with("latin");
                let expect_us = NOT_LATIN.contains(&xkb.layout.as_str()) || cyrillic_serbian;
                assert_eq!(
                    first == "us",
                    expect_us || xkb.layout == "us",
                    "{entry}: {lua}"
                );
                assert!(
                    types_latin(
                        &first,
                        if first == xkb.layout {
                            &xkb.variant
                        } else {
                            ""
                        }
                    ),
                    "{entry}: the first layout {first} does not type Latin"
                );
                assert!(
                    lua.contains(&xkb.layout),
                    "{entry}: the chosen layout is kept"
                );
            }
        }
        assert_eq!(seen, 62);
    }

    #[test]
    fn keymaps_common_first_and_searchable() {
        let t = tempfile::tempdir().expect("temp dir");
        for p in [
            "i386/qwerty/us.map.gz",
            "i386/qwerty/de-latin1.map.gz",
            "i386/qwertz/de.map.gz",
            "i386/azerty/fr.map.gz",
            "i386/include/compose.map",
            "i386/qwerty/uk.map.gz",
            "sun/sunt5-us-cz.map.gz",
        ] {
            let p = t.path().join(p);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(t.path())).is_ok());
            assert!(std::fs::write(p, "x").is_ok());
        }
        let k = keymaps(t.path());
        assert_eq!(&k[..4], ["us", "uk", "de", "fr"]);
        assert!(!k.iter().any(|m| m == "compose"));
        let f: Vec<&str> = filter_keymaps(&k, "de")
            .iter()
            .map(|i| k[*i].as_str())
            .collect();
        assert_eq!(f, ["de", "de-latin1"]);
        assert!(
            filter_keymaps(&k, "us")
                .iter()
                .any(|i| k[*i] == "sunt5-us-cz")
        );
    }

    #[test]
    fn a_keyboard_of_one_country_guesses_its_zone() {
        assert_eq!(guess_zone("de"), Some("Europe/Berlin"));
        assert_eq!(guess_zone("de-latin1-nodeadkeys"), Some("Europe/Berlin"));
        assert_eq!(guess_zone("de_CH-latin1"), Some("Europe/Zurich"));
        assert_eq!(guess_zone("fr_CH"), Some("Europe/Zurich"));
        assert_eq!(guess_zone("ir"), Some("Asia/Tehran"));
        assert_eq!(guess_zone("us"), None);
        assert_eq!(guess_zone("dvorak"), None);
    }

    #[test]
    fn a_local_hardware_clock_guesses_a_zone_only_it_has() {
        assert_eq!(guess_zone_from_offset(210), Some("Asia/Tehran"));
        assert_eq!(guess_zone_from_offset(211), Some("Asia/Tehran"));
        assert_eq!(guess_zone_from_offset(330), Some("Asia/Kolkata"));
        assert_eq!(guess_zone_from_offset(60), None);
        assert_eq!(guess_zone_from_offset(0), None);
        let t = tempfile::tempdir().expect("temp dir");
        let rtc = t.path().join("sys/class/rtc/rtc0");
        assert!(std::fs::create_dir_all(&rtc).is_ok());
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_secs());
        assert!(std::fs::write(rtc.join("since_epoch"), format!("{}\n", now + 210 * 60)).is_ok());
        // Not synchronised: the system clock may be the RTC itself.
        assert_eq!(rtc_offset(t.path()), None);
        assert!(std::fs::create_dir_all(t.path().join("run/systemd/timesync")).is_ok());
        assert!(std::fs::write(t.path().join("run/systemd/timesync/synchronized"), "").is_ok());
        assert!(rtc_offset(t.path()).is_some_and(|m| (209..=210).contains(&m)));
    }
}
