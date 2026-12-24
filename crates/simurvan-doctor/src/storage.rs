//! The encrypted root on its disk (ADR 0032): when the disk takes TRIM,
//! it must reach the disk through dm-crypt, or the SSD never learns
//! which blocks are free. Read from sysfs only; nothing here changes it.

use crate::{CheckResult, Host, pass, warn};
use std::path::Path;

/// The device `/` is mounted from, as `/proc/self/mounts` names it; the
/// same line the root-fs check reads ([`crate::root_mount`]).
fn root_source(root: &Path) -> Option<String> {
    let mounts = std::fs::read_to_string(root.join("proc/self/mounts")).ok()?;
    crate::root_mount(&mounts).map(|m| m.source.to_owned())
}

fn number(p: &Path) -> Option<u64> {
    std::fs::read_to_string(p).ok()?.trim().parse().ok()
}

/// The dm device (`dm-0`) behind `/dev/mapper/<name>`, from sysfs.
fn dm_name(root: &Path, mapper: &str) -> Option<String> {
    let blocks = std::fs::read_dir(root.join("sys/block")).ok()?;
    blocks.filter_map(Result::ok).find_map(|e| {
        let dm = e.file_name().to_string_lossy().into_owned();
        let name = std::fs::read_to_string(e.path().join("dm/name")).ok()?;
        (name.trim() == mapper).then_some(dm)
    })
}

/// The whole disk under a dm device's single slave partition (`nvme0n1`).
fn disk_under(root: &Path, dm: &str) -> Option<String> {
    let slaves = root.join(format!("sys/block/{dm}/slaves"));
    let part = std::fs::read_dir(slaves).ok()?.flatten().next()?;
    let name = part.file_name().to_string_lossy().into_owned();
    // A whole disk used directly has no `partition` file.
    if !part.path().join("partition").exists() {
        return Some(name);
    }
    // The link's own text (`../../../devices/…/nvme0n1/nvme0n1p6`), so a
    // root other than `/` reads the same: the partition's parent is its disk.
    let link = std::fs::read_link(part.path()).ok()?;
    Some(link.parent()?.file_name()?.to_string_lossy().into_owned())
}

/// The flags that bypass dm-crypt's work queues, as the installer chose
/// them (ADR 0032, ADR 0309): on a disk that does not spin, and only when
/// the CPU encrypts AES in hardware; otherwise none.
fn inline(host: &Host, disk: &str) -> &'static str {
    let root = host.root.as_path();
    let cpuinfo = std::fs::read_to_string(root.join("proc/cpuinfo")).unwrap_or_default();
    let still = number(&root.join(format!("sys/block/{disk}/queue/rotational"))) == Some(0);
    if still && host.arch.hardware_aes(&cpuinfo) {
        " --perf-no_read_workqueue --perf-no_write_workqueue"
    } else {
        ""
    }
}

pub fn check(host: &Host) -> CheckResult {
    let root = host.root.as_path();
    let Some(src) = root_source(root) else {
        return pass(
            "storage",
            "the root's device cannot be read here; nothing to check",
        );
    };
    let Some(mapper) = src.strip_prefix("/dev/mapper/") else {
        return pass("storage", format!("the root ({src}) is not encrypted"));
    };
    let Some(dm) = dm_name(root, mapper) else {
        return pass(
            "storage",
            format!("{src} is not in sysfs; nothing to check"),
        );
    };
    let Some(disk) = disk_under(root, &dm) else {
        return pass("storage", format!("the disk under {src} cannot be read"));
    };
    let takes = |dev: &str| {
        number(&root.join(format!("sys/block/{dev}/queue/discard_max_bytes")))
            .is_some_and(|b| b > 0)
    };
    if !takes(&disk) {
        return pass(
            "storage",
            format!("encrypted root on {disk}, which does not take TRIM"),
        );
    }
    if takes(&dm) {
        pass(
            "storage",
            format!("encrypted root on {disk}: TRIM reaches the disk"),
        )
    } else {
        warn(
            "storage",
            format!(
                "encrypted root on {disk}: the disk takes TRIM but dm-crypt does not pass it on"
            ),
            format!(
                "sudo cryptsetup refresh --persistent --allow-discards{} {mapper} (asks for the passphrase; stored in the LUKS header)",
                inline(host, &disk)
            ),
        )
    }
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::Status;

    fn host(root: &Path) -> Host {
        Host {
            root: root.to_owned(),
            path_dirs: vec![],
            config_path: None,
            config_owner: None,
            arch: simurvan_system::Arch::X86_64,
        }
    }

    fn write(root: &Path, rel: &str, text: &str) {
        let p = root.join(rel);
        assert!(
            p.parent()
                .is_some_and(|d| std::fs::create_dir_all(d).is_ok())
        );
        assert!(std::fs::write(p, text).is_ok());
    }

    /// An `NVMe` disk with partition 6 under `dm-0` called `simurvan`.
    fn encrypted(root: &Path, dm_discard: &str) {
        write(
            root,
            "proc/self/mounts",
            "/dev/mapper/simurvan / btrfs rw 0 0\n",
        );
        write(root, "sys/block/dm-0/dm/name", "simurvan\n");
        write(root, "sys/block/dm-0/queue/discard_max_bytes", dm_discard);
        write(
            root,
            "sys/block/nvme0n1/queue/discard_max_bytes",
            "2199023255040\n",
        );
        let part = root.join("sys/devices/pci/nvme/nvme0n1/nvme0n1p6");
        assert!(std::fs::create_dir_all(&part).is_ok());
        assert!(std::fs::write(part.join("partition"), "6\n").is_ok());
        let slaves = root.join("sys/block/dm-0/slaves");
        assert!(std::fs::create_dir_all(&slaves).is_ok());
        assert!(std::os::unix::fs::symlink(&part, slaves.join("nvme0n1p6")).is_ok());
    }

    #[test]
    fn trim_through_dm_crypt_passes_and_its_absence_warns() {
        let t = tempfile::tempdir().expect("temp dir");
        encrypted(t.path(), "0\n");
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert!(
            r.hint
                .contains("cryptsetup refresh --persistent --allow-discards")
        );
        assert!(
            r.hint
                .ends_with("simurvan (asks for the passphrase; stored in the LUKS header)")
        );
        write(
            t.path(),
            "sys/block/dm-0/queue/discard_max_bytes",
            "2199023255040\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Pass, "{r:?}");
        assert!(r.summary.contains("TRIM reaches the disk"));
    }

    /// ADR 0309: the fix the warning gives bypasses the work queues only
    /// on a disk that does not spin, with a CPU that has hardware AES.
    #[test]
    fn the_fix_works_inline_only_with_hardware_aes() {
        let t = tempfile::tempdir().expect("temp dir");
        encrypted(t.path(), "0\n");
        write(t.path(), "sys/block/nvme0n1/queue/rotational", "0\n");
        let hint = |root: &Path| check(&host(root)).hint;
        assert!(
            !hint(t.path()).contains("workqueue"),
            "no CPU facts: no bypass"
        );
        write(
            t.path(),
            "proc/cpuinfo",
            "processor\t: 0\nflags\t\t: fpu sse2\n",
        );
        assert!(
            !hint(t.path()).contains("workqueue"),
            "no AES-NI: no bypass"
        );
        write(
            t.path(),
            "proc/cpuinfo",
            "processor\t: 0\nflags\t\t: fpu sse2 aes\n",
        );
        assert!(
            hint(t.path()).contains(
                "--allow-discards --perf-no_read_workqueue --perf-no_write_workqueue simurvan"
            ),
            "{}",
            hint(t.path())
        );
        write(t.path(), "sys/block/nvme0n1/queue/rotational", "1\n");
        assert!(
            !hint(t.path()).contains("workqueue"),
            "a spinning disk: no bypass"
        );
    }

    #[test]
    fn a_plain_root_or_a_disk_without_trim_passes() {
        let t = tempfile::tempdir().expect("temp dir");
        write(t.path(), "proc/self/mounts", "/dev/vda2 / btrfs rw 0 0\n");
        assert_eq!(check(&host(t.path())).status, Status::Pass);
        let u = tempfile::tempdir().expect("temp dir");
        encrypted(u.path(), "0\n");
        write(u.path(), "sys/block/nvme0n1/queue/discard_max_bytes", "0\n");
        let r = check(&host(u.path()));
        assert_eq!(r.status, Status::Pass, "{r:?}");
        assert!(r.summary.contains("does not take TRIM"));
        let v = tempfile::tempdir().expect("temp dir");
        assert_eq!(check(&host(v.path())).status, Status::Pass);
    }

    #[test]
    fn an_over_mount_on_root_is_judged_by_its_last_line_like_root_fs() {
        // A live or rescue setup mounts a second filesystem over `/`; the
        // kernel's view (and the root-fs check) is the last line.
        let t = tempfile::tempdir().expect("temp dir");
        encrypted(t.path(), "0\n");
        write(
            t.path(),
            "proc/self/mounts",
            "/dev/sda1 / ext4 rw 0 0\n/dev/mapper/simurvan / btrfs rw 0 0\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert!(r.summary.contains("encrypted root on nvme0n1"), "{r:?}");
        write(
            t.path(),
            "proc/self/mounts",
            "/dev/mapper/simurvan / btrfs rw 0 0\n/dev/sda1 / ext4 rw 0 0\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Pass, "{r:?}");
        assert!(r.summary.contains("(/dev/sda1) is not encrypted"), "{r:?}");
    }
}
