//! The btrfs layout simurvan needs, read from `/proc/self/mountinfo`.
//!
//! ```text
//! top level (subvolid=5)
//! ├── @           mounted at /
//! ├── @snapshots  mounted at /.snapshots   (snapper's snapshots of @)
//! ├── @home, @log, @pkg …
//! └── @.broken-…  earlier roots kept by `simurvan rollback`
//! ```
//!
//! This is the Arch wiki's "suggested filesystem layout" for snapper: the
//! snapshots live outside `@`, so `@` can be replaced by a snapshot without
//! losing them. `/etc/fstab` must mount by `subvol=` only: a `subvolid=`
//! would pin the old `@` and the restored one would not mount.

use crate::{Error, Exec, Machine};

/// Name of the root subvolume.
pub const ROOT_SUBVOL: &str = "@";
/// Name of the subvolume holding snapper's snapshots of `@`.
pub const SNAPSHOTS_SUBVOL: &str = "@snapshots";

/// One line of mountinfo, the parts simurvan uses.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Mount {
    /// Path inside the filesystem (for btrfs: the subvolume, e.g. `/@`).
    pub root: String,
    pub mount_point: String,
    pub fs_type: String,
    pub source: String,
    /// The per-mount options (`rw,relatime`; `ro` after a FAT error).
    pub options: String,
}

/// Undo mountinfo's octal escapes (`\040` space, `\011` tab, `\012` newline,
/// `\134` backslash).
fn unescape(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'\\'
            && i + 3 < b.len()
            && b[i + 1..i + 4].iter().all(|c| (b'0'..=b'7').contains(c))
        {
            let v = (b[i + 1] - b'0') * 64 + (b[i + 2] - b'0') * 8 + (b[i + 3] - b'0');
            out.push(v);
            i += 4;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Parse `/proc/self/mountinfo` (proc(5)). Malformed lines are skipped.
pub fn parse_mountinfo(text: &str) -> Vec<Mount> {
    text.lines()
        .filter_map(|line| {
            let (left, right) = line.split_once(" - ")?;
            let l: Vec<&str> = left.split(' ').collect();
            let r: Vec<&str> = right.split(' ').collect();
            if l.len() < 6 || r.len() < 2 {
                return None;
            }
            Some(Mount {
                root: unescape(l[3]),
                mount_point: unescape(l[4]),
                fs_type: r[0].to_owned(),
                source: unescape(r[1]),
                options: l[5].to_owned(),
            })
        })
        .collect()
}

/// The `major:minor` of the filesystem (mountinfo's third field) of the
/// mount whose id (its first field) is `id`, in a process's
/// `/proc/PID/mountinfo` text. Mount ids are unique across mount
/// namespaces, so the mount an fd's `/proc/PID/fdinfo` names by `mnt_id`
/// is found in that process's own mountinfo, whatever namespace it is in.
pub(crate) fn device_of_mount(text: &str, id: &str) -> Option<String> {
    text.lines().find_map(|line| {
        let mut f = line.split(' ');
        (f.next()? == id).then_some(())?;
        f.nth(1).map(str::to_owned)
    })
}

/// The `major:minor` of the filesystem holding `path` (absolute) in this
/// mountinfo text: that of the mount whose mount point is the longest
/// whole-component prefix of `path`, the last one mounted there on a tie.
/// This is mountinfo's own number for the filesystem, not a file's
/// `st_dev`, which on btrfs is each subvolume's anonymous device.
pub(crate) fn device_holding(text: &str, path: &str) -> Option<String> {
    text.lines()
        .filter_map(|line| {
            let mut f = line.split(' ');
            let dev = f.nth(2)?;
            let point = unescape(f.nth(1)?);
            let under = point == "/"
                || path == point
                || path
                    .strip_prefix(point.as_str())
                    .is_some_and(|rest| rest.starts_with('/'));
            under.then(|| (point.len(), dev.to_owned()))
        })
        .max_by_key(|(len, _)| *len)
        .map(|(_, dev)| dev)
}

/// The btrfs id of the subvolume mounted at `/`, from the `subvolid=`
/// btrfs shows among its options in `/proc/self/mountinfo`
/// (`btrfs_show_options`, fs/btrfs/super.c). Every subvolume has its own,
/// so a root restored from a snapshot has a new one. `None` when it cannot
/// be read.
pub fn root_id<E: Exec>(m: &Machine<E>) -> Option<u64> {
    let text = std::fs::read_to_string(m.path("/proc/self/mountinfo")).ok()?;
    text.lines()
        .filter_map(|line| {
            let (left, right) = line.split_once(" - ")?;
            let point = left.split(' ').nth(4)?;
            (unescape(point) == "/").then_some(right)
        })
        .next_back()
        .and_then(|right| right.split(' ').nth(2))
        .and_then(|opts| {
            opts.split(',')
                .find_map(|o| o.strip_prefix("subvolid="))
                .and_then(|v| v.parse().ok())
        })
}

/// The layout as found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Layout {
    /// The block device holding the btrfs filesystem (e.g. `/dev/nvme0n1p2`).
    pub device: String,
}

/// The mount that is visible at `point` (the last one mounted there).
pub fn mounted_at<'a>(mounts: &'a [Mount], point: &str) -> Option<&'a Mount> {
    mounts.iter().rev().find(|m| m.mount_point == point)
}

/// Check the layout, and that every way this root boots names `@`, before
/// an update or a rollback starts; return the btrfs device.
///
/// # Errors
///
/// [`Error::Layout`] naming what is wrong and how to fix it.
pub fn check<E: Exec>(m: &Machine<E>) -> Result<Layout, Error> {
    let layout = check_to_finish(m)?;
    let (boots, entries_name_it) = unnamed_root_boots(m);
    if let Some(boot) = boots.first() {
        let fix = if boot != THIS_BOOT {
            "Add rootflags=subvol=@ to its kernel command line, then run the command again"
        } else if entries_name_it {
            "Simurvan's boot entries name it, so this boot was started some other way (an entry of your own, or a line edited in the boot menu): restart into Simurvan's own entry, then run the command again"
        } else {
            "Add rootflags=subvol=@ to the kernel command line of the boot loader that started it (with GRUB: GRUB_CMDLINE_LINUX in /etc/default/grub, then `grub-mkconfig -o /boot/grub/grub.cfg`), restart, then run the command again"
        };
        return Err(Error::Layout(format!(
            "{boot} starts the root without rootflags=subvol=@, so the kernel mounts btrfs's default subvolume; after a rollback (a new @) it would start the old root again. {fix}"
        )));
    }
    Ok(layout)
}

/// The layout as [`check`] proves it, without its check that every boot
/// names `@` (audit SY-17): for finishing an update or a rollback that was
/// cut off. That check is about where the *next* rollback leads; refusing to
/// finish work already begun would leave the system half changed, which is
/// worse, so recovery goes on and `simurvan doctor` (and the next update or
/// rollback) still name the boot to fix.
///
/// # Errors
///
/// [`Error::Layout`] naming what is wrong and how to fix it.
pub fn check_to_finish<E: Exec>(m: &Machine<E>) -> Result<Layout, Error> {
    let info_path = m.path("/proc/self/mountinfo");
    let text = std::fs::read_to_string(&info_path).map_err(crate::io_err(&info_path))?;
    let mounts = parse_mountinfo(&text);

    let root =
        mounted_at(&mounts, "/").ok_or_else(|| Error::Layout("nothing is mounted at /".into()))?;
    if root.fs_type != "btrfs" {
        return Err(Error::Layout(format!(
            "/ is {}, not btrfs: snapshots and rollback need a btrfs root (reinstall from the Simurvan ISO)",
            root.fs_type
        )));
    }
    if root.root != format!("/{ROOT_SUBVOL}") {
        return Err(Error::Layout(format!(
            "/ is the btrfs subvolume {:?}, expected /{ROOT_SUBVOL}",
            root.root
        )));
    }
    let snaps = mounted_at(&mounts, "/.snapshots").ok_or_else(|| {
        Error::Layout(format!(
            "/.snapshots is not mounted: it must be the subvolume {SNAPSHOTS_SUBVOL} (see `simurvan doctor`)"
        ))
    })?;
    if snaps.fs_type != "btrfs"
        || snaps.source != root.source
        || snaps.root != format!("/{SNAPSHOTS_SUBVOL}")
    {
        return Err(Error::Layout(format!(
            "/.snapshots is {:?} on {}, expected /{SNAPSHOTS_SUBVOL} on {}: snapshots inside @ would be lost by a rollback",
            snaps.root, snaps.source, root.source
        )));
    }
    if !m.path("/etc/snapper/configs/root").is_file() {
        return Err(Error::Layout(
            "snapper has no `root` config (/etc/snapper/configs/root)".into(),
        ));
    }
    let fstab = std::fs::read_to_string(m.path("/etc/fstab")).unwrap_or_default();
    if let Some(line) = fstab_subvolid_lines(&fstab).first() {
        return Err(Error::Layout(format!(
            "/etc/fstab mounts a btrfs subvolume by id ({line}); a restored @ gets a new id and would not mount. Remove `subvolid=…` and keep `subvol=`"
        )));
    }
    if let Some(entry) = pinned_boot_entries(m).first() {
        return Err(Error::Layout(format!(
            "the boot entry {entry} picks the root by subvolid=; a restored @ gets a new id and would not boot. Use rootflags=subvol=@"
        )));
    }
    Ok(Layout {
        device: root.source.clone(),
    })
}

/// How [`unnamed_root_boots`] names the boot that is running.
const THIS_BOOT: &str = "this boot (/proc/cmdline)";

/// Whether the kernel command line `cmdline` mounts the root subvolume
/// [`ROOT_SUBVOL`] by name: the last `subvol=` (btrfs keeps the last one
/// of its options) of its last `rootflags=` (the kernel keeps the last one
/// it is given, `init/do_mounts.c`) is `subvol=@` or `subvol=/@`.
pub fn names_root_subvolume(cmdline: &str) -> bool {
    cmdline
        .split_whitespace()
        .filter_map(|w| w.strip_prefix("rootflags="))
        .next_back()
        .and_then(|flags| {
            flags
                .split(',')
                .filter_map(|o| o.strip_prefix("subvol="))
                .next_back()
        })
        .is_some_and(|v| v.trim_start_matches('/') == ROOT_SUBVOL)
}

/// Every way this root boots that does not name [`ROOT_SUBVOL`] (audit
/// SY-17): Simurvan's Limine entries (another system's chainload is not
/// one), or, on a machine Simurvan's Limine config does not boot yet, the
/// systemd-boot entry it normally boots ([`crate::fallback::normal_entry`]);
/// and the running boot when its command line names a root. Such a boot
/// mounts btrfs's default subvolume: set to `@`'s id it shows `/` as `/@`,
/// but a rollback makes a new `@` with a new id, and the next boot starts
/// the old one (`@.broken-…`) without a word. The second value says
/// whether Simurvan's boot entries were found and each names `@`.
fn unnamed_root_boots<E: Exec>(m: &Machine<E>) -> (Vec<String>, bool) {
    let mut out = Vec::new();
    let mut found = false;
    if let Ok(config) = crate::limine::read_config(m) {
        found = !config.entries.is_empty();
        out.extend(
            config
                .entries
                .iter()
                .filter(|e| !names_root_subvolume(&e.cmdline))
                .map(|e| {
                    format!(
                        "the Limine entry {} (limine/limine.conf)",
                        config.title_of(e.own)
                    )
                }),
        );
    } else if let Some(e) = crate::fallback::normal_entry(m) {
        found = true;
        if !names_root_subvolume(&e.options.join(" ")) {
            out.push(format!("the boot entry {}", e.file));
        }
    }
    let running = std::fs::read_to_string(m.path("/proc/cmdline")).unwrap_or_default();
    if running.split_whitespace().any(|w| w.starts_with("root=")) && !names_root_subvolume(&running)
    {
        out.push(THIS_BOOT.to_owned());
    }
    let entries_name_it = found && out.iter().all(|b| b == THIS_BOOT);
    (out, entries_name_it)
}

/// Boot entries (systemd-boot's, or Limine's config) whose kernel
/// options pin a subvolume by id.
fn pinned_boot_entries<E: Exec>(m: &Machine<E>) -> Vec<String> {
    let dir = m.path("/boot/loader/entries");
    let mut out: Vec<String> = std::fs::read_dir(&dir)
        .map(|d| {
            d.filter_map(Result::ok)
                .filter(|e| {
                    std::fs::read_to_string(e.path()).is_ok_and(|t| {
                        t.lines().any(|l| {
                            l.trim_start().starts_with("options") && l.contains("subvolid=")
                        })
                    })
                })
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    // Limine's single config (ADR 0021), its options read the way
    // `limine::Config::parse` reads them: names are not case sensitive and
    // `kernel_cmdline` is another name for `cmdline`; comments and entry
    // titles hold no options (audit SYS-15).
    if std::fs::read_to_string(m.path("/boot/limine/limine.conf")).is_ok_and(|t| {
        t.lines()
            .map(str::trim)
            .filter(|l| !l.starts_with('#') && !l.starts_with('/'))
            .filter_map(|l| l.split_once(':'))
            .any(|(key, value)| {
                matches!(
                    key.trim().to_ascii_lowercase().as_str(),
                    "cmdline" | "kernel_cmdline"
                ) && value.contains("subvolid=")
            })
    }) {
        out.push("limine/limine.conf".to_owned());
    }
    out.sort();
    out
}

/// btrfs lines of an fstab that pin a subvolume by `subvolid=`.
pub fn fstab_subvolid_lines(fstab: &str) -> Vec<String> {
    fstab
        .lines()
        .map(str::trim)
        .filter(|l| !l.starts_with('#'))
        .filter(|l| {
            let f: Vec<&str> = l.split_whitespace().collect();
            f.len() >= 4 && f[2] == "btrfs" && f[3].split(',').any(|o| o.starts_with("subvolid="))
        })
        .map(str::to_owned)
        .collect()
}

/// Remove `subvolid=…` from the options of every btrfs line, keeping
/// everything else (comments, spacing of other lines) as it was.
pub fn strip_subvolid(fstab: &str) -> String {
    let mut out = String::with_capacity(fstab.len());
    for line in fstab.split_inclusive('\n') {
        let (body, nl) = line.strip_suffix('\n').map_or((line, ""), |b| (b, "\n"));
        let f: Vec<&str> = body.split_whitespace().collect();
        if !body.trim_start().starts_with('#') && f.len() >= 4 && f[2] == "btrfs" {
            let opts: Vec<&str> = f[3]
                .split(',')
                .filter(|o| !o.starts_with("subvolid="))
                .collect();
            let opts = if opts.is_empty() {
                "defaults".to_owned()
            } else {
                opts.join(",")
            };
            let mut fields: Vec<String> = f.iter().map(|s| (*s).to_owned()).collect();
            fields[3] = opts;
            out.push_str(&fields.join("\t"));
        } else {
            out.push_str(body);
        }
        out.push_str(nl);
    }
    out
}

#[cfg(test)]
pub(crate) mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::fake::Script;

    pub const MOUNTINFO: &str = "\
22 1 0:21 / /proc rw,nosuid - proc proc rw
36 1 0:30 /@ / rw,noatime shared:1 - btrfs /dev/vda2 rw,compress=zstd:3,subvol=/@
37 36 0:30 /@home /home rw,noatime shared:2 - btrfs /dev/vda2 rw,subvol=/@home
38 36 0:30 /@snapshots /.snapshots rw,noatime shared:3 - btrfs /dev/vda2 rw,subvol=/@snapshots
39 36 259:1 / /boot rw,relatime shared:4 - vfat /dev/vda1 rw
";

    pub const FSTAB: &str = "\
# /dev/vda2
UUID=abc\t/\tbtrfs\trw,noatime,compress=zstd:3,subvol=/@\t0 0
UUID=abc\t/.snapshots\tbtrfs\trw,noatime,subvol=/@snapshots\t0 0
UUID=boot\t/boot\tvfat\trw,relatime\t0 2
";

    /// A fake machine with the simurvan layout.
    pub fn good_root(t: &std::path::Path) {
        let w = |p: &str, s: &str| {
            let p = t.join(p);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(t)).is_ok());
            assert!(std::fs::write(p, s).is_ok());
        };
        w("proc/self/mountinfo", MOUNTINFO);
        w("etc/fstab", FSTAB);
        w("etc/snapper/configs/root", "SUBVOLUME=\"/\"\n");
    }

    fn machine(t: &std::path::Path) -> Machine<Script> {
        Machine {
            root: t.to_owned(),
            exec: Script::default(),
            arch: crate::Arch::X86_64,
        }
    }

    #[test]
    fn the_last_subvol_in_the_flags_is_the_one_btrfs_mounts() {
        // btrfs keeps the last `subvol=` of its options (audit RX-SY-15).
        assert!(!names_root_subvolume(
            "root=UUID=x rootflags=subvol=@,subvol=@x"
        ));
        assert!(names_root_subvolume(
            "root=UUID=x rootflags=subvol=@x,compress=zstd,subvol=/@"
        ));
        assert!(names_root_subvolume(
            "root=UUID=x rootflags=subvol=@,compress=zstd"
        ));
    }

    #[test]
    fn parses_mountinfo_with_escapes() {
        let m = parse_mountinfo(
            "40 36 0:30 /@data /mnt/my\\040disk rw - btrfs /dev/sda1 rw\nbroken line\n",
        );
        assert_eq!(m.len(), 1);
        assert_eq!(m[0].mount_point, "/mnt/my disk");
        assert_eq!(m[0].root, "/@data");
        assert_eq!(m[0].fs_type, "btrfs");
        assert_eq!(m[0].source, "/dev/sda1");
        let opt = parse_mountinfo("36 1 0:30 /@ / rw master:1 shared:2 - btrfs /dev/vda2 rw");
        assert_eq!(opt[0].source, "/dev/vda2");
    }

    /// Audit RV7R-1: the filesystem of a mount by its id, and of the mount
    /// holding a path, are read from mountinfo's own `major:minor`.
    #[test]
    fn finds_the_filesystem_of_a_mount_and_of_a_path() {
        assert_eq!(device_of_mount(MOUNTINFO, "39").as_deref(), Some("259:1"));
        assert_eq!(device_of_mount(MOUNTINFO, "36").as_deref(), Some("0:30"));
        assert_eq!(device_of_mount(MOUNTINFO, "3"), None);
        assert_eq!(device_of_mount("", "36"), None);
        let text = format!(
            "{MOUNTINFO}40 36 0:44 / /var/lib/pac rw - tmpfs tmpfs rw\n\
             41 36 0:45 / /var/lib/my\\040pacman rw - tmpfs tmpfs rw\n\
             42 36 0:46 / /var/lib/pacman rw - tmpfs tmpfs rw\n\
             43 36 0:47 / /var/lib/pacman rw - tmpfs tmpfs rw\n"
        );
        // Whole components only: `/var/lib/pac` holds no `/var/lib/pacman`.
        assert_eq!(
            device_holding(MOUNTINFO, "/var/lib/pacman/db.lck").as_deref(),
            Some("0:30")
        );
        assert_eq!(
            device_holding(&text, "/var/lib/pacman/db.lck").as_deref(),
            Some("0:47")
        );
        assert_eq!(
            device_holding(&text, "/var/lib/my pacman/db.lck").as_deref(),
            Some("0:45")
        );
        assert_eq!(device_holding(&text, "/boot").as_deref(), Some("259:1"));
        assert_eq!(device_holding("", "/var/lib/pacman/db.lck"), None);
    }

    #[test]
    fn the_root_id_is_the_subvolid_of_the_last_mount_at_root() {
        let t = tempfile::tempdir().expect("temp dir");
        good_root(t.path());
        // No subvolid= among the options: not known.
        assert_eq!(root_id(&machine(t.path())), None);
        let text = format!(
            "{}40 36 0:30 /@ / rw shared:9 - btrfs /dev/vda2 rw,subvolid=300,subvol=/@\n",
            MOUNTINFO.replace("subvol=/@\n", "subvolid=256,subvol=/@\n")
        );
        assert!(std::fs::write(t.path().join("proc/self/mountinfo"), text).is_ok());
        assert_eq!(root_id(&machine(t.path())), Some(300));
    }

    #[test]
    fn accepts_the_simurvan_layout() {
        let t = tempfile::tempdir().expect("temp dir");
        good_root(t.path());
        assert_eq!(
            check(&machine(t.path())).ok(),
            Some(Layout {
                device: "/dev/vda2".into()
            })
        );
    }

    #[test]
    fn refuses_snapshots_inside_root() {
        let t = tempfile::tempdir().expect("temp dir");
        good_root(t.path());
        // snapper's default: .snapshots nested in @, not mounted separately.
        let text = MOUNTINFO.replace(
            "38 36 0:30 /@snapshots /.snapshots rw,noatime shared:3 - btrfs /dev/vda2 rw,subvol=/@snapshots\n",
            "",
        );
        assert!(std::fs::write(t.path().join("proc/self/mountinfo"), text).is_ok());
        assert!(
            matches!(check(&machine(t.path())), Err(Error::Layout(e)) if e.contains("/.snapshots is not mounted"))
        );
    }

    #[test]
    fn refuses_other_roots_and_subvolid() {
        let t = tempfile::tempdir().expect("temp dir");
        good_root(t.path());
        let ext4 = "36 1 8:2 / / rw - ext4 /dev/sda2 rw\n";
        assert!(std::fs::write(t.path().join("proc/self/mountinfo"), ext4).is_ok());
        assert!(
            matches!(check(&machine(t.path())), Err(Error::Layout(e)) if e.contains("not btrfs"))
        );

        good_root(t.path());
        let entries = t.path().join("boot/loader/entries");
        assert!(std::fs::create_dir_all(&entries).is_ok());
        assert!(
            std::fs::write(
                entries.join("arch.conf"),
                "options root=PARTUUID=x rw rootflags=subvolid=256\n"
            )
            .is_ok()
        );
        assert!(
            matches!(check(&machine(t.path())), Err(Error::Layout(e)) if e.contains("arch.conf"))
        );
        assert!(
            std::fs::write(
                entries.join("arch.conf"),
                "options root=PARTUUID=x rw rootflags=subvol=@\n"
            )
            .is_ok()
        );
        assert!(check(&machine(t.path())).is_ok());

        // Limine's config (ADR 0021) is read the same way.
        assert!(std::fs::remove_dir_all(&entries).is_ok());
        let limine = t.path().join("boot/limine");
        assert!(std::fs::create_dir_all(&limine).is_ok());
        let conf =
            "/simurvan\n    protocol: linux\n    cmdline: root=UUID=x rw rootflags=subvolid=256\n";
        assert!(std::fs::write(limine.join("limine.conf"), conf).is_ok());
        assert!(
            matches!(check(&machine(t.path())), Err(Error::Layout(e)) if e.contains("limine/limine.conf"))
        );
        assert!(
            std::fs::write(
                limine.join("limine.conf"),
                conf.replace("subvolid=256", "subvol=@")
            )
            .is_ok()
        );
        assert!(check(&machine(t.path())).is_ok());

        let pinned = FSTAB.replace("subvol=/@\t", "subvolid=256,subvol=/@\t");
        assert!(std::fs::write(t.path().join("etc/fstab"), pinned).is_ok());
        assert!(
            matches!(check(&machine(t.path())), Err(Error::Layout(e)) if e.contains("subvolid"))
        );
    }

    #[test]
    fn refuses_subvolid_in_every_spelling_of_limines_cmdline() {
        // Limine's option names are not case sensitive and `kernel_cmdline`
        // is another name for `cmdline` (`limine::Config::parse` reads them
        // so): each spelling pins root by id all the same (audit SYS-15).
        let t = tempfile::tempdir().expect("temp dir");
        good_root(t.path());
        let limine = t.path().join("boot/limine");
        assert!(std::fs::create_dir_all(&limine).is_ok());
        for key in [
            "cmdline",
            "CMDLINE",
            "kernel_cmdline",
            "KERNEL_CMDLINE",
            "Kernel_Cmdline",
        ] {
            let conf = format!(
                "/simurvan\n    protocol: linux\n    {key}: root=UUID=x rw rootflags=subvolid=256\n"
            );
            assert!(std::fs::write(limine.join("limine.conf"), conf).is_ok());
            let got = check(&machine(t.path()));
            assert!(
                matches!(&got, Err(Error::Layout(e)) if e.contains("limine/limine.conf")),
                "{key}: {got:?}"
            );
        }
        // A line Limine skips (a comment) or an entry title pins nothing.
        let conf = "# cmdline: rootflags=subvolid=256\n/cmdline: subvolid=256\n    protocol: linux\n    KERNEL_CMDLINE: root=UUID=x rw rootflags=subvol=@\n";
        assert!(std::fs::write(limine.join("limine.conf"), conf).is_ok());
        assert!(check(&machine(t.path())).is_ok());
    }

    /// Audit SY-17: a boot that does not name `@` mounts btrfs's default
    /// subvolume; set to `@`'s id it passes the running-root check, and a
    /// rollback then boots the old root. Every boot path must name it.
    #[test]
    fn refuses_a_boot_that_does_not_name_the_root_subvolume() {
        let t = tempfile::tempdir().expect("temp dir");
        good_root(t.path());
        assert!(
            check(&machine(t.path())).is_ok(),
            "nothing to read: as before"
        );
        let entries = t.path().join("boot/loader/entries");
        assert!(std::fs::create_dir_all(&entries).is_ok());
        let entry = entries.join("arch.conf");
        let with = |options: &str| {
            assert!(
                std::fs::write(
                    &entry,
                    format!("title Arch\nlinux /vmlinuz-linux\noptions {options}\n")
                )
                .is_ok()
            );
            check(&machine(t.path()))
        };
        let got = with("root=UUID=x rw quiet");
        assert!(
            matches!(&got, Err(Error::Layout(e)) if e.contains("arch.conf") && e.contains("rootflags=subvol=@")),
            "{got:?}"
        );
        assert!(with("root=UUID=x rw rootflags=compress=zstd subvol=@").is_err());
        assert!(with("root=UUID=x rw rootflags=subvol=@,compress=zstd quiet").is_ok());
        assert!(with("root=UUID=x rw rootflags=compress=zstd,subvol=/@").is_ok());
        assert!(with("root=UUID=x rw rootflags=subvol=@data").is_err());
        // The kernel keeps the last rootflags= it is given.
        assert!(with("root=UUID=x rootflags=subvol=@ rootflags=compress=zstd").is_err());
        // Options over several lines are one command line.
        assert!(
            std::fs::write(
                &entry,
                "title Arch\nlinux /vmlinuz-linux\noptions root=UUID=x rw\noptions rootflags=subvol=@ quiet\n"
            )
            .is_ok()
        );
        assert!(check(&machine(t.path())).is_ok());
        // Another system's entry beside it is not this root's to judge.
        assert!(
            std::fs::write(
                entries.join("other.conf"),
                "title Other\nlinux /other/vmlinuz\noptions root=UUID=y rw\n"
            )
            .is_ok()
        );
        assert!(
            std::fs::write(
                t.path().join("boot/loader/loader.conf"),
                "default arch.conf\n"
            )
            .is_ok()
        );
        assert!(check(&machine(t.path())).is_ok());
        assert!(std::fs::remove_dir_all(&entries).is_ok());

        // Simurvan's Limine entries, each.
        let limine = t.path().join("boot/limine");
        assert!(std::fs::create_dir_all(&limine).is_ok());
        let conf = "timeout: 3\n\n/simurvan\n    protocol: linux\n    path: boot():/vmlinuz-linux\n    module_path: boot():/initramfs-linux.img\n    cmdline: root=UUID=x rw\n";
        assert!(std::fs::write(limine.join("limine.conf"), conf).is_ok());
        let got = check(&machine(t.path()));
        assert!(
            matches!(&got, Err(Error::Layout(e)) if e.contains("Limine entry simurvan")),
            "{got:?}"
        );
        let conf = conf.replace("rw\n", "rw rootflags=subvol=@\n");
        assert!(std::fs::write(limine.join("limine.conf"), conf).is_ok());
        assert!(check(&machine(t.path())).is_ok());

        // This boot, when the kernel says how it was started.
        let cmdline = t.path().join("proc/cmdline");
        assert!(std::fs::write(&cmdline, "root=UUID=x rw quiet\n").is_ok());
        let got = check(&machine(t.path()));
        assert!(
            matches!(&got, Err(Error::Layout(e)) if e.contains("this boot") && e.contains("restart")),
            "{got:?}"
        );
        assert!(std::fs::write(&cmdline, "root=UUID=x rw rootflags=subvol=@\n").is_ok());
        assert!(check(&machine(t.path())).is_ok());
    }

    /// Audit SY-17 review: the refusal names the fix for the way the
    /// machine boots, and never stops the finishing of an update or a
    /// rollback that was cut off (that would leave the system half
    /// changed); doctor and the next update still name the boot.
    #[test]
    fn a_boot_that_does_not_name_the_root_is_told_its_fix_and_does_not_stop_a_recovery() {
        let t = tempfile::tempdir().expect("temp dir");
        good_root(t.path());
        let cmdline = t.path().join("proc/cmdline");
        assert!(std::fs::create_dir_all(t.path().join("proc")).is_ok());
        assert!(std::fs::write(&cmdline, "root=UUID=x rw quiet\n").is_ok());
        // No Simurvan boot entry to read (another boot loader started it).
        let got = check(&machine(t.path()));
        assert!(
            matches!(&got, Err(Error::Layout(e)) if e.contains("this boot") && e.contains("GRUB_CMDLINE_LINUX") && !e.contains("restart into")),
            "{got:?}"
        );
        assert!(check_to_finish(&machine(t.path())).is_ok());

        // Simurvan's entries name @: this boot was started another way.
        let limine = t.path().join("boot/limine");
        assert!(std::fs::create_dir_all(&limine).is_ok());
        let named = "timeout: 0\n\n/simurvan\n    protocol: linux\n    path: boot():/vmlinuz-linux\n    module_path: boot():/initramfs-linux.img\n    cmdline: root=UUID=x rw rootflags=subvol=@\n";
        assert!(std::fs::write(limine.join("limine.conf"), named).is_ok());
        let got = check(&machine(t.path()));
        assert!(
            matches!(&got, Err(Error::Layout(e)) if e.contains("restart into Simurvan's own entry")),
            "{got:?}"
        );

        // Simurvan's own entry does not name it: that entry is the fix.
        let unnamed = named.replace(" rootflags=subvol=@", "");
        assert!(std::fs::write(limine.join("limine.conf"), unnamed).is_ok());
        let got = check(&machine(t.path()));
        assert!(
            matches!(&got, Err(Error::Layout(e)) if e.contains("Limine entry simurvan") && e.contains("Add rootflags=subvol=@ to its kernel command line")),
            "{got:?}"
        );
        assert!(check_to_finish(&machine(t.path())).is_ok());

        // The layout itself is still proved when finishing.
        assert!(std::fs::remove_dir_all(t.path().join("etc/snapper")).is_ok());
        assert!(matches!(
            check_to_finish(&machine(t.path())),
            Err(Error::Layout(_))
        ));
    }

    #[test]
    fn strips_only_subvolid_on_btrfs_lines() {
        let input = "# keep subvolid=1 in comments\nUUID=a / btrfs rw,subvolid=256,subvol=/@ 0 0\nUUID=b /boot vfat rw,subvolid=9 0 2\nUUID=a /x btrfs subvolid=5 0 0";
        let out = strip_subvolid(input);
        assert_eq!(
            out,
            "# keep subvolid=1 in comments\nUUID=a\t/\tbtrfs\trw,subvol=/@\t0\t0\nUUID=b /boot vfat rw,subvolid=9 0 2\nUUID=a\t/x\tbtrfs\tdefaults\t0\t0"
        );
        assert_eq!(fstab_subvolid_lines(&out), Vec::<String>::new());
        assert_eq!(fstab_subvolid_lines(input).len(), 2);
    }
}
