//! Put back the files of the packages an update changed, from the pre
//! snapshot.
//!
//! `snapper undochange` alone is not enough: snapper 0.13's comparison of
//! btrfs snapshots misses a file whose content changed while its mtime
//! stayed the same (found by tests/e2e: the file was left as the update
//! wrote it). Package managers set each file's mtime from the package, so
//! an upgrade can change a file without changing its mtime. So after
//! `undochange` (which restores pacman's database and everything snapper
//! does see), every file of every package that changed is copied back from
//! the pre snapshot, and files only the new versions had are removed.

use crate::{Error, Exec, Machine};
use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

/// pacman's local database: package name to (version, files).
pub type Db = BTreeMap<String, (String, Vec<String>)>;

/// The value of a `%KEY%` section in a pacman database file.
fn section(text: &str, key: &str) -> Vec<String> {
    let head = format!("%{key}%");
    let mut out = Vec::new();
    let mut inside = false;
    for line in text.lines() {
        if inside {
            if line.is_empty() || (line.starts_with('%') && line.ends_with('%')) {
                break;
            }
            out.push(line.to_owned());
        } else if line == head {
            inside = true;
        }
    }
    out
}

/// Read `var/lib/pacman/local` under `root` (the live system or a snapshot).
///
/// # Errors
///
/// Fails when the database directory cannot be read.
pub fn read_db(root: &Path) -> Result<Db, Error> {
    let dir = root.join("var/lib/pacman/local");
    let mut db = Db::new();
    for e in std::fs::read_dir(&dir).map_err(crate::io_err(&dir))? {
        let Ok(e) = e else { continue };
        let desc = std::fs::read_to_string(e.path().join("desc")).unwrap_or_default();
        let (Some(name), Some(ver)) = (
            section(&desc, "NAME").into_iter().next(),
            section(&desc, "VERSION").into_iter().next(),
        ) else {
            continue;
        };
        let files = std::fs::read_to_string(e.path().join("files")).unwrap_or_default();
        db.insert(name, (ver, section(&files, "FILES")));
    }
    Ok(db)
}

/// Names of the packages installed, removed or changed in version between
/// two databases.
pub fn changed(pre: &Db, post: &Db) -> Vec<String> {
    let names: BTreeSet<&String> = pre.keys().chain(post.keys()).collect();
    names
        .into_iter()
        .filter(|n| pre.get(*n).map(|p| &p.0) != post.get(*n).map(|p| &p.0))
        .cloned()
        .collect()
}

/// What to do to the live system for the changed packages: paths (relative
/// to `/`) to copy back from the pre snapshot, and paths to delete because
/// only the new versions had them. Directories are left alone: copying one
/// would copy everything under it, and an empty leftover directory harms
/// nothing.
pub fn plan(pre_root: &Path, pre: &Db, post: &Db, names: &[String]) -> (Vec<String>, Vec<String>) {
    let mut restore = BTreeSet::new();
    let mut delete = BTreeSet::new();
    let is_dir = |rel: &str| {
        std::fs::symlink_metadata(pre_root.join(rel)).is_ok_and(|m| m.file_type().is_dir())
    };
    for n in names {
        let old: BTreeSet<&String> = pre.get(n).map(|p| p.1.iter().collect()).unwrap_or_default();
        let new: BTreeSet<&String> = post
            .get(n)
            .map(|p| p.1.iter().collect())
            .unwrap_or_default();
        for f in &old {
            let rel = f.trim_end_matches('/');
            if f.ends_with('/') || is_dir(rel) {
                continue;
            }
            if std::fs::symlink_metadata(pre_root.join(rel)).is_ok() {
                restore.insert(rel.to_owned());
            }
        }
        for f in new.difference(&old) {
            if !f.ends_with('/') {
                delete.insert(f.trim_end_matches('/').to_owned());
            }
        }
    }
    // A path another changed package still had before stays.
    let delete = delete.difference(&restore).cloned().collect();
    (restore.into_iter().collect(), delete)
}

/// The files of the packages in `names` (`pre`'s versions) that the pre
/// snapshot at `pre_root` does not hold because they were in a subvolume
/// nested in the root: where that subvolume was, the snapshot has only
/// btrfs's empty stand-in (`stand_in`). [`plan`] cannot put them back. A
/// listed file that is simply gone (deleted by hand) is not one of them:
/// the directory it was in is there.
pub fn out_of_snapshot(
    pre_root: &Path,
    pre: &Db,
    names: &[String],
    stand_in: impl Fn(&Path) -> bool,
) -> Vec<String> {
    let mut out = BTreeSet::new();
    for n in names {
        for f in pre.get(n).map(|p| p.1.as_slice()).unwrap_or_default() {
            if f.ends_with('/') || std::fs::symlink_metadata(pre_root.join(f)).is_ok() {
                continue;
            }
            let nearest = Path::new(f)
                .ancestors()
                .skip(1)
                .filter(|a| !a.as_os_str().is_empty())
                .map(|a| pre_root.join(a))
                .find(|a| std::fs::symlink_metadata(a).is_ok());
            if nearest.is_some_and(|a| stand_in(&a)) {
                out.insert(f.clone());
            }
        }
    }
    out.into_iter().collect()
}

/// The inode number of btrfs's stand-in for a nested subvolume in a
/// snapshot (`BTRFS_EMPTY_SUBVOL_DIR_OBJECTID`).
const STAND_IN_INO: u64 = 2;

/// Whether `path` is such a stand-in: an empty directory with that inode
/// number.
fn stand_in(path: &Path) -> bool {
    use std::os::unix::fs::MetadataExt;
    std::fs::symlink_metadata(path).is_ok_and(|md| md.is_dir() && md.ino() == STAND_IN_INO)
        && std::fs::read_dir(path).is_ok_and(|mut d| d.next().is_none())
}

/// The database after the update, saved by the undo before `snapper
/// undochange` puts the old one back (audit SY-3). It lives beside the
/// update journal, in the directory snapper's filter hides from every
/// comparison, so `undochange` leaves it alone. An undo cut off after
/// `undochange` reads the list of changed packages from here: by then the
/// live database, and any "(interrupted)" post snapshot taken of it, is
/// already the old one, and comparing it with the pre snapshot would find
/// nothing to put back.
pub const SAVED_POST_DB: &str = "/var/lib/simurvan/update/undo-post-db";

/// The saved database of the undo back to `pre`, if there is one. A file
/// saved for another pre snapshot (an undo that was never finished, then
/// a hand-made rollback) is not this undo's and is not read.
///
/// # Errors
///
/// Fails when the file is there but cannot be read: the undo must not
/// then go on as if nothing had been saved.
pub fn saved_post_db<E: Exec>(m: &Machine<E>, pre: u32) -> Result<Option<Db>, Error> {
    let p = m.path(SAVED_POST_DB);
    let text = match std::fs::read_to_string(&p) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(crate::io_err(&p)(e)),
    };
    let (head, body) = text.split_once('\n').unwrap_or((text.as_str(), ""));
    if head
        .strip_prefix("pre=")
        .and_then(|n| n.trim().parse::<u32>().ok())
        != Some(pre)
    {
        return Ok(None);
    }
    serde_json::from_str(body).map(Some).map_err(|e| {
        Error::Invalid(format!(
            "{} is damaged ({e}); remove it and run `sudo simurvan update --recover` again",
            p.display()
        ))
    })
}

/// Save `db`, the database after the update being undone back to `pre`,
/// synced, before anything is undone.
///
/// # Errors
///
/// Fails when the file cannot be written.
pub fn save_post_db<E: Exec>(m: &Machine<E>, pre: u32, db: &Db) -> Result<(), Error> {
    let body = serde_json::to_string(db).map_err(|e| Error::Invalid(e.to_string()))?;
    crate::write_atomic(
        &m.path(SAVED_POST_DB),
        format!("pre={pre}\n{body}").as_bytes(),
    )
}

/// The undo is over: the saved database goes.
///
/// # Errors
///
/// Fails when the file is there and cannot be removed.
pub fn forget_post_db<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let p = m.path(SAVED_POST_DB);
    match std::fs::remove_file(&p) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(crate::io_err(&p)(e)),
    }
}

/// Files per `cp` call, well under the kernel's argument limit.
const CHUNK: usize = 400;

/// Restore the files of every package that changed between snapshot `pre`
/// and `post_db`, the database after the update (from the post snapshot,
/// or read from the live system before undoing when no post snapshot could
/// be taken). Returns how many paths were copied back and removed. Running
/// it again gives the same result.
///
/// # Errors
///
/// Fails when a database cannot be read, `cp` fails, or a file cannot be
/// removed; and, after putting back everything else, when the snapshot
/// does not hold a file of those packages because it was in a subvolume
/// nested in the root ([`out_of_snapshot`]): never skipped without a word.
pub fn restore<E: Exec>(m: &Machine<E>, pre: u32, post_db: &Db) -> Result<(usize, usize), Error> {
    restore_with(m, pre, post_db, stand_in)
}

fn restore_with<E: Exec>(
    m: &Machine<E>,
    pre: u32,
    post_db: &Db,
    stand_in: impl Fn(&Path) -> bool,
) -> Result<(usize, usize), Error> {
    let pre_root = m.path(&format!("/.snapshots/{pre}/snapshot"));
    let pre_db = read_db(&pre_root)?;
    let names = changed(&pre_db, post_db);
    let (copy, delete) = plan(&pre_root, &pre_db, post_db, &names);

    let src = pre_root.to_string_lossy().into_owned();
    let dest = m.root.to_string_lossy().into_owned();
    for chunk in copy.chunks(CHUNK) {
        // Reflinks make this a metadata copy on btrfs. --remove-destination
        // replaces a running program's file instead of writing into it
        // ("text file busy"). -a keeps owner, mode, times, xattrs (file
        // capabilities) and symlinks.
        let mut args: Vec<&str> = vec![
            "-C",
            &src,
            "cp",
            "-a",
            "--reflink=auto",
            "--remove-destination",
            "--parents",
            "-t",
            &dest,
            "--",
        ];
        args.extend(chunk.iter().map(String::as_str));
        m.exec.output("env", &args)?;
    }
    for rel in &delete {
        let p = m.root.join(rel);
        match std::fs::symlink_metadata(&p) {
            Ok(meta) if !meta.file_type().is_dir() => {
                std::fs::remove_file(&p).map_err(crate::io_err(&p))?;
            }
            _ => {}
        }
    }
    let lost = out_of_snapshot(&pre_root, &pre_db, &names, stand_in);
    if !lost.is_empty() {
        return Err(Error::Invalid(format!(
            "snapshot {pre} does not hold {} file(s) of the packages being put back (/{}{}): they were inside app data's own subvolume, which no snapshot holds (ADR 0260). The package database is back at snapshot {pre}'s versions while those files are not; reinstall those packages (`sudo pacman -S` with their names) to make them whole",
            lost.len(),
            lost.iter()
                .take(5)
                .map(String::as_str)
                .collect::<Vec<_>>()
                .join(", /"),
            if lost.len() > 5 { ", …" } else { "" }
        )));
    }
    Ok((copy.len(), delete.len()))
}

#[cfg(test)]
pub(crate) mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;

    /// Write a package into a fake pacman database under `root`.
    pub fn add_pkg(root: &Path, name: &str, ver: &str, files: &[&str]) {
        let d = root.join(format!("var/lib/pacman/local/{name}-{ver}"));
        assert!(std::fs::create_dir_all(&d).is_ok());
        let desc = format!("%NAME%\n{name}\n\n%VERSION%\n{ver}\n\n%ARCH%\nany\n\n");
        let list = format!("%FILES%\n{}\n\n%BACKUP%\n", files.join("\n"));
        assert!(std::fs::write(d.join("desc"), desc).is_ok());
        assert!(std::fs::write(d.join("files"), list).is_ok());
    }

    fn file(root: &Path, rel: &str, s: &str) {
        let p = root.join(rel);
        assert!(std::fs::create_dir_all(p.parent().unwrap_or(root)).is_ok());
        assert!(std::fs::write(p, s).is_ok());
    }

    #[test]
    fn reads_versions_and_files() {
        let t = tempfile::tempdir().expect("temp dir");
        add_pkg(t.path(), "qs", "2-1", &["usr/", "usr/bin/", "usr/bin/qs"]);
        assert!(
            std::fs::create_dir_all(t.path().join("var/lib/pacman/local/ALPM_DB_VERSION_dir"))
                .is_ok()
        );
        let db = read_db(t.path()).unwrap_or_default();
        assert_eq!(db.len(), 1);
        assert_eq!(db["qs"].0, "2-1");
        assert_eq!(db["qs"].1, ["usr/", "usr/bin/", "usr/bin/qs"]);
    }

    #[test]
    fn plans_copies_and_deletions_for_changed_packages_only() {
        let t = tempfile::tempdir().expect("temp dir");
        let pre_root = t.path().join("pre");
        let post_root = t.path().join("post");
        add_pkg(
            &pre_root,
            "qs",
            "2-1",
            &["usr/", "usr/bin/", "usr/bin/qs", "usr/lib/old.so"],
        );
        add_pkg(&pre_root, "same", "1-1", &["usr/bin/same"]);
        add_pkg(&pre_root, "gone", "1-1", &["usr/bin/gone"]);
        add_pkg(
            &post_root,
            "qs",
            "3-1",
            &["usr/", "usr/bin/", "usr/bin/qs", "usr/lib/new.so"],
        );
        add_pkg(&post_root, "same", "1-1", &["usr/bin/same"]);
        add_pkg(&post_root, "fresh", "1-1", &["usr/bin/fresh"]);
        for f in [
            "usr/bin/qs",
            "usr/lib/old.so",
            "usr/bin/same",
            "usr/bin/gone",
        ] {
            file(&pre_root, f, "old");
        }
        let pre = read_db(&pre_root).unwrap_or_default();
        let post = read_db(&post_root).unwrap_or_default();
        let names = changed(&pre, &post);
        assert_eq!(names, ["fresh", "gone", "qs"]);
        let (copy, delete) = plan(&pre_root, &pre, &post, &names);
        assert_eq!(copy, ["usr/bin/gone", "usr/bin/qs", "usr/lib/old.so"]);
        assert_eq!(delete, ["usr/bin/fresh", "usr/lib/new.so"]);
    }

    #[test]
    fn files_a_snapshot_lacks_behind_a_stand_in_are_named() {
        let t = tempfile::tempdir().expect("temp dir");
        let pre_root = t.path().join("pre");
        add_pkg(
            &pre_root,
            "shipped",
            "1-1",
            &[
                "var/lib/shipped/",
                "var/lib/shipped/defaults.conf",
                "var/lib/shipped/sub/more.conf",
                "etc/shipped.conf",
            ],
        );
        // The subvolume's stand-in; /etc/shipped.conf deleted by hand.
        assert!(std::fs::create_dir_all(pre_root.join("var/lib/shipped")).is_ok());
        assert!(std::fs::create_dir_all(pre_root.join("etc")).is_ok());
        let pre = read_db(&pre_root).unwrap_or_default();
        let stand_in = |p: &Path| p.ends_with("var/lib/shipped");
        assert_eq!(
            out_of_snapshot(&pre_root, &pre, &["shipped".into()], stand_in),
            [
                "var/lib/shipped/defaults.conf",
                "var/lib/shipped/sub/more.conf"
            ]
        );
        assert_eq!(
            out_of_snapshot(&pre_root, &pre, &["shipped".into()], |_| false),
            Vec::<String>::new()
        );
        assert!(!super::stand_in(&pre_root.join("var/lib/shipped")));
    }

    #[test]
    fn a_restore_fails_loudly_after_putting_back_what_it_can() {
        let t = tempfile::tempdir().expect("temp dir");
        let live = t.path().join("live");
        let pre_root = live.join(".snapshots/5/snapshot");
        for (root, ver) in [(&pre_root, "1-1"), (&live, "2-1")] {
            add_pkg(
                root,
                "shipped",
                ver,
                &[
                    "usr/bin/shipped",
                    "var/lib/shipped/",
                    "var/lib/shipped/defaults.conf",
                ],
            );
        }
        file(&pre_root, "usr/bin/shipped", "1");
        assert!(std::fs::create_dir_all(pre_root.join("var/lib/shipped")).is_ok());
        let post = read_db(&live).unwrap_or_default();
        let m = Machine {
            root: live.clone(),
            exec: crate::fake::Script::default().any_out("env -C", ""),
            arch: crate::Arch::X86_64,
        };
        let got = restore_with(&m, 5, &post, |p: &Path| p.ends_with("var/lib/shipped"));
        assert!(m.exec.done(), "the rest was put back first");
        assert!(
            matches!(&got, Err(Error::Invalid(e)) if e.contains("/var/lib/shipped/defaults.conf") && e.contains("ADR 0260")),
            "{got:?}"
        );
    }
}
