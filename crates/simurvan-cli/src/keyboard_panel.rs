//! The Keyboard panel's side in Rust (ADR 0190): `simurvan keyboard list`,
//! `get`, `set` and `next`.
//!
//! Every layout and variant the system's xkb knows is offered, read from
//! `base.lst` (plain text, one line each), with the keys that switch
//! between layouts. `set` checks each layout against that list, applies
//! the choice at once with `hyprctl eval`, and writes it into a block of
//! `~/.config/simurvan/input.lua` that is the panel's alone; every other
//! line of that file is kept. Options that are not a layout switch
//! (`caps:escape`, `compose:ralt`) are kept as they were.

use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE};
use serde::{Deserialize, Serialize};
use std::fmt::Write as _;
use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

/// The panel's block in the user's input.lua.
pub const BEGIN: &str = "-- simurvan: Keyboard panel (written by the panel; change it there) begin";
pub const END: &str = "-- simurvan: Keyboard panel end";

/// The system's list of layouts, variants and options.
pub const BASE_LST: &str = "/usr/share/X11/xkb/rules/base.lst";

/// The switch a second layout gets when none is chosen: the installer's
/// (ADR 0078).
pub const DEFAULT_SWITCH: &str = "grp:alt_shift_toggle";

/// At most this many layouts at once (xkb's own limit is four groups).
pub const MAX_LAYOUTS: usize = 4;

/// One layout or one variant of it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct XkbLayout {
    pub layout: String,
    /// Empty for the layout itself.
    pub variant: String,
    /// As xkb names it: `Persian`, `Persian (with Persian keypad)`.
    pub title: String,
}

/// A key that switches layouts: `grp:alt_shift_toggle`, `Alt+Shift`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Switch {
    pub option: String,
    pub title: String,
}

#[derive(Debug, Default, Serialize)]
pub struct Catalogue {
    pub layouts: Vec<XkbLayout>,
    pub switches: Vec<Switch>,
}

/// `base.lst` read: its `! layout`, `! variant` and the `grp:` lines of
/// `! option` that toggle (a key pressed once, not held).
pub fn catalogue(text: &str) -> Catalogue {
    let mut out = Catalogue::default();
    let mut titles = std::collections::HashMap::new();
    let mut section = "";
    for line in text.lines() {
        if let Some(s) = line.strip_prefix("! ") {
            section = match s.trim() {
                "layout" => "layout",
                "variant" => "variant",
                "option" => "option",
                _ => "",
            };
            continue;
        }
        let line = line.trim();
        let Some((name, rest)) = line.split_once(char::is_whitespace) else {
            continue;
        };
        let rest = rest.trim();
        match section {
            "layout" => {
                titles.insert(name.to_owned(), rest.to_owned());
                out.layouts.push(XkbLayout {
                    layout: name.to_owned(),
                    variant: String::new(),
                    title: rest.to_owned(),
                });
            }
            "variant" => {
                if let Some((parent, title)) = rest.split_once(": ") {
                    out.layouts.push(XkbLayout {
                        layout: parent.to_owned(),
                        variant: name.to_owned(),
                        title: title.to_owned(),
                    });
                }
            }
            "option"
                if name.starts_with("grp:")
                    && name.contains("toggle")
                    && !name.ends_with("_bidir") =>
            {
                out.switches.push(Switch {
                    option: name.to_owned(),
                    title: rest.to_owned(),
                });
            }
            _ => {}
        }
    }
    // A variant's title names its layout already (`Persian (Afghanistan)`)
    // in most lists; where it does not, say whose it is.
    for l in &mut out.layouts {
        if !l.variant.is_empty()
            && let Some(parent) = titles.get(&l.layout)
            && !l.title.contains('(')
            && !l.title.starts_with(parent.split(' ').next().unwrap_or(""))
        {
            l.title = format!("{parent}: {}", l.title);
        }
    }
    out
}

/// The keyboard as Hyprland has it now.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Setting {
    /// `(layout, variant)`, in order; the first is the one at start.
    pub layouts: Vec<(String, String)>,
    /// The `grp:` option, or empty for none.
    pub switch: String,
    /// The other xkb options, kept as they are.
    pub other_options: Vec<String>,
    pub repeat_rate: u32,
    pub repeat_delay: u32,
}

/// What `hyprctl getoption` prints for a string option that is empty,
/// in its text and in its `-j` `str` alike.
const HYPR_EMPTY: &str = "[[EMPTY]]";

/// A string option as Hyprland gives it, with its word for empty read as
/// empty: `[[EMPTY]]` is no layout, variant or option name.
pub fn hypr_str(s: &str) -> &str {
    if s.trim() == HYPR_EMPTY { "" } else { s }
}

/// `kb_layout`, `kb_variant` and `kb_options` as Hyprland gives them.
pub fn setting_of(layout: &str, variant: &str, options: &str, rate: u32, delay: u32) -> Setting {
    let (layout, variant, options) = (hypr_str(layout), hypr_str(variant), hypr_str(options));
    let variants: Vec<&str> = variant.split(',').collect();
    let layouts = layout
        .split(',')
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .enumerate()
        .map(|(i, l)| {
            (
                l.to_owned(),
                variants.get(i).map_or("", |v| v.trim()).to_owned(),
            )
        })
        .collect();
    let mut switch = String::new();
    let mut other_options = Vec::new();
    for o in options.split(',').map(str::trim).filter(|o| !o.is_empty()) {
        if o.starts_with("grp:") {
            o.clone_into(&mut switch);
        } else {
            other_options.push(o.to_owned());
        }
    }
    Setting {
        layouts,
        switch,
        other_options,
        repeat_rate: rate,
        repeat_delay: delay,
    }
}

/// A name we put in a Lua string: what xkb names use.
fn safe(s: &str) -> bool {
    s.len() <= 64
        && s.chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | ':' | '+' | '(' | ')'))
}

/// Why a setting cannot be used, checked against the system's list.
pub fn check(s: &Setting, cat: &Catalogue) -> Result<(), String> {
    if s.layouts.is_empty() {
        return Err("at least one layout is needed".into());
    }
    if s.layouts.len() > MAX_LAYOUTS {
        return Err(format!("at most {MAX_LAYOUTS} layouts at once"));
    }
    for (i, (l, v)) in s.layouts.iter().enumerate() {
        if !cat
            .layouts
            .iter()
            .any(|c| &c.layout == l && &c.variant == v)
        {
            return Err(if v.is_empty() {
                format!("`{l}` is not a layout this system knows")
            } else {
                format!("`{l}` has no variant `{v}` here")
            });
        }
        if s.layouts[..i].iter().any(|p| p == &(l.clone(), v.clone())) {
            return Err(format!("`{l}` is chosen twice"));
        }
    }
    if s.layouts.len() > 1 && s.switch.is_empty() {
        return Err("two or more layouts need a key to switch between them".into());
    }
    if !s.switch.is_empty() && !cat.switches.iter().any(|c| c.option == s.switch) {
        return Err(format!("`{}` is not a switch this system knows", s.switch));
    }
    if let Some(o) = s.other_options.iter().find(|o| !safe(o)) {
        return Err(format!("`{o}` is not an xkb option"));
    }
    if !(1..=200).contains(&s.repeat_rate) {
        return Err("repeat rate is 1 to 200 a second".into());
    }
    if !(100..=2000).contains(&s.repeat_delay) {
        return Err("repeat delay is 100 to 2000 ms".into());
    }
    Ok(())
}

/// The setting as one line of Lua, read by `hyprctl eval` and input.lua.
pub fn rule(s: &Setting) -> String {
    let layouts: Vec<&str> = s.layouts.iter().map(|(l, _)| l.as_str()).collect();
    let variants: Vec<&str> = s.layouts.iter().map(|(_, v)| v.as_str()).collect();
    let mut options = s.other_options.clone();
    // With one layout there is nothing to switch to (ADR 0078).
    if s.layouts.len() > 1 && !s.switch.is_empty() {
        options.push(s.switch.clone());
    }
    format!(
        "hl.config({{ input = {{ kb_layout = \"{}\", kb_variant = \"{}\", kb_options = \"{}\", repeat_rate = {}, repeat_delay = {} }} }})",
        layouts.join(","),
        variants.join(","),
        options.join(","),
        s.repeat_rate,
        s.repeat_delay
    )
}

/// The user's input.lua with the panel's block holding `line` alone: the
/// block replaced, or added at the end; every other line as it was.
pub fn merge(file: &str, line: &str) -> String {
    merge_block(file, BEGIN, END, line)
}

/// `file` with the block between `begin` and `end` holding `line` alone:
/// replaced, or added at the end; every other line as it was. Shared by
/// the panels that keep a block of their own (Keyboard, Appearance).
pub fn merge_block(file: &str, begin_mark: &str, end_mark: &str, line: &str) -> String {
    let lines: Vec<&str> = file.lines().collect();
    let begin = lines.iter().position(|l| l.trim() == begin_mark);
    let end = begin.and_then(|b| {
        lines[b..]
            .iter()
            .position(|l| l.trim() == end_mark)
            .map(|e| b + e)
    });
    let mut out = String::new();
    if let (Some(b), Some(e)) = (begin, end) {
        for l in &lines[..=b] {
            out.push_str(l);
            out.push('\n');
        }
        out.push_str(line);
        out.push('\n');
        for l in &lines[e..] {
            out.push_str(l);
            out.push('\n');
        }
    } else {
        out.push_str(file);
        if !file.is_empty() && !file.ends_with('\n') {
            out.push('\n');
        }
        if !file.trim().is_empty() {
            out.push('\n');
        }
        let _ = writeln!(out, "{begin_mark}\n{line}\n{end_mark}");
    }
    out
}

/// `layout` or `layout:variant`, as `set --layout` takes it.
pub fn parse_layout(s: &str) -> (String, String) {
    match s.split_once(':') {
        Some((l, v)) => (l.to_owned(), v.to_owned()),
        None => (s.to_owned(), String::new()),
    }
}

/// The keyboard Hyprland types with now: its index in the layouts and
/// xkb's name for it, from `hyprctl -j devices`.
#[derive(Debug, Deserialize)]
struct Devices {
    #[serde(default)]
    keyboards: Vec<Keyboard>,
}
#[derive(Debug, Deserialize)]
struct Keyboard {
    #[serde(default)]
    main: bool,
    #[serde(default)]
    active_keymap: String,
    #[serde(default)]
    active_layout_index: Option<usize>,
}

/// The main keyboard's active layout, or the first keyboard's.
pub fn active(devices_json: &str) -> (usize, String) {
    let Ok(d) = serde_json::from_str::<Devices>(devices_json) else {
        return (0, String::new());
    };
    let k = d
        .keyboards
        .iter()
        .find(|k| k.main)
        .or_else(|| d.keyboards.first());
    k.map_or((0, String::new()), |k| {
        (k.active_layout_index.unwrap_or(0), k.active_keymap.clone())
    })
}

#[derive(Debug, Deserialize)]
struct OptionValue {
    #[serde(default)]
    str: Option<String>,
    #[serde(default)]
    int: Option<i64>,
}

pub(crate) fn hyprctl(args: &[&str]) -> Result<String, ExitCode> {
    use simurvan_system::Exec as _;
    simurvan_system::Bounded(crate::machine::HYPRCTL_LIMIT)
        .output("hyprctl", args)
        .map_err(|e| {
            eprintln!("error: hyprctl {}: {e}", args.first().unwrap_or(&""));
            ExitCode::from(EXIT_IO)
        })
}

fn option(name: &str) -> Result<OptionValue, ExitCode> {
    let out = hyprctl(&["-j", "getoption", name])?;
    serde_json::from_str(&out).map_err(|e| {
        eprintln!("error: hyprctl getoption {name}: {e}");
        ExitCode::from(EXIT_FAILED)
    })
}

fn current() -> Result<Setting, ExitCode> {
    let s = |n| option(n).map(|o| o.str.unwrap_or_default());
    let i = |n, d: u32| option(n).map(|o| o.int.and_then(|v| u32::try_from(v).ok()).unwrap_or(d));
    Ok(setting_of(
        &s("input:kb_layout")?,
        &s("input:kb_variant")?,
        &s("input:kb_options")?,
        i("input:repeat_rate", 35)?,
        i("input:repeat_delay", 250)?,
    ))
}

fn read_catalogue() -> Result<Catalogue, ExitCode> {
    std::fs::read_to_string(BASE_LST)
        .map(|t| catalogue(&t))
        .map_err(|e| {
            eprintln!("error: could not read {BASE_LST}: {e}");
            ExitCode::from(EXIT_IO)
        })
}

fn print<T: Serialize>(v: &T) -> ExitCode {
    match serde_json::to_string(v) {
        Ok(j) => crate::emit(&(j + "\n")).err().unwrap_or(ExitCode::SUCCESS),
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_FAILED)
        }
    }
}

/// `simurvan keyboard list`: every layout, variant and switch, as JSON.
pub fn list() -> ExitCode {
    match read_catalogue() {
        Ok(c) => print(&c),
        Err(c) => c,
    }
}

#[derive(Serialize)]
struct Now {
    #[serde(flatten)]
    setting: Setting,
    /// The layout typing now, by its place in `layouts`.
    active: usize,
    active_title: String,
}

/// `simurvan keyboard get`: the setting now and the layout in use.
pub fn get() -> ExitCode {
    let setting = match current() {
        Ok(s) => s,
        Err(c) => return c,
    };
    let (active, active_title) =
        hyprctl(&["-j", "devices"]).map_or((0, String::new()), |d| active(&d));
    print(&Now {
        setting,
        active,
        active_title,
    })
}

/// `simurvan keyboard next`: type with the next layout.
pub fn next() -> ExitCode {
    match hyprctl(&["switchxkblayout", "all", "next"]) {
        Ok(_) => ExitCode::SUCCESS,
        Err(c) => c,
    }
}

fn user_file() -> Option<PathBuf> {
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config")))?;
    Some(base.join("simurvan").join("input.lua"))
}

pub(crate) fn write_atomic(path: &Path, text: &str) -> std::io::Result<()> {
    let dir = path
        .parent()
        .filter(|d| !d.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    std::fs::create_dir_all(dir)?;
    let (tmp, mut file) = crate::create_temp(dir, path, false)?;
    let result = file
        .write_all(text.as_bytes())
        .and_then(|()| std::fs::rename(&tmp, path));
    if result.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    result
}

/// `simurvan keyboard set`: check, apply now, and keep in input.lua. What
/// is not given stays as it is now.
pub fn set(
    layouts: &[String],
    switch: Option<&str>,
    repeat_rate: Option<u32>,
    repeat_delay: Option<u32>,
) -> ExitCode {
    let mut s = match current() {
        Ok(s) => s,
        Err(c) => return c,
    };
    if !layouts.is_empty() {
        s.layouts = layouts.iter().map(|l| parse_layout(l)).collect();
    }
    if let Some(sw) = switch {
        sw.clone_into(&mut s.switch);
    }
    if s.layouts.len() > 1 && s.switch.is_empty() {
        DEFAULT_SWITCH.clone_into(&mut s.switch);
    }
    if let Some(r) = repeat_rate {
        s.repeat_rate = r;
    }
    if let Some(d) = repeat_delay {
        s.repeat_delay = d;
    }
    let cat = match read_catalogue() {
        Ok(c) => c,
        Err(c) => return c,
    };
    if let Err(e) = check(&s, &cat) {
        eprintln!("error: {e}");
        return ExitCode::from(EXIT_USAGE);
    }
    let line = rule(&s);
    match hyprctl(&["eval", &line]) {
        Ok(o) if o.trim() == "ok" => {}
        Ok(o) => {
            eprintln!("error: hyprctl eval: {}", o.trim());
            return ExitCode::from(EXIT_FAILED);
        }
        Err(c) => return c,
    }
    let Some(path) = user_file() else {
        eprintln!("error: no home to keep the keyboard in");
        return ExitCode::from(EXIT_IO);
    };
    let file = std::fs::read_to_string(&path).unwrap_or_default();
    if let Err(e) = write_atomic(&path, &merge(&file, &line)) {
        eprintln!("error: could not write {}: {e}", path.display());
        return ExitCode::from(EXIT_IO);
    }
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::unwrap_used,
        reason = "a test fails loudly on a broken fixture"
    )]
    use super::*;

    #[test]
    fn atomic_write_leaves_existing_temp_links_untouched() {
        let dir = tempfile::tempdir().unwrap();
        let output = dir.path().join("menu-keys.json");
        let unrelated = dir.path().join("unrelated");
        let links = [
            output.with_extension("tmp"),
            dir.path()
                .join(format!(".menu-keys.json.tmp-{}-0", std::process::id())),
        ];
        std::fs::write(&unrelated, "keep").unwrap();
        std::fs::write(&output, "old").unwrap();
        for link in &links {
            std::os::unix::fs::symlink(&unrelated, link).unwrap();
        }

        write_atomic(&output, "export").unwrap();

        assert_eq!(std::fs::read_to_string(output).unwrap(), "export");
        assert_eq!(std::fs::read_to_string(&unrelated).unwrap(), "keep");
        for link in links {
            assert_eq!(std::fs::read_link(link).unwrap(), unrelated);
        }
    }

    const LST: &str = "! model\n  pc105           Generic 105-key PC\n\n! layout\n  us              English (US)\n  ir              Persian\n  de              German\n\n! variant\n  pes_keypad      ir: Persian (with Persian keypad)\n  ku_ara          ir: Kurdish (Iran, Arabic-Latin)\n  dvorak          us: English (Dvorak)\n  nodeadkeys      de: German (no dead keys)\n  azerty          de: AZERTY\n  azb             ir: Azerbaijani (Iran)\n\n! option\n  grp                  Switching to another layout\n  grp:switch           Right Alt (while pressed)\n  grp:alt_shift_toggle Alt+Shift\n  grp:win_space_toggle Win+Space\n  grp:ctrl_shift_toggle_bidir Left Ctrl+Left Shift chooses previous layout\n  caps:escape          Make Caps Lock an additional Esc\n";

    fn ir_us() -> Setting {
        setting_of(
            "us,ir",
            ",pes_keypad",
            "caps:escape,grp:alt_shift_toggle",
            35,
            250,
        )
    }

    #[test]
    fn every_layout_and_variant_is_offered() {
        let c = catalogue(LST);
        assert_eq!(c.layouts.len(), 9);
        assert!(
            c.layouts
                .iter()
                .any(|l| l.variant == "azb" && l.title == "Azerbaijani (Iran)")
        );
        assert!(c.layouts.contains(&XkbLayout {
            layout: "ir".into(),
            variant: "pes_keypad".into(),
            title: "Persian (with Persian keypad)".into()
        }));
        // A variant whose title does not say its layout is named by it; one
        // that names its own place (`Azerbaijani (Iran)`) is not.
        assert!(
            c.layouts
                .iter()
                .any(|l| l.variant == "azerty" && l.title == "German: AZERTY")
        );
    }

    #[test]
    fn only_keys_pressed_once_switch() {
        let c = catalogue(LST);
        let names: Vec<&str> = c.switches.iter().map(|s| s.option.as_str()).collect();
        assert_eq!(names, ["grp:alt_shift_toggle", "grp:win_space_toggle"]);
    }

    #[test]
    fn hyprlands_options_are_read_back() {
        let s = ir_us();
        assert_eq!(
            s.layouts,
            [
                ("us".into(), String::new()),
                ("ir".into(), "pes_keypad".into())
            ]
        );
        assert_eq!(s.switch, "grp:alt_shift_toggle");
        assert_eq!(s.other_options, ["caps:escape"]);
    }

    #[test]
    fn hyprlands_word_for_empty_is_no_variant_and_no_option() {
        // `hyprctl -j getoption input:kb_variant` on one layout with none:
        // {"option":"input:kb_variant","str":"[[EMPTY]]","set":false}.
        let s = setting_of("de", "[[EMPTY]]", "[[EMPTY]]", 35, 250);
        assert_eq!(s.layouts, [("de".into(), String::new())]);
        assert_eq!(s.switch, "");
        assert!(s.other_options.is_empty(), "{:?}", s.other_options);
        assert!(rule(&s).contains("kb_variant = \"\", kb_options = \"\""));
        assert!(check(&s, &catalogue(LST)).is_ok());
        // And as Hyprland's JSON gives it.
        let o: OptionValue =
            serde_json::from_str(r#"{"option":"input:kb_variant","str":"[[EMPTY]]","set":false}"#)
                .unwrap();
        assert_eq!(hypr_str(o.str.as_deref().unwrap()), "");
        assert_eq!(hypr_str("nodeadkeys"), "nodeadkeys");
        assert_eq!(hypr_str(""), "");
    }

    #[test]
    fn the_rule_keeps_other_options_and_the_switch() {
        assert_eq!(
            rule(&ir_us()),
            "hl.config({ input = { kb_layout = \"us,ir\", kb_variant = \",pes_keypad\", kb_options = \"caps:escape,grp:alt_shift_toggle\", repeat_rate = 35, repeat_delay = 250 } })"
        );
        // One layout: no switch (ADR 0078).
        let one = setting_of("de", "", "grp:alt_shift_toggle", 35, 250);
        assert!(rule(&one).contains("kb_options = \"\""));
    }

    #[test]
    fn a_layout_the_system_does_not_know_is_refused() {
        let c = catalogue(LST);
        assert!(check(&ir_us(), &c).is_ok());
        let mut s = ir_us();
        s.layouts.push(("xx".into(), String::new()));
        assert!(check(&s, &c).unwrap_err().contains("`xx`"));
        let mut s = ir_us();
        s.layouts[1].1 = "nope".into();
        assert!(check(&s, &c).unwrap_err().contains("no variant"));
        let mut s = ir_us();
        s.layouts.push(("us".into(), String::new()));
        assert!(check(&s, &c).unwrap_err().contains("twice"));
        let mut s = ir_us();
        s.switch.clear();
        assert!(check(&s, &c).unwrap_err().contains("switch"));
        let mut s = ir_us();
        s.switch = "grp:switch".into();
        assert!(check(&s, &c).is_err());
        let mut s = ir_us();
        s.other_options.push("x\" }) os.execute(\"".into());
        assert!(check(&s, &c).is_err());
        let mut s = ir_us();
        s.repeat_rate = 0;
        assert!(check(&s, &c).is_err());
        let s = setting_of("us,ir,de,us", ",,,dvorak", "grp:alt_shift_toggle", 35, 250);
        assert!(check(&s, &c).is_ok());
        let s = setting_of(
            "us,ir,de,us,ir",
            ",,,dvorak,ku_ara",
            "grp:alt_shift_toggle",
            35,
            250,
        );
        assert!(check(&s, &c).unwrap_err().contains("at most"));
    }

    #[test]
    fn the_block_is_replaced_and_the_rest_kept() {
        let mine = "-- mine\nhl.config({ input = { sensitivity = 0.2 } })\n";
        let once = merge(mine, "A");
        assert_eq!(once, format!("{mine}\n{BEGIN}\nA\n{END}\n"));
        let twice = merge(&once, "B");
        assert_eq!(twice, format!("{mine}\n{BEGIN}\nB\n{END}\n"));
        assert_eq!(merge("", "A"), format!("{BEGIN}\nA\n{END}\n"));
    }

    #[test]
    fn the_layout_typing_now_is_the_main_keyboards() {
        let j = r#"{"keyboards":[{"name":"a","main":false,"active_keymap":"English (US)","active_layout_index":0},{"name":"b","main":true,"active_keymap":"Persian","active_layout_index":1}]}"#;
        assert_eq!(active(j), (1, "Persian".into()));
        assert_eq!(active("not json"), (0, String::new()));
        assert_eq!(
            parse_layout("ir:pes_keypad"),
            ("ir".into(), "pes_keypad".into())
        );
        assert_eq!(parse_layout("us"), ("us".into(), String::new()));
    }
}
