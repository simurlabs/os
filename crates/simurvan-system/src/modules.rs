//! The previous kernel's modules (ADR 0021, amendment of 2026-11-30).
//!
//! A kernel package update removes `/usr/lib/modules/<old version>`. The
//! slot that boots the previous kernel (a failed trial, a cut-off update,
//! the menu) then starts a kernel whose modules are gone: it reaches the
//! root file system on its initramfs, and then has no network, no sound,
//! no GPU driver, no USB storage. So the modules of every installed kernel
//! are copied aside before a transaction that removes them ([`save`], a
//! `PreTransaction` pacman hook) and put back after it ([`restore`], a
//! `PostTransaction` hook), as a directory no package owns, without its
//! `pkgbase` (it is not an installed kernel: nothing builds an initramfs
//! for it, the health check does not count it) and with [`KEPT_MARK`].
//! [`prune`] removes a kept directory once no kernel Limine can start
//! (current entry, both slots, fallback) and not the running kernel is of
//! its version.
//!
//! A kept directory is files no package owns at the very paths a package
//! of that release has: pacman refuses to install that release again
//! (`exists in filesystem`), before any hook can step in. That happens
//! when the release comes back (a downgrade to it, then the update to the
//! same release again). So `simurvan update` moves such a directory aside
//! for the transaction ([`stash_for`]) and puts it back if the release is
//! still not installed after it ([`unstash`]).
//!
//! Only on a machine that boots through Limine (elsewhere nothing starts
//! a removed kernel, and nothing could tell when its copy may go).
//!
//! The copy is a reflink on btrfs (Simurvan's root): it costs no space
//! until the files differ. Snapshots need nothing from this: each one
//! carries its own modules.

use crate::{Error, Exec, Machine, io_err};
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};

/// Where the kernels' modules are.
pub const MODULES: &str = "/usr/lib/modules";
/// Copies made before a transaction, until it is over.
pub const KEEP: &str = "/usr/lib/modules/.simurvan-keep";
/// In a kept directory: it is a copy of a removed kernel's modules.
pub const KEPT_MARK: &str = ".simurvan-kept";
/// In a kept directory: the package (`pkgbase`) the kernel came from.
pub const KEPT_PKGBASE: &str = ".simurvan-pkgbase";
/// Kept directories moved out of pacman's way for one transaction that
/// installs that very release again ([`stash_for`], [`unstash`]).
pub const STASH: &str = "/usr/lib/modules/.simurvan-stash";

/// What a transaction did to the modules.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct Kept {
    /// Versions whose directory was gone and is back as a kept copy.
    pub restored: Vec<String>,
    /// Kept directories removed: no bootable kernel needs them.
    pub pruned: Vec<String>,
}

fn version_dirs(dir: &Path) -> Vec<(String, PathBuf)> {
    let mut v: Vec<(String, PathBuf)> = std::fs::read_dir(dir)
        .map(|d| {
            d.filter_map(Result::ok)
                .filter(|e| e.file_type().is_ok_and(|t| t.is_dir()))
                .map(|e| (e.file_name().to_string_lossy().into_owned(), e.path()))
                .filter(|(n, _)| !n.starts_with('.'))
                .collect()
        })
        .unwrap_or_default();
    v.sort();
    v
}

/// A package's kernel: its directory names the package (`pkgbase`).
fn owned(dir: &Path) -> bool {
    dir.join("pkgbase").is_file()
}

/// Whether `/usr/lib/modules/<version>` is a kept copy rather than an
/// installed kernel.
pub fn is_kept<E: Exec>(m: &Machine<E>, version: &str) -> bool {
    m.path(MODULES).join(version).join(KEPT_MARK).exists()
}

fn cp<E: Exec>(m: &Machine<E>, from: &Path, to: &Path, no_clobber: bool) -> Result<(), Error> {
    let (f, t) = (from.to_string_lossy(), to.to_string_lossy());
    let mut args = vec!["-a", "--reflink=auto"];
    if no_clobber {
        args.push("-n");
    }
    args.extend([f.as_ref(), t.as_ref()]);
    m.exec.output("cp", &args).map(|_| ())
}

/// Before a transaction that upgrades or removes a kernel: copy the modules
/// of every installed kernel aside. Returns the versions copied.
///
/// Copies already in [`KEEP`] are what a [`restore`] that failed left, and
/// may be the only copy of a removed kernel's modules, the ones a slot's
/// kernel needs: they are put back first, as [`restore`] would have, and
/// only then is [`KEEP`] used again (audit SY-12).
///
/// # Errors
///
/// Fails when a copy fails; pacman then stops before it changes anything
/// (the hook has `AbortOnFail`), with the partial copy removed. Fails too,
/// before copying anything, when a copy left by an earlier transaction
/// cannot be put back; it stays in [`KEEP`].
pub fn save<E: Exec>(m: &Machine<E>) -> Result<Vec<String>, Error> {
    let keep = m.path(KEEP);
    // Only Limine's slots start a kernel whose package is gone, and only
    // there can [`prune`] tell when a copy is no longer needed.
    if !crate::limine::configured(m) {
        return Ok(Vec::new());
    }
    if keep.exists() {
        put_back(m).map_err(|e| {
            Error::Invalid(format!(
                "{} holds modules an earlier kernel transaction saved and could not put back ({e}); they may be the only copy a kernel Limine can still start needs, so nothing was changed. Free space or fix the cause, then run the transaction again",
                keep.display()
            ))
        })?;
    }
    let mut saved = Vec::new();
    for (ver, dir) in version_dirs(&m.path(MODULES)) {
        if !owned(&dir) {
            continue;
        }
        std::fs::create_dir_all(&keep).map_err(io_err(&keep))?;
        let to = keep.join(&ver);
        crate::fail_point(&format!("modules.save:{ver}"))
            .and_then(|()| cp(m, &dir, &to, false))
            .inspect_err(|_| {
                let _ = std::fs::remove_dir_all(&keep);
            })?;
        saved.push(ver);
    }
    Ok(saved)
}

/// After the transaction: a kernel whose package went away gets its
/// modules back as a kept copy; the copies of kernels still installed are
/// dropped. Then [`prune`].
///
/// # Errors
///
/// Fails when a copy cannot be put back; the copies stay in [`KEEP`], and
/// the next [`save`] puts them back before anything else.
pub fn restore<E: Exec>(m: &Machine<E>) -> Result<Kept, Error> {
    let restored = put_back(m)?;
    Ok(Kept {
        restored,
        pruned: prune(m)?,
    })
}

/// Empty [`KEEP`]: each copy of a kernel whose package is gone goes back
/// to its directory as a kept copy ([`KEPT_MARK`]), each copy of a kernel
/// still installed is dropped. Returns the versions put back.
///
/// # Errors
///
/// Fails when a copy cannot be put back; it and those after it stay in
/// [`KEEP`].
fn put_back<E: Exec>(m: &Machine<E>) -> Result<Vec<String>, Error> {
    let modules = m.path(MODULES);
    let keep = m.path(KEEP);
    let mut restored = Vec::new();
    for (ver, saved) in version_dirs(&keep) {
        let dir = modules.join(&ver);
        if owned(&dir) {
            // Still installed (this transaction did not touch that kernel).
            std::fs::remove_dir_all(&saved).map_err(io_err(&saved))?;
            continue;
        }
        crate::fail_point(&format!("modules.restore:{ver}"))?;
        if dir.exists() {
            // What pacman left: files no package owns (depmod's indexes, a
            // DKMS build). Fill in the rest without replacing them.
            cp(m, &saved.join("."), &dir, true)?;
            std::fs::remove_dir_all(&saved).map_err(io_err(&saved))?;
        } else {
            std::fs::rename(&saved, &dir).map_err(io_err(&dir))?;
        }
        let pkgbase = dir.join("pkgbase");
        if pkgbase.exists() {
            let name = std::fs::read_to_string(&pkgbase).map_err(io_err(&pkgbase))?;
            crate::write_atomic(&dir.join(KEPT_PKGBASE), name.trim().as_bytes())?;
            std::fs::remove_file(&pkgbase).map_err(io_err(&pkgbase))?;
        }
        crate::write_atomic(
            &dir.join(KEPT_MARK),
            b"The modules of a kernel whose package was upgraded or removed, kept by\nsimurvan for the boot entry that can still start it (ADR 0021).\n",
        )?;
        restored.push(ver);
    }
    if keep.exists() {
        std::fs::remove_dir_all(&keep).map_err(io_err(&keep))?;
    }
    Ok(restored)
}

/// Before a transaction: move aside every kept directory whose release a
/// package in it installs again, so pacman does not refuse those files.
/// `installs` are the transaction's packages, name and file (what
/// `pacman -Sup --print-format '%n %l'` prints, the files already
/// downloaded). Returns the versions moved.
///
/// # Errors
///
/// Fails when a directory cannot be moved; nothing has changed then
/// except the directories moved before it, which [`unstash`] puts back.
pub fn stash_for<E: Exec>(
    m: &Machine<E>,
    installs: &[(String, PathBuf)],
) -> Result<Vec<String>, Error> {
    let mut moved = Vec::new();
    for (ver, dir) in version_dirs(&m.path(MODULES)) {
        if !dir.join(KEPT_MARK).exists() {
            continue;
        }
        let base = std::fs::read_to_string(dir.join(KEPT_PKGBASE)).unwrap_or_default();
        let base = base.trim();
        let wanted = format!("usr/lib/modules/{ver}/vmlinuz");
        let comes_back = installs.iter().any(|(name, file)| {
            // A kept directory from before its package was recorded: any
            // package may be its kernel, so look in every one.
            (base.is_empty() || name == base) && {
                let f = file.to_string_lossy();
                // Found or not, bsdtar lists only that path; a file that
                // cannot be read counts as bringing it back (moving it
                // aside for one transaction is harmless).
                match m.exec.output("bsdtar", &["-tqf", f.as_ref(), &wanted]) {
                    Ok(out) => out.lines().any(|l| l.trim() == wanted),
                    Err(e) => !e.to_string().contains("Not found in archive"),
                }
            }
        });
        if !comes_back {
            continue;
        }
        let stash = m.path(STASH);
        std::fs::create_dir_all(&stash).map_err(io_err(&stash))?;
        let to = stash.join(&ver);
        if to.exists() {
            std::fs::remove_dir_all(&to).map_err(io_err(&to))?;
        }
        std::fs::rename(&dir, &to).map_err(io_err(&to))?;
        moved.push(ver);
    }
    Ok(moved)
}

/// After the transaction (whatever became of it): each directory
/// [`stash_for`] moved aside goes away if its release is installed now,
/// and back where it was if not. Returns the versions put back.
///
/// # Errors
///
/// Fails when a directory cannot be moved back; it stays in [`STASH`],
/// and the next call (the next update, or the boot check) tries again.
pub fn unstash<E: Exec>(m: &Machine<E>) -> Result<Vec<String>, Error> {
    let stash = m.path(STASH);
    if !stash.exists() {
        return Ok(Vec::new());
    }
    let modules = m.path(MODULES);
    let mut back = Vec::new();
    for (ver, saved) in version_dirs(&stash) {
        let dir = modules.join(&ver);
        if owned(&dir) {
            std::fs::remove_dir_all(&saved).map_err(io_err(&saved))?;
            continue;
        }
        if dir.exists() {
            cp(m, &saved.join("."), &dir, true)?;
            std::fs::remove_dir_all(&saved).map_err(io_err(&saved))?;
        } else {
            std::fs::rename(&saved, &dir).map_err(io_err(&dir))?;
        }
        back.push(ver);
    }
    std::fs::remove_dir_all(&stash).map_err(io_err(&stash))?;
    Ok(back)
}

/// Give the root at `root` (a copy about to become `@`, at a path on this
/// machine) a kept copy of this machine's modules of `version`, when it has
/// none of its own: a kernel that may boot it before its own kernel is in
/// `/boot` then finds its modules (ADR 0094). Returns whether it copied.
/// Nothing when this machine has no such directory either.
///
/// # Errors
///
/// Fails when the copy or its marks cannot be written.
pub fn keep_in<E: Exec>(m: &Machine<E>, version: &str, root: &Path) -> Result<bool, Error> {
    let from = m.path(MODULES).join(version);
    let to = root.join(MODULES.trim_start_matches('/')).join(version);
    if version.is_empty() || version.starts_with('.') || version.contains('/') {
        return Ok(false);
    }
    if to.exists() || !from.is_dir() {
        return Ok(false);
    }
    let parent = to
        .parent()
        .ok_or_else(|| Error::Invalid(format!("{} has no parent", to.display())))?;
    std::fs::create_dir_all(parent).map_err(io_err(parent))?;
    crate::fail_point(&format!("modules.keep_in:{version}"))?;
    cp(m, &from, &to, false)?;
    let pkgbase = to.join("pkgbase");
    if pkgbase.exists() {
        let name = std::fs::read_to_string(&pkgbase).map_err(io_err(&pkgbase))?;
        crate::write_atomic(&to.join(KEPT_PKGBASE), name.trim().as_bytes())?;
        std::fs::remove_file(&pkgbase).map_err(io_err(&pkgbase))?;
    }
    crate::write_atomic(
        &to.join(KEPT_MARK),
        b"The modules of a kernel this root's packages do not have, kept by\nsimurvan rollback for the boot entry that can start it (ADR 0094).\n",
    )?;
    Ok(true)
}

/// Whether any kept directory exists (then [`stash_for`] has work).
pub fn any_kept<E: Exec>(m: &Machine<E>) -> bool {
    version_dirs(&m.path(MODULES))
        .iter()
        .any(|(_, d)| d.join(KEPT_MARK).exists())
}

/// Remove the kept directories no bootable kernel needs. Needed: the running
/// kernel's version, and the version of every kernel image a Limine entry
/// starts. When one of those images cannot be read, nothing is removed.
///
/// # Errors
///
/// Fails when a directory cannot be removed.
pub fn prune<E: Exec>(m: &Machine<E>) -> Result<Vec<String>, Error> {
    let Some(needed) = needed(m) else {
        return Ok(Vec::new());
    };
    let mut pruned = Vec::new();
    for (ver, dir) in version_dirs(&m.path(MODULES)) {
        if dir.join(KEPT_MARK).exists() && !needed.contains(&ver) {
            std::fs::remove_dir_all(&dir).map_err(io_err(&dir))?;
            pruned.push(ver);
        }
    }
    Ok(pruned)
}

/// The kernel versions something can boot, or `None` when that is not
/// known for every kernel image (then nothing is safe to remove).
fn needed<E: Exec>(m: &Machine<E>) -> Option<BTreeSet<String>> {
    let mut v = BTreeSet::new();
    if let Ok(r) = std::fs::read_to_string(m.path("/proc/sys/kernel/osrelease")) {
        v.insert(r.trim().to_owned());
    }
    let esp = m.path(crate::limine::ESP);
    let c = crate::limine::read_config(m).ok()?;
    let images: BTreeSet<&String> = c.entries.iter().map(|e| &e.kernel).collect();
    for k in images {
        v.insert(kernel_release(m, &esp.join(k))?);
    }
    Some(v)
}

/// The release (`uname -r`) of the kernel image at `image` (a path on this
/// machine), told the way the machine's architecture allows
/// ([`crate::Arch::kernel_release`]): from an x86 image's setup header
/// ([`kernel_version`]); on aarch64, whose images carry no version Simurvan
/// can read, by the package's own copy of it, the
/// `/usr/lib/modules/<release>/vmlinuz` of the same bytes (a kept
/// directory keeps its copy too). `None` when it cannot be told: then
/// [`prune`] removes nothing. On aarch64 the x86 header was never there,
/// so every kept directory stayed forever (audit SY-7).
pub fn kernel_release<E: Exec>(m: &Machine<E>, image: &Path) -> Option<String> {
    match m.arch.kernel_release() {
        crate::arch::KernelRelease::SetupHeader => kernel_version(image),
        crate::arch::KernelRelease::PackageImage => package_release(m, image),
    }
}

/// The release whose module directory holds a `vmlinuz` with the same
/// bytes as `image`: Arch's kernel packages install the image there, and
/// mkinitcpio copies that file to `/boot`, as Simurvan copies it to its
/// slots. Sizes are compared first ([`crate::boot::same_file`]), so only a
/// candidate is read through.
fn package_release<E: Exec>(m: &Machine<E>, image: &Path) -> Option<String> {
    if !image.is_file() {
        return None;
    }
    version_dirs(&m.path(MODULES))
        .into_iter()
        .find(|(_, dir)| crate::boot::same_file(image, &dir.join("vmlinuz")))
        .map(|(ver, _)| ver)
}

/// The release (`uname -r`) of an x86 Linux kernel image, from its setup
/// header (the boot protocol, Documentation/arch/x86/boot.rst): the
/// `kernel_version` field at 0x20E points, 0x200 bytes on, to a string
/// that starts with the release. `None` for anything else.
pub fn kernel_version(image: &Path) -> Option<String> {
    use std::io::{Read, Seek, SeekFrom};
    let mut f = std::fs::File::open(image).ok()?;
    let mut hdr = [0u8; 0x210];
    f.read_exact(&mut hdr).ok()?;
    if !crate::Arch::X86_64.is_kernel_image(&hdr) {
        return None;
    }
    let ptr = u16::from_le_bytes([hdr[0x20E], hdr[0x20F]]);
    if ptr == 0 {
        return None;
    }
    f.seek(SeekFrom::Start(u64::from(ptr) + 0x200)).ok()?;
    let mut s = [0u8; 128];
    let n = f.read(&mut s).ok()?;
    let text = &s[..n];
    let end = text
        .iter()
        .position(|&b| b == 0 || b == b' ')
        .unwrap_or(text.len());
    let ver = std::str::from_utf8(&text[..end]).ok()?;
    (!ver.is_empty() && ver.bytes().all(|b| b.is_ascii_graphic()) && !ver.contains('/'))
        .then(|| ver.to_owned())
}

#[cfg(test)]
pub(crate) mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::fake::{Reply, Script};

    /// A bzImage-like file whose setup header names `ver`.
    pub(crate) fn image(ver: &str) -> Vec<u8> {
        let mut k = vec![0u8; 0x1000];
        k[0x202..0x206].copy_from_slice(b"HdrS");
        let at: u16 = 0x0400;
        k[0x20E..0x210].copy_from_slice(&at.to_le_bytes());
        let s = format!("{ver} (linux@archlinux) #1 SMP PREEMPT_DYNAMIC\0");
        let o = usize::from(at) + 0x200;
        k[o..o + s.len()].copy_from_slice(s.as_bytes());
        k
    }

    fn put(p: &Path, body: &[u8]) {
        assert!(std::fs::create_dir_all(p.parent().unwrap_or(p)).is_ok());
        assert!(std::fs::write(p, body).is_ok());
    }

    fn kernel_dir(r: &Path, ver: &str) {
        let d = r.join("usr/lib/modules").join(ver);
        put(&d.join("pkgbase"), b"linux\n");
        put(&d.join("modules.dep"), b"");
        put(&d.join("kernel/net/dummy.ko.zst"), ver.as_bytes());
    }

    /// `cp -a --reflink=auto [-n] FROM TO`, done in Rust for the test.
    fn copy_tree(from: &Path, to: &Path, no_clobber: bool) {
        let from = if from.ends_with(".") {
            from.parent().unwrap_or(from).to_path_buf()
        } else {
            from.to_path_buf()
        };
        for e in walk(&from) {
            let rel = e.strip_prefix(&from).unwrap_or(&e);
            let t = to.join(rel);
            if e.is_dir() {
                assert!(std::fs::create_dir_all(&t).is_ok());
            } else if !(no_clobber && t.exists()) {
                assert!(std::fs::create_dir_all(t.parent().unwrap_or(&t)).is_ok());
                assert!(std::fs::copy(&e, &t).is_ok());
            }
        }
    }
    fn walk(d: &Path) -> Vec<PathBuf> {
        let mut v = vec![d.to_path_buf()];
        if d.is_dir() {
            for e in std::fs::read_dir(d).into_iter().flatten().flatten() {
                v.extend(walk(&e.path()));
            }
        }
        v
    }

    fn cp_effect(r: &Path, from: &str, to: &str, n: bool) -> (String, Box<dyn Fn()>) {
        let (f, t) = (r.join(from), r.join(to));
        let cmd = format!(
            "cp -a --reflink=auto{} {} {}",
            if n { " -n" } else { "" },
            f.display(),
            t.display()
        );
        (cmd, Box::new(move || copy_tree(&f, &t, n)))
    }

    fn machine(r: &Path, s: Script) -> Machine<Script> {
        Machine {
            root: r.to_path_buf(),
            exec: s,
            arch: crate::Arch::X86_64,
        }
    }

    /// Limine's config with the current entry and slot A, each image of
    /// the given release.
    fn esp(r: &Path, current: &str, slot_a: &str) {
        let b = r.join("boot");
        put(&b.join("vmlinuz-linux"), &image(current));
        put(&b.join("initramfs-linux.img"), b"I");
        put(&b.join("simurvan/slot-a/vmlinuz-linux"), &image(slot_a));
        put(&b.join("simurvan/slot-a/initramfs-linux.img"), b"I");
        let files = crate::limine::KernelFiles::arch_linux(None);
        let mut c = crate::limine::standard(&files, "root=UUID=x rw");
        c.entries.retain(|e| {
            e.title == crate::limine::ENTRY_CURRENT || e.title == crate::limine::ENTRY_PREVIOUS_A
        });
        put(&b.join(crate::limine::CONFIG), c.render().as_bytes());
    }

    fn effect_script(steps: Vec<(String, Box<dyn Fn()>)>) -> Script {
        let s = Script::default();
        for (cmd, f) in steps {
            s.calls
                .borrow_mut()
                .push((cmd, Reply::Effect(f, Box::new(Reply::Out(String::new())))));
        }
        s
    }

    #[test]
    fn reads_the_release_from_a_bzimage_header() {
        let t = tempfile::tempdir().expect("temp dir");
        let p = t.path().join("vmlinuz");
        put(&p, &image("7.3.6-arch1-2"));
        assert_eq!(kernel_version(&p).as_deref(), Some("7.3.6-arch1-2"));
        let mut bad = image("7.3.6-arch1-2");
        bad[0x202..0x206].copy_from_slice(b"\0\0\0\0");
        put(&p, &bad);
        assert_eq!(kernel_version(&p), None);
        put(&p, b"short");
        assert_eq!(kernel_version(&p), None);
    }

    #[test]
    fn an_upgraded_kernel_keeps_the_old_modules_until_nothing_can_boot_them() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        put(&r.join("proc/sys/kernel/osrelease"), b"7.3.5-arch1-1\n");
        kernel_dir(r, "7.3.5-arch1-1");
        esp(r, "7.3.5-arch1-1", "7.3.5-arch1-1");
        let m = machine(
            r,
            effect_script(vec![cp_effect(
                r,
                "usr/lib/modules/7.3.5-arch1-1",
                "usr/lib/modules/.simurvan-keep/7.3.5-arch1-1",
                false,
            )]),
        );
        assert_eq!(save(&m).ok(), Some(vec!["7.3.5-arch1-1".to_owned()]));
        assert!(m.exec.done());

        // pacman: the old package's files go, depmod's index stays (no
        // package owns it), the new kernel arrives.
        let old = r.join("usr/lib/modules/7.3.5-arch1-1");
        assert!(std::fs::remove_file(old.join("pkgbase")).is_ok());
        assert!(std::fs::remove_dir_all(old.join("kernel")).is_ok());
        kernel_dir(r, "7.3.6-arch1-2");
        // The update armed slot A with the kernel from before it.
        esp(r, "7.3.6-arch1-2", "7.3.5-arch1-1");

        let m = machine(
            r,
            effect_script(vec![cp_effect(
                r,
                "usr/lib/modules/.simurvan-keep/7.3.5-arch1-1/.",
                "usr/lib/modules/7.3.5-arch1-1",
                true,
            )]),
        );
        let k = restore(&m);
        assert!(k.is_ok(), "{k:?}");
        let Ok(k) = k else { return };
        assert!(m.exec.done());
        assert_eq!(k.restored, vec!["7.3.5-arch1-1".to_owned()]);
        assert_eq!(k.pruned, Vec::<String>::new());
        assert!(old.join("kernel/net/dummy.ko.zst").is_file());
        assert!(old.join("modules.dep").is_file());
        assert!(!old.join("pkgbase").exists(), "not an installed kernel");
        assert!(is_kept(&m, "7.3.5-arch1-1"));
        assert!(!r.join("usr/lib/modules/.simurvan-keep").exists());
        assert!(!is_kept(&m, "7.3.6-arch1-2"));

        // The new kernel was blessed and a later update filled slot A with
        // it: nothing can start 7.3.5 any more, and it is not running.
        put(&r.join("proc/sys/kernel/osrelease"), b"7.3.6-arch1-2\n");
        esp(r, "7.3.6-arch1-2", "7.3.6-arch1-2");
        assert_eq!(prune(&m).ok(), Some(vec!["7.3.5-arch1-1".to_owned()]));
        assert!(!old.exists());
        assert!(r.join("usr/lib/modules/7.3.6-arch1-2/pkgbase").is_file());
    }

    /// An arm64 kernel Image (`ARM\x64` at 0x38): it names no release,
    /// so `tag` only makes two of them differ.
    fn arm64_image(tag: &str) -> Vec<u8> {
        let mut k = vec![0u8; 0x200];
        k[0..2].copy_from_slice(b"MZ");
        k[0x38..0x3C].copy_from_slice(b"ARM\x64");
        k.extend(tag.bytes());
        k
    }

    /// Audit SY-7: an arm64 image has no x86 setup header, so no release
    /// was ever read from one, `needed` was `None` and a kept module tree
    /// stayed under /usr/lib/modules forever. On aarch64 an image's release
    /// is the module directory whose `vmlinuz` has the same bytes (the
    /// package's own copy, kept with a kept tree), and the tree goes once
    /// no entry starts its kernel.
    #[test]
    fn an_arm64_kernels_modules_go_once_no_entry_starts_it() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let m = Machine {
            root: r.to_path_buf(),
            exec: Script::default(),
            arch: crate::Arch::Aarch64,
        };
        let (old, new) = (arm64_image("7.3.5"), arm64_image("7.3.6"));
        kernel_dir(r, "7.3.6-arch1-2");
        put(&r.join("usr/lib/modules/7.3.6-arch1-2/vmlinuz"), &new);
        let kept = r.join("usr/lib/modules/7.3.5-arch1-1");
        put(&kept.join(KEPT_MARK), b"");
        put(&kept.join("vmlinuz"), &old);
        put(&r.join("proc/sys/kernel/osrelease"), b"7.3.6-arch1-2\n");
        esp(r, "7.3.6-arch1-2", "7.3.5-arch1-1");
        put(&r.join("boot/vmlinuz-linux"), &new);
        put(&r.join("boot/simurvan/slot-a/vmlinuz-linux"), &old);
        assert_eq!(
            kernel_release(&m, &r.join("boot/vmlinuz-linux")).as_deref(),
            Some("7.3.6-arch1-2")
        );
        assert_eq!(
            kernel_release(&m, &r.join("boot/simurvan/slot-a/vmlinuz-linux")).as_deref(),
            Some("7.3.5-arch1-1")
        );
        assert_eq!(prune(&m).ok(), Some(Vec::new()), "slot A starts 7.3.5");
        assert!(kept.exists());
        put(&r.join("boot/simurvan/slot-a/vmlinuz-linux"), &new);
        assert_eq!(prune(&m).ok(), Some(vec!["7.3.5-arch1-1".to_owned()]));
        assert!(!kept.exists());
        // An image no package installed names no release: nothing goes.
        put(&r.join("boot/vmlinuz-linux"), &arm64_image("built by hand"));
        assert_eq!(kernel_release(&m, &r.join("boot/vmlinuz-linux")), None);
    }

    #[test]
    fn the_running_kernel_and_unreadable_images_keep_their_modules() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let m = machine(r, Script::default());
        let kept = r.join("usr/lib/modules/7.3.4-arch1-1");
        put(&kept.join(KEPT_MARK), b"");
        esp(r, "7.3.6-arch1-2", "7.3.6-arch1-2");
        put(&r.join("proc/sys/kernel/osrelease"), b"7.3.4-arch1-1\n");
        assert_eq!(prune(&m).ok(), Some(Vec::new()), "running");
        put(&r.join("proc/sys/kernel/osrelease"), b"7.3.6-arch1-2\n");
        put(
            &r.join("boot/simurvan/slot-a/vmlinuz-linux"),
            b"not a kernel",
        );
        assert_eq!(prune(&m).ok(), Some(Vec::new()), "slot A unreadable");
        assert!(kept.exists());
        std::fs::remove_file(r.join("boot/limine/limine.conf")).ok();
        assert_eq!(prune(&m).ok(), Some(Vec::new()), "no config");
        assert!(kept.exists());
    }

    #[test]
    fn a_kernel_the_transaction_did_not_touch_is_left_alone() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        kernel_dir(r, "7.3.6-arch1-2");
        esp(r, "7.3.6-arch1-2", "7.3.6-arch1-2");
        let m = machine(
            r,
            effect_script(vec![cp_effect(
                r,
                "usr/lib/modules/7.3.6-arch1-2",
                "usr/lib/modules/.simurvan-keep/7.3.6-arch1-2",
                false,
            )]),
        );
        assert!(save(&m).is_ok());
        let k = restore(&m);
        assert!(k.is_ok(), "{k:?}");
        let Ok(k) = k else { return };
        assert_eq!(k.restored, Vec::<String>::new());
        assert!(!r.join("usr/lib/modules/.simurvan-keep").exists());
        assert!(!is_kept(&m, "7.3.6-arch1-2"));
        assert!(r.join("usr/lib/modules/7.3.6-arch1-2/pkgbase").is_file());
    }

    #[test]
    fn a_copy_a_failed_restore_left_is_put_back_before_the_next_save() {
        // audit SY-12: a restore that failed leaves its copies in KEEP, the
        // only copy of a removed kernel's modules (the slot's kernel needs
        // them). The next transaction's save cleared KEEP first and lost
        // them; it puts them back first now.
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        // The kernel installed now, and the one a failed restore left in
        // KEEP: its package is gone, its directory with it.
        kernel_dir(r, "7.3.6-arch1-2");
        esp(r, "7.3.6-arch1-2", "7.3.5-arch1-1");
        let left = r.join("usr/lib/modules/.simurvan-keep/7.3.5-arch1-1");
        put(&left.join("pkgbase"), b"linux\n");
        put(&left.join("kernel/net/dummy.ko.zst"), b"7.3.5-arch1-1");
        let m = machine(
            r,
            effect_script(vec![cp_effect(
                r,
                "usr/lib/modules/7.3.6-arch1-2",
                "usr/lib/modules/.simurvan-keep/7.3.6-arch1-2",
                false,
            )]),
        );
        let saved = save(&m);
        assert_eq!(saved.ok(), Some(vec!["7.3.6-arch1-2".to_owned()]));
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        let back = r.join("usr/lib/modules/7.3.5-arch1-1");
        assert!(back.join("kernel/net/dummy.ko.zst").is_file(), "lost");
        assert!(is_kept(&m, "7.3.5-arch1-1") && !back.join("pkgbase").exists());
        assert!(!left.exists());
    }

    #[test]
    fn without_limine_nothing_is_kept() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        kernel_dir(r, "7.3.5-arch1-1");
        let m = machine(r, Script::default());
        assert_eq!(save(&m).ok(), Some(Vec::new()));
        assert!(!r.join("usr/lib/modules/.simurvan-keep").exists());
    }

    #[test]
    fn a_failed_copy_leaves_nothing_half_made() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        kernel_dir(r, "7.3.5-arch1-1");
        esp(r, "7.3.5-arch1-1", "7.3.5-arch1-1");
        let m = machine(
            r,
            Script::default().any_fail("cp ", "No space left on device"),
        );
        assert!(save(&m).is_err());
        assert!(!r.join("usr/lib/modules/.simurvan-keep").exists());
    }

    #[test]
    fn a_kernel_whose_directory_is_gone_entirely_comes_back_whole() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        put(
            &r.join("usr/lib/modules/.simurvan-keep/7.3.5-arch1-1/pkgbase"),
            b"linux\n",
        );
        put(
            &r.join("usr/lib/modules/.simurvan-keep/7.3.5-arch1-1/modules.dep"),
            b"",
        );
        let m = machine(r, Script::default());
        let k = restore(&m);
        assert!(k.is_ok(), "{k:?}");
        let Ok(k) = k else { return };
        assert_eq!(k.restored, vec!["7.3.5-arch1-1".to_owned()]);
        let back = r.join("usr/lib/modules/7.3.5-arch1-1");
        assert!(back.join("modules.dep").is_file() && back.join(KEPT_MARK).is_file());
        assert!(!back.join("pkgbase").exists());
    }

    #[test]
    fn a_release_that_comes_back_finds_its_kept_directory_out_of_the_way() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        // Running 7.3.6, downgraded to 7.3.5: 7.3.6's modules were kept.
        kernel_dir(r, "7.3.6-arch1-1");
        esp(r, "7.3.6-arch1-1", "7.3.6-arch1-1");
        let m = machine(
            r,
            effect_script(vec![cp_effect(
                r,
                "usr/lib/modules/7.3.6-arch1-1",
                "usr/lib/modules/.simurvan-keep/7.3.6-arch1-1",
                false,
            )]),
        );
        assert!(save(&m).is_ok());
        let kept = r.join("usr/lib/modules/7.3.6-arch1-1");
        assert!(std::fs::remove_dir_all(&kept).is_ok());
        kernel_dir(r, "7.3.5-arch1-1");
        put(&r.join("proc/sys/kernel/osrelease"), b"7.3.6-arch1-1\n");
        assert!(restore(&m).is_ok());
        assert!(is_kept(&m, "7.3.6-arch1-1"));
        assert!(any_kept(&m));
        assert_eq!(
            std::fs::read_to_string(kept.join(KEPT_PKGBASE))
                .ok()
                .as_deref(),
            Some("linux")
        );

        // The update brings 7.3.6 back: its package has that directory.
        let pkg = r.join("cache/linux-7.3.6.arch1-1-x86_64.pkg.tar.zst");
        let other = r.join("cache/mesa-1-1-x86_64.pkg.tar.zst");
        let wanted = "usr/lib/modules/7.3.6-arch1-1/vmlinuz";
        let m = machine(
            r,
            Script::default().out(
                &format!("bsdtar -tqf {} {wanted}", pkg.display()),
                &format!("{wanted}\n"),
            ),
        );
        let installs = vec![("mesa".to_owned(), other), ("linux".to_owned(), pkg)];
        assert_eq!(
            stash_for(&m, &installs).ok(),
            Some(vec!["7.3.6-arch1-1".to_owned()])
        );
        assert!(m.exec.done(), "mesa is not that kernel's package: not read");
        assert!(!kept.exists(), "out of pacman's way");

        // pacman installed it: the copy is not needed.
        kernel_dir(r, "7.3.6-arch1-1");
        assert_eq!(unstash(&m).ok(), Some(Vec::new()));
        assert!(kept.join("pkgbase").is_file());
        assert!(!kept.join(KEPT_MARK).exists());
        assert!(!r.join("usr/lib/modules/.simurvan-stash").exists());
    }

    #[test]
    fn a_transaction_that_did_not_install_the_release_gets_the_copy_back() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let kept = r.join("usr/lib/modules/7.3.6-arch1-1");
        put(&kept.join(KEPT_MARK), b"");
        put(&kept.join(KEPT_PKGBASE), b"linux");
        put(&kept.join("kernel/net/dummy.ko.zst"), b"x");
        let pkg = r.join("cache/linux.pkg.tar.zst");
        let wanted = "usr/lib/modules/7.3.6-arch1-1/vmlinuz";
        // A package of the kernel without that release: left in place.
        let m = machine(
            r,
            Script::default().fail(
                &format!("bsdtar -tqf {} {wanted}", pkg.display()),
                &format!("bsdtar: {wanted}: Not found in archive"),
            ),
        );
        let installs = vec![("linux".to_owned(), pkg.clone())];
        assert_eq!(stash_for(&m, &installs).ok(), Some(Vec::new()));
        assert!(kept.join(KEPT_MARK).is_file());

        // An unreadable package of it: moved aside all the same, and back
        // after a transaction that failed.
        let m = machine(
            r,
            Script::default().fail(
                &format!("bsdtar -tqf {} {wanted}", pkg.display()),
                "bsdtar: Error opening archive: No such file or directory",
            ),
        );
        assert_eq!(
            stash_for(&m, &installs).ok(),
            Some(vec!["7.3.6-arch1-1".to_owned()])
        );
        assert!(!kept.exists());
        assert_eq!(unstash(&m).ok(), Some(vec!["7.3.6-arch1-1".to_owned()]));
        assert!(kept.join("kernel/net/dummy.ko.zst").is_file());
        assert!(is_kept(&m, "7.3.6-arch1-1"));
        assert_eq!(unstash(&m).ok(), Some(Vec::new()), "nothing left");
    }
}
