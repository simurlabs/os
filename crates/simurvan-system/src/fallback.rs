//! A boot entry that still starts if an update dies half way through `/boot`.
//!
//! The update journal ([`crate::journal`]) is read by a service, so it can
//! only help a machine that boots. A power cut while pacman is replacing the
//! kernel or the initramfs can leave `/boot` without a working pair, and
//! then nothing runs at all. So before pacman starts, the kernel files the
//! machine boots now are copied to [`DIR`] on the EFI partition, a
//! systemd-boot entry [`ENTRY`] is written that boots them with the same
//! options as the normal entry, and it is made the default for as long as
//! the update runs (`bootctl set-default`, the `LoaderEntryDefault` EFI
//! variable). An update that ends, verified or undone, sets the default back
//! to what it was: the entry the admin chose with `bootctl set-default`, or
//! none (audit SYS-18).
//!
//! Cut off in the middle, the next boot starts the kernel from before the
//! update. Its modules are exactly the ones the undo puts back, so the
//! recovery service runs on a consistent system, undoes the update and
//! takes the fallback off again ([`disarm`]); the next boot is normal.
//!
//! The EFI partition is FAT, which has no journal: a file replaced in place
//! (or renamed over) when the power goes can leave its name pointing at
//! clusters already freed, and the firmware then refuses to read it
//! ("Volume corrupt"; found by tests/e2e/iso-x86_64.sh). So nothing the
//! fallback needs is ever overwritten: every file is written under a new
//! name derived from its contents (`<hash>-<name>`, the entry
//! `simurvan-fallback-<hash>.conf`), synced with its directory, and only
//! then made the default; older copies are deleted after that, and a
//! deletion cut short only ever damages files nothing points to.
//!
//! Machines without systemd-boot entries (a test VM booted with `-kernel`)
//! have nothing to fall back to: [`arm`] then does nothing.

use crate::{Error, Exec, Machine, boot};
use std::collections::BTreeSet;
use std::fmt::Write as _;
use std::path::{Path, PathBuf};

/// The copy of the kernel files, on the EFI partition.
pub const DIR: &str = "/boot/simurvan-fallback";
/// Every fallback entry's file name starts with this.
pub const ENTRY_PREFIX: &str = "simurvan-fallback";
/// systemd-boot's entries.
const ENTRIES: &str = "/boot/loader/entries";
/// Present while the fallback is the default entry. Its first line is the
/// entry's id; a [`PREVIOUS`] line names the default it replaced, when one
/// was set (`bootctl set-default`).
pub(crate) const ARMED: &str = "/boot/simurvan-fallback/armed";
/// The `armed` line that names the default the fallback replaced.
const PREVIOUS: &str = "previous=";

/// FNV-1a, 64 bits: names files by their contents (not a security check;
/// a name that exists with other bytes is never overwritten while a boot
/// entry names it, see [`place`]).
fn fnv(bytes: impl IntoIterator<Item = u8>, mut h: u64) -> u64 {
    for b in bytes {
        h ^= u64::from(b);
        h = h.wrapping_mul(0x0100_0000_01b3);
    }
    h
}
const FNV_START: u64 = 0xcbf2_9ce4_8422_2325;

fn hash_file(p: &Path) -> Result<u64, Error> {
    use std::io::Read;
    let mut f = std::fs::File::open(p).map_err(crate::io_err(p))?;
    let mut buf = vec![0u8; 1 << 20];
    let mut h = FNV_START;
    loop {
        let n = f.read(&mut buf).map_err(crate::io_err(p))?;
        if n == 0 {
            return Ok(h);
        }
        h = fnv(buf[..n].iter().copied(), h);
    }
}

/// `to` holds exactly `from`'s bytes, written without overwriting
/// anything a boot may use: `to` must not exist yet, or already be
/// identical. A file of that name with other bytes is what a power cut
/// between the rename and its sync leaves on FAT (ADR 0010: the name with
/// size 0); its name comes from the bytes it should have held, so when no
/// entry a boot may take names it (`in_use`), nothing can be relying on it:
/// it is deleted, the deletion synced, and the copy placed again (audit
/// SY-4). One a boot may take is never touched.
fn place(from: &Path, to: &Path, in_use: &BTreeSet<String>) -> Result<(), Error> {
    if to.exists() {
        if boot::same_file(from, to) {
            return Ok(());
        }
        let name = to
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default();
        if in_use.contains(&name) {
            return Err(Error::Invalid(format!(
                "{} exists with other contents, and the boot default or the armed update fallback starts it, so it is not overwritten. Make another entry the default (`sudo bootctl set-default <entry>`; `bootctl list` shows them), then update again",
                to.display()
            )));
        }
        std::fs::remove_file(to).map_err(crate::io_err(to))?;
        if let Some(d) = to.parent() {
            boot::sync_dir(d)?;
        }
    }
    let tmp = boot::stage(from, to)?;
    if let Err(e) = std::fs::rename(&tmp, to) {
        let _ = std::fs::remove_file(&tmp);
        return Err(crate::io_err(to)(e));
    }
    crate::settle_rename(to).map_err(crate::io_err(to))
}

/// The name of an entry file: `simurvan-fallback-<hash>.conf`.
fn entry_id(text: &str) -> String {
    format!("{ENTRY_PREFIX}-{:016x}.conf", fnv(text.bytes(), FNV_START))
}

fn is_ours(name: &str) -> bool {
    name.starts_with(ENTRY_PREFIX) && Path::new(name).extension().is_some_and(|x| x == "conf")
}

/// The normal entry the fallback copies.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub file: String,
    /// `linux` then each `initrd`, relative to the EFI partition.
    pub images: Vec<String>,
    /// Every `options` line, verbatim.
    pub options: Vec<String>,
}

fn parse_entry(file: &str, text: &str) -> Option<Entry> {
    let mut linux = None;
    let mut initrds = Vec::new();
    let mut options = Vec::new();
    for line in text.lines() {
        let line = line.trim();
        let (key, value) = line.split_once(char::is_whitespace).unwrap_or((line, ""));
        let value = value.trim();
        match key {
            "linux" => linux = Some(value.trim_start_matches('/').to_owned()),
            "initrd" => initrds.push(value.trim_start_matches('/').to_owned()),
            "options" => options.push(value.to_owned()),
            _ => {}
        }
    }
    let mut images = vec![linux?];
    images.extend(initrds);
    Some(Entry {
        file: file.to_owned(),
        images,
        options,
    })
}

/// The last `root=` of a kernel command line (the kernel keeps the last
/// one it is given), as written.
fn root_of(cmdline: &str) -> Option<&str> {
    cmdline
        .split_whitespace()
        .filter_map(|w| w.strip_prefix("root="))
        .next_back()
}

/// The entry files in [`ENTRIES`] that are not update fallback entries,
/// by name.
fn entry_files<E: Exec>(m: &Machine<E>) -> Vec<String> {
    let mut names: Vec<String> = std::fs::read_dir(m.path(ENTRIES))
        .map(|d| {
            d.filter_map(Result::ok)
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .filter(|n| Path::new(n).extension().is_some_and(|x| x == "conf") && !is_ours(n))
                .collect()
        })
        .unwrap_or_default();
    names.sort();
    names
}

/// The entry the machine normally boots, of this installation: on an EFI
/// partition several installations can share, the first of these that
/// boots the running root (its `root=` is the one in `/proc/cmdline`;
/// any, when that names none):
///
/// 1. the entry this boot came through (systemd-boot's
///    `LoaderEntrySelected`), which started the running system;
/// 2. the default an admin chose (`bootctl set-default`,
///    `LoaderEntryDefault`);
/// 3. `loader.conf`'s `default` when it names an entry file exactly;
/// 4. the first entry (by name) that boots a kernel and is no
///    fallback-initramfs entry.
///
/// Update fallback entries are never one. `None` when no entry boots the
/// running root: another installation's entry is never taken for this
/// one's, since [`arm`] would make it the default for the next boot.
pub fn normal_entry<E: Exec>(m: &Machine<E>) -> Option<Entry> {
    let dir = m.path(ENTRIES);
    let names = entry_files(m);
    let running = std::fs::read_to_string(m.path("/proc/cmdline")).unwrap_or_default();
    let running_root = root_of(&running);
    let read = |n: &str| {
        std::fs::read_to_string(dir.join(n))
            .ok()
            .and_then(|t| parse_entry(n, &t))
            .filter(|e| running_root.is_none() || root_of(&e.options.join(" ")) == running_root)
    };
    // systemd-boot names an entry by its file name, with or without
    // `.conf` (the variables hold the id it shows).
    let file_of = |id: String| {
        [id.clone(), format!("{id}.conf")]
            .into_iter()
            .find(|n| names.contains(n))
    };
    let vars = crate::limine::EfiVars::of(m);
    let loader_conf = std::fs::read_to_string(m.path("/boot/loader/loader.conf"))
        .ok()
        .and_then(|t| {
            t.lines().find_map(|l| {
                let mut f = l.split_whitespace();
                (f.next() == Some("default"))
                    .then(|| f.next().map(str::to_owned))
                    .flatten()
            })
        })
        .filter(|d| names.contains(d));
    let chosen = [
        vars.get("LoaderEntrySelected").and_then(file_of),
        vars.get("LoaderEntryDefault").and_then(file_of),
        loader_conf,
    ];
    if let Some(e) = chosen.into_iter().flatten().find_map(|n| read(&n)) {
        return Some(e);
    }
    names
        .iter()
        .filter_map(|n| read(n))
        .find(|e| !e.images.iter().any(|i| i.contains("fallback")))
}

fn image_name(rel: &str) -> String {
    Path::new(rel)
        .file_name()
        .map_or_else(|| rel.to_owned(), |n| n.to_string_lossy().into_owned())
}

/// Whether the fallback is the default entry now.
pub fn is_armed<E: Exec>(m: &Machine<E>) -> bool {
    m.path(ARMED).exists() || crate::limine::is_armed(m)
}

/// The id of the armed fallback entry, if any.
pub fn armed_id<E: Exec>(m: &Machine<E>) -> Option<String> {
    std::fs::read_to_string(m.path(ARMED))
        .ok()
        .map(|s| s.lines().next().unwrap_or_default().trim().to_owned())
}

/// The kernel image the armed fallback boots (a Limine slot's, or the
/// systemd-boot fallback entry's `linux`), while one is armed.
pub fn armed_kernel<E: Exec>(m: &Machine<E>) -> Option<PathBuf> {
    if crate::limine::configured(m) {
        return crate::limine::armed_kernel(m);
    }
    let id = armed_id(m)?;
    let text = std::fs::read_to_string(m.path(ENTRIES).join(&id)).ok()?;
    let entry = parse_entry(&id, &text)?;
    Some(m.path(boot::BOOT_DIR).join(entry.images.first()?))
}

/// The default the armed fallback replaced, if one was set.
fn armed_previous<E: Exec>(m: &Machine<E>) -> Option<String> {
    std::fs::read_to_string(m.path(ARMED)).ok().and_then(|s| {
        s.lines()
            .find_map(|l| l.strip_prefix(PREVIOUS))
            .map(|p| p.trim().to_owned())
            .filter(|p| !p.is_empty())
    })
}

/// The default entry an admin chose (`bootctl set-default`), for [`arm`] to
/// keep: `None` when none is set. A fallback entry still the default is no
/// one's choice; the marker of the fallback it belongs to may name the
/// default that one replaced.
///
/// # Errors
///
/// Fails when the variable is there but does not read: the default could
/// then not be given back after the update.
fn chosen_default<E: Exec>(m: &Machine<E>) -> Result<Option<String>, Error> {
    let vars = crate::limine::EfiVars::of(m);
    let file = vars
        .dir
        .join(format!("LoaderEntryDefault-{}", crate::limine::LOADER_GUID));
    if !file.exists() {
        return Ok(None);
    }
    let Some(value) = vars.get("LoaderEntryDefault") else {
        return Err(Error::Invalid(format!(
            "the boot default (EFI variable LoaderEntryDefault, {}) cannot be read, so the update could not give it back when it ends; set it again with `sudo bootctl set-default <entry>` (or clear it with `sudo bootctl set-default \"\"`), then update",
            file.display()
        )));
    };
    if is_ours(&value) {
        return Ok(armed_previous(m));
    }
    Ok(Some(value).filter(|v| !v.is_empty()))
}

/// The fallback entries a boot may take now, and the files under [`DIR`]
/// they name: the one the `armed` marker names and the one
/// `LoaderEntryDefault` names, when it is ours. Every other fallback file
/// is referenced by nothing that boots ([`arm`] writes the marker and sets
/// the default only after every file it names is in place).
fn in_use<E: Exec>(m: &Machine<E>) -> (BTreeSet<String>, BTreeSet<String>) {
    let mut entries = BTreeSet::new();
    entries.extend(armed_id(m).filter(|id| !id.is_empty()));
    entries.extend(
        crate::limine::EfiVars::of(m)
            .get("LoaderEntryDefault")
            .filter(|v| is_ours(v)),
    );
    let dir = m.path(ENTRIES);
    let images = entries
        .iter()
        .filter_map(|id| {
            let text = std::fs::read_to_string(dir.join(id)).ok()?;
            parse_entry(id, &text)
        })
        .flat_map(|e| e.images.into_iter().map(|i| image_name(&i)))
        .collect();
    (entries, images)
}

/// Copy the kernel files the normal entry boots, write the fallback entry
/// and make it the default. Returns `false` when the machine has no
/// systemd-boot entry to copy (nothing to do).
///
/// # Errors
///
/// Fails when a copy, the entry or `bootctl` fails; the update must then
/// not start (the default entry is still the normal one, or is set back).
pub fn arm<E: Exec>(m: &Machine<E>) -> Result<bool, Error> {
    // Limine machines (ADR 0021) have slots instead.
    if crate::limine::configured(m) {
        return crate::limine::arm(m);
    }
    let Some(normal) = normal_entry(m) else {
        if let Some(other) = entry_files(m).first() {
            crate::warn(&format!(
                "simurvan: no systemd-boot entry in {ENTRIES} starts this system's root ({}), only another's (such as {other}), so this update has no fallback entry: a power cut while it changes /boot can leave this system without a kernel that starts. Make an entry of this system the default (`sudo bootctl set-default <entry>`) to have one",
                root_of(&std::fs::read_to_string(m.path("/proc/cmdline")).unwrap_or_default())
                    .unwrap_or("?")
            ));
        }
        return Ok(false);
    };
    // Read before anything changes: [`disarm`] gives it back (audit
    // SYS-18).
    let previous = chosen_default(m)?;
    let boot = m.path(boot::BOOT_DIR);
    let dir = m.path(DIR);
    std::fs::create_dir_all(&dir).map_err(crate::io_err(&dir))?;
    boot::sync_dir(&boot)?;
    let (used_entries, used_images) = in_use(m);
    let mut images = Vec::with_capacity(normal.images.len());
    let mut keep = BTreeSet::new();
    for rel in &normal.images {
        let from = boot.join(rel);
        let name = format!("{:016x}-{}", hash_file(&from)?, image_name(rel));
        place(&from, &dir.join(&name), &used_images)?;
        images.push(format!("/simurvan-fallback/{name}"));
        keep.insert(name);
    }
    boot::sync_dir(&dir)?;
    let mut text = format!(
        "# Written by simurvan update: the kernel from before an update (copied\n# from {}). The default entry only while an update runs.\ntitle   Simurvan (before the update)\nlinux   {}\n",
        normal.file, images[0]
    );
    for i in &images[1..] {
        let _ = writeln!(text, "initrd  {i}");
    }
    for o in &normal.options {
        let _ = writeln!(text, "options {o}");
    }
    let id = entry_id(&text);
    let entries = m.path(ENTRIES);
    let entry = entries.join(&id);
    if std::fs::read_to_string(&entry).ok().as_deref() != Some(text.as_str()) {
        // Same as the images (see [`place`]): an entry of this name with
        // other bytes is a write cut short, unless a boot may take it.
        if entry.exists() {
            if used_entries.contains(&id) {
                return Err(Error::Invalid(format!(
                    "{} exists with other contents, and it is the boot default or the armed update fallback, so it is not overwritten. Make another entry the default (`sudo bootctl set-default <entry>`; `bootctl list` shows them), then update again",
                    entry.display()
                )));
            }
            std::fs::remove_file(&entry).map_err(crate::io_err(&entry))?;
            boot::sync_dir(&entries)?;
        }
        crate::write_atomic(&entry, text.as_bytes())?;
    }
    let mut marker = format!("{id}\n");
    if let Some(p) = &previous {
        let _ = writeln!(marker, "{PREVIOUS}{p}");
    }
    crate::write_atomic(&m.path(ARMED), marker.as_bytes())?;
    if let Err(e) = m.exec.output("bootctl", &["set-default", &id]) {
        let _ = std::fs::remove_file(m.path(ARMED));
        return Err(e);
    }
    keep.insert("armed".to_owned());
    prune(&dir, &entries, &keep, &id);
    Ok(true)
}

/// Delete older fallback copies and entries. Best effort: what is left is
/// deleted next time.
fn prune(dir: &Path, entries: &Path, keep: &BTreeSet<String>, id: &str) {
    let list = |d: &Path| -> Vec<String> {
        std::fs::read_dir(d)
            .map(|r| {
                r.filter_map(Result::ok)
                    .map(|e| e.file_name().to_string_lossy().into_owned())
                    .collect()
            })
            .unwrap_or_default()
    };
    // Entries first: an entry must never point at a deleted file.
    for n in list(entries) {
        if is_ours(&n) && n != id {
            let _ = std::fs::remove_file(entries.join(&n));
        }
    }
    let _ = boot::sync_dir(entries);
    for n in list(dir) {
        if !keep.contains(&n) {
            let _ = std::fs::remove_file(dir.join(&n));
        }
    }
    let _ = boot::sync_dir(dir);
}

/// Make the default what it was before [`arm`]: the entry the admin chose,
/// or none (`loader.conf` decides). The copy and the entry stay (they are
/// the kernel of the last update's start, still bootable by hand from the
/// menu). Does nothing when not armed.
///
/// # Errors
///
/// Fails when `bootctl` fails; the fallback then stays the default, which
/// still boots (the kernel from before the update).
pub fn disarm<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    if crate::limine::is_armed(m) {
        return crate::limine::disarm(m);
    }
    normal_entry_default(m)
}

/// After a rollback put the snapshot's kernel files in `/boot`: the next
/// boot is that system with its own kernel through the normal entry. An
/// update fallback still armed (an interrupted update) would instead boot
/// the kernel from before that update against the snapshot's modules, so
/// it is taken off here rather than by recovery one boot later (audit
/// SYS-06). On Limine, [`crate::limine::after_rollback`] does the same for
/// the slots.
///
/// # Errors
///
/// Fails when `bootctl`, a variable or a marker cannot be changed.
pub fn after_rollback<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    if crate::limine::configured(m) {
        return crate::limine::after_rollback(m);
    }
    normal_entry_default(m)
}

/// systemd-boot, when the fallback is armed: the default is what it was
/// before [`arm`], the entry the admin chose or none (audit SYS-18).
fn normal_entry_default<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    if !m.path(ARMED).exists() {
        return Ok(());
    }
    let previous = armed_previous(m).unwrap_or_default();
    m.exec.output("bootctl", &["set-default", &previous])?;
    let p: PathBuf = m.path(ARMED);
    std::fs::remove_file(&p).map_err(crate::io_err(&p))?;
    boot::sync_dir(&m.path(DIR))
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::fake::Script;

    const ARCH: &str = "# Created by: archinstall\ntitle   Arch Linux (linux)\nlinux   /vmlinuz-linux\ninitrd  /amd-ucode.img\ninitrd  /initramfs-linux.img\noptions root=PARTUUID=abc zswap.enabled=0 rootflags=subvol=@ rw rootfstype=btrfs\n";
    const FALLBACK: &str = "title   Arch Linux (linux-fallback)\nlinux   /vmlinuz-linux\ninitrd  /amd-ucode.img\ninitrd  /initramfs-linux-fallback.img\noptions root=PARTUUID=abc rw\n";

    fn esp(entries: &[(&str, &str)]) -> Option<tempfile::TempDir> {
        let t = tempfile::tempdir().ok()?;
        crate::boot::tests::write_boot(t.path(), "k6.17");
        let e = t.path().join("boot/loader/entries");
        let _ = std::fs::remove_file(e.join("arch.conf"));
        for (n, s) in entries {
            std::fs::write(e.join(n), s).ok()?;
        }
        Some(t)
    }

    fn m(r: &Path, s: Script) -> Machine<Script> {
        Machine {
            root: r.to_owned(),
            exec: s,
            arch: crate::Arch::X86_64,
        }
    }

    fn ls(p: &Path) -> Vec<String> {
        let mut v: Vec<String> = std::fs::read_dir(p)
            .map(|r| {
                r.filter_map(Result::ok)
                    .map(|e| e.file_name().to_string_lossy().into_owned())
                    .collect()
            })
            .unwrap_or_default();
        v.sort();
        v
    }

    /// The `bootctl set-default` the next arm will run, found by arming a
    /// copy of the machine.
    fn armed_entry(r: &Path) -> (String, String) {
        let mach = m(r, Script::default());
        let text = std::fs::read_dir(mach.path(ENTRIES))
            .ok()
            .into_iter()
            .flatten()
            .filter_map(Result::ok)
            .find(|e| is_ours(&e.file_name().to_string_lossy()))
            .map(|e| {
                (
                    e.file_name().to_string_lossy().into_owned(),
                    std::fs::read_to_string(e.path()).unwrap_or_default(),
                )
            });
        text.unwrap_or_default()
    }

    #[test]
    fn picks_the_normal_entry_not_the_fallback_initramfs_one() {
        let t = esp(&[("a_linux-fallback.conf", FALLBACK), ("b_linux.conf", ARCH)])
            .expect("test fixture");
        let e = normal_entry(&m(t.path(), Script::default()));
        assert_eq!(
            e.map(|e| (e.file, e.images)),
            Some((
                "b_linux.conf".to_owned(),
                vec![
                    "vmlinuz-linux".to_owned(),
                    "amd-ucode.img".to_owned(),
                    "initramfs-linux.img".to_owned()
                ]
            ))
        );
        // loader.conf's default wins when it names an entry.
        assert!(
            std::fs::write(
                t.path().join("boot/loader/loader.conf"),
                "timeout 3\ndefault a_linux-fallback.conf\n"
            )
            .is_ok()
        );
        let e = normal_entry(&m(t.path(), Script::default()));
        assert_eq!(e.map(|e| e.file).as_deref(), Some("a_linux-fallback.conf"));
    }

    /// Another installation's entry on the same EFI partition: its own
    /// kernel and its own root.
    const OTHER: &str = "title   Other\nlinux   /vmlinuz-linux\ninitrd  /initramfs-linux.img\noptions root=PARTUUID=other rw\n";
    const LTS: &str = "title   Arch Linux (linux-lts)\nlinux   /vmlinuz-linux\ninitrd  /initramfs-linux.img\noptions root=PARTUUID=abc rootflags=subvol=@ rw quiet\n";

    fn running(r: &Path, cmdline: &str) {
        assert!(std::fs::create_dir_all(r.join("proc")).is_ok());
        assert!(std::fs::write(r.join("proc/cmdline"), format!("{cmdline}\n")).is_ok());
    }

    fn set_var(r: &Path, name: &str, value: &str) {
        let mach = m(r, Script::default());
        let vars = crate::limine::EfiVars::of(&mach);
        assert!(std::fs::create_dir_all(&vars.dir).is_ok());
        let _ = std::fs::remove_file(
            vars.dir
                .join(format!("{name}-{}", crate::limine::LOADER_GUID)),
        );
        assert!(vars.set(&Script::default(), name, value).is_ok());
    }

    #[test]
    fn on_a_shared_efi_partition_only_this_systems_entry_is_the_normal_one() {
        // `a_other.conf` sorts first and is another installation's: never
        // the entry the fallback copies, whatever names it.
        let t = esp(&[("a_other.conf", OTHER), ("b_linux.conf", ARCH)]).expect("test fixture");
        let r = t.path();
        let normal = || normal_entry(&m(r, Script::default())).map(|e| e.file);
        running(
            r,
            "BOOT_IMAGE=/vmlinuz-linux root=PARTUUID=abc rootflags=subvol=@ rw",
        );
        assert_eq!(normal().as_deref(), Some("b_linux.conf"));
        // Not when loader.conf or the boot default names it either.
        assert!(
            std::fs::write(r.join("boot/loader/loader.conf"), "default a_other.conf\n").is_ok()
        );
        set_var(r, "LoaderEntryDefault", "a_other.conf");
        assert_eq!(normal().as_deref(), Some("b_linux.conf"));
        // Without a root on the command line, the entry this boot came
        // through decides, by its id with or without `.conf`.
        running(r, "quiet");
        set_var(r, "LoaderEntrySelected", "b_linux");
        assert_eq!(normal().as_deref(), Some("b_linux.conf"));
        // Only the other system's entries: none is this one's.
        assert!(std::fs::remove_file(r.join("boot/loader/entries/b_linux.conf")).is_ok());
        running(r, "root=PARTUUID=abc rw");
        assert_eq!(normal(), None);
    }

    #[test]
    fn the_entry_this_boot_came_through_then_the_chosen_default_is_the_normal_one() {
        let t = esp(&[("b_linux.conf", ARCH), ("c_linux-lts.conf", LTS)]).expect("test fixture");
        let r = t.path();
        let normal = || normal_entry(&m(r, Script::default())).map(|e| e.file);
        running(r, "root=PARTUUID=abc rootflags=subvol=@ rw quiet");
        assert_eq!(normal().as_deref(), Some("b_linux.conf"));
        set_var(r, "LoaderEntryDefault", "c_linux-lts.conf");
        assert_eq!(normal().as_deref(), Some("c_linux-lts.conf"));
        set_var(r, "LoaderEntrySelected", "b_linux.conf");
        assert_eq!(normal().as_deref(), Some("b_linux.conf"));
        // An update fallback entry this boot came through is never one.
        set_var(
            r,
            "LoaderEntrySelected",
            "simurvan-fallback-00000000000000aa.conf",
        );
        assert_eq!(normal().as_deref(), Some("c_linux-lts.conf"));
    }

    #[test]
    fn arm_never_makes_another_systems_entry_the_default() {
        let t = esp(&[("a_other.conf", OTHER)]).expect("test fixture");
        let r = t.path();
        running(r, "root=PARTUUID=abc rootflags=subvol=@ rw");
        let mach = m(r, Script::default());
        assert_eq!(arm(&mach).ok(), Some(false));
        assert!(!is_armed(&mach));
        assert!(mach.exec.seen().is_empty(), "{:?}", mach.exec.seen());
        assert!(!r.join("boot/simurvan-fallback").exists());
        assert_eq!(ls(&r.join("boot/loader/entries")), ["a_other.conf"]);
    }

    #[test]
    fn arm_copies_the_kernel_writes_the_entry_and_makes_it_default() {
        let t = esp(&[("b_linux.conf", ARCH)]).expect("test fixture");
        let r = t.path();
        let s = Script::default()
            .any_out("bootctl set-default simurvan-fallback-", "")
            .out("bootctl set-default ", "");
        let mach = m(r, s);
        assert_eq!(arm(&mach).ok(), Some(true));
        assert!(is_armed(&mach));
        let (id, entry) = armed_entry(r);
        assert_eq!(armed_id(&mach).as_deref(), Some(id.as_str()));
        assert!(
            mach.exec
                .seen()
                .iter()
                .any(|c| c == &format!("bootctl set-default {id}"))
        );
        let fb = r.join("boot/simurvan-fallback");
        let files = ls(&fb);
        assert_eq!(files.len(), 4, "{files:?}"); // 3 images + armed
        for f in files.iter().filter(|f| *f != "armed") {
            let source = f.split_once('-').map(|(_, n)| n).unwrap_or_default();
            assert_eq!(
                std::fs::read(fb.join(f)).ok(),
                std::fs::read(r.join("boot").join(source)).ok(),
                "{f}"
            );
            assert!(
                entry.contains(&format!("/simurvan-fallback/{f}\n")),
                "{entry}"
            );
        }
        assert!(
            entry.contains(
                "options root=PARTUUID=abc zswap.enabled=0 rootflags=subvol=@ rw rootfstype=btrfs\n"
            ),
            "{entry}"
        );
        // The entry it wrote is never taken for the normal one.
        assert_eq!(
            normal_entry(&mach).map(|e| e.file).as_deref(),
            Some("b_linux.conf")
        );
        assert!(disarm(&mach).is_ok());
        assert!(!is_armed(&mach));
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        // Disarming again does nothing.
        assert!(disarm(&mach).is_ok());
    }

    #[test]
    fn disarm_gives_back_the_default_the_admin_chose() {
        // `bootctl set-default arch-lts.conf` before the update: the update
        // ends with that default again, not with none (audit SYS-18).
        let t = esp(&[("b_linux.conf", ARCH)]).expect("test fixture");
        let r = t.path();
        let s = Script::default()
            .any_out("bootctl set-default simurvan-fallback-", "")
            .out("bootctl set-default arch-lts.conf", "");
        let mach = m(r, s);
        let vars = crate::limine::EfiVars::of(&mach);
        assert!(std::fs::create_dir_all(&vars.dir).is_ok());
        assert!(
            vars.set(&Script::default(), "LoaderEntryDefault", "arch-lts.conf")
                .is_ok()
        );
        assert_eq!(arm(&mach).ok(), Some(true));
        let (id, _) = armed_entry(r);
        assert_eq!(armed_id(&mach).as_deref(), Some(id.as_str()));
        let off = disarm(&mach);
        assert!(off.is_ok(), "{off:?}");
        assert!(!is_armed(&mach));
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        assert_eq!(
            mach.exec.seen().last().map(String::as_str),
            Some("bootctl set-default arch-lts.conf")
        );
    }

    #[test]
    fn a_default_that_cannot_be_read_stops_arm_before_anything_changes() {
        // Whether the admin chose a default cannot be told, so the update
        // could not give it back: it does not start (audit SYS-18).
        let t = esp(&[("b_linux.conf", ARCH)]).expect("test fixture");
        let r = t.path();
        let mach = m(r, Script::default());
        let vars = crate::limine::EfiVars::of(&mach);
        assert!(std::fs::create_dir_all(&vars.dir).is_ok());
        let var = vars
            .dir
            .join(format!("LoaderEntryDefault-{}", crate::limine::LOADER_GUID));
        assert!(std::fs::write(&var, [7u8, 0]).is_ok());
        let got = arm(&mach);
        assert!(
            matches!(&got, Err(Error::Invalid(e)) if e.contains("LoaderEntryDefault")),
            "{got:?}"
        );
        assert!(!is_armed(&mach));
        assert!(mach.exec.seen().is_empty(), "{:?}", mach.exec.seen());
        assert!(!r.join("boot/simurvan-fallback").exists());
    }

    #[test]
    fn a_new_kernel_gets_new_files_and_the_old_ones_go_after_the_switch() {
        let t = esp(&[("b_linux.conf", ARCH)]).expect("test fixture");
        let r = t.path();
        let s = Script::default()
            .any_out("bootctl set-default simurvan-fallback-", "")
            .any_out("bootctl set-default simurvan-fallback-", "");
        let mach = m(r, s);
        assert_eq!(arm(&mach).ok(), Some(true));
        let (first, _) = armed_entry(r);
        let before = ls(&r.join("boot/simurvan-fallback"));
        assert!(std::fs::write(r.join("boot/initramfs-linux.img"), "new").is_ok());
        assert_eq!(arm(&mach).ok(), Some(true));
        let (second, entry) = armed_entry(r);
        assert_ne!(first, second);
        let after = ls(&r.join("boot/simurvan-fallback"));
        assert_eq!(after.len(), 4, "{after:?}");
        // kernel and microcode unchanged: same files, never rewritten
        assert_eq!(
            after.iter().filter(|f| before.contains(f)).count(),
            3,
            "{before:?} {after:?}"
        );
        let new = after
            .iter()
            .find(|f| !before.contains(f))
            .cloned()
            .unwrap_or_default();
        assert!(new.ends_with("-initramfs-linux.img"), "{new}");
        assert!(entry.contains(&new), "{entry}");
        // only the new entry is left
        assert_eq!(
            ls(&r.join("boot/loader/entries")),
            vec!["b_linux.conf".to_owned(), second]
        );
    }

    #[test]
    fn never_overwrites_a_file_with_other_contents_that_a_boot_entry_names() {
        // The copy is named by the entry that is the boot default now
        // (another update's fallback, or one an admin made the default):
        // it is never touched, whatever it holds.
        let t = esp(&[("b_linux.conf", ARCH)]).expect("test fixture");
        let r = t.path();
        let h = hash_file(&r.join("boot/vmlinuz-linux")).unwrap_or(0);
        let fb = r.join("boot/simurvan-fallback");
        assert!(std::fs::create_dir_all(&fb).is_ok());
        let name = format!("{h:016x}-vmlinuz-linux");
        assert!(std::fs::write(fb.join(&name), "other").is_ok());
        let id = "simurvan-fallback-00000000000000aa.conf";
        assert!(
            std::fs::write(
                r.join("boot/loader/entries").join(id),
                format!("title x\nlinux /simurvan-fallback/{name}\n")
            )
            .is_ok()
        );
        let mach = m(r, Script::default());
        let vars = crate::limine::EfiVars::of(&mach);
        assert!(std::fs::create_dir_all(&vars.dir).is_ok());
        assert!(
            vars.set(&Script::default(), "LoaderEntryDefault", id)
                .is_ok()
        );
        assert!(arm(&mach).is_err());
        assert!(!is_armed(&mach));
        assert!(mach.exec.seen().is_empty(), "{:?}", mach.exec.seen());
        assert_eq!(read(&fb.join(&name)), "other");
    }

    fn read(p: &Path) -> String {
        std::fs::read_to_string(p).unwrap_or_default()
    }

    #[test]
    fn a_copy_cut_short_by_a_power_cut_is_placed_again() {
        // audit SY-4: power lost between the rename and its sync leaves the
        // copy's name with other bytes (0 on FAT). Nothing names it yet,
        // so the next arm replaces it instead of refusing every update.
        let t = esp(&[("b_linux.conf", ARCH)]).expect("test fixture");
        let r = t.path();
        let h = hash_file(&r.join("boot/vmlinuz-linux")).unwrap_or(0);
        let fb = r.join("boot/simurvan-fallback");
        assert!(std::fs::create_dir_all(&fb).is_ok());
        let name = format!("{h:016x}-vmlinuz-linux");
        assert!(std::fs::write(fb.join(&name), "").is_ok());
        let mach = m(
            r,
            Script::default().any_out("bootctl set-default simurvan-fallback-", ""),
        );
        let got = arm(&mach);
        assert_eq!(got.as_ref().ok(), Some(&true), "{got:?}");
        assert!(is_armed(&mach));
        assert_eq!(read(&fb.join(&name)), read(&r.join("boot/vmlinuz-linux")));
        let (_, entry) = armed_entry(r);
        assert!(entry.contains(&name), "{entry}");
    }

    #[test]
    fn an_entry_cut_short_by_a_power_cut_is_written_again() {
        // The same for the entry: a fallback entry of the name arm writes,
        // with other bytes, that is neither armed nor the default.
        let t = esp(&[("b_linux.conf", ARCH)]).expect("test fixture");
        let r = t.path();
        let s = Script::default()
            .any_out("bootctl set-default simurvan-fallback-", "")
            .out("bootctl set-default ", "");
        let mach = m(r, s);
        assert_eq!(arm(&mach).ok(), Some(true));
        let (id, text) = armed_entry(r);
        assert!(disarm(&mach).is_ok());
        let entry = r.join("boot/loader/entries").join(&id);
        assert!(std::fs::write(&entry, "").is_ok());
        let mach = m(
            r,
            Script::default().any_out("bootctl set-default simurvan-fallback-", ""),
        );
        let got = arm(&mach);
        assert_eq!(got.as_ref().ok(), Some(&true), "{got:?}");
        assert_eq!(read(&entry), text);
        assert_eq!(armed_id(&mach).as_deref(), Some(id.as_str()));
    }

    #[test]
    fn no_entries_means_nothing_to_arm() {
        let t = esp(&[]).expect("test fixture");
        let mach = m(t.path(), Script::default());
        assert_eq!(arm(&mach).ok(), Some(false));
        assert!(!is_armed(&mach));
        assert!(mach.exec.seen().is_empty(), "{:?}", mach.exec.seen());
    }

    #[test]
    fn a_failed_bootctl_leaves_the_fallback_unarmed() {
        let t = esp(&[("b_linux.conf", ARCH)]).expect("test fixture");
        let mach = m(
            t.path(),
            Script::default().any_fail("bootctl set-default simurvan-fallback-", "no EFI"),
        );
        assert!(arm(&mach).is_err());
        assert!(!is_armed(&mach));
    }

    #[test]
    fn a_missing_kernel_file_fails_before_bootctl() {
        let t = esp(&[("b_linux.conf", ARCH)]).expect("test fixture");
        assert!(std::fs::remove_file(t.path().join("boot/initramfs-linux.img")).is_ok());
        let mach = m(t.path(), Script::default());
        assert!(arm(&mach).is_err());
        assert!(!is_armed(&mach));
        assert!(mach.exec.seen().is_empty(), "{:?}", mach.exec.seen());
    }
}
