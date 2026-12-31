//! `theme.toml`, schema 1 (ADR 0381): the one file a theme is written in.
//!
//! docs/THEME-SPEC.md is the contract; this module follows it. A theme
//! may be as small as its name and three seeds (`[seed]` base, text and
//! accent) and as full as every role, the terminal's sixteen colours, its
//! shape, its background and its motion. A value written is kept exactly
//! as written; only what is left out is grown, by the same derivation as
//! `[seed]` in `colors.toml` ([`crate::seed`]) and settled by the same
//! loop, so the two formats never drift apart. `[background]` and
//! `[motion]` are `theme.json`'s tables, read by the same reader
//! ([`manifest::read_look`]), with the same meaning.
//!
//! `colors.toml` and `theme.json` still read as they always did;
//! [`migrate`] writes the same theme as `theme.toml`, proven to render
//! every app's file byte for byte as before.

use crate::manifest::{self, Background, Manifest, Seeds};
use crate::motion::MotionPrefs;
use crate::readability::Slot;
use crate::seed::{self, PartialColors};
use crate::{Colors, Rgb, Shadow, Shape, Terminal, Theme, Variant, safe};
use serde::Deserialize;
use std::fmt::Write as _;

/// The file's name in a theme folder.
pub const THEME_FILE: &str = "theme.toml";
/// The only schema this Simurvan reads (docs/THEME-SPEC.md).
pub const SCHEMA: u64 = 1;

/// The thirteen roles, in the order the spec lists them.
pub const ROLES: [&str; 13] = manifest::ROLES;

/// `[seed]` as `theme.toml` writes it: three colours, two more if the
/// author wants them, and `mode` only when it is not plain from them.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SeedKeys {
    pub base: Rgb,
    pub text: Rgb,
    pub accent: Rgb,
    #[serde(default)]
    pub second: Option<Rgb>,
    #[serde(default)]
    pub danger: Option<Rgb>,
    #[serde(default)]
    pub mode: Option<Variant>,
}

/// `[shape]`: any key may be left out, and is then Simurvan's own.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
struct ShapeKeys {
    radius_window: Option<u8>,
    radius_control: Option<u8>,
    border_width: Option<u8>,
    shadow: Option<Shadow>,
    window_rounding: Option<u8>,
    window_border: Option<u8>,
}

impl ShapeKeys {
    fn shape(self) -> Shape {
        let d = Shape::default();
        Shape {
            radius_window: self.radius_window.unwrap_or(d.radius_window),
            radius_control: self.radius_control.unwrap_or(d.radius_control),
            border_width: self.border_width.unwrap_or(d.border_width),
            shadow: self.shadow.unwrap_or(d.shadow),
            window_rounding: self.window_rounding.unwrap_or(d.window_rounding),
            window_border: self.window_border.unwrap_or(d.window_border),
        }
    }
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Raw {
    #[serde(default)]
    schema: Option<u64>,
    name: String,
    #[serde(default)]
    display_name: Option<String>,
    #[serde(default)]
    description: Option<String>,
    #[serde(default)]
    author: Option<String>,
    #[serde(default)]
    version: Option<String>,
    #[serde(default)]
    variant: Option<Variant>,
    #[serde(default)]
    wallpaper: Option<String>,
    #[serde(default)]
    seed: Option<SeedKeys>,
    #[serde(default)]
    colors: PartialColors,
    #[serde(default)]
    terminal: Option<Terminal>,
    #[serde(default)]
    shape: Option<ShapeKeys>,
    #[serde(default)]
    background: Option<toml::Value>,
    #[serde(default)]
    motion: Option<toml::Value>,
}

/// What a `theme.toml` wrote, kept with the theme (ADR 0381): the check
/// says which colours are the author's, `--fix` writes only into this
/// file, and apply keeps them as they are.
#[derive(Debug, Clone, PartialEq)]
pub struct Spec {
    pub author: Option<String>,
    pub version: Option<String>,
    pub seed: Option<SeedKeys>,
    /// The roles written in `[colors]`.
    pub colors: PartialColors,
    /// `[terminal] ansi` was written.
    pub terminal_written: bool,
    /// `[background]` was written; without it the folder's first picture
    /// is the theme's, as for `colors.toml`.
    pub background_written: bool,
}

impl Spec {
    /// Whether the author wrote this colour, as opposed to it being grown.
    pub fn wrote(&self, slot: Slot) -> bool {
        match slot {
            Slot::Ansi(_) => self.terminal_written,
            Slot::Role(r) => role_of(&self.colors, r).is_some(),
        }
    }
}

/// The value written for `role`, if any.
pub fn role_of(c: &PartialColors, role: &str) -> Option<Rgb> {
    match role {
        "base" => c.base,
        "surface" => c.surface,
        "raised" => c.raised,
        "border" => c.border,
        "text" => c.text,
        "subtext" => c.subtext,
        "muted" => c.muted,
        "accent" => c.accent,
        "accent_soft" => c.accent_soft,
        "turquoise" => c.turquoise,
        "success" => c.success,
        "warning" => c.warning,
        "danger" => c.danger,
        _ => None,
    }
}

/// A role of a whole palette by its name.
pub fn role_in(c: &Colors, role: &str) -> Option<Rgb> {
    let all = [
        c.base,
        c.surface,
        c.raised,
        c.border,
        c.text,
        c.subtext,
        c.muted,
        c.accent,
        c.accent_soft,
        c.turquoise,
        c.success,
        c.warning,
        c.danger,
    ];
    ROLES.iter().position(|r| *r == role).map(|i| all[i])
}

fn set_role(c: &mut PartialColors, role: &str, v: Rgb) {
    let slot = match role {
        "base" => &mut c.base,
        "surface" => &mut c.surface,
        "raised" => &mut c.raised,
        "border" => &mut c.border,
        "text" => &mut c.text,
        "subtext" => &mut c.subtext,
        "muted" => &mut c.muted,
        "accent" => &mut c.accent,
        "accent_soft" => &mut c.accent_soft,
        "turquoise" => &mut c.turquoise,
        "success" => &mut c.success,
        "warning" => &mut c.warning,
        "danger" => &mut c.danger,
        _ => return,
    };
    *slot = Some(v);
}

fn written_count(c: &PartialColors) -> usize {
    ROLES.iter().filter(|r| role_of(c, r).is_some()).count()
}

/// Whether `[seed]` changes nothing (TH-6): every role is written.
pub fn seed_is_idle(s: &Spec) -> bool {
    s.seed.is_some() && written_count(&s.colors) == ROLES.len()
}

/// The dark or light a theme is when it does not say: light when its
/// ground is lighter than its words.
fn inferred(base: Rgb, text: Rgb) -> Variant {
    if base.luminance() > text.luminance() {
        Variant::Light
    } else {
        Variant::Dark
    }
}

/// The theme's strings checked as data (ADR 0283), and its name as shown.
fn words(r: &Raw) -> Result<String, String> {
    if !safe::name_ok(&r.name) {
        return Err(format!(
            "name: `{}` must be a lowercase letter, then lowercase letters, digits or dashes (at most 32)",
            r.name.escape_debug()
        ));
    }
    let display_name = r
        .display_name
        .clone()
        .unwrap_or_else(|| crate::generate::shown_name(&r.name));
    safe::words_ok(&display_name, safe::MAX_DISPLAY_NAME)
        .map_err(|why| format!("display_name: {why}"))?;
    if let Some(d) = &r.description {
        safe::words_ok(d, safe::MAX_DESCRIPTION).map_err(|why| format!("description: {why}"))?;
    }
    if let Some(a) = &r.author {
        safe::words_ok(a, manifest::MAX_AUTHOR).map_err(|why| format!("author: {why}"))?;
    }
    if let Some(v) = &r.version
        && !manifest::version_ok(v)
    {
        return Err("version: must be a version like 1.0.0 (MAJOR.MINOR.PATCH)".into());
    }
    if let Some(w) = &r.wallpaper
        && !safe::wallpaper_key_ok(w)
    {
        return Err(format!(
            "wallpaper: `{}` must be a plain .jpg file name, beside the theme's file or a built-in theme's picture (such as valley.jpg)",
            w.escape_debug()
        ));
    }
    Ok(display_name)
}

/// `[background]` and `[motion]`, read as `theme.json`'s are (ADR 0354),
/// carried in a manifest so every reader of a theme's look finds them.
fn look(
    r: &Raw,
    display_name: &str,
    variant: Variant,
    colors: &Colors,
) -> Result<Option<Box<Manifest>>, String> {
    if r.background.is_none() && r.motion.is_none() {
        return Ok(None);
    }
    let json = |v: &Option<toml::Value>| {
        v.as_ref()
            .map(|v| serde_json::to_value(v).map_err(|e| e.to_string()))
            .transpose()
    };
    let (background, motion) =
        manifest::read_look(json(&r.background)?.as_ref(), json(&r.motion)?.as_ref())
            .map_err(|e| manifest::joined(&e))?;
    let seeds = r.seed.map_or(
        Seeds {
            accent: colors.accent,
            base: colors.base,
            text: colors.text,
        },
        |s| Seeds {
            accent: s.accent,
            base: s.base,
            text: s.text,
        },
    );
    Ok(Some(Box::new(Manifest {
        name: r.name.clone(),
        display_name: display_name.to_owned(),
        version: r.version.clone().unwrap_or_else(|| "1.0.0".into()),
        author: r.author.clone().unwrap_or_default(),
        variant,
        seed: seeds,
        colors: ROLES
            .iter()
            .filter_map(|k| role_of(&r.colors, k).map(|c| ((*k).to_owned(), c)))
            .collect(),
        background,
        motion,
    })))
}

/// Read a `theme.toml` (ADR 0381), grow what it leaves out and settle the
/// grown colours, as `colors.toml` with `[seed]` is. A theme that reads
/// is returned whether or not it passes the check; the check, and the
/// caller, decide what to do with one that does not.
///
/// # Errors
/// What is wrong, with the key to change.
pub fn parse(text: &str) -> Result<Theme, String> {
    let r: Raw = toml::from_str(text).map_err(|e| e.to_string())?;
    if let Some(s) = r.schema
        && s != SCHEMA
    {
        return Err(format!(
            "schema: must be {SCHEMA}; this Simurvan reads theme.toml schema {SCHEMA} (docs/THEME-SPEC.md)"
        ));
    }
    let display_name = words(&r)?;
    if let (Some(v), Some(m)) = (r.variant, r.seed.and_then(|s| s.mode))
        && v != m
    {
        return Err("variant and [seed] mode differ; keep one".into());
    }
    let variant = match (r.variant, r.seed) {
        (Some(v), _) => v,
        (None, Some(s)) => s.mode.unwrap_or_else(|| inferred(s.base, s.text)),
        (None, None) => match (r.colors.base, r.colors.text) {
            (Some(b), Some(t)) => inferred(b, t),
            _ => return Err("variant: missing; give `variant`, or a [seed]".into()),
        },
    };
    let colors = match r.seed {
        Some(s) => seed::colors(
            &seed::Seed {
                base: s.base,
                text: s.text,
                accent: s.accent,
                second: s.second,
                danger: s.danger,
                mode: variant,
            },
            &r.colors,
        ),
        None => r.colors.complete().ok_or_else(|| {
            format!(
                "[colors] is missing {}; give every role, or a [seed] to grow them from (docs/THEME-SPEC.md)",
                r.colors.missing().join(", ")
            )
        })?,
    };
    let terminal_written = r.terminal.is_some();
    let terminal = r
        .terminal
        .clone()
        .unwrap_or_else(|| seed::terminal(&colors, variant));
    let background_written = r.background.is_some();
    let manifest = look(&r, &display_name, variant, &colors)?;
    let mut t = Theme {
        name: r.name,
        display_name,
        variant,
        description: r.description,
        wallpaper: r.wallpaper,
        colors,
        shape: r.shape.unwrap_or_default().shape(),
        terminal,
        seed: r.seed.map(|s| seed::Seed {
            base: s.base,
            text: s.text,
            accent: s.accent,
            second: s.second,
            danger: s.danger,
            mode: variant,
        }),
        dir: None,
        pictures: Vec::new(),
        preview: None,
        overrides: Vec::new(),
        source: None,
        manifest,
        glass: false,
        spec: Some(Box::new(Spec {
            author: r.author,
            version: r.version,
            seed: r.seed,
            colors: r.colors.clone(),
            terminal_written,
            background_written,
        })),
    };
    // Only what was grown moves; a written colour never does.
    if r.seed.is_some() || !terminal_written {
        crate::settle(
            &mut t,
            crate::fixed_of(&r.colors),
            !terminal_written,
            !terminal_written,
            false,
        );
    }
    Ok(t)
}

/// The films and still a `theme.toml`'s `[background]` names, for install
/// to carry (ADR 0357); `None` when it names none or does not read.
pub fn background_of(text: &str) -> Option<Background> {
    let table: toml::Table = toml::from_str(text).ok()?;
    let bg = serde_json::to_value(table.get("background")?).ok()?;
    manifest::read_look(Some(&bg), None).ok().map(|(b, _)| b)
}

/// A TOML basic string.
fn quoted(v: &str) -> String {
    toml::Value::String(v.to_owned()).to_string()
}

/// A number as TOML writes a float: `1.0`, `0.3333333333333333`.
fn float(x: f64) -> String {
    let s = format!("{x}");
    if s.contains('.') || s.contains('e') || s.contains("inf") || s.contains("NaN") {
        s
    } else {
        format!("{s}.0")
    }
}

/// What [`write`] writes: the keys of one `theme.toml`.
#[derive(Debug, Clone, PartialEq)]
pub struct Doc {
    pub name: String,
    pub display_name: String,
    pub description: Option<String>,
    pub author: Option<String>,
    pub version: Option<String>,
    pub variant: Variant,
    pub wallpaper: Option<String>,
    pub seed: Option<SeedKeys>,
    pub colors: PartialColors,
    pub terminal: Option<[Rgb; 16]>,
    pub shape: Option<Shape>,
    pub background: Option<Background>,
    pub motion: Option<MotionPrefs>,
}

/// A `theme.toml`'s text for `d`, in the spec's order, every value as it
/// is in `d`.
pub fn write(d: &Doc) -> String {
    let mut s = String::new();
    let _ = writeln!(
        s,
        "# {}: a theme for Simurvan, theme.toml schema {SCHEMA} (docs/THEME-SPEC.md).\n# `simurvan theme check {}` says how it reads.\n",
        d.display_name.replace(|c: char| c.is_control(), " "),
        d.name
    );
    let _ = writeln!(s, "schema = {SCHEMA}");
    let _ = writeln!(s, "name = {}", quoted(&d.name));
    let _ = writeln!(s, "display_name = {}", quoted(&d.display_name));
    for (k, v) in [
        ("description", &d.description),
        ("author", &d.author),
        ("version", &d.version),
    ] {
        if let Some(v) = v {
            let _ = writeln!(s, "{k} = {}", quoted(v));
        }
    }
    let _ = writeln!(
        s,
        "variant = {}",
        quoted(match d.variant {
            Variant::Dark => "dark",
            Variant::Light => "light",
        })
    );
    if let Some(w) = &d.wallpaper {
        let _ = writeln!(s, "wallpaper = {}", quoted(w));
    }
    if let Some(sd) = &d.seed {
        s.push_str("\n[seed]\n");
        let _ = writeln!(s, "base   = \"{}\"", sd.base);
        let _ = writeln!(s, "text   = \"{}\"", sd.text);
        let _ = writeln!(s, "accent = \"{}\"", sd.accent);
        if let Some(c) = sd.second {
            let _ = writeln!(s, "second = \"{c}\"");
        }
        if let Some(c) = sd.danger {
            let _ = writeln!(s, "danger = \"{c}\"");
        }
    }
    if written_count(&d.colors) > 0 {
        s.push_str("\n[colors]\n");
        for r in ROLES {
            if let Some(c) = role_of(&d.colors, r) {
                let _ = writeln!(s, "{r:<11} = \"{c}\"");
            }
        }
    }
    if let Some(ansi) = &d.terminal {
        s.push_str("\n[terminal]\n");
        s.push_str(&ansi_lines(ansi));
    }
    if let Some(sh) = &d.shape {
        s.push_str("\n[shape]\n");
        let _ = writeln!(s, "radius_window = {}", sh.radius_window);
        let _ = writeln!(s, "radius_control = {}", sh.radius_control);
        let _ = writeln!(s, "border_width = {}", sh.border_width);
        let _ = writeln!(
            s,
            "shadow = \"{}\"",
            match sh.shadow {
                Shadow::None => "none",
                Shadow::Soft => "soft",
                Shadow::Deep => "deep",
            }
        );
        let _ = writeln!(s, "window_rounding = {}", sh.window_rounding);
        let _ = writeln!(s, "window_border = {}", sh.window_border);
    }
    if let Some(b) = &d.background {
        write_background(&mut s, b);
    }
    if let Some(m) = &d.motion {
        s.push_str("\n[motion]\n");
        let _ = writeln!(s, "fps = {}", m.fps);
        let _ = writeln!(s, "scale = {}", float(m.scale));
        let _ = writeln!(s, "battery_fps = {}", m.battery_fps);
        let _ = writeln!(s, "battery_scale = {}", float(m.battery_scale));
        let _ = writeln!(s, "still_below_percent = {}", m.still_below_percent);
    }
    s
}

/// `[background]` as `theme.json`'s background means it.
fn write_background(s: &mut String, b: &Background) {
    s.push_str("\n[background]\n");
    match b {
        Background::Still { path } => {
            s.push_str("kind = \"still\"\n");
            if let Some(p) = path {
                let _ = writeln!(s, "path = {}", quoted(p));
            }
        }
        Background::Video {
            intro,
            looped,
            path,
        } => {
            s.push_str("kind = \"video\"\n");
            for (k, v) in [("intro", intro), ("loop", looped), ("path", path)] {
                if let Some(v) = v {
                    let _ = writeln!(s, "{k} = {}", quoted(v));
                }
            }
        }
        Background::Shader {
            shader,
            params,
            intro,
            period,
            still_at,
        } => {
            s.push_str("kind = \"shader\"\n");
            let _ = writeln!(s, "shader = {}", quoted(shader));
            let _ = writeln!(s, "period = {}", float(*period));
            let _ = writeln!(s, "still_at = {}", float(*still_at));
            s.push_str("\n[background.params]\n");
            for (k, v) in params {
                let _ = writeln!(s, "{k} = {}", float(*v));
            }
            s.push_str("\n[background.intro]\n");
            let _ = writeln!(s, "style = {}", quoted(&intro.style));
            let _ = writeln!(s, "seconds = {}", float(intro.seconds));
        }
    }
}

/// `ansi = [...]`, eight colours a line.
fn ansi_lines(ansi: &[Rgb; 16]) -> String {
    let row = |r: &[Rgb]| {
        r.iter()
            .map(|c| format!("\"{c}\""))
            .collect::<Vec<_>>()
            .join(", ")
    };
    format!(
        "ansi = [\n    {},\n    {},\n]\n",
        row(&ansi[..8]),
        row(&ansi[8..])
    )
}

/// The same theme as `theme.toml` (ADR 0381): `old` as `colors.toml` or
/// `theme.json` made it, its author's values kept and only what they left
/// out left to grow. Every colour the new file would grow differently is
/// written as `old` has it, until the theme it reads as has the very
/// same colours, shape and look. `src` is the `colors.toml` text `old`
/// was read from, so its own written keys are known; `None` for a
/// `theme.json` theme, whose manifest says them. `old`'s manifest, when
/// it has one, gives the background, motion, author and version.
///
/// # Errors
/// `old` is already a `theme.toml` theme, or no file reads as it does.
pub fn migrate(old: &Theme, src: Option<&str>) -> Result<String, String> {
    if old.spec.is_some() {
        return Err(format!("{} is a theme.toml theme already", old.name));
    }
    let mut d = Doc {
        name: old.name.clone(),
        display_name: old.display_name.clone(),
        description: old.description.clone(),
        author: None,
        version: None,
        variant: old.variant,
        wallpaper: old.wallpaper.clone(),
        seed: None,
        colors: PartialColors::default(),
        terminal: None,
        shape: (old.shape != Shape::default()).then(|| old.shape.clone()),
        background: None,
        motion: None,
    };
    // The keys the old file wrote: colors.toml's own when it is given
    // (a built-in's background comes from its theme.json beside it), else
    // the manifest's.
    if let Some(src) = src {
        let raw: toml::Table = toml::from_str(src).map_err(|e| e.to_string())?;
        if let Some(sd) = &old.seed {
            d.seed = Some(SeedKeys {
                base: sd.base,
                text: sd.text,
                accent: sd.accent,
                second: sd.second,
                danger: sd.danger,
                mode: None,
            });
        }
        if let Some(colors) = raw.get("colors").and_then(toml::Value::as_table) {
            for k in colors.keys() {
                if let Some(c) = role_in(&old.colors, k) {
                    set_role(&mut d.colors, k, c);
                }
            }
        }
        if raw.contains_key("terminal") {
            d.terminal = Some(old.terminal.ansi);
        }
    } else if let Some(m) = &old.manifest {
        d.seed = Some(SeedKeys {
            base: m.seed.base,
            text: m.seed.text,
            accent: m.seed.accent,
            second: None,
            danger: None,
            mode: None,
        });
        for (k, c) in &m.colors {
            set_role(&mut d.colors, k, *c);
        }
    }
    if let Some(m) = &old.manifest {
        d.author = Some(m.author.clone()).filter(|a| !a.is_empty());
        d.version = Some(m.version.clone());
        // A manifest's background is always written: in theme.json no
        // background is the base colour, in theme.toml the first picture.
        d.background = Some(m.background.clone());
        d.motion = Some(m.motion);
    }
    // Write what grows otherwise, until nothing does: each round writes at
    // least one more value, so at most every role and the terminal.
    for _ in 0..=ROLES.len() + 1 {
        let text = write(&d);
        let new = parse(&text).map_err(|e| format!("the written theme.toml does not read: {e}"))?;
        let mut grew = false;
        for r in ROLES {
            let (want, got) = (role_in(&old.colors, r), role_in(&new.colors, r));
            if want != got
                && let Some(c) = want
            {
                set_role(&mut d.colors, r, c);
                grew = true;
            }
        }
        if grew {
            continue;
        }
        if new.terminal != old.terminal {
            d.terminal = Some(old.terminal.ansi);
            continue;
        }
        let look = |t: &Theme| {
            t.manifest
                .as_ref()
                .map(|m| (m.background.clone(), m.motion))
        };
        if new.variant != old.variant
            || new.shape != old.shape
            || new.display_name != old.display_name
            || look(&new) != look(old)
        {
            return Err(format!(
                "{}: the theme.toml does not read the same",
                old.name
            ));
        }
        return Ok(text);
    }
    Err(format!(
        "{}: no theme.toml reads as this theme does",
        old.name
    ))
}

/// The text of a `theme.toml` with each of `fixes` written in (ADR 0381,
/// `simurvan theme check --fix`): a role in `[colors]`, a terminal colour
/// in `[terminal] ansi` (the whole sixteen from `ansi` when the file grew
/// them). Edited line by line, so the author's comments and order stay;
/// when the file's shape does not allow it, written again from its table.
///
/// # Errors
/// The text is not TOML, or the result does not hold the values.
pub fn with_values(text: &str, fixes: &[(Slot, Rgb)], ansi: &[Rgb; 16]) -> Result<String, String> {
    let mut out = text.to_owned();
    let mut ansi = *ansi;
    let mut ansi_changed = false;
    for (slot, c) in fixes {
        match slot {
            Slot::Role(r) => out = set_line(&out, "colors", r, &format!("\"{c}\"")),
            Slot::Ansi(i) => {
                if let Some(a) = ansi.get_mut(*i) {
                    *a = *c;
                    ansi_changed = true;
                }
            }
        }
    }
    if ansi_changed {
        out = set_ansi(&out, &ansi);
    }
    if holds(&out, fixes) {
        return Ok(out);
    }
    // A dotted key, an inline table: written again from its table.
    let mut table: toml::Table = toml::from_str(text).map_err(|e| e.to_string())?;
    for (slot, c) in fixes {
        let key = match slot {
            Slot::Role(r) => ("colors", (*r).to_owned()),
            Slot::Ansi(_) => continue,
        };
        let entry = table
            .entry(key.0)
            .or_insert_with(|| toml::Value::Table(toml::Table::new()));
        if let Some(t) = entry.as_table_mut() {
            t.insert(key.1, toml::Value::String(c.to_string()));
        }
    }
    if ansi_changed {
        let mut term = toml::Table::new();
        term.insert(
            "ansi".into(),
            toml::Value::Array(
                ansi.iter()
                    .map(|c| toml::Value::String(c.to_string()))
                    .collect(),
            ),
        );
        table.insert("terminal".into(), toml::Value::Table(term));
    }
    let again = toml::to_string(&table).map_err(|e| e.to_string())?;
    if holds(&again, fixes) {
        Ok(again)
    } else {
        Err("the fixes could not be written into theme.toml".into())
    }
}

/// Whether `text` holds every one of `fixes`.
fn holds(text: &str, fixes: &[(Slot, Rgb)]) -> bool {
    let Ok(t) = toml::from_str::<toml::Table>(text) else {
        return false;
    };
    let hex = |v: Option<&toml::Value>| v.and_then(toml::Value::as_str).map(str::to_owned);
    fixes.iter().all(|(slot, c)| {
        let got = match slot {
            Slot::Role(r) => hex(t.get("colors").and_then(|x| x.get(*r))),
            Slot::Ansi(i) => hex(t
                .get("terminal")
                .and_then(|x| x.get("ansi"))
                .and_then(|a| a.get(*i))),
        };
        got.is_some_and(|g| g.eq_ignore_ascii_case(&c.to_string()))
    })
}

/// The table a line opens, when it opens one: `[colors]` is `colors`.
fn header(line: &str) -> Option<&str> {
    let t = line.trim();
    if t.starts_with("[[") {
        return Some("");
    }
    let inner = t.strip_prefix('[')?;
    let end = inner.find(']')?;
    Some(inner[..end].trim())
}

/// `text` with `key = value` set in `[table]`: the key's line changed in
/// place (its comment kept), else added at the table's end, else the
/// table added at the end of the file.
fn set_line(text: &str, table: &str, key: &str, value: &str) -> String {
    let lines: Vec<&str> = text.lines().collect();
    let mut in_table = false;
    let mut last_in_table: Option<usize> = None;
    for (i, line) in lines.iter().enumerate() {
        if let Some(h) = header(line) {
            in_table = h == table;
            if in_table {
                last_in_table = Some(i);
            }
            continue;
        }
        if !in_table {
            continue;
        }
        let trimmed = line.trim();
        if !trimmed.is_empty() && !trimmed.starts_with('#') {
            last_in_table = Some(i);
        }
        let Some((k, rest)) = line.split_once('=') else {
            continue;
        };
        if k.trim() != key {
            continue;
        }
        // The value is a string, basic or literal; its comment, if any,
        // after it.
        let after = string_end(rest).map_or("", |e| &rest[e..]);
        let mut out: Vec<String> = lines.iter().map(|l| (*l).to_owned()).collect();
        out[i] = format!("{k}= {value}{after}");
        return join(&out, text);
    }
    let mut out: Vec<String> = lines.iter().map(|l| (*l).to_owned()).collect();
    if let Some(i) = last_in_table {
        out.insert(i + 1, format!("{key} = {value}"));
    } else {
        if out.last().is_some_and(|l| !l.trim().is_empty()) {
            out.push(String::new());
        }
        out.push(format!("[{table}]"));
        out.push(format!("{key} = {value}"));
    }
    join(&out, text)
}

/// `text` with `[terminal] ansi` set to `ansi`: the array's sixteen strings
/// changed in place, else the key written whole.
fn set_ansi(text: &str, ansi: &[Rgb; 16]) -> String {
    // In place: the sixteen "#RRGGBB" after `ansi =` inside [terminal].
    let mut in_table = false;
    let mut offset = 0;
    let mut start = None;
    for line in text.split_inclusive('\n') {
        if let Some(h) = header(line) {
            in_table = h == "terminal";
        } else if in_table
            && line
                .split_once('=')
                .is_some_and(|(k, _)| k.trim() == "ansi")
        {
            start = Some(offset);
            break;
        }
        offset += line.len();
    }
    if let Some(at) = start {
        let mut out = text[..at].to_owned();
        let mut rest = &text[at..];
        let mut done = 0;
        while done < 16 {
            // Each colour is written back in its own kind of quotes; what
            // lies between them (commas, notes) is kept as it is.
            let Some((a, b, quote)) = next_string(rest) else {
                break;
            };
            out.push_str(&rest[..a]);
            let _ = write!(out, "{quote}{}{quote}", ansi[done]);
            rest = &rest[b..];
            done += 1;
        }
        if done == 16 {
            out.push_str(rest);
            return out;
        }
    }
    let mut out = text.to_owned();
    if !out.ends_with('\n') {
        out.push('\n');
    }
    if text.lines().any(|l| header(l) == Some("terminal")) {
        // A [terminal] without a plain ansi array: the table writer.
        return out;
    }
    out.push_str("\n[terminal]\n");
    out.push_str(&ansi_lines(ansi));
    out
}

/// The next string in an array's text: where it starts, where it ends
/// (past its closing quote) and its quote. Read as TOML reads it: a `#`
/// outside a string is a note to the line's end, whatever it says; a basic
/// string `"…"` may hold escapes (`\"`), a literal one `'…'` may not; both
/// may be triple-quoted. `None` at the array's `]` or the text's end.
fn next_string(text: &str) -> Option<(usize, usize, char)> {
    let b = text.as_bytes();
    let mut i = 0;
    while i < b.len() {
        match b[i] {
            b']' => return None,
            b'#' => {
                i = text[i..].find('\n').map_or(b.len(), |e| i + e);
            }
            q @ (b'"' | b'\'') => {
                let basic = q == b'"';
                let triple = b.get(i..i + 3) == Some(&[q, q, q][..]);
                let mut j = i + if triple { 3 } else { 1 };
                while j < b.len() {
                    if basic && b[j] == b'\\' {
                        j += 2;
                    } else if b[j] == q && (!triple || b.get(j..j + 3) == Some(&[q, q, q][..])) {
                        j += if triple { 3 } else { 1 };
                        // A triple-quoted string may end with one or two
                        // of its own quotes before the closing three.
                        while triple && b.get(j) == Some(&q) {
                            j += 1;
                        }
                        return Some((i, j, char::from(q)));
                    } else if !triple && b[j] == b'\n' {
                        return None;
                    } else {
                        j += 1;
                    }
                }
                return None;
            }
            _ => i += 1,
        }
    }
    None
}

/// Where the string `rest` begins with (after spaces) ends: past its
/// closing quote, a basic `"…"` or a literal `'…'` string alike, so what
/// follows it (a comment) is kept. A colour holds no escapes.
fn string_end(rest: &str) -> Option<usize> {
    let start = rest.len() - rest.trim_start().len();
    let quote = rest[start..]
        .chars()
        .next()
        .filter(|c| *c == '"' || *c == '\'')?;
    let close = rest[start + 1..].find(quote)?;
    Some(start + 1 + close + 1)
}

fn join(lines: &[String], like: &str) -> String {
    let mut s = lines.join("\n");
    if like.ends_with('\n') || like.is_empty() {
        s.push('\n');
    }
    s
}

/// The first app whose file `a` and `b` render differently, or `None`
/// when every one of the nineteen is the same byte for byte (ADR 0381):
/// what [`migrate`] promises.
pub fn first_difference(a: &Theme, b: &Theme) -> Option<crate::render::Target> {
    crate::render::Target::ALL
        .into_iter()
        .find(|t| crate::render::render(a, *t) != crate::render::render(b, *t))
}
