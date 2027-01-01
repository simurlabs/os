//! What the desktop's wallpaper layer draws for a theme (ADR 0355): a
//! still, one of Simurvan's own shaders, or a film of the theme's own,
//! with the theme's motion numbers. The shell reads this plan from the
//! theme file `simurvan theme render quickshell` writes; it decides
//! nothing about a theme by itself.
//!
//! Films are found without being named: a theme folder holding
//! `intro.mp4` and/or `loop.mp4` (or `.webm`, `.mkv`) plays them; a film
//! for one picture is `backgrounds/intros/<stem>.*` and
//! `backgrounds/loops/<stem>.*`, where `<stem>` is the picture's file name
//! without its number and ending (`wallpapers/1-forest.jpg` is `forest`).
//! A manifest may also name them (`background.kind` `video`). A film, when
//! there is one, comes before a shader: the person put it there.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use serde_json::{Value, json};

use crate::Theme;
use crate::manifest::{self, Background, Manifest, VIDEO_EXTENSIONS};
use crate::motion::MotionPrefs;

/// Where the package installs each built-in theme's folder (ADR 0400):
/// `<name>/theme.toml`, `<name>/wallpapers/`, its films, as one's own.
pub const SHARE_THEMES: &str = "/usr/share/simurvan/themes";

/// A built-in theme's `[background]` and `[motion]` (ADR 0355, 0400): the
/// installed `<share>/<name>/theme.toml`'s when it reads cleanly and is
/// that theme's (the package's own folder; its build points `share` at
/// its staging copy); else, for one release, an installed `theme.json`
/// from before; else the copy built into the program. `None` for a
/// built-in that names none.
pub fn builtin_manifest_in(share: Option<&Path>, name: &str) -> Option<Manifest> {
    let name = crate::canonical(name);
    if !crate::is_builtin(name) {
        return None;
    }
    if let Some(share) = share {
        let read = |f: &str| {
            let file = share.join(name).join(f);
            std::fs::symlink_metadata(&file)
                .is_ok_and(|m| m.is_file())
                .then(|| crate::read_small(&file).ok())
                .flatten()
        };
        if let Some(text) = read(crate::THEME_FILE)
            && let Ok(t) = crate::spec::parse(&text)
            && t.name == name
        {
            return t.manifest.map(|m| *m);
        }
        if let Some(text) = read(manifest::MANIFEST_FILE)
            && let Ok(m) = manifest::parse(&text)
            && m.name == name
        {
            return Some(m);
        }
    }
    crate::builtin(name)?.ok()?.manifest.map(|m| *m)
}

/// An intro played once and a loop played after it; either may be absent.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Films {
    pub intro: Option<String>,
    pub looped: Option<String>,
}

impl Films {
    pub fn is_empty(&self) -> bool {
        self.intro.is_none() && self.looped.is_none()
    }

    fn to_json(&self) -> Value {
        json!({
            "intro": self.intro.clone().unwrap_or_default(),
            "loop": self.looped.clone().unwrap_or_default(),
        })
    }
}

/// `file` is a regular file (never a link) whose real path is inside the
/// real `folder`: no linked folder on the way leads out of the theme.
pub fn inside(folder: &Path, file: &Path) -> bool {
    std::fs::symlink_metadata(file).is_ok_and(|m| m.is_file())
        && match (folder.canonicalize(), file.canonicalize()) {
            (Ok(root), Ok(real)) => real.starts_with(root),
            _ => false,
        }
}

/// `<dir>/<stem>.<ext>` for the first ending in [`VIDEO_EXTENSIONS`] that
/// is a regular file inside `folder` ([`inside`]), as a full path.
fn film(folder: &Path, dir: &Path, stem: &str) -> Option<String> {
    VIDEO_EXTENSIONS.iter().find_map(|ext| {
        let p = dir.join(format!("{stem}.{ext}"));
        inside(folder, &p).then(|| p.display().to_string())
    })
}

/// A picture's stem as films are named for it: `1-forest.jpg` (or the
/// installed `forest.jpg`) is `forest`.
pub fn picture_stem(path: &str) -> Option<String> {
    let file = Path::new(path).file_stem()?.to_str()?;
    let stem = match file.split_once('-') {
        Some((n, rest)) if !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()) => rest,
        _ => file,
    };
    (!stem.is_empty()).then(|| stem.to_owned())
}

/// The films found in `folder`: the theme's own (`intro.*`, `loop.*`) and
/// one pair per picture stem (`backgrounds/intros/<stem>.*`,
/// `backgrounds/loops/<stem>.*`), only the stems that have one.
pub fn detect_films(folder: &Path, stems: &[String]) -> (Films, BTreeMap<String, Films>) {
    let own = Films {
        intro: film(folder, folder, "intro"),
        looped: film(folder, folder, "loop"),
    };
    let intros = folder.join("backgrounds").join("intros");
    let loops = folder.join("backgrounds").join("loops");
    let mut by_stem = BTreeMap::new();
    for stem in stems {
        let f = Films {
            intro: film(folder, &intros, stem),
            looped: film(folder, &loops, stem),
        };
        if !f.is_empty() {
            by_stem.insert(stem.clone(), f);
        }
    }
    (own, by_stem)
}

/// What the wallpaper layer is to draw.
#[derive(Debug, Clone, PartialEq)]
pub enum Kind {
    Still,
    Shader {
        shader: String,
        params: BTreeMap<String, f64>,
        intro_style: String,
        intro_seconds: f64,
        period: f64,
        still_at: f64,
    },
    Video,
}

/// The whole plan for one theme.
#[derive(Debug, Clone, PartialEq)]
pub struct Plan {
    pub kind: Kind,
    /// The theme's own films (named in the manifest or found).
    pub films: Films,
    /// Films for one picture, by its stem.
    pub films_by_stem: BTreeMap<String, Films>,
    /// The theme's own picture ([`Theme::wallpaper_path`]), the one its
    /// own film or shader plays over (ADR 0414); `None` is its colour.
    pub picture: Option<String>,
    pub motion: MotionPrefs,
}

/// The plan for `t`: its manifest (a built-in's from `share`, else the
/// embedded copy), and the films in its folder (a built-in's installed
/// folder under `share`).
pub fn plan_in(t: &Theme, share: Option<&Path>) -> Plan {
    // A built-in theme (no folder of one's own) reads its installed
    // folder's `[background]` first, then its own.
    let builtin = if t.dir.is_none() {
        builtin_manifest_in(share, &t.name)
    } else {
        None
    };
    let m = builtin.as_ref().or(t.manifest.as_deref());
    let folder: Option<PathBuf> = t
        .dir
        .clone()
        .or_else(|| share.map(|s| s.join(crate::canonical(&t.name))));
    let stems: Vec<String> = t.pictures.iter().filter_map(|p| picture_stem(p)).collect();
    let (mut films, films_by_stem) = folder
        .as_deref()
        .map(|f| detect_films(f, &stems))
        .unwrap_or_default();
    if let (Some(Background::Video { intro, looped, .. }), Some(f)) =
        (m.map(|m| &m.background), folder.as_deref())
    {
        let named = Films {
            intro: intro.as_ref().map(|p| f.join(p).display().to_string()),
            looped: looped.as_ref().map(|p| f.join(p).display().to_string()),
        };
        if !named.is_empty() {
            films = named;
        }
    }
    let kind = if !films.is_empty() || !films_by_stem.is_empty() {
        Kind::Video
    } else if let Some(Background::Shader {
        shader,
        params,
        intro,
        period,
        still_at,
    }) = m.map(|m| &m.background)
    {
        Kind::Shader {
            shader: shader.clone(),
            params: params.clone(),
            intro_style: intro.style.clone(),
            intro_seconds: intro.seconds,
            period: *period,
            still_at: *still_at,
        }
    } else {
        Kind::Still
    };
    Plan {
        kind,
        films,
        films_by_stem,
        picture: t.wallpaper_path(),
        motion: m.map(|m| m.motion).unwrap_or_default(),
    }
}

/// [`plan_in`] with the installed built-in folders: `SIMURVAN_SHARE_THEMES`
/// when set (the package build points it at its staging folder, so a copy
/// installed on the build machine never leaks in), else [`SHARE_THEMES`].
pub fn plan(t: &Theme) -> Plan {
    plan_in(t, Some(&share_themes()))
}

/// Where the built-in themes' folders are: `SIMURVAN_SHARE_THEMES` when
/// set (the package build's staging folder), else [`SHARE_THEMES`].
pub fn share_themes() -> PathBuf {
    std::env::var_os("SIMURVAN_SHARE_THEMES")
        .filter(|v| !v.is_empty())
        .map_or_else(|| PathBuf::from(SHARE_THEMES), PathBuf::from)
}

impl Plan {
    /// The films `picture` plays, chosen as the shell's
    /// `MotionLogic.films()` chooses them (ADR 0355, 0357): the picture's
    /// own (by its stem), else the theme's own, but only over the theme's
    /// own picture (ADR 0414: a picture chosen or tried is shown still,
    /// never covered by the theme's film); `None` when none plays.
    /// `picture` `None` is the theme's own. Every check of what plays uses
    /// this one choice.
    pub fn films_for(&self, picture: Option<&str>) -> Option<&Films> {
        let own = picture
            .and_then(picture_stem)
            .and_then(|s| self.films_by_stem.get(&s));
        own.or_else(|| self.is_own_picture(picture).then_some(&self.films))
            .filter(|f| !f.is_empty())
    }

    /// `picture` is the theme's own (ADR 0414): `None`, or the theme's
    /// picture itself. Only there does the theme's own film or shader
    /// play; any other picture is shown still.
    pub fn is_own_picture(&self, picture: Option<&str>) -> bool {
        picture.is_none_or(|p| self.picture.as_deref() == Some(p))
    }

    /// The plan as the shell reads it: `background` and `motion`.
    pub fn to_json(&self) -> (Value, Value) {
        let mut b = match &self.kind {
            Kind::Still => json!({ "kind": "still" }),
            Kind::Video => json!({ "kind": "video" }),
            Kind::Shader {
                shader,
                params,
                intro_style,
                intro_seconds,
                period,
                still_at,
            } => json!({
                "kind": "shader",
                "shader": shader,
                "params": params,
                "intro_style": intro_style,
                "intro_seconds": intro_seconds,
                "period": period,
                "still_at": still_at,
            }),
        };
        b["films"] = self.films.to_json();
        b["picture"] = Value::from(self.picture.clone().unwrap_or_default());
        b["films_by_stem"] = Value::Object(
            self.films_by_stem
                .iter()
                .map(|(k, f)| (k.clone(), f.to_json()))
                .collect(),
        );
        let m = &self.motion;
        let motion = json!({
            "fps": m.fps,
            "scale": m.scale,
            "battery_fps": m.battery_fps,
            "battery_scale": m.battery_scale,
            "still_below_percent": m.still_below_percent,
        });
        (b, motion)
    }
}
