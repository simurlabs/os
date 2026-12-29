//! The system image on the ISO (ADR 0027 decision 3): the new system is
//! unpacked, not downloaded.
//!
//! `iso/build.sh` installs the base system once, at build time, from the
//! same snapshot of Arch, and puts it on the medium under [`DIR`]:
//!
//! * [`ROOT_TAR`]: the root without `/boot` and without the files the live
//!   system already holds byte for byte (zstd, tar with xattrs and ACLs);
//! * [`BOOT_TAR`]: `/boot` (the kernel and microcode), unpacked onto the
//!   ESP without owners or modes, which FAT has not;
//! * [`SHARED`]: the files left out of [`ROOT_TAR`] because the live root
//!   has them (most of `linux-firmware` and the kernel's modules): one
//!   [`Shared`] line each, copied from the live system and checked against
//!   its SHA-256 as it is copied, then given the owner, mode and
//!   modification time the file has in the built system (its package's),
//!   never the live file's: the live root may hold the same bytes from
//!   another build of the package (Arch's Plymouth under Simurvan's, ADR
//!   0049), whose time `pacman -Qkk` would refuse.
//!
//! Measured on the 2026/11/29 snapshot: the whole root is 1.22 GiB as a
//! zstd stream, which would take the ISO over GitHub's 2 GiB limit for one
//! release file; 1.37 GiB of its 2.36 GiB are files the live root has, and
//! the rest packs to about 290 MiB.
//!
//! All three are files of the medium, so the signed manifest covers them
//! (ADR 0025); [`open`] checks them against it again just before the
//! install, since the medium was checked when the ISO started.

use crate::medium::{self, Manifest};
use sha2::{Digest, Sha256};
use simurvan_system::{Exec, Machine};
use std::io::{Read, Write};
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};

/// Where the image is on the medium.
pub const DIR: &str = "simurvan/image";
pub const ROOT_TAR: &str = "root.tar.zst";
pub const BOOT_TAR: &str = "boot.tar.zst";
pub const SHARED: &str = "shared.list";
/// zstd's long-distance window the image is written with (`--long=27`):
/// the reader must name it too.
pub const ZSTD_LONG: &str = "--long=27";
/// Files under this size are left in [`ROOT_TAR`]: a shared line costs
/// more than it saves.
pub const SHARE_MIN: u64 = 16 * 1024;

/// The first line of [`SHARED`]: its format. Format 2 carries each file's
/// modification time; a list without this line (format 1, which did not)
/// is refused, since its files would get the live system's times.
pub const SHARED_HEADER: &str = "# simurvan shared.list 2: sha256 mode uid gid size mtime path";

/// A file of the new system copied from the live root.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Shared {
    pub sha256: [u8; 32],
    pub mode: u32,
    pub uid: u32,
    pub gid: u32,
    pub size: u64,
    /// The file's modification time in the built system (its package's),
    /// seconds since the epoch.
    pub mtime: i64,
    /// Its nanoseconds, below 1e9.
    pub mtime_nsec: u32,
    /// Relative to `/`, no leading slash.
    pub path: String,
}

fn hex(b: &[u8]) -> String {
    use std::fmt::Write as _;
    b.iter().fold(String::with_capacity(64), |mut s, x| {
        let _ = write!(s, "{x:02x}");
        s
    })
}

fn unhex(s: &str) -> Option<[u8; 32]> {
    if s.len() != 64 {
        return None;
    }
    let mut out = [0u8; 32];
    for (i, o) in out.iter_mut().enumerate() {
        *o = u8::from_str_radix(s.get(2 * i..2 * i + 2)?, 16).ok()?;
    }
    Some(out)
}

/// A path the list may carry: relative, plain components, no newline.
fn path_ok(p: &str) -> bool {
    !p.is_empty()
        && !p.starts_with('/')
        && !p.contains('\n')
        && p.split('/').all(|c| !c.is_empty() && c != "." && c != "..")
}

/// `<seconds>.<nanoseconds, nine digits>`, seconds possibly negative.
fn parse_mtime(s: &str) -> Option<(i64, u32)> {
    let (sec, nsec) = s.split_once('.')?;
    if nsec.len() != 9 || !nsec.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    Some((sec.parse().ok()?, nsec.parse().ok()?))
}

/// The time `sec`.`nsec` after (or, negative, before) the epoch.
fn system_time(sec: i64, nsec: u32) -> Option<std::time::SystemTime> {
    let base = if sec >= 0 {
        std::time::UNIX_EPOCH.checked_add(std::time::Duration::from_secs(sec.unsigned_abs()))?
    } else {
        std::time::UNIX_EPOCH.checked_sub(std::time::Duration::from_secs(sec.unsigned_abs()))?
    };
    base.checked_add(std::time::Duration::from_nanos(u64::from(nsec)))
}

impl Shared {
    /// One line: `<sha256> <mode octal> <uid> <gid> <size> <mtime> <path>`,
    /// the time as `<seconds>.<nanoseconds>`.
    #[must_use]
    pub fn render(&self) -> String {
        format!(
            "{} {:o} {} {} {} {}.{:09} {}\n",
            hex(&self.sha256),
            self.mode,
            self.uid,
            self.gid,
            self.size,
            self.mtime,
            self.mtime_nsec,
            self.path
        )
    }

    /// The whole of [`SHARED`]: [`SHARED_HEADER`], then one line each.
    #[must_use]
    pub fn render_list(list: &[Self]) -> String {
        list.iter()
            .fold(format!("{SHARED_HEADER}\n"), |mut out, s| {
                out.push_str(&s.render());
                out
            })
    }

    /// The lines of [`SHARED`]. An empty file is an empty list; anything
    /// else starts with [`SHARED_HEADER`].
    ///
    /// # Errors
    ///
    /// A list of another format, or the first line that is not a shared
    /// file.
    pub fn parse_list(text: &str) -> Result<Vec<Self>, String> {
        let mut lines = text.lines().enumerate().filter(|(_, l)| !l.is_empty());
        match lines.next() {
            None => return Ok(Vec::new()),
            Some((_, l)) if l == SHARED_HEADER => {}
            Some((n, _)) => {
                return Err(format!(
                    "{SHARED} line {}: not format 2 (a list without file times, from an older build)",
                    n + 1
                ));
            }
        }
        lines
            .map(|(n, l)| {
                let bad = || format!("{SHARED} line {}: not a shared file", n + 1);
                let mut f = l.splitn(7, ' ');
                let mut next = || f.next().ok_or_else(bad);
                let sha256 = unhex(next()?).ok_or_else(bad)?;
                let mode = u32::from_str_radix(next()?, 8).map_err(|_| bad())?;
                let uid = next()?.parse().map_err(|_| bad())?;
                let gid = next()?.parse().map_err(|_| bad())?;
                let size = next()?.parse().map_err(|_| bad())?;
                let (mtime, mtime_nsec) = parse_mtime(next()?).ok_or_else(bad)?;
                let path = next()?.to_owned();
                if !path_ok(&path)
                    || mode & !0o7777 != 0
                    || system_time(mtime, mtime_nsec).is_none()
                {
                    return Err(bad());
                }
                Ok(Self {
                    sha256,
                    mode,
                    uid,
                    gid,
                    size,
                    mtime,
                    mtime_nsec,
                    path,
                })
            })
            .collect()
    }
}

fn sha256_of(p: &Path, buf: &mut [u8]) -> std::io::Result<[u8; 32]> {
    let mut f = std::fs::File::open(p)?;
    let mut h = Sha256::new();
    loop {
        match f.read(buf) {
            Ok(0) => break,
            Ok(n) => h.update(&buf[..n]),
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Ok(h.finalize().into())
}

/// Whether `p` carries extended attributes (capabilities, ACLs), which a
/// plain copy would lose: such a file stays in [`ROOT_TAR`].
fn has_xattrs(p: &Path) -> bool {
    let mut buf = [0u8; 1];
    // Ok(0): none. Err(ERANGE): some (the list does not fit one byte).
    // Any other error: treat as having some, so the file stays in the tar.
    !matches!(rustix::fs::llistxattr(p, &mut buf), Ok(0))
}

/// The files of `target` (the new system, built) that `live` (the live
/// root) holds byte for byte at the same path: regular, one link, no
/// extended attributes, at least [`SHARE_MIN`] bytes. Build time only.
///
/// # Errors
///
/// A directory or file that cannot be read.
pub fn dedup(target: &Path, live: &Path) -> Result<Vec<Shared>, String> {
    let mut out = Vec::new();
    let mut buf = vec![0u8; 1 << 20];
    let mut stack = vec![target.to_path_buf()];
    while let Some(dir) = stack.pop() {
        let rd = std::fs::read_dir(&dir).map_err(|e| format!("{}: {e}", dir.display()))?;
        for ent in rd {
            let ent = ent.map_err(|e| format!("{}: {e}", dir.display()))?;
            let p = ent.path();
            let md = std::fs::symlink_metadata(&p).map_err(|e| format!("{}: {e}", p.display()))?;
            if md.is_dir() {
                stack.push(p);
                continue;
            }
            if !md.is_file() || md.nlink() != 1 || md.len() < SHARE_MIN {
                continue;
            }
            let Some(rel) = p
                .strip_prefix(target)
                .ok()
                .and_then(Path::to_str)
                .map(str::to_owned)
            else {
                continue;
            };
            if !path_ok(&rel) || rel.starts_with("boot/") || has_xattrs(&p) {
                continue;
            }
            let l = live.join(&rel);
            match std::fs::symlink_metadata(&l) {
                Ok(lm) if lm.is_file() && lm.len() == md.len() => {}
                _ => continue,
            }
            let a = sha256_of(&p, &mut buf).map_err(|e| format!("{}: {e}", p.display()))?;
            let b = sha256_of(&l, &mut buf).map_err(|e| format!("{}: {e}", l.display()))?;
            if a != b {
                continue;
            }
            out.push(Shared {
                sha256: a,
                mode: md.mode() & 0o7777,
                uid: md.uid(),
                gid: md.gid(),
                size: md.len(),
                // The built system's time (its package's), not the live
                // file's: the same bytes may come from another build.
                mtime: md.mtime(),
                mtime_nsec: u32::try_from(md.mtime_nsec()).unwrap_or(0),
                path: rel,
            });
        }
    }
    out.sort_by(|a, b| a.path.cmp(&b.path));
    Ok(out)
}

/// GNU tar's `-X` list for [`dedup`]'s files (with `--anchored
/// --no-wildcards`, members named `./path`).
#[must_use]
pub fn excludes(list: &[Shared]) -> String {
    list.iter().fold(String::new(), |mut out, s| {
        out.push_str("./");
        out.push_str(&s.path);
        out.push('\n');
        out
    })
}

/// The image on the medium, checked against the signed manifest.
pub struct Found<'a, E: Exec> {
    medium: medium::Mounted<'a, E>,
    staged: tempfile::TempDir,
    pub shared: Vec<Shared>,
    /// The block image ([`crate::block_image::BLOCK`], ADR 0088) when the
    /// medium carries it, with the SHA-256 the signed manifest gives it
    /// (`None`: not covered, never written). Not hashed here: step 7
    /// reads it whole before it writes it, and only when it writes it.
    pub block: Option<(PathBuf, Option<[u8; 32]>)>,
}

impl<E: Exec> std::fmt::Debug for Found<'_, E> {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Found")
            .field("dir", &self.dir())
            .field("shared", &self.shared.len())
            .field("block", &self.block.as_ref().map(|(p, _)| p))
            .finish_non_exhaustive()
    }
}

impl<E: Exec> Found<'_, E> {
    /// The medium's root, as seen from the live system (its driver cache,
    /// ADR 0045, is read from there while the image holds it mounted).
    #[must_use]
    pub fn medium_root(&self) -> &Path {
        self.medium.root()
    }

    /// The image's directory, as seen from the live system.
    #[must_use]
    pub fn dir(&self) -> PathBuf {
        self.medium.root().join(DIR)
    }

    /// Only these local copies may be passed to the extractors.
    pub(crate) fn archive_dir(&self) -> PathBuf {
        self.staged.path().join(DIR)
    }

    /// The live system's root image (ADR 0025): archiso's copy in RAM when
    /// there is one, else the medium's. The shared files are read from a
    /// mount of their own of it (ADR 0039).
    #[must_use]
    pub fn root_image(&self, m: &Machine<E>) -> PathBuf {
        medium::source(
            m.arch,
            self.medium.root(),
            &m.path(medium::RAM_COPY),
            &medium::root_image(m.arch),
        )
    }
}

/// What the boot medium says about the image (no check yet).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OnMedium {
    Image,
    /// An ISO built without it (`SIMURVAN_ISO_IMAGE=0`): installs download.
    NoImage,
    /// The medium itself was not found again: not a reason to download.
    NotFound(String),
}

/// Whether this medium carries an image, and why not.
pub fn on_medium<E: Exec>(m: &Machine<E>) -> OnMedium {
    match medium::mount(m) {
        Ok(md) if md.root().join(DIR).join(ROOT_TAR).is_file() => OnMedium::Image,
        Ok(_) => OnMedium::NoImage,
        Err(why) => OnMedium::NotFound(why),
    }
}

/// Whether this medium carries the block image (ADR 0088), no check yet:
/// step 4 then leaves the root partition to step 7, which writes it.
pub fn block_present<E: Exec>(m: &Machine<E>) -> bool {
    medium::mount(m).is_ok_and(|md| {
        let d = md.root().join(DIR);
        d.join(ROOT_TAR).is_file() && d.join(crate::block_image::BLOCK).is_file()
    })
}

/// Whether this medium carries an image at all (no check yet).
pub fn present<E: Exec>(m: &Machine<E>) -> bool {
    on_medium(m) == OnMedium::Image
}

/// The image, with private local copies of its archives and shared list
/// checked against a locally authenticated manifest. `Ok(None)`: no image (an
/// ISO built without one, or a medium no longer there).
///
/// # Errors
///
/// An image that is there but not as built: never installed from.
pub fn open<E: Exec>(m: &Machine<E>) -> Result<Option<Found<'_, E>>, String> {
    let Ok(md) = medium::mount(m) else {
        return Ok(None);
    };
    let root = md.root().to_path_buf();
    if !root.join(DIR).join(ROOT_TAR).is_file() {
        return Ok(None);
    }
    // A read-only mount does not make the underlying medium immutable.
    // Verify and consume the same local copies, including the manifest
    // itself. Keep them under /run, outside both the medium and the target.
    let staged = tempfile::Builder::new()
        .prefix("simurvan-image-")
        .permissions(std::fs::Permissions::from_mode(0o700))
        .tempdir_in(m.path("/run"))
        .map_err(|e| format!("cannot stage the system image: {e}"))?;
    std::fs::create_dir_all(staged.path().join(DIR))
        .map_err(|e| format!("cannot stage the system image: {e}"))?;
    let stage = |rel: &str| {
        let to = staged.path().join(rel);
        let copy = || {
            let mut from = std::fs::File::open(root.join(rel))?;
            let mut file = std::fs::File::create_new(&to)?;
            std::io::copy(&mut from, &mut file)
        };
        copy()
            .map(|_| to)
            .map_err(|e| format!("cannot stage {rel}: {e}"))
    };
    let manifest = stage(medium::MANIFEST)?;
    let sig = stage(medium::SIGNATURE)?;
    medium::verify_signature(m, &m.path(medium::KEYRING), &manifest, &sig)
        .map_err(|e| format!("{}: {e}", medium::MANIFEST))?;
    let text =
        std::fs::read_to_string(&manifest).map_err(|e| format!("{}: {e}", medium::MANIFEST))?;
    let list = Manifest::parse(m.arch, &text)?;
    let mut buf = vec![0u8; 1 << 20];
    for name in [ROOT_TAR, BOOT_TAR, SHARED] {
        let rel = format!("{DIR}/{name}");
        let want = list
            .entries
            .iter()
            .find(|e| e.path == rel)
            .ok_or_else(|| format!("{rel} is not in the medium's manifest"))?;
        let local = stage(&rel)?;
        let got = sha256_of(&local, &mut buf).map_err(|e| format!("{rel}: {e}"))?;
        if got != want.sha256 {
            return Err(format!("{rel} is not as built (its SHA-256 differs)"));
        }
    }
    let shared = Shared::parse_list(
        &std::fs::read_to_string(staged.path().join(DIR).join(SHARED))
            .map_err(|e| format!("{SHARED}: {e}"))?,
    )?;
    let block_rel = format!("{DIR}/{}", crate::block_image::BLOCK);
    let block = root.join(&block_rel).is_file().then(|| {
        let sha = list
            .entries
            .iter()
            .find(|e| e.path == block_rel)
            .map(|e| e.sha256);
        (root.join(&block_rel), sha)
    });
    Ok(Some(Found {
        medium: md,
        staged,
        shared,
        block,
    }))
}

/// Copy the [`Shared`] files from the live root `live` into the new system
/// at `target`, each checked against its SHA-256 as it is written, then
/// given its owner, mode and modification time as the list has them (the
/// built system's, so `pacman -Qkk` finds its package's time). Returns the
/// bytes copied.
///
/// Several files at once (ADR 0039): reading the live root (a compressed
/// squashfs), hashing and the new file system's compression each take a
/// processor, so [`COPY_WORKERS`] threads share the list. `each` is called
/// on this thread, once per file, as files finish (in no fixed order). No file is synced here:
/// the install syncs the whole file system once before it marks the
/// system installed (steps, step 12), so a power cut before that leaves
/// an unmarked install, never a marked one with a file missing.
///
/// # Errors
///
/// A file missing from the live root, not as built, or not writable: the
/// install stops (the half-written file is removed, and no further file is
/// started).
pub fn copy_shared(
    live: &Path,
    target: &Path,
    list: &[Shared],
    each: &mut dyn FnMut(&Shared),
) -> Result<u64, String> {
    copy_shared_until(
        live,
        target,
        list,
        each,
        &std::sync::atomic::AtomicBool::new(false),
    )
}

/// [`copy_shared`], stopping early (with an error) once `cancel` is set:
/// the install's other half failed while this one ran beside it.
///
/// # Errors
///
/// As [`copy_shared`], or "stopped" after `cancel`.
pub fn copy_shared_until(
    live: &Path,
    target: &Path,
    list: &[Shared],
    each: &mut dyn FnMut(&Shared),
    cancel: &std::sync::atomic::AtomicBool,
) -> Result<u64, String> {
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    let next = AtomicUsize::new(0);
    let stop = AtomicBool::new(false);
    let workers = std::thread::available_parallelism()
        .map_or(1, std::num::NonZeroUsize::get)
        .clamp(1, COPY_WORKERS);
    let (tx, rx) = std::sync::mpsc::channel::<(usize, Result<(), String>)>();
    std::thread::scope(|scope| {
        for _ in 0..workers {
            let tx = tx.clone();
            let (next, stop) = (&next, &stop);
            scope.spawn(move || {
                let mut buf = vec![0u8; 1 << 20];
                loop {
                    if stop.load(Ordering::Relaxed) || cancel.load(Ordering::Relaxed) {
                        break;
                    }
                    let i = next.fetch_add(1, Ordering::Relaxed);
                    let Some(s) = list.get(i) else { break };
                    let to = target.join(&s.path);
                    let r = copy_one(&live.join(&s.path), &to, s, &mut buf);
                    if r.is_err() {
                        stop.store(true, Ordering::Relaxed);
                        let _ = std::fs::remove_file(&to);
                    }
                    if tx.send((i, r)).is_err() {
                        break;
                    }
                }
            });
        }
        drop(tx);
        let mut total = 0u64;
        let mut first_err: Option<(usize, String)> = None;
        for (i, r) in rx {
            match r {
                Ok(()) => {
                    each(&list[i]);
                    total += list[i].size;
                }
                Err(e) => {
                    // The first in the list's order, whichever thread saw it
                    // first: the same message for the same broken medium.
                    if first_err.as_ref().is_none_or(|(j, _)| i < *j) {
                        first_err = Some((i, e));
                    }
                }
            }
        }
        match first_err {
            Some((i, e)) => Err(format!("/{}: {e}", list[i].path)),
            None if cancel.load(Ordering::Relaxed) => Err("stopped".into()),
            None => Ok(total),
        }
    })
}

/// How many files [`copy_shared`] copies at once, at most (fewer on a
/// machine with fewer processors).
pub const COPY_WORKERS: usize = 4;

fn copy_one(from: &Path, to: &Path, s: &Shared, buf: &mut [u8]) -> Result<(), String> {
    let mut src = std::fs::File::open(from).map_err(|e| format!("the live system's copy: {e}"))?;
    if let Some(d) = to.parent() {
        std::fs::create_dir_all(d).map_err(|e| format!("{}: {e}", d.display()))?;
    }
    let mut dst = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(to)
        .map_err(|e| e.to_string())?;
    let mut h = Sha256::new();
    let mut n = 0u64;
    loop {
        match src.read(buf) {
            Ok(0) => break,
            Ok(k) => {
                h.update(&buf[..k]);
                dst.write_all(&buf[..k]).map_err(|e| e.to_string())?;
                n += k as u64;
            }
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e.to_string()),
        }
    }
    let sum: [u8; 32] = h.finalize().into();
    if n != s.size || sum != s.sha256 {
        return Err("the live system's copy is not the one the image was built against".into());
    }
    std::os::unix::fs::fchown(&dst, Some(s.uid), Some(s.gid)).map_err(|e| e.to_string())?;
    dst.set_permissions(std::fs::Permissions::from_mode(s.mode))
        .map_err(|e| e.to_string())?;
    // The package's time, never the live file's (ADR 0049: Arch's Plymouth
    // on the live root, Simurvan's in the image, same bytes, other times).
    let t = system_time(s.mtime, s.mtime_nsec).ok_or("a modification time out of range")?;
    dst.set_modified(t)
        .map_err(|e| format!("setting its modification time: {e}"))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::fake::Script;

    fn put(root: &Path, rel: &str, data: &[u8]) {
        let p = root.join(rel);
        assert!(std::fs::create_dir_all(p.parent().unwrap_or(root)).is_ok());
        assert!(std::fs::write(p, data).is_ok());
    }

    fn big(fill: u8) -> Vec<u8> {
        vec![fill; usize::try_from(SHARE_MIN).unwrap_or(16384) + 1]
    }

    #[test]
    fn dedup_shares_only_identical_big_plain_files() {
        let t = tempfile::tempdir().expect("temp dir");
        let (tg, lv) = (t.path().join("target"), t.path().join("live"));
        put(&tg, "usr/lib/firmware/a.bin", &big(1));
        put(&lv, "usr/lib/firmware/a.bin", &big(1));
        put(&tg, "usr/lib/firmware/changed.bin", &big(2));
        put(&lv, "usr/lib/firmware/changed.bin", &big(3));
        put(&tg, "usr/lib/small", b"x");
        put(&lv, "usr/lib/small", b"x");
        put(&tg, "usr/lib/only-here", &big(4));
        put(&tg, "boot/vmlinuz-linux", &big(5));
        put(&lv, "boot/vmlinuz-linux", &big(5));
        let l = dedup(&tg, &lv).unwrap_or_default();
        assert_eq!(
            l.iter().map(|s| s.path.as_str()).collect::<Vec<_>>(),
            vec!["usr/lib/firmware/a.bin"]
        );
        assert_eq!(excludes(&l), "./usr/lib/firmware/a.bin\n");
    }

    #[test]
    fn the_list_round_trips_and_refuses_bad_lines() {
        let s = Shared {
            sha256: [7; 32],
            mode: 0o644,
            uid: 0,
            gid: 0,
            size: 20000,
            mtime: 1_790_247_835,
            mtime_nsec: 5,
            path: "usr/lib/a b".into(),
        };
        let old = Shared {
            mtime: -2,
            mtime_nsec: 500_000_000,
            path: "usr/lib/old".into(),
            ..s.clone()
        };
        let text = Shared::render_list(&[s.clone(), old.clone()]);
        assert!(text.starts_with(&format!("{SHARED_HEADER}\n")));
        assert!(
            text.contains(" 1790247835.000000005 usr/lib/a b\n"),
            "{text}"
        );
        assert_eq!(Shared::parse_list(&text), Ok(vec![s, old]));
        assert_eq!(Shared::parse_list(""), Ok(vec![]));
        assert_eq!(Shared::parse_list(&Shared::render_list(&[])), Ok(vec![]));
        for bad in [
            "zz 644 0 0 1 1.000000000 usr/x",
            &format!("{} 644 0 0 1 1.000000000 /usr/x", "0".repeat(64)),
            &format!("{} 644 0 0 1 1.000000000 usr/../x", "0".repeat(64)),
            &format!("{} 99999 0 0 1 1.000000000 usr/x", "0".repeat(64)),
            &format!("{} 644 0 0 1.000000000 usr/x", "0".repeat(64)),
            &format!("{} 644 0 0 1 1 usr/x", "0".repeat(64)),
            &format!("{} 644 0 0 1 1.5 usr/x", "0".repeat(64)),
            &format!("{} 644 0 0 1 x.000000000 usr/x", "0".repeat(64)),
            &format!("{} 644 0 0 1 1.00000000a usr/x", "0".repeat(64)),
        ] {
            let with = format!("{SHARED_HEADER}\n{bad}\n");
            let r = Shared::parse_list(&with);
            assert!(
                r.as_ref()
                    .is_err_and(|e| e.contains("line 2: not a shared file")),
                "{bad}: {r:?}"
            );
        }
        // Format 1 (no time, no header): refused as a whole, never read
        // with the live files' times.
        let v1 = format!("{} 644 0 0 20000 usr/lib/x\n", "0".repeat(64));
        let r = Shared::parse_list(&v1);
        assert!(
            r.as_ref()
                .is_err_and(|e| e.contains("line 1: not format 2")),
            "{r:?}"
        );
    }

    fn set_mtime(p: &Path, sec: i64, nsec: u32) {
        let f = std::fs::OpenOptions::new().write(true).open(p);
        let t = system_time(sec, nsec);
        assert!(
            f.is_ok_and(|f| t.is_some_and(|t| f.set_modified(t).is_ok())),
            "{}",
            p.display()
        );
    }

    fn mtime_of(p: &Path) -> Option<(i64, i64)> {
        std::fs::symlink_metadata(p)
            .ok()
            .map(|m| (m.mtime(), m.mtime_nsec()))
    }

    /// ADR 0049 (ISO E2E of PR #129): Arch's Plymouth on the live root,
    /// Simurvan's in the image. Their data files are the same bytes, so
    /// they were shared, and the copy took the live file's time (Arch's
    /// build date): `pacman -Qkk plymouth` said "Modification time
    /// mismatch". A shared file keeps the built system's time.
    #[test]
    fn a_shared_file_keeps_its_packages_time_not_the_live_files() {
        let t = tempfile::tempdir().expect("temp dir");
        let (tg, lv) = (t.path().join("target"), t.path().join("live"));
        let rel = "usr/share/plymouth/themes/solar/star.png";
        put(&tg, rel, &big(1));
        put(&lv, rel, &big(1));
        // Simurvan's build (the image) and Arch's (the live root).
        set_mtime(&tg.join(rel), 1_796_000_000, 123_456_789);
        set_mtime(&lv.join(rel), 1_790_247_835, 0);
        let list = dedup(&tg, &lv).unwrap_or_default();
        assert_eq!(list.len(), 1);
        assert_eq!(
            (list[0].mtime, list[0].mtime_nsec),
            (1_796_000_000, 123_456_789)
        );
        // Through the list as written to the medium and read back.
        let list = Shared::parse_list(&Shared::render_list(&list)).unwrap_or_default();
        assert_eq!(list.len(), 1);
        let new = t.path().join("new");
        assert!(copy_shared(&lv, &new, &list, &mut |_| {}).is_ok());
        assert_eq!(mtime_of(&new.join(rel)), Some((1_796_000_000, 123_456_789)));
        assert_eq!(mtime_of(&new.join(rel)), mtime_of(&tg.join(rel)));
    }

    /// Every file of the built system arrives with its own time, whichever
    /// way it comes: unpacked from [`ROOT_TAR`] (packed and unpacked with
    /// the flags of iso/make-image.sh and `steps::unpack`) or copied as a
    /// [`Shared`] file. This is what `pacman -Qkk` checks of every file.
    /// The image's size (2026-12-05, after PR #129): format 2 records each
    /// shared file's time but never chooses by it. A file is shared by its
    /// bytes alone, whether the live root's copy is older, newer or of the
    /// same time, so a big library both roots hold the same leaves the tar
    /// whatever build of its package each came from.
    #[test]
    fn dedup_shares_by_content_whatever_the_times() {
        let t = tempfile::tempdir().expect("temp dir");
        let (tg, lv) = (t.path().join("target"), t.path().join("live"));
        let live_times = [1_700_000_000, 1_796_000_000, 1_800_000_000];
        let rels = [
            "usr/lib/libLLVM.so.23.1",
            "usr/lib/libgallium-26.3.1-arch1.3.so",
            "usr/share/fonts/noto/NotoSans-Regular.ttf",
        ];
        for (i, (rel, live_t)) in rels.iter().zip(live_times).enumerate() {
            let fill = u8::try_from(i).unwrap_or(0) + 1;
            put(&tg, rel, &big(fill));
            put(&lv, rel, &big(fill));
            set_mtime(&tg.join(rel), 1_796_000_000, 0);
            set_mtime(&lv.join(rel), live_t, 7);
        }
        // Same time, other bytes: never shared.
        put(&tg, "usr/lib/libdiffers.so", &big(9));
        put(&lv, "usr/lib/libdiffers.so", &big(8));
        set_mtime(&tg.join("usr/lib/libdiffers.so"), 1_796_000_000, 0);
        set_mtime(&lv.join("usr/lib/libdiffers.so"), 1_796_000_000, 0);
        let list = dedup(&tg, &lv).unwrap_or_default();
        let mut want = rels.to_vec();
        want.sort_unstable();
        assert_eq!(
            list.iter().map(|s| s.path.as_str()).collect::<Vec<_>>(),
            want
        );
        assert!(
            list.iter()
                .all(|s| (s.mtime, s.mtime_nsec) == (1_796_000_000, 0))
        );
    }

    #[test]
    fn every_file_keeps_its_time_by_either_path() {
        let tar_ok = std::process::Command::new("tar")
            .arg("--version")
            .output()
            .is_ok_and(|o| o.status.success());
        if !tar_ok {
            return;
        }
        let t = tempfile::tempdir().expect("temp dir");
        let (tg, lv) = (t.path().join("target"), t.path().join("live"));
        let files = [
            ("usr/include/plymouth-1/ply-keymap-metadata.h", big(1), true),
            ("usr/lib/plymouth/plymouth-populate-initrd", big(2), true),
            (
                "usr/share/plymouth/themes/spinner/throbber-01.png",
                b"small".to_vec(),
                true,
            ),
            ("usr/lib/firmware/only-in-the-image.bin", big(3), false),
            ("usr/lib/firmware/changed.bin", big(4), false),
        ];
        for (i, (rel, data, on_live)) in files.iter().enumerate() {
            put(&tg, rel, data);
            set_mtime(
                &tg.join(rel),
                1_796_000_000 + i64::try_from(i).unwrap_or(0),
                0,
            );
            if *on_live {
                put(&lv, rel, data);
                set_mtime(&lv.join(rel), 1_790_247_835, 0);
            }
        }
        put(&lv, "usr/lib/firmware/changed.bin", &big(5));
        let list = dedup(&tg, &lv).unwrap_or_default();
        assert_eq!(
            list.iter().map(|s| s.path.as_str()).collect::<Vec<_>>(),
            vec![
                "usr/include/plymouth-1/ply-keymap-metadata.h",
                "usr/lib/plymouth/plymouth-populate-initrd",
            ]
        );
        let list = Shared::parse_list(&Shared::render_list(&list)).unwrap_or_default();
        let ex = t.path().join("shared.exclude");
        assert!(std::fs::write(&ex, excludes(&list)).is_ok());
        let archive = t.path().join("root.tar");
        let new = t.path().join("new");
        assert!(std::fs::create_dir_all(&new).is_ok());
        let ok = |args: &[&std::ffi::OsStr]| {
            std::process::Command::new("tar")
                .args(args)
                .status()
                .is_ok_and(|s| s.success())
        };
        assert!(ok(&[
            "--numeric-owner".as_ref(),
            "--anchored".as_ref(),
            "--no-wildcards".as_ref(),
            "-X".as_ref(),
            ex.as_os_str(),
            "-C".as_ref(),
            tg.as_os_str(),
            "-cf".as_ref(),
            archive.as_os_str(),
            ".".as_ref(),
        ]));
        assert!(ok(&[
            "-xpf".as_ref(),
            archive.as_os_str(),
            "--numeric-owner".as_ref(),
            "-C".as_ref(),
            new.as_os_str(),
        ]));
        assert!(copy_shared(&lv, &new, &list, &mut |_| {}).is_ok());
        for (rel, data, _) in &files {
            assert_eq!(
                std::fs::read(new.join(rel)).ok().as_ref(),
                Some(data),
                "{rel}"
            );
            // pacman compares whole seconds; the shared copy keeps the
            // nanoseconds too.
            let (want, got) = (mtime_of(&tg.join(rel)), mtime_of(&new.join(rel)));
            assert_eq!(want.map(|w| w.0), got.map(|g| g.0), "{rel}");
            if list.iter().any(|s| s.path == *rel) {
                assert_eq!(want, got, "{rel}");
            }
        }
    }

    #[test]
    fn copy_checks_every_file_and_keeps_mode() {
        let t = tempfile::tempdir().expect("temp dir");
        let (tg, lv) = (t.path().join("target"), t.path().join("live"));
        put(&tg, "usr/lib/firmware/a.bin", &big(1));
        put(&lv, "usr/lib/firmware/a.bin", &big(1));
        assert!(
            std::fs::set_permissions(
                tg.join("usr/lib/firmware/a.bin"),
                std::fs::Permissions::from_mode(0o640)
            )
            .is_ok()
        );
        let list = dedup(&tg, &lv).unwrap_or_default();
        assert_eq!(list.len(), 1);
        let new = t.path().join("new");
        assert_eq!(
            copy_shared(&lv, &new, &list, &mut |_| {}),
            Ok(big(1).len() as u64)
        );
        let md = std::fs::metadata(new.join("usr/lib/firmware/a.bin"));
        assert!(md.is_ok_and(|m| m.mode() & 0o7777 == 0o640));
        // A live file that changed since the build: refused, nothing left.
        put(&lv, "usr/lib/firmware/a.bin", &big(9));
        let other = t.path().join("other");
        let r = copy_shared(&lv, &other, &list, &mut |_| {});
        assert!(
            r.as_ref().is_err_and(|e| e.contains("not the one")),
            "{r:?}"
        );
        assert!(!other.join("usr/lib/firmware/a.bin").exists());
        // A missing one too.
        assert!(std::fs::remove_file(lv.join("usr/lib/firmware/a.bin")).is_ok());
        assert!(copy_shared(&lv, &t.path().join("third"), &list, &mut |_| {}).is_err());
    }

    /// The medium with an image whose manifest says `sums` for its files.
    #[test]
    fn many_files_are_copied_at_once_each_said_once_and_a_bad_one_stops_the_rest() {
        // ADR 0039: several threads copy; every file arrives checked, `each`
        // hears of each one once, and one changed file stops the copy with
        // its name, its half-written copy removed.
        let t = tempfile::tempdir().expect("temp dir");
        let (tg, lv) = (t.path().join("target"), t.path().join("live"));
        for i in 0..64u8 {
            let rel = format!("usr/lib/d{}/f{i}.bin", i % 5);
            put(&tg, &rel, &big(i));
            put(&lv, &rel, &big(i));
        }
        let list = dedup(&tg, &lv).unwrap_or_default();
        assert_eq!(list.len(), 64);
        let new = t.path().join("new");
        let mut heard = Vec::new();
        let r = copy_shared(&lv, &new, &list, &mut |s| heard.push(s.path.clone()));
        assert_eq!(r, Ok(64 * big(0).len() as u64));
        heard.sort();
        let mut want: Vec<String> = list.iter().map(|s| s.path.clone()).collect();
        want.sort();
        assert_eq!(heard, want);
        for s in &list {
            assert_eq!(
                std::fs::read(new.join(&s.path)).ok(),
                std::fs::read(lv.join(&s.path)).ok()
            );
        }
        put(&lv, "usr/lib/d0/f10.bin", &big(99));
        let other = t.path().join("other");
        let r = copy_shared(&lv, &other, &list, &mut |_| {});
        assert!(
            r.as_ref()
                .is_err_and(|e| e.starts_with("/usr/lib/d0/f10.bin: ") && e.contains("not the one")),
            "{r:?}"
        );
        assert!(!other.join("usr/lib/d0/f10.bin").exists());
    }

    fn medium_with_image(t: &Path, tamper: bool) {
        let mnt = t.join("run/archiso/bootmnt");
        put(&mnt, "simurvan/image/root.tar.zst", b"root");
        put(&mnt, "simurvan/image/boot.tar.zst", b"boot");
        let line = Shared::render_list(&[Shared {
            sha256: [1; 32],
            mode: 0o644,
            uid: 0,
            gid: 0,
            size: 20000,
            mtime: 1_790_247_835,
            mtime_nsec: 0,
            path: "usr/lib/firmware/a.bin".into(),
        }]);
        put(&mnt, "simurvan/image/shared.list", line.as_bytes());
        put(&mnt, "arch/x86_64/airootfs.sfs", b"sfs");
        let manifest =
            medium::write_manifest(simurvan_system::Arch::X86_64, &mnt).unwrap_or_default();
        if tamper {
            put(&mnt, "simurvan/image/root.tar.zst", b"evil");
        }
        put(&mnt, medium::MANIFEST, manifest.as_bytes());
        put(&mnt, medium::SIGNATURE, b"sig");
        put(t, medium::KEYRING.trim_start_matches('/'), b"key");
    }

    const VALID: &str = "[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG 0123456789ABCDEF0123456789ABCDEF01234567 2026-12-01 0 4 0 22 8 00 0123456789ABCDEF0123456789ABCDEF01234567\n";

    #[test]
    fn an_image_as_built_is_opened() {
        let t = tempfile::tempdir().expect("temp dir");
        medium_with_image(t.path(), false);
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default().ok("gpgv", VALID),
            arch: simurvan_system::Arch::X86_64,
        };
        let f = open(&m).expect("verified image").expect("image present");
        assert_eq!(f.shared.len(), 1);
        let staged = f.archive_dir();
        let stage_root = f.staged.path().to_owned();
        assert!(stage_root.starts_with(m.path("/run")));
        assert_eq!(
            stage_root.metadata().expect("staging folder").mode() & 0o077,
            0
        );
        for (archive, contents) in [(ROOT_TAR, b"root"), (BOOT_TAR, b"boot")] {
            let source = f.dir().join(archive);
            std::fs::remove_file(source).expect("remove original archive");
            assert_eq!(
                std::fs::read(staged.join(archive)).expect("read staged archive"),
                contents
            );
        }
        drop(f);
        assert!(!stage_root.exists());
    }

    #[test]
    fn a_changed_image_or_a_bad_signature_is_refused() {
        let t = tempfile::tempdir().expect("temp dir");
        medium_with_image(t.path(), true);
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default().ok("gpgv", VALID),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = open(&m);
        assert!(
            r.as_ref()
                .is_err_and(|e| e.contains("root.tar.zst is not as built")),
            "{r:?}"
        );
        let t = tempfile::tempdir().expect("temp dir");
        medium_with_image(t.path(), false);
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default().fail("gpgv", "BAD signature"),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(open(&m).is_err());
    }

    #[test]
    fn no_image_is_no_image() {
        let t = tempfile::tempdir().expect("temp dir");
        put(t.path(), "run/archiso/bootmnt/simurvan/medium.sha256", b"");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(matches!(open(&m), Ok(None)));
        assert!(!present(&m));
        assert_eq!(on_medium(&m), OnMedium::NoImage);
    }

    /// After copytoram, a medium that cannot be found again is said as
    /// such: never taken for an ISO without the image, which downloads.
    #[test]
    fn a_medium_not_found_again_is_not_an_iso_without_the_image() {
        let t = tempfile::tempdir().expect("temp dir");
        put(
            t.path(),
            "proc/cmdline",
            b"archisobasedir=arch archisosearchuuid=U1\n",
        );
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(matches!(on_medium(&m), OnMedium::NotFound(_)));
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
    }
}
