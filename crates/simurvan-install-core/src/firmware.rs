//! The firmware's boot entry for Simurvan (ADR 0031).
//!
//! An entry is Simurvan's when it starts the machine's
//! [`limine::limine_loader_path`] (`\EFI\simurvan\BOOTX64.EFI` on `x86_64`,
//! `BOOTAA64.EFI` on `aarch64`), and it is this install's when its hard
//! drive node names this install's EFI partition. Labels prove nothing:
//! the firmware, the user or an earlier install may call anything
//! "Simurvan". The entry is written, then read back from efivarfs: firmware
//! that accepts the write and keeps nothing is refused, never assumed.

use simurvan_system::{Exec, Machine, limine};

/// What became of this install's firmware entry.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    /// It was already there, and is first in `BootOrder`: put there when
    /// another entry came before it (ADR 0031: the firmware starts this
    /// install first).
    Present,
    /// It was written and read back, first in `BootOrder`.
    Created,
    /// The firmware would not keep it (why, in words).
    Refused(String),
    /// It is there, in `BootOrder`, but the firmware would not put it first
    /// (why, in words): another entry may start before it.
    NotFirst(String),
}

/// What [`register`] did, for the install's notes and journal.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Registration {
    pub outcome: Outcome,
    /// Entries removed: Simurvan's, on a partition of the install's disk
    /// that is gone (ADR 0066), or this install's, left out of `BootOrder`
    /// (written again first).
    pub removed: Vec<u16>,
    /// Entries that would have been removed and were kept, with why: the
    /// partitions on the machine could not be listed (ADR 0066 decision
    /// 4), or the firmware refused to delete them. Said, never silent.
    pub kept: Vec<(u16, String)>,
}

fn is_ours(arch: simurvan_system::Arch, e: &limine::FirmwareEntry) -> bool {
    e.path
        .replace('/', "\\")
        .eq_ignore_ascii_case(&limine::limine_loader_path(arch))
}

fn on(e: &limine::FirmwareEntry, partuuid: &str) -> bool {
    e.partition
        .as_deref()
        .is_some_and(|p| p.eq_ignore_ascii_case(partuuid))
}

/// The partition GUIDs in `lsblk -o PARTUUID`'s output, lower case.
pub(crate) fn partuuids(lsblk: &str) -> Vec<String> {
    lsblk
        .lines()
        .map(|l| l.trim().to_ascii_lowercase())
        .filter(|l| !l.is_empty())
        .collect()
}

/// The partition GUIDs of every partition the live system sees, lower
/// case, or why they cannot be listed. An empty list is no answer: the
/// install's own EFI partition is always there.
fn partitions<E: Exec>(live: &Machine<E>) -> Result<Vec<String>, String> {
    let out = live
        .exec
        .output("lsblk", &["-n", "-l", "-o", "PARTUUID"])
        .map_err(|e| e.to_string())?;
    let found = partuuids(&out);
    if found.is_empty() {
        return Err("lsblk listed no partition".to_owned());
    }
    Ok(found)
}

/// Whether another Simurvan entry `e` (not on this install's partition) is
/// to be removed: its disk is here (it is the install's) and its partition
/// is not (ADR 0066). `Err` with why when that cannot be told for an entry
/// whose partition was on the disk: the partitions on the machine could
/// not be listed (`alive`), so it is kept (ADR 0066 decision 4) and said.
fn other_stale(
    e: &limine::FirmwareEntry,
    alive: &Result<Vec<String>, String>,
    on_disk_before: &[String],
) -> Result<bool, String> {
    let Some(p) = e.partition.as_deref() else {
        return Ok(false);
    };
    if !on_disk_before.iter().any(|b| b.eq_ignore_ascii_case(p)) {
        return Ok(false);
    }
    match alive {
        Ok(alive) => Ok(!alive.iter().any(|a| a.eq_ignore_ascii_case(p))),
        Err(why) => Err(format!(
            "its partition was on this disk before the install, and the partitions on this machine could not be listed ({why})"
        )),
    }
}

/// Make sure the firmware starts this install's Limine (`disk`, partition
/// number `part`, partition GUID `partuuid`) from its own entry, first in
/// `BootOrder`. Entries of other systems are never touched. Another of
/// Simurvan's entries is removed only when its disk is here and its
/// partition is not (ADR 0066): the partition was on `disk` before the
/// install (`on_disk_before`, read in step 1 before anything was removed)
/// and no disk lists it now. An entry on a partition no disk lists that
/// was never on `disk` may be on a disk unplugged for the install (an
/// external SSD with another Simurvan): kept, as is one on a partition
/// that still exists. When the partitions on the machine cannot be listed,
/// or the firmware refuses a deletion, the entry stays and is named in
/// [`Registration::kept`] with why.
pub fn register<E: Exec>(
    live: &Machine<E>,
    disk: &str,
    part: &str,
    partuuid: &str,
    on_disk_before: &[String],
) -> Registration {
    let Some(before) = limine::firmware_entries(live) else {
        return Registration {
            outcome: Outcome::Refused("the firmware's variables cannot be read".to_owned()),
            removed: Vec::new(),
            kept: Vec::new(),
        };
    };
    let alive = partitions(live);
    let mut removed = Vec::new();
    let mut kept = Vec::new();
    let mut present = Vec::new();
    for e in before.iter().filter(|e| is_ours(live.arch, e)) {
        let stale = if on(e, partuuid) {
            if e.in_order {
                present.push(e.number);
            }
            !e.in_order
        } else {
            match other_stale(e, &alive, on_disk_before) {
                Ok(stale) => stale,
                Err(why) => {
                    kept.push((e.number, why));
                    false
                }
            }
        };
        if stale {
            let num = format!("{:04X}", e.number);
            match live.exec.output(
                "efibootmgr",
                &["--quiet", "--bootnum", &num, "--delete-bootnum"],
            ) {
                Ok(_) => removed.push(e.number),
                Err(why) => kept.push((
                    e.number,
                    if on(e, partuuid) {
                        format!(
                            "it is this install's own, left out of BootOrder, and the firmware would not delete it ({why})"
                        )
                    } else {
                        format!(
                            "its partition was on this disk before the install and is gone, but the firmware would not delete it ({why})"
                        )
                    },
                )),
            }
        }
    }
    if !present.is_empty() {
        return Registration {
            outcome: put_first(live, &present),
            removed,
            kept,
        };
    }
    let created = live.exec.output(
        "efibootmgr",
        &[
            "--create",
            "--disk",
            disk,
            "--part",
            part,
            "--loader",
            &limine::limine_loader_path(live.arch),
            "--label",
            "Simurvan",
            "--unicode",
        ],
    );
    let outcome = match created {
        Err(e) => Outcome::Refused(format!("efibootmgr could not write it: {e}")),
        Ok(_) => match limine::firmware_entries(live) {
            Some(after) => {
                let own: Vec<u16> = after
                    .iter()
                    .filter(|e| is_ours(live.arch, e) && on(e, partuuid) && e.in_order)
                    .map(|e| e.number)
                    .collect();
                if own.is_empty() {
                    Outcome::Refused(
                        "the firmware accepted the entry but did not keep it (its boot list may be full)"
                            .to_owned(),
                    )
                } else {
                    // Kept is not first: firmware may put a new entry
                    // anywhere in BootOrder (review of the install path),
                    // so it is put first as one already there would be.
                    match put_first(live, &own) {
                        Outcome::Present => Outcome::Created,
                        other => other,
                    }
                }
            }
            None => Outcome::Refused("the firmware's variables cannot be read back".to_owned()),
        },
    };
    Registration {
        outcome,
        removed,
        kept,
    }
}

/// Put this install's entry first in `BootOrder`, the others kept in their
/// order, and read the order back. `own` is every entry of this install's
/// that `BootOrder` lists; the one it names first is moved. Nothing is
/// written when it is first already.
fn put_first<E: Exec>(live: &Machine<E>, own: &[u16]) -> Outcome {
    let Some(order) = limine::boot_order(live) else {
        return Outcome::NotFirst("the firmware's boot order cannot be read".to_owned());
    };
    let Some(&first_own) = order.iter().find(|n| own.contains(n)) else {
        return Outcome::NotFirst("the firmware's boot order no longer lists it".to_owned());
    };
    if order.first() == Some(&first_own) {
        return Outcome::Present;
    }
    let wanted: Vec<u16> = std::iter::once(first_own)
        .chain(order.iter().copied().filter(|&n| n != first_own))
        .collect();
    let arg = wanted
        .iter()
        .map(|n| format!("{n:04X}"))
        .collect::<Vec<_>>()
        .join(",");
    if let Err(e) = live
        .exec
        .output("efibootmgr", &["--quiet", "--bootorder", &arg])
    {
        return Outcome::NotFirst(format!("efibootmgr could not change the boot order: {e}"));
    }
    match limine::boot_order(live) {
        Some(after) if after.first() == Some(&first_own) => Outcome::Present,
        Some(_) => Outcome::NotFirst(
            "the firmware accepted the new boot order but did not keep it".to_owned(),
        ),
        None => Outcome::NotFirst("the firmware's boot order cannot be read back".to_owned()),
    }
}

/// For the installer's tests: an empty boot list on `root` whose firmware
/// keeps what `efibootmgr --create` writes, as entry 1 on `partuuid`.
#[cfg(test)]
pub(crate) fn keeps(
    root: &std::path::Path,
    exec: crate::fake::Script,
    partuuid: &str,
) -> crate::fake::Script {
    tests::order(root, &[]);
    let (root, partuuid) = (root.to_owned(), partuuid.to_owned());
    exec.effect("efibootmgr --create", move || {
        tests::entry(
            &root,
            1,
            "Simurvan",
            &partuuid,
            "\\EFI\\simurvan\\BOOTX64.EFI",
        );
        tests::order(&root, &[1]);
    })
}

#[cfg(test)]
pub(crate) mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::fake::Script;
    use simurvan_system::limine::{GLOBAL_GUID, guid_bytes, load_option_bytes};
    use std::path::Path;

    const OURS: &str = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee";
    const OTHER_DISK: &str = "11111111-2222-3333-4444-555555555555";
    const GONE: &str = "99999999-8888-7777-6666-555555555555";
    const LOADER: &str = "\\EFI\\simurvan\\BOOTX64.EFI";

    fn var(root: &Path, name: &str, bytes: &[u8]) {
        let dir = root.join(limine::EFIVARS.trim_start_matches('/'));
        assert!(std::fs::create_dir_all(&dir).is_ok());
        assert!(std::fs::write(dir.join(format!("{name}-{GLOBAL_GUID}")), bytes).is_ok());
    }

    pub(crate) fn entry(root: &Path, number: u16, label: &str, partuuid: &str, path: &str) {
        let part = guid_bytes(partuuid).unwrap_or([0; 16]);
        var(
            root,
            &format!("Boot{number:04X}"),
            &load_option_bytes(label, part, path),
        );
    }

    pub(crate) fn order(root: &Path, numbers: &[u16]) {
        let mut b = vec![7, 0, 0, 0];
        for n in numbers {
            b.extend_from_slice(&n.to_le_bytes());
        }
        var(root, "BootOrder", &b);
    }

    fn live(root: &Path, exec: Script) -> Machine<Script> {
        Machine {
            root: root.to_owned(),
            exec: exec.lenient(),
            arch: simurvan_system::Arch::X86_64,
        }
    }

    #[test]
    fn an_entry_already_there_is_kept_and_nothing_written() {
        let t = tempfile::tempdir().expect("temp dir");
        entry(t.path(), 1, "Simurvan", OURS, LOADER);
        order(t.path(), &[1]);
        let machine = live(t.path(), Script::default());
        let r = register(&machine, "/dev/vda", "1", OURS, &[]);
        assert_eq!(r.outcome, Outcome::Present);
        assert_eq!(r.removed, Vec::<u16>::new());
        assert!(
            !machine
                .exec
                .seen()
                .iter()
                .any(|c| c.starts_with("efibootmgr"))
        );
    }

    /// Audit IC-12: this install's entry is there (the EFI partition kept
    /// its GUID) but another system's comes first in `BootOrder`. It is
    /// moved to the front, the others keep their order, and nothing new
    /// is created.
    #[test]
    fn an_entry_already_there_but_not_first_is_moved_to_the_front() {
        let t = tempfile::tempdir().expect("temp dir");
        entry(t.path(), 1, "Simurvan", OURS, LOADER);
        entry(
            t.path(),
            0,
            "Microsoft Boot Manager",
            OTHER_DISK,
            "\\EFI\\Microsoft\\Boot\\bootmgfw.efi",
        );
        order(t.path(), &[0, 2, 1]);
        let root = t.path().to_owned();
        let machine = live(
            t.path(),
            Script::default().effect("efibootmgr --quiet --bootorder", move || {
                order(&root, &[1, 0, 2]);
            }),
        );
        let r = register(&machine, "/dev/vda", "1", OURS, &[]);
        assert_eq!(r.outcome, Outcome::Present);
        let seen = machine.exec.seen();
        assert!(
            seen.iter()
                .any(|c| c == "efibootmgr --quiet --bootorder 0001,0000,0002"),
            "{seen:?}"
        );
        assert!(!seen.iter().any(|c| c.contains("--create")), "{seen:?}");
        assert_eq!(limine::boot_order(&machine), Some(vec![1, 0, 2]));
    }

    /// Audit IC-12: when the firmware will not reorder (efibootmgr fails,
    /// or the write is not kept), the outcome says so instead of claiming
    /// the entry is first.
    #[test]
    fn an_entry_the_firmware_will_not_put_first_is_said() {
        for script in [
            Script::default().fail("efibootmgr --quiet --bootorder", "Input/output error"),
            Script::default(),
        ] {
            let t = tempfile::tempdir().expect("temp dir");
            entry(t.path(), 1, "Simurvan", OURS, LOADER);
            order(t.path(), &[0, 1]);
            let machine = live(t.path(), script);
            let r = register(&machine, "/dev/vda", "1", OURS, &[]);
            assert!(
                matches!(&r.outcome, Outcome::NotFirst(why)
                    if why.contains("Input/output error") || why.contains("did not keep")),
                "{r:?}"
            );
        }
    }

    #[test]
    fn a_label_alone_is_not_an_entry() {
        // An entry called Simurvan that starts something else, and one on a
        // partition of this disk that the install removed: neither stops
        // this install's own; the second is removed.
        let t = tempfile::tempdir().expect("temp dir");
        entry(t.path(), 2, "Simurvan", OURS, "\\EFI\\BOOT\\BOOTX64.EFI");
        entry(t.path(), 3, "Simurvan", GONE, LOADER);
        entry(t.path(), 4, "Simurvan", OTHER_DISK, LOADER);
        entry(
            t.path(),
            0,
            "Microsoft Boot Manager",
            OTHER_DISK,
            "\\EFI\\Microsoft\\Boot\\bootmgfw.efi",
        );
        order(t.path(), &[0, 2, 3, 4]);
        let root = t.path().to_owned();
        let parts = format!("{OURS}\n{OTHER_DISK}\n\n");
        let machine = live(
            t.path(),
            Script::default()
                .ok("lsblk -n -l -o PARTUUID", &parts)
                .effect("efibootmgr --create", move || {
                    entry(&root, 5, "Simurvan", OURS, LOADER);
                    order(&root, &[5, 0, 2, 4]);
                }),
        );
        let r = register(&machine, "/dev/vda", "1", OURS, &[GONE.to_owned()]);
        let seen = machine.exec.seen();
        assert!(
            seen.iter()
                .any(|c| c == "efibootmgr --quiet --bootnum 0003 --delete-bootnum"),
            "{seen:?}"
        );
        // Another disk's Simurvan, the other system and the mislabelled entry stay.
        for keep in ["0000", "0002", "0004"] {
            assert!(
                !seen
                    .iter()
                    .any(|c| c.contains(&format!("--bootnum {keep}"))),
                "{seen:?}"
            );
        }
        assert_eq!(r.removed, vec![3]);
        assert_eq!(r.outcome, Outcome::Created);
    }

    /// Audit IL-09, ADR 0066: another Simurvan on an external SSD that is
    /// unplugged during this install. Its partition is on no disk seen
    /// now, but it was never on the install's disk: its entry stays. So
    /// does one on a partition that was on the disk and still is.
    #[test]
    fn an_entry_whose_disk_is_not_here_is_kept() {
        let t = tempfile::tempdir().expect("temp dir");
        entry(t.path(), 3, "Simurvan", GONE, LOADER);
        entry(t.path(), 4, "Simurvan", OTHER_DISK, LOADER);
        order(t.path(), &[3, 4]);
        let root = t.path().to_owned();
        let machine = live(
            t.path(),
            Script::default()
                .ok(
                    "lsblk -n -l -o PARTUUID",
                    &format!("{OURS}\n{OTHER_DISK}\n"),
                )
                .effect("efibootmgr --create", move || {
                    entry(&root, 5, "Simurvan", OURS, LOADER);
                    order(&root, &[5, 3, 4]);
                }),
        );
        // Before the install the disk held OTHER_DISK's partition, never GONE.
        let r = register(&machine, "/dev/vda", "1", OURS, &[OTHER_DISK.to_owned()]);
        let seen = machine.exec.seen();
        assert!(
            !seen.iter().any(|c| c.contains("--delete-bootnum")),
            "{seen:?}"
        );
        assert_eq!(r.removed, Vec::<u16>::new());
        assert_eq!(r.outcome, Outcome::Created);
    }

    #[test]
    fn an_entry_written_and_read_back_is_created() {
        let t = tempfile::tempdir().expect("temp dir");
        order(t.path(), &[]);
        let root = t.path().to_owned();
        let machine = live(
            t.path(),
            Script::default().effect("efibootmgr --create", move || {
                entry(&root, 7, "Simurvan", OURS, LOADER);
                order(&root, &[7]);
            }),
        );
        let r = register(&machine, "/dev/nvme0n1", "5", OURS, &[]);
        assert_eq!(r.outcome, Outcome::Created);
        assert!(machine.exec.seen().iter().any(|c| c.starts_with(
            "efibootmgr --create --disk /dev/nvme0n1 --part 5 --loader \\EFI\\simurvan\\BOOTX64.EFI --label Simurvan"
        )));
    }

    /// Review of the install path: firmware that keeps a new entry but
    /// leaves another system ahead of it in `BootOrder` is not "created
    /// first": it is moved to the front as an entry already there would
    /// be, and when the firmware will not keep that order, said.
    #[test]
    fn a_new_entry_the_firmware_puts_behind_another_is_moved_first_or_said() {
        let other = |root: &Path| {
            entry(
                root,
                0,
                "Microsoft Boot Manager",
                OTHER_DISK,
                "\\EFI\\Microsoft\\Boot\\bootmgfw.efi",
            );
            order(root, &[0]);
        };
        // The firmware keeps the new order.
        let t = tempfile::tempdir().expect("temp dir");
        other(t.path());
        let (r1, r2) = (t.path().to_owned(), t.path().to_owned());
        let machine = live(
            t.path(),
            Script::default()
                .effect("efibootmgr --create", move || {
                    entry(&r1, 7, "Simurvan", OURS, LOADER);
                    order(&r1, &[0, 7]);
                })
                .effect("efibootmgr --quiet --bootorder", move || {
                    order(&r2, &[7, 0]);
                }),
        );
        let r = register(&machine, "/dev/vda", "1", OURS, &[]);
        assert_eq!(r.outcome, Outcome::Created);
        assert!(
            machine
                .exec
                .seen()
                .iter()
                .any(|c| c == "efibootmgr --quiet --bootorder 0007,0000"),
            "{:?}",
            machine.exec.seen()
        );
        assert_eq!(limine::boot_order(&machine), Some(vec![7, 0]));
        // The firmware keeps the other system first whatever is written.
        let t = tempfile::tempdir().expect("temp dir");
        other(t.path());
        let r1 = t.path().to_owned();
        let machine = live(
            t.path(),
            Script::default().effect("efibootmgr --create", move || {
                entry(&r1, 7, "Simurvan", OURS, LOADER);
                order(&r1, &[0, 7]);
            }),
        );
        let r = register(&machine, "/dev/vda", "1", OURS, &[]);
        assert!(
            matches!(&r.outcome, Outcome::NotFirst(why) if why.contains("did not keep")),
            "{r:?}"
        );
    }

    #[test]
    fn an_entry_out_of_boot_order_is_written_again_first() {
        let t = tempfile::tempdir().expect("temp dir");
        entry(t.path(), 1, "Simurvan", OURS, LOADER);
        order(t.path(), &[]);
        let root = t.path().to_owned();
        let machine = live(
            t.path(),
            Script::default()
                .ok("lsblk -n -l -o PARTUUID", &format!("{OURS}\n"))
                .effect("efibootmgr --create", move || {
                    entry(&root, 2, "Simurvan", OURS, LOADER);
                    order(&root, &[2]);
                }),
        );
        let r = register(&machine, "/dev/vda", "1", OURS, &[]);
        assert_eq!(r.removed, vec![1]);
        assert_eq!(r.outcome, Outcome::Created);
    }

    #[test]
    fn firmware_that_keeps_nothing_or_refuses_is_refused() {
        let t = tempfile::tempdir().expect("temp dir");
        order(t.path(), &[]);
        // Accepted, then nothing there: a full or forgetful NVRAM.
        let silent = live(t.path(), Script::default());
        let r = register(&silent, "/dev/vda", "1", OURS, &[]);
        assert!(
            matches!(&r.outcome, Outcome::Refused(why) if why.contains("did not keep")),
            "{r:?}"
        );
        // efibootmgr itself fails (No space left on device).
        let full = live(
            t.path(),
            Script::default().fail(
                "efibootmgr --create",
                "Could not prepare Boot variable: No space left on device",
            ),
        );
        let r = register(&full, "/dev/vda", "1", OURS, &[]);
        assert!(
            matches!(&r.outcome, Outcome::Refused(why) if why.contains("No space left")),
            "{r:?}"
        );
        // No efivarfs at all.
        let empty = tempfile::tempdir().expect("temp dir");
        let none = live(empty.path(), Script::default());
        assert!(matches!(
            register(&none, "/dev/vda", "1", OURS, &[]).outcome,
            Outcome::Refused(_)
        ));
    }

    #[test]
    fn partitions_that_cannot_be_listed_remove_nothing() {
        // GONE was on the install's disk: only the failed listing keeps it.
        let t = tempfile::tempdir().expect("temp dir");
        entry(t.path(), 3, "Simurvan", GONE, LOADER);
        order(t.path(), &[3]);
        let machine = live(
            t.path(),
            Script::default().fail("lsblk -n -l -o PARTUUID", "no"),
        );
        let r = register(&machine, "/dev/vda", "1", OURS, &[GONE.to_owned()]);
        assert_eq!(r.removed, Vec::<u16>::new());
        assert!(
            !machine
                .exec
                .seen()
                .iter()
                .any(|c| c.contains("--delete-bootnum"))
        );
    }

    /// Audit IL-09: every entry kept that would have been removed is named
    /// with why: a listing that failed or listed nothing (ADR 0066
    /// decision 4, only for entries whose partition was on the disk), and
    /// a deletion the firmware refused (this disk's gone partition, or
    /// this install's own entry left out of `BootOrder`).
    #[test]
    fn an_entry_kept_that_would_have_been_removed_is_named_with_why() {
        for (lsblk, why) in [
            (Err("no sysfs"), "no sysfs"),
            (Ok(""), "listed no partition"),
        ] {
            let t = tempfile::tempdir().expect("temp dir");
            entry(t.path(), 3, "Simurvan", GONE, LOADER);
            entry(t.path(), 4, "Simurvan", OTHER_DISK, LOADER);
            order(t.path(), &[3, 4]);
            let script = match lsblk {
                Err(e) => Script::default().fail("lsblk -n -l -o PARTUUID", e),
                Ok(o) => Script::default().ok("lsblk -n -l -o PARTUUID", o),
            };
            let machine = live(t.path(), script);
            // GONE was on the disk; OTHER_DISK never was: only 3 is named.
            let r = register(&machine, "/dev/vda", "1", OURS, &[GONE.to_owned()]);
            assert_eq!(r.removed, Vec::<u16>::new());
            assert_eq!(r.kept.len(), 1, "{r:?}");
            assert_eq!(r.kept[0].0, 3);
            assert!(
                r.kept[0].1.contains("could not be listed") && r.kept[0].1.contains(why),
                "{r:?}"
            );
        }
        let t = tempfile::tempdir().expect("temp dir");
        entry(t.path(), 1, "Simurvan", OURS, LOADER);
        entry(t.path(), 3, "Simurvan", GONE, LOADER);
        order(t.path(), &[3]);
        let root = t.path().to_owned();
        let machine = live(
            t.path(),
            Script::default()
                .ok("lsblk -n -l -o PARTUUID", &format!("{OURS}\n"))
                .fail("efibootmgr --quiet --bootnum 0001", "Input/output error")
                .fail("efibootmgr --quiet --bootnum 0003", "Input/output error")
                .effect("efibootmgr --create", move || {
                    entry(&root, 5, "Simurvan", OURS, LOADER);
                    order(&root, &[5, 3]);
                }),
        );
        let r = register(&machine, "/dev/vda", "1", OURS, &[GONE.to_owned()]);
        assert_eq!(r.removed, Vec::<u16>::new());
        assert_eq!(r.outcome, Outcome::Created);
        let kept: Vec<u16> = r.kept.iter().map(|k| k.0).collect();
        assert_eq!(kept, [1, 3], "{r:?}");
        assert!(r.kept[0].1.contains("this install's own"), "{r:?}");
        assert!(r.kept[1].1.contains("is gone"), "{r:?}");
        assert!(
            r.kept.iter().all(|k| k.1.contains("Input/output error")),
            "{r:?}"
        );
    }
}
