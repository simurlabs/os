//! Repairing an installed Simurvan from the ISO (ADR 0027 D; installer
//! comparison, gap 8): find it, unlock it, mount it the way it boots, and
//! run its own tools inside it (`simurvan rollback`, `simurvan boot`,
//! `simurvan doctor`) through `arch-chroot`. Every change is one of those
//! tools' own, which keep the current system and can be undone, with the
//! exceptions those tools cannot make: a copy of Limine on the EFI
//! partition that is gone or cut short is put back, and a Limine menu that
//! is gone is written again, the way the install wrote them
//! (`rebuild_menu`), before those tools run.

use crate::disks::{ESP_NAME, ROOT_NAME};
use crate::plan::SUBVOLUMES;
use crate::secret::write_secret;
use rustix::fd::{AsRawFd, OwnedFd};
use rustix::fs::{Mode, OFlags, ResolveFlags, mkdirat, open as open_dir, openat2};
use simurvan_system::limine::{self, KernelFiles, Own};
use simurvan_system::{Exec, Machine};

/// Where the installed system is mounted.
pub const MNT: &str = "/mnt";
/// The device-mapper name of an unlocked root.
pub const MAPPER: &str = "simurvan-rescue";
/// The passphrase, for the moment `cryptsetup open` reads it.
const KEY: &str = "/run/simurvan/rescue-key";
/// Where an installed root records its own EFI partition's PARTUUID
/// (ADR 0098, audit IC-4): the install writes it, the repair reads it.
pub const ESP_RECORD: &str = "/etc/simurvan/esp";

/// A `Simurvan EFI` partition on the root's disk.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Esp {
    pub path: String,
    /// Its GPT partition GUID, lowercase, when lsblk gave one.
    pub partuuid: Option<String>,
}

/// An installed Simurvan found on this machine.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Found {
    /// Its root partition (`PARTLABEL=Simurvan`).
    pub root: String,
    /// Every `Simurvan EFI` partition on the same disk. Which one is its
    /// own is decided once the root is mounted, by what it records
    /// ([`ESP_RECORD`]); with two installs on one disk the first is not
    /// a guess (audit IC-4).
    pub esps: Vec<Esp>,
    /// The root is LUKS: a passphrase or the recovery key opens it.
    pub encrypted: bool,
    /// Its disk's size and model, for the list.
    pub disk: String,
}

#[derive(serde::Deserialize)]
struct Lsblk {
    blockdevices: Vec<Dev>,
}

#[derive(serde::Deserialize)]
struct Dev {
    path: String,
    #[serde(default)]
    pkname: Option<String>,
    #[serde(default)]
    partlabel: Option<String>,
    #[serde(default)]
    partuuid: Option<String>,
    #[serde(default)]
    fstype: Option<String>,
    #[serde(default)]
    model: Option<String>,
    #[serde(default)]
    size: Option<u64>,
}

/// Every installed Simurvan: a partition labelled `Simurvan` holding btrfs
/// or LUKS, with the `Simurvan EFI` partition of its disk.
///
/// # Errors
///
/// lsblk fails or its output cannot be read: the disks were not read,
/// which is never "none found" (audit RX-IN-9).
pub fn find<E: Exec>(m: &Machine<E>) -> Result<Vec<Found>, String> {
    let out = m
        .exec
        .output(
            "lsblk",
            &[
                "-J",
                "-b",
                "-l",
                "-p",
                "-o",
                "PATH,PKNAME,PARTLABEL,PARTUUID,FSTYPE,MODEL,SIZE",
            ],
        )
        .map_err(|e| format!("this computer's disks could not be read: {e}"))?;
    parse(&out)
}

fn parse(json: &str) -> Result<Vec<Found>, String> {
    let l = serde_json::from_str::<Lsblk>(json)
        .map_err(|e| format!("this computer's disks could not be read: lsblk's output: {e}"))?;
    let devs = l.blockdevices;
    Ok(devs
        .iter()
        .filter(|d| {
            d.partlabel.as_deref() == Some(ROOT_NAME)
                && matches!(d.fstype.as_deref(), Some("btrfs" | "crypto_LUKS"))
        })
        .map(|d| {
            let parent = d.pkname.clone().unwrap_or_default();
            let esps = devs
                .iter()
                .filter(|e| {
                    e.pkname.as_deref() == Some(parent.as_str())
                        && e.partlabel.as_deref() == Some(ESP_NAME)
                })
                .map(|e| Esp {
                    path: e.path.clone(),
                    partuuid: e
                        .partuuid
                        .as_deref()
                        .map(|u| u.trim().to_ascii_lowercase())
                        .filter(|u| !u.is_empty()),
                })
                .collect();
            let disk = devs
                .iter()
                .find(|x| x.path == parent)
                .map(|x| {
                    format!(
                        "{}  {}  {}",
                        x.path,
                        crate::disks::human(x.size.unwrap_or(0)),
                        x.model.as_deref().unwrap_or("").trim()
                    )
                })
                .unwrap_or(parent);
            Found {
                root: d.path.clone(),
                esps,
                encrypted: d.fstype.as_deref() == Some("crypto_LUKS"),
                disk: disk.trim().to_owned(),
            }
        })
        .collect())
}

/// Unlock (when encrypted) and mount `f` at [`MNT`] the way it boots: `@`
/// at `/`, its other subvolumes, then its own EFI partition at `/boot`
/// ([`own_esp`]).
///
/// # Errors
///
/// Says what failed; whatever was opened or mounted is let go again.
pub fn open<E: Exec>(m: &Machine<E>, f: &Found, secret: &str) -> Result<(), String> {
    if f.esps.is_empty() {
        return Err(format!(
            "{} has no \"{ESP_NAME}\" partition on its disk",
            f.root
        ));
    }
    let dev = if f.encrypted {
        // A mapping left open by an earlier unlock (its /mnt only lazily
        // let go) makes cryptsetup refuse whatever the passphrase (audit
        // IM-05): it is the repair's own, so it is closed first.
        close_mapping(m)?;
        let key = m.path(KEY);
        write_secret(&key, secret)?;
        let r = m.exec.output(
            "cryptsetup",
            &[
                "open",
                "--key-file",
                &key.to_string_lossy(),
                &f.root,
                MAPPER,
            ],
        );
        let _ = std::fs::remove_file(&key);
        r.map_err(|e| unlock_error(&e))?;
        format!("/dev/mapper/{MAPPER}")
    } else {
        f.root.clone()
    };
    mount_all(m, &dev, f).map_err(|e| match close(m) {
        Ok(()) => e,
        Err(c) => format!("{e}; {c}"),
    })
}

/// Which of `esps` is the mounted root's own (ADR 0098, audit IC-4): the
/// one whose PARTUUID it records in [`ESP_RECORD`]. A root installed
/// before that record existed has none: then only a disk with exactly one
/// `Simurvan EFI` says which. Anything else (two and no record, a record
/// naming none of them, a record that is not a partition GUID) is refused:
/// a repair writes Limine and kernels to the ESP it mounts, and another
/// install's would be damaged while this one stays broken.
///
/// # Errors
///
/// Says why no ESP can be told to be this root's.
fn own_esp<'a>(recorded: Option<&str>, esps: &'a [Esp]) -> Result<&'a Esp, String> {
    let all = || {
        esps.iter()
            .map(|e| e.path.as_str())
            .collect::<Vec<_>>()
            .join(", ")
    };
    match recorded {
        Some(id) => esps
            .iter()
            .find(|e| e.partuuid.as_deref() == Some(id))
            .ok_or_else(|| {
                format!(
                    "this system records its EFI partition as PARTUUID {id} ({ESP_RECORD}), and no \"{ESP_NAME}\" partition on its disk ({}) is that one: nothing is mounted at /boot, so no other install's is touched",
                    all()
                )
            }),
        None => match esps {
            [one] => Ok(one),
            _ => Err(format!(
                "its disk has {} \"{ESP_NAME}\" partitions ({}), one of them another install's, and this system does not record which is its own ({ESP_RECORD}, written by newer installs): nothing is mounted at /boot, so neither is touched",
                esps.len(),
                all()
            )),
        },
    }
}

/// The PARTUUID the mounted root records as its own ESP's, lowercase;
/// `None` when it records none (an install from before [`ESP_RECORD`]).
///
/// # Errors
///
/// When the record cannot be read or is not a partition GUID.
fn recorded_esp<E: Exec>(m: &Machine<E>) -> Result<Option<String>, String> {
    match std::fs::read_to_string(m.path(&format!("{MNT}{ESP_RECORD}"))) {
        Ok(s) => {
            let id = s.trim().to_ascii_lowercase();
            let guid = id.len() == 36
                && id.char_indices().all(|(i, c)| {
                    if matches!(i, 8 | 13 | 18 | 23) {
                        c == '-'
                    } else {
                        c.is_ascii_hexdigit()
                    }
                });
            if guid {
                Ok(Some(id))
            } else {
                Err(format!(
                    "{ESP_RECORD} does not hold a partition GUID, so its EFI partition cannot be told: nothing is mounted at /boot"
                ))
            }
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(format!("{ESP_RECORD}: {e}")),
    }
}

/// What a failed `cryptsetup open` means for the person. Only its answer
/// for a key that opens no slot (exit status 2, "No key available") is a
/// wrong passphrase; anything else (no dm-crypt, a busy or missing
/// device) is said as cryptsetup said it, since typing again cannot help.
fn unlock_error(e: &simurvan_system::Error) -> String {
    match e {
        simurvan_system::Error::Failed { code, stderr, .. }
            if *code == Some(2) || stderr.contains("No key available") =>
        {
            "that passphrase or recovery key does not open it".to_owned()
        }
        _ => format!("it could not be unlocked: {e}"),
    }
}

/// Close the repair's LUKS mapping when it is open.
///
/// # Errors
///
/// When it stays open: something still uses the system mounted from it.
fn close_mapping<E: Exec>(m: &Machine<E>) -> Result<(), String> {
    if !m.path(&format!("/dev/mapper/{MAPPER}")).exists() {
        return Ok(());
    }
    m.exec
        .output("cryptsetup", &["close", MAPPER])
        .map(drop)
        .map_err(|e| {
            format!(
                "{MAPPER} from an earlier unlock is still open ({e}): something still uses the system at {MNT}; leave any shell in it and try again"
            )
        })
}

const DIR_FLAGS: OFlags = OFlags::PATH.union(OFlags::DIRECTORY).union(OFlags::CLOEXEC);
const CONFINED: ResolveFlags = ResolveFlags::BENEATH
    .union(ResolveFlags::NO_SYMLINKS)
    .union(ResolveFlags::NO_XDEV);

fn mount_dir(root: &OwnedFd, path: &str, create: bool) -> rustix::io::Result<OwnedFd> {
    let path = path.trim_start_matches('/');
    let resolve =
        |dir: &OwnedFd, name: &str| openat2(dir, name, DIR_FLAGS, Mode::empty(), CONFINED);
    if !create {
        return resolve(root, path);
    }

    // Like mkdir -p, but every mkdir is relative to a pinned directory.
    let mut dir = resolve(root, ".")?;
    for name in path.split('/') {
        dir = match resolve(&dir, name) {
            Err(rustix::io::Errno::NOENT) => {
                match mkdirat(&dir, name, Mode::from_raw_mode(0o777)) {
                    Ok(()) | Err(rustix::io::Errno::EXIST) => {}
                    Err(e) => return Err(e),
                }
                resolve(&dir, name)?
            }
            result => result?,
        };
    }
    Ok(dir)
}

/// The path that names `dir` itself, whatever its name is now: the
/// procfs link of this process's FD, then `.`, so the link is followed
/// as a directory and never as the last component.
fn pinned(dir: &OwnedFd) -> String {
    format!("/proc/{}/fd/{}/.", std::process::id(), dir.as_raw_fd())
}

fn mount_at<E: Exec>(
    m: &Machine<E>,
    args: &[&str],
    target: &OwnedFd,
) -> Result<(), simurvan_system::Error> {
    // Keep the parent's FD open through mount. Disable canonicalization and
    // helpers so libmount hands the kernel this reference, not a pathname
    // looked up again in the installed system. The trailing /. also makes
    // the procfs magic link an intermediate component for move_mount(2).
    let to = pinned(target);
    let mut command = vec!["--no-canonicalize", "--internal-only", "--no-mtab"];
    command.extend_from_slice(args);
    command.push(&to);
    m.exec.output("mount", &command).map(drop)
}

fn mount_all<E: Exec>(m: &Machine<E>, dev: &str, f: &Found) -> Result<(), String> {
    let [(root_sub, _), children @ ..] = SUBVOLUMES;
    m.exec
        .output("mount", &["-o", &format!("subvol={root_sub}"), dev, MNT])
        .map_err(|e| format!("mount {root_sub}: {e}"))?;
    let root = open_dir(m.path(MNT), DIR_FLAGS | OFlags::NOFOLLOW, Mode::empty())
        .map_err(|e| format!("open {MNT}: {e}"))?;
    for (sub, path) in children {
        let option = format!("subvol={sub}");
        let to = mount_dir(&root, path, true)
            .map_err(|e| format!("open mount directory {path}: {e}"))?;
        mount_at(m, &["-o", &option, dev], &to).map_err(|e| format!("mount {sub}: {e}"))?;
    }
    let recorded = recorded_esp(m)?;
    let esp = own_esp(recorded.as_deref(), &f.esps)?;
    let boot =
        mount_dir(&root, "/boot", false).map_err(|e| format!("open mount directory /boot: {e}"))?;
    // FAT only: an EFI partition holds no symlinks, so what the repair
    // writes under /boot (rebuild_menu) stays on the partition. A
    // partition labelled "Simurvan EFI" with another filesystem on it is
    // refused rather than mounted.
    mount_at(m, &["-t", "vfat", esp.path.as_str()], &boot)
        .map_err(|e| format!("mount the EFI partition: {e}"))?;
    Ok(())
}

/// Let it go: unmount everything under [`MNT`] (lazily when something
/// still uses it), close the LUKS mapping.
///
/// # Errors
///
/// When the mapping stays open (a lazily unmounted system still in use):
/// the next unlock closes it, and says so if it still cannot.
pub fn close<E: Exec>(m: &Machine<E>) -> Result<(), String> {
    let _ = m.exec.output("sync", &[]);
    if m.exec.output("umount", &["-R", MNT]).is_err() {
        // The kernel detaches the entire mount tree, including mounts whose
        // directory was renamed, without walking child paths in userspace.
        let _ = m.exec.output("umount", &["-l", MNT]);
    }
    close_mapping(m)
}

/// What the repair can do, each one the installed system's own tool.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Job {
    /// `simurvan rollback --factory`.
    Factory,
    /// `simurvan rollback N`.
    Rollback(u32),
    /// Limine's copies put back and its menu made again when they are gone
    /// ([`rebuild_menu`]), then `simurvan boot limine-update` and `simurvan
    /// boot config`.
    Boot,
    /// `simurvan doctor`.
    Doctor,
}

impl Job {
    pub fn label(&self) -> String {
        match self {
            Self::Factory => "Back to the system as installed (your files in /home stay)".into(),
            Self::Rollback(n) => format!("Back to snapshot {n}"),
            Self::Boot => "Repair the boot loader (Limine and its menu)".into(),
            Self::Doctor => "Check the system (simurvan doctor)".into(),
        }
    }
}

/// Run `job` inside the mounted system; its whole output, and whether it
/// succeeded.
pub fn run<E: Exec>(m: &Machine<E>, job: &Job) -> (bool, String) {
    let ch = |args: &[&str]| {
        let mut a = vec![MNT];
        a.extend_from_slice(args);
        m.exec.output("arch-chroot", &a)
    };
    let r = match job {
        Job::Factory => ch(&["simurvan", "rollback", "--factory"]),
        Job::Rollback(n) => ch(&["simurvan", "rollback", &n.to_string()]),
        Job::Boot => {
            // Both tools need the menu: `limine-update` does nothing
            // without it and `boot config` reads it (review of the
            // install path), so a deleted one is made first. Neither puts
            // back the removable copy of Limine (review of #285), so that
            // is done here too, whether the menu is there or not.
            let made = match rebuild_menu(m) {
                Ok(made) => made,
                Err(e) => return (false, e),
            };
            ch(&["simurvan", "boot", "limine-update"])
                .and_then(|a| ch(&["simurvan", "boot", "config"]).map(|b| format!("{made}{a}{b}")))
        }
        Job::Doctor => ch(&["simurvan", "doctor"]),
    };
    match r {
        Ok(out) => (true, out),
        Err(e) => (false, e.to_string()),
    }
}

/// Limine on the EFI partition of the system mounted at [`MNT`], made
/// whole again the way the install wrote it ([`crate::steps::install_limine`]):
/// first every copy of Limine's binary that is gone or cut short is put back
/// from the system's limine package ([`limine::mend_binaries`]: staged
/// beside its place, synced and renamed, so a failed write leaves the copy
/// as it was); then, when the menu (`limine.conf`) is gone, a slot that is
/// not whole is filled again from the kernel on the EFI partition and the
/// menu is written last, with the standard entries and the kernel command
/// line the system keeps ([`kept_cmdline`]). The other systems are `simurvan
/// boot config`'s, which runs next. A step that fails stops it before the
/// menu is written, so the next repair sees what is still missing and does
/// it again: a menu that is there never stands for copies that are not.
/// Returns what it said; empty when nothing was missing.
///
/// # Errors
///
/// When the menu is gone and the kernel is not on the EFI partition or no
/// command line is kept anywhere (a menu without the root would not boot
/// either; nothing is written then, nothing of the menu is guessed), or
/// when a copy or a write fails.
fn rebuild_menu<E: Exec>(m: &Machine<E>) -> Result<String, String> {
    let target = Machine {
        root: m.path(MNT),
        exec: &m.exec,
        arch: m.arch,
    };
    let esp = target.path(limine::ESP);
    let menu = if esp.join(limine::CONFIG).exists() {
        None
    } else {
        Some(menu_to_write(&target)?)
    };
    let mended = limine::mend_binaries(&target)
        .map_err(|e| format!("Limine's copy on the EFI partition could not be put back: {e}"))?;
    let mut said: Vec<String> = mended
        .iter()
        .map(|copy| {
            format!(
                "Limine's copy {}/{copy} was missing or cut short: put back from {}.\n",
                limine::ESP,
                limine::limine_shipped(target.arch)
            )
        })
        .collect();
    let Some((files, cmdline, from)) = menu else {
        return Ok(said.concat());
    };
    let why = |e: &dyn std::fmt::Display| {
        format!("Limine's menu is gone and could not be made again: {e}")
    };
    for slot in [limine::SLOT_A, limine::SLOT_B] {
        if limine::slot_ok(&esp, slot).is_err() {
            limine::fill_slot(&esp, slot, &esp, &files).map_err(|e| why(&e))?;
        }
    }
    let mut config = limine::standard(&files, &cmdline);
    if limine::place_wallpaper(&target).map_err(|e| why(&e))? {
        config = config.with_look();
    }
    // Last: with the menu there, the next repair leaves the menu to the
    // system's tools, so everything it needs is in place first.
    limine::write_config(&target, &config).map_err(|e| why(&e))?;
    said.push(format!(
        "Limine's menu was gone: made again from this system, with the kernel command line from {from}.\n"
    ));
    Ok(said.concat())
}

/// What a menu made again is written from, checked before anything is
/// written: the kernel files on the EFI partition and the kernel command
/// line the system keeps, with where it was found.
///
/// # Errors
///
/// When the kernel is not on the EFI partition or no command line is kept.
fn menu_to_write<E: Exec>(target: &Machine<E>) -> Result<(KernelFiles, String, String), String> {
    let esp = target.path(limine::ESP);
    let why = |e: &dyn std::fmt::Display| {
        format!("Limine's menu is gone and could not be made again: {e}")
    };
    let mut files = KernelFiles::arch_linux(None);
    for f in [&files.kernel, &files.initramfs] {
        if !esp.join(f).is_file() {
            return Err(why(&format!(
                "{f} is not on the EFI partition, so there is no kernel to start"
            )));
        }
    }
    if !esp
        .join(files.fallback_initramfs.as_deref().unwrap_or_default())
        .is_file()
    {
        files.fallback_initramfs = None;
    }
    let (cmdline, from) = kept_cmdline(target).ok_or_else(|| {
        why(&format!(
            "the kernel command line (`root=`) is kept nowhere on this system ({}, {}, {})",
            limine::CONFIG_PREV,
            limine::KNOWN_GOOD_CONFIG,
            crate::hardware_install::RECORD
        ))
    })?;
    Ok((files, cmdline, from))
}

/// The kernel command line the mounted system keeps, newest first, and
/// where it was found: Simurvan's entry in the menu before its last change
/// ([`limine::CONFIG_PREV`]), the entry of the removable path's own config
/// ([`limine::KNOWN_GOOD_CONFIG`]), then the line the install wrote
/// ([`crate::hardware_install::RECORD`]). Only a line naming the root.
fn kept_cmdline<E: Exec>(target: &Machine<E>) -> Option<(String, String)> {
    let esp = target.path(limine::ESP);
    let config = |rel: &str| {
        let text = std::fs::read_to_string(esp.join(rel)).ok()?;
        limine::Config::parse(&text).ok()
    };
    let names_root =
        |l: &str| l.lines().count() == 1 && l.split_whitespace().any(|w| w.starts_with("root="));
    let prev =
        config(limine::CONFIG_PREV).and_then(|c| c.entry(Own::Current).map(|e| e.cmdline.clone()));
    let known_good = config(limine::KNOWN_GOOD_CONFIG)
        .and_then(|c| c.entries.first().map(|e| e.cmdline.clone()));
    let recorded = std::fs::read_to_string(target.path(crate::hardware_install::RECORD))
        .ok()
        .and_then(|t| serde_json::from_str::<serde_json::Value>(&t).ok())
        .and_then(|v| v["kernel_cmdline"].as_str().map(str::to_owned));
    [
        (prev, limine::CONFIG_PREV),
        (known_good, limine::KNOWN_GOOD_CONFIG),
        (recorded, crate::hardware_install::RECORD),
    ]
    .into_iter()
    .find_map(|(l, from)| {
        let l = l?.trim().to_owned();
        names_root(&l).then(|| (l, from.to_owned()))
    })
}

/// The snapshots the system can go back to, newest first: (number, line).
///
/// # Errors
///
/// When the system's own `simurvan rollback --list` cannot run or fails
/// (a broken chroot is when the repair is needed): its error, never "no
/// snapshots" (audit IL-11).
pub fn snapshots<E: Exec>(m: &Machine<E>) -> Result<Vec<(u32, String)>, String> {
    let out = m
        .exec
        .output("arch-chroot", &[MNT, "simurvan", "rollback", "--list"])
        .map_err(|e| e.to_string())?;
    let mut v: Vec<(u32, String)> = out
        .lines()
        .filter_map(|l| {
            let n = l.split_whitespace().next()?.parse::<u32>().ok()?;
            Some((n, l.trim().to_owned()))
        })
        .collect();
    v.reverse();
    Ok(v)
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::fake::Script;

    const LSBLK: &str = r#"{"blockdevices":[
      {"path":"/dev/nvme0n1","pkname":null,"partlabel":null,"fstype":null,"model":"Samsung SSD 980","size":512110190592},
      {"path":"/dev/nvme0n1p1","pkname":"/dev/nvme0n1","partlabel":"EFI system partition","fstype":"vfat","model":null,"size":104857600},
      {"path":"/dev/nvme0n1p5","pkname":"/dev/nvme0n1","partlabel":"Simurvan EFI","fstype":"vfat","model":null,"size":1073741824},
      {"path":"/dev/nvme0n1p6","pkname":"/dev/nvme0n1","partlabel":"Simurvan","fstype":"crypto_LUKS","model":null,"size":107374182400},
      {"path":"/dev/sda","pkname":null,"partlabel":null,"fstype":null,"model":"USB","size":16000000000},
      {"path":"/dev/sda1","pkname":"/dev/sda","partlabel":"Simurvan","fstype":"ext4","model":null,"size":1000}
    ]}"#;

    /// Two finished installs on one disk (a second free-space install
    /// beside the first): each root with its own ESP, by PARTUUID.
    const TWO_ON_ONE_DISK: &str = r#"{"blockdevices":[
      {"path":"/dev/nvme0n1","pkname":null,"partlabel":null,"partuuid":null,"fstype":null,"model":"Samsung SSD 980","size":512110190592},
      {"path":"/dev/nvme0n1p5","pkname":"/dev/nvme0n1","partlabel":"Simurvan EFI","partuuid":"11111111-1111-4111-8111-111111111111","fstype":"vfat","model":null,"size":1073741824},
      {"path":"/dev/nvme0n1p6","pkname":"/dev/nvme0n1","partlabel":"Simurvan","partuuid":"66666666-6666-4666-8666-666666666666","fstype":"btrfs","model":null,"size":107374182400},
      {"path":"/dev/nvme0n1p7","pkname":"/dev/nvme0n1","partlabel":"Simurvan EFI","partuuid":"77777777-7777-4777-8777-777777777777","fstype":"vfat","model":null,"size":1073741824},
      {"path":"/dev/nvme0n1p8","pkname":"/dev/nvme0n1","partlabel":"Simurvan","partuuid":"88888888-8888-4888-8888-888888888888","fstype":"btrfs","model":null,"size":107374182400}
    ]}"#;

    /// The second install's root, opened with `record` (or none) as its
    /// `/etc/simurvan/esp`: what `open` said and every command it ran.
    fn open_second(record: Option<&str>) -> (Result<(), String>, Vec<String>) {
        let t = tempfile::tempdir().expect("temp dir");
        std::fs::create_dir_all(t.path().join("mnt/boot")).expect("boot");
        if let Some(r) = record {
            let p = t.path().join("mnt/etc/simurvan/esp");
            std::fs::create_dir_all(p.parent().expect("parent")).expect("etc");
            std::fs::write(&p, r).expect("record");
        }
        let found = parse(TWO_ON_ONE_DISK).expect("fixture");
        assert_eq!(found.len(), 2, "{found:?}");
        let f = found
            .into_iter()
            .find(|f| f.root == "/dev/nvme0n1p8")
            .expect("the second install");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default().lenient(),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = open(&m, &f, "");
        (r, m.exec.seen())
    }

    fn mount_sent(seen: &[String], args: &str) -> bool {
        let prefix = format!("mount --no-canonicalize --internal-only --no-mtab {args} /proc/");
        seen.iter()
            .any(|c| c.starts_with(&prefix) && c.ends_with("/."))
    }

    #[test]
    fn symlink_mount_directories_are_refused_before_mounting() {
        for (link, path, args) in [
            ("home", "/home", "-o subvol=@home /dev/nvme0n1p6"),
            ("var", "/var/log", "-o subvol=@log /dev/nvme0n1p6"),
            ("boot", "/boot", "-t vfat /dev/nvme0n1p5"),
        ] {
            let t = tempfile::tempdir().expect("temp dir");
            let root = t.path().join("mnt");
            let outside = t.path().join("outside");
            std::fs::create_dir(&root).expect("root");
            std::fs::create_dir(&outside).expect("outside");
            std::os::unix::fs::symlink(&outside, root.join(link)).expect("symlink");
            let mut f = parse(LSBLK).expect("fixture").remove(0);
            f.encrypted = false;
            let m = Machine {
                root: t.path().to_owned(),
                exec: Script::default().lenient(),
                arch: simurvan_system::Arch::X86_64,
            };
            let r = open(&m, &f, "");
            assert!(r.is_err_and(|e| e.starts_with(&format!("open mount directory {path}:"))));
            let seen = m.exec.seen();
            assert!(
                !seen
                    .iter()
                    .any(|c| c.starts_with("mount ") && c.contains(args)),
                "{seen:#?}"
            );
            if link == "boot" {
                assert!(mount_sent(&seen, "-o subvol=@pkg /dev/nvme0n1p6"));
            }
            assert!(seen.contains(&"umount -R /mnt".to_owned()), "{seen:#?}");
            assert_eq!(outside.read_dir().expect("outside").count(), 0);
        }
    }

    /// The mount target names the directory that was checked, even when
    /// its name is taken by a symlink afterwards: what goes through the
    /// path lands in the pinned directory, never where the link points.
    #[test]
    fn the_pinned_target_follows_the_checked_directory_not_its_name() {
        let t = tempfile::tempdir().expect("temp dir");
        let root = t.path().join("mnt");
        let outside = t.path().join("outside");
        std::fs::create_dir_all(root.join("var/log")).expect("var/log");
        std::fs::create_dir(&outside).expect("outside");
        let fd = open_dir(&root, DIR_FLAGS | OFlags::NOFOLLOW, Mode::empty()).expect("root");
        let log = mount_dir(&fd, "/var/log", false).expect("var/log");
        std::fs::rename(root.join("var"), root.join("moved")).expect("rename");
        std::os::unix::fs::symlink(&outside, root.join("var")).expect("symlink");
        std::fs::write(format!("{}/probe", pinned(&log)), "x").expect("write through");
        assert!(root.join("moved/log/probe").exists());
        assert_eq!(outside.read_dir().expect("outside").count(), 0);
        // A symlink later in the path is refused the same way.
        assert_eq!(
            mount_dir(&fd, "/var/log", true).map(drop),
            Err(rustix::io::Errno::LOOP)
        );
    }

    /// Set in the copy of this test binary that runs inside a user and
    /// mount namespace of its own (see the test below).
    const IN_USERNS: &str = "SIMURVAN_RESCUE_IN_USERNS";
    /// Set by CI where unprivileged user namespaces are known to work: the
    /// real mount test then fails instead of skipping when it cannot run.
    const REQUIRE_USERNS: &str = "SIMURVAN_REQUIRE_USERNS";
    const UNSHARE: [&str; 3] = ["--user", "--map-root-user", "--mount"];

    /// Why a bind mount cannot be made in an unprivileged user and mount
    /// namespace here, or `None` when it can.
    fn userns_mounts_refused(t: &std::path::Path) -> Option<String> {
        let (from, to) = (t.join("probe-from"), t.join("probe-to"));
        std::fs::create_dir(&from).expect("probe-from");
        std::fs::create_dir(&to).expect("probe-to");
        let (from, to) = (from.to_string_lossy(), to.to_string_lossy());
        let mut args = UNSHARE.to_vec();
        args.extend(["mount", "--no-canonicalize", "--internal-only"]);
        args.extend(["--no-mtab", "--bind", &from, &to]);
        match simurvan_system::System.output("unshare", &args) {
            Ok(_) => None,
            Err(e) => Some(e.to_string()),
        }
    }

    /// The real thing, not a script: the bind mount goes through
    /// `mount_at`, the helper `mount_all` mounts every subvolume and the
    /// EFI partition with, to the pinned `/proc/<pid>/fd/<fd>/.` target,
    /// after the checked directory's name has been taken by a symlink to
    /// a directory outside. It lands in the checked directory, and nothing
    /// lands outside. Run as root in an unprivileged user and mount
    /// namespace (this test binary again, under `unshare`), so it needs
    /// no privilege; skipped, saying why, where such namespaces are
    /// refused (the hosted CI runner's `AppArmor` restriction, a container's
    /// seccomp profile), unless `SIMURVAN_REQUIRE_USERNS` is set.
    #[test]
    fn a_real_mount_lands_in_the_pinned_directory_not_where_its_name_points() {
        let name =
            "rescue::tests::a_real_mount_lands_in_the_pinned_directory_not_where_its_name_points";
        if std::env::var_os(IN_USERNS).is_none() {
            let t = tempfile::tempdir().expect("temp dir");
            if let Some(why) = userns_mounts_refused(t.path()) {
                assert!(
                    std::env::var_os(REQUIRE_USERNS).is_none(),
                    "{REQUIRE_USERNS} is set, but a bind mount in a user namespace failed: {why}"
                );
                println!("skipped: no bind mount in an unprivileged user namespace here ({why})");
                return;
            }
            let exe = std::env::current_exe().expect("this test binary");
            let exe = exe.to_string_lossy();
            let mut args = UNSHARE.to_vec();
            args.extend([&*exe, "--exact", name, "--nocapture", "--test-threads=1"]);
            let out = std::process::Command::new("unshare")
                .args(&args)
                .env(IN_USERNS, "1")
                .output()
                .expect("unshare");
            let said = format!(
                "{}{}",
                String::from_utf8_lossy(&out.stdout),
                String::from_utf8_lossy(&out.stderr)
            );
            assert!(out.status.success(), "{said}");
            // The copy ran this test, not nothing.
            assert!(said.contains("1 passed"), "{said}");
            return;
        }

        let t = tempfile::tempdir().expect("temp dir");
        let root = t.path().join("mnt");
        let outside = t.path().join("outside");
        let from = t.path().join("subvolume");
        std::fs::create_dir_all(root.join("var/log")).expect("var/log");
        // What the swapped name leads to has a log of its own, so a mount
        // by name would succeed there.
        std::fs::create_dir_all(outside.join("log")).expect("outside/log");
        std::fs::create_dir(&from).expect("subvolume");
        std::fs::write(from.join("marker"), "x").expect("marker");
        let m = Machine {
            root: t.path().to_owned(),
            exec: simurvan_system::System,
            arch: simurvan_system::Arch::X86_64,
        };
        let fd = open_dir(&root, DIR_FLAGS | OFlags::NOFOLLOW, Mode::empty()).expect("root");
        let log = mount_dir(&fd, "/var/log", false).expect("var/log");
        // The name is swapped for a symlink to a directory outside after
        // the check and before the mount.
        std::fs::rename(root.join("var"), root.join("moved")).expect("rename");
        std::os::unix::fs::symlink(&outside, root.join("var")).expect("symlink");
        let from_arg = from.to_string_lossy();
        mount_at(&m, &["--bind", &from_arg], &log).expect("mount through the pinned target");

        assert!(root.join("moved/log/marker").exists());
        assert_eq!(outside.join("log").read_dir().expect("outside").count(), 0);
        let mountinfo = std::fs::read_to_string("/proc/self/mountinfo").expect("mountinfo");
        let at = root.join("moved/log");
        let at = at.to_string_lossy();
        let points: Vec<&str> = mountinfo
            .lines()
            .filter_map(|l| l.split(' ').nth(4))
            .collect();
        assert!(points.contains(&&*at), "{mountinfo}");
        let away = outside.join("log");
        let away = away.to_string_lossy();
        assert!(!points.contains(&&*away), "{mountinfo}");
    }

    /// Audit IC-4: the second install's repair mounts its own ESP (as its
    /// root records it), never the first install's, which comes first on
    /// the disk.
    #[test]
    fn a_second_install_on_the_disk_is_paired_with_its_own_efi_partition() {
        let (r, seen) = open_second(Some("77777777-7777-4777-8777-777777777777\n"));
        assert!(r.is_ok(), "{r:?}");
        assert!(mount_sent(&seen, "-t vfat /dev/nvme0n1p7"), "{seen:#?}");
        assert!(
            !seen.iter().any(|c| c.contains("/dev/nvme0n1p5")),
            "{seen:#?}"
        );
        // Written in capitals by hand: the same partition.
        let (r, seen) = open_second(Some(
            "77777777-7777-4777-8777-777777777777"
                .to_uppercase()
                .as_str(),
        ));
        assert!(r.is_ok(), "{r:?}");
        assert!(mount_sent(&seen, "-t vfat /dev/nvme0n1p7"));
    }

    /// Audit IC-4: two "Simurvan EFI" partitions and no record of which is
    /// this root's: the repair refuses, mounts neither and lets the root go.
    #[test]
    fn two_efi_partitions_and_no_record_is_refused() {
        let (r, seen) = open_second(None);
        assert!(
            r.as_ref()
                .is_err_and(|e| e.contains("/dev/nvme0n1p5") && e.contains("/dev/nvme0n1p7")),
            "{r:?}"
        );
        assert!(
            !mount_sent(&seen, "-t vfat /dev/nvme0n1p5")
                && !mount_sent(&seen, "-t vfat /dev/nvme0n1p7"),
            "{seen:#?}"
        );
        assert!(seen.contains(&"umount -R /mnt".to_owned()), "{seen:#?}");
    }

    /// Audit IC-4: a record that names no ESP on the disk (or is not a
    /// partition GUID) is refused too; the first ESP is never a guess.
    #[test]
    fn a_record_naming_no_efi_partition_on_the_disk_is_refused() {
        for record in ["99999999-9999-4999-8999-999999999999\n", "not a guid\n", ""] {
            let (r, seen) = open_second(Some(record));
            assert!(r.is_err(), "{record:?}: {r:?}");
            assert!(
                !mount_sent(&seen, "-t vfat /dev/nvme0n1p5")
                    && !mount_sent(&seen, "-t vfat /dev/nvme0n1p7"),
                "{record:?}: {seen:#?}"
            );
        }
    }

    #[test]
    fn finds_an_installed_system_with_its_efi_partition() {
        let f = parse(LSBLK).expect("fixture");
        assert_eq!(f.len(), 1, "an ext4 'Simurvan' is not one");
        assert_eq!(f[0].root, "/dev/nvme0n1p6");
        assert_eq!(
            f[0].esps
                .iter()
                .map(|e| e.path.as_str())
                .collect::<Vec<_>>(),
            ["/dev/nvme0n1p5"]
        );
        assert!(f[0].encrypted);
        assert!(f[0].disk.starts_with("/dev/nvme0n1") && f[0].disk.contains("Samsung"));
        assert!(parse("not json").is_err_and(|e| e.contains("could not be read")));
    }

    /// Audit RX-IN-9: lsblk failing is an error, not "none found".
    #[test]
    fn disks_that_cannot_be_read_are_an_error_not_none_found() {
        let m = Machine {
            root: std::path::PathBuf::from("/nonexistent"),
            exec: Script::default().fail("lsblk", "lsblk: failed to access sysfs directory"),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(
            find(&m).is_err_and(|e| e.contains("could not be read") && e.contains("sysfs")),
            "{:?}",
            find(&m)
        );
        let m = Machine {
            root: std::path::PathBuf::from("/nonexistent"),
            exec: Script::default().ok("lsblk", "{\"blockdevices\":"),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(find(&m).is_err());
    }

    #[test]
    fn opens_mounts_runs_and_closes() {
        let t = tempfile::tempdir().expect("temp dir");
        std::fs::create_dir_all(t.path().join("mnt/boot")).expect("boot");
        let f = parse(LSBLK).expect("fixture").remove(0);
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default().lenient(),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(open(&m, &f, "secret words").is_ok());
        let seen = m.exec.seen();
        assert!(
            seen.iter()
                .any(|c| c.starts_with("cryptsetup open --key-file ")
                    && c.ends_with("/dev/nvme0n1p6 simurvan-rescue"))
        );
        assert!(!seen.iter().any(|c| c.contains("secret words")));
        assert!(!t.path().join("run/simurvan/rescue-key").exists());
        assert!(seen.contains(&"mount -o subvol=@ /dev/mapper/simurvan-rescue /mnt".to_owned()));
        assert!(mount_sent(
            &seen,
            "-o subvol=@snapshots /dev/mapper/simurvan-rescue"
        ));
        assert!(mount_sent(&seen, "-t vfat /dev/nvme0n1p5"));
        // The installed system's menu and both copies of Limine, as its
        // own tools find them.
        for (rel, body) in [
            ("mnt/boot/limine/limine.conf", "timeout: 0\n"),
            ("mnt/usr/share/limine/BOOTX64.EFI", "limine"),
            ("mnt/boot/EFI/simurvan/BOOTX64.EFI", "limine"),
            ("mnt/boot/EFI/BOOT/BOOTX64.EFI", "limine"),
        ] {
            let p = t.path().join(rel);
            std::fs::create_dir_all(p.parent().expect("parent")).expect("dir");
            std::fs::write(&p, body).expect("write");
        }
        let (ok, _) = run(&m, &Job::Factory);
        assert!(ok);
        let (ok, _) = run(&m, &Job::Boot);
        assert!(ok);
        let seen = m.exec.seen();
        assert!(seen.contains(&"arch-chroot /mnt simurvan rollback --factory".to_owned()));
        assert!(seen.contains(&"arch-chroot /mnt simurvan boot limine-update".to_owned()));
        assert!(seen.contains(&"arch-chroot /mnt simurvan boot config".to_owned()));
        assert_eq!(close(&m), Ok(()));
        assert!(m.exec.seen().contains(&"umount -R /mnt".to_owned()));
    }

    /// An installed system mounted at `t`/mnt as the repair mounts it:
    /// its kernel files on the EFI partition, the limine package's
    /// binary, the Limine binaries already on the EFI partition, and no
    /// `limine.conf`.
    fn installed_without_menu(t: &std::path::Path) {
        let w = |rel: &str, body: &str| {
            let p = t.join(rel);
            std::fs::create_dir_all(p.parent().expect("parent")).expect("dir");
            std::fs::write(p, body).expect("write");
        };
        w("mnt/boot/vmlinuz-linux", "kernel");
        w("mnt/boot/initramfs-linux.img", "initramfs");
        w("mnt/boot/initramfs-linux-fallback.img", "fallback");
        w("mnt/usr/share/limine/BOOTX64.EFI", "limine");
        w("mnt/boot/EFI/simurvan/BOOTX64.EFI", "limine");
    }

    const RECORDED: &str = "root=UUID=1234 rw rootflags=subvol=@ quiet nvidia_drm.modeset=1";

    /// The machine the repair runs on, with `boot config` (the installed
    /// system's own tool, which needs the menu to be there) noting whether
    /// the menu was there when it ran.
    fn repair_machine(
        t: &std::path::Path,
    ) -> (Machine<Script>, std::rc::Rc<std::cell::Cell<Option<bool>>>) {
        let seen_menu = std::rc::Rc::new(std::cell::Cell::new(None));
        let (cell, conf) = (seen_menu.clone(), t.join("mnt/boot/limine/limine.conf"));
        let m = Machine {
            root: t.to_owned(),
            exec: Script::default()
                .effect("arch-chroot /mnt simurvan boot config", move || {
                    cell.set(Some(conf.is_file()));
                })
                .lenient(),
            arch: simurvan_system::Arch::X86_64,
        };
        (m, seen_menu)
    }

    /// Review of the install path: a deleted `limine.conf` is made again
    /// from the installed system before its own tools run (`limine-update`
    /// skips without it and `boot config` fails without it), with the
    /// command line the system recorded, both slots whole and the removable
    /// copy of Limine back, so the machine boots again.
    #[test]
    fn a_deleted_boot_menu_is_made_again_from_the_installed_system() {
        let t = tempfile::tempdir().expect("temp dir");
        installed_without_menu(t.path());
        let rec = t.path().join("mnt/var/lib/simurvan/hardware-plan.json");
        std::fs::create_dir_all(rec.parent().expect("parent")).expect("dir");
        std::fs::write(&rec, format!("{{\"kernel_cmdline\":\"{RECORDED}\"}}")).expect("record");
        let (m, seen_menu) = repair_machine(t.path());
        let (ok, out) = run(&m, &Job::Boot);
        assert!(ok, "{out}");
        assert_eq!(
            seen_menu.get(),
            Some(true),
            "boot config ran without a menu"
        );
        let target = Machine {
            root: t.path().join("mnt"),
            exec: &m.exec,
            arch: m.arch,
        };
        let c = simurvan_system::limine::read_config(&target).expect("the menu is back");
        let current = c
            .entry(simurvan_system::limine::Own::Current)
            .expect("Simurvan's entry");
        assert_eq!(current.cmdline, RECORDED);
        assert_eq!(c.problems(&t.path().join("mnt/boot")), Vec::<String>::new());
        let esp = t.path().join("mnt/boot");
        for slot in [
            simurvan_system::limine::SLOT_A,
            simurvan_system::limine::SLOT_B,
        ] {
            assert_eq!(simurvan_system::limine::slot_ok(&esp, slot), Ok(()));
        }
        assert!(esp.join("EFI/BOOT/BOOTX64.EFI").is_file());
        assert!(out.contains("made again"), "{out}");
    }

    /// The command line is taken from the newest place it is kept: the
    /// menu before its last change (`limine.conf.prev`) over the record
    /// the install wrote.
    #[test]
    fn a_menu_made_again_takes_the_newest_command_line_kept() {
        let t = tempfile::tempdir().expect("temp dir");
        installed_without_menu(t.path());
        let rec = t.path().join("mnt/var/lib/simurvan/hardware-plan.json");
        std::fs::create_dir_all(rec.parent().expect("parent")).expect("dir");
        std::fs::write(&rec, format!("{{\"kernel_cmdline\":\"{RECORDED}\"}}")).expect("record");
        let newer = "root=UUID=1234 rw rootflags=subvol=@ quiet amdgpu.dc=1";
        let prev = simurvan_system::limine::standard(
            &simurvan_system::limine::KernelFiles::arch_linux(None),
            newer,
        );
        std::fs::create_dir_all(t.path().join("mnt/boot/limine")).expect("dir");
        std::fs::write(
            t.path().join("mnt/boot/limine/limine.conf.prev"),
            prev.render(),
        )
        .expect("prev");
        let (m, _) = repair_machine(t.path());
        let (ok, out) = run(&m, &Job::Boot);
        assert!(ok, "{out}");
        let target = Machine {
            root: t.path().join("mnt"),
            exec: &m.exec,
            arch: m.arch,
        };
        let c = simurvan_system::limine::read_config(&target).expect("the menu is back");
        assert_eq!(
            c.entry(simurvan_system::limine::Own::Current)
                .map(|e| e.cmdline.as_str()),
            Some(newer)
        );
    }

    /// With no command line kept anywhere, nothing is written (a menu
    /// without the root would not boot either) and the repair says why,
    /// before running the system's tools.
    #[test]
    fn a_menu_with_no_command_line_kept_is_not_guessed() {
        let t = tempfile::tempdir().expect("temp dir");
        installed_without_menu(t.path());
        let (m, seen_menu) = repair_machine(t.path());
        let (ok, out) = run(&m, &Job::Boot);
        assert!(!ok);
        assert!(out.contains("command line"), "{out}");
        assert!(!t.path().join("mnt/boot/limine/limine.conf").exists());
        assert!(!t.path().join("mnt/boot/EFI/BOOT/BOOTX64.EFI").exists());
        assert_eq!(seen_menu.get(), None);
    }

    /// Review of #285: with the menu there, a removable copy of Limine that
    /// is gone, or cut short by an earlier copy that ran out of space, is
    /// put back before the system's tools run (`limine-update` writes only
    /// the firmware entry's copy and `boot config` no binary), and the menu
    /// is left as it is.
    #[test]
    fn a_fallback_copy_lost_with_the_menu_there_is_put_back() {
        for cut in [None, Some("lim")] {
            let t = tempfile::tempdir().expect("temp dir");
            installed_without_menu(t.path());
            let conf = t.path().join("mnt/boot/limine/limine.conf");
            std::fs::create_dir_all(conf.parent().expect("parent")).expect("dir");
            std::fs::write(&conf, "# the admin's own\n").expect("conf");
            let removable = t.path().join("mnt/boot/EFI/BOOT/BOOTX64.EFI");
            if let Some(cut) = cut {
                std::fs::create_dir_all(removable.parent().expect("parent")).expect("dir");
                std::fs::write(&removable, cut).expect("cut copy");
            }
            let (m, seen_menu) = repair_machine(t.path());
            let (ok, out) = run(&m, &Job::Boot);
            assert!(ok, "{out}");
            assert_eq!(
                std::fs::read_to_string(&removable).ok().as_deref(),
                Some("limine"),
                "{cut:?}"
            );
            assert!(
                out.contains("EFI/BOOT/BOOTX64.EFI was missing or cut short"),
                "{out}"
            );
            assert_eq!(seen_menu.get(), Some(true));
            assert_eq!(
                std::fs::read_to_string(&conf).ok().as_deref(),
                Some("# the admin's own\n")
            );
        }
    }

    /// Review of #285: when the removable copy cannot be written (here its
    /// directory cannot be made; an EFI partition that is full fails the
    /// same way), the menu is not written and the repair fails, so a retry
    /// does not take the menu for a finished repair: once the copy can be
    /// written, the retry puts it back and makes the menu.
    #[test]
    fn a_failed_fallback_copy_writes_no_menu_and_a_retry_completes_it() {
        let t = tempfile::tempdir().expect("temp dir");
        installed_without_menu(t.path());
        let rec = t.path().join("mnt/var/lib/simurvan/hardware-plan.json");
        std::fs::create_dir_all(rec.parent().expect("parent")).expect("dir");
        std::fs::write(&rec, format!("{{\"kernel_cmdline\":\"{RECORDED}\"}}")).expect("record");
        let blocker = t.path().join("mnt/boot/EFI/BOOT");
        std::fs::write(&blocker, "not a directory").expect("blocker");
        let conf = t.path().join("mnt/boot/limine/limine.conf");
        let (m, seen_menu) = repair_machine(t.path());
        let (ok, out) = run(&m, &Job::Boot);
        assert!(!ok, "{out}");
        assert!(out.contains("could not be put back"), "{out}");
        assert!(!conf.exists(), "the menu was written before the copies");
        assert_eq!(seen_menu.get(), None);
        std::fs::remove_file(&blocker).expect("unblock");
        let (ok, out) = run(&m, &Job::Boot);
        assert!(ok, "{out}");
        assert_eq!(
            std::fs::read_to_string(blocker.join("BOOTX64.EFI"))
                .ok()
                .as_deref(),
            Some("limine")
        );
        assert!(conf.is_file());
        assert_eq!(seen_menu.get(), Some(true));
    }

    /// A menu that is there is left to the system's own tools, untouched.
    #[test]
    fn a_menu_that_is_there_is_not_made_again() {
        let t = tempfile::tempdir().expect("temp dir");
        installed_without_menu(t.path());
        let conf = t.path().join("mnt/boot/limine/limine.conf");
        std::fs::create_dir_all(conf.parent().expect("parent")).expect("dir");
        std::fs::write(&conf, "# the admin's own\n").expect("conf");
        let (m, seen_menu) = repair_machine(t.path());
        let (ok, out) = run(&m, &Job::Boot);
        assert!(ok, "{out}");
        assert_eq!(seen_menu.get(), Some(true));
        assert_eq!(
            std::fs::read_to_string(&conf).ok().as_deref(),
            Some("# the admin's own\n")
        );
        assert!(!t.path().join("mnt/boot/simurvan/slot-a").exists());
    }

    #[test]
    fn a_wrong_passphrase_mounts_nothing() {
        let t = tempfile::tempdir().expect("temp dir");
        let f = parse(LSBLK).expect("fixture").remove(0);
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default()
                .lenient()
                .fail("cryptsetup open", "No key available"),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(open(&m, &f, "wrong").is_err_and(|e| e.contains("does not open it")));
        assert!(!m.exec.seen().iter().any(|c| c.starts_with("mount")));
    }

    /// Audit IM-05: a mapping left by an earlier unlock (its `/mnt` only
    /// lazily let go) is closed before the next unlock, which then works.
    #[test]
    fn an_earlier_unlock_still_open_is_closed_first() {
        let t = tempfile::tempdir().expect("temp dir");
        std::fs::create_dir_all(t.path().join("mnt/boot")).expect("boot");
        let f = parse(LSBLK).expect("fixture").remove(0);
        let mapper = t.path().join("dev/mapper/simurvan-rescue");
        std::fs::create_dir_all(mapper.parent().expect("parent")).expect("dev/mapper");
        std::fs::write(&mapper, "").expect("mapper");
        let gone = mapper.clone();
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default()
                .effect("cryptsetup close simurvan-rescue", move || {
                    let _ = std::fs::remove_file(&gone);
                })
                .lenient(),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(open(&m, &f, "secret words").is_ok());
        let seen = m.exec.seen();
        let at = |p: &str| seen.iter().position(|c| c.starts_with(p));
        let closed = at("cryptsetup close simurvan-rescue");
        assert!(closed.is_some(), "{seen:?}");
        assert!(
            at("cryptsetup open").is_some_and(|o| closed.is_some_and(|c| c < o)),
            "{seen:?}"
        );
    }

    /// A mapping that cannot be closed (something still holds the system)
    /// is said as it is, never as a wrong passphrase.
    #[test]
    fn an_earlier_unlock_that_cannot_be_closed_is_named_not_the_passphrase() {
        let t = tempfile::tempdir().expect("temp dir");
        let f = parse(LSBLK).expect("fixture").remove(0);
        let mapper = t.path().join("dev/mapper/simurvan-rescue");
        std::fs::create_dir_all(mapper.parent().expect("parent")).expect("dev/mapper");
        std::fs::write(&mapper, "").expect("mapper");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default()
                .fail_with(
                    "cryptsetup close simurvan-rescue",
                    5,
                    "Device simurvan-rescue is still in use.",
                )
                .fail_with(
                    "cryptsetup open",
                    5,
                    "Device simurvan-rescue already exists.",
                )
                .lenient(),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = open(&m, &f, "the right one");
        assert!(
            r.as_ref().is_err_and(|e| !e.contains("does not open it")
                && e.contains("simurvan-rescue")
                && e.contains("still in use")),
            "{r:?}"
        );
        assert!(
            m.exec
                .seen()
                .iter()
                .any(|c| c == "cryptsetup close simurvan-rescue")
        );
        assert!(!m.exec.seen().iter().any(|c| c.starts_with("mount")));
    }

    /// Only cryptsetup's "no key" answer is a wrong passphrase; any other
    /// failure (no dm-crypt, a busy device) is passed on as it is.
    #[test]
    fn only_a_refused_key_is_reported_as_a_wrong_passphrase() {
        let t = tempfile::tempdir().expect("temp dir");
        let f = parse(LSBLK).expect("fixture").remove(0);
        let opened = |code: i32, stderr: &str| {
            let m = Machine {
                root: t.path().to_owned(),
                exec: Script::default()
                    .fail_with("cryptsetup open", code, stderr)
                    .lenient(),
                arch: simurvan_system::Arch::X86_64,
            };
            open(&m, &f, "words")
        };
        let wrong = opened(2, "No key available with this passphrase.");
        assert!(
            wrong
                .as_ref()
                .is_err_and(|e| e.contains("does not open it")),
            "{wrong:?}"
        );
        let no_dm = opened(
            1,
            "Cannot initialize device-mapper. Is dm_mod kernel module loaded?",
        );
        assert!(
            no_dm
                .as_ref()
                .is_err_and(|e| !e.contains("does not open it") && e.contains("dm_mod")),
            "{no_dm:?}"
        );
        let busy = opened(5, "Device simurvan-rescue already exists.");
        assert!(
            busy.as_ref()
                .is_err_and(|e| !e.contains("does not open it") && e.contains("already exists")),
            "{busy:?}"
        );
    }

    #[test]
    fn close_says_when_the_mapping_stays_open() {
        let t = tempfile::tempdir().expect("temp dir");
        let mapper = t.path().join("dev/mapper/simurvan-rescue");
        std::fs::create_dir_all(mapper.parent().expect("parent")).expect("dev/mapper");
        std::fs::write(&mapper, "").expect("mapper");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default()
                .fail("umount -R /mnt", "target is busy")
                .fail_with(
                    "cryptsetup close simurvan-rescue",
                    5,
                    "Device simurvan-rescue is still in use.",
                )
                .lenient(),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = close(&m);
        assert!(
            r.as_ref().is_err_and(|e| e.contains("still in use")),
            "{r:?}"
        );
        assert!(m.exec.seen().iter().any(|c| c == "umount -l /mnt"));
    }

    #[test]
    fn a_failing_snapshot_list_is_its_error_not_an_empty_list() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default().fail(
                "arch-chroot /mnt simurvan rollback --list",
                "chroot: failed to run command 'simurvan': No such file or directory",
            ),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(snapshots(&m).is_err_and(|e| e.contains("No such file or directory")));
    }

    #[test]
    fn snapshots_are_listed_newest_first() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default().ok(
                "arch-chroot /mnt simurvan rollback --list",
                "    #  date                 type    description\n    1  2026-12-02 03:00:00  single  Simurvan as installed\n    2  2026-12-03 10:00:00  before  simurvan update\n",
            ),
            arch: simurvan_system::Arch::X86_64,
        };
        let s = snapshots(&m).expect("the list");
        assert_eq!(s.iter().map(|x| x.0).collect::<Vec<_>>(), vec![2, 1]);
        assert!(s[1].1.contains("Simurvan as installed"));
    }
}
