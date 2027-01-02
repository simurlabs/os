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
/// The file refreshes hold one at a time. It stays: removing a lock file
/// another refresh is waiting on lets two refreshes hold two files.
const LOCK: &str = "still.lock";
/// The side of the base colour's PNG, in pixels.
const COLOUR_SIDE: u32 = 16;
/// The largest cached frame of the shader read, in pixels on a side (8K);
/// a theme's picture is held to a still's caps instead (ADR 0421).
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
#[cfg(test)]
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

/// The bytes of a frame or picture as they were read and checked, and the
/// time its file had then.
type Checked = (Vec<u8>, String);

/// The most bytes a cached frame or a picture may hold when it is read.
const MAX_BYTES: u64 = 256 * 1024 * 1024;

/// The bytes of the regular file `p`, opened without following a link and
/// read once, at most [`MAX_BYTES`]: what is checked is what is kept, so a
/// file rewritten in place after the look cannot slip half into the still.
/// The bytes, with when the file last changed as its handle said before
/// they were read (the stamp keeps that time, never a later look).
fn read_once(p: &Path) -> Option<Checked> {
    use std::io::Read as _;
    use std::os::unix::fs::OpenOptionsExt as _;
    let f = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC)
        .open(p)
        .ok()?;
    let meta = f.metadata().ok()?;
    if !meta.is_file() {
        return None;
    }
    let when = nanos(meta.modified().ok());
    let mut bytes = Vec::new();
    f.take(MAX_BYTES + 1).read_to_end(&mut bytes).ok()?;
    (bytes.len() as u64 <= MAX_BYTES).then_some((bytes, when))
}

/// The bytes of the PNG at `p`, read once ([`read_once`]), when they
/// decode whole to `want` pixels.
fn whole_png_bytes(p: &Path, want: (u32, u32)) -> Option<Checked> {
    let (bytes, when) = read_once(p)?;
    let img = image::load_from_memory_with_format(&bytes, image::ImageFormat::Png).ok()?;
    (img.width() == want.0 && img.height() == want.1).then_some((bytes, when))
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

/// The largest whole cached still of `theme` in `cache`, with the bytes
/// that were checked; with `whole` false, the largest by its name alone,
/// unread (the cheap look before a lock, compared with the stamp).
fn best_cached(cache: &Path, theme: &str, whole: bool) -> Option<(PathBuf, Option<Checked>)> {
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
    sizes.into_iter().find_map(|(_, p, size)| {
        if whole {
            whole_png_bytes(&p, size).map(|b| (p, Some(b)))
        } else {
            Some((p, None))
        }
    })
}

/// Where `t`'s still comes from, with the bytes that were checked (a
/// cached frame's or a picture's, read once), first that can be had (the
/// module's list). A cached frame counts only while the theme is drawn by
/// a shader, so a theme that changed to a still or a film never shows an
/// old frame.
pub(crate) fn choose(t: &Theme, cache: Option<&Path>) -> (Source, Option<Checked>) {
    choose_as(t, cache, true)
}

/// [`choose`]; with `whole` false a cached frame or the picture is taken
/// by its name, unread.
fn choose_as(t: &Theme, cache: Option<&Path>, whole: bool) -> (Source, Option<Checked>) {
    if matches!(background::plan(t).kind, Kind::Shader { .. })
        && let Some((found, bytes)) = cache.and_then(|c| best_cached(c, &t.name, whole))
    {
        return (Source::Cached(found), bytes);
    }
    if let Some(p) = t.wallpaper_path().map(PathBuf::from) {
        if !whole {
            if std::fs::metadata(&p).is_ok_and(|m| m.is_file()) {
                return (Source::Picture(p), None);
            }
        } else if let Some(bytes) = read_once(&p).filter(|(b, _)| picture_ok(&p, b)) {
            return (Source::Picture(p), Some(bytes));
        }
    }
    (Source::Colour(t.colors.base), None)
}

/// The bytes are a picture of a sane size (its header read); a PNG or
/// WebP also one still within its caps, as a theme folder holds it
/// (ADR 0421), so a moving one is never the lock screen's still.
fn picture_ok(p: &Path, bytes: &[u8]) -> bool {
    let ending = p
        .file_name()
        .and_then(|f| f.to_str())
        .and_then(|f| f.rsplit_once('.'))
        .map(|(_, e)| e.to_ascii_lowercase())
        .unwrap_or_default();
    if simurvan_theme::still::check(&ending, bytes).is_err() {
        return false;
    }
    image::ImageReader::new(std::io::Cursor::new(bytes))
        .with_guessed_format()
        .ok()
        .and_then(|r| r.into_dimensions().ok())
        .is_some_and(|(w, h)| {
            // A theme's picture is held to a still's caps (ADR 0421), the
            // ones the desktop takes it by, not the cached frames' 8K.
            w > 0
                && h > 0
                && w <= simurvan_theme::still::MAX_SIDE
                && h <= simurvan_theme::still::MAX_SIDE
                && u64::from(w) * u64::from(h) <= simurvan_theme::still::MAX_PIXELS
        })
}

/// A file time in nanoseconds since the epoch (0 when unknown).
fn nanos(t: Option<std::time::SystemTime>) -> String {
    t.and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map_or(0, |d| d.as_nanos())
        .to_string()
}

/// When the file at `p` last changed ([`nanos`]).
fn changed(p: &Path) -> String {
    nanos(std::fs::metadata(p).and_then(|m| m.modified()).ok())
}

/// A source as the stamp keeps it: what it is and when its file last
/// changed, so a new frame or picture under the same name is noticed.
fn key(source: &Source) -> serde_json::Value {
    let when = match source {
        Source::Cached(p) | Source::Picture(p) => changed(p),
        Source::Colour(_) => "0".to_owned(),
    };
    serde_json::json!({ "source": source.describe(), "changed": when })
}

/// The file a source is made from, if any.
fn file_of(source: &Source) -> Option<&Path> {
    match source {
        Source::Cached(p) | Source::Picture(p) => Some(p),
        Source::Colour(_) => None,
    }
}

/// The stamp: the theme, the cheap look's source ([`choose_as`] unread)
/// and the source the still was made from, each with when it changed.
/// Both are kept (review on #416): the cheap look alone missed a change to
/// a smaller frame or the picture used when the largest was cut short; the
/// used one alone would read a cut frame again at every lock.
fn stamp(
    theme: &str,
    colour: simurvan_theme::Rgb,
    quick: &Source,
    used: &Source,
    read_at: Option<&str>,
) -> String {
    // The time the used file had when its bytes were read (review on
    // #416): a frame finished after the read is a change the next ask sees.
    let used_changed = file_of(used).map(|p| read_at.map_or_else(|| changed(p), str::to_owned));
    serde_json::json!({
        "theme": theme,
        // The colour a picture that does not decode falls to (CodeRabbit
        // on #416): a new base colour behind the same picture is a change.
        "colour": colour.hex(),
        "quick": key(quick),
        "used": file_of(used).map(|p| p.display().to_string()),
        "used_changed": used_changed,
    })
    .to_string()
}

/// The stamp kept still holds: the same theme and cheap look, and the
/// file the still was made from unchanged since.
fn stamp_holds(kept: &str, theme: &str, colour: simurvan_theme::Rgb, quick: &Source) -> bool {
    let Ok(v) = serde_json::from_str::<serde_json::Value>(kept) else {
        return false;
    };
    let used_holds = match (v["used"].as_str(), v["used_changed"].as_str()) {
        (Some(p), Some(when)) => changed(Path::new(p)) == when,
        (None, None) => v["used"].is_null() && v["used_changed"].is_null(),
        _ => false,
    };
    v["theme"] == theme && v["colour"] == colour.hex() && v["quick"] == key(quick) && used_holds
}

/// The PNG bytes of the still from `source`, made from the `bytes` that
/// were checked when it was chosen (never the file read again).
fn png_of(source: &Source, bytes: Option<&[u8]>) -> Result<Vec<u8>, String> {
    let shown = |p: &Path| p.display().to_string();
    let img = match (source, bytes) {
        // Already a whole PNG of the shell's, checked: kept byte for byte.
        (Source::Cached(_), Some(b)) => return Ok(b.to_vec()),
        (Source::Picture(p), Some(b)) => {
            image::load_from_memory(b).map_err(|e| format!("{}: {e}", shown(p)))?
        }
        (Source::Cached(p) | Source::Picture(p), None) => {
            return Err(format!("{}: was not read", shown(p)));
        }
        (Source::Colour(c), _) => image::DynamicImage::ImageRgb8(image::RgbImage::from_pixel(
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

/// Whether making `t`'s still now would decode a picture (ADR 0398, fast paths): the
/// cheap look finds a picture, and the still kept is not one made from it.
/// A cached frame of the shell's is kept byte for byte and the colour is a
/// small PNG, so only a picture costs time (a 3840x2160 JPEG decoded and
/// written again as PNG: seconds in a debug build, a large part of a
/// second in a release one). Read only, without the lock: a wrong guess
/// costs one still made inline or one look that finds it made.
///
/// A frame of the shell's found by name but cut short is passed over for
/// the picture when the still is made ([`choose`]), so it counts as the
/// picture here (Greptile on #486: it was made inline, decoding under the
/// apply lock, and the next switch waited on it).
///
/// The still kept is looked at first (Greptile on #486): when it holds,
/// nothing is read, so an unchanged theme never decodes a cached frame
/// only to learn there is nothing to make.
pub(crate) fn would_decode(t: &Theme, cache: Option<&Path>, state: &Path) -> bool {
    if kept(t, cache, state).is_some() {
        return false;
    }
    match choose_as(t, cache, false).0 {
        Source::Picture(_) => true,
        Source::Cached(_) => {
            cache.and_then(|c| best_cached(c, &t.name, true)).is_none()
                && t.wallpaper_path()
                    .is_some_and(|p| std::fs::metadata(p).is_ok_and(|m| m.is_file()))
        }
        Source::Colour(_) => false,
    }
}

/// Whether `a` and `b` make the same still: the same theme, base colour
/// and source by the cheap look. A still made ready for one theme is
/// written only while the theme worn still makes the same (Greptile on
/// #486).
pub(crate) fn same_still(a: &Theme, b: &Theme, cache: Option<&Path>) -> bool {
    a.name == b.name
        && a.colors.base == b.colors.base
        && choose_as(a, cache, false).0 == choose_as(b, cache, false).0
}

/// What [`refresh`] did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Made {
    pub path: PathBuf,
    pub source: Source,
    /// Written now (false: it already held this).
    pub written: bool,
}

/// `<state>/still.png` when `still.json` says it already holds `t`'s
/// still: the cheap look (the source by name and time, and the file the
/// still was made from) against the stamp, and the still's own header.
/// The still is only ever written whole (a rename), so its header is
/// enough.
pub(crate) fn kept(t: &Theme, cache: Option<&Path>, state: &Path) -> Option<Made> {
    let path = state.join(STILL);
    let (quick, _) = choose_as(t, cache, false);
    (std::fs::read_to_string(state.join(STAMP))
        .is_ok_and(|s| stamp_holds(&s, &t.name, t.colors.base, &quick))
        && png_size(&path).is_some())
    .then_some(Made {
        path,
        source: quick,
        written: false,
    })
}

/// A still made ready ([`prepare`]): its PNG, decoded, not yet written.
#[derive(Debug)]
pub(crate) struct Prepared {
    quick: Source,
    source: Source,
    bytes: Vec<u8>,
    read_at: Option<String>,
}

/// `t`'s still made ready to write ([`choose`], then PNG), holding no lock
/// (Greptile on #486): the decode of a picture takes seconds, and a theme
/// switch meanwhile never waits for it. A picture that does not decode
/// falls to the base colour, so it is always a whole PNG of something.
///
/// # Errors
/// Not even the colour's PNG could be made.
pub(crate) fn prepare(t: &Theme, cache: Option<&Path>) -> Result<Prepared, String> {
    let (quick, _) = choose_as(t, cache, false);
    let (mut source, checked) = choose(t, cache);
    let mut read_at = checked.as_ref().map(|(_, when)| when.clone());
    let bytes = match png_of(&source, checked.as_ref().map(|(b, _)| b.as_slice())) {
        Ok(b) => b,
        Err(why) => {
            eprintln!("warning: {why}; the lock screen shows the theme's colour");
            source = Source::Colour(t.colors.base);
            read_at = None;
            png_of(&source, None)?
        }
    };
    Ok(Prepared {
        quick,
        source,
        bytes,
        read_at,
    })
}

/// Whether `ready` is still what [`prepare`] would make now: the cheap
/// look finds the same source, and the file it was made from has not
/// changed since its bytes were read (Greptile on #486: a picture
/// replaced at the same path while it was decoded).
fn still_current(t: &Theme, cache: Option<&Path>, ready: &Prepared) -> bool {
    let file_holds = match (&ready.source, &ready.read_at) {
        (Source::Cached(p) | Source::Picture(p), Some(when)) => changed(p) == *when,
        (Source::Cached(_) | Source::Picture(_), None) => false,
        (Source::Colour(_), _) => true,
    };
    file_holds && choose_as(t, cache, false).0 == ready.quick
}

/// Write `ready`, made for `t` ([`prepare`]), as `<state>/still.png`, unless
/// `still.json` says it already holds `t`'s still. `None`, writing
/// nothing, when what it was made from changed since ([`still_current`]):
/// an older still never replaces the one a newer ask makes, and until then
/// the lock screen names the picture. One refresh at a time
/// for this person (`CodeRabbit` on #416): the stamp's removal, the still
/// and the new stamp are one change, under `still.lock`, which is held
/// only while they are written. `write(path, bytes)` writes atomically.
///
/// # Errors
/// The lock could not be held or the still could not be written.
pub(crate) fn publish(
    t: &Theme,
    cache: Option<&Path>,
    state: &Path,
    ready: &Prepared,
    write: &dyn Fn(&Path, &[u8]) -> std::io::Result<()>,
) -> Result<Option<Made>, String> {
    let _held = hold(state)?;
    if let Some(made) = kept(t, cache, state) {
        return Ok(Some(made));
    }
    if !still_current(t, cache, ready) {
        return Ok(None);
    }
    let path = state.join(STILL);
    let stamp_path = state.join(STAMP);
    // The old stamp goes first (CodeRabbit on #416): if the new one cannot
    // be written, no stamp vouches for this still as another theme's.
    match std::fs::remove_file(&stamp_path) {
        Ok(()) => {}
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => return Err(format!("{}: {e}", stamp_path.display())),
    }
    write(&path, &ready.bytes).map_err(|e| format!("{}: {e}", path.display()))?;
    let kept = stamp(
        &t.name,
        t.colors.base,
        &ready.quick,
        &ready.source,
        ready.read_at.as_deref(),
    );
    write(&stamp_path, kept.as_bytes()).map_err(|e| format!("{}: {e}", stamp_path.display()))?;
    Ok(Some(Made {
        path,
        source: ready.source.clone(),
        written: true,
    }))
}

/// Make `<state>/still.png` hold `t`'s still ([`choose`]), unless
/// `still.json` says it already does: [`prepare`], then [`publish`].
///
/// # Errors
/// The still could not be written.
pub(crate) fn refresh(
    t: &Theme,
    cache: Option<&Path>,
    state: &Path,
    write: &dyn Fn(&Path, &[u8]) -> std::io::Result<()>,
) -> Result<Made, String> {
    // The cheap look first (asked before each lock).
    if let Some(made) = kept(t, cache, state) {
        return Ok(made);
    }
    publish(t, cache, state, &prepare(t, cache)?, write)?
        .ok_or_else(|| format!("{}: changed while its still was made", t.name))
}

/// The still a lock screen may name: `<state>/still.png` when it is a PNG
/// there (its header read), else none, so the lock screen shows the
/// picture. `theme render` and `theme apply` both ask this, after `apply`
/// made the still, so they say the same text (review on #416).
pub(crate) fn usable(state: &Path) -> Option<PathBuf> {
    let p = state.join(STILL);
    png_size(&p).map(|_| p)
}

/// [`usable`], only when its stamp says it was made for `theme`
/// (review on #416): another theme's still is never named for this
/// one, whose lock screen then shows its own picture.
pub(crate) fn usable_for(state: &Path, theme: &str) -> Option<PathBuf> {
    let kept = std::fs::read_to_string(state.join(STAMP)).ok()?;
    let v: serde_json::Value = serde_json::from_str(&kept).ok()?;
    (v["theme"] == theme).then(|| usable(state)).flatten()
}

/// Hold `<state>/still.lock` until the guard is dropped: refreshes run one
/// at a time. A lock that cannot be held fails the refresh (review on
/// #416): two refreshes writing unguarded could leave a still beside
/// another theme's stamp.
fn hold(state: &Path) -> Result<std::fs::File, String> {
    let path = state.join(LOCK);
    let why = |e: std::io::Error| format!("{}: {e}", path.display());
    std::fs::create_dir_all(state).map_err(|e| format!("{}: {e}", state.display()))?;
    let f = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(&path)
        .map_err(why)?;
    f.lock().map_err(why)?;
    Ok(f)
}

/// Throw away a still that could not be made again, and its stamp, so the
/// lock screen shows the picture rather than another theme's frame.
pub(crate) fn forget(state: &Path) {
    let _ = std::fs::remove_file(state.join(STILL));
    let _ = std::fs::remove_file(state.join(STAMP));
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
            choose(&t, Some(cache.path())).0,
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
            choose(&t, Some(linked.path())).0,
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
        let got = choose(&sunset, Some(cache.path())).0;
        assert!(!matches!(got, Source::Cached(_)), "{got:?}");
        // Here, the installed pictures are not on disk: the colour.
        if sunset
            .wallpaper_path()
            .is_none_or(|p| !Path::new(&p).is_file())
        {
            assert_eq!(got, Source::Colour(sunset.colors.base));
        }
    }

    /// review on #416: the still is made from the bytes that were checked,
    /// never the cached file read again (the shell rewrites it in place).
    #[test]
    fn the_still_is_the_bytes_that_were_checked() {
        let t = theme("night");
        let cache = tempfile::tempdir().unwrap();
        let frame = cache.path().join("night-64x36.png");
        png(&frame, 64, 36, [3, 4, 5]);
        let whole = std::fs::read(&frame).unwrap();
        let (source, bytes) = choose(&t, Some(cache.path()));
        assert_eq!(source, Source::Cached(frame.clone()));
        // The shell starts writing the frame again, in place.
        std::fs::write(&frame, &whole[..whole.len() / 3]).unwrap();
        assert_eq!(
            png_of(&source, bytes.as_ref().map(|(b, _)| b.as_slice())).unwrap(),
            whole
        );
    }

    /// review on #416: the stamp holds the time of the bytes that were
    /// read; a frame the shell finishes while the still is being written
    /// is taken at the next ask, never stamped as already there.
    #[test]
    fn a_frame_finished_while_the_still_is_written_is_taken_next() {
        let t = theme("night");
        let cache = tempfile::tempdir().unwrap();
        let state = tempfile::tempdir().unwrap();
        let frame = cache.path().join("night-64x36.png");
        png(&frame, 64, 36, [1, 2, 3]);
        let once = std::cell::Cell::new(false);
        let racing = |p: &Path, b: &[u8]| {
            if p.ends_with(STILL) && !once.replace(true) {
                std::thread::sleep(std::time::Duration::from_millis(20));
                png(&frame, 64, 36, [90, 90, 90]);
            }
            atomic(p, b)
        };
        refresh(&t, Some(cache.path()), state.path(), &racing).unwrap();
        let next = refresh(&t, Some(cache.path()), state.path(), &atomic).unwrap();
        assert!(
            next.written,
            "the finished frame was stamped as already there"
        );
        let img = whole_png(&next.path, Some((64, 36))).unwrap();
        assert_eq!(img.to_rgb8().get_pixel(0, 0).0, [90, 90, 90]);
    }

    /// review on #416: when the largest frame is cut short and a smaller
    /// one is the still, a new smaller frame is still noticed.
    #[test]
    fn a_frame_used_in_place_of_a_cut_one_is_followed() {
        let t = theme("night");
        let cache = tempfile::tempdir().unwrap();
        let state = tempfile::tempdir().unwrap();
        let cut = cache.path().join("night-128x72.png");
        png(&cut, 128, 72, [1, 1, 1]);
        let bytes = std::fs::read(&cut).unwrap();
        std::fs::write(&cut, &bytes[..bytes.len() / 2]).unwrap();
        let small = cache.path().join("night-64x36.png");
        png(&small, 64, 36, [10, 10, 10]);
        let made = refresh(&t, Some(cache.path()), state.path(), &atomic).unwrap();
        assert_eq!(made.source, Source::Cached(small.clone()));
        assert!(
            !refresh(&t, Some(cache.path()), state.path(), &atomic)
                .unwrap()
                .written
        );
        // The shell draws the small frame again (another moment).
        std::thread::sleep(std::time::Duration::from_millis(20));
        png(&small, 64, 36, [200, 200, 200]);
        let again = refresh(&t, Some(cache.path()), state.path(), &atomic).unwrap();
        assert!(again.written);
        let img = whole_png(&again.path, Some((64, 36))).unwrap();
        assert_eq!(img.to_rgb8().get_pixel(0, 0).0, [200, 200, 200]);
    }

    /// review on #416: a lock screen names the still only when it is there;
    /// a still that could not be made again is thrown away.
    #[test]
    fn only_a_still_that_is_there_is_named() {
        let state = tempfile::tempdir().unwrap();
        assert_eq!(usable(state.path()), None);
        std::fs::create_dir(state.path().join(STILL)).unwrap();
        assert_eq!(usable(state.path()), None, "a folder is no still");
        std::fs::remove_dir(state.path().join(STILL)).unwrap();
        png(&state.path().join(STILL), 4, 4, [0, 0, 0]);
        assert_eq!(usable(state.path()), Some(state.path().join(STILL)));
        forget(state.path());
        assert_eq!(usable(state.path()), None);
    }

    /// An own theme `name` in `<dir>/<name>` with `base` as its colour and
    /// a picture that does not decode.
    fn broken_picture_theme(dir: &Path, name: &str, base: &str) -> Theme {
        let src = dir.join(name);
        let night = simurvan_theme::BUILTIN
            .iter()
            .find(|(n, _)| *n == "night")
            .unwrap()
            .1
            .replace("name = \"night\"", &format!("name = \"{name}\""));
        let base_line = night
            .lines()
            .find(|l| l.starts_with("base "))
            .unwrap()
            .to_owned();
        let colours = night.replace(&base_line, &format!("base = \"{base}\""));
        std::fs::create_dir_all(src.join("wallpapers")).unwrap();
        std::fs::write(src.join("colors.toml"), colours).unwrap();
        // Written once: the picture stays as it was (name, bytes and
        // time), so only the colour differs between two calls.
        let picture = src.join("wallpapers/1-x.jpg");
        if !picture.exists() {
            std::fs::write(&picture, b"not a picture").unwrap();
        }
        Theme::from_folder(&src).unwrap()
    }

    /// review on #416: a picture that does not decode gives the base
    /// colour; a new base colour with the same picture is a change.
    #[test]
    fn a_new_colour_behind_a_broken_picture_is_noticed() {
        let own = tempfile::tempdir().unwrap();
        let state = tempfile::tempdir().unwrap();
        let t = broken_picture_theme(own.path(), "calm", "#102030");
        let made = refresh(&t, None, state.path(), &atomic).unwrap();
        assert!(matches!(made.source, Source::Colour(_)), "{made:?}");
        let t = broken_picture_theme(own.path(), "calm", "#405060");
        let again = refresh(&t, None, state.path(), &atomic).unwrap();
        assert!(again.written, "the old colour was kept");
        let img = whole_png(&again.path, None).unwrap();
        assert_eq!(img.to_rgb8().get_pixel(0, 0).0, [0x40, 0x50, 0x60]);
    }

    /// review on #416: a refresh that cannot hold the lock fails rather
    /// than writing beside another refresh unguarded.
    #[test]
    fn a_refresh_that_cannot_hold_the_lock_fails() {
        let state = tempfile::tempdir().unwrap();
        std::fs::create_dir(state.path().join(LOCK)).unwrap();
        let why = refresh(&theme("night"), None, state.path(), &atomic).unwrap_err();
        assert!(why.contains(LOCK), "{why}");
        assert!(!state.path().join(STILL).exists());
    }

    /// review on #416: the stamp goes before the still is replaced, so
    /// a stamp that could not be written never vouches for another
    /// theme's still.
    #[test]
    fn a_failed_stamp_never_vouches_for_another_still() {
        let state = tempfile::tempdir().unwrap();
        let night = theme("night");
        assert!(
            refresh(&night, None, state.path(), &atomic)
                .unwrap()
                .written
        );
        let stamp_fails = |p: &Path, b: &[u8]| {
            if p.file_name() == Some(std::ffi::OsStr::new(STAMP)) {
                return Err(std::io::Error::other("full disk"));
            }
            atomic(p, b)
        };
        assert!(refresh(&theme("porcelain"), None, state.path(), &stamp_fails).is_err());
        let back = refresh(&night, None, state.path(), &atomic).unwrap();
        assert!(back.written, "porcelain's still was taken as night's");
    }

    /// review on #416: a still is named only for the theme it was
    /// made for.
    #[test]
    fn a_still_is_named_only_for_its_own_theme() {
        let state = tempfile::tempdir().unwrap();
        refresh(&theme("night"), None, state.path(), &atomic).unwrap();
        assert_eq!(
            usable_for(state.path(), "night"),
            Some(state.path().join(STILL))
        );
        assert_eq!(usable_for(state.path(), "porcelain"), None);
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

    /// ADR 0421: a theme whose picture is a PNG or WebP still has it as the
    /// lock screen's still; a moving PNG in its place is never decoded and
    /// the still is the theme's colour.
    #[test]
    fn a_png_or_webp_picture_is_the_still_and_a_moving_one_is_the_colour() {
        let night = simurvan_theme::BUILTIN
            .iter()
            .find(|(n, _)| *n == "night")
            .unwrap()
            .1
            .replace("name = \"night\"", "name = \"calm\"");
        for (file, format) in [
            ("1-calm.webp", image::ImageFormat::WebP),
            ("1-calm.png", image::ImageFormat::Png),
        ] {
            let own = tempfile::tempdir().unwrap();
            let src = own.path().join("calm");
            std::fs::create_dir_all(src.join("wallpapers")).unwrap();
            std::fs::write(src.join("colors.toml"), &night).unwrap();
            image::RgbImage::from_pixel(40, 20, image::Rgb([200, 10, 10]))
                .save_with_format(src.join("wallpapers").join(file), format)
                .unwrap();
            let t = Theme::from_folder(&src).unwrap();
            let state = tempfile::tempdir().unwrap();
            let made = refresh(&t, None, state.path(), &atomic).unwrap();
            assert!(
                matches!(made.source, Source::Picture(_)),
                "{file}: {made:?}"
            );
            let img = whole_png(&made.path, None).unwrap();
            assert_eq!((img.width(), img.height()), (40, 20), "{file}");
        }
        // A moving PNG (an acTL chunk before its data): not the theme's
        // picture at all, so the still is its colour.
        let own = tempfile::tempdir().unwrap();
        let src = own.path().join("calm");
        std::fs::create_dir_all(src.join("wallpapers")).unwrap();
        std::fs::write(src.join("colors.toml"), &night).unwrap();
        let mut png = Vec::new();
        image::RgbImage::from_pixel(40, 20, image::Rgb([200, 10, 10]))
            .write_to(&mut std::io::Cursor::new(&mut png), image::ImageFormat::Png)
            .unwrap();
        let actl = [
            0, 0, 0, 8, b'a', b'c', b'T', b'L', 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0,
        ];
        png.splice(33..33, actl);
        std::fs::write(src.join("wallpapers/1-calm.png"), &png).unwrap();
        let t = Theme::from_folder(&src).unwrap();
        let state = tempfile::tempdir().unwrap();
        let made = refresh(&t, None, state.path(), &atomic).unwrap();
        assert!(matches!(made.source, Source::Colour(_)), "{made:?}");
    }

    /// A still wider than 8K but within a still's caps (ADR 0421, 16384 a
    /// side) is the lock screen's picture as it is the desktop's, never
    /// the base colour for its width (review on #518). Only its header is
    /// read here, so a real picture's header is given that size.
    #[test]
    fn a_wide_still_within_its_caps_is_the_lock_screen_picture() {
        fn crc(bytes: &[u8]) -> u32 {
            let mut c = 0xFFFF_FFFF_u32;
            for b in bytes {
                c ^= u32::from(*b);
                for _ in 0..8 {
                    c = if c & 1 == 1 {
                        (c >> 1) ^ 0xEDB8_8320
                    } else {
                        c >> 1
                    };
                }
            }
            !c
        }
        let sized = |w: u32, h: u32| {
            let mut png = Vec::new();
            image::RgbImage::from_pixel(1, 1, image::Rgb([9, 9, 9]))
                .write_to(&mut std::io::Cursor::new(&mut png), image::ImageFormat::Png)
                .unwrap();
            png[16..20].copy_from_slice(&w.to_be_bytes());
            png[20..24].copy_from_slice(&h.to_be_bytes());
            let sum = crc(&png[12..29]).to_be_bytes();
            png[29..33].copy_from_slice(&sum);
            png
        };
        let p = Path::new("/x/wallpapers/1-wide.png");
        assert!(picture_ok(p, &sized(10_000, 2_000)));
        assert!(picture_ok(p, &sized(16_384, 1_000)));
        assert!(!picture_ok(p, &sized(16_385, 1_000)));
        assert!(!picture_ok(p, &sized(16_384, 16_384)));
    }

    /// ADR 0398, fast paths: only a picture not yet made into the still is decoding
    /// work, put off the way to the theme; the colour, or a still made
    /// from the same picture, is not; a picture changed since is again.
    #[test]
    fn only_a_picture_not_yet_made_is_put_off() {
        let own = tempfile::tempdir().unwrap();
        let src = own.path().join("calm");
        let night = simurvan_theme::BUILTIN
            .iter()
            .find(|(n, _)| *n == "night")
            .unwrap()
            .1
            .replace("name = \"night\"", "name = \"calm\"");
        std::fs::create_dir_all(src.join("wallpapers")).unwrap();
        std::fs::write(src.join("theme.toml"), night).unwrap();
        let pic = src.join("wallpapers/1-calm.jpg");
        image::RgbImage::from_pixel(40, 20, image::Rgb([200, 10, 10]))
            .save_with_format(&pic, image::ImageFormat::Jpeg)
            .unwrap();
        let t = Theme::from_folder(&src).unwrap();
        let state = tempfile::tempdir().unwrap();
        assert!(would_decode(&t, None, state.path()), "a picture, no still");
        refresh(&t, None, state.path(), &atomic).unwrap();
        assert!(!would_decode(&t, None, state.path()), "made from it");
        // The same picture written again later is a change.
        std::thread::sleep(std::time::Duration::from_millis(20));
        image::RgbImage::from_pixel(40, 20, image::Rgb([10, 200, 10]))
            .save_with_format(&pic, image::ImageFormat::Jpeg)
            .unwrap();
        assert!(would_decode(&t, None, state.path()), "changed since");
        // No picture: the colour, which costs nothing.
        let colour = theme("night");
        assert!(!would_decode(&colour, None, state.path()));
    }

    /// Greptile on #486: a shader theme whose only frame of the shell's is
    /// cut short makes its still from its picture, so that is put off too;
    /// before, it was made inline, decoding under the apply lock. A whole
    /// frame costs nothing and is made inline.
    #[test]
    fn a_cut_frame_with_a_picture_behind_it_is_put_off() {
        let own = tempfile::tempdir().unwrap();
        let src = own.path().join("calm");
        let night = simurvan_theme::BUILTIN
            .iter()
            .find(|(n, _)| *n == "night")
            .unwrap()
            .1
            .replace("name = \"night\"", "name = \"calm\"");
        std::fs::create_dir_all(src.join("wallpapers")).unwrap();
        // Drawn by night's shader, named in its theme.toml's [background].
        std::fs::write(src.join("theme.toml"), night).unwrap();
        image::RgbImage::from_pixel(40, 20, image::Rgb([200, 10, 10]))
            .save_with_format(src.join("wallpapers/1-calm.jpg"), image::ImageFormat::Jpeg)
            .unwrap();
        let t = Theme::from_folder(&src).unwrap();
        assert!(matches!(background::plan(&t).kind, Kind::Shader { .. }));
        let cache = tempfile::tempdir().unwrap();
        let state = tempfile::tempdir().unwrap();
        let cut = cache.path().join("calm-128x72.png");
        png(&cut, 128, 72, [1, 1, 1]);
        let bytes = std::fs::read(&cut).unwrap();
        std::fs::write(&cut, &bytes[..bytes.len() / 2]).unwrap();
        assert!(
            matches!(choose(&t, Some(cache.path())).0, Source::Picture(_)),
            "the cut frame is passed over for the picture"
        );
        assert!(would_decode(&t, Some(cache.path()), state.path()));
        png(&cut, 128, 72, [1, 1, 1]);
        assert!(
            !would_decode(&t, Some(cache.path()), state.path()),
            "a whole frame"
        );
    }

    /// Greptile on #486: a picture replaced at the same path while its
    /// still was made ready is not written over the newer one: the
    /// prepared still is dropped, and the next ask makes it from the new
    /// picture. Before, the old picture's still was written and named, and
    /// the newer apply's still, made from the new picture, was dropped.
    #[test]
    fn a_picture_replaced_while_made_ready_is_not_written() {
        let own = tempfile::tempdir().unwrap();
        let src = own.path().join("calm");
        let night = simurvan_theme::BUILTIN
            .iter()
            .find(|(n, _)| *n == "night")
            .unwrap()
            .1
            .replace("name = \"night\"", "name = \"calm\"");
        std::fs::create_dir_all(src.join("wallpapers")).unwrap();
        std::fs::write(src.join("theme.toml"), night).unwrap();
        let pic = src.join("wallpapers/1-calm.jpg");
        let jpeg = |rgb: [u8; 3]| {
            image::RgbImage::from_pixel(40, 20, image::Rgb(rgb))
                .save_with_format(&pic, image::ImageFormat::Jpeg)
                .unwrap();
        };
        jpeg([200, 10, 10]);
        let t = Theme::from_folder(&src).unwrap();
        let state = tempfile::tempdir().unwrap();
        let ready = prepare(&t, None).unwrap();
        assert_eq!(ready.source, Source::Picture(pic.clone()));
        // Replaced at the same path; its time set, as a clock coarser
        // than two writes could leave it the same.
        jpeg([10, 200, 10]);
        std::fs::File::options()
            .write(true)
            .open(&pic)
            .unwrap()
            .set_modified(std::time::UNIX_EPOCH + std::time::Duration::from_secs(1_000_000))
            .unwrap();
        let _ = publish(&t, None, state.path(), &ready, &atomic);
        assert!(
            !state.path().join(STILL).exists(),
            "the old picture's still was written"
        );
        let made = refresh(&t, None, state.path(), &atomic).unwrap();
        assert!(made.written);
        assert_eq!(made.source, Source::Picture(pic));
        let img = whole_png(&made.path, Some((40, 20))).unwrap();
        let [r, g, _] = img.to_rgb8().get_pixel(0, 0).0;
        assert!(g > 150 && r < 60, "made from the new picture");
    }

    /// Greptile on #486: with the still kept current, asking whether a
    /// still would decode reads no cached frame (seen by inotify: the
    /// frame is never opened). Before, the frame was read and decoded
    /// whole on every apply, under the apply lock, only to find the still
    /// already made.
    #[test]
    fn a_kept_still_reads_no_frame() {
        use rustix::fs::inotify::{self, CreateFlags, WatchFlags};
        let t = theme("night");
        assert!(matches!(background::plan(&t).kind, Kind::Shader { .. }));
        let cache = tempfile::tempdir().unwrap();
        let state = tempfile::tempdir().unwrap();
        let frame = cache.path().join("night-64x36.png");
        png(&frame, 64, 36, [9, 9, 9]);
        let made = refresh(&t, Some(cache.path()), state.path(), &atomic).unwrap();
        assert_eq!(made.source, Source::Cached(frame.clone()));
        let fd = inotify::init(CreateFlags::CLOEXEC | CreateFlags::NONBLOCK).unwrap();
        inotify::add_watch(&fd, &frame, WatchFlags::OPEN).unwrap();
        assert!(!would_decode(&t, Some(cache.path()), state.path()));
        let mut buf = vec![std::mem::MaybeUninit::<u8>::uninit(); 4096];
        assert!(
            inotify::Reader::new(&fd, &mut buf).next().is_err(),
            "the cached frame was opened though the still kept holds"
        );
    }

    /// Greptile on #486: a still is decoded holding no lock, so a theme
    /// switch, whose own still waits for `still.lock`, never waits for a
    /// picture to decode; the lock is held only while the still is
    /// written. Here `still.lock` is held throughout, and the refresh
    /// still reads the whole picture meanwhile (seen by inotify: the
    /// picture opened and closed unwritten); once the lock is let go its
    /// still is written. Before, the refresh took the lock first and read
    /// nothing until it was let go.
    #[test]
    fn a_still_is_made_ready_holding_no_lock() {
        use rustix::fs::inotify::{self, CreateFlags, ReadFlags, WatchFlags};
        let own = tempfile::tempdir().unwrap();
        let src = own.path().join("calm");
        let night = simurvan_theme::BUILTIN
            .iter()
            .find(|(n, _)| *n == "night")
            .unwrap()
            .1
            .replace("name = \"night\"", "name = \"calm\"");
        std::fs::create_dir_all(src.join("wallpapers")).unwrap();
        std::fs::write(src.join("theme.toml"), night).unwrap();
        let pic = src.join("wallpapers/1-calm.jpg");
        image::RgbImage::from_pixel(1280, 720, image::Rgb([200, 10, 10]))
            .save_with_format(&pic, image::ImageFormat::Jpeg)
            .unwrap();
        let t = Theme::from_folder(&src).unwrap();
        let state = tempfile::tempdir().unwrap();
        let held = hold(state.path()).unwrap();
        let fd = inotify::init(CreateFlags::CLOEXEC | CreateFlags::NONBLOCK).unwrap();
        inotify::add_watch(&fd, &pic, WatchFlags::CLOSE_NOWRITE).unwrap();
        let (theme, at) = (t.clone(), state.path().to_path_buf());
        let refresh = std::thread::spawn(move || refresh(&theme, None, &at, &atomic));
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(20);
        let mut buf = vec![std::mem::MaybeUninit::<u8>::uninit(); 4096];
        let mut read = false;
        while !read && std::time::Instant::now() < deadline {
            match inotify::Reader::new(&fd, &mut buf).next() {
                Ok(ev) => read = ev.events().contains(ReadFlags::CLOSE_NOWRITE),
                Err(_) => std::thread::sleep(std::time::Duration::from_millis(20)),
            }
        }
        drop(held);
        let made = refresh.join().unwrap().unwrap();
        assert!(read, "the picture was read while still.lock was held");
        assert!(made.written);
        assert!(matches!(made.source, Source::Picture(_)));
        assert_eq!(usable_for(state.path(), "calm"), Some(made.path));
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
        // No temporary file is left beside it; the lock file refreshes
        // take turns on is kept on purpose (see LOCK).
        let left: Vec<_> = std::fs::read_dir(state.path())
            .unwrap()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        assert!(
            left.iter().all(|f| f == STILL || f == STAMP || f == LOCK),
            "{left:?}"
        );
    }
}
