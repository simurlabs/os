//! `simurvan rollback N`: make snapshot N the root again, from the next boot.
//!
//! The procedure is the Arch wiki's "Restoring / to its previous snapshot"
//! for the suggested snapper layout, done from the running system (as the
//! `snapper-rollback` tool does) instead of from a live USB:
//!
//! 1. mount the btrfs top level (`subvolid=5`) at [`TOP`];
//! 2. rename `@` to `@.broken-<UTC time>`, so nothing is lost and the
//!    rollback itself can be undone;
//! 3. `btrfs subvolume snapshot @snapshots/N/snapshot @` (a writable copy);
//! 4. drop any `subvolid=` from the new root's fstab, and the update
//!    journal the snapshot carried (that update is not the new root's);
//! 5. put the kernel files of snapshot N into `/boot`, and take off any
//!    update fallback (a Limine slot or the systemd-boot entry), so the
//!    next boot starts N's own kernel;
//! 6. make the Limine entries' command lines follow N's own records (the
//!    display fallback, the hardware plan's arguments): the EFI partition
//!    is in no snapshot.
//!
//! The running system keeps using the old root (now named `@.broken-…`)
//! until the reboot. Any step that fails puts back what the earlier steps
//! changed.

use crate::{Error, Exec, Machine, boot, layout, update};

/// Where the btrfs top level is mounted during a rollback.
pub const TOP: &str = "/run/simurvan/btrfs-top";

/// A finished rollback.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Done {
    pub number: u32,
    /// The previous root, kept under this name at the top level.
    pub kept_as: String,
}

/// Roll back to snapshot `number`. `unix_now` names the kept root.
///
/// # Errors
///
/// Fails, with everything put back, when the user is not root, an update
/// or pacman is running, the layout is wrong, the snapshot does not exist,
/// or a step fails. When a step of the way back fails too, the error says
/// so: where `@` and the old root are, and how to finish by hand.
pub fn run<E: Exec>(m: &Machine<E>, number: u32, unix_now: u64) -> Result<Done, Error> {
    if number == 0 {
        return Err(Error::Invalid(
            "snapshot 0 is the running system; pick a number from `simurvan rollback --list`"
                .into(),
        ));
    }
    if !m.is_root() {
        return Err(Error::NotRoot);
    }
    let _lock = update::lock(m)?;
    if m.path(update::PACMAN_LOCK).exists() {
        return Err(Error::Busy(
            "pacman is running; try again when it is done".into(),
        ));
    }
    let lay = layout::check(m)?;
    let snap = m.path(&format!("/.snapshots/{number}/snapshot"));
    if !snap.is_dir() {
        return Err(Error::Invalid(format!(
            "there is no snapshot {number} (see `simurvan rollback --list`)"
        )));
    }
    if !boot::has_kernel(&boot::source_in(&snap)) {
        return Err(Error::Invalid(format!(
            "snapshot {number} has no copy of its kernel ({}); it was taken before simurvan kept one, so booting it could fail. Pick a newer snapshot",
            boot::BACKUP_DIR
        )));
    }

    let top_dir = m.path(TOP);
    std::fs::create_dir_all(&top_dir).map_err(crate::io_err(&top_dir))?;
    m.exec.output(
        "mount",
        &["-t", "btrfs", "-o", "subvolid=5", &lay.device, TOP],
    )?;
    let result = swap_root(m, number, unix_now, &lay.device);
    // Unmount even on failure; a failure here does not undo a good rollback.
    let _ = m.exec.output("sync", &[]);
    let _ = m.exec.output("umount", &[TOP]);
    result
}

fn swap_root<E: Exec>(
    m: &Machine<E>,
    number: u32,
    unix_now: u64,
    device: &str,
) -> Result<Done, Error> {
    let top = m.path(TOP);
    let root = top.join(layout::ROOT_SUBVOL);
    let source_rel = format!("{}/{number}/snapshot", layout::SNAPSHOTS_SUBVOL);
    if !root.is_dir() || !top.join(&source_rel).is_dir() {
        return Err(Error::Layout(format!(
            "the btrfs top level has no {} or {source_rel}",
            layout::ROOT_SUBVOL
        )));
    }
    let kept_as = format!(
        "{}.broken-{}",
        layout::ROOT_SUBVOL,
        crate::utc_stamp(unix_now)
    );
    let kept = top.join(&kept_as);
    if kept.exists() {
        return Err(Error::Busy(format!(
            "{kept_as} already exists; wait a second and retry"
        )));
    }

    std::fs::rename(&root, &kept).map_err(crate::io_err(&root))?;
    // The way back is checked step by step: a failure in it is said, with
    // where the roots are and the hand steps for exactly that state,
    // instead of "everything put back" (audit SYS-08).
    let not_back = |failure: Error, left: Left| {
        let (state, steps) = match left {
            Left::OldRootKept(state) => (
                state,
                format!(
                    "As root: `mount -o subvolid=5 {device} /mnt`; if /mnt/{at} exists, `btrfs subvolume delete /mnt/{at}`; then `mv /mnt/{kept_as} /mnt/{at}`, `cp {backup}/* /boot/` (the old root's kernel) and `umount /mnt`",
                    at = layout::ROOT_SUBVOL,
                    backup = boot::BACKUP_DIR,
                ),
            ),
            Left::RootBack { state, steps } => (
                state,
                format!(
                    "The old root is {} again; do not touch the subvolumes. {steps}",
                    layout::ROOT_SUBVOL
                ),
            ),
        };
        Error::NotPutBack(format!(
            "the rollback failed ({failure}) and could not put everything back: {state}. Do not restart until this is fixed. {steps}"
        ))
    };

    let src = format!("{TOP}/{source_rel}");
    let dst = format!("{TOP}/{}", layout::ROOT_SUBVOL);
    if let Err(e) = m
        .exec
        .output("btrfs", &["subvolume", "snapshot", &src, &dst])
    {
        // A snapshot that failed half way can leave something at `@`; the
        // rename back then fails, and saying nothing would leave a machine
        // that has no root to boot.
        return Err(match std::fs::rename(&kept, &root) {
            Ok(()) => e,
            Err(back) => not_back(
                e,
                Left::OldRootKept(format!(
                    "the old root could not be renamed back from {kept_as} to {} ({back})",
                    layout::ROOT_SUBVOL
                )),
            ),
        });
    }

    let finish = (|| {
        let fstab = root.join("etc/fstab");
        if let Ok(text) = std::fs::read_to_string(&fstab) {
            let clean = layout::strip_subvolid(&text);
            if clean != text {
                crate::write_atomic(&fstab, clean.as_bytes())?;
            }
        }
        let journal = root.join(crate::journal::PATH.trim_start_matches('/'));
        if journal.exists() {
            std::fs::remove_file(&journal).map_err(crate::io_err(&journal))?;
        }
        let names = boot::restore_from(m, &boot::source_in(&root))?;
        crate::fallback::after_rollback(m)?;
        // Last: a step that fails after it would leave the entries on the
        // restored root's facts while the old root is put back.
        crate::state::after_rollback(m, &root)?;
        Ok(names)
    })();
    if let Err(e) = finish {
        return Err(
            match put_back(m, number, (&root, &dst), (&kept, &kept_as)) {
                Ok(()) => e,
                Err(state) => not_back(e, state),
            },
        );
    }
    Ok(Done { number, kept_as })
}

/// Where a way back that stopped left the machine; the hand steps that
/// finish it depend on it.
enum Left {
    /// The old root is still kept under its `.broken-` name; `@` is the
    /// copy of the snapshot, what a failed snapshot left, or missing.
    OldRootKept(String),
    /// The old root is `@` again; `steps` is what is still not as it was.
    RootBack { state: String, steps: String },
}

/// Back to the root we started from, with its own kernel files, after the
/// copy of snapshot `number` became `@` (at `root`, `dst` for btrfs) and
/// the old root was renamed to `kept`. Each step needs the one before it:
/// the old root cannot be renamed over a copy that is still there. The
/// first that fails stops the way back and is returned as the state the
/// machine is left in.
fn put_back<E: Exec>(
    m: &Machine<E>,
    number: u32,
    (root, dst): (&std::path::Path, &str),
    (kept, kept_as): (&std::path::Path, &str),
) -> Result<(), Left> {
    let at = layout::ROOT_SUBVOL;
    if let Err(e) = m.exec.output("btrfs", &["subvolume", "delete", dst]) {
        return Err(Left::OldRootKept(format!(
            "{at} is still the copy of snapshot {number} (deleting it failed: {e}) and the old root is kept as {kept_as}; /boot may hold either one's kernel"
        )));
    }
    if let Err(e) = std::fs::rename(kept, root) {
        return Err(Left::OldRootKept(format!(
            "there is no {at}: the old root could not be renamed back from {kept_as} ({e})"
        )));
    }
    boot::restore_from(m, &boot::source_in(&m.root))
        .map(|_| ())
        .map_err(|e| Left::RootBack {
            state: format!(
                "the old root is {at} again, but /boot did not get its kernel back ({e})"
            ),
            steps: format!(
                "As root: `cp {}/* /boot/` (the old root's kernel)",
                boot::BACKUP_DIR
            ),
        })
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::boot::tests::write_boot;
    use crate::fake::{Reply, Script};
    use crate::layout::tests::{FSTAB, good_root};
    use std::path::Path;

    const NOW: u64 = 1_795_000_000;
    const KEPT: &str = "@.broken-20261118T110640Z";
    const MOUNT: &str = "mount -t btrfs -o subvolid=5 /dev/vda2 /run/simurvan/btrfs-top";
    const SNAP: &str = "btrfs subvolume snapshot /run/simurvan/btrfs-top/@snapshots/7/snapshot /run/simurvan/btrfs-top/@";

    /// The running root (kernel 6.18) and snapshot 7 (kernel 6.17, with the
    /// old subvolid fstab), visible both at /.snapshots and in the top level.
    fn setup() -> Option<tempfile::TempDir> {
        let t = tempfile::tempdir().ok()?;
        let r = t.path();
        good_root(r);
        write_boot(r, "k6.18");
        std::fs::write(r.join("proc/self/status"), "Uid:\t0\t0\t0\t0\n").ok()?;
        for base in [
            r.join(".snapshots/7/snapshot"),
            r.join("run/simurvan/btrfs-top/@snapshots/7/snapshot"),
        ] {
            let b = base.join("var/lib/simurvan/boot");
            std::fs::create_dir_all(&b).ok()?;
            std::fs::write(b.join("vmlinuz-linux"), "k6.17").ok()?;
            std::fs::write(b.join("initramfs-linux.img"), "k6.17").ok()?;
            std::fs::create_dir_all(base.join("etc")).ok()?;
            let j = base.join("var/lib/simurvan/update");
            std::fs::create_dir_all(&j).ok()?;
            std::fs::write(j.join("journal"), "version=1\nphase=pacman\npre=6\n").ok()?;
            std::fs::write(
                base.join("etc/fstab"),
                FSTAB.replace("subvol=/@\t", "subvolid=256,subvol=/@\t"),
            )
            .ok()?;
        }
        std::fs::create_dir_all(r.join("run/simurvan/btrfs-top/@/etc")).ok()?;
        Some(t)
    }

    /// What `btrfs subvolume snapshot` does: copy the snapshot to `@`.
    fn copy_snapshot(r: &Path) -> impl Fn() + use<> {
        let top = r.join("run/simurvan/btrfs-top");
        move || {
            let _ = copy_tree(&top.join("@snapshots/7/snapshot"), &top.join("@"));
        }
    }

    fn copy_tree(from: &Path, to: &Path) -> std::io::Result<()> {
        std::fs::create_dir_all(to)?;
        for e in std::fs::read_dir(from)? {
            let e = e?;
            if e.file_type()?.is_dir() {
                copy_tree(&e.path(), &to.join(e.file_name()))?;
            } else {
                std::fs::copy(e.path(), to.join(e.file_name()))?;
            }
        }
        Ok(())
    }

    fn m(r: &Path, s: Script) -> Machine<Script> {
        Machine {
            root: r.to_owned(),
            exec: s,
        }
    }

    #[test]
    fn swaps_root_keeps_the_old_one_and_restores_its_kernel() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = Script::default()
            .out(MOUNT, "")
            .effect(SNAP, copy_snapshot(r), Reply::Out(String::new()))
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        let got = run(&mach, 7, NOW);
        assert_eq!(
            got.ok(),
            Some(Done {
                number: 7,
                kept_as: KEPT.into()
            })
        );
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        let top = r.join("run/simurvan/btrfs-top");
        assert!(top.join(KEPT).join("etc").is_dir(), "old root kept");
        let fstab = std::fs::read_to_string(top.join("@/etc/fstab")).unwrap_or_default();
        assert!(layout::fstab_subvolid_lines(&fstab).is_empty(), "{fstab}");
        assert!(
            !top.join("@/var/lib/simurvan/update/journal").exists(),
            "the restored root must not inherit the snapshot's unfinished update"
        );
        assert_eq!(
            std::fs::read_to_string(r.join("boot/vmlinuz-linux"))
                .ok()
                .as_deref(),
            Some("k6.17")
        );
    }

    #[test]
    fn a_rollback_takes_the_systemd_boot_update_fallback_off() {
        // An interrupted update left the fallback entry (the kernel from
        // before that update) the default. The restored root boots with its
        // own kernel through the normal entry, so the rollback takes the
        // fallback off itself, as it does on Limine (audit SYS-06).
        let t = setup().expect("test fixture");
        let r = t.path();
        assert!(std::fs::create_dir_all(r.join("boot/simurvan-fallback")).is_ok());
        assert!(
            std::fs::write(
                r.join("boot/simurvan-fallback/armed"),
                "simurvan-fallback-1.conf"
            )
            .is_ok()
        );
        let s = Script::default()
            .out(MOUNT, "")
            .effect(SNAP, copy_snapshot(r), Reply::Out(String::new()))
            .out("bootctl set-default ", "")
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        assert!(run(&mach, 7, NOW).is_ok());
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        assert!(!crate::fallback::is_armed(&mach));
    }

    /// The machine boots through Limine: both slots filled, every entry on
    /// `cmdline`.
    fn on_limine(r: &Path, cmdline: &str) {
        let files = crate::limine::KernelFiles::arch_linux(Some("amd-ucode.img"));
        let esp = r.join("boot");
        for slot in [crate::limine::SLOT_A, crate::limine::SLOT_B] {
            assert!(crate::limine::fill_slot(&esp, slot, &esp, &files).is_ok());
        }
        let mach = m(r, Script::default());
        assert!(
            crate::limine::write_config(&mach, &crate::limine::standard(&files, cmdline)).is_ok()
        );
    }

    fn fallback_record(root: &Path) -> crate::display::Record {
        let rec = crate::display::Record {
            want: crate::display::Want::Fallback,
            cause: crate::display::Cause::NoDisplay,
            gpu: "amdgpu 0x1002".into(),
            since: 1,
            added: true,
        };
        assert!(crate::display::write(&m(root, Script::default()), &rec).is_ok());
        rec
    }

    fn entries_with_nomodeset(r: &Path) -> (usize, usize) {
        let c = crate::limine::read_config(&m(r, Script::default())).expect("config");
        let with = c
            .entries
            .iter()
            .filter(|e| crate::display::has_param(&e.cmdline))
            .count();
        (with, c.entries.len())
    }

    fn rollback_7(r: &Path) {
        let s = Script::default()
            .out(MOUNT, "")
            .effect(SNAP, copy_snapshot(r), Reply::Out(String::new()))
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        let got = run(&mach, 7, NOW);
        assert!(got.is_ok(), "{got:?}");
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
    }

    #[test]
    fn a_rollback_takes_out_the_display_fallback_the_snapshot_never_had() {
        // The display fallback put `nomodeset` on every entry after snapshot
        // 7. The restored root has no record of it, so the entries must not
        // keep the GPU's driver off (audit SYS-04).
        let t = setup().expect("test fixture");
        let r = t.path();
        on_limine(r, "root=UUID=x rw quiet nomodeset");
        fallback_record(r);
        rollback_7(r);
        assert_eq!(entries_with_nomodeset(r).0, 0);
    }

    #[test]
    fn a_rollback_to_a_root_with_the_display_fallback_puts_it_back() {
        // The way back: snapshot 7 holds the fallback, the running root
        // (after a retry that took it out) does not.
        let t = setup().expect("test fixture");
        let r = t.path();
        on_limine(r, "root=UUID=x rw quiet");
        for snap in [
            ".snapshots/7/snapshot",
            "run/simurvan/btrfs-top/@snapshots/7/snapshot",
        ] {
            fallback_record(&r.join(snap));
        }
        rollback_7(r);
        let (with, all) = entries_with_nomodeset(r);
        assert!(with == all && all > 0, "{with} of {all}");
    }

    #[test]
    fn failed_snapshot_puts_the_root_back() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = Script::default()
            .out(MOUNT, "")
            .fail(SNAP, "ERROR: cannot snapshot")
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        assert!(run(&mach, 7, NOW).is_err());
        let top = r.join("run/simurvan/btrfs-top");
        assert!(top.join("@/etc").is_dir());
        assert!(!top.join(KEPT).exists());
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        assert_eq!(
            std::fs::read_to_string(r.join("boot/vmlinuz-linux"))
                .ok()
                .as_deref(),
            Some("k6.18")
        );
    }

    #[test]
    fn a_way_back_that_fails_says_where_the_roots_are() {
        // The new root is in place, its kernel cannot go into /boot, and the
        // new root cannot be deleted again: the old root cannot be renamed
        // back over it. "Everything put back" would be false (audit SYS-08).
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = Script::default()
            .out(MOUNT, "")
            .effect(SNAP, copy_snapshot(r), Reply::Out(String::new()))
            .fail(
                "btrfs subvolume delete /run/simurvan/btrfs-top/@",
                "ERROR: Device or resource busy",
            )
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        crate::failpoint::arm("boot.restore:install");
        let got = run(&mach, 7, NOW);
        crate::failpoint::disarm_all();
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        let e = got.err().map(|e| e.to_string()).unwrap_or_default();
        assert!(e.contains("could not put everything back"), "{e}");
        assert!(e.contains("@ is still the copy of snapshot 7"), "{e}");
        assert!(e.contains(KEPT), "{e}");
        assert!(e.contains("/dev/vda2"), "{e}");
        // Nothing went on after the way back stopped: the old root is where
        // the message says.
        assert!(r.join("run/simurvan/btrfs-top").join(KEPT).is_dir());
    }

    #[test]
    fn a_way_back_that_put_the_old_root_back_never_says_to_delete_it() {
        // The copy of snapshot 7 was deleted and the old root renamed back
        // to `@`; only its kernel could not go into /boot. The hand steps
        // must then be only that copy: "delete /mnt/@, then mv the kept
        // root" would delete the old root itself, and the kept name is gone.
        let t = setup().expect("test fixture");
        let r = t.path();
        let new_root = r.join("run/simurvan/btrfs-top/@");
        let s = Script::default()
            .out(MOUNT, "")
            .effect(SNAP, copy_snapshot(r), Reply::Out(String::new()))
            .effect(
                "btrfs subvolume delete /run/simurvan/btrfs-top/@",
                move || {
                    let _ = std::fs::remove_dir_all(&new_root);
                },
                Reply::Out(String::new()),
            )
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        // Both copies into /boot fail: the restored root's, then the old one's.
        crate::failpoint::arm("boot.restore:install");
        let got = run(&mach, 7, NOW);
        crate::failpoint::disarm_all();
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        assert!(r.join("run/simurvan/btrfs-top/@").is_dir());
        assert!(!r.join("run/simurvan/btrfs-top").join(KEPT).exists());
        let e = got.err().map(|e| e.to_string()).unwrap_or_default();
        assert!(e.contains("the old root is @ again"), "{e}");
        assert!(!e.contains("subvolume delete"), "{e}");
        assert!(!e.contains(KEPT), "{e}");
        assert!(e.contains("cp /var/lib/simurvan/boot/* /boot/"), "{e}");
    }

    #[test]
    fn a_way_back_that_fails_is_a_failure_not_a_layout_error() {
        // A half-undone rollback is not a wrong layout or a usage mistake:
        // the CLI must exit with "failed", not the usage code (audit SYS-08).
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = Script::default()
            .out(MOUNT, "")
            .effect(SNAP, copy_snapshot(r), Reply::Out(String::new()))
            .fail(
                "btrfs subvolume delete /run/simurvan/btrfs-top/@",
                "ERROR: Device or resource busy",
            )
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        crate::failpoint::arm("boot.restore:install");
        let got = run(&mach, 7, NOW);
        crate::failpoint::disarm_all();
        let e = got.err();
        assert!(!matches!(e, Some(Error::Layout(_))), "{e:?}");
        assert!(matches!(e, Some(Error::NotPutBack(_))), "{e:?}");
        assert!(e.is_some_and(|e| e.to_string().contains("could not put everything back")));
    }

    #[test]
    fn a_failed_snapshot_that_cannot_put_the_root_back_says_so() {
        // The snapshot failed half way, leaving something at `@`: the old
        // root cannot be renamed back, and the error must say so.
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = Script::default()
            .out(MOUNT, "")
            .effect(
                SNAP,
                copy_snapshot(r),
                Reply::Fail("ERROR: cannot snapshot".into()),
            )
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        let e = run(&mach, 7, NOW)
            .err()
            .map(|e| e.to_string())
            .unwrap_or_default();
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        assert!(e.contains("cannot snapshot"), "{e}");
        assert!(e.contains("could not put everything back"), "{e}");
        assert!(e.contains(&format!("renamed back from {KEPT}")), "{e}");
    }

    #[test]
    fn refuses_bad_numbers_and_snapshots_without_a_kernel_copy() {
        let t = setup().expect("test fixture");
        let r = t.path();
        assert!(matches!(
            run(&m(r, Script::default()), 0, NOW),
            Err(Error::Invalid(_))
        ));
        assert!(
            matches!(run(&m(r, Script::default()), 99, NOW), Err(Error::Invalid(e)) if e.contains("no snapshot 99"))
        );
        assert!(
            std::fs::remove_dir_all(r.join(".snapshots/7/snapshot/var/lib/simurvan/boot")).is_ok()
        );
        let mach = m(r, Script::default());
        assert!(
            matches!(run(&mach, 7, NOW), Err(Error::Invalid(e)) if e.contains("no copy of its kernel"))
        );
        assert_eq!(mach.exec.seen(), Vec::<String>::new());
    }
}
