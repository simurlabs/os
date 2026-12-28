//! What a theme from elsewhere may bring (ADR 0354): data only.
//!
//! `simurvan theme install` copies a folder (or a git repository it
//! fetched) into one's own themes only after every file in it has been
//! looked at: no symbolic link, nothing executable, nothing that runs
//! code, only the files a theme is made of, each small. Nothing in it is
//! ever run.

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
    let parts: Vec<&str> = rel.iter().filter_map(|p| p.to_str()).collect();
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
        let picture = ext == "jpg" || ext == "png";
        let cap = if picture { MAX_PICTURE } else { MAX_FILE };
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
