//! Kernel files in `/boot`, kept in step with the root snapshots.
//!
//! `/boot` is the FAT EFI partition: no snapshot sees it. A root restored
//! from a snapshot holds the kernel modules of its time, so it must also get
//! the kernel and initramfs of its time back, or the next boot fails to load
//! its modules. So the kernel files are copied into [`BACKUP_DIR`] (inside
//! `@`, so every snapshot carries them) after every pacman transaction, by a
//! pacman hook that runs after mkinitcpio, and before every update.

use crate::{Error, Exec, Machine, io_err};
use std::path::{Path, PathBuf};

/// Where the copy lives, inside the root subvolume.
pub const BACKUP_DIR: &str = "/var/lib/simurvan/boot";
/// The EFI partition.
pub const BOOT_DIR: &str = "/boot";

/// The files of `/boot` that belong to a kernel: the kernel itself, its
/// initramfs images and CPU microcode. Boot loader files are not included:
/// they do not change with a rollback. Names are matched exactly: these are
/// the names Arch's kernel packages and mkinitcpio write.
#[expect(
    clippy::case_sensitive_file_extension_comparisons,
    reason = "Arch writes these exact lowercase names"
)]
pub fn is_kernel_file(name: &str) -> bool {
    (name.starts_with("vmlinuz-") && !name.ends_with(".tmp"))
        || (name.starts_with("initramfs-") && name.ends_with(".img"))
        || name.ends_with("-ucode.img")
}

fn kernel_files(dir: &Path) -> Result<Vec<String>, Error> {
    let mut names: Vec<String> = std::fs::read_dir(dir)
        .map_err(io_err(dir))?
        .filter_map(Result::ok)
        .filter(|e| e.file_type().is_ok_and(|t| t.is_file()))
        .filter_map(|e| e.file_name().to_str().map(str::to_owned))
        .filter(|n| is_kernel_file(n))
        .collect();
    names.sort();
    Ok(names)
}

/// Copy `from` to `to` durably: write a temp file next to `to`, fsync,
/// check its length, rename over `to`. A failure never leaves `to` half
/// written.
fn copy_durable(from: &Path, to: &Path) -> Result<(), Error> {
    // Read before the bytes are: a write to `from` during the copy then
    // leaves it with a later time than the one the copy is given.
    let began = std::time::SystemTime::now();
    let modified = std::fs::metadata(from)
        .and_then(|md| md.modified())
        .map_err(io_err(from))?;
    let tmp = stage(from, to)?;
    if let Err(e) = keep_time(&tmp, modified, began) {
        let _ = std::fs::remove_file(&tmp);
        return Err(e);
    }
    let done = std::fs::rename(&tmp, to);
    if done.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    done.map_err(io_err(to))?;
    // The rename lives in the directory, and on FAT the size and first
    // cluster only reach the new entry with the file's own sync: without
    // both, a crash leaves the old name (pointing at freed clusters) or an
    // empty file.
    crate::settle_rename(to).map_err(io_err(to))
}

/// Copy `from` to the temp file beside `to`, synced and checked, and
/// return its path. `to` itself is not touched.
pub(crate) fn stage(from: &Path, to: &Path) -> Result<PathBuf, Error> {
    let name = to
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    let tmp = crate::temp_beside(to)?;
    let result = (|| {
        crate::fail_point(&format!("boot.copy:{name}"))?;
        let want = std::fs::metadata(from).map_err(io_err(from))?.len();
        let got = std::fs::copy(from, &tmp).map_err(io_err(&tmp))?;
        std::fs::File::open(&tmp)
            .and_then(|f| f.sync_all())
            .map_err(io_err(&tmp))?;
        let on_disk = std::fs::metadata(&tmp).map_err(io_err(&tmp))?.len();
        if got != want || on_disk != want {
            return Err(Error::Invalid(format!(
                "copy of {} is {on_disk} bytes, expected {want}",
                from.display()
            )));
        }
        Ok(())
    })();
    if let Err(e) = result {
        let _ = std::fs::remove_file(&tmp);
        return Err(e);
    }
    Ok(tmp)
}

pub(crate) fn sync_dir(dir: &Path) -> Result<(), Error> {
    std::fs::File::open(dir)
        .and_then(|d| d.sync_all())
        .map_err(io_err(dir))
}

/// The copy's siblings while it is being replaced.
fn swap_dirs(dest: &Path) -> Result<(PathBuf, PathBuf, PathBuf), Error> {
    let parent = dest
        .parent()
        .ok_or_else(|| Error::Invalid("backup dir has no parent".into()))?
        .to_owned();
    Ok((parent.join(".boot.new"), parent.join(".boot.old"), parent))
}

/// Finish or undo a replacement of the copy that a crash cut short, so the
/// last good copy is at `dest` again. A crash between the two renames of
/// [`backup`] leaves `dest` missing and the last good copy at `.boot.old`.
fn heal(dest: &Path) -> Result<(), Error> {
    let (fresh, old, parent) = swap_dirs(dest)?;
    if !dest.exists() && has_kernel(&old) {
        std::fs::rename(&old, dest).map_err(io_err(&old))?;
        sync_dir(&parent)?;
    }
    // Whatever is left is either a half-built copy or one already replaced.
    for d in [&fresh, &old] {
        if d.exists() {
            std::fs::remove_dir_all(d).map_err(io_err(d))?;
        }
    }
    Ok(())
}

/// Copy the kernel files of `/boot` into [`BACKUP_DIR`], replacing the
/// previous copy as a whole. The new copy is built and checked beside the
/// old one, then swapped in; the old one is removed only once the new one
/// is in place and synced. Interrupted anywhere, the last good copy
/// survives (see [`heal`], run first). Returns the names copied.
///
/// # Errors
///
/// Fails when `/boot` has no kernel (it is probably not mounted) or a copy
/// fails; the previous copy is then still in place.
pub fn backup<E: Exec>(m: &Machine<E>) -> Result<Vec<String>, Error> {
    let boot = m.path(BOOT_DIR);
    let names = kernel_files(&boot)?;
    if !names.iter().any(|n| n.starts_with("vmlinuz-")) {
        return Err(Error::Layout(format!(
            "{} has no kernel (vmlinuz-*): is the EFI partition mounted?",
            boot.display()
        )));
    }
    let dest = m.path(BACKUP_DIR);
    let (fresh, old, parent) = swap_dirs(&dest)?;
    std::fs::create_dir_all(&parent).map_err(io_err(&parent))?;
    heal(&dest)?;
    // Most transactions do not touch the kernel: then the copy stays as it
    // is (no rewrite, and no change for snapper to see).
    if same_files(&boot, &dest, &names) {
        return Ok(names);
    }
    std::fs::create_dir_all(&fresh).map_err(io_err(&fresh))?;
    let built = (|| {
        for n in &names {
            copy_durable(&boot.join(n), &fresh.join(n))?;
        }
        sync_dir(&fresh)
    })();
    if let Err(e) = built {
        let _ = std::fs::remove_dir_all(&fresh);
        return Err(e);
    }
    if dest.exists()
        && let Err(e) = crate::fail_point("boot.backup:retire")
            .and_then(|()| std::fs::rename(&dest, &old).map_err(io_err(&dest)))
    {
        let _ = std::fs::remove_dir_all(&fresh);
        return Err(e);
    }
    if let Err(e) = crate::fail_point("boot.backup:install")
        .and_then(|()| std::fs::rename(&fresh, &dest).map_err(io_err(&dest)))
    {
        // Put the last good copy back before reporting.
        if old.exists() {
            let _ = std::fs::rename(&old, &dest);
        }
        let _ = std::fs::remove_dir_all(&fresh);
        let _ = sync_dir(&parent);
        return Err(e);
    }
    sync_dir(&parent)?;
    if old.exists() {
        let _ = std::fs::remove_dir_all(&old);
    }
    Ok(names)
}

/// Whether two files have the same bytes.
pub(crate) fn same_file(a: &Path, b: &Path) -> bool {
    use std::io::Read;
    let same = || -> std::io::Result<bool> {
        if std::fs::metadata(a)?.len() != std::fs::metadata(b)?.len() {
            return Ok(false);
        }
        let (mut fa, mut fb) = (std::fs::File::open(a)?, std::fs::File::open(b)?);
        let (mut ba, mut bb) = (vec![0u8; 1 << 20], vec![0u8; 1 << 20]);
        loop {
            let n = fa.read(&mut ba)?;
            if n == 0 {
                return Ok(true);
            }
            fb.read_exact(&mut bb[..n])?;
            if ba[..n] != bb[..n] {
                return Ok(false);
            }
        }
    };
    same().unwrap_or(false)
}

/// The coarsest time a file system Simurvan copies kernels from keeps:
/// FAT's, 2 seconds (`/boot` is the EFI partition, ADR 0010).
const TIME_GRAIN: std::time::Duration = std::time::Duration::from_secs(2);

/// Give the copy `copy` its source's modification time `modified`, when
/// that time was more than [`TIME_GRAIN`] before the copy `began`: no
/// later write to the source can then be stamped with it, so a source
/// that still has it is the bytes that were copied ([`unchanged_since_copy`]).
/// A source written within the grain of the copy keeps the copy's own time,
/// and the next comparison reads both (as git treats a "racily clean"
/// file in its index).
fn keep_time(
    copy: &Path,
    modified: std::time::SystemTime,
    began: std::time::SystemTime,
) -> Result<(), Error> {
    if modified.checked_add(TIME_GRAIN).is_none_or(|t| t >= began) {
        return Ok(());
    }
    std::fs::OpenOptions::new()
        .write(true)
        .open(copy)
        .and_then(|f| f.set_modified(modified))
        .map_err(io_err(copy))
}

/// Whether `copy`, made by [`copy_durable`] from `source`, still holds
/// `source`'s bytes by what the two say of themselves: the same size and
/// the same modification time, given to the copy on purpose
/// ([`keep_time`]), which shows as its inode's change time (ctime) at
/// least [`TIME_GRAIN`] after that time. A copy that kept its own time can
/// share the source's by chance (the kernel stamps both from a clock that
/// moves in ticks), so such a copy is never trusted this way. Nothing is
/// read, so most pacman transactions (which do not touch the kernel) no
/// longer read every kernel and initramfs twice (audit SY-23).
fn unchanged_since_copy(source: &Path, copy: &Path) -> bool {
    use std::os::unix::fs::MetadataExt;
    let (Ok(s), Ok(c)) = (std::fs::metadata(source), std::fs::metadata(copy)) else {
        return false;
    };
    let (Ok(s_time), Ok(c_time)) = (s.modified(), c.modified()) else {
        return false;
    };
    let changed = u64::try_from(c.ctime())
        .ok()
        .zip(u32::try_from(c.ctime_nsec()).ok());
    let given = changed
        .and_then(|(secs, nanos)| {
            std::time::UNIX_EPOCH.checked_add(std::time::Duration::new(secs, nanos))
        })
        .zip(c_time.checked_add(TIME_GRAIN))
        .is_some_and(|(changed, grain_later)| grain_later <= changed);
    s.len() == c.len() && s_time == c_time && given
}

/// Whether `copy` holds exactly `names`, each the same as in `boot`: by
/// size and time when the copy kept its source's time
/// ([`unchanged_since_copy`]), else byte for byte. A copy found the same
/// byte for byte is given its source's time then, when it can be
/// ([`keep_time`]), so the next transaction need not read it again.
fn same_files(boot: &Path, copy: &Path, names: &[String]) -> bool {
    kernel_files(copy).ok().as_deref() == Some(names)
        && names.iter().all(|n| {
            let (b, c) = (boot.join(n), copy.join(n));
            if unchanged_since_copy(&b, &c) {
                return true;
            }
            let began = std::time::SystemTime::now();
            let modified = std::fs::metadata(&b).and_then(|md| md.modified());
            let same = same_file(&b, &c);
            if let (true, Ok(t)) = (same, modified) {
                // A time it cannot be given only means reading it again.
                let _ = keep_time(&c, t, began);
            }
            same
        })
}

/// The kernel copy to restore from under `root` (a mounted snapshot, a
/// restored root, or the live system): [`BACKUP_DIR`], or the previous copy
/// when the snapshot was taken in the middle of replacing it.
pub fn source_in(root: &Path) -> PathBuf {
    let dir = backup_dir_in(root);
    if has_kernel(&dir) {
        return dir;
    }
    let old = dir.with_file_name(".boot.old");
    if has_kernel(&old) { old } else { dir }
}

/// Files the boot loader entries name (`linux`, `initrd`, `efi` lines),
/// relative to `/boot`.
pub fn entry_files(boot: &Path) -> Vec<(String, String)> {
    let mut out = Vec::new();
    let Ok(d) = std::fs::read_dir(boot.join("loader/entries")) else {
        return out;
    };
    let mut entries: Vec<_> = d.filter_map(Result::ok).map(|e| e.path()).collect();
    entries.sort();
    for p in entries {
        if p.extension().is_none_or(|x| x != "conf") {
            continue;
        }
        let name = p
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default();
        let text = std::fs::read_to_string(&p).unwrap_or_default();
        for line in text.lines() {
            let mut f = line.split_whitespace();
            if let (Some("linux" | "initrd" | "efi"), Some(file)) = (f.next(), f.next()) {
                out.push((name.clone(), file.trim_start_matches('/').to_owned()));
            }
        }
    }
    out
}

/// Put the kernel files from `source` (a [`BACKUP_DIR`], inside a snapshot or
/// a restored root) back into `/boot`, so `/boot` holds exactly that kernel
/// set: kernel files `source` does not have (a kernel the undone update
/// added) are removed, except ones a boot loader entry names. Running it
/// again after an interruption finishes the job. Returns the names
/// restored.
///
/// How depends on what boots meanwhile (ADR 0155). With the update fallback
/// armed, the default entry boots its own copy, so `/boot`'s set may be
/// half one and half the other: the files `source` does not have go first,
/// then each changed file is removed and its copy staged and renamed in its
/// place, the one that frees the most room first. That needs no more room
/// on the EFI partition than the larger of the two sets, where staging
/// every file first needs room for both (audit RX-SY-5). Without it,
/// `/boot`'s set is what boots: every file that differs is staged (copied,
/// synced, checked) before any is replaced, then each is renamed.
///
/// # Errors
///
/// Fails when `source` holds no kernel or a copy fails. Without the
/// fallback armed, a failure while staging leaves `/boot` untouched.
pub fn restore_from<E: Exec>(m: &Machine<E>, source: &Path) -> Result<Vec<String>, Error> {
    let names = kernel_files(source)?;
    if !names.iter().any(|n| n.starts_with("vmlinuz-")) {
        return Err(Error::Layout(format!(
            "{} holds no kernel to restore",
            source.display()
        )));
    }
    let boot = m.path(BOOT_DIR);
    crate::sweep_stale_temps(m);
    // A file that is already right is not written again: on FAT a rename
    // over a file is what a power cut can damage (ADR 0010), and a rollback
    // finished at boot runs this a second time (ADR 0094).
    let mut changed: Vec<&String> = names
        .iter()
        .filter(|n| !same_file(&source.join(n), &boot.join(n)))
        .collect();
    if crate::fallback::is_armed(m) {
        remove_others(&boot, &names)?;
        let len = |p: &Path| std::fs::metadata(p).map_or(0, |md| i128::from(md.len()));
        changed.sort_by_key(|n| len(&source.join(n)) - len(&boot.join(n)));
        for n in changed {
            let to = boot.join(n);
            if to.exists() {
                std::fs::remove_file(&to).map_err(io_err(&to))?;
            }
            let tmp = stage(&source.join(n), &to)?;
            crate::fail_point("boot.restore:install")?;
            std::fs::rename(&tmp, &to).map_err(io_err(&to))?;
            crate::settle_rename(&to).map_err(io_err(&to))?;
        }
    } else {
        let mut staged = Vec::with_capacity(changed.len());
        for n in changed {
            match stage(&source.join(n), &boot.join(n)) {
                Ok(tmp) => staged.push((tmp, boot.join(n))),
                Err(e) => {
                    for (tmp, _) in &staged {
                        let _ = std::fs::remove_file(tmp);
                    }
                    return Err(e);
                }
            }
        }
        for (tmp, to) in &staged {
            crate::fail_point("boot.restore:install")?;
            std::fs::rename(tmp, to).map_err(io_err(to))?;
            crate::settle_rename(to).map_err(io_err(to))?;
        }
        remove_others(&boot, &names)?;
    }
    sync_dir(&boot)?;
    Ok(names)
}

/// Remove the kernel files in `boot` that are not among `names`, except
/// ones a boot entry names, systemd-boot's or Limine's (ADR 0021).
fn remove_others(boot: &Path, names: &[String]) -> Result<(), Error> {
    let referenced: std::collections::BTreeSet<String> = entry_files(boot)
        .into_iter()
        .chain(crate::limine::entry_files(boot))
        .map(|(_, f)| f)
        .collect();
    for extra in kernel_files(boot)? {
        if !names.contains(&extra) && !referenced.contains(&extra) {
            let p = boot.join(&extra);
            std::fs::remove_file(&p).map_err(io_err(&p))?;
        }
    }
    Ok(())
}

/// Whether `dir` holds a kernel (`vmlinuz-*`).
pub fn has_kernel(dir: &Path) -> bool {
    std::fs::read_dir(dir).is_ok_and(|d| {
        d.filter_map(Result::ok)
            .any(|e| e.file_name().to_string_lossy().starts_with("vmlinuz-"))
    })
}

/// [`BACKUP_DIR`] under another root (a mounted snapshot or subvolume).
pub fn backup_dir_in(root: &Path) -> PathBuf {
    root.join(BACKUP_DIR.trim_start_matches('/'))
}

#[cfg(test)]
pub(crate) mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::fake::Script;

    pub fn write_boot(t: &Path, kernel: &str) {
        let b = t.join("boot");
        assert!(std::fs::create_dir_all(b.join("loader/entries")).is_ok());
        for (n, s) in [
            ("vmlinuz-linux", kernel),
            ("initramfs-linux.img", kernel),
            ("initramfs-linux-fallback.img", kernel),
            ("amd-ucode.img", "ucode"),
            ("loader/entries/arch.conf", "entry"),
        ] {
            assert!(std::fs::write(b.join(n), s).is_ok());
        }
    }

    fn m(t: &Path) -> Machine<Script> {
        Machine {
            root: t.to_owned(),
            exec: Script::default(),
            arch: crate::Arch::X86_64,
        }
    }

    #[test]
    fn picks_kernel_files_only() {
        assert!(is_kernel_file("vmlinuz-linux-lts"));
        assert!(is_kernel_file("initramfs-linux-fallback.img"));
        assert!(is_kernel_file("intel-ucode.img"));
        assert!(!is_kernel_file("loader.conf"));
        assert!(!is_kernel_file("EFI"));
    }

    #[test]
    fn backup_then_restore_round_trips() {
        let t = tempfile::tempdir().expect("temp dir");
        write_boot(t.path(), "k6.17");
        let got = backup(&m(t.path())).unwrap_or_default();
        assert_eq!(
            got,
            [
                "amd-ucode.img",
                "initramfs-linux-fallback.img",
                "initramfs-linux.img",
                "vmlinuz-linux"
            ]
        );
        // An update replaces the kernel; the backup is taken again later.
        write_boot(t.path(), "k6.18");
        let src = backup_dir_in(t.path());
        assert_eq!(
            std::fs::read_to_string(src.join("vmlinuz-linux"))
                .ok()
                .as_deref(),
            Some("k6.17")
        );
        assert!(restore_from(&m(t.path()), &src).is_ok());
        assert_eq!(
            std::fs::read_to_string(t.path().join("boot/vmlinuz-linux"))
                .ok()
                .as_deref(),
            Some("k6.17")
        );
        assert_eq!(
            std::fs::read_to_string(t.path().join("boot/loader/entries/arch.conf"))
                .ok()
                .as_deref(),
            Some("entry")
        );
        // Backing up again replaces the whole copy and leaves no temp dirs.
        assert!(backup(&m(t.path())).is_ok());
        let left: Vec<_> = std::fs::read_dir(t.path().join("var/lib/simurvan"))
            .map(|d| d.filter_map(Result::ok).map(|e| e.file_name()).collect())
            .unwrap_or_default();
        assert_eq!(left, vec![std::ffi::OsString::from("boot")]);
    }

    /// Set `p`'s modification time `secs` seconds into the past.
    fn age(p: &Path, secs: u64) {
        let t = std::time::SystemTime::now() - std::time::Duration::from_secs(secs);
        let f = std::fs::OpenOptions::new()
            .write(true)
            .open(p)
            .expect("open");
        assert!(f.set_modified(t).is_ok());
    }

    fn age_boot(t: &Path, secs: u64) {
        for n in names_in(&t.join("boot")) {
            if is_kernel_file(&n) {
                age(&t.join("boot").join(n), secs);
            }
        }
    }

    fn modified(p: &Path) -> Option<std::time::SystemTime> {
        std::fs::metadata(p).and_then(|m| m.modified()).ok()
    }

    #[test]
    fn a_kernel_with_its_copys_size_and_time_is_not_read_again() {
        let t = tempfile::tempdir().expect("temp dir");
        write_boot(t.path(), "k6.17");
        age_boot(t.path(), 3600);
        assert!(backup(&m(t.path())).is_ok());
        let copy = backup_dir_in(t.path()).join("vmlinuz-linux");
        let boot = t.path().join("boot/vmlinuz-linux");
        assert_eq!(
            modified(&copy),
            modified(&boot),
            "the copy keeps the kernel's time"
        );
        // Bytes changed behind the copy's back, size and time kept: only a
        // read would see them, and an unchanged kernel is not read.
        let kept = modified(&copy).expect("time");
        assert!(std::fs::write(&copy, "XXXXX").is_ok());
        let f = std::fs::OpenOptions::new()
            .write(true)
            .open(&copy)
            .expect("open");
        assert!(f.set_modified(kept).is_ok());
        assert!(backup(&m(t.path())).is_ok());
        assert_eq!(read(&copy), "XXXXX");
    }

    #[test]
    fn a_kernel_written_within_the_time_grain_of_its_copy_is_compared_byte_for_byte() {
        let t = tempfile::tempdir().expect("temp dir");
        write_boot(t.path(), "k6.17");
        assert!(backup(&m(t.path())).is_ok());
        let copy = backup_dir_in(t.path()).join("vmlinuz-linux");
        let boot = t.path().join("boot/vmlinuz-linux");
        assert!(
            !unchanged_since_copy(&boot, &copy),
            "a fresh kernel's copy is not trusted by its time"
        );
        // Rewritten in the same grain, same size, same time: still copied.
        let was = modified(&boot).expect("time");
        assert!(std::fs::write(&boot, "k6.18").is_ok());
        let f = std::fs::OpenOptions::new()
            .write(true)
            .open(&boot)
            .expect("open");
        assert!(f.set_modified(was).is_ok());
        assert!(backup(&m(t.path())).is_ok());
        assert_eq!(read(&copy), "k6.18");
    }

    #[test]
    fn a_kernel_changed_after_its_copy_is_copied_again_and_a_same_one_gets_its_time() {
        let t = tempfile::tempdir().expect("temp dir");
        write_boot(t.path(), "k6.17");
        assert!(backup(&m(t.path())).is_ok());
        let copy = backup_dir_in(t.path()).join("vmlinuz-linux");
        let boot = t.path().join("boot/vmlinuz-linux");
        // Read byte for byte once its time is old enough, then given it.
        age_boot(t.path(), 3600);
        assert!(backup(&m(t.path())).is_ok());
        assert_eq!(modified(&copy), modified(&boot));
        // A new kernel of the same size has a new time: copied.
        assert!(std::fs::write(&boot, "k6.18").is_ok());
        assert!(backup(&m(t.path())).is_ok());
        assert_eq!(read(&copy), "k6.18");
    }

    #[test]
    fn refuses_an_empty_boot() {
        let t = tempfile::tempdir().expect("temp dir");
        assert!(std::fs::create_dir_all(t.path().join("boot")).is_ok());
        assert!(matches!(backup(&m(t.path())), Err(Error::Layout(_))));
        assert!(matches!(
            restore_from(&m(t.path()), &t.path().join("boot")),
            Err(Error::Layout(_))
        ));
    }

    fn read(p: &Path) -> String {
        std::fs::read_to_string(p).unwrap_or_default()
    }

    fn names_in(dir: &Path) -> Vec<String> {
        let mut v: Vec<String> = std::fs::read_dir(dir)
            .map(|d| {
                d.filter_map(Result::ok)
                    .map(|e| e.file_name().to_string_lossy().into_owned())
                    .collect()
            })
            .unwrap_or_default();
        v.sort();
        v
    }

    /// A machine whose copy holds k6.17 while /boot holds k6.18.
    fn copied_then_upgraded() -> Option<tempfile::TempDir> {
        let t = tempfile::tempdir().ok()?;
        write_boot(t.path(), "k6.17");
        backup(&m(t.path())).ok()?;
        write_boot(t.path(), "k6.18");
        Some(t)
    }

    #[test]
    fn a_crash_between_the_two_renames_loses_nothing() {
        let t = copied_then_upgraded().expect("test fixture");
        let r = t.path();
        let lib = r.join("var/lib/simurvan");
        // The state on disk after power is lost between `dest -> .boot.old`
        // and `.boot.new -> dest`.
        assert!(std::fs::rename(lib.join("boot"), lib.join(".boot.old")).is_ok());
        assert!(std::fs::create_dir_all(lib.join(".boot.new")).is_ok());
        assert!(std::fs::write(lib.join(".boot.new/vmlinuz-linux"), "k6.1").is_ok());
        // A snapshot taken in that state still restores the good copy.
        assert_eq!(source_in(r), lib.join(".boot.old"));
        // The next backup heals first, then replaces the copy.
        assert!(backup(&m(r)).is_ok());
        assert_eq!(names_in(&lib), ["boot"]);
        assert_eq!(read(&lib.join("boot/vmlinuz-linux")), "k6.18");
        assert_eq!(source_in(r), lib.join("boot"));
    }

    #[test]
    fn a_failure_at_any_backup_step_keeps_the_previous_copy() {
        for point in [
            "boot.copy:initramfs-linux.img",
            "boot.backup:retire",
            "boot.backup:install",
        ] {
            let t = copied_then_upgraded().expect("test fixture");
            let r = t.path();
            crate::failpoint::arm(point);
            assert!(backup(&m(r)).is_err(), "{point}");
            crate::failpoint::disarm_all();
            let lib = r.join("var/lib/simurvan");
            assert_eq!(names_in(&lib), ["boot"], "{point}");
            assert_eq!(read(&lib.join("boot/vmlinuz-linux")), "k6.17", "{point}");
            assert_eq!(names_in(&lib.join("boot")).len(), 4, "{point}");
        }
    }

    #[test]
    fn a_failed_restore_while_staging_leaves_boot_untouched() {
        let t = copied_then_upgraded().expect("test fixture");
        let r = t.path();
        let before = names_in(&r.join("boot"));
        crate::failpoint::arm("boot.copy:vmlinuz-linux");
        assert!(restore_from(&m(r), &backup_dir_in(r)).is_err());
        crate::failpoint::disarm_all();
        assert_eq!(names_in(&r.join("boot")), before, "no temp file left");
        for f in ["vmlinuz-linux", "initramfs-linux.img"] {
            assert_eq!(read(&r.join("boot").join(f)), "k6.18");
        }
    }

    #[test]
    fn an_interrupted_restore_finishes_when_run_again() {
        let t = copied_then_upgraded().expect("test fixture");
        let r = t.path();
        crate::failpoint::arm("boot.restore:install");
        assert!(restore_from(&m(r), &backup_dir_in(r)).is_err());
        crate::failpoint::disarm_all();
        assert!(restore_from(&m(r), &backup_dir_in(r)).is_ok());
        let names = names_in(&r.join("boot"));
        assert!(!names.iter().any(|n| n.contains(".simurvan.")), "{names:?}");
        for f in [
            "vmlinuz-linux",
            "initramfs-linux.img",
            "initramfs-linux-fallback.img",
        ] {
            assert_eq!(read(&r.join("boot").join(f)), "k6.17", "{f}");
        }
        // And once more: restoring is idempotent.
        assert!(restore_from(&m(r), &backup_dir_in(r)).is_ok());
        assert_eq!(names_in(&r.join("boot")), names);
    }

    /// The bytes of every file under `dir`: what it takes on the EFI
    /// partition, give or take the clusters.
    fn bytes_in(dir: &Path) -> u64 {
        std::fs::read_dir(dir).map_or(0, |d| {
            d.filter_map(Result::ok)
                .map(|e| match e.file_type() {
                    Ok(k) if k.is_dir() => bytes_in(&e.path()),
                    _ => e.metadata().map_or(0, |md| md.len()),
                })
                .sum()
        })
    }

    /// Kernel files of the given sizes, each filled with `fill`.
    fn kernel_set(boot: &Path, sizes: [usize; 3], fill: u8) {
        for (n, len) in [
            "vmlinuz-linux",
            "initramfs-linux.img",
            "initramfs-linux-fallback.img",
        ]
        .into_iter()
        .zip(sizes)
        {
            assert!(std::fs::write(boot.join(n), vec![fill; len]).is_ok());
        }
    }

    /// A machine whose copy holds one kernel set while /boot holds another
    /// of the same total size, files grown and shrunk; with the update
    /// fallback the default entry when `armed`.
    fn upgraded_with_sizes(armed: bool) -> Option<tempfile::TempDir> {
        let t = tempfile::tempdir().ok()?;
        let b = t.path().join("boot");
        write_boot(t.path(), "k6.17");
        kernel_set(&b, [1000, 2000, 3000], b'o');
        backup(&m(t.path())).ok()?;
        kernel_set(&b, [1100, 3000, 1900], b'n');
        if armed {
            let marker = t
                .path()
                .join(crate::fallback::ARMED.trim_start_matches('/'));
            std::fs::create_dir_all(marker.parent()?).ok()?;
            std::fs::write(&marker, "simurvan-fallback.conf\n").ok()?;
        }
        Some(t)
    }

    #[test]
    fn an_undo_with_the_fallback_armed_never_needs_room_for_two_kernel_sets() {
        // ADR 0155 (audit RX-SY-5): an EFI partition full after the update
        // has room for the kernel set from before it, not for both at once.
        let t = upgraded_with_sizes(true).expect("test fixture");
        let r = t.path();
        let b = r.join("boot");
        let src = backup_dir_in(r);
        // Both sets are 6000 bytes: the partition is as full before the
        // restore as after it.
        let room = bytes_in(&b);
        let seen = std::rc::Rc::new(std::cell::RefCell::new(Vec::new()));
        for n in [
            "vmlinuz-linux",
            "initramfs-linux.img",
            "initramfs-linux-fallback.img",
        ] {
            let (seen, b) = (seen.clone(), b.clone());
            let len = std::fs::metadata(src.join(n)).map_or(0, |md| md.len());
            crate::failpoint::meanwhile(&format!("boot.copy:{n}"), move || {
                seen.borrow_mut().push((n, bytes_in(&b) + len));
            });
        }
        let restored = restore_from(&m(r), &src);
        crate::failpoint::disarm_all();
        assert!(restored.is_ok(), "{restored:?}");
        let seen = seen.borrow();
        assert_eq!(seen.len(), 3, "{seen:?}");
        for (n, need) in seen.iter() {
            assert!(
                *need <= room,
                "{n} needed {need} bytes on an EFI partition of {room}: {seen:?}"
            );
        }
        for (n, len) in [
            ("vmlinuz-linux", 1000),
            ("initramfs-linux.img", 2000),
            ("initramfs-linux-fallback.img", 3000),
        ] {
            assert_eq!(std::fs::read(b.join(n)).ok(), Some(vec![b'o'; len]), "{n}");
        }
        assert_eq!(bytes_in(&b), room);
    }

    #[test]
    fn an_undo_with_the_fallback_armed_stopped_anywhere_finishes_when_run_again() {
        for point in [
            "boot.copy:vmlinuz-linux",
            "boot.copy:initramfs-linux.img",
            "boot.copy:initramfs-linux-fallback.img",
            "boot.restore:install",
        ] {
            for nth in 1..=3 {
                let t = upgraded_with_sizes(true).expect("test fixture");
                let r = t.path();
                crate::failpoint::arm_nth(point, nth);
                let _ = restore_from(&m(r), &backup_dir_in(r));
                crate::failpoint::disarm_all();
                assert!(
                    restore_from(&m(r), &backup_dir_in(r)).is_ok(),
                    "{point} {nth}"
                );
                let b = r.join("boot");
                let names = names_in(&b);
                assert!(
                    !names.iter().any(|n| n.contains(".simurvan")),
                    "{point} {nth}: {names:?}"
                );
                for (n, len) in [
                    ("vmlinuz-linux", 1000),
                    ("initramfs-linux.img", 2000),
                    ("initramfs-linux-fallback.img", 3000),
                ] {
                    assert_eq!(
                        std::fs::read(b.join(n)).ok(),
                        Some(vec![b'o'; len]),
                        "{point} {nth}: {n}"
                    );
                }
            }
        }
    }

    #[test]
    fn without_the_fallback_armed_a_failed_restore_still_leaves_boot_untouched() {
        let t = upgraded_with_sizes(false).expect("test fixture");
        let r = t.path();
        crate::failpoint::arm("boot.copy:initramfs-linux-fallback.img");
        assert!(restore_from(&m(r), &backup_dir_in(r)).is_err());
        crate::failpoint::disarm_all();
        assert_eq!(
            std::fs::read(r.join("boot/initramfs-linux.img")).ok(),
            Some(vec![b'n'; 3000])
        );
    }

    #[test]
    fn restore_removes_kernels_the_snapshot_did_not_have() {
        let t = copied_then_upgraded().expect("test fixture");
        let r = t.path();
        let b = r.join("boot");
        // The update added linux-lts; one entry boots linux-zen, kept.
        for f in [
            "vmlinuz-linux-lts",
            "initramfs-linux-lts.img",
            "vmlinuz-linux-zen",
        ] {
            assert!(std::fs::write(b.join(f), "new").is_ok());
        }
        assert!(
            std::fs::write(
                b.join("loader/entries/zen.conf"),
                "title zen\nlinux /vmlinuz-linux-zen\ninitrd /amd-ucode.img\n"
            )
            .is_ok()
        );
        assert!(restore_from(&m(r), &backup_dir_in(r)).is_ok());
        let names = names_in(&b);
        assert!(!names.contains(&"vmlinuz-linux-lts".to_owned()));
        assert!(!names.contains(&"initramfs-linux-lts.img".to_owned()));
        assert!(names.contains(&"vmlinuz-linux-zen".to_owned()));
        assert!(names.contains(&"loader".to_owned()));
    }

    #[test]
    fn an_unchanged_boot_is_not_copied_again() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        write_boot(r, "k6.17");
        assert!(backup(&m(r)).is_ok());
        let copy = r.join("var/lib/simurvan/boot/vmlinuz-linux");
        let ino = |p: &Path| {
            use std::os::unix::fs::MetadataExt;
            std::fs::metadata(p).map(|md| md.ino()).ok()
        };
        let first = ino(&copy);
        assert!(backup(&m(r)).is_ok());
        assert_eq!(ino(&copy), first, "identical files must not be rewritten");
        // Same size, different bytes: copied.
        write_boot(r, "k6.18");
        assert!(backup(&m(r)).is_ok());
        assert_eq!(read(&copy), "k6.18");
        // A file gone from /boot: copied.
        assert!(std::fs::remove_file(r.join("boot/amd-ucode.img")).is_ok());
        assert!(backup(&m(r)).is_ok());
        assert!(!r.join("var/lib/simurvan/boot/amd-ucode.img").exists());
    }

    #[test]
    fn reads_the_files_boot_entries_name() {
        let t = tempfile::tempdir().expect("temp dir");
        let e = t.path().join("loader/entries");
        assert!(std::fs::create_dir_all(&e).is_ok());
        assert!(
            std::fs::write(
                e.join("arch.conf"),
                "title Arch\nlinux   /vmlinuz-linux\ninitrd  /amd-ucode.img\ninitrd /initramfs-linux.img\noptions root=x\n"
            )
            .is_ok()
        );
        assert!(std::fs::write(e.join("notes.txt"), "linux /nope").is_ok());
        let got: Vec<String> = entry_files(t.path()).into_iter().map(|(_, f)| f).collect();
        assert_eq!(
            got,
            ["vmlinuz-linux", "amd-ucode.img", "initramfs-linux.img"]
        );
    }
}
