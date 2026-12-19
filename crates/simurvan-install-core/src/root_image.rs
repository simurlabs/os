//! The new system as one block image (ADR 0087, S1 of ADR 0086): the root
//! file system an install will write to the disk as it is, instead of
//! unpacking an archive file by file and compressing it again.
//!
//! `iso/make-image.sh` lays the built system out as the install's btrfs
//! does ([`crate::plan::SUBVOLUMES`]: `@` the root, `@home`, `@snapshots`,
//! `@log`, `@pkg`, each mount point an empty directory in `@`), then
//! `mkfs.btrfs --rootdir` writes it to one file, its data already
//! compressed (zstd at [`level`]). This module decides everything that
//! command is given, so the image is the same file every time it is built
//! from the same packages:
//!
//! * the time ([`epoch`]): the newest build date of the image's packages,
//!   never the clock. mkfs.btrfs (7.3 or later) takes it as
//!   `SOURCE_DATE_EPOCH`: no file is newer, so every package's file keeps
//!   its own time (`pacman -Qkk` reads it) and what the build made itself
//!   (hooks, caches) takes this one.
//! * the file system's UUIDs ([`uuid`], [`device_uuid`]): from the package
//!   set and that time, never random; `DETERMINISTIC_SEED=1` derives the
//!   rest from them and walks the tree sorted. Every install gives its
//!   copy a UUID of its own (ADR 0087 decision 4).
//! * what mkfs.btrfs 7.3 still takes from the clock and from random UUIDs
//!   (the subvolumes `--subvol` makes: their UUIDs and times), through
//!   `iso/reproducible/mkfs-seed.c` with [`SEED_ENV`] and the same time.
//!
//! The label is [`FS_LABEL`], the one step 4 gives the file system it makes
//! today, so either way the disk looks the same.
//!
//! Its block groups are all `single` ([`PROFILE`], ADR 0090): mkfs.btrfs
//! 7.3 would make metadata `DUP` in 256 MiB chunks, two copies each, most
//! of them empty on the medium. The image is read once, by the install;
//! step 7 makes the installed file system's metadata `DUP` again
//! ([`crate::block_image::after_write`]), as step 4's own mkfs.btrfs does.

use crate::plan::SUBVOLUMES;
use sha2::{Digest, Sha256};
use std::fmt::Write as _;
use std::path::Path;

/// The btrfs label of the new system's root file system, made by step 4
/// or written as this image.
pub const FS_LABEL: &str = "simurvan";

/// Where the image's own pacman database is, relative to the staged tree.
pub const LOCAL_DB: &str = "@/var/lib/pacman/local";

/// The variable `iso/reproducible/mkfs-seed.c` seeds its UUIDs from.
pub const SEED_ENV: &str = "SIMURVAN_MKFS_SEED";

/// The highest zstd level btrfs writes (mkfs.btrfs clamps above it).
pub const ZSTD_MAX: u8 = 15;

/// The image's block group profile, for data and metadata alike (and so
/// for its system chunks): one copy, chunks of 8 MiB (ADR 0090).
pub const PROFILE: &str = "single";

/// The zstd level the image is written with, by the ISO's compression
/// profile (ADR 0037): `release` the smallest btrfs writes, `fast` a pull
/// request's quicker one, 6 as its archives (ADR 0090: about 5 % less data
/// than 3 for twice the time; 15 takes twelve times as long as 3 for 11 %
/// less). Reading is as fast either way: zstd's decoder does not depend on
/// the level, and the install does not decompress the image at all (the
/// file system reads it as it boots).
#[must_use]
pub fn level(profile: &str) -> Option<u8> {
    match profile {
        "release" => Some(ZSTD_MAX),
        "fast" => Some(6),
        _ => None,
    }
}

/// The value of `%BUILDDATE%` in one pacman `desc` file.
fn build_date(desc: &str) -> Option<i64> {
    let mut lines = desc.lines();
    while let Some(l) = lines.next() {
        if l == "%BUILDDATE%" {
            return lines.next()?.trim().parse().ok();
        }
    }
    None
}

/// The image's time: the newest `%BUILDDATE%` of the packages in `db` (a
/// pacman local database, one directory per package). An entry without
/// one, or no package at all, is refused: the time would then come from
/// somewhere else, and the image would differ from build to build.
///
/// # Errors
///
/// `db` unreadable, a package without a build date, or no package.
pub fn epoch(db: &Path) -> Result<i64, String> {
    let mut newest: Option<i64> = None;
    let entries = std::fs::read_dir(db).map_err(|e| format!("{}: {e}", db.display()))?;
    for entry in entries {
        let entry = entry.map_err(|e| format!("{}: {e}", db.display()))?;
        if !entry.file_type().is_ok_and(|t| t.is_dir()) {
            continue;
        }
        let desc = entry.path().join("desc");
        let text =
            std::fs::read_to_string(&desc).map_err(|e| format!("{}: {e}", desc.display()))?;
        let date = build_date(&text)
            .filter(|d| *d > 0)
            .ok_or_else(|| format!("{}: no %BUILDDATE%", desc.display()))?;
        newest = Some(newest.map_or(date, |n| n.max(date)));
    }
    newest.ok_or_else(|| format!("{}: no packages", db.display()))
}

/// The packages in `db`, `name-version-release` as pacman names their
/// directories, sorted bytewise.
///
/// # Errors
///
/// `db` unreadable.
pub fn packages(db: &Path) -> Result<Vec<String>, String> {
    let mut out = Vec::new();
    for entry in std::fs::read_dir(db).map_err(|e| format!("{}: {e}", db.display()))? {
        let entry = entry.map_err(|e| format!("{}: {e}", db.display()))?;
        if entry.file_type().is_ok_and(|t| t.is_dir()) {
            out.push(entry.file_name().to_string_lossy().into_owned());
        }
    }
    out.sort_unstable();
    Ok(out)
}

/// A name-based UUID (RFC 9562 version 8: SHA-256 of `name`, the variant
/// and version bits set), written as text.
fn name_uuid(name: &str) -> String {
    let h = Sha256::digest(name.as_bytes());
    let mut b = [0u8; 16];
    b.copy_from_slice(&h[..16]);
    b[6] = (b[6] & 0x0f) | 0x80;
    b[8] = (b[8] & 0x3f) | 0x80;
    let x = b.iter().fold(String::with_capacity(32), |mut s, v| {
        let _ = write!(s, "{v:02x}");
        s
    });
    format!(
        "{}-{}-{}-{}-{}",
        &x[0..8],
        &x[8..12],
        &x[12..16],
        &x[16..20],
        &x[20..32]
    )
}

/// The image's file system UUID: from its packages and its time, so the
/// same packages give the same image and any other set another UUID.
#[must_use]
pub fn uuid(packages: &[String], epoch: i64) -> String {
    let mut name = format!("simurvan root image\n{epoch}\n");
    for p in packages {
        name.push_str(p);
        name.push('\n');
    }
    name_uuid(&name)
}

/// The image's device UUID (btrfs's sub-UUID of its one device), from its
/// file system UUID.
#[must_use]
pub fn device_uuid(fs_uuid: &str) -> String {
    name_uuid(&format!("simurvan root image device\n{fs_uuid}\n"))
}

/// What `mkfs.btrfs` is run with, and in which environment, to write the
/// staged tree `stage` to `out`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Mkfs {
    pub env: Vec<(String, String)>,
    pub args: Vec<String>,
}

/// The whole `mkfs.btrfs` call for the staged tree at `stage` (its pacman
/// database at [`LOCAL_DB`]) into `out`, at zstd `level`.
///
/// # Errors
///
/// A level btrfs does not write, or [`epoch`]'s and [`packages`]'s.
pub fn mkfs(stage: &Path, out: &str, level: u8) -> Result<Mkfs, String> {
    if level == 0 || level > ZSTD_MAX {
        return Err(format!("zstd level {level}: btrfs writes 1 to {ZSTD_MAX}"));
    }
    let db = stage.join(LOCAL_DB);
    let epoch = epoch(&db)?;
    let fs = uuid(&packages(&db)?, epoch);
    let mut args: Vec<String> = [
        "--force",
        "--quiet",
        "--label",
        FS_LABEL,
        "--uuid",
        &fs,
        "--device-uuid",
        &device_uuid(&fs),
        "--rootdir",
        &stage.to_string_lossy(),
        "--metadata",
        PROFILE,
        "--data",
        PROFILE,
        "--compress",
        &format!("zstd:{level}"),
        "--shrink",
    ]
    .iter()
    .map(|s| (*s).to_owned())
    .collect();
    for (sv, _) in SUBVOLUMES {
        args.push("--subvol".into());
        args.push(format!("rw:{sv}"));
    }
    args.push(out.to_owned());
    Ok(Mkfs {
        env: vec![
            ("SOURCE_DATE_EPOCH".into(), epoch.to_string()),
            ("DETERMINISTIC_SEED".into(), "1".into()),
            (SEED_ENV.into(), fs),
        ],
        args,
    })
}

impl Mkfs {
    /// One line each, for `iso/root-image.sh`: `env NAME=VALUE`, then
    /// `arg VALUE` in order.
    ///
    /// # Errors
    ///
    /// A value with a newline, which the shell would read as two lines.
    pub fn render(&self) -> Result<String, String> {
        let mut out = String::new();
        for (k, v) in &self.env {
            if v.contains('\n') {
                return Err(format!("{k} has a newline"));
            }
            let _ = writeln!(out, "env {k}={v}");
        }
        for a in &self.args {
            if a.contains('\n') {
                return Err(format!("argument {a:?} has a newline"));
            }
            let _ = writeln!(out, "arg {a}");
        }
        Ok(out)
    }
}

/// The subvolumes as `iso/root-image.sh` lays the tree out: one line each,
/// `NAME MOUNTPOINT`, the root first.
#[must_use]
pub fn layout() -> String {
    SUBVOLUMES.iter().fold(String::new(), |mut s, (sv, at)| {
        let _ = writeln!(s, "{sv} {at}");
        s
    })
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;

    fn db(dir: &Path, pkgs: &[(&str, &str)]) -> std::path::PathBuf {
        let db = dir.join(LOCAL_DB);
        for (name, desc) in pkgs {
            std::fs::create_dir_all(db.join(name)).expect("fixture");
            std::fs::write(db.join(name).join("desc"), desc).expect("fixture");
        }
        db
    }

    fn desc(date: i64) -> String {
        format!("%NAME%\nx\n\n%BUILDDATE%\n{date}\n\n%INSTALLDATE%\n1999999999\n")
    }

    #[test]
    fn the_time_is_the_newest_build_date_never_the_install_date() {
        let t = tempfile::tempdir().expect("fixture");
        let d = db(
            t.path(),
            &[
                ("a-1-1", &desc(1_700_000_000)),
                ("b-2-1", &desc(1_765_000_000)),
            ],
        );
        assert_eq!(epoch(&d), Ok(1_765_000_000));
    }

    #[test]
    fn a_package_without_a_build_date_is_refused() {
        let t = tempfile::tempdir().expect("fixture");
        let d = db(
            t.path(),
            &[("a-1-1", &desc(1_700_000_000)), ("b-2-1", "%NAME%\nb\n")],
        );
        let e = epoch(&d).expect_err("refused");
        assert!(e.contains("b-2-1") && e.contains("%BUILDDATE%"), "{e}");
    }

    #[test]
    fn no_packages_is_refused() {
        let t = tempfile::tempdir().expect("fixture");
        std::fs::create_dir_all(t.path().join(LOCAL_DB)).expect("fixture");
        assert!(
            epoch(&t.path().join(LOCAL_DB))
                .expect_err("refused")
                .contains("no packages")
        );
        assert!(epoch(&t.path().join("nowhere")).is_err());
    }

    #[test]
    fn the_uuid_follows_the_packages_and_the_time_only() {
        let a = vec!["a-1-1".to_owned(), "b-2-1".to_owned()];
        let u = uuid(&a, 5);
        assert_eq!(u, uuid(&a, 5));
        assert_ne!(u, uuid(&a, 6));
        assert_ne!(u, uuid(&["a-1-1".to_owned(), "b-2-2".to_owned()], 5));
        // Text form, version 8, RFC variant.
        assert_eq!(u.len(), 36);
        assert_eq!(u.as_bytes()[14], b'8');
        assert!(matches!(u.as_bytes()[19], b'8' | b'9' | b'a' | b'b'), "{u}");
        let d = device_uuid(&u);
        assert_ne!(d, u);
        assert_eq!(d, device_uuid(&u));
    }

    #[test]
    fn the_levels_by_profile() {
        assert_eq!(level("release"), Some(15));
        assert_eq!(level("fast"), Some(6));
        assert_eq!(level("small"), None);
    }

    #[test]
    fn mkfs_lays_out_every_subvolume_the_install_mounts() {
        let t = tempfile::tempdir().expect("fixture");
        db(t.path(), &[("a-1-1", &desc(1_765_000_000))]);
        let m = mkfs(t.path(), "/w/root.btrfs", 15).expect("fixture");
        let fs = uuid(&["a-1-1".to_owned()], 1_765_000_000);
        assert_eq!(
            m.env,
            vec![
                ("SOURCE_DATE_EPOCH".to_owned(), "1765000000".to_owned()),
                ("DETERMINISTIC_SEED".to_owned(), "1".to_owned()),
                (SEED_ENV.to_owned(), fs.clone()),
            ]
        );
        let a = m.args.join(" ");
        assert!(
            a.contains(&format!(
                "--label {FS_LABEL} --uuid {fs} --device-uuid {}",
                device_uuid(&fs)
            )),
            "{a}"
        );
        assert!(a.contains("--compress zstd:15 --shrink"), "{a}");
        // ADR 0090: one copy of everything, no DUP chunk on the medium.
        assert!(
            a.contains("--metadata single --data single --compress"),
            "{a}"
        );
        assert!(!a.to_lowercase().contains("dup"), "{a}");
        for (sv, _) in SUBVOLUMES {
            assert!(
                a.contains(&format!("--subvol rw:{sv} "))
                    || a.contains(&format!("--subvol rw:{sv} /w")),
                "{sv}: {a}"
            );
        }
        // No subvolume is the default: the install mounts each by name.
        assert!(!a.contains("default"), "{a}");
        assert_eq!(m.args.last().map(String::as_str), Some("/w/root.btrfs"));
        assert!(mkfs(t.path(), "/w/x", 0).is_err());
        assert!(mkfs(t.path(), "/w/x", 16).is_err());
    }

    #[test]
    fn render_is_one_line_each_and_refuses_a_newline() {
        let m = Mkfs {
            env: vec![("A".into(), "1".into())],
            args: vec!["--x".into(), "/a b".into()],
        };
        assert_eq!(m.render().expect("fixture"), "env A=1\narg --x\narg /a b\n");
        let bad = Mkfs {
            env: vec![],
            args: vec!["a\nb".into()],
        };
        assert!(bad.render().is_err());
    }

    #[test]
    fn the_layout_is_the_installs_root_first() {
        let l = layout();
        assert!(l.starts_with("@ /\n"), "{l}");
        assert_eq!(l.lines().count(), SUBVOLUMES.len());
        for (sv, at) in SUBVOLUMES {
            assert!(l.contains(&format!("{sv} {at}\n")));
        }
    }
}
