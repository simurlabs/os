//! The worn theme's still frame for the lock screen (ADR 0357), made
//! without the shell: one stable file, `$XDG_STATE_HOME/simurvan/still.png`,
//! that hyprlock's theme file names, always a whole PNG.
//!
//! What it holds, first that can be had:
//! 1. for a theme drawn by a shader, the shell's own frame at `still_at`
//!    (ADR 0355), cached as `~/.cache/simurvan/still/<theme>-<W>x<H>.png`:
//!    the largest size there, read whole and the size its name says, so a
//!    file the shell is still writing is passed over;
//! 2. the theme's picture (for a film, its poster: `theme check` holds it
//!    to the loop's first frame), written again as PNG;
//! 3. the theme's base colour, as a small PNG the lock screen fills the
//!    screen with.
//!
//! Written through a temporary file and a rename, so the lock screen
//! never reads half a file; `still.json` beside it says what it was made
//! from, and nothing is written again while that has not changed, so
//! asking before each lock costs a directory listing.

use image::ImageEncoder as _;
use simurvan_theme::Theme;
use simurvan_theme::background::{self, Kind};
use std::path::{Path, PathBuf};

/// The stable still's file name, in `$XDG_STATE_HOME/simurvan`.
pub(crate) const STILL: &str = "still.png";
/// What the still was made from, beside it.
const STAMP: &str = "still.json";
/// The side of the base colour's PNG, in pixels.
const COLOUR_SIDE: u32 = 16;
/// The largest still read, in pixels on a side (8K).
const MAX_SIDE: u32 = 8192;

/// Where the still comes from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Source {
    /// The shell's cached frame of the shader.
    Cached(PathBuf),
    /// The theme's picture.
    Picture(PathBuf),
    /// The base colour.
    Colour(simurvan_theme::Rgb),
}

impl Source {
    fn describe(&self) -> String {
        match self {
            Self::Cached(p) => format!("cached {}", p.display()),
            Self::Picture(p) => format!("picture {}", p.display()),
            Self::Colour(c) => format!("colour #{}", c.hex()),
        }
    }
}

/// `<cache>` (the shell's still folder) for this person:
/// `$XDG_CACHE_HOME/simurvan/still`, else `~/.cache/simurvan/still`.
pub(crate) fn cache_dir(xdg_cache: Option<PathBuf>, home: Option<PathBuf>) -> Option<PathBuf> {
    xdg_cache
        .filter(|p| p.is_absolute())
        .or_else(|| home.filter(|h| h.is_absolute()).map(|h| h.join(".cache")))
        .map(|c| c.join("simurvan").join("still"))
}

/// `<theme>-<W>x<H>.png`'s width and height, when `file` is one for `theme`.
fn cached_size(file: &str, theme: &str) -> Option<(u32, u32)> {
    let rest = file.strip_prefix(theme)?.strip_prefix('-')?;
    let (w, h) = rest.strip_suffix(".png")?.split_once('x')?;
    let digits = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit());
    if !digits(w) || !digits(h) {
        return None;
    }
    let (w, h) = (w.parse().ok()?, h.parse().ok()?);
    (w > 0 && h > 0 && w <= MAX_SIDE && h <= MAX_SIDE).then_some((w, h))
}

/// The PNG at `p`, when it is a regular file (never a link) that decodes
/// whole to `want` pixels (any size when `None`).
fn whole_png(p: &Path, want: Option<(u32, u32)>) -> Option<image::DynamicImage> {
    if !std::fs::symlink_metadata(p).is_ok_and(|m| m.is_file()) {
        return None;
    }
    let img = image::ImageReader::open(p)
        .ok()?
        .with_guessed_format()
        .ok()?
        .decode()
        .ok()?;
    match want {
        Some((w, h)) if img.width() != w || img.height() != h => None,
        _ => Some(img),
    }
}

/// The size a PNG's header gives, when `p` is a regular file that is one.
fn png_size(p: &Path) -> Option<(u32, u32)> {
    if !std::fs::symlink_metadata(p).is_ok_and(|m| m.is_file()) {
        return None;
    }
    image::ImageReader::open(p)
        .ok()?
        .with_guessed_format()
        .ok()
        .filter(|r| r.format() == Some(image::ImageFormat::Png))?
        .into_dimensions()
        .ok()
}

/// The largest whole cached still of `theme` in `cache`; with `whole`
/// false, the largest by its name alone, unread (the cheap look before a
/// lock, compared with the stamp).
fn best_cached(cache: &Path, theme: &str, whole: bool) -> Option<PathBuf> {
    let mut sizes: Vec<(u64, PathBuf, (u32, u32))> = std::fs::read_dir(cache)
        .ok()?
        .flatten()
        .filter_map(|e| {
            let name = e.file_name();
            let (w, h) = cached_size(name.to_str()?, theme)?;
            Some((u64::from(w) * u64::from(h), e.path(), (w, h)))
        })
        .collect();
    sizes.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
    sizes
        .into_iter()
        .find(|(_, p, size)| !whole || whole_png(p, Some(*size)).is_some())
        .map(|(_, p, _)| p)
}

/// Where `t`'s still comes from, first that can be had (the module's
/// list). A cached frame counts only while the theme is drawn by a shader,
/// so a theme that changed to a still or a film never shows an old frame.
pub(crate) fn choose(t: &Theme, cache: Option<&Path>) -> Source {
    choose_as(t, cache, true)
}

/// [`choose`]; with `whole` false a cached frame is taken by its name,
/// unread.
fn choose_as(t: &Theme, cache: Option<&Path>, whole: bool) -> Source {
    if matches!(background::plan(t).kind, Kind::Shader { .. })
        && let Some(found) = cache.and_then(|c| best_cached(c, &t.name, whole))
    {
        return Source::Cached(found);
    }
    if let Some(p) = t.wallpaper_path().map(PathBuf::from)
        && whole_picture(&p)
    {
        return Source::Picture(p);
    }
    Source::Colour(t.colors.base)
}

fn whole_picture(p: &Path) -> bool {
    std::fs::metadata(p).is_ok_and(|m| m.is_file())
        && image::ImageReader::open(p)
            .ok()
            .and_then(|r| r.with_guessed_format().ok())
            .and_then(|r| r.into_dimensions().ok())
            .is_some_and(|(w, h)| w > 0 && h > 0 && w <= MAX_SIDE && h <= MAX_SIDE)
}

/// The stamp for `source`: what it is and when its file last changed, so a
/// new frame or picture under the same name is noticed.
fn stamp(theme: &str, source: &Source) -> String {
    let mtime = |p: &Path| {
        std::fs::metadata(p)
            .and_then(|m| m.modified())
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map_or(0, |d| d.as_nanos())
    };
    let changed = match source {
        Source::Cached(p) | Source::Picture(p) => mtime(p),
        Source::Colour(_) => 0,
    };
    serde_json::json!({
        "theme": theme,
        "source": source.describe(),
        "changed": changed.to_string(),
    })
    .to_string()
}

/// The PNG bytes of the still from `source`.
fn png_of(source: &Source) -> Result<Vec<u8>, String> {
    let img = match source {
        // Already a whole PNG of the shell's: kept byte for byte.
        Source::Cached(p) => return std::fs::read(p).map_err(|e| format!("{}: {e}", p.display())),
        Source::Picture(p) => image::ImageReader::open(p)
            .and_then(image::ImageReader::with_guessed_format)
            .map_err(|e| format!("{}: {e}", p.display()))?
            .decode()
            .map_err(|e| format!("{}: {e}", p.display()))?,
        Source::Colour(c) => image::DynamicImage::ImageRgb8(image::RgbImage::from_pixel(
            COLOUR_SIDE,
            COLOUR_SIDE,
            image::Rgb([c.0, c.1, c.2]),
        )),
    };
    // Fast compression, no filter: made at most once per theme change, on
    // the way to the desktop at login (ADR 0080), it must cost little time;
    // its size matters less.
    let mut out = Vec::new();
    let rgb = img.to_rgb8();
    image::codecs::png::PngEncoder::new_with_quality(
        &mut out,
        image::codecs::png::CompressionType::Fast,
        image::codecs::png::FilterType::NoFilter,
    )
    .write_image(
        rgb.as_raw(),
        rgb.width(),
        rgb.height(),
        image::ExtendedColorType::Rgb8,
    )
    .map_err(|e| format!("the still was not made: {e}"))?;
    Ok(out)
}

/// What [`refresh`] did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Made {
    pub path: PathBuf,
    pub source: Source,
    /// Written now (false: it already held this).
    pub written: bool,
}

/// Make `<state>/still.png` hold `t`'s still ([`choose`]), unless
/// `still.json` says it already does. `write(path, bytes)` writes
/// atomically. A picture that does not decode falls to the base colour, so
/// the file is always a whole PNG of something.
///
/// # Errors
/// The still could not be written.
pub(crate) fn refresh(
    t: &Theme,
    cache: Option<&Path>,
    state: &Path,
    write: &dyn Fn(&Path, &[u8]) -> std::io::Result<()>,
) -> Result<Made, String> {
    let path = state.join(STILL);
    let stamp_path = state.join(STAMP);
    // The cheap look first (asked before each lock): the source by name
    // and time against the stamp, and the still's own header. The still
    // is only ever written whole (a rename), so its header is enough.
    let quick = choose_as(t, cache, false);
    // Kept as the stamp whatever the full look below takes, so a frame the
    // full look passes over (cut short) is not looked at again until it
    // changes.
    let want = stamp(&t.name, &quick);
    if std::fs::read_to_string(&stamp_path).is_ok_and(|s| s == want) && png_size(&path).is_some() {
        return Ok(Made {
            path,
            source: quick,
            written: false,
        });
    }
    let mut source = choose(t, cache);
    let bytes = match png_of(&source) {
        Ok(b) => b,
        Err(why) => {
            eprintln!("warning: {why}; the lock screen shows the theme's colour");
            source = Source::Colour(t.colors.base);
            png_of(&source)?
        }
    };
    write(&path, &bytes).map_err(|e| format!("{}: {e}", path.display()))?;
    write(&stamp_path, want.as_bytes()).map_err(|e| format!("{}: {e}", stamp_path.display()))?;
    Ok(Made {
        path,
        source,
        written: true,
    })
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::expect_used)]
    use super::*;
    use std::cell::RefCell;

    fn theme(name: &str) -> Theme {
        simurvan_theme::builtin(name).unwrap().unwrap()
    }

    fn png(path: &Path, w: u32, h: u32, rgb: [u8; 3]) {
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        image::RgbImage::from_pixel(w, h, image::Rgb(rgb))
            .save(path)
            .unwrap();
    }

    fn atomic(p: &Path, b: &[u8]) -> std::io::Result<()> {
        std::fs::create_dir_all(p.parent().unwrap())?;
        let tmp = p.with_extension("tmp");
        std::fs::write(&tmp, b)?;
        std::fs::rename(tmp, p)
    }

    #[test]
    fn cached_names_are_read_strictly() {
        assert_eq!(
            cached_size("night-1920x1080.png", "night"),
            Some((1920, 1080))
        );
        assert_eq!(cached_size("night-dusk-10x10.png", "night"), None);
        assert_eq!(cached_size("night-0x10.png", "night"), None);
        assert_eq!(cached_size("night-10x10.jpg", "night"), None);
        assert_eq!(cached_size("nightx-10x10.png", "night"), None);
        assert_eq!(cached_size("night-99999x10.png", "night"), None);
    }

    /// A shader theme: the largest whole cached frame wins; a frame cut
    /// short (the shell still writing it) or of another size than its name
    /// says is passed over.
    #[test]
    fn a_shader_theme_takes_its_largest_whole_frame() {
        let t = theme("night");
        assert!(matches!(background::plan(&t).kind, Kind::Shader { .. }));
        let cache = tempfile::tempdir().unwrap();
        png(&cache.path().join("night-64x36.png"), 64, 36, [1, 2, 3]);
        png(&cache.path().join("night-128x72.png"), 128, 72, [4, 5, 6]);
        // Largest by name, but cut short.
        let big = cache.path().join("night-256x144.png");
        png(&big, 256, 144, [7, 8, 9]);
        let bytes = std::fs::read(&big).unwrap();
        std::fs::write(&big, &bytes[..bytes.len() / 2]).unwrap();
        // Another theme's frame is not this one's.
        png(&cache.path().join("lapis-512x288.png"), 512, 288, [0, 0, 0]);
        assert_eq!(
            choose(&t, Some(cache.path())),
            Source::Cached(cache.path().join("night-128x72.png"))
        );
        // A link is never read.
        let linked = tempfile::tempdir().unwrap();
        std::os::unix::fs::symlink(
            cache.path().join("night-128x72.png"),
            linked.path().join("night-1024x576.png"),
        )
        .unwrap();
        assert!(!matches!(
            choose(&t, Some(linked.path())),
            Source::Cached(_)
        ));
    }

    /// A theme that is not drawn by a shader never shows a cached frame;
    /// without a picture, its colour.
    #[test]
    fn without_a_frame_the_picture_then_the_colour() {
        let cache = tempfile::tempdir().unwrap();
        let sunset = theme("sunset");
        png(&cache.path().join("sunset-64x36.png"), 64, 36, [1, 1, 1]);
        let got = choose(&sunset, Some(cache.path()));
        assert!(!matches!(got, Source::Cached(_)), "{got:?}");
        // Here, the installed pictures are not on disk: the colour.
        if sunset
            .wallpaper_path()
            .is_none_or(|p| !Path::new(&p).is_file())
        {
            assert_eq!(got, Source::Colour(sunset.colors.base));
        }
    }

    #[test]
    fn a_picture_of_ones_own_is_written_again_as_png() {
        let own = tempfile::tempdir().unwrap();
        let src = own.path().join("calm");
        let night = simurvan_theme::BUILTIN
            .iter()
            .find(|(n, _)| *n == "night")
            .unwrap()
            .1
            .replace("name = \"night\"", "name = \"calm\"");
        std::fs::create_dir_all(src.join("wallpapers")).unwrap();
        std::fs::write(src.join("colors.toml"), night).unwrap();
        image::RgbImage::from_pixel(40, 20, image::Rgb([200, 10, 10]))
            .save_with_format(src.join("wallpapers/1-calm.jpg"), image::ImageFormat::Jpeg)
            .unwrap();
        let t = Theme::from_folder(&src).unwrap();
        let state = tempfile::tempdir().unwrap();
        let made = refresh(&t, None, state.path(), &atomic).unwrap();
        assert!(matches!(made.source, Source::Picture(_)), "{made:?}");
        let img = whole_png(&made.path, None).unwrap();
        assert_eq!((img.width(), img.height()), (40, 20));
    }

    /// Always a whole PNG, written through a rename; asked again with
    /// nothing changed, nothing is written; a new frame is noticed.
    #[test]
    fn the_still_is_written_once_and_again_only_when_it_changed() {
        let t = theme("night");
        let cache = tempfile::tempdir().unwrap();
        let state = tempfile::tempdir().unwrap();
        let writes = RefCell::new(Vec::new());
        let w = |p: &Path, b: &[u8]| {
            writes.borrow_mut().push(p.to_path_buf());
            atomic(p, b)
        };
        // No frame yet and no picture on disk here: the colour, whole.
        let first = refresh(&t, Some(cache.path()), state.path(), &w).unwrap();
        assert!(first.written);
        assert_eq!(first.path, state.path().join(STILL));
        assert!(whole_png(&first.path, None).is_some());
        let again = refresh(&t, Some(cache.path()), state.path(), &w).unwrap();
        assert!(!again.written);
        let n = writes.borrow().len();
        png(&cache.path().join("night-64x36.png"), 64, 36, [9, 9, 9]);
        let framed = refresh(&t, Some(cache.path()), state.path(), &w).unwrap();
        assert!(framed.written);
        assert!(matches!(framed.source, Source::Cached(_)));
        assert!(writes.borrow().len() > n);
        let img = whole_png(&framed.path, Some((64, 36))).unwrap();
        assert_eq!(img.to_rgb8().get_pixel(0, 0).0, [9, 9, 9]);
        // A larger frame cut short (the shell writing it, or a crash): the
        // whole one stays the still, and the cut one is not read again at
        // each lock until it changes.
        let cut = cache.path().join("night-128x72.png");
        png(&cut, 128, 72, [1, 1, 1]);
        let bytes = std::fs::read(&cut).unwrap();
        std::fs::write(&cut, &bytes[..bytes.len() / 2]).unwrap();
        let passed = refresh(&t, Some(cache.path()), state.path(), &w).unwrap();
        assert_eq!(
            passed.source,
            Source::Cached(cache.path().join("night-64x36.png"))
        );
        let again = refresh(&t, Some(cache.path()), state.path(), &w).unwrap();
        assert!(!again.written);
        // No temporary file is left beside it.
        let left: Vec<_> = std::fs::read_dir(state.path())
            .unwrap()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        assert!(left.iter().all(|f| f == STILL || f == STAMP), "{left:?}");
    }
}
