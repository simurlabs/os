//! What a theme from elsewhere may bring (ADR 0354): data only.
//!
//! `simurvan theme install` copies a folder (or a git repository it
//! fetched) into one's own themes, which is all an install is: the theme
//! is in the switcher the moment its folder is there (ADR 0398). Every
//! file is looked at first, and only the files a theme is made of, each
//! small, are copied; anything else (a symbolic link, a script, notes, a
//! GIF preview) is left out and said, never a reason to refuse the
//! theme. An executable bit is dropped. Nothing in it is ever run. [`import`] reads each file once, through the handle it
//! checks, and checks the copy again: the copy is what is kept, so a
//! source changed after the look cannot bring anything else.
//!
//! A theme's films travel with it (ADR 0357): `intro.*` and `loop.*`,
//! `backgrounds/intros/<stem>.*` and `backgrounds/loops/<stem>.*`, and any
//! film its manifest names, each with an ending from
//! [`VIDEO_EXTENSIONS`], a body that is the container its ending says, and
//! at most [`MAX_FILM`] bytes.

use crate::manifest::{self, Background, MANIFEST_FILE, VIDEO_EXTENSIONS};
use crate::{COLORS_FILE, OVERRIDABLE, THEME_FILE, safe};
use std::path::{Path, PathBuf};

/// The most any one file may weigh; a picture may weigh more.
pub const MAX_FILE: u64 = 512 * 1024;
/// The most a picture or the preview may weigh.
pub const MAX_PICTURE: u64 = 16 * 1024 * 1024;
/// The most files a theme may hold.
pub const MAX_FILES: usize = 64;
/// The most one film may weigh (ADR 0357): 128 MiB, a long 4K loop.
pub const MAX_FILM: u64 = 128 * 1024 * 1024;

/// File endings that run code somewhere, named in the refusal.
const RUNS: [&str; 14] = [
    "lua", "py", "sh", "bash", "js", "qml", "frag", "vert", "glsl", "so", "exe", "rb", "pl", "tpl",
];

/// A film's ending, lowercased, when `f` is `<stem>.<ending>` with an
/// ending from [`VIDEO_EXTENSIONS`].
fn film_ending(f: &str) -> Option<&'static str> {
    let (_, ext) = f.rsplit_once('.')?;
    VIDEO_EXTENSIONS
        .iter()
        .copied()
        .find(|e| e.eq_ignore_ascii_case(ext))
}

/// `f`'s ending is one the wallpaper layer finds a film by: exactly one of
/// [`VIDEO_EXTENSIONS`], in lowercase as it looks (ADR 0355), so a film
/// carried is a film played (review on #416: `intro.MP4` was carried by
/// install, dropped by a copy and never played).
fn found_ending(f: &str) -> bool {
    f.rsplit_once('.')
        .is_some_and(|(_, ext)| VIDEO_EXTENSIONS.contains(&ext))
}

/// `<stem>.<film ending>` where the stem is a picture's stem as films are
/// named for it (lowercase letters, digits and dashes, ADR 0355).
fn stem_film(f: &str) -> bool {
    let Some((stem, _)) = f.rsplit_once('.') else {
        return false;
    };
    found_ending(f)
        && !stem.is_empty()
        && stem.len() <= 48
        && stem.starts_with(|c: char| c.is_ascii_alphanumeric())
        && stem
            .chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
}

/// `rel` is a film where films are found (ADR 0355): `intro.*`, `loop.*`,
/// `backgrounds/intros/<stem>.*`, `backgrounds/loops/<stem>.*`.
fn found_film(rel: &Path) -> bool {
    let Some(parts) = rel
        .iter()
        .map(|p| p.to_str())
        .collect::<Option<Vec<&str>>>()
    else {
        return false;
    };
    match parts.as_slice() {
        [f] => {
            found_ending(f)
                && f.rsplit_once('.')
                    .is_some_and(|(s, _)| s == "intro" || s == "loop")
        }
        ["backgrounds", "intros" | "loops", f] => stem_film(f),
        _ => false,
    }
}

/// The background the theme's file in `src` names: its `theme.toml`'s
/// `[background]` (ADR 0381), else its manifest's; none when it has
/// neither or does not read (the whole theme is checked later, and a file
/// that does not read fails there).
fn named_background(src: &Path) -> Option<Background> {
    let small =
        |f: &Path| std::fs::symlink_metadata(f).is_ok_and(|m| m.is_file() && m.len() <= MAX_FILE);
    let spec_file = src.join(THEME_FILE);
    let file = src.join(MANIFEST_FILE);
    if small(&spec_file) {
        std::fs::read_to_string(&spec_file)
            .ok()
            .and_then(|text| crate::spec::background_of(&text))
    } else if small(&file) {
        std::fs::read_to_string(&file)
            .ok()
            .and_then(|text| manifest::parse(&text).ok())
            .map(|m| m.background)
    } else {
        None
    }
}

/// The films the theme's file in `src` names, as it names them
/// ([`named_background`]); none when it names none.
fn named_films(src: &Path) -> Vec<PathBuf> {
    match named_background(src) {
        Some(Background::Video { intro, looped, .. }) => intro
            .into_iter()
            .chain(looped)
            .filter(|p| manifest::video_path_ok(p))
            .map(PathBuf::from)
            .collect(),
        _ => Vec::new(),
    }
}

/// The still picture the theme's file in `src` names as its background
/// (`background.path`), as it names it; none when it names none.
fn named_still(src: &Path) -> Option<PathBuf> {
    match named_background(src)? {
        Background::Still { path: Some(p) } | Background::Video { path: Some(p), .. } => {
            Some(PathBuf::from(p))
        }
        _ => None,
    }
}

/// Whether the PNG or WebP at `rel` is held to the still check when it is
/// copied: every picture in `wallpapers/` but the one the theme's file
/// names as its background. That one is copied within its size even when
/// it is no still, so the installed theme still reads, and the theme's
/// reader leaves it unused there (review on #518, ADR 0421).
fn checked_as_still(rel: &Path, still: Option<&Path>) -> bool {
    is_picture(rel) && still != Some(rel)
}

fn is_film(rel: &Path, named: &[PathBuf]) -> bool {
    found_film(rel) || named.iter().any(|n| n == rel)
}

fn allowed(rel: &Path, named: &[PathBuf]) -> bool {
    if is_film(rel, named) {
        return true;
    }
    // A part that is not UTF-8 is refused, never dropped before the
    // allow-list is read (CodeRabbit on #414).
    let Some(parts) = rel
        .iter()
        .map(|p| p.to_str())
        .collect::<Option<Vec<&str>>>()
    else {
        return false;
    };
    match parts.as_slice() {
        [f] => {
            crate::preview_rank(f).is_some()
                || [
                    THEME_FILE,
                    MANIFEST_FILE,
                    COLORS_FILE,
                    "README.md",
                    "LICENSE",
                ]
                .contains(f)
        }
        ["wallpapers", f] => safe::picture_file(f).is_some(),
        ["override", f] => OVERRIDABLE.iter().any(|(_, o)| o == f),
        _ => false,
    }
}

/// What a look at a theme folder found (ADR 0398): the files a theme is
/// made of, to copy, and every other file left out, with why. A theme is
/// never refused for what else its folder holds: notes, a GIF preview,
/// a script, a link are simply not copied, and said.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Look {
    /// The files to copy, relative, sorted.
    pub files: Vec<PathBuf>,
    /// What is left out, each as "<file>: <why>", in the order found: the
    /// first [`MAX_SAID`].
    pub left_out: Vec<String>,
    /// How many more were left out, counted only (Greptile on #484): a
    /// folder of thousands of other files never holds a line for each.
    pub more_left_out: usize,
}

/// The most files left out a [`Look`] says by name; the rest are counted.
pub const MAX_SAID: usize = 64;

/// Look at the theme folder `src` (ADR 0354, 0398): each file checked as
/// a file of a theme (no symbolic link, nothing that runs code, a name a
/// theme's file has, within its size, a film's body its ending's
/// container); what passes is to be copied, the rest is left out and
/// said. A `.git` folder is passed over unread.
///
/// # Errors
/// The folder cannot be read, it holds no theme file, or it holds more
/// than [`MAX_FILES`] theme files.
pub fn look(src: &Path) -> Result<Look, String> {
    let mut out = Look::default();
    let named = named_films(src);
    let still = named_still(src);
    walk(src, src, &named, still.as_deref(), &mut out)?;
    out.files.sort();
    if !out.files.iter().any(|p| {
        p == Path::new(THEME_FILE) || p == Path::new(MANIFEST_FILE) || p == Path::new(COLORS_FILE)
    }) {
        return Err(format!(
            "{}: holds no {THEME_FILE} (nor {MANIFEST_FILE} or {COLORS_FILE} from before)",
            src.display()
        ));
    }
    Ok(out)
}

/// Why a folder with more theme files than a theme may hold is refused.
fn too_many() -> String {
    format!("holds more than {MAX_FILES} files")
}

/// The files of a theme folder, relative, when it holds nothing else: the
/// strict look a copy is checked again with (and a theme sent to Simurvan
/// itself). [`look`] is the one an install uses.
///
/// # Errors
/// The first file that is not a theme's, and why.
pub fn check_tree(src: &Path) -> Result<Vec<PathBuf>, String> {
    let l = look(src)?;
    match l.left_out.first() {
        Some(why) => Err(why.replacen(": ", ": refused: ", 1)),
        None => Ok(l.files),
    }
}

fn walk(
    root: &Path,
    dir: &Path,
    named: &[PathBuf],
    still: Option<&Path>,
    out: &mut Look,
) -> Result<(), String> {
    let rd = std::fs::read_dir(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    let mut leave = |shown: &str, why: String| {
        if out.left_out.len() < MAX_SAID {
            out.left_out.push(format!("{shown}: {why}"));
        } else {
            out.more_left_out += 1;
        }
    };
    let mut keep = Vec::new();
    let mut dirs = Vec::new();
    for e in rd {
        let e = e.map_err(|e| format!("{}: {e}", dir.display()))?;
        let p = e.path();
        let rel = p.strip_prefix(root).unwrap_or(&p).to_path_buf();
        let shown = rel.display().to_string();
        let meta = std::fs::symlink_metadata(&p).map_err(|e| format!("{shown}: {e}"))?;
        if meta.file_type().is_symlink() {
            leave(
                &shown,
                "a symbolic link; a theme holds its own files".to_owned(),
            );
            continue;
        }
        if meta.is_dir() {
            if rel != Path::new(".git") {
                dirs.push(p);
            }
            continue;
        }
        if rel == Path::new(".gitignore") || rel == Path::new(".gitattributes") {
            continue;
        }
        if !meta.is_file() {
            leave(&shown, "not a regular file".to_owned());
            continue;
        }
        let ext = p
            .extension()
            .and_then(|x| x.to_str())
            .unwrap_or_default()
            .to_ascii_lowercase();
        if RUNS.contains(&ext.as_str()) {
            leave(
                &shown,
                format!("a .{ext} file runs code; a theme carries data only"),
            );
            continue;
        }
        if !allowed(&rel, named) {
            leave(
                &shown,
                format!(
                    "not a file a theme is made of ({THEME_FILE}, {MANIFEST_FILE}, {COLORS_FILE}, preview.png|jpg|jpeg|webp, README.md, LICENSE, wallpapers/<n>-<name>.jpg|png|webp, override/<app file>, intro and loop films (.mp4, .webm, .mkv), backgrounds/intros|loops/<stem> films, a film the manifest names)"
                ),
            );
            continue;
        }
        // A theme's file with the executable bit (a copy from a stick
        // that marks every file so) is data all the same: it is copied as
        // 0644 and never run. One that is no theme's file was left out
        // above.
        let cap = cap_for(&rel, named);
        if meta.len() > cap {
            leave(&shown, too_big_why(meta.len(), cap));
            continue;
        }
        if is_film(&rel, named)
            && let Err(why) = film_head_ok(&p, &rel)
        {
            leave(&shown, why);
            continue;
        }
        // A PNG or WebP picture is a still within its caps (ADR 0421); a
        // JPEG is taken by its name, as before. The background the theme's
        // file names is copied all the same ([`checked_as_still`]).
        if checked_as_still(&rel, still)
            && let Err(why) = crate::still::check_file(&p)
        {
            leave(&shown, why.to_string());
            continue;
        }
        keep.push(rel);
        // Counted as each is found (Greptile on #484): a folder of a
        // thousand pictures is refused at the 65th, never read to its end
        // nor held whole, and before any folder below is looked into.
        if out.files.len() + keep.len() > MAX_FILES {
            return Err(too_many());
        }
    }
    out.files.extend(keep);
    for d in dirs {
        walk(root, &d, named, still, out)?;
    }
    Ok(())
}

/// A film's first bytes are the container its ending says (read through
/// a handle that follows no link), as [`copy_checked`] holds the copy to.
fn film_head_ok(p: &Path, rel: &Path) -> Result<(), String> {
    use std::io::Read as _;
    use std::os::unix::fs::OpenOptionsExt as _;
    let mut head = [0_u8; 8];
    let n = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC)
        .open(p)
        .and_then(|mut f| f.read(&mut head))
        .map_err(|e| e.to_string())?;
    film_body_ok(rel, &head[..n]).map_err(|why| {
        // "<rel>: refused: not an MP4 film" said as its reason alone.
        why.split_once(": refused: ")
            .map_or(why.clone(), |(_, w)| w.to_owned())
    })
}

/// Why a file over its cap is left out, in bytes and in MiB.
fn too_big_why(len: u64, cap: u64) -> String {
    // In MiB from one MiB up, else in KiB, so a limit is never said as 0
    // (review on #416).
    let limit = if cap >= 1024 * 1024 {
        format!("{} MiB", cap / (1024 * 1024))
    } else {
        format!("{} KiB", cap / 1024)
    };
    format!("{len} bytes, more than the {limit} a file of its kind may weigh")
}

/// The refusal of a file over its cap, in bytes and in MiB.
fn too_big(shown: &str, len: u64, cap: u64) -> String {
    format!("{shown}: refused: {}", too_big_why(len, cap))
}

/// The most the file at `rel` may weigh.
fn cap_for(rel: &Path, named: &[PathBuf]) -> u64 {
    if is_film(rel, named) {
        return MAX_FILM;
    }
    let ext = rel
        .extension()
        .and_then(|x| x.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase();
    let preview = rel
        .to_str()
        .is_some_and(|f| crate::preview_rank(f).is_some());
    if matches!(ext.as_str(), "jpg" | "png" | "webp") || preview {
        MAX_PICTURE
    } else {
        MAX_FILE
    }
}

/// Copy the theme folder `src` into the empty folder `dest`, data only
/// (ADR 0354, 0398): the files [`look`] keeps, each opened without
/// following a link and checked again through that handle (a regular
/// file within its size while it is read, a film's body its container),
/// written new as `0644`, whatever bits it had; then `dest` itself is
/// checked and must hold exactly those files and nothing else. What
/// [`look`] left out is not copied and is returned, to be said. On an
/// error `dest` may hold part of the copy; the caller stages it and
/// throws it away.
///
/// # Errors
/// The folder holds no theme, or a file changed under the copy.
pub fn import(src: &Path, dest: &Path) -> Result<Look, String> {
    let l = look(src)?;
    let named = named_films(src);
    let still = named_still(src);
    for rel in &l.files {
        let cap = cap_for(rel, &named);
        copy_checked(&src.join(rel), &dest.join(rel), rel, cap, still.as_deref())?;
    }
    let kept = check_tree(dest)?;
    if kept != l.files {
        return Err(format!(
            "{}: the copy does not hold the files that were checked",
            dest.display()
        ));
    }
    Ok(l)
}

/// A path that is simply not there (or under a file, not a folder): no
/// film, and no error. Any other failure to look is said.
fn absent(e: &std::io::Error) -> bool {
    matches!(
        e.kind(),
        std::io::ErrorKind::NotFound | std::io::ErrorKind::NotADirectory
    )
}

/// The films in the theme folder `src` (ADR 0357), relative and sorted:
/// the ones found where films are found and the ones its manifest names,
/// each a regular file (never a link) inside `src`, none over
/// [`MAX_FILM`]. A copy of the theme (`theme new --from`) carries exactly
/// these, so its manifest's names still find them.
///
/// # Errors
/// A film that may not come, and why.
pub fn film_files(src: &Path) -> Result<Vec<PathBuf>, String> {
    let named = named_films(src);
    let mut out: Vec<PathBuf> = Vec::new();
    let mut look = |rel: PathBuf| -> Result<(), String> {
        let p = src.join(&rel);
        match std::fs::symlink_metadata(&p) {
            Err(e) if absent(&e) => Ok(()),
            Err(e) => Err(format!("{}: {e}", rel.display())),
            Ok(m) if m.file_type().is_symlink() => Err(format!(
                "{}: refused: a symbolic link; a theme holds its own files",
                rel.display()
            )),
            Ok(m) if !m.is_file() => Ok(()),
            Ok(m) => {
                if !crate::background::inside(src, &p) {
                    return Err(format!("{}: refused: outside the theme", rel.display()));
                }
                if m.len() > MAX_FILM {
                    return Err(too_big(&rel.display().to_string(), m.len(), MAX_FILM));
                }
                if !out.contains(&rel) {
                    out.push(rel);
                }
                Ok(())
            }
        }
    };
    for stem in ["intro", "loop"] {
        for ext in VIDEO_EXTENSIONS {
            look(PathBuf::from(format!("{stem}.{ext}")))?;
        }
    }
    for kind in ["intros", "loops"] {
        let dir = src.join("backgrounds").join(kind);
        if std::fs::symlink_metadata(&dir).is_ok_and(|m| m.file_type().is_symlink()) {
            return Err(format!(
                "backgrounds/{kind}: refused: a symbolic link; a theme holds its own files"
            ));
        }
        // Only a folder that is not there holds no films (CodeRabbit on
        // #416): one that cannot be read is said, so a copy never leaves
        // out a film the theme plays and still succeeds.
        let rd = match std::fs::read_dir(&dir) {
            Ok(rd) => rd,
            Err(e) if absent(&e) => continue,
            Err(e) => return Err(format!("backgrounds/{kind}: {e}")),
        };
        for e in rd {
            let e = e.map_err(|e| format!("backgrounds/{kind}: {e}"))?;
            let rel = PathBuf::from("backgrounds").join(kind).join(e.file_name());
            if found_film(&rel) {
                look(rel)?;
            }
        }
    }
    for n in named {
        look(n)?;
    }
    out.sort();
    Ok(out)
}

/// Copy the film `rel` of the theme folder `src` into `dest` the way
/// [`import`] copies every file: opened without following a link, checked
/// through that handle, its body the container its ending says, written
/// new as `0644`.
///
/// # Errors
/// Why it was not copied.
pub fn copy_file(src: &Path, dest: &Path, rel: &Path) -> Result<(), String> {
    copy_checked(&src.join(rel), &dest.join(rel), rel, MAX_FILM, None)
}

/// The container a film's first bytes say it is is the one its ending
/// says: MP4 (`ftyp` at byte 4) for `.mp4`, EBML for `.webm` and `.mkv`.
fn film_body_ok(rel: &Path, head: &[u8]) -> Result<(), String> {
    let ending = rel
        .file_name()
        .and_then(|f| f.to_str())
        .and_then(film_ending);
    match ending {
        None => Ok(()),
        Some("mp4") if head.get(4..8) == Some(b"ftyp") => Ok(()),
        Some("mp4") => Err(format!("{}: refused: not an MP4 film", rel.display())),
        Some(_) if head.starts_with(&[0x1a, 0x45, 0xdf, 0xa3]) => Ok(()),
        Some(e) => Err(format!(
            "{}: refused: not a {} film",
            rel.display(),
            if e == "webm" { "WebM" } else { "Matroska" }
        )),
    }
}

/// Whether `rel` is a picture in `wallpapers/` ([`crate::safe::picture_file`]).
fn is_picture(rel: &Path) -> bool {
    let mut parts = rel.iter().map(|p| p.to_str());
    matches!(
        (parts.next(), parts.next(), parts.next()),
        (Some(Some("wallpapers")), Some(Some(f)), None) if safe::picture_file(f).is_some()
    )
}

/// A PNG or WebP picture's bytes, as copied, are still a still within its
/// caps (ADR 0421): what [`look`] read may have been changed under it.
fn picture_body_ok(rel: &Path, body: &[u8]) -> Result<(), String> {
    let Some((_, ending)) = rel
        .file_name()
        .and_then(|f| f.to_str())
        .and_then(crate::still::split)
    else {
        return Ok(());
    };
    crate::still::check(ending, body)
        .map(|_| ())
        .map_err(|why| format!("{}: refused: {why}", rel.display()))
}

fn copy_checked(
    from: &Path,
    to: &Path,
    rel: &Path,
    cap: u64,
    still: Option<&Path>,
) -> Result<(), String> {
    use std::io::{Read as _, Write as _};
    use std::os::unix::fs::{OpenOptionsExt as _, PermissionsExt as _};
    let shown = rel.display();
    let f = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC)
        .open(from)
        .map_err(|e| format!("{shown}: refused: {e}"))?;
    let meta = f.metadata().map_err(|e| format!("{shown}: {e}"))?;
    if !meta.is_file() {
        return Err(format!("{shown}: refused: not a regular file"));
    }
    // An executable bit is dropped: the copy is written 0644 below and
    // nothing in a theme is ever run (ADR 0398).
    if meta.len() > cap {
        return Err(too_big(&shown.to_string(), meta.len(), cap));
    }
    if let Some(dir) = to.parent() {
        std::fs::create_dir_all(dir).map_err(|e| format!("{shown}: {e}"))?;
    }
    let mut out = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o644)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(to)
        .map_err(|e| format!("{shown}: {e}"))?;
    // Read in pieces (a film is large), bounded while it is read: a file
    // that grows past its cap after the look is refused, never kept.
    let mut input = f.take(cap + 1);
    let mut buf = vec![0_u8; 64 * 1024];
    let mut total: u64 = 0;
    // A picture's first bytes, up to its header's reach, checked once read.
    let mut head: Option<Vec<u8>> = checked_as_still(rel, still).then(Vec::new);
    loop {
        let n = input.read(&mut buf).map_err(|e| format!("{shown}: {e}"))?;
        if n == 0 {
            break;
        }
        if total == 0 {
            film_body_ok(rel, &buf[..n])?;
        }
        total += n as u64;
        if total > cap {
            return Err(too_big(&shown.to_string(), total, cap));
        }
        if let Some(h) = head.as_mut()
            && (h.len() as u64) < crate::still::HEAD
        {
            let room = usize::try_from(crate::still::HEAD).unwrap_or(usize::MAX) - h.len();
            h.extend_from_slice(&buf[..n.min(room)]);
        }
        out.write_all(&buf[..n])
            .map_err(|e| format!("{shown}: {e}"))?;
    }
    if let Some(h) = &head {
        picture_body_ok(rel, h)?;
    }
    if total == 0 {
        film_body_ok(rel, &[])?;
    }
    out.set_permissions(std::fs::Permissions::from_mode(0o644))
        .and_then(|()| out.sync_all())
        .map_err(|e| format!("{shown}: {e}"))
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use super::*;

    /// Greptile on #484: the theme files are counted as they are found, so
    /// a folder with more than a theme may hold is refused at the 65th,
    /// before a folder below it is looked into or held: what the walk
    /// holds when it stops is never more than [`MAX_FILES`] (before, it
    /// held all 65 and then looked through the 200 files below).
    #[test]
    fn too_many_theme_files_stop_the_walk_at_the_first_over() {
        let src = tempfile::tempdir().unwrap();
        let w = src.path().join("wallpapers");
        std::fs::create_dir_all(w.join("more")).unwrap();
        std::fs::write(
            src.path().join(THEME_FILE),
            "name = \"many\"\n[seed]\nbase = \"#141A17\"\ntext = \"#E6EEE8\"\naccent = \"#7FD1A0\"\n",
        )
        .unwrap();
        for i in 1..=MAX_FILES + 1 {
            std::fs::write(w.join(format!("{i}-moss.jpg")), b"jpeg").unwrap();
        }
        for i in 1..=200 {
            std::fs::write(w.join(format!("more/{i}-fern.jpg")), b"jpeg").unwrap();
        }
        let mut out = Look::default();
        let got = walk(src.path(), src.path(), &[], None, &mut out);
        assert_eq!(got, Err(too_many()));
        assert!(
            out.files.len() <= MAX_FILES,
            "held {} files when it stopped",
            out.files.len()
        );
        assert!(
            !out.left_out
                .iter()
                .any(|l| l.starts_with("wallpapers/more")),
            "{:?}",
            out.left_out.first()
        );
        assert_eq!(look(src.path()), Err(too_many()));
    }

    /// ADR 0404: a theme's preview travels with it whatever its ending
    /// (PNG, JPEG or WebP, in any case), with a picture's room; another
    /// file named preview is still left out.
    #[test]
    fn a_preview_in_png_jpeg_or_webp_is_copied_with_a_pictures_room() {
        let src = tempfile::tempdir().unwrap();
        std::fs::write(
            src.path().join(THEME_FILE),
            "name = \"moss\"\n[seed]\nbase = \"#141A17\"\ntext = \"#E6EEE8\"\naccent = \"#7FD1A0\"\n",
        )
        .unwrap();
        for f in ["Preview.JPG", "preview.webp", "preview.gif"] {
            std::fs::write(src.path().join(f), b"img").unwrap();
        }
        let l = look(src.path()).unwrap();
        assert_eq!(
            l.files,
            [
                PathBuf::from("Preview.JPG"),
                PathBuf::from("preview.webp"),
                PathBuf::from(THEME_FILE),
            ]
        );
        assert!(
            l.left_out.iter().any(|x| x.starts_with("preview.gif:")),
            "{:?}",
            l.left_out
        );
        for f in ["Preview.JPG", "preview.webp", "preview.jpeg", "PREVIEW.PNG"] {
            assert_eq!(cap_for(Path::new(f), &[]), MAX_PICTURE, "{f}");
        }
    }

    /// ADR 0421: a PNG or WebP still in `wallpapers/` is installed byte for
    /// byte like a JPEG; one that moves, is over its caps or is not its
    /// kind is left out and said; a JPEG is taken by its name as before.
    #[test]
    fn png_and_webp_stills_are_installed_as_they_are_and_bad_ones_left_out() {
        use crate::still::tests::{png_of, webp_extended, webp_lossy};
        let src = tempfile::tempdir().unwrap();
        std::fs::write(
            src.path().join(THEME_FILE),
            "name = \"moss\"\n[seed]\nbase = \"#141A17\"\ntext = \"#E6EEE8\"\naccent = \"#7FD1A0\"\n",
        )
        .unwrap();
        let w = src.path().join("wallpapers");
        std::fs::create_dir_all(&w).unwrap();
        let sea = png_of(3840, 2160, &[(b"iCCP", &[7; 100])]);
        let dune = webp_lossy(1920, 1080);
        std::fs::write(w.join("1-moss.jpg"), b"any jpeg bytes").unwrap();
        std::fs::write(w.join("2-sea.png"), &sea).unwrap();
        std::fs::write(w.join("3-dune.webp"), &dune).unwrap();
        std::fs::write(w.join("4-spin.png"), png_of(9, 9, &[(b"acTL", &[0; 8])])).unwrap();
        std::fs::write(w.join("5-spin.webp"), webp_extended(9, 9, true)).unwrap();
        std::fs::write(w.join("6-wide.webp"), webp_extended(20_000, 10, false)).unwrap();
        std::fs::write(w.join("7-fake.png"), b"GIF89a, not a PNG at all").unwrap();
        let dest = tempfile::tempdir().unwrap();
        let out = dest.path().join("moss");
        std::fs::create_dir(&out).unwrap();
        let l = import(src.path(), &out).unwrap();
        assert_eq!(
            l.files,
            [
                PathBuf::from(THEME_FILE),
                PathBuf::from("wallpapers/1-moss.jpg"),
                PathBuf::from("wallpapers/2-sea.png"),
                PathBuf::from("wallpapers/3-dune.webp"),
            ]
        );
        assert_eq!(
            std::fs::read(out.join("wallpapers/2-sea.png")).unwrap(),
            sea
        );
        assert_eq!(
            std::fs::read(out.join("wallpapers/3-dune.webp")).unwrap(),
            dune
        );
        for (f, why) in [
            ("4-spin.png", "moving PNG"),
            ("5-spin.webp", "moving WebP"),
            ("6-wide.webp", "20000x10"),
            ("7-fake.png", "not a PNG"),
        ] {
            assert!(
                l.left_out
                    .iter()
                    .any(|x| x.starts_with(&format!("wallpapers/{f}:")) && x.contains(why)),
                "{f}: {:?}",
                l.left_out
            );
            assert!(!out.join("wallpapers").join(f).exists(), "{f}");
        }
        assert_eq!(
            cap_for(Path::new("wallpapers/3-dune.webp"), &[]),
            MAX_PICTURE
        );
    }

    /// A background the theme's file names that is no still is copied
    /// (within its size) so the installed theme still reads, and left
    /// unused there; never the install refused for it (review on #518).
    #[test]
    fn a_named_background_that_is_no_still_still_installs_and_is_left_unused() {
        use crate::still::tests::png_of;
        let src = tempfile::tempdir().unwrap();
        std::fs::write(
            src.path().join(THEME_FILE),
            "schema = 1\nname = \"forest\"\nvariant = \"dark\"\n\n[seed]\nbase = \"#1a1b26\"\ntext = \"#c0caf5\"\naccent = \"#7aa2f7\"\n\n[background]\nkind = \"still\"\npath = \"wallpapers/2-moving.png\"\n",
        )
        .unwrap();
        let w = src.path().join("wallpapers");
        std::fs::create_dir_all(&w).unwrap();
        std::fs::write(w.join("1-forest.jpg"), b"jpeg").unwrap();
        std::fs::write(
            w.join("2-moving.png"),
            png_of(64, 64, &[(b"acTL", &[0; 8])]),
        )
        .unwrap();
        // One no theme file names is still left out, as before.
        std::fs::write(w.join("3-spin.png"), png_of(9, 9, &[(b"acTL", &[0; 8])])).unwrap();
        let dest = tempfile::tempdir().unwrap();
        let out = dest.path().join("forest");
        std::fs::create_dir(&out).unwrap();
        let l = import(src.path(), &out).unwrap();
        assert!(out.join("wallpapers/2-moving.png").is_file());
        assert!(!out.join("wallpapers/3-spin.png").exists());
        let t = crate::Theme::from_folder(&out).unwrap();
        let names: Vec<&str> = t
            .pictures
            .iter()
            .map(|p| p.rsplit('/').next().unwrap())
            .collect();
        assert_eq!(names, ["1-forest.jpg"]);
        assert!(
            l.left_out
                .iter()
                .any(|x| x.starts_with("wallpapers/3-spin.png:"))
        );
    }

    /// A picture changed between the look and the copy is checked again
    /// through the copy's own bytes (ADR 0421).
    #[test]
    fn a_picture_body_is_checked_as_copied() {
        use crate::still::tests::png_of;
        let rel = Path::new("wallpapers/2-sea.png");
        assert!(picture_body_ok(rel, &png_of(10, 10, &[])).is_ok());
        let moving = png_of(10, 10, &[(b"acTL", &[0; 8])]);
        let why = picture_body_ok(rel, &moving).unwrap_err();
        assert!(
            why.contains("refused") && why.contains("moving PNG"),
            "{why}"
        );
        assert!(picture_body_ok(Path::new("wallpapers/1-x.jpg"), b"x").is_ok());
        let d = tempfile::tempdir().unwrap();
        std::fs::write(d.path().join("in.png"), &moving).unwrap();
        let err = copy_checked(
            &d.path().join("in.png"),
            &d.path().join("out.png"),
            rel,
            MAX_PICTURE,
            None,
        )
        .unwrap_err();
        assert!(err.contains("moving PNG"), "{err}");
    }

    /// Greptile on #484: a folder with a theme and thousands of other
    /// files holds a line for the first [`MAX_SAID`] left out and only
    /// counts the rest, so what a look holds is bounded however much else
    /// the folder holds (before, every one was kept as a line).
    #[test]
    fn files_left_out_beyond_the_first_are_counted_not_held() {
        let src = tempfile::tempdir().unwrap();
        std::fs::write(
            src.path().join(THEME_FILE),
            "name = \"busy\"\n[seed]\nbase = \"#141A17\"\ntext = \"#E6EEE8\"\naccent = \"#7FD1A0\"\n",
        )
        .unwrap();
        let notes = src.path().join("notes");
        std::fs::create_dir(&notes).unwrap();
        for i in 0..2000 {
            std::fs::write(notes.join(format!("{i}.txt")), b"x").unwrap();
        }
        let l = look(src.path()).unwrap();
        assert_eq!(l.files, [PathBuf::from(THEME_FILE)]);
        assert_eq!(l.left_out.len(), MAX_SAID);
        assert_eq!(l.left_out.len() + l.more_left_out, 2000);
    }
}
