//! What a theme from elsewhere may bring (ADR 0354): data only.
//!
//! `simurvan theme install` copies a folder (or a git repository it
//! fetched) into one's own themes only after every file in it has been
//! looked at: no symbolic link, nothing executable, nothing that runs
//! code, only the files a theme is made of, each small. Nothing in it is
//! ever run. [`import`] reads each file once, through the handle it
//! checks, and checks the copy again: the copy is what is kept, so a
//! source changed after the look cannot bring anything else.

use crate::{COLORS_FILE, OVERRIDABLE, manifest::MANIFEST_FILE, safe};
use std::path::{Path, PathBuf};

/// The most any one file may weigh; a picture may weigh more.
pub const MAX_FILE: u64 = 512 * 1024;
/// The most a picture or the preview may weigh.
pub const MAX_PICTURE: u64 = 16 * 1024 * 1024;
/// The most files a theme may hold.
pub const MAX_FILES: usize = 64;

/// File endings that run code somewhere, named in the refusal.
const RUNS: [&str; 14] = [
    "lua", "py", "sh", "bash", "js", "qml", "frag", "vert", "glsl", "so", "exe", "rb", "pl", "tpl",
];

fn allowed(rel: &Path) -> bool {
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
    walk(src, src, &mut out)?;
    out.sort();
    if !out
        .iter()
        .any(|p| p == Path::new(MANIFEST_FILE) || p == Path::new(COLORS_FILE))
    {
        return Err(format!(
            "{}: holds neither {MANIFEST_FILE} nor {COLORS_FILE}",
            src.display()
        ));
    }
    Ok(out)
}

fn walk(root: &Path, dir: &Path, out: &mut Vec<PathBuf>) -> Result<(), String> {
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
            walk(root, &p, out)?;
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
        if !allowed(&rel) {
            return Err(format!(
                "{shown}: refused: not a file a theme is made of ({MANIFEST_FILE}, {COLORS_FILE}, preview.png, README.md, LICENSE, wallpapers/<n>-<name>.jpg, override/<app file>)"
            ));
        }
        let cap = cap_for(&rel);
        if meta.len() > cap {
            return Err(format!("{shown}: is {} bytes, at most {cap}", meta.len()));
        }
        out.push(rel);
        if out.len() > MAX_FILES {
            return Err(format!("holds more than {MAX_FILES} files"));
        }
    }
    Ok(())
}

/// The most the file at `rel` may weigh.
fn cap_for(rel: &Path) -> u64 {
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
    for rel in &files {
        copy_checked(&src.join(rel), &dest.join(rel), rel)?;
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

fn copy_checked(from: &Path, to: &Path, rel: &Path) -> Result<(), String> {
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
    let cap = cap_for(rel);
    let mut bytes = Vec::new();
    f.take(cap + 1)
        .read_to_end(&mut bytes)
        .map_err(|e| format!("{shown}: {e}"))?;
    if bytes.len() as u64 > cap {
        return Err(format!("{shown}: is more than {cap} bytes"));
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
    out.write_all(&bytes)
        .and_then(|()| out.set_permissions(std::fs::Permissions::from_mode(0o644)))
        .and_then(|()| out.sync_all())
        .map_err(|e| format!("{shown}: {e}"))
}
