//! Repairing an installed Simurvan from the ISO (ADR 0027 D; installer
//! comparison, gap 8): find it, unlock it, mount it the way it boots, and
//! run its own tools inside it (`simurvan rollback`, `simurvan boot`,
//! `simurvan doctor`) through `arch-chroot`. Nothing here writes to a disk
//! by itself: every change is one of those tools' own, which keep the
//! current system and can be undone.

use crate::disks::{ESP_NAME, ROOT_NAME};
use crate::plan::SUBVOLUMES;
use crate::secret::write_secret;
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

fn mount_all<E: Exec>(m: &Machine<E>, dev: &str, f: &Found) -> Result<(), String> {
    let at = |p: &str| {
        if p == "/" {
            MNT.to_owned()
        } else {
            format!("{MNT}{p}")
        }
    };
    for (sub, path) in SUBVOLUMES {
        let to = at(path);
        if path != "/" {
            let _ = m.exec.output("mkdir", &["-p", &to]);
        }
        m.exec
            .output("mount", &["-o", &format!("subvol={sub}"), dev, &to])
            .map_err(|e| format!("mount {sub}: {e}"))?;
    }
    let recorded = recorded_esp(m)?;
    let esp = own_esp(recorded.as_deref(), &f.esps)?;
    let boot = at("/boot");
    m.exec
        .output("mount", &[esp.path.as_str(), &boot])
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
        let _ = m.exec.output("umount", &["-R", "-l", MNT]);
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
    /// `simurvan boot limine-update`, then `simurvan boot config`.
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
        Job::Boot => ch(&["simurvan", "boot", "limine-update"])
            .and_then(|a| ch(&["simurvan", "boot", "config"]).map(|b| format!("{a}{b}"))),
        Job::Doctor => ch(&["simurvan", "doctor"]),
    };
    match r {
        Ok(out) => (true, out),
        Err(e) => (false, e.to_string()),
    }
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

    /// Audit IC-4: the second install's repair mounts its own ESP (as its
    /// root records it), never the first install's, which comes first on
    /// the disk.
    #[test]
    fn a_second_install_on_the_disk_is_paired_with_its_own_efi_partition() {
        let (r, seen) = open_second(Some("77777777-7777-4777-8777-777777777777\n"));
        assert!(r.is_ok(), "{r:?}");
        assert!(
            seen.contains(&"mount /dev/nvme0n1p7 /mnt/boot".to_owned()),
            "{seen:#?}"
        );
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
        assert!(seen.contains(&"mount /dev/nvme0n1p7 /mnt/boot".to_owned()));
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
        assert!(!seen.iter().any(|c| c.ends_with("/mnt/boot")), "{seen:#?}");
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
                !seen.iter().any(|c| c.ends_with("/mnt/boot")),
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
        assert!(seen.contains(
            &"mount -o subvol=@snapshots /dev/mapper/simurvan-rescue /mnt/.snapshots".to_owned()
        ));
        assert!(seen.contains(&"mount /dev/nvme0n1p5 /mnt/boot".to_owned()));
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
        assert!(m.exec.seen().iter().any(|c| c == "umount -R -l /mnt"));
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
