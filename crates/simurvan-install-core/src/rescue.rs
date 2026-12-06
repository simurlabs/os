//! Repairing an installed Simurvan from the ISO (ADR 0027 D; installer
//! comparison, gap 8): find it, unlock it, mount it the way it boots, and
//! run its own tools inside it (`simurvan rollback`, `simurvan boot`,
//! `simurvan doctor`) through `arch-chroot`. Nothing here writes to a disk
//! by itself: every change is one of those tools' own, which keep the
//! current system and can be undone.

use crate::disks::{ESP_NAME, ROOT_NAME};
use crate::plan::SUBVOLUMES;
use simurvan_system::{Exec, Machine};

/// Where the installed system is mounted.
pub const MNT: &str = "/mnt";
/// The device-mapper name of an unlocked root.
pub const MAPPER: &str = "simurvan-rescue";
/// The passphrase, for the moment `cryptsetup open` reads it.
const KEY: &str = "/run/simurvan/rescue-key";

/// An installed Simurvan found on this machine.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Found {
    /// Its root partition (`PARTLABEL=Simurvan`).
    pub root: String,
    /// Its EFI partition on the same disk (`PARTLABEL=Simurvan EFI`).
    pub esp: Option<String>,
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
    fstype: Option<String>,
    #[serde(default)]
    model: Option<String>,
    #[serde(default)]
    size: Option<u64>,
}

/// Every installed Simurvan: a partition labelled `Simurvan` holding btrfs
/// or LUKS, with the `Simurvan EFI` partition of its disk.
pub fn find<E: Exec>(m: &Machine<E>) -> Vec<Found> {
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
                "PATH,PKNAME,PARTLABEL,FSTYPE,MODEL,SIZE",
            ],
        )
        .unwrap_or_default();
    parse(&out)
}

fn parse(json: &str) -> Vec<Found> {
    let Ok(l) = serde_json::from_str::<Lsblk>(json) else {
        return Vec::new();
    };
    let devs = l.blockdevices;
    devs.iter()
        .filter(|d| {
            d.partlabel.as_deref() == Some(ROOT_NAME)
                && matches!(d.fstype.as_deref(), Some("btrfs" | "crypto_LUKS"))
        })
        .map(|d| {
            let parent = d.pkname.clone().unwrap_or_default();
            let esp = devs
                .iter()
                .find(|e| {
                    e.pkname.as_deref() == Some(parent.as_str())
                        && e.partlabel.as_deref() == Some(ESP_NAME)
                })
                .map(|e| e.path.clone());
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
                esp,
                encrypted: d.fstype.as_deref() == Some("crypto_LUKS"),
                disk: disk.trim().to_owned(),
            }
        })
        .collect()
}

/// Unlock (when encrypted) and mount `f` at [`MNT`] the way it boots: `@`
/// at `/`, its other subvolumes, the EFI partition at `/boot`.
///
/// # Errors
///
/// Says what failed; whatever was opened or mounted is let go again.
pub fn open<E: Exec>(m: &Machine<E>, f: &Found, secret: &str) -> Result<(), String> {
    let Some(esp) = &f.esp else {
        return Err(format!(
            "{} has no \"{ESP_NAME}\" partition on its disk",
            f.root
        ));
    };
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
    mount_all(m, &dev, esp).map_err(|e| match close(m) {
        Ok(()) => e,
        Err(c) => format!("{e}; {c}"),
    })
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

fn mount_all<E: Exec>(m: &Machine<E>, dev: &str, esp: &str) -> Result<(), String> {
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
    let boot = at("/boot");
    m.exec
        .output("mount", &[esp, &boot])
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

fn write_secret(p: &std::path::Path, s: &str) -> Result<(), String> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    if let Some(d) = p.parent() {
        std::fs::create_dir_all(d).map_err(|e| e.to_string())?;
    }
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(p)
        .map_err(|e| e.to_string())?;
    f.write_all(s.as_bytes()).map_err(|e| e.to_string())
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

    #[test]
    fn finds_an_installed_system_with_its_efi_partition() {
        let f = parse(LSBLK);
        assert_eq!(f.len(), 1, "an ext4 'Simurvan' is not one");
        assert_eq!(f[0].root, "/dev/nvme0n1p6");
        assert_eq!(f[0].esp.as_deref(), Some("/dev/nvme0n1p5"));
        assert!(f[0].encrypted);
        assert!(f[0].disk.starts_with("/dev/nvme0n1") && f[0].disk.contains("Samsung"));
        assert_eq!(parse("not json"), Vec::new());
    }

    #[test]
    fn opens_mounts_runs_and_closes() {
        let t = tempfile::tempdir().expect("temp dir");
        let f = parse(LSBLK).remove(0);
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default().lenient(),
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
        let f = parse(LSBLK).remove(0);
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default()
                .lenient()
                .fail("cryptsetup open", "No key available"),
        };
        assert!(open(&m, &f, "wrong").is_err_and(|e| e.contains("does not open it")));
        assert!(!m.exec.seen().iter().any(|c| c.starts_with("mount")));
    }

    /// Audit IM-05: a mapping left by an earlier unlock (its `/mnt` only
    /// lazily let go) is closed before the next unlock, which then works.
    #[test]
    fn an_earlier_unlock_still_open_is_closed_first() {
        let t = tempfile::tempdir().expect("temp dir");
        let f = parse(LSBLK).remove(0);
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
        let f = parse(LSBLK).remove(0);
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
        let f = parse(LSBLK).remove(0);
        let opened = |code: i32, stderr: &str| {
            let m = Machine {
                root: t.path().to_owned(),
                exec: Script::default()
                    .fail_with("cryptsetup open", code, stderr)
                    .lenient(),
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
        };
        let s = snapshots(&m).expect("the list");
        assert_eq!(s.iter().map(|x| x.0).collect::<Vec<_>>(), vec![2, 1]);
        assert!(s[1].1.contains("Simurvan as installed"));
    }
}
