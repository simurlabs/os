//! What a theme from elsewhere may bring (ADR 0354): data only.
//!
//! `simurvan theme install` copies a folder (or a git repository it
//! fetched) into one's own themes only after every file in it has been
//! looked at: no symbolic link, nothing executable, nothing that runs
//! code, only the files a theme is made of, each small. Nothing in it is
//! ever run. [`import`] reads each file once, through the handle it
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

/// The films the theme's file in `src` names, as it names them: its
/// `theme.toml`'s `[background]` (ADR 0381), else its manifest's; none
/// when it has neither, names none, or does not read (the whole theme is
/// checked later, and a file that does not read fails there).
fn named_films(src: &Path) -> Vec<PathBuf> {
    let small =
        |f: &Path| std::fs::symlink_metadata(f).is_ok_and(|m| m.is_file() && m.len() <= MAX_FILE);
    let spec_file = src.join(THEME_FILE);
    let file = src.join(MANIFEST_FILE);
    let background = if small(&spec_file) {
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
    };
    match background {
        Some(Background::Video { intro, looped, .. }) => intro
            .into_iter()
            .chain(looped)
            .filter(|p| manifest::video_path_ok(p))
            .map(PathBuf::from)
            .collect(),
        _ => Vec::new(),
    }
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
        [f] => [
            THEME_FILE,
            MANIFEST_FILE,
            COLORS_FILE,
            "preview.png",
            "README.md",
            "LICENSE",
        ]
        .contains(f),
        ["wallpapers", f] => safe::picture_file(f).is_some(),
        ["override", f] => OVERRIDABLE.iter().any(|(_, o)| o == f),
        _ => false,
    }
}

/// The files of a theme folder to copy, relative, after checking each one
/// (a `.git` folder is left behind, unread).
///
/// # Errors
/// The first file that may not come, and why.
pub fn check_tree(src: &Path) -> Result<Vec<PathBuf>, String> {
    let mut out = Vec::new();
    let named = named_films(src);
    walk(src, src, &named, &mut out)?;
    out.sort();
    if !out.iter().any(|p| {
        p == Path::new(THEME_FILE) || p == Path::new(MANIFEST_FILE) || p == Path::new(COLORS_FILE)
    }) {
        return Err(format!(
            "{}: holds no {THEME_FILE} (nor {MANIFEST_FILE} or {COLORS_FILE} from before)",
            src.display()
        ));
    }
    Ok(out)
}

fn walk(root: &Path, dir: &Path, named: &[PathBuf], out: &mut Vec<PathBuf>) -> Result<(), String> {
    let rd = std::fs::read_dir(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    for e in rd {
        let e = e.map_err(|e| format!("{}: {e}", dir.display()))?;
        let p = e.path();
        let rel = p.strip_prefix(root).unwrap_or(&p).to_path_buf();
        let shown = rel.display().to_string();
        let meta = std::fs::symlink_metadata(&p).map_err(|e| format!("{shown}: {e}"))?;
        if meta.file_type().is_symlink() {
            return Err(format!(
                "{shown}: refused: a symbolic link; a theme holds its own files"
            ));
        }
        if meta.is_dir() {
            if rel == Path::new(".git") {
                continue;
            }
            walk(root, &p, named, out)?;
            continue;
        }
        if rel == Path::new(".gitignore") || rel == Path::new(".gitattributes") {
            continue;
        }
        if !meta.is_file() {
            return Err(format!("{shown}: refused: not a regular file"));
        }
        let ext = p
            .extension()
            .and_then(|x| x.to_str())
            .unwrap_or_default()
            .to_ascii_lowercase();
        if RUNS.contains(&ext.as_str()) {
            return Err(format!(
                "{shown}: refused: a .{ext} file runs code; a theme carries data only"
            ));
        }
        {
            use std::os::unix::fs::PermissionsExt as _;
            if meta.permissions().mode() & 0o111 != 0 {
                return Err(format!(
                    "{shown}: refused: executable; a theme carries data only"
                ));
            }
        }
        if !allowed(&rel, named) {
            return Err(format!(
                "{shown}: refused: not a file a theme is made of ({THEME_FILE}, {MANIFEST_FILE}, {COLORS_FILE}, preview.png, README.md, LICENSE, wallpapers/<n>-<name>.jpg, override/<app file>, intro and loop films (.mp4, .webm, .mkv), backgrounds/intros|loops/<stem> films, a film the manifest names)"
            ));
        }
        let cap = cap_for(&rel, named);
        if meta.len() > cap {
            return Err(too_big(&shown, meta.len(), cap));
        }
        out.push(rel);
        if out.len() > MAX_FILES {
            return Err(format!("holds more than {MAX_FILES} files"));
        }
    }
    Ok(())
}

/// The refusal of a file over its cap, in bytes and in MiB.
fn too_big(shown: &str, len: u64, cap: u64) -> String {
    // In MiB from one MiB up, else in KiB, so a limit is never said as 0
    // (review on #416).
    let limit = if cap >= 1024 * 1024 {
        format!("{} MiB", cap / (1024 * 1024))
    } else {
        format!("{} KiB", cap / 1024)
    };
    format!("{shown}: refused: {len} bytes, more than the {limit} a file of its kind may weigh")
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
    if ext == "jpg" || ext == "png" {
        MAX_PICTURE
    } else {
        MAX_FILE
    }
}

/// Copy the theme folder `src` into the empty folder `dest`, data only
/// (ADR 0354): the files [`check_tree`] allows, each opened without
/// following a link and checked again through that handle (a regular
/// file, not executable, within its size while it is read), written new
/// as `0644`; then `dest` itself is checked and must hold exactly those
/// files. On an error `dest` may hold part of the copy; the caller stages
/// it and throws it away.
///
/// # Errors
/// The first file that may not come, and why.
pub fn import(src: &Path, dest: &Path) -> Result<Vec<PathBuf>, String> {
    let files = check_tree(src)?;
    let named = named_films(src);
    for rel in &files {
        copy_checked(&src.join(rel), &dest.join(rel), rel, cap_for(rel, &named))?;
    }
    let kept = check_tree(dest)?;
    if kept != files {
        return Err(format!(
            "{}: the copy does not hold the files that were checked",
            dest.display()
        ));
    }
    Ok(files)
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
    copy_checked(&src.join(rel), &dest.join(rel), rel, MAX_FILM)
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

fn copy_checked(from: &Path, to: &Path, rel: &Path, cap: u64) -> Result<(), String> {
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
    if meta.permissions().mode() & 0o111 != 0 {
        return Err(format!(
            "{shown}: refused: executable; a theme carries data only"
        ));
    }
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
        out.write_all(&buf[..n])
            .map_err(|e| format!("{shown}: {e}"))?;
    }
    if total == 0 {
        film_body_ok(rel, &[])?;
    }
    out.set_permissions(std::fs::Permissions::from_mode(0o644))
        .and_then(|()| out.sync_all())
        .map_err(|e| format!("{shown}: {e}"))
}
