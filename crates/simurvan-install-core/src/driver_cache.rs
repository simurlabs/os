//! The driver cache on the ISO (ADR 0045, ADR 0042 H2c).
//!
//! An install from the system image (ADR 0027) downloads nothing, so before
//! this cache a row of the hardware table whose packages the image lacks
//! waited. `iso/driver-cache.sh` puts the packages the table names on the
//! medium, under [`DIR`], with every dependency the image lacks: Arch's own
//! package files from the snapshot, each beside its packager's signature
//! (`.sig`), and [`INDEX`], which says which files each table package needs.
//! The files the build leaves out (NVIDIA's user space and modules, Marvell's
//! Wi-Fi firmware: too large for GitHub's 2 GiB limit on one release file,
//! `iso/driver-cache.conf`) are not here; nor anything `lib32-`.
//!
//! Signed twice: every file is in the medium's manifest, whose signature
//! is checked again before the cache is read ([`open_at`]), and each file
//! is checked against it as it is copied ([`Cache::copy`]); pacman then
//! installs them with `LocalFileSigLevel = Required` ([`PACMAN_CONF`]), so
//! each package's own signature is checked against Arch's keyring as well.

use crate::medium::{self, Manifest};
use sha2::{Digest, Sha256};
use simurvan_system::{Exec, Machine};
use std::collections::{BTreeMap, BTreeSet};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};

/// Where the cache is on the medium.
pub const DIR: &str = "simurvan/drivers";
/// The cache's index (format [`FORMAT`]).
pub const INDEX: &str = "index.txt";
/// [`INDEX`]'s format.
pub const FORMAT: u32 = 1;
/// The pacman configuration the install's `pacman -U` reads, inside the
/// new system: no repository at all (every file it needs is given), and a
/// package without a valid signature refused.
pub const PACMAN_CONF: &str = "# simurvan-installer: the driver cache (ADR 0045); removed after use.\n\
     [options]\n\
     Architecture = auto\n\
     SigLevel = Required DatabaseOptional\n\
     LocalFileSigLevel = Required\n";
/// Where [`PACMAN_CONF`] is written in the new system, for the one command.
pub const CONF_PATH: &str = "/var/tmp/simurvan-drivers.conf";
/// The new system's own package cache (ADR 0019): the files go there.
pub const PKG_DIR: &str = "/var/cache/pacman/pkg";

/// `iso/driver-cache.conf`: what the build leaves out, and the room the
/// ISO must keep.
pub const CONF: &str = include_str!("../../../iso/driver-cache.conf");

/// A `KEY=value` of [`CONF`] (quotes taken off).
fn conf_value(key: &str) -> Option<&'static str> {
    CONF.lines()
        .filter_map(|l| l.split_once('='))
        .find(|(k, _)| k.trim() == key)
        .map(|(_, v)| v.trim().trim_matches('"'))
}

/// The packages of the hardware table the cache leaves out (`LEAVE_OUT`):
/// the first boot with a network installs them.
#[must_use]
pub fn leave_out() -> Vec<String> {
    conf_value("LEAVE_OUT")
        .unwrap_or_default()
        .split_whitespace()
        .map(str::to_owned)
        .collect()
}

/// [`INDEX`]: the cache's files and what each table package needs.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Index {
    /// The Arch snapshot the files are from (`2026/11/29`).
    pub snapshot: String,
    /// Package name to its file (`NAME-VER-REL-ARCH.pkg.tar.zst`).
    pub files: BTreeMap<String, String>,
    /// A package of the table to the packages it brings that the image
    /// lacks, itself included: what `pacman -U` needs beside the image.
    pub needs: BTreeMap<String, Vec<String>>,
}

/// A package name pacman accepts.
fn name_ok(n: &str) -> bool {
    !n.is_empty()
        && !n.starts_with(['-', '.'])
        && n.chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || "@._+-".contains(c))
}

/// A package file the cache may carry: a plain name, zstd, not `lib32-`.
fn file_ok(f: &str) -> bool {
    !f.contains('/')
        && !f.starts_with(['.', '-'])
        && f.ends_with(".pkg.tar.zst")
        && !f.starts_with("lib32-")
        && f.chars().all(|c| c.is_ascii_graphic() && c != '\\')
}

impl Index {
    /// Lines of `format N`, `snapshot D`, `package NAME FILE` and `needs
    /// NAME NAME…`; `#` comments and blank lines are skipped.
    ///
    /// # Errors
    ///
    /// Names the first line that is not acceptable, or a `needs` that names
    /// a package the cache has no file for.
    pub fn parse(text: &str) -> Result<Self, String> {
        let mut ix = Self::default();
        let mut format = None;
        for (n, line) in text.lines().enumerate() {
            let at = |why: &str| format!("{INDEX} line {}: {why}", n + 1);
            let line = line.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let mut w = line.split_whitespace();
            match (w.next(), w.next()) {
                (Some("format"), Some(v)) => {
                    format = Some(v.parse::<u32>().map_err(|_| at("bad format"))?);
                }
                (Some("snapshot"), Some(d)) => d.clone_into(&mut ix.snapshot),
                (Some("package"), Some(name)) => {
                    let file = w.next().ok_or_else(|| at("a package without a file"))?;
                    if !name_ok(name) || name.starts_with("lib32-") || !file_ok(file) {
                        return Err(at(&format!("not a package the cache may carry: {line}")));
                    }
                    if !file.starts_with(&format!("{name}-")) {
                        return Err(at(&format!("{file} is not a file of {name}")));
                    }
                    if ix.files.insert(name.to_owned(), file.to_owned()).is_some() {
                        return Err(at(&format!("{name} twice")));
                    }
                }
                (Some("needs"), Some(top)) => {
                    let list: Vec<String> = w.map(str::to_owned).collect();
                    if !name_ok(top) || !list.iter().any(|x| x == top) {
                        return Err(at(&format!("{top} must need itself")));
                    }
                    if ix.needs.insert(top.to_owned(), list).is_some() {
                        return Err(at(&format!("needs {top} twice")));
                    }
                }
                _ => return Err(at(&format!("not understood: {line}"))),
            }
        }
        match format {
            Some(FORMAT) => {}
            Some(f) => return Err(format!("{INDEX} is format {f}, not {FORMAT}")),
            None => return Err(format!("{INDEX} has no format line")),
        }
        if ix.snapshot.is_empty() {
            return Err(format!("{INDEX} names no snapshot"));
        }
        for (top, list) in &ix.needs {
            if let Some(x) = list.iter().find(|x| !ix.files.contains_key(*x)) {
                return Err(format!(
                    "{INDEX}: {top} needs {x}, which the cache has no file for"
                ));
            }
        }
        Ok(ix)
    }

    /// The index as [`Index::parse`] reads it (the build writes the same).
    #[must_use]
    pub fn render(&self) -> String {
        use std::fmt::Write as _;
        let mut s = format!(
            "# Simurvan driver cache (ADR 0045)\nformat {FORMAT}\nsnapshot {}\n",
            self.snapshot
        );
        for (n, f) in &self.files {
            let _ = writeln!(s, "package {n} {f}");
        }
        for (top, list) in &self.needs {
            let _ = writeln!(s, "needs {top} {}", list.join(" "));
        }
        s
    }

    /// The files `pkgs` need beside the image: `(name, file)`, each once,
    /// by name. `Err`: the packages of `pkgs` the cache does not carry.
    ///
    /// # Errors
    ///
    /// The packages the cache lacks.
    pub fn files_for(&self, pkgs: &[String]) -> Result<Vec<(String, String)>, Vec<String>> {
        let lacking: Vec<String> = pkgs
            .iter()
            .filter(|p| !self.needs.contains_key(*p))
            .cloned()
            .collect();
        if !lacking.is_empty() {
            return Err(lacking);
        }
        let names: BTreeSet<&String> = pkgs
            .iter()
            .filter_map(|p| self.needs.get(p))
            .flatten()
            .collect();
        Ok(names
            .into_iter()
            .filter_map(|n| self.files.get(n).map(|f| (n.clone(), f.clone())))
            .collect())
    }
}

impl Index {
    /// What a medium's cache holds, held to the table it was built from
    /// (release step R1: the ISO E2E says it, `simurvan-installer
    /// --driver-cache`): `table` is the table's packages for the machine's
    /// architecture, `leave_out` [`leave_out`]. One line on success.
    ///
    /// # Errors
    ///
    /// A cache with nothing in it; one that carries a package the table
    /// does not give, or one [`leave_out`] leaves out; one that names a
    /// file twice for two packages.
    pub fn audit(&self, table: &[String], leave_out: &[String]) -> Result<String, String> {
        if self.needs.is_empty() || self.files.is_empty() {
            return Err(format!(
                "{DIR} is empty: an offline install would get no driver"
            ));
        }
        if let Some(p) = self.needs.keys().find(|p| !table.contains(p)) {
            return Err(format!(
                "{DIR} carries {p}, which no row of the table gives"
            ));
        }
        if let Some(p) = self
            .files
            .keys()
            .chain(self.needs.keys())
            .find(|p| leave_out.contains(p))
        {
            return Err(format!(
                "{DIR} carries {p}, which iso/driver-cache.conf leaves out"
            ));
        }
        let mut seen = BTreeSet::new();
        if let Some(f) = self.files.values().find(|f| !seen.insert(*f)) {
            return Err(format!("{DIR} names {f} for two packages"));
        }
        let waiting: Vec<&String> = table.iter().filter(|p| leave_out.contains(p)).collect();
        Ok(format!(
            "{} of the table's packages in {} files, snapshot {}; for the first boot with a network: {}",
            self.needs.len(),
            self.files.len(),
            self.snapshot,
            waiting
                .iter()
                .map(|s| s.as_str())
                .collect::<Vec<_>>()
                .join(" ")
        ))
    }
}

/// The cache on a medium, its index checked against the signed manifest.
#[derive(Debug, Clone)]
pub struct Cache {
    /// [`DIR`] on the medium, as seen from the live system.
    pub dir: PathBuf,
    pub index: Index,
    manifest: Manifest,
}

/// The cache on the medium mounted at `root`. `Ok(None)`: this medium has
/// none (an ISO built without the image, or before ADR 0045).
///
/// # Errors
///
/// A cache that is there but cannot be trusted: the manifest's signature,
/// or an index that is not as built. The install then leaves its rows for
/// the first boot; it never fails for it.
pub fn open_at<E: Exec>(m: &Machine<E>, root: &Path) -> Result<Option<Cache>, String> {
    let dir = root.join(DIR);
    if !dir.join(INDEX).is_file() {
        return Ok(None);
    }
    let manifest = root.join(medium::MANIFEST);
    medium::verify_signature(
        m,
        &m.path(medium::KEYRING),
        &manifest,
        &root.join(medium::SIGNATURE),
    )
    .map_err(|e| format!("{}: {e}", medium::MANIFEST))?;
    let text =
        std::fs::read_to_string(&manifest).map_err(|e| format!("{}: {e}", medium::MANIFEST))?;
    let manifest = Manifest::parse(m.arch, &text)?;
    let rel = format!("{DIR}/{INDEX}");
    let bytes = std::fs::read(dir.join(INDEX)).map_err(|e| format!("{rel}: {e}"))?;
    let want = manifest
        .entries
        .iter()
        .find(|e| e.path == rel)
        .ok_or_else(|| format!("{rel} is not in the medium's manifest"))?;
    if <[u8; 32]>::from(Sha256::digest(&bytes)) != want.sha256 {
        return Err(format!("{rel} is not as built (its SHA-256 differs)"));
    }
    let index = Index::parse(&String::from_utf8_lossy(&bytes))?;
    Ok(Some(Cache {
        dir,
        index,
        manifest,
    }))
}

/// The index of the medium at `root`, not checked: what the installer's
/// *This computer* screen shows before the install, which checks it.
#[must_use]
pub fn peek(root: &Path) -> Option<Index> {
    Index::parse(&std::fs::read_to_string(root.join(DIR).join(INDEX)).ok()?).ok()
}

impl Cache {
    /// Copy `files` and the signature beside each into `to`, each checked
    /// against the medium's manifest as it is written; a file not as built
    /// is removed and nothing after it is copied.
    ///
    /// # Errors
    ///
    /// The first file missing, not in the manifest, or not as built.
    pub fn copy(&self, files: &[String], to: &Path) -> Result<u64, String> {
        std::fs::create_dir_all(to).map_err(|e| format!("{}: {e}", to.display()))?;
        let mut bytes = 0;
        for f in files {
            for name in [f.clone(), format!("{f}.sig")] {
                let rel = format!("{DIR}/{name}");
                let want = self
                    .manifest
                    .entries
                    .iter()
                    .find(|e| e.path == rel)
                    .ok_or_else(|| format!("{rel} is not in the medium's manifest"))?;
                let dest = to.join(&name);
                match copy_checked(&self.dir.join(&name), &dest, &want.sha256) {
                    Ok(n) => bytes += n,
                    Err(e) => {
                        let _ = std::fs::remove_file(&dest);
                        return Err(format!("{rel}: {e}"));
                    }
                }
            }
        }
        Ok(bytes)
    }
}

/// Copy `from` to `to`, hashing as it goes; `Err` when the SHA-256 is not
/// `want`.
fn copy_checked(from: &Path, to: &Path, want: &[u8; 32]) -> Result<u64, String> {
    let mut src = std::fs::File::open(from).map_err(|e| e.to_string())?;
    let mut dst = std::fs::File::create(to).map_err(|e| e.to_string())?;
    let mut h = Sha256::new();
    let mut buf = vec![0u8; 1 << 20];
    let mut n = 0u64;
    loop {
        let r = src.read(&mut buf).map_err(|e| e.to_string())?;
        if r == 0 {
            break;
        }
        let chunk = buf.get(..r).unwrap_or_default();
        h.update(chunk);
        dst.write_all(chunk).map_err(|e| e.to_string())?;
        n += r as u64;
    }
    if <[u8; 32]>::from(h.finalize()) == *want {
        Ok(n)
    } else {
        Err("not as built (its SHA-256 differs from the manifest's)".into())
    }
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;

    const INDEX_TEXT: &str = "# Simurvan driver cache (ADR 0045)\nformat 1\nsnapshot 2026/11/29\n\
        package intel-gmmlib intel-gmmlib-22.8.2-1-x86_64.pkg.tar.zst\n\
        package intel-media-driver intel-media-driver-25.4.6-1-x86_64.pkg.tar.zst\n\
        package thermald thermald-2.5.10-1-x86_64.pkg.tar.zst\n\
        needs intel-media-driver intel-gmmlib intel-media-driver\n\
        needs thermald thermald\n";

    fn ix() -> Index {
        Index::parse(INDEX_TEXT).unwrap_or_default()
    }

    fn names(v: &[&str]) -> Vec<String> {
        v.iter().map(|s| (*s).to_owned()).collect()
    }

    #[test]
    fn a_built_cache_passes_its_audit_and_says_what_waits() {
        let table = names(&["intel-media-driver", "nvidia-open", "thermald"]);
        let out = ix().audit(&table, &names(&["nvidia-open"]));
        assert_eq!(
            out,
            Ok(
                "2 of the table's packages in 3 files, snapshot 2026/11/29; \
                for the first boot with a network: nvidia-open"
                    .to_owned()
            )
        );
    }

    #[test]
    fn an_empty_cache_fails_its_audit() {
        let empty = Index::parse("format 1\nsnapshot 2026/11/29\n").unwrap_or_default();
        assert_eq!(empty.snapshot, "2026/11/29");
        let e = empty
            .audit(&names(&["thermald"]), &[])
            .err()
            .unwrap_or_default();
        assert!(e.contains("is empty"), "{e}");
    }

    #[test]
    fn a_cache_with_what_the_table_does_not_give_or_leaves_out_fails() {
        let e = ix()
            .audit(&names(&["intel-media-driver"]), &[])
            .err()
            .unwrap_or_default();
        assert!(e.contains("carries thermald, which no row"), "{e}");
        let table = names(&["intel-media-driver", "thermald"]);
        let e = ix()
            .audit(&table, &names(&["intel-gmmlib"]))
            .err()
            .unwrap_or_default();
        assert!(
            e.contains("carries intel-gmmlib, which iso/driver-cache.conf leaves out"),
            "{e}"
        );
    }

    #[test]
    fn the_real_leave_out_is_audited_against_the_real_table() {
        // What the ISO E2E runs, short of a medium: the embedded table and
        // iso/driver-cache.conf, with an index naming one package of each.
        let table = crate::hardware_plan::Table::embedded()
            .map(|t| t.arch_packages("x86_64"))
            .unwrap_or_default();
        let lo = leave_out();
        assert!(lo.iter().all(|p| table.contains(p)), "{lo:?}");
        let mut good = Index {
            snapshot: "2026/11/29".to_owned(),
            ..Index::default()
        };
        good.files.insert(
            "thermald".to_owned(),
            "thermald-1-1-x86_64.pkg.tar.zst".to_owned(),
        );
        good.needs
            .insert("thermald".to_owned(), names(&["thermald"]));
        assert!(good.audit(&table, &lo).is_ok());
        let mut bad = good.clone();
        bad.files.insert(
            "nvidia-utils".to_owned(),
            "nvidia-utils-1-1-x86_64.pkg.tar.zst".to_owned(),
        );
        bad.needs
            .insert("nvidia-utils".to_owned(), names(&["nvidia-utils"]));
        assert!(bad.audit(&table, &lo).is_err());
    }

    #[test]
    fn the_index_reads_and_renders_the_same() {
        let i = ix();
        assert_eq!(i.snapshot, "2026/11/29");
        assert_eq!(i.files.len(), 3);
        assert_eq!(i.render(), INDEX_TEXT);
    }

    #[test]
    fn a_package_brings_what_it_needs_once() {
        let i = ix();
        let pkgs = ["thermald".to_owned(), "intel-media-driver".to_owned()];
        let got = i.files_for(&pkgs).unwrap_or_default();
        let names: Vec<&str> = got.iter().map(|(n, _)| n.as_str()).collect();
        assert_eq!(names, ["intel-gmmlib", "intel-media-driver", "thermald"]);
        assert_eq!(
            i.files_for(&["nvidia-utils".to_owned(), "thermald".to_owned()]),
            Err(vec!["nvidia-utils".to_owned()])
        );
    }

    #[test]
    fn the_index_refuses_what_the_cache_may_not_carry() {
        for (bad, why) in [
            (
                "format 1\nsnapshot x\npackage lib32-mesa lib32-mesa-1-1-x86_64.pkg.tar.zst\n",
                "lib32",
            ),
            (
                "format 1\nsnapshot x\npackage a ../a-1-1-x86_64.pkg.tar.zst\n",
                "path",
            ),
            (
                "format 1\nsnapshot x\npackage a a-1-1-x86_64.pkg.tar.xz\n",
                "not zstd",
            ),
            (
                "format 1\nsnapshot x\npackage a b-1-1-x86_64.pkg.tar.zst\n",
                "another package's file",
            ),
            ("format 1\nsnapshot x\nneeds a b\n", "not itself"),
            ("format 1\nsnapshot x\nneeds a a\n", "no file"),
            ("format 2\nsnapshot x\n", "format"),
            ("snapshot x\n", "no format"),
            ("format 1\n", "no snapshot"),
            ("format 1\nsnapshot x\nwhat\n", "unknown"),
        ] {
            assert!(Index::parse(bad).is_err(), "{why}: {bad}");
        }
    }

    /// A medium at `root` with a cache, its manifest and a signature the
    /// script's gpgv accepts.
    fn medium(root: &Path, tamper: bool) -> Machine<crate::fake::Script> {
        let md = root.join("run/archiso/bootmnt");
        let put = |rel: &str, b: &[u8]| {
            let p = md.join(rel);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(&md)).is_ok());
            assert!(std::fs::write(p, b).is_ok());
        };
        put("arch/x86_64/airootfs.sfs", b"sfs");
        put(&format!("{DIR}/{INDEX}"), INDEX_TEXT.as_bytes());
        for (_, f) in ix().files {
            put(&format!("{DIR}/{f}"), f.as_bytes());
            put(&format!("{DIR}/{f}.sig"), b"sig");
        }
        let manifest =
            medium::write_manifest(simurvan_system::Arch::X86_64, &md).unwrap_or_default();
        put("simurvan/medium.sha256", manifest.as_bytes());
        put("simurvan/medium.sha256.sig", b"sig");
        if tamper {
            put(
                &format!("{DIR}/thermald-2.5.10-1-x86_64.pkg.tar.zst"),
                b"changed",
            );
        }
        let key = root.join("usr/local/share/simurvan/medium/key.gpg");
        assert!(std::fs::create_dir_all(key.parent().unwrap_or(root)).is_ok());
        assert!(std::fs::write(&key, b"key").is_ok());
        Machine {
            root: root.to_owned(),
            exec: crate::fake::Script::default().ok(
                "gpgv",
                "[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG 0123456789ABCDEF0123456789ABCDEF01234567 x\n",
            ),
            arch: simurvan_system::Arch::X86_64,
        }
    }

    #[test]
    fn the_cache_is_read_through_the_signed_manifest_and_copied_checked() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = medium(t.path(), false);
        let c = open_at(&m, &t.path().join("run/archiso/bootmnt"));
        assert!(matches!(c, Ok(Some(_))), "{c:?}");
        let Ok(Some(c)) = c else { return };
        assert_eq!(c.index, ix());
        let to = t.path().join("mnt/var/cache/pacman/pkg");
        let files: Vec<String> = ix().files.values().cloned().collect();
        assert!(c.copy(&files, &to).is_ok());
        for f in &files {
            assert!(to.join(f).is_file() && to.join(format!("{f}.sig")).is_file());
        }
    }

    #[test]
    fn a_changed_file_is_never_copied_into_the_new_system() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = medium(t.path(), true);
        let c = open_at(&m, &t.path().join("run/archiso/bootmnt"));
        assert!(matches!(c, Ok(Some(_))), "the index itself is as built");
        let Ok(Some(c)) = c else { return };
        let to = t.path().join("pkg");
        let r = c.copy(&["thermald-2.5.10-1-x86_64.pkg.tar.zst".to_owned()], &to);
        assert!(
            r.as_ref().is_err_and(|e| e.contains("not as built")),
            "{r:?}"
        );
        assert!(!to.join("thermald-2.5.10-1-x86_64.pkg.tar.zst").exists());
    }

    #[test]
    fn a_medium_without_a_cache_has_none_and_a_bad_signature_is_refused() {
        let t = tempfile::tempdir().expect("temp dir");
        let none = Machine {
            root: t.path().to_owned(),
            exec: crate::fake::Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(matches!(open_at(&none, t.path()), Ok(None)));
        let mut m = medium(t.path(), false);
        m.exec = crate::fake::Script::default().fail("gpgv", "BADSIG");
        assert!(open_at(&m, &t.path().join("run/archiso/bootmnt")).is_err());
    }

    #[test]
    fn what_the_cache_leaves_out_is_the_table_s_and_said_with_its_room() {
        let t = crate::hardware_plan::Table::embedded();
        assert!(t.is_ok(), "{t:?}");
        let Ok(t) = t else { return };
        let all = t.arch_packages("x86_64");
        let out = leave_out();
        assert_eq!(
            out,
            [
                "nvidia-open",
                "nvidia-utils",
                "nvidia-prime",
                "libva-nvidia-driver",
                "linux-firmware-marvell",
                "broadcom-wl-dkms",
                "dkms",
                "linux-headers"
            ]
        );
        for p in &out {
            assert!(all.contains(p), "{p} is left out but no row gives it");
        }
        // Nothing of 32-bit, and no package of [simurvan] or
        // [simurvan-nonfree]: the cache is Arch's x86_64 packages only.
        assert!(!all.iter().any(|p| p.starts_with("lib32-")));
        for r in &t.rows {
            for p in r.simurvan.iter().chain(&r.nonfree) {
                assert!(!all.contains(p), "{p}");
            }
        }
        let num = |k: &str| conf_value(k).and_then(|v| v.parse::<u32>().ok());
        assert_eq!(num("ISO_MARGIN_MIB"), Some(64));
        assert_eq!(num("CACHE_MAX_MIB"), Some(48));
    }

    #[test]
    fn the_install_config_requires_every_signature_and_reads_no_repository() {
        assert!(PACMAN_CONF.contains("\nLocalFileSigLevel = Required\n"));
        assert!(PACMAN_CONF.contains("\nSigLevel = Required DatabaseOptional\n"));
        assert!(!PACMAN_CONF.contains("Server"));
        assert!(!PACMAN_CONF.contains("Include"));
    }
}
