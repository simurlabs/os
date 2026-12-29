//! `theme.json` v1 (ADR 0354): a theme's versioned manifest.
//!
//! A theme folder may hold `theme.json` beside, or instead of, its
//! `colors.toml` (ADR 0283), which keeps working as it is. The manifest
//! names the theme, its version and author, three seeds the whole palette
//! grows from, any role written by hand, its background (a still picture
//! in the folder, or a built-in shader with parameters inside their
//! declared ranges) and its motion defaults. It is checked strictly: every
//! problem is given with the path of its field (`background.params.speed:
//! must be 0.25–2`), every string goes through [`crate::safe`], and the
//! grown palette must read (text 7:1, every other word 4.5:1). A manifest
//! that fails is never half used: the caller falls back (ADR 0354).

use crate::motion::MotionPrefs;
use crate::{Rgb, Theme, Variant, safe};
use serde_json::{Map, Value, json};
use std::collections::BTreeMap;
use std::fmt;

/// The manifest's file name in a theme folder.
pub const MANIFEST_FILE: &str = "theme.json";
/// The only schema this Simurvan reads.
pub const SCHEMA: u64 = 1;
/// The most an author's name may hold, in characters.
pub const MAX_AUTHOR: usize = 48;
/// WCAG 2.x AAA: the body text a theme is read in, on every ground.
pub const MIN_BODY_CONTRAST: f64 = 7.0;

/// One problem with a manifest: the path of its field and what is wrong.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FieldError {
    pub path: String,
    pub why: String,
}

impl fmt::Display for FieldError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: {}", self.path, self.why)
    }
}

/// Every problem, one per line.
pub fn joined(errors: &[FieldError]) -> String {
    errors
        .iter()
        .map(ToString::to_string)
        .collect::<Vec<_>>()
        .join("\n")
}

/// The three seeds the palette grows from (ADR 0283's `[seed]`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Seeds {
    pub accent: Rgb,
    pub base: Rgb,
    pub text: Rgb,
}

/// A shader's intro: how it comes in at login and on a theme switch.
#[derive(Debug, Clone, PartialEq)]
pub struct Intro {
    pub style: String,
    pub seconds: f64,
}

/// What is behind the windows.
#[derive(Debug, Clone, PartialEq)]
pub enum Background {
    /// A still: a picture in the theme's folder, or the base colour.
    Still { path: Option<String> },
    /// One of Simurvan's own shaders ([`SHADERS`]), never a file of the
    /// theme's: every parameter given, inside its range.
    Shader {
        shader: String,
        params: BTreeMap<String, f64>,
        intro: Intro,
        /// Seconds of one seamless loop.
        period: f64,
        /// The time in the loop whose frame is the still.
        still_at: f64,
    },
    /// A film of the theme's own (ADR 0355): an `intro` played once, then a
    /// `loop` played over and over, each a file inside the theme's folder
    /// (`.mp4`, `.webm` or `.mkv`); at least one of them. Its still is
    /// `path` (a picture, as for a still), else the base colour.
    Video {
        intro: Option<String>,
        looped: Option<String>,
        path: Option<String>,
    },
}

/// The endings a theme's film may have (ADR 0355).
pub const VIDEO_EXTENSIONS: [&str; 3] = ["mp4", "webm", "mkv"];

/// Maximum byte length of a theme's longest permitted relative path (a named film).
pub const MAX_VIDEO_PATH: usize = 200;

/// A film path a manifest may name: relative, inside the theme's folder
/// (no `..`, no leading `/`), plain parts, one of [`VIDEO_EXTENSIONS`].
pub fn video_path_ok(p: &str) -> bool {
    let Some((_, ext)) = p.rsplit_once('.') else {
        return false;
    };
    VIDEO_EXTENSIONS.contains(&ext.to_ascii_lowercase().as_str())
        && !p.starts_with('/')
        && p.len() <= MAX_VIDEO_PATH
        && p.split('/').all(|part| {
            !part.is_empty()
                && part != "."
                && part != ".."
                && !part.starts_with('.')
                && part
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.'))
        })
}

/// A built-in shader's declared parameters: name, lowest, highest, default.
#[derive(Debug)]
pub struct ShaderSpec {
    pub id: &'static str,
    pub period: f64,
    pub intro: &'static str,
    pub params: &'static [(&'static str, f64, f64, f64)],
}

/// The shaders a theme may name (ADR 0354). A theme names one and gives
/// numbers; it never brings GPU code of its own.
pub const SHADERS: [ShaderSpec; 3] = [
    ShaderSpec {
        id: "lajvard-night",
        period: 48.0,
        intro: "kindle",
        params: &[
            ("speed", 0.25, 2.0, 1.0),
            ("density", 0.5, 2.0, 1.0),
            ("nebula", 0.0, 1.0, 0.34),
        ],
    },
    ShaderSpec {
        id: "chini-tiles",
        period: 60.0,
        intro: "draw",
        params: &[
            ("speed", 0.25, 2.0, 1.0),
            ("sheen", 0.0, 1.0, 0.5),
            ("breathe", 0.0, 1.0, 0.5),
        ],
    },
    ShaderSpec {
        id: "abrisham-silk",
        period: 40.0,
        intro: "unfurl",
        params: &[
            ("speed", 0.25, 2.0, 1.0),
            ("ribbons", 1.0, 6.0, 4.0),
            ("glow", 0.0, 1.0, 0.5),
        ],
    },
];

/// The ways a shader may come in.
pub const INTRO_STYLES: [&str; 5] = ["none", "fade", "kindle", "draw", "unfurl"];
/// The longest intro, in seconds.
pub const MAX_INTRO: f64 = 5.0;
/// A loop's shortest and longest period, in seconds.
pub const PERIOD_RANGE: (f64, f64) = (10.0, 600.0);

/// The colour roles `colors` may write by hand (ADR 0283's thirteen).
pub const ROLES: [&str; 13] = [
    "base",
    "surface",
    "raised",
    "border",
    "text",
    "subtext",
    "muted",
    "accent",
    "accent_soft",
    "turquoise",
    "success",
    "warning",
    "danger",
];

/// A theme's manifest, checked.
#[derive(Debug, Clone, PartialEq)]
pub struct Manifest {
    pub name: String,
    pub display_name: String,
    pub version: String,
    pub author: String,
    pub variant: Variant,
    pub seed: Seeds,
    /// Roles written by hand, kept exactly.
    pub colors: BTreeMap<String, Rgb>,
    pub background: Background,
    pub motion: MotionPrefs,
}

/// A number as the errors write it: `2`, `0.25`.
fn shown(x: f64) -> String {
    format!("{x}")
}

struct Reader {
    errors: Vec<FieldError>,
}

impl Reader {
    fn err(&mut self, path: &str, why: impl Into<String>) {
        self.errors.push(FieldError {
            path: path.to_owned(),
            why: why.into(),
        });
    }

    /// `v` as an object whose keys are all in `allowed`.
    fn object<'a>(
        &mut self,
        v: &'a Value,
        path: &str,
        allowed: &[&str],
    ) -> Option<&'a Map<String, Value>> {
        let Some(o) = v.as_object() else {
            self.err(path, "must be an object");
            return None;
        };
        for k in o.keys() {
            if !allowed.contains(&k.as_str()) {
                let at = if path.is_empty() {
                    k.clone()
                } else {
                    format!("{path}.{k}")
                };
                self.err(
                    &at,
                    format!("is not a known field; known: {}", allowed.join(", ")),
                );
            }
        }
        Some(o)
    }

    fn string<'a>(&mut self, o: &'a Map<String, Value>, key: &str, path: &str) -> Option<&'a str> {
        match o.get(key) {
            None => {
                self.err(path, "is missing");
                None
            }
            Some(Value::String(s)) => Some(s),
            Some(_) => {
                self.err(path, "must be a string");
                None
            }
        }
    }

    fn colour(&mut self, v: Option<&Value>, path: &str) -> Option<Rgb> {
        match v {
            None => {
                self.err(path, "is missing");
                None
            }
            Some(Value::String(s)) => match s.parse::<Rgb>() {
                Ok(c) => Some(c),
                Err(why) => {
                    self.err(path, why);
                    None
                }
            },
            Some(_) => {
                self.err(path, "must be a colour, #RRGGBB");
                None
            }
        }
    }

    fn number(&mut self, v: Option<&Value>, path: &str, lo: f64, hi: f64, default: f64) -> f64 {
        let Some(v) = v else {
            return default;
        };
        match v.as_f64() {
            Some(x) if x.is_finite() && (lo..=hi).contains(&x) => x,
            Some(_) => {
                self.err(path, format!("must be {}–{}", shown(lo), shown(hi)));
                default
            }
            None => {
                self.err(path, "must be a number");
                default
            }
        }
    }

    fn whole(&mut self, v: Option<&Value>, path: &str, lo: u8, hi: u8, default: u8) -> u8 {
        let Some(v) = v else {
            return default;
        };
        match v.as_u64().and_then(|x| u8::try_from(x).ok()) {
            Some(x) if (lo..=hi).contains(&x) => x,
            _ => {
                self.err(path, format!("must be a whole number {lo}–{hi}"));
                default
            }
        }
    }
}

/// A `SemVer` 2.0.0 version: `MAJOR.MINOR.PATCH`, each a number without a
/// leading zero, then an optional `-pre.release` (dot-separated, each
/// part letters, digits or `-`, a numeric part without a leading zero) and
/// an optional `+build.meta` (dot-separated, letters, digits or `-`).
pub fn version_ok(v: &str) -> bool {
    if v.len() > 64 {
        return false;
    }
    let (rest, build) = v.split_once('+').map_or((v, None), |(r, b)| (r, Some(b)));
    let (core, pre) = rest
        .split_once('-')
        .map_or((rest, None), |(c, p)| (c, Some(p)));
    let numeric = |p: &str| {
        !p.is_empty()
            && p.chars().all(|c| c.is_ascii_digit())
            && (p.len() == 1 || !p.starts_with('0'))
    };
    let ident = |p: &str| !p.is_empty() && p.chars().all(|c| c.is_ascii_alphanumeric() || c == '-');
    let parts: Vec<&str> = core.split('.').collect();
    parts.len() == 3
        && parts.iter().all(|p| numeric(p))
        && pre.is_none_or(|p| {
            p.split('.')
                .all(|id| ident(id) && (!id.chars().all(|c| c.is_ascii_digit()) || numeric(id)))
        })
        && build.is_none_or(|b| b.split('.').all(ident))
}

/// A still picture's path: `wallpapers/<n>-<name>.jpg` inside the folder.
fn still_path_ok(p: &str) -> bool {
    p.strip_prefix("wallpapers/")
        .is_some_and(|f| !f.contains('/') && safe::picture_file(f).is_some())
}

/// Read and check a manifest's text.
///
/// # Errors
/// Every problem found, each with its field's path.
pub fn parse(text: &str) -> Result<Manifest, Vec<FieldError>> {
    let mut r = Reader { errors: Vec::new() };
    let v: Value = match serde_json::from_str(text) {
        Ok(v) => v,
        Err(e) => {
            r.err("(file)", format!("is not JSON: {e}"));
            return Err(r.errors);
        }
    };
    let top = [
        "schema",
        "name",
        "display_name",
        "version",
        "author",
        "variant",
        "seed",
        "colors",
        "background",
        "motion",
    ];
    let Some(o) = r.object(&v, "", &top) else {
        return Err(r.errors);
    };
    match o.get("schema").and_then(Value::as_u64) {
        Some(SCHEMA) => {}
        _ => r.err(
            "schema",
            format!("must be {SCHEMA}; this Simurvan reads theme.json schema {SCHEMA}"),
        ),
    }
    let name_given = o.contains_key("name");
    let name = r.string(o, "name", "name").unwrap_or_default().to_owned();
    if name_given && !safe::name_ok(&name) {
        r.err(
            "name",
            "must be a lowercase letter, then lowercase letters, digits or single dashes (at most 32)",
        );
    }
    let display_name = r
        .string(o, "display_name", "display_name")
        .unwrap_or_default()
        .to_owned();
    if o.contains_key("display_name")
        && let Err(why) = safe::words_ok(&display_name, safe::MAX_DISPLAY_NAME)
    {
        r.err("display_name", why);
    }
    let version = r
        .string(o, "version", "version")
        .unwrap_or_default()
        .to_owned();
    if o.contains_key("version") && !version_ok(&version) {
        r.err(
            "version",
            "must be a version like 1.0.0 (MAJOR.MINOR.PATCH)",
        );
    }
    let author = r
        .string(o, "author", "author")
        .unwrap_or_default()
        .to_owned();
    if o.contains_key("author")
        && let Err(why) = safe::words_ok(&author, MAX_AUTHOR)
    {
        r.err("author", why);
    }
    let variant = match r.string(o, "variant", "variant") {
        Some("light") => Variant::Light,
        Some(v) if v != "dark" => {
            r.err("variant", "must be dark or light");
            Variant::Dark
        }
        _ => Variant::Dark,
    };
    let seed = read_seed(&mut r, o.get("seed"));
    let colors = read_colors(&mut r, o.get("colors"));
    let background = read_background(&mut r, o.get("background"));
    let motion = read_motion(&mut r, o.get("motion"));
    if !r.errors.is_empty() {
        return Err(r.errors);
    }
    Ok(Manifest {
        name,
        display_name,
        version,
        author,
        variant,
        seed: seed.unwrap_or(Seeds {
            accent: Rgb(0, 0, 0),
            base: Rgb(0, 0, 0),
            text: Rgb(0, 0, 0),
        }),
        colors,
        background,
        motion,
    })
}

fn read_seed(r: &mut Reader, v: Option<&Value>) -> Option<Seeds> {
    let Some(v) = v else {
        r.err("seed", "is missing; give accent, base and text");
        return None;
    };
    let o = r.object(v, "seed", &["accent", "base", "text"])?;
    let accent = r.colour(o.get("accent"), "seed.accent");
    let base = r.colour(o.get("base"), "seed.base");
    let text = r.colour(o.get("text"), "seed.text");
    Some(Seeds {
        accent: accent?,
        base: base?,
        text: text?,
    })
}

fn read_colors(r: &mut Reader, v: Option<&Value>) -> BTreeMap<String, Rgb> {
    let mut out = BTreeMap::new();
    let Some(v) = v else {
        return out;
    };
    let Some(o) = r.object(v, "colors", &ROLES) else {
        return out;
    };
    for (k, val) in o {
        if ROLES.contains(&k.as_str())
            && let Some(c) = r.colour(Some(val), &format!("colors.{k}"))
        {
            out.insert(k.clone(), c);
        }
    }
    out
}

fn read_background(r: &mut Reader, v: Option<&Value>) -> Background {
    let still = Background::Still { path: None };
    let Some(v) = v else {
        return still;
    };
    let allowed = [
        "kind", "path", "shader", "params", "intro", "period", "still_at", "loop",
    ];
    let Some(o) = r.object(v, "background", &allowed) else {
        return still;
    };
    match r.string(o, "kind", "background.kind") {
        Some("still") => {
            for k in ["shader", "params", "intro", "period", "still_at", "loop"] {
                if o.contains_key(k) {
                    r.err(&format!("background.{k}"), "is not for a still");
                }
            }
            let path = match o.get("path") {
                None => None,
                Some(Value::String(p)) if still_path_ok(p) => Some(p.clone()),
                Some(_) => {
                    r.err(
                        "background.path",
                        "must be wallpapers/<n>-<name>.jpg inside the theme's folder, such as wallpapers/1-forest.jpg",
                    );
                    None
                }
            };
            Background::Still { path }
        }
        Some("shader") => read_shader(r, o).unwrap_or(still),
        Some("video") => read_video(r, o).unwrap_or(still),
        Some(_) => {
            r.err("background.kind", "must be still, shader or video");
            still
        }
        None => still,
    }
}

fn read_video(r: &mut Reader, o: &Map<String, Value>) -> Option<Background> {
    for k in ["shader", "params", "period", "still_at"] {
        if o.contains_key(k) {
            r.err(&format!("background.{k}"), "is for a shader, not a video");
        }
    }
    let mut film = |key: &str| match o.get(key) {
        None => None,
        Some(Value::String(p)) if video_path_ok(p) => Some(p.clone()),
        Some(_) => {
            r.err(
                &format!("background.{key}"),
                format!(
                    "must be a file inside the theme's folder ending in .{}, such as {key}.mp4",
                    VIDEO_EXTENSIONS.join(", .")
                ),
            );
            None
        }
    };
    let intro = film("intro");
    let looped = film("loop");
    let path = match o.get("path") {
        None => None,
        Some(Value::String(p)) if still_path_ok(p) => Some(p.clone()),
        Some(_) => {
            r.err(
                "background.path",
                "must be wallpapers/<n>-<name>.jpg inside the theme's folder, such as wallpapers/1-forest.jpg",
            );
            None
        }
    };
    if intro.is_none() && looped.is_none() {
        if !o.contains_key("intro") && !o.contains_key("loop") {
            r.err("background.loop", "a video needs an intro, a loop or both");
        }
        return None;
    }
    Some(Background::Video {
        intro,
        looped,
        path,
    })
}

fn read_shader(r: &mut Reader, o: &Map<String, Value>) -> Option<Background> {
    if o.contains_key("path") {
        r.err("background.path", "is for a still, not a shader");
    }
    if o.contains_key("loop") {
        r.err("background.loop", "is for a video, not a shader");
    }
    let ids: Vec<&str> = SHADERS.iter().map(|s| s.id).collect();
    let id = r.string(o, "shader", "background.shader")?;
    let Some(spec) = SHADERS.iter().find(|s| s.id == id) else {
        r.err(
            "background.shader",
            format!(
                "must be one of Simurvan's shaders: {}; a theme names one and never brings its own",
                ids.join(", ")
            ),
        );
        return None;
    };
    let names: Vec<&str> = spec.params.iter().map(|p| p.0).collect();
    let mut params = BTreeMap::new();
    let given = match o.get("params") {
        Some(v) => r.object(v, "background.params", &names),
        None => None,
    };
    for (n, lo, hi, default) in spec.params {
        let x = r.number(
            given.and_then(|g| g.get(*n)),
            &format!("background.params.{n}"),
            *lo,
            *hi,
            *default,
        );
        params.insert((*n).to_owned(), x);
    }
    let period = r.number(
        o.get("period"),
        "background.period",
        PERIOD_RANGE.0,
        PERIOD_RANGE.1,
        spec.period,
    );
    let still_at = r.number(
        o.get("still_at"),
        "background.still_at",
        0.0,
        period,
        6.0_f64.min(period),
    );
    let mut intro = Intro {
        style: spec.intro.to_owned(),
        seconds: 2.4,
    };
    if let Some(v) = o.get("intro")
        && let Some(io) = r.object(v, "background.intro", &["style", "seconds"])
    {
        if let Some(s) = io.get("style") {
            match s.as_str() {
                Some(s) if INTRO_STYLES.contains(&s) => s.clone_into(&mut intro.style),
                _ => r.err(
                    "background.intro.style",
                    format!("must be one of {}", INTRO_STYLES.join(", ")),
                ),
            }
        }
        intro.seconds = r.number(
            io.get("seconds"),
            "background.intro.seconds",
            0.0,
            MAX_INTRO,
            2.4,
        );
    }
    Some(Background::Shader {
        shader: spec.id.to_owned(),
        params,
        intro,
        period,
        still_at,
    })
}

fn read_motion(r: &mut Reader, v: Option<&Value>) -> MotionPrefs {
    let d = MotionPrefs::default();
    let Some(v) = v else {
        return d;
    };
    let allowed = [
        "fps",
        "scale",
        "battery_fps",
        "battery_scale",
        "still_below_percent",
    ];
    let Some(o) = r.object(v, "motion", &allowed) else {
        return d;
    };
    MotionPrefs {
        fps: r.whole(o.get("fps"), "motion.fps", 1, 30, d.fps),
        scale: r.number(o.get("scale"), "motion.scale", 0.25, 1.0, d.scale),
        battery_fps: r.whole(
            o.get("battery_fps"),
            "motion.battery_fps",
            1,
            15,
            d.battery_fps,
        ),
        battery_scale: r.number(
            o.get("battery_scale"),
            "motion.battery_scale",
            0.25,
            1.0,
            d.battery_scale,
        ),
        still_below_percent: r.whole(
            o.get("still_below_percent"),
            "motion.still_below_percent",
            0,
            100,
            d.still_below_percent,
        ),
    }
}

impl Manifest {
    /// The manifest as it is written: every value, defaults filled in.
    pub fn to_json(&self) -> String {
        let hex = |c: Rgb| c.to_string();
        let background = match &self.background {
            Background::Still { path } => {
                let mut b = json!({ "kind": "still" });
                if let Some(p) = path {
                    b["path"] = json!(p);
                }
                b
            }
            Background::Shader {
                shader,
                params,
                intro,
                period,
                still_at,
            } => json!({
                "kind": "shader",
                "shader": shader,
                "params": params,
                "intro": { "style": intro.style, "seconds": intro.seconds },
                "period": period,
                "still_at": still_at,
            }),
            Background::Video {
                intro,
                looped,
                path,
            } => {
                let mut b = json!({ "kind": "video" });
                if let Some(p) = intro {
                    b["intro"] = json!(p);
                }
                if let Some(p) = looped {
                    b["loop"] = json!(p);
                }
                if let Some(p) = path {
                    b["path"] = json!(p);
                }
                b
            }
        };
        let colors: Map<String, Value> = self
            .colors
            .iter()
            .map(|(k, c)| (k.clone(), json!(hex(*c))))
            .collect();
        let m = &self.motion;
        let v = json!({
            "schema": SCHEMA,
            "name": self.name,
            "display_name": self.display_name,
            "version": self.version,
            "author": self.author,
            "variant": match self.variant { Variant::Dark => "dark", Variant::Light => "light" },
            "seed": { "accent": hex(self.seed.accent), "base": hex(self.seed.base), "text": hex(self.seed.text) },
            "colors": colors,
            "background": background,
            "motion": {
                "fps": m.fps,
                "scale": m.scale,
                "battery_fps": m.battery_fps,
                "battery_scale": m.battery_scale,
                "still_below_percent": m.still_below_percent,
            },
        });
        serde_json::to_string_pretty(&v).unwrap_or_default() + "\n"
    }

    /// The theme the manifest describes: its palette grown from the seeds
    /// (ADR 0283), the hand-written roles kept, then held to the contrast
    /// rules: text 7:1 and every other word 4.5:1 on every ground, and
    /// everything `simurvan theme check` holds a theme to.
    ///
    /// # Errors
    /// Each rule broken, with the field to change.
    pub fn to_theme(&self) -> Result<Theme, Vec<FieldError>> {
        let mode = match self.variant {
            Variant::Dark => "dark",
            Variant::Light => "light",
        };
        let mut table = toml::Table::new();
        let s = |v: &str| toml::Value::String(v.to_owned());
        table.insert("name".into(), s(&self.name));
        table.insert("display_name".into(), s(&self.display_name));
        let mut seed = toml::Table::new();
        seed.insert("base".into(), s(&self.seed.base.to_string()));
        seed.insert("text".into(), s(&self.seed.text.to_string()));
        seed.insert("accent".into(), s(&self.seed.accent.to_string()));
        seed.insert("mode".into(), s(mode));
        table.insert("seed".into(), toml::Value::Table(seed));
        let colors: toml::Table = self
            .colors
            .iter()
            .map(|(k, c)| (k.clone(), s(&c.to_string())))
            .collect();
        table.insert("colors".into(), toml::Value::Table(colors));
        let mut t: Theme = toml::Value::Table(table).try_into().map_err(|e| {
            vec![FieldError {
                path: "seed".into(),
                why: format!("{e}"),
            }]
        })?;
        let text_given = self.colors.contains_key("text");
        if !text_given {
            lift_text(&mut t);
        }
        let c = t.colors.clone();
        let mut out = Vec::new();
        let grounds = [
            ("base", c.base),
            ("surface", c.surface),
            ("raised", c.raised),
        ];
        let text_path = if text_given {
            "colors.text"
        } else {
            "seed.text"
        };
        let accent_path = if self.colors.contains_key("accent") {
            "colors.accent"
        } else {
            "seed.accent"
        };
        for (gn, g) in grounds {
            let r = c.text.contrast(g);
            if r < MIN_BODY_CONTRAST {
                out.push(FieldError {
                    path: text_path.into(),
                    why: format!(
                        "text {} on {gn} {g} is {r:.2}:1, needs {MIN_BODY_CONTRAST}:1",
                        c.text
                    ),
                });
            }
            let r = c.accent.contrast(g);
            if r < crate::MIN_TEXT_CONTRAST {
                out.push(FieldError {
                    path: accent_path.into(),
                    why: format!(
                        "accent {} on {gn} {g} is {r:.2}:1, needs {}:1",
                        c.accent,
                        crate::MIN_TEXT_CONTRAST
                    ),
                });
            }
        }
        for i in t.check() {
            out.push(FieldError {
                path: "colors".into(),
                why: i.message,
            });
        }
        if out.is_empty() {
            t.manifest = Some(Box::new(self.clone()));
            Ok(t)
        } else {
            Err(out)
        }
    }
}

/// Text grown from its seed moved, in lightness only and away from the
/// grounds, until it reads at 7:1 on each (as far as it can go).
fn lift_text(t: &mut Theme) {
    let c = &t.colors;
    let grounds = [c.base, c.surface, c.raised];
    let lighter = t.variant == Variant::Dark;
    let mut l = crate::seed::to_oklch(c.text);
    for _ in 0..200 {
        let rgb = crate::seed::from_oklch(l);
        if grounds
            .iter()
            .all(|g| rgb.contrast(*g) >= MIN_BODY_CONTRAST + 0.02)
        {
            t.colors.text = rgb;
            return;
        }
        let next = (l.l + if lighter { 0.005 } else { -0.005 }).clamp(0.0, 1.0);
        if (next - l.l).abs() < f64::EPSILON {
            t.colors.text = rgb;
            return;
        }
        l.l = next;
    }
}
