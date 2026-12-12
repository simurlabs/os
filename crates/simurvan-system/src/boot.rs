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
    let tmp = stage(from, to)?;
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

/// Whether `copy` holds exactly `names`, each byte for byte the same as in
/// `boot`.
fn same_files(boot: &Path, copy: &Path, names: &[String]) -> bool {
    kernel_files(copy).ok().as_deref() == Some(names)
        && names
            .iter()
            .all(|n| same_file(&boot.join(n), &copy.join(n)))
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
/// set. Every file that differs is staged (copied, synced, checked) before
/// any is replaced; then each is renamed into place, and kernel files `source`
/// does not have (a kernel the undone update added) are removed, except
/// ones a boot loader entry names. Running it again after an interruption
/// finishes the job. Returns the names restored.
///
/// # Errors
///
/// Fails when `source` holds no kernel or a copy fails. A failure while
/// staging leaves `/boot` untouched.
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
    let mut staged = Vec::with_capacity(names.len());
    for n in &names {
        // A file that is already right is not written again: on FAT a
        // rename over a file is what a power cut can damage (ADR 0010),
        // and a rollback finished at boot runs this a second time
        // (ADR 0094).
        if same_file(&source.join(n), &boot.join(n)) {
            continue;
        }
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
    // Files a boot entry names stay, systemd-boot's or Limine's (ADR 0021).
    let referenced: std::collections::BTreeSet<String> = entry_files(&boot)
        .into_iter()
        .chain(crate::limine::entry_files(&boot))
        .map(|(_, f)| f)
        .collect();
    for extra in kernel_files(&boot)? {
        if !names.contains(&extra) && !referenced.contains(&extra) {
            let p = boot.join(&extra);
            std::fs::remove_file(&p).map_err(io_err(&p))?;
        }
    }
    sync_dir(&boot)?;
    Ok(names)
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
    fn a_kernel_file_older_than_its_copy_is_not_read_again() {
        // audit SY-23: the pacman hook compared every kernel and initramfs
        // byte for byte after each transaction (hundreds of MB on eMMC).
        // A copy now carries its file's modification time; a file of the
        // same size and time, last written well before the copy was made,
        // cannot have been written since (any later write has a later
        // time, even on FAT's two-second clock), so it is not read.
        use std::time::{Duration, SystemTime};
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        write_boot(r, "k6.17");
        let hour_ago = SystemTime::now() - Duration::from_secs(3600);
        let src = r.join("boot/vmlinuz-linux");
        let touch = |p: &Path, when: SystemTime| {
            let f = std::fs::File::options().write(true).open(p);
            assert!(f.and_then(|f| f.set_modified(when)).is_ok());
        };
        touch(&src, hour_ago);
        assert!(backup(&m(r)).is_ok());
        let copy = r.join("var/lib/simurvan/boot/vmlinuz-linux");
        let mtime = |p: &Path| std::fs::metadata(p).and_then(|md| md.modified()).ok();
        assert_eq!(
            mtime(&copy),
            Some(hour_ago),
            "the copy keeps the file's time"
        );
        // Same size and time as the copy: not read (the bytes differ only
        // because the test wrote them behind the clock's back).
        assert!(std::fs::write(&src, "k6.99").is_ok());
        touch(&src, hour_ago);
        assert!(backup(&m(r)).is_ok());
        assert_eq!(read(&copy), "k6.17");
        // Written again (a new time): read, and copied.
        assert!(std::fs::write(&src, "k6.18").is_ok());
        assert!(backup(&m(r)).is_ok());
        assert_eq!(read(&copy), "k6.18");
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
