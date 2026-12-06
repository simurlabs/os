//! `kernel`: the running kernel against the installed one (ADR 0046).
//!
//! An installed kernel is a directory of `/usr/lib/modules` with a
//! `pkgbase` file (the package it came from). A kernel update leaves the
//! running kernel's modules behind as a kept copy, without `pkgbase`
//! (ADR 0021, [`simurvan_system::modules`]): a machine running such a
//! kernel has not restarted since the update, or started the previous
//! kernel's slot (a failed trial, the menu). Until it restarts on the
//! installed kernel it lacks the update's fixes. And a kernel package held
//! back from updates (`IgnorePkg` in `/etc/pacman.conf`) gets no security
//! fixes at all. Both are warnings with the one thing to do; neither stops
//! anything, the machine runs.
//!
//! The fallback initramfs and its boot entry are the `fallback` fact of
//! ADR 0035, said by the `state` check; this check does not repeat it.

use crate::{CheckResult, Host, pass, warn};
use simurvan_system::{limine, modules};

const ID: &str = "kernel";

/// The installed kernels: `(release, pkgbase)`, sorted.
fn installed(host: &Host) -> Vec<(String, String)> {
    let dir = host.path(modules::MODULES);
    let mut v: Vec<(String, String)> = std::fs::read_dir(dir)
        .map(|d| {
            d.flatten()
                .filter_map(|e| {
                    let name = e.file_name().to_string_lossy().into_owned();
                    if name.starts_with('.') {
                        return None;
                    }
                    let base = std::fs::read_to_string(e.path().join("pkgbase")).ok()?;
                    Some((name, base.trim().to_owned()))
                })
                .collect()
        })
        .unwrap_or_default();
    v.sort();
    v
}

/// The packages pacman never updates: every `IgnorePkg` line of
/// `[options]` in `/etc/pacman.conf`.
fn ignored(host: &Host) -> Vec<String> {
    let Some(text) = host.read("/etc/pacman.conf") else {
        return Vec::new();
    };
    let mut in_options = false;
    let mut out = Vec::new();
    for l in text.lines() {
        let l = l.split('#').next().unwrap_or_default().trim();
        if l.starts_with('[') {
            in_options = l == "[options]";
            continue;
        }
        if !in_options {
            continue;
        }
        match l.split_once('=') {
            Some((k, v)) if k.trim() == "IgnorePkg" => {
                out.extend(v.split_whitespace().map(str::to_owned));
            }
            _ => {}
        }
    }
    out
}

/// A pacman pattern (`*` and `?`) against a package name.
fn pattern(p: &str, name: &str) -> bool {
    fn go(p: &[u8], n: &[u8]) -> bool {
        match (p.first(), n.first()) {
            (None, None) => true,
            (Some(b'*'), _) => go(&p[1..], n) || (!n.is_empty() && go(p, &n[1..])),
            (Some(b'?'), Some(_)) => go(&p[1..], &n[1..]),
            (Some(a), Some(b)) if a == b => go(&p[1..], &n[1..]),
            _ => false,
        }
    }
    go(p.as_bytes(), name.as_bytes())
}

pub(crate) fn check(host: &Host) -> CheckResult {
    let Some(running) = host
        .read("/proc/sys/kernel/osrelease")
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
    else {
        return pass(ID, "not checked: the running kernel cannot be read here");
    };
    let kernels = installed(host);
    let m = simurvan_system::Machine {
        root: host.root.clone(),
        exec: simurvan_system::System,
    };
    let names = |ks: &[(String, String)]| {
        ks.iter()
            .map(|(r, b)| format!("{r} ({b})"))
            .collect::<Vec<_>>()
            .join(", ")
    };
    let held: Vec<String> = {
        let ign = ignored(host);
        let mut bases: Vec<&str> = kernels.iter().map(|(_, b)| b.as_str()).collect();
        if bases.is_empty() {
            bases.push("linux");
        }
        bases.dedup();
        bases
            .into_iter()
            .filter(|b| ign.iter().any(|p| pattern(p, b)))
            .map(str::to_owned)
            .collect()
    };
    if !held.is_empty() {
        return warn(
            ID,
            format!(
                "{} is held back from updates (IgnorePkg in /etc/pacman.conf): it gets no security fixes",
                held.join(", ")
            ),
            format!(
                "remove {} from IgnorePkg in /etc/pacman.conf, then sudo simurvan update (a snapshot pair keeps the way back)",
                held.join(", ")
            ),
        );
    }
    if kernels.iter().any(|(r, _)| *r == running) {
        return pass(ID, format!("running the installed kernel {running}"));
    }
    if kernels.is_empty() {
        return warn(
            ID,
            format!(
                "running {running}, but no installed kernel is found in {}",
                modules::MODULES
            ),
            "sudo simurvan update --add linux, then restart",
        );
    }
    let esp = m.path(limine::ESP);
    let what = if modules::is_kept(&m, &running) {
        format!(
            "running {running}, the kernel from before the last update (its modules kept aside)"
        )
    } else if m.path(modules::MODULES).join(&running).is_dir() {
        format!("running {running}, which is not an installed kernel")
    } else {
        format!("running {running}, whose modules are gone: devices plugged in now may not work")
    };
    // The trial markers are on the EFI partition, which only root can
    // read; for anyone else `exists()` is false and would hide a failed
    // trial behind "restart".
    let trial = esp.join(limine::TRIAL).exists();
    let hint = if std::fs::read_dir(&esp)
        .is_err_and(|e| e.kind() == std::io::ErrorKind::PermissionDenied)
    {
        "restart to use the installed kernel; sudo simurvan doctor also tells whether a newer kernel failed its trial boot (only root can read the EFI partition)".to_owned()
    } else if esp.join(limine::TRIAL_FAILED).exists() {
        "the newer kernel failed its trial (see boot): undo the update that brought it, sudo simurvan rollback --list".to_owned()
    } else if trial {
        match limine::trial_on_offer(&m) {
            // A restart through the removable path offers only the
            // known-good slot again (ADR 0059): the trial needs the
            // firmware entry.
            Ok(limine::Offer::KnownGoodOnly) => "the firmware started the removable path, which does not offer the new kernel, and a restart alone starts it again: fix the firmware entry as boot says, then restart for its trial boot".to_owned(),
            // Only Simurvan's Limine offers the trial (decision 9).
            Ok(limine::Offer::OtherLoader(info)) => format!(
                "this boot came through another loader ({info}), which does not offer the new kernel: start Simurvan's Limine (its firmware entry) for its trial boot"
            ),
            _ => "restart: the new kernel gets its trial boot, and the previous one stays the fallback".to_owned(),
        }
    } else {
        "restart to use the installed kernel and the update's fixes".to_owned()
    };
    warn(ID, format!("{what}; installed: {}", names(&kernels)), hint)
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::Status;

    fn host() -> (tempfile::TempDir, Host) {
        let t = tempfile::tempdir().expect("temp dir");
        let h = Host {
            root: t.path().to_owned(),
            path_dirs: vec![],
            config_path: None,
        };
        (t, h)
    }
    fn put(h: &Host, rel: &str, text: &str) {
        let p = h.root.join(rel);
        let _ = std::fs::create_dir_all(p.parent().unwrap_or(&h.root));
        let _ = std::fs::write(p, text);
    }

    #[test]
    fn the_installed_kernel_running_passes() {
        let (_t, h) = host();
        assert!(check(&h).summary.starts_with("not checked"));
        put(&h, "proc/sys/kernel/osrelease", "6.17.9-arch1-1\n");
        put(&h, "usr/lib/modules/6.17.9-arch1-1/pkgbase", "linux\n");
        let r = check(&h);
        assert_eq!(r.status, Status::Pass, "{r}");
        assert_eq!(r.summary, "running the installed kernel 6.17.9-arch1-1");
    }

    #[test]
    fn after_an_update_it_says_restart() {
        let (_t, h) = host();
        put(&h, "proc/sys/kernel/osrelease", "6.17.8-arch1-1\n");
        put(&h, "usr/lib/modules/6.17.9-arch1-1/pkgbase", "linux\n");
        put(&h, "usr/lib/modules/6.17.8-arch1-1/.simurvan-kept", "");
        let r = check(&h);
        assert_eq!(r.status, Status::Warn);
        assert_eq!(
            r.summary,
            "running 6.17.8-arch1-1, the kernel from before the last update (its modules kept aside); installed: 6.17.9-arch1-1 (linux)"
        );
        assert_eq!(
            r.hint,
            "restart to use the installed kernel and the update's fixes"
        );
        put(&h, "boot/simurvan/trial", "");
        assert!(
            check(&h)
                .hint
                .starts_with("restart: the new kernel gets its trial boot")
        );
        // Booted through the removable path's known-good config (Limine
        // lists no trial entry): a restart alone does not bring the trial.
        let efivar = |name: &str, ids: &[&str]| {
            let mut b = vec![6u8, 0, 0, 0];
            for id in ids {
                b.extend(id.encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
            }
            let p = h.root.join(format!(
                "sys/firmware/efi/efivars/{name}-{}",
                limine::LOADER_GUID
            ));
            let _ = std::fs::create_dir_all(p.parent().unwrap_or(&h.root));
            let _ = std::fs::write(p, b);
        };
        efivar("LoaderInfo", &["Limine 12.11.1"]);
        efivar("LoaderEntries", &[limine::ENTRY_PREVIOUS_A]);
        assert!(
            check(&h)
                .hint
                .starts_with("the firmware started the removable path"),
            "{}",
            check(&h).hint
        );
        assert!(
            check(&h).hint.contains("a restart alone"),
            "{}",
            check(&h).hint
        );
        // Through another loader (decision 9): only Simurvan's Limine
        // offers the trial.
        efivar("LoaderInfo", &["systemd-boot 258.2-1-arch"]);
        assert!(
            check(&h)
                .hint
                .starts_with("this boot came through another loader (systemd-boot 258.2-1-arch)"),
            "{}",
            check(&h).hint
        );
        efivar("LoaderInfo", &["Limine 12.11.1"]);
        efivar(
            "LoaderEntries",
            &[limine::ENTRY_CURRENT, limine::ENTRY_TRIAL],
        );
        assert!(
            check(&h)
                .hint
                .starts_with("restart: the new kernel gets its trial boot")
        );
        put(&h, "boot/simurvan/trial-failed", "panic");
        assert!(check(&h).hint.contains("sudo simurvan rollback --list"));
        // Modules gone altogether.
        let _ = std::fs::remove_dir_all(h.root.join("usr/lib/modules/6.17.8-arch1-1"));
        assert!(check(&h).summary.contains("whose modules are gone"));
    }

    /// A user's doctor cannot see the trial markers on the root-only EFI
    /// partition: the hint must not hide a failed trial behind "restart".
    #[test]
    fn a_trial_marker_only_root_can_read_is_not_taken_as_absent() {
        use std::os::unix::fs::PermissionsExt;
        let (_t, h) = host();
        put(&h, "proc/sys/kernel/osrelease", "6.17.8-arch1-1\n");
        put(&h, "usr/lib/modules/6.17.9-arch1-1/pkgbase", "linux\n");
        put(&h, "usr/lib/modules/6.17.8-arch1-1/.simurvan-kept", "");
        put(&h, "boot/simurvan/trial-failed", "panic");
        let esp = h.root.join("boot");
        assert!(std::fs::set_permissions(&esp, std::fs::Permissions::from_mode(0o000)).is_ok());
        let readable = std::fs::read_dir(&esp).is_ok();
        let r = check(&h);
        assert!(std::fs::set_permissions(&esp, std::fs::Permissions::from_mode(0o755)).is_ok());
        if readable {
            return; // run as root: the mode stops nothing
        }
        assert!(r.hint.contains("sudo simurvan doctor"), "{}", r.hint);
    }

    #[test]
    fn a_held_kernel_is_a_warning_with_the_fix() {
        let (_t, h) = host();
        put(&h, "proc/sys/kernel/osrelease", "6.17.9-arch1-1\n");
        put(&h, "usr/lib/modules/6.17.9-arch1-1/pkgbase", "linux\n");
        put(
            &h,
            "etc/pacman.conf",
            "[options]\nHoldPkg = pacman glibc\nIgnorePkg = foo lin*  # held\n\n[core]\nIgnorePkg = linux\n",
        );
        let r = check(&h);
        assert_eq!(r.status, Status::Warn);
        assert!(
            r.summary.starts_with("linux is held back from updates"),
            "{r}"
        );
        assert!(r.hint.starts_with("remove linux from IgnorePkg"), "{r}");
        put(
            &h,
            "etc/pacman.conf",
            "[options]\nIgnorePkg = foo\n[core]\nIgnorePkg = linux\n",
        );
        assert_eq!(check(&h).status, Status::Pass);
    }

    #[test]
    fn pacman_patterns() {
        assert!(pattern("linux", "linux"));
        assert!(pattern("lin*", "linux"));
        assert!(pattern("l?nux", "linux"));
        assert!(!pattern("linux", "linux-lts"));
        assert!(pattern("linux*", "linux-lts"));
        assert!(!pattern("*lts", "linux"));
    }
}
