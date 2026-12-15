//! The boot loader (ADR 0021): Limine's config, its fallback slots, its EFI
//! binaries and the Boot Loader Interface default, as `simurvan update` and
//! the next boot rely on them. A machine still on systemd-boot (ADR 0010)
//! is reported as such.

#[cfg(test)]
use crate::Status;
use crate::{CheckResult, Host};
use sha2::{Digest, Sha256};
use simurvan_system::limine;

const NAME: &str = "boot";

fn digest(p: &std::path::Path) -> Option<Vec<u8>> {
    std::fs::read(p).ok().map(|b| Sha256::digest(&b).to_vec())
}

/// The four parts of Limine's state (installed and pinned, configured,
/// registered, running), each judged on its own evidence. Returns what to
/// say about this boot's loader when it is Limine.
fn loader_checks<E: simurvan_system::Exec>(
    m: &simurvan_system::Machine<E>,
    problems: &mut Vec<String>,
    notes: &mut Vec<String>,
    hint: &mut Option<String>,
) -> String {
    let st = limine::state(m);
    match (&st.installed, limine::pinned_limine(m)) {
        (None, _) => problems.push("the limine package is not installed".to_owned()),
        (Some(i), Some(p)) if *i != p => problems.push(format!(
            "limine {i} is installed, but the snapshot pins {p} (the version its boot tests proved)"
        )),
        _ => {}
    }
    match st.registered {
        Some(true) => {}
        Some(false) => notes.push(format!(
            "no firmware boot entry in BootOrder starts /{}; the firmware falls back to /{}",
            limine::limine_primary(m.arch),
            limine::limine_removable(m.arch)
        )),
        None => notes.push("the firmware's boot entries cannot be read".to_owned()),
    }
    // What the EFI partition says, whichever loader started this boot.
    let trial = m.path(limine::ESP).join(limine::TRIAL);
    if std::fs::read_to_string(&trial).is_ok_and(|t| t.lines().any(|l| l == limine::ONESHOT_LOST)) {
        notes.push(
            "the new kernel's trial could not be set as the next boot's one-shot (LoaderEntryOneShot) after a boot that did not offer it; the boot check sets it again on the next boot".to_owned(),
        );
    }
    // Run inside the system from elsewhere (the ISO's repair, through
    // arch-chroot): the loader that started this boot is the other
    // system's, so it says nothing about this one.
    if in_chroot(m) {
        notes.push(
            "run from outside the system (a chroot, such as the ISO's repair): this boot's loader is not checked".to_owned(),
        );
        return String::new();
    }
    // The firmware started /EFI/BOOT, whose Limine reads the removable
    // path's known-good config (ADR 0059): it booted, but not the way it
    // should, and a waiting trial was not offered (and is not judged).
    // Any other boot that is not proved to have offered a waiting trial is
    // no verdict on it either (ADR 0059 decision 9): say why it waits.
    match limine::trial_on_offer(m) {
        Ok(limine::Offer::KnownGoodOnly) => {
            let waiting = if trial.exists() {
                ", so the new kernel waiting for its trial was not offered and is not judged; it keeps waiting, and the previous kernel keeps booting, until a boot through the firmware entry"
            } else {
                ""
            };
            let fix = firmware_entry_fix(m);
            notes.push(format!(
                "this boot came through the removable path (/{}): the firmware lost or ignored its Simurvan boot entry and started the known-good config{waiting}; a restart alone does not change that while the firmware keeps starting /EFI/BOOT",
                limine::KNOWN_GOOD_CONFIG
            ));
            *hint = Some(format!("fix the firmware entry: {fix}"));
        }
        Ok(limine::Offer::Offered) => {}
        Ok(why) => {
            if trial.exists() {
                let waits = format!(
                    "the new kernel waiting for its trial was not offered by this boot and is not judged ({}); it keeps waiting for a boot through Simurvan's Limine",
                    why.why_not()
                );
                // Another loader, or no UEFI, is a problem of its own below,
                // and a failing check shows only its problems: say it there.
                if matches!(why, limine::Offer::OtherLoader(_) | limine::Offer::NotUefi) {
                    problems.push(waits);
                } else {
                    notes.push(waits);
                }
            }
        }
        Err(e) => notes.push(format!(
            "which entries this boot's menu offered cannot be told: {e}"
        )),
    }
    match &st.running {
        limine::Loader::Limine(v) => format!("this boot came through Limine {v}"),
        limine::Loader::Other(o) => {
            problems.push(format!(
                "this boot came through {o}, not Limine: the update's fallback kernels and trial boots only work through Limine"
            ));
            String::new()
        }
        limine::Loader::NotUefi => {
            problems.push(
                "this boot did not come through UEFI firmware; Simurvan's Limine setup is UEFI only".to_owned(),
            );
            String::new()
        }
        limine::Loader::Unknown => {
            notes.push(
                "which loader started this boot is unknown (no LoaderInfo variable)".to_owned(),
            );
            String::new()
        }
    }
}

/// Whether this runs in a chroot: its `/` is not the root of process 1.
fn in_chroot<E: simurvan_system::Exec>(m: &simurvan_system::Machine<E>) -> bool {
    use std::os::unix::fs::MetadataExt;
    match (
        std::fs::metadata(m.path("/")),
        std::fs::metadata(m.path("/proc/1/root/")),
    ) {
        (Ok(a), Ok(b)) => (a.dev(), a.ino()) != (b.dev(), b.ino()),
        _ => false,
    }
}

/// What makes the firmware start Simurvan's Limine again after a boot
/// through the removable path, as a command when the firmware's entries
/// can be read. A restart alone changes nothing while the firmware keeps
/// starting `/EFI/BOOT`, and no Simurvan command makes the entry on a
/// machine already on Limine (`simurvan boot migrate` refuses there), so
/// the way is efibootmgr or the firmware setup (ADR 0059 decision 10).
fn firmware_entry_fix<E: simurvan_system::Exec>(m: &simurvan_system::Machine<E>) -> String {
    let Some(entries) = limine::firmware_entries(m) else {
        return "the firmware's boot entries cannot be read here: put the Simurvan entry first in the firmware setup's boot order, then restart".to_owned();
    };
    let order = limine::boot_order(m).unwrap_or_default();
    match limine::simurvan_entry(m.arch, &entries) {
        Some(e) if order.first() == Some(&e.number) => format!(
            "its entry Boot{:04X} (\"{}\") is already first in BootOrder, so this firmware does not use its own boot entries (or that entry does not point at this EFI partition); pick \"{}\" in the firmware's boot menu (the key at power-on, often F8, F11, F12 or Esc), or update the firmware; until then the new kernel waits and the previous one keeps booting",
            e.number, e.description, e.description
        ),
        Some(e) => {
            let new_order: Vec<String> = std::iter::once(e.number)
                .chain(order.iter().copied().filter(|n| *n != e.number))
                .map(|n| format!("{n:04X}"))
                .collect();
            format!(
                "put its entry first: sudo efibootmgr --bootorder {} (or move \"{}\" first in the firmware setup), then restart",
                new_order.join(","),
                e.description
            )
        }
        None => {
            let source = std::fs::read_to_string(m.path("/proc/self/mountinfo"))
                .ok()
                .and_then(|t| {
                    let mounts = simurvan_system::layout::parse_mountinfo(&t);
                    simurvan_system::layout::mounted_at(&mounts, limine::ESP)
                        .map(|mt| mt.source.clone())
                })
                .unwrap_or_else(|| "the EFI partition".to_owned());
            format!(
                "the firmware has no entry for /{} any more: make one with sudo efibootmgr --create --disk <the disk of {source}> --part <its partition number> --loader '{}' --label Simurvan --unicode (it goes first in BootOrder), then restart",
                limine::limine_primary(m.arch),
                limine::limine_loader_path(m.arch)
            )
        }
    }
}

/// When the system's fstab mounts the EFI partition at `/boot` but nothing
/// is mounted there now: why, for a failure. `None` otherwise, including
/// when the mounts cannot be read.
fn esp_unmounted(host: &Host) -> Option<String> {
    let listed = host.read("/etc/fstab")?.lines().any(|l| {
        let l = l.trim();
        !l.starts_with('#') && l.split_whitespace().nth(1) == Some(limine::ESP)
    });
    let mounts = simurvan_system::layout::parse_mountinfo(&host.read("/proc/self/mountinfo")?);
    (listed && simurvan_system::layout::mounted_at(&mounts, limine::ESP).is_none()).then(|| {
        format!(
            "fstab mounts the EFI partition at {}, but nothing is mounted there",
            limine::ESP
        )
    })
}

/// The EFI partition's mount: FAT, writable (the kernel remounts FAT
/// read-only after an error, and the update then cannot write a slot).
fn esp_mount_checks(host: &Host, problems: &mut Vec<String>, notes: &mut Vec<String>) {
    let Some(text) = host.read("/proc/self/mountinfo") else {
        notes.push(format!("the mount of {} cannot be read", limine::ESP));
        return;
    };
    let mounts = simurvan_system::layout::parse_mountinfo(&text);
    match simurvan_system::layout::mounted_at(&mounts, limine::ESP) {
        None => problems.push(format!(
            "nothing is mounted at {}: the config there is not the EFI partition's",
            limine::ESP
        )),
        Some(mt) if mt.fs_type != "vfat" => problems.push(format!(
            "{} is {}, not the FAT EFI partition",
            limine::ESP,
            mt.fs_type
        )),
        Some(mt) if mt.options.split(',').any(|o| o == "ro") => problems.push(format!(
            "{} is mounted read-only (after a FAT error the kernel does that): run sudo fsck.fat -a {}",
            limine::ESP,
            mt.source
        )),
        Some(_) => {}
    }
}

/// `avail` bytes free on the EFI partition against the `need` of the next
/// update's slot copy, with the headroom the update itself keeps.
fn space_problem(avail: u64, need: u64) -> Option<String> {
    let want = need + limine::ARM_HEADROOM;
    (avail < want).then(|| {
        format!(
            "{} has {} MiB free; the next update needs about {} MiB for the previous kernel's copy, so it would refuse",
            limine::ESP,
            avail >> 20,
            want.div_ceil(1 << 20)
        )
    })
}

/// What the next update may write on the EFI partition after its slot copy
/// (ADR 0035): a new kernel and both its images, each beside the old one
/// until it replaces it. The current files stand in for the new ones; a
/// fallback image not built yet counts at its budget, the most the update's
/// `fallback` fact builds.
fn update_writes(esp: &std::path::Path, files: &limine::KernelFiles) -> u64 {
    let size = |name: &str| std::fs::metadata(esp.join(name)).map_or(0, |md| md.len());
    let fallback = files
        .fallback_initramfs
        .as_deref()
        .map(size)
        .filter(|len| *len > 0)
        .unwrap_or(simurvan_system::state::FALLBACK_BUDGET);
    size(&files.kernel) + size(&files.initramfs) + fallback
}

/// `avail` bytes free against the slot copy (`slot`), the headroom, and
/// what a kernel upgrade writes (`writes`, [`update_writes`]): the forecast
/// of an update that would start but could run out of room half way, which
/// it then undoes.
fn forecast_problem(avail: u64, slot: u64, writes: u64) -> Option<String> {
    let want = slot + limine::ARM_HEADROOM + writes;
    (avail < want).then(|| {
        format!(
            "{} has {} MiB free; a kernel upgrade needs about {} MiB (the previous kernel's copy, then a new kernel and its two images beside the old ones), so it could run out of room and be undone",
            limine::ESP,
            avail >> 20,
            want.div_ceil(1 << 20)
        )
    })
}

/// Free bytes on the file system holding `abs` on the running machine.
fn free_bytes(abs: &str) -> Option<u64> {
    use simurvan_system::Exec as _;
    let out = simurvan_system::Bounded(crate::HELPER_LIMIT)
        .output("df", &["-B1", "--output=avail", abs])
        .ok()?;
    out.lines().find_map(|l| l.trim().parse().ok())
}

/// Room on the EFI partition of the running machine: for the next
/// update's slot copy (a refusal when it lacks), and for a kernel upgrade
/// after it (the forecast, a note).
fn space_checks<E: simurvan_system::Exec>(
    m: &simurvan_system::Machine<E>,
    c: &limine::Config,
    problems: &mut Vec<String>,
    notes: &mut Vec<String>,
) {
    let esp = m.path(limine::ESP);
    match (limine::current_files(c), free_bytes(limine::ESP)) {
        (Ok(files), Some(avail)) => {
            let (spare, _) = limine::spare_slot(&limine::EfiVars::of(m));
            if let Ok(need) = limine::slot_need(&esp, spare, &esp, &files) {
                if let Some(p) = space_problem(avail, need) {
                    problems.push(p);
                } else if let Some(p) = forecast_problem(avail, need, update_writes(&esp, &files)) {
                    notes.push(p);
                }
            }
        }
        (_, None) => notes.push(format!("the free space on {} cannot be read", limine::ESP)),
        (Err(_), _) => {}
    }
}

/// The result from what the checks found.
fn verdict(
    esp: &std::path::Path,
    problems: &[String],
    notes: &[String],
    hint: Option<&str>,
    running: &str,
    no_fallback: bool,
) -> CheckResult {
    // The way back from a kernel that failed, or from a fallback slot that
    // is damaged: the system from before the update that brought it.
    const BACK: &str = "undo the update that brought it: sudo simurvan rollback --list";
    if esp.join(limine::TRIAL_FAILED).exists() {
        let why = std::fs::read_to_string(esp.join(limine::TRIAL_FAILED)).unwrap_or_default();
        let why = why.lines().next().unwrap_or_default().trim();
        // A trial that came up but failed the health check (audit SYS-03)
        // did boot; saying it did not would send the user the wrong way.
        let what = if why.contains(limine::UNHEALTHY) {
            "the last new kernel booted, but its system failed the health check"
        } else {
            "the last new kernel did not boot"
        };
        // What else is wrong is said too: a failed trial never hides a
        // damaged fallback slot behind "the previous kernel is the default"
        // (audit SYS-12).
        let also = if problems.is_empty() {
            String::new()
        } else {
            format!("; also: {}", problems.join("; "))
        };
        return crate::fail(
            NAME,
            format!("{what} ({why}); the previous kernel is the default{also}"),
            BACK,
        );
    }
    if problems.is_empty() && !notes.is_empty() {
        return crate::warn(
            NAME,
            format!("Limine is in order, but {}", notes.join("; ")),
            hint.unwrap_or(
                "updates still work; this is what doctor could not confirm, or what the firmware lacks",
            ),
        );
    }
    if problems.is_empty() {
        let state = if esp.join(limine::LIMINE_PENDING).exists() {
            "a new Limine waits for a boot through it before /EFI/BOOT gets it"
        } else if esp.join(limine::TRIAL).exists() {
            "a new kernel waits for its trial boot"
        } else if esp.join(limine::ARMED).exists() {
            "an update has the previous kernel armed"
        } else {
            "the current kernel is the default"
        };
        crate::pass(
            NAME,
            format!(
                "Limine: config, both fallback slots, EFI binaries and firmware entry in order; {state}; {running}"
            ),
        )
    } else {
        crate::fail(
            NAME,
            problems.join("; "),
            if no_fallback {
                BACK
            } else {
                "do not update until this is fixed (the previous kernel may have nothing to fall back to); ask for help with this output"
            },
        )
    }
}

/// A machine still on systemd-boot (ADR 0010), and how a move to Limine
/// went when one was tried (ADR 0021, amendment of 2026-12-01).
fn on_systemd_boot<E: simurvan_system::Exec>(m: &simurvan_system::Machine<E>) -> CheckResult {
    if let Some(mk) = simurvan_system::migrate::marker(m)
        && mk.state == simurvan_system::migrate::State::Failed
    {
        return crate::warn(
            NAME,
            format!("systemd-boot; the move to Limine was undone: {}", mk.reason),
            "nothing is lost (systemd-boot boots as before); `sudo simurvan boot migrate` tries again",
        );
    }
    crate::pass(
        NAME,
        "systemd-boot with the update fallback of ADR 0010 (`sudo simurvan boot migrate` moves it to Limine)",
    )
}

/// `Ok` when Limine's config is on the EFI partition; otherwise the
/// check's result: not checked (only root can read the partition), the
/// partition unreadable or not mounted, systemd-boot, or no Limine.
fn limine_config(
    host: &Host,
    m: &simurvan_system::Machine<simurvan_system::Bounded>,
) -> Result<(), CheckResult> {
    let present = match limine::config_present(m) {
        Ok(p) => p,
        Err(e) if e.kind() == std::io::ErrorKind::PermissionDenied => {
            return Err(crate::warn(
                NAME,
                format!(
                    "not checked: only root can read the EFI partition at {}",
                    limine::ESP
                ),
                "sudo simurvan doctor checks the boot loader, its fallback kernels and the last trial boot",
            ));
        }
        Err(e) => {
            return Err(crate::fail(
                NAME,
                format!("{}/{} cannot be read: {e}", limine::ESP, limine::CONFIG),
                "check the EFI partition (sudo fsck.fat -n on its device); do not update before",
            ));
        }
    };
    if present {
        return Ok(());
    }
    if let Some(why) = esp_unmounted(host) {
        return Err(crate::fail(
            NAME,
            why,
            "mount it (sudo mount /boot) and run simurvan doctor again; do not update before",
        ));
    }
    if host.path(limine::ESP).join("loader/entries").is_dir() {
        return Err(on_systemd_boot(m));
    }
    Err(crate::warn(
        NAME,
        format!("no Limine config at {}/{}", limine::ESP, limine::CONFIG),
        "install Simurvan from its ISO (it installs Limine)",
    ))
}

pub fn check(host: &Host) -> CheckResult {
    let m = host.machine();
    if let Err(not_limine) = limine_config(host, &m) {
        return not_limine;
    }
    let esp = host.path(limine::ESP);
    if simurvan_system::migrate::pending(&m) {
        return crate::warn(
            NAME,
            "a move from systemd-boot to Limine waits for its trial boot",
            "restart: the next boot goes through Limine once, and the boot check makes it permanent or undoes it",
        );
    }
    let mut problems = Vec::new();
    let mut notes = Vec::new();
    let mut hint = None;
    let running = loader_checks(&m, &mut problems, &mut notes, &mut hint);
    esp_mount_checks(host, &mut problems, &mut notes);
    let config = match limine::read_config(&m) {
        Ok(c) => {
            problems.extend(c.problems(&esp));
            for o in [
                limine::Own::Current,
                limine::Own::PreviousA,
                limine::Own::PreviousB,
                limine::Own::Trial,
            ] {
                if c.entry(o).is_none() {
                    problems.push(format!("the config has no `{o}` entry"));
                }
            }
            Some(c)
        }
        Err(e) => {
            problems.push(e.to_string());
            None
        }
    };
    for slot in [limine::SLOT_A, limine::SLOT_B] {
        if let Err(e) = limine::slot_ok(&esp, slot) {
            problems.push(e);
        }
    }
    if let Some(c) = &config
        && host.root == std::path::Path::new("/")
    {
        space_checks(&m, c, &mut problems, &mut notes);
    }
    // The machine's own Limine binary: the package's and both copies on the
    // EFI partition carry its architecture's name (audit RC-11).
    let shipped = digest(&host.path(&limine::limine_shipped(m.arch)));
    let (primary, removable) = (
        limine::limine_primary(m.arch),
        limine::limine_removable(m.arch),
    );
    for bin in [&primary, &removable] {
        match digest(&esp.join(bin)) {
            None => problems.push(format!("{}/{bin} is missing", limine::ESP)),
            Some(d) if shipped.as_ref().is_some_and(|s| *s != d) && *bin == primary => {
                problems.push(format!(
                    "{}/{bin} differs from the installed limine package's",
                    limine::ESP
                ));
            }
            Some(_) => {}
        }
    }
    let vars = limine::EfiVars {
        dir: host.path(limine::EFIVARS),
    };
    if let (Some(d), Some(c)) = (vars.get("LoaderEntryDefault"), &config)
        && c.entry_by_id(&d).is_none()
    {
        // Limine finds an entry only by its identifier in the config's own
        // layout (ADR 0178): one written for the other boots the first entry.
        let other = limine::Own::from_id(&d).map_or_else(String::new, |o| {
            format!(" (it is the `{o}` entry's identifier in the config's other layout, so Limine starts the first entry instead)")
        });
        problems.push(format!(
            "LoaderEntryDefault names `{d}`, which the config does not have{other}"
        ));
    }
    // The default slot is the kernel this machine falls back to; when it is
    // not whole there is none, and updates refuse to start (audit SYS-12).
    let no_fallback = limine::default_slot(&esp, &vars).is_err();
    if no_fallback && let Some(d) = vars.get("LoaderEntryDefault") {
        problems.push(format!(
            "LoaderEntryDefault boots `{d}`, the fallback kernel, but its slot is not whole: this machine has no kernel known to boot to fall back on, and updates do not start"
        ));
    }
    verdict(
        &esp,
        &problems,
        &notes,
        hint.as_deref(),
        &running,
        no_fallback,
    )
}

/// The admin's own part of Limine's menu (ADR 0131): what of it does not
/// do what it says, each with what to do. A warning, never a failure: an
/// update keeps it and goes on.
pub fn admin_check(host: &Host) -> CheckResult {
    const ID: &str = "boot-menu";
    let m = host.machine();
    if !limine::config_present(&m).unwrap_or(false) {
        return crate::pass(ID, "no Limine menu here to check");
    }
    let said = simurvan_system::boot_admin::problems(&m);
    if said.is_empty() {
        let own = limine::read_config(&m)
            .map(|c| {
                (
                    c.admin.options().len(),
                    c.admin
                        .entries
                        .iter()
                        .filter(|l| l.trim_start().starts_with('/'))
                        .count(),
                )
            })
            .unwrap_or_default();
        return crate::pass(
            ID,
            format!(
                "{} option(s) and {} menu entry(ies) of your own, kept in {}",
                own.0,
                own.1,
                simurvan_system::boot_admin::DROP_IN
            ),
        );
    }
    crate::warn(
        ID,
        said.join("; "),
        format!(
            "your boot options and entries go in {}/*.conf; `sudo simurvan boot reset <option>` gives one back to Simurvan",
            simurvan_system::boot_admin::DROP_IN
        ),
    )
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use std::path::Path;

    fn host(t: &Path) -> Host {
        arch_host(t, simurvan_system::Arch::X86_64)
    }
    /// A root that plays a machine of `arch`.
    fn arch_host(t: &Path, arch: simurvan_system::Arch) -> Host {
        Host {
            root: t.to_owned(),
            path_dirs: vec![],
            config_path: None,
            config_owner: None,
            arch,
        }
    }
    fn w(t: &Path, p: &str, b: &[u8]) {
        let p = t.join(p);
        assert!(std::fs::create_dir_all(p.parent().unwrap_or(t)).is_ok());
        assert!(std::fs::write(p, b).is_ok());
    }
    fn limine_host(t: &Path) {
        arch_limine_host(t, simurvan_system::Arch::X86_64);
    }
    /// A whole Limine setup on a machine of `arch`: its boot files carry
    /// that architecture's names, as the installer writes them.
    fn arch_limine_host(t: &Path, arch: simurvan_system::Arch) {
        for (n, b) in [("vmlinuz-linux", "K"), ("initramfs-linux.img", "I")] {
            w(t, &format!("boot/{n}"), b.as_bytes());
        }
        let esp = t.join("boot");
        let files = limine::KernelFiles {
            kernel: "vmlinuz-linux".into(),
            ucode: None,
            initramfs: "initramfs-linux.img".into(),
            fallback_initramfs: None,
        };
        for s in [limine::SLOT_A, limine::SLOT_B] {
            assert!(limine::fill_slot(&esp, s, &esp, &files).is_ok());
        }
        let m = simurvan_system::Machine {
            root: t.to_owned(),
            exec: simurvan_system::System,
            arch,
        };
        assert!(limine::write_config(&m, &limine::standard(&files, "root=UUID=x rw")).is_ok());
        for b in [
            limine::limine_shipped(arch),
            format!("{}/{}", limine::ESP, limine::limine_primary(arch)),
            format!("{}/{}", limine::ESP, limine::limine_removable(arch)),
        ] {
            w(t, b.trim_start_matches('/'), b"limine");
        }
        assert!(std::fs::create_dir_all(t.join("sys/firmware/efi/efivars")).is_ok());
        w(t, "proc/self/mountinfo", MOUNTS.as_bytes());
        w(
            t,
            "etc/fstab",
            b"UUID=a / btrfs rw,subvol=/@ 0 0\nUUID=B /boot vfat rw 0 2\n",
        );
        w(
            t,
            "var/lib/pacman/local/limine-12.11.1-1/desc",
            b"%NAME%\nlimine\n\n%VERSION%\n12.11.1-1\n",
        );
        w(t, "usr/lib/simurvan-snapshot/pins", b"limine 12.11.1-1\n");
        loader_info(t, "Limine 12.11.1");
        // Limine 12.11.1 publishes its menu's entries on every UEFI boot;
        // through the firmware entry that menu is limine.conf's.
        loader_entries(
            t,
            &[
                limine::Own::Current.menu_id(),
                limine::Own::PreviousA.menu_id(),
                limine::Own::PreviousB.menu_id(),
                limine::Own::Trial.menu_id(),
            ],
        );
        w(
            t,
            &format!("sys/firmware/efi/efivars/Boot0001-{}", limine::GLOBAL_GUID),
            &limine::load_option_bytes("Simurvan", [1; 16], &limine::limine_loader_path(arch)),
        );
        w(
            t,
            &format!("sys/firmware/efi/efivars/BootOrder-{}", limine::GLOBAL_GUID),
            &[7, 0, 0, 0, 1, 0],
        );
    }
    /// `LoaderEntries` as Limine writes it: each identifier NUL terminated.
    fn loader_entries(t: &Path, ids: &[&str]) {
        let mut b = vec![6u8, 0, 0, 0];
        for id in ids {
            b.extend(id.encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
        }
        w(
            t,
            &format!(
                "sys/firmware/efi/efivars/LoaderEntries-{}",
                limine::LOADER_GUID
            ),
            &b,
        );
    }
    const MOUNTS: &str = "36 1 0:30 /@ / rw,relatime - btrfs /dev/vda2 rw,subvol=/@\n40 36 254:1 / /boot rw,relatime - vfat /dev/vda1 rw,fmask=0077\n";
    fn loader_info(t: &Path, v: &str) {
        let mut b = vec![7u8, 0, 0, 0];
        b.extend(v.encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
        w(
            t,
            &format!(
                "sys/firmware/efi/efivars/LoaderInfo-{}",
                limine::LOADER_GUID
            ),
            &b,
        );
    }
    fn efivar(t: &Path, name: &str, guid: &str) -> std::path::PathBuf {
        t.join(format!("sys/firmware/efi/efivars/{name}-{guid}"))
    }

    /// `/boot` is the EFI partition, mounted `dmask=0077` (root only). The
    /// user's `simurvan doctor` (what the notifications tell them to run)
    /// cannot see `limine.conf` there; that is not a missing Limine.
    #[test]
    fn an_efi_partition_only_root_can_read_asks_for_root_not_for_a_reinstall() {
        use std::os::unix::fs::PermissionsExt;
        let t = tempfile::tempdir().expect("temp dir");
        limine_host(t.path());
        let esp = t.path().join("boot");
        std::fs::set_permissions(&esp, std::fs::Permissions::from_mode(0o000))
            .expect("chmod /boot");
        let readable = std::fs::read_dir(&esp).is_ok();
        let r = check(&host(t.path()));
        std::fs::set_permissions(&esp, std::fs::Permissions::from_mode(0o755))
            .expect("chmod /boot back");
        if readable {
            // Run as root: the mode does not stop it, nothing to prove here.
            return;
        }
        assert_eq!(r.status, Status::Warn, "{}", r.summary);
        assert!(r.summary.contains("only root"), "{}", r.summary);
        assert!(r.hint.contains("sudo simurvan doctor"), "{}", r.hint);
        assert!(
            !r.hint.contains("install Simurvan from its ISO")
                && !r.summary.contains("no Limine config"),
            "{}",
            r.summary
        );
    }

    #[test]
    fn a_whole_limine_setup_is_ok() {
        let t = tempfile::tempdir().expect("temp dir");
        limine_host(t.path());
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Pass, "{}", r.summary);
        assert!(
            r.summary.contains("this boot came through Limine 12.11.1"),
            "{}",
            r.summary
        );
    }

    #[test]
    fn a_stale_config_on_a_machine_booted_by_another_loader_fails() {
        let t = tempfile::tempdir().expect("temp dir");
        limine_host(t.path());
        loader_info(t.path(), "systemd-boot 258.2-1-arch");
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        assert!(
            r.summary.contains("came through systemd-boot"),
            "{}",
            r.summary
        );
        // No UEFI at all.
        assert!(std::fs::remove_dir_all(t.path().join("sys/firmware/efi")).is_ok());
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        assert!(
            r.summary.contains("did not come through UEFI"),
            "{}",
            r.summary
        );
    }

    #[test]
    fn an_unknown_loader_or_a_missing_firmware_entry_is_a_warning_not_a_pass() {
        let t = tempfile::tempdir().expect("temp dir");
        limine_host(t.path());
        assert!(std::fs::remove_file(efivar(t.path(), "LoaderInfo", limine::LOADER_GUID)).is_ok());
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{}", r.summary);
        assert!(r.summary.contains("unknown"), "{}", r.summary);
        loader_info(t.path(), "Limine 12.11.1");
        assert!(std::fs::remove_file(efivar(t.path(), "BootOrder", limine::GLOBAL_GUID)).is_ok());
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{}", r.summary);
        assert!(
            r.summary.contains("no firmware boot entry"),
            "{}",
            r.summary
        );
    }

    #[test]
    fn a_waiting_trial_a_boot_did_not_offer_is_said_to_wait_and_why() {
        // ADR 0059 decision 9: a boot not proved to have offered the trial
        // is no verdict; doctor says the trial waits, and why.
        let t = tempfile::tempdir().expect("temp dir");
        limine_host(t.path());
        w(t.path(), "boot/simurvan/trial", b"simurvan-previous-a\n");
        loader_info(t.path(), "systemd-boot 258.2-1-arch");
        let r = check(&host(t.path()));
        assert!(
            r.summary.contains(
                "not offered by this boot and is not judged (booted via another loader: systemd-boot 258.2-1-arch)"
            ),
            "{}",
            r.summary
        );
        // Limine that published no list: no proof either way.
        loader_info(t.path(), "Limine 12.11.1");
        assert!(
            std::fs::remove_file(efivar(t.path(), "LoaderEntries", limine::LOADER_GUID)).is_ok()
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{}", r.summary);
        assert!(
            r.summary.contains("published no LoaderEntries"),
            "{}",
            r.summary
        );
        // No trial waiting: nothing to say about one.
        assert!(std::fs::remove_file(t.path().join("boot/simurvan/trial")).is_ok());
        let r = check(&host(t.path()));
        assert!(!r.summary.contains("not judged"), "{}", r.summary);
    }

    #[test]
    fn after_a_boot_through_the_removable_path_doctor_says_how_to_fix_the_firmware_entry() {
        // ADR 0059 decision 10: the trial waits as long as the firmware
        // keeps starting /EFI/BOOT, so doctor says exactly what to do.
        let t = tempfile::tempdir().expect("temp dir");
        limine_host(t.path());
        w(t.path(), "boot/simurvan/trial", b"simurvan-previous-a\n");
        loader_entries(t.path(), &[limine::Own::PreviousA.menu_id()]);
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{}", r.summary);
        // What to do, explicitly (ADR 0059 decision 10): a restart alone
        // does not help; here the Simurvan entry is already first, so the
        // firmware ignores its own entries.
        assert!(r.summary.contains("a restart alone"), "{}", r.summary);
        assert!(
            r.hint.contains("Boot0001") && r.hint.contains("already first in BootOrder"),
            "{}",
            r.hint
        );
        assert!(r.hint.contains("firmware's boot menu"), "{}", r.hint);
        // Another entry first: the exact efibootmgr command.
        w(
            t.path(),
            &format!("sys/firmware/efi/efivars/BootOrder-{}", limine::GLOBAL_GUID),
            &[7, 0, 0, 0, 0x0a, 0, 1, 0],
        );
        let r = check(&host(t.path()));
        assert!(
            r.hint.contains("sudo efibootmgr --bootorder 0001,000A"),
            "{}",
            r.hint
        );
        // No Simurvan entry at all: how to make one, on this EFI partition.
        assert!(std::fs::remove_file(efivar(t.path(), "Boot0001", limine::GLOBAL_GUID)).is_ok());
        let r = check(&host(t.path()));
        assert!(
            r.hint.contains("sudo efibootmgr --create")
                && r.hint.contains("/dev/vda1")
                && r.hint.contains("--loader '\\EFI\\simurvan\\BOOTX64.EFI'")
                && r.hint.contains("--label Simurvan"),
            "{}",
            r.hint
        );
        // Entries that cannot be read: the firmware setup, still explicit.
        assert!(std::fs::remove_dir_all(t.path().join("sys/firmware/efi/efivars")).is_ok());
        let fix = firmware_entry_fix(&simurvan_system::Machine {
            root: t.path().to_owned(),
            exec: simurvan_system::System,
            arch: simurvan_system::Arch::X86_64,
        });
        assert!(fix.contains("firmware setup's boot order"), "{fix}");
    }

    /// Audit RC-11: doctor named the `x86_64` Limine files itself, so an
    /// aarch64 machine's whole setup (`BOOTAA64.EFI` on both EFI paths)
    /// was reported missing, and the efibootmgr command it gave for a lost
    /// firmware entry pointed at a `BOOTX64.EFI` that machine does not have.
    #[test]
    fn an_aarch64_machine_is_judged_and_told_by_its_own_limine_files() {
        let arm = simurvan_system::Arch::Aarch64;
        let t = tempfile::tempdir().expect("temp dir");
        arch_limine_host(t.path(), arm);
        let r = check(&arch_host(t.path(), arm));
        assert_eq!(r.status, Status::Pass, "{}", r.summary);
        // The firmware entry is gone and the boot came through the
        // removable path: the command makes an entry for this machine's file.
        w(t.path(), "boot/simurvan/trial", b"simurvan-previous-a\n");
        loader_entries(t.path(), &[limine::Own::PreviousA.menu_id()]);
        assert!(std::fs::remove_file(efivar(t.path(), "Boot0001", limine::GLOBAL_GUID)).is_ok());
        let r = check(&arch_host(t.path(), arm));
        assert!(
            r.hint.contains("--loader '\\EFI\\simurvan\\BOOTAA64.EFI'")
                && !r.hint.contains("BOOTX64"),
            "{}",
            r.hint
        );
        // A copy that differs from the package's is still named, by its
        // own name.
        w(t.path(), "boot/EFI/simurvan/BOOTAA64.EFI", b"old limine");
        let r = check(&arch_host(t.path(), arm));
        assert!(
            r.summary.contains(
                "/boot/EFI/simurvan/BOOTAA64.EFI differs from the installed limine package's"
            ),
            "{}",
            r.summary
        );
    }

    #[test]
    fn a_boot_through_the_removable_paths_known_good_config_is_a_warning_that_says_so() {
        // The firmware lost or ignored the Simurvan entry and started
        // /EFI/BOOT, whose Limine read the known-good config: one slot
        // entry, no trial entry (Limine lists them in LoaderEntries).
        let t = tempfile::tempdir().expect("temp dir");
        limine_host(t.path());
        w(t.path(), "boot/simurvan/trial", b"simurvan-previous-a\n");
        let mut b = vec![6u8, 0, 0, 0];
        b.extend(
            limine::Own::PreviousA
                .menu_id()
                .encode_utf16()
                .chain([0])
                .flat_map(u16::to_le_bytes),
        );
        w(
            t.path(),
            &format!(
                "sys/firmware/efi/efivars/LoaderEntries-{}",
                limine::LOADER_GUID
            ),
            &b,
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{}", r.summary);
        assert!(r.summary.contains("removable path"), "{}", r.summary);
        assert!(
            r.summary
                .contains("was not offered and is not judged; it keeps waiting"),
            "{}",
            r.summary
        );
        // A boot through the firmware entry's menu (the trial on offer) is
        // the plain pass of a trial that waits.
        let mut b = vec![6u8, 0, 0, 0];
        for id in [limine::Own::Current.menu_id(), limine::Own::Trial.menu_id()] {
            b.extend(id.encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
        }
        w(
            t.path(),
            &format!(
                "sys/firmware/efi/efivars/LoaderEntries-{}",
                limine::LOADER_GUID
            ),
            &b,
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Pass, "{}", r.summary);
        assert!(
            r.summary.contains("waits for its trial boot"),
            "{}",
            r.summary
        );
        // A list that cannot be read is said, not taken as either answer.
        w(
            t.path(),
            &format!(
                "sys/firmware/efi/efivars/LoaderEntries-{}",
                limine::LOADER_GUID
            ),
            &[6, 0, 0, 0, 0x41],
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{}", r.summary);
        assert!(r.summary.contains("cannot be told"), "{}", r.summary);
        // A trial whose one-shot could not be set again is said too.
        assert!(
            std::fs::remove_file(efivar(t.path(), "LoaderEntries", limine::LOADER_GUID)).is_ok()
        );
        w(
            t.path(),
            "boot/simurvan/trial",
            format!("simurvan-previous-a\n{}\n", limine::ONESHOT_LOST).as_bytes(),
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{}", r.summary);
        assert!(r.summary.contains("LoaderEntryOneShot"), "{}", r.summary);
    }

    #[test]
    fn the_efi_partition_must_be_mounted_fat_and_writable() {
        let t = tempfile::tempdir().expect("temp dir");
        limine_host(t.path());
        let cases = [
            (
                MOUNTS.replace(" rw,relatime - vfat", " ro,relatime - vfat"),
                "read-only",
            ),
            (MOUNTS.replace("- vfat", "- ext4"), "not the FAT"),
            (
                MOUNTS.lines().next().unwrap_or_default().to_owned(),
                "nothing is mounted at /boot",
            ),
        ];
        for (mounts, want) in cases {
            w(t.path(), "proc/self/mountinfo", mounts.as_bytes());
            let r = check(&host(t.path()));
            assert_eq!(r.status, Status::Fail, "{want}");
            assert!(r.summary.contains(want), "{want}: {}", r.summary);
        }
    }

    #[test]
    fn an_unmounted_efi_partition_is_not_reported_as_no_limine() {
        let t = tempfile::tempdir().expect("temp dir");
        w(t.path(), "etc/fstab", b"UUID=B /boot vfat rw 0 2\n");
        w(
            t.path(),
            "proc/self/mountinfo",
            MOUNTS.lines().next().unwrap_or_default().as_bytes(),
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        assert!(
            r.summary.contains("nothing is mounted there"),
            "{}",
            r.summary
        );
        // Mounted: back to the ordinary "no Limine config" warning.
        w(t.path(), "proc/self/mountinfo", MOUNTS.as_bytes());
        assert_eq!(check(&host(t.path())).status, Status::Warn);
    }

    #[test]
    fn too_little_space_for_the_next_update_is_named() {
        assert_eq!(space_problem(300 << 20, 100 << 20), None);
        assert!(space_problem(110 << 20, 100 << 20).is_some());
        let p = space_problem(50 << 20, 100 << 20).unwrap_or_default();
        assert!(p.contains("50 MiB free") && p.contains("116 MiB"), "{p}");
    }

    /// The EFI partition of a real install (sizes from the install E2E):
    /// the kernel, its autodetected image and its fallback image.
    fn sized_esp(t: &Path, fallback: Option<u64>) -> limine::KernelFiles {
        let mut files = limine::KernelFiles::arch_linux(None);
        let mut sizes = vec![
            ("vmlinuz-linux", 16 << 20),
            ("initramfs-linux.img", 30 << 20),
        ];
        match fallback {
            Some(len) => sizes.push(("initramfs-linux-fallback.img", len)),
            None => files.fallback_initramfs = None,
        }
        for (name, len) in sizes {
            let made = std::fs::create_dir_all(t.join("boot"))
                .and_then(|()| std::fs::File::create(t.join("boot").join(name)))
                .and_then(|f| f.set_len(len));
            assert!(made.is_ok(), "{name}");
        }
        files
    }

    #[test]
    fn the_forecast_counts_a_new_kernel_and_both_images() {
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "temp dir");
        let Ok(t) = t else { return };
        let esp = t.path().join("boot");
        let files = sized_esp(t.path(), Some(90 << 20));
        let writes = update_writes(&esp, &files);
        assert_eq!(writes, (16 + 30 + 90) << 20);
        // A slot copy of 46 MiB: 46 + 16 headroom + 136 written = 198 MiB.
        assert_eq!(forecast_problem(400 << 20, 46 << 20, writes), None);
        let p = forecast_problem(150 << 20, 46 << 20, writes).unwrap_or_default();
        assert!(
            p.contains("150 MiB free") && p.contains("about 198 MiB"),
            "{p}"
        );
        // Enough for the slot copy, not for the upgrade: the update starts,
        // so this is the forecast, not space_problem's refusal.
        assert_eq!(space_problem(150 << 20, 46 << 20), None);
    }

    #[test]
    fn a_fallback_not_built_yet_counts_at_its_budget() {
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "temp dir");
        let Ok(t) = t else { return };
        let files = sized_esp(t.path(), None);
        assert_eq!(
            update_writes(&t.path().join("boot"), &files),
            (46 << 20) + simurvan_system::state::FALLBACK_BUDGET
        );
    }

    #[test]
    fn limine_other_than_the_snapshot_pin_or_missing_fails() {
        let t = tempfile::tempdir().expect("temp dir");
        limine_host(t.path());
        w(
            t.path(),
            "usr/lib/simurvan-snapshot/pins",
            b"limine 12.12.0-1\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        assert!(
            r.summary.contains("snapshot pins 12.12.0-1"),
            "{}",
            r.summary
        );
        assert!(
            std::fs::remove_dir_all(t.path().join("var/lib/pacman/local/limine-12.11.1-1")).is_ok()
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        assert!(r.summary.contains("not installed"), "{}", r.summary);
    }

    #[test]
    fn each_broken_part_is_named() {
        let t = tempfile::tempdir().expect("temp dir");
        limine_host(t.path());
        w(
            t.path(),
            "boot/simurvan/slot-b/initramfs-linux.img",
            b"changed",
        );
        w(t.path(), "boot/EFI/simurvan/BOOTX64.EFI", b"old limine");
        assert!(std::fs::remove_file(t.path().join("boot/EFI/BOOT/BOOTX64.EFI")).is_ok());
        let mut v = vec![7u8, 0, 0, 0];
        v.extend("nope".encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
        w(
            t.path(),
            &format!(
                "sys/firmware/efi/efivars/LoaderEntryDefault-{}",
                limine::LOADER_GUID
            ),
            &v,
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        for want in [
            "slot-b",
            "differs from the installed limine",
            "EFI/BOOT/BOOTX64.EFI is missing",
            "`nope`",
        ] {
            assert!(r.summary.contains(want), "{want}: {}", r.summary);
        }
    }

    #[test]
    fn a_failed_trial_is_a_failure_with_the_way_back() {
        let t = tempfile::tempdir().expect("temp dir");
        limine_host(t.path());
        w(
            t.path(),
            &format!("boot/{}", limine::TRIAL_FAILED),
            b"booted simurvan-previous-a instead of simurvan-trial\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        assert!(r.hint.contains("rollback"));
        assert!(r.summary.contains("did not boot"), "{}", r.summary);
        // A trial that booted but failed the health check (audit SYS-03) is
        // a failure too, said as what it was.
        w(
            t.path(),
            &format!("boot/{}", limine::TRIAL_FAILED),
            format!(
                "booted simurvan-trial, but it {}: modules.dep is missing\n",
                limine::UNHEALTHY
            )
            .as_bytes(),
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        assert!(r.hint.contains("rollback"));
        assert!(!r.summary.contains("did not boot"), "{}", r.summary);
        assert!(
            r.summary.contains("modules.dep is missing"),
            "{}",
            r.summary
        );
    }

    /// A damaged fallback slot is said, with the way back, also when a
    /// failed trial is on record (audit SYS-12).
    #[test]
    fn a_damaged_default_slot_is_said_even_after_a_failed_trial() {
        let t = tempfile::tempdir().expect("temp dir");
        limine_host(t.path());
        let mut var = vec![7u8, 0, 0, 0];
        var.extend(
            limine::Own::PreviousA
                .menu_id()
                .encode_utf16()
                .chain([0])
                .flat_map(u16::to_le_bytes),
        );
        w(
            t.path(),
            &format!(
                "sys/firmware/efi/efivars/LoaderEntryDefault-{}",
                limine::LOADER_GUID
            ),
            &var,
        );
        w(t.path(), "boot/simurvan/slot-a/vmlinuz-linux", b"changed");
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        assert!(
            r.summary.contains("no kernel known to boot"),
            "{}",
            r.summary
        );
        assert!(r.hint.contains("rollback"), "{}", r.hint);
        w(
            t.path(),
            &format!("boot/{}", limine::TRIAL_FAILED),
            b"booted simurvan-previous-a instead of simurvan-trial\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Fail);
        assert!(r.summary.contains("did not boot"), "{}", r.summary);
        assert!(
            r.summary.contains("no kernel known to boot"),
            "{}",
            r.summary
        );
        assert!(r.summary.contains("simurvan/slot-a"), "{}", r.summary);
        assert!(r.hint.contains("rollback"), "{}", r.hint);
    }

    #[test]
    fn systemd_boot_and_nothing() {
        let t = tempfile::tempdir().expect("temp dir");
        assert_eq!(check(&host(t.path())).status, Status::Warn);
        assert!(std::fs::create_dir_all(t.path().join("boot/loader/entries")).is_ok());
        assert_eq!(check(&host(t.path())).status, Status::Pass);
    }

    #[test]
    fn in_a_chroot_this_boots_loader_is_not_checked() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = simurvan_system::Machine {
            root: t.path().to_owned(),
            exec: simurvan_system::System,
            arch: simurvan_system::Arch::X86_64,
        };
        // No /proc/1/root under the test's root: not a chroot.
        assert!(!in_chroot(&m));
        // A /proc/1/root that is another directory: a chroot.
        let other = t.path().join("elsewhere");
        assert!(std::fs::create_dir_all(&other).is_ok());
        assert!(std::fs::create_dir_all(t.path().join("proc/1")).is_ok());
        assert!(std::os::unix::fs::symlink(&other, t.path().join("proc/1/root")).is_ok());
        assert!(in_chroot(&m));
        let mut problems = Vec::new();
        let mut notes = Vec::new();
        let mut hint = None;
        let summary = loader_checks(&m, &mut problems, &mut notes, &mut hint);
        assert_eq!(summary, "");
        assert_eq!(hint, None);
        assert!(
            notes
                .iter()
                .any(|n| n.contains("run from outside the system")),
            "{notes:?}"
        );
        assert!(
            !problems.iter().any(|p| p.contains("this boot")),
            "{problems:?}"
        );
    }
}
