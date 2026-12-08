//! `hardware`: whether the hardware plan the install chose is on the
//! machine (ADR 0042 H2a, ADR 0045).
//!
//! The install keeps its decision in `/var/lib/simurvan/hardware-plan.json`.
//! A row it left for the first boot with a network (`later`, `pending`) is
//! installed by `simurvan-hardware-later`, which keeps its state in
//! `/var/lib/simurvan/hardware-later.state`. This check reads both, and
//! pacman's database for what is installed now (the outcome, not a note of
//! it), and says what still waits, why, and the one thing to do.
//!
//! A row that builds a kernel module with DKMS (`dkms`, ADR 0068 decision
//! 3: Broadcom's `wl`) is named with the evidence that made it fire and how
//! its module stands for every installed kernel, read from the module trees
//! ([`simurvan_system::dkms`]), not from a note: built, missing for a
//! kernel (with why and the one thing that clears it), or a kernel update
//! held back because the module did not build for it (the record's `held`,
//! written by the update that was undone).

use crate::{CheckResult, Host, pass, warn};
use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;

const ID: &str = "hardware";
pub(crate) const RECORD: &str = "/var/lib/simurvan/hardware-plan.json";
pub(crate) const STATE: &str = "/var/lib/simurvan/hardware-later.state";
const TIMER_LINK: &str = "/etc/systemd/system/timers.target.wants/simurvan-hardware-later.timer";

/// The names in pacman's local database under the host's root.
pub(crate) fn installed(host: &Host) -> BTreeSet<String> {
    let Ok(dirs) = std::fs::read_dir(host.root.join("var/lib/pacman/local")) else {
        return BTreeSet::new();
    };
    dirs.flatten()
        .filter_map(|e| std::fs::read_to_string(e.path().join("desc")).ok())
        .filter_map(|d| {
            let mut l = d.lines();
            while let Some(x) = l.next() {
                if x == "%NAME%" {
                    return l.next().map(|n| n.trim().to_owned());
                }
            }
            None
        })
        .collect()
}

fn strs(v: &serde_json::Value) -> Vec<String> {
    v.as_array()
        .map(|a| {
            a.iter()
                .filter_map(|s| s.as_str().map(str::to_owned))
                .collect()
        })
        .unwrap_or_default()
}

/// NVIDIA's driver to a person: its packages, and its VA-API driver
/// (libva-nvidia-driver, on both NVIDIA rows, ADR 0047).
fn nvidia(p: &str) -> bool {
    p.starts_with("nvidia-") || p == "libva-nvidia-driver"
}

/// The packages of the `broadcom-wl` row (ADR 0068): to a person, the
/// driver of this computer's Broadcom Wi-Fi card.
pub(crate) const BROADCOM_WL: [&str; 3] = ["broadcom-wl-dkms", "dkms", "linux-headers"];

/// A package that is part of a Wi-Fi driver: without it the machine may
/// have no Wi-Fi to fetch it with.
pub(crate) fn wifi_package(p: &str) -> bool {
    p == "linux-firmware-marvell" || BROADCOM_WL.contains(&p)
}

/// The rows of the record `v` that build modules with DKMS (ADR 0068
/// decision 3), as they stand under the host's root.
pub(crate) fn dkms_rows(
    host: &Host,
    v: &serde_json::Value,
    have: &BTreeSet<String>,
) -> Vec<simurvan_system::hardware_rows::DkmsRow> {
    simurvan_system::hardware_rows::dkms_rows(&host.root, v, have)
}

/// A row that builds modules with DKMS, by name and the evidence that made
/// it fire: `broadcom-wl (pci 0000:03:00.0 [14e4:43a0])`.
fn named(d: &simurvan_system::hardware_rows::DkmsRow) -> String {
    if d.because.is_empty() {
        d.row.clone()
    } else {
        format!("{} ({})", d.row, d.because.join(", "))
    }
}

/// Meanwhile, for a machine whose Wi-Fi may be the module that waits.
const MEANWHILE: &str =
    "meanwhile a network cable or a phone's internet shared over USB connects this computer";

/// What doctor says of a row that builds modules with DKMS (ADR 0068
/// decision 3, ADR 0069): `Ok(line)` when every installed kernel has its
/// modules and nothing is held, `Err((line, hint))` when a module is
/// missing for a kernel or a kernel update is held back; `None` while its
/// packages are not installed (the waiting rows say that).
fn dkms_verdict(
    d: &simurvan_system::hardware_rows::DkmsRow,
) -> Option<Result<String, (String, String)>> {
    if !d.installed {
        return None;
    }
    if let Some(g) = d.gaps.first() {
        let all: Vec<String> = d
            .gaps
            .iter()
            .map(simurvan_system::dkms::Gap::text)
            .collect();
        return Some(Err((
            format!("{}: {}", named(d), all.join("; ")),
            format!("{}; {MEANWHILE}", g.action()),
        )));
    }
    if let Some(h) = d.held.first() {
        let all: Vec<String> = d
            .held
            .iter()
            .map(|h| format!("{} {} is held back ({})", h.kernel, h.release, h.why))
            .collect();
        return Some(Err((
            format!(
                "{}: {}; everything else is updated, and this computer keeps the {} it has, whose {} works",
                named(d),
                all.join("; "),
                h.kernel,
                h.module
            ),
            format!("{}; {MEANWHILE}", h.todo),
        )));
    }
    let built: Vec<String> = d
        .kernels
        .iter()
        .map(|k| format!("{} {}", k.pkgbase, k.release))
        .collect();
    Some(Ok(format!(
        "{}: {} built for {}",
        named(d),
        d.modules.join(", "),
        built.join(", ")
    )))
}

/// What a person calls the packages that wait.
fn words(pkgs: &[String]) -> String {
    let mut out = Vec::new();
    if pkgs.iter().any(|p| nvidia(p)) {
        out.push("the NVIDIA graphics driver".to_owned());
    }
    if pkgs.iter().any(|p| p == "linux-firmware-marvell") {
        out.push("the Marvell Wi-Fi firmware".to_owned());
    }
    if pkgs.iter().any(|p| BROADCOM_WL.contains(&p.as_str())) {
        out.push("the Wi-Fi driver for this computer's Broadcom card".to_owned());
    }
    let rest: Vec<&str> = pkgs
        .iter()
        .filter(|p| !nvidia(p) && !wifi_package(p))
        .map(String::as_str)
        .collect();
    if !rest.is_empty() {
        out.push(rest.join(", "));
    }
    format!("{} ({})", out.join(" and "), pkgs.join(" "))
}

/// The pending rows of the record: the packages a later row still
/// waits for (sorted, once each), and the tail that names the later rows
/// already installed and the rows the install could not apply.
fn scan(v: &serde_json::Value, have: &BTreeSet<String>) -> (Vec<String>, String) {
    let mut waiting: BTreeSet<String> = BTreeSet::new();
    let mut done_later: Vec<String> = Vec::new();
    let mut stuck: Vec<String> = Vec::new();
    for row in v["rows"].as_array().into_iter().flatten() {
        if row["status"] != "pending" {
            continue;
        }
        let pkgs: Vec<String> = strs(&row["packages"])
            .into_iter()
            .chain(strs(&row["nonfree"]))
            .collect();
        let id = row["row"].as_str().unwrap_or("?").to_owned();
        if row["later"] == true {
            let miss: Vec<String> = pkgs.into_iter().filter(|p| !have.contains(p)).collect();
            if miss.is_empty() {
                done_later.push(id);
            } else {
                waiting.extend(miss);
            }
        } else if !strs(&row["dkms"]).is_empty() && pkgs.iter().all(|p| have.contains(p)) {
            // Its packages are in: how its modules stand is said from the
            // module trees (dkms_verdict), not from the record's status.
        } else if !pkgs.is_empty() || !strs(&row["simurvan"]).is_empty() {
            stuck.push(id);
        }
    }
    let mut tail = String::new();
    if !done_later.is_empty() {
        let _ = write!(
            tail,
            "; installed after the install: {}",
            done_later.join(", ")
        );
    }
    if !stuck.is_empty() {
        let _ = write!(
            tail,
            "; not applied (see simurvan hardware plan): {}",
            stuck.join(", ")
        );
    }
    (waiting.into_iter().collect(), tail)
}

/// The damaged records the boot kept when it made [`RECORD`] again (ADR
/// 0067), by file name, sorted.
fn kept_damaged(host: &Host) -> Vec<String> {
    let path = host.path(RECORD);
    let (Some(dir), Some(name)) = (path.parent(), path.file_name()) else {
        return Vec::new();
    };
    let mut prefix = name.to_os_string();
    prefix.push(simurvan_install_core::hardware_install::DAMAGED_SUFFIX);
    let prefix = prefix.to_string_lossy().into_owned();
    let mut kept: Vec<String> = std::fs::read_dir(dir)
        .into_iter()
        .flatten()
        .filter_map(Result::ok)
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| n.starts_with(&prefix))
        .collect();
    kept.sort();
    kept
}

/// The DKMS rows' lines (ADR 0068 decision 3, ADR 0069): each well one
/// added to `tail`; the first problem returned as `(line, hint)`, any
/// further one added to `tail`.
fn dkms_lines(
    host: &Host,
    v: &serde_json::Value,
    have: &BTreeSet<String>,
    tail: &mut String,
) -> Option<(String, String)> {
    let mut failed: Option<(String, String)> = None;
    for d in dkms_rows(host, v, have) {
        match dkms_verdict(&d) {
            Some(Ok(line)) => {
                let _ = write!(tail, "; {line}");
            }
            Some(Err(problem)) => {
                if failed.is_none() {
                    failed = Some(problem);
                } else {
                    let _ = write!(tail, "; {}", problem.0);
                }
            }
            None => {}
        }
    }
    failed
}

pub(crate) fn check(host: &Host) -> CheckResult {
    let Some(text) = host.read(RECORD) else {
        return pass(
            ID,
            "no hardware plan was recorded (installed before ADR 0042, or not by Simurvan's installer)",
        );
    };
    let v = match serde_json::from_str::<serde_json::Value>(&text) {
        Ok(v) => v,
        Err(e) => {
            return warn(
                ID,
                format!(
                    "{RECORD} is damaged ({}): the hardware this machine needs is neither recorded nor installed while it is",
                    simurvan_install_core::hardware_install::damage(&text, &e)
                ),
                "sudo simurvan hardware check --apply makes it again from this machine's hardware, as the next boot does",
            );
        }
    };
    let have = installed(host);
    let (waiting, mut tail) = scan(&v, &have);
    if let Some((line, hint)) = dkms_lines(host, &v, &have, &mut tail) {
        let also = if waiting.is_empty() {
            String::new()
        } else {
            format!("; also waiting: {}", words(&waiting))
        };
        return warn(ID, format!("{line}{also}{tail}"), hint);
    }
    let kept = kept_damaged(host);
    if !kept.is_empty() {
        let _ = write!(
            tail,
            "; {RECORD} was damaged and made again at boot (the damaged one kept as {})",
            kept.join(", ")
        );
    }
    if waiting.is_empty() {
        if !kept.is_empty() {
            return warn(
                ID,
                format!("the hardware plan is on this machine{tail}"),
                format!(
                    "nothing is lost: what the old record had that is not installed installs at the first boot with a network; once read, sudo rm {RECORD}{}*",
                    simurvan_install_core::hardware_install::DAMAGED_SUFFIX
                ),
            );
        }
        return pass(ID, format!("the hardware plan is on this machine{tail}"));
    }
    let st: BTreeMap<String, String> = host
        .read(STATE)
        .unwrap_or_default()
        .lines()
        .filter_map(|l| l.split_once('='))
        .map(|(k, v)| (k.to_owned(), v.to_owned()))
        .collect();
    let get = |k: &str| st.get(k).map(String::as_str).unwrap_or_default();
    let what = words(&waiting);
    let wifi = waiting.iter().any(|p| wifi_package(p));
    let connect = if wifi {
        "connect a network cable, or share a phone's internet over USB: it installs on its own"
    } else {
        "connect to a network: it installs on its own"
    };
    let timer = host.root.join(TIMER_LINK.trim_start_matches('/')).exists();
    if !timer {
        return warn(
            ID,
            format!("waiting: {what}, and simurvan-hardware-later.timer is not enabled{tail}"),
            "sudo systemctl enable --now simurvan-hardware-later.timer",
        );
    }
    match get("status") {
        "failed" => warn(
            ID,
            format!(
                "not installed yet: {what}; try {} failed: {}{tail}",
                get("attempts"),
                get("error")
            ),
            "it tries again on its own, and at once on another network; journalctl -u simurvan-hardware-later says more",
        ),
        "installing" => warn(
            ID,
            format!("installing now: {what}{tail}"),
            "nothing to do: it is used from the next restart",
        ),
        "error" => warn(
            ID,
            format!("cannot be installed: {}{tail}", get("error")),
            "simurvan hardware plan shows what this machine needs",
        ),
        _ => warn(ID, format!("waiting for a network: {what}{tail}"), connect),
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

    fn host(
        record: Option<&str>,
        state: Option<&str>,
        installed: &[&str],
        timer: bool,
    ) -> (tempfile::TempDir, Host) {
        let t = tempfile::tempdir().expect("temp dir");
        let put = |p: &str, s: &str| {
            let f = t.path().join(p.trim_start_matches('/'));
            let _ = std::fs::create_dir_all(f.parent().unwrap_or(t.path()));
            let _ = std::fs::write(f, s);
        };
        if let Some(r) = record {
            put(RECORD, r);
        }
        if let Some(s) = state {
            put(STATE, s);
        }
        for n in installed {
            put(
                &format!("var/lib/pacman/local/{n}-1-1/desc"),
                &format!("%NAME%\n{n}\n"),
            );
        }
        if timer {
            put(TIMER_LINK, "");
        }
        let h = Host {
            root: t.path().to_owned(),
            path_dirs: Vec::new(),
            config_path: None,
        };
        (t, h)
    }

    const REC: &str = r#"{"format":4,"rows":[
      {"row":"intel-gpu","status":"applied","later":false,"packages":["intel-media-driver"],"nonfree":[]},
      {"row":"nvidia-turing-and-newer","status":"pending","later":true,"packages":["nvidia-open","nvidia-utils"],"nonfree":[]},
      {"row":"marvell-wifi","status":"pending","later":true,"packages":["linux-firmware-marvell"],"nonfree":[]}]}"#;

    // ---- Broadcom's wl, built by DKMS (ADR 0068 decision 3, ADR 0069)

    const WL_PKGS: [&str; 3] = ["broadcom-wl-dkms", "dkms", "linux-headers"];

    fn wl_rec(status: &str, later: bool, held: &str) -> String {
        format!(
            r#"{{"format":4,"rows":[{{"row":"broadcom-wl","status":"{status}","later":{later},"because":["pci 0000:02:00.0 [14e4:43a0]"],"packages":["broadcom-wl-dkms","dkms","linux-headers"],"nonfree":[],"dkms":["wl"]{held}}}]}}"#
        )
    }

    /// Kernel 7.3.6 with its headers, and wl built for it when `wl`.
    fn wl_kernel(h: &Host, wl: bool) {
        let put = |p: &str| {
            let f = h.root.join(p);
            let _ = std::fs::create_dir_all(f.parent().unwrap_or(&h.root));
            let _ = std::fs::write(f, "linux\n");
        };
        put("usr/lib/modules/7.3.6-arch1-1/pkgbase");
        put("usr/lib/modules/7.3.6-arch1-1/build/include/linux/version.h");
        if wl {
            put("usr/lib/modules/7.3.6-arch1-1/updates/dkms/wl.ko.zst");
        }
    }

    #[test]
    fn a_built_wl_is_named_with_what_made_it_fire_and_its_kernels() {
        let (_t, h) = host(Some(&wl_rec("applied", false, "")), None, &WL_PKGS, false);
        wl_kernel(&h, true);
        let r = check(&h);
        assert_eq!(r.status, Status::Pass, "{r:?}");
        assert_eq!(
            r.summary,
            "the hardware plan is on this machine; broadcom-wl (pci 0000:02:00.0 [14e4:43a0]): wl built for linux 7.3.6-arch1-1"
        );
    }

    #[test]
    fn a_wl_missing_for_a_kernel_says_why_and_the_one_thing_that_clears_it() {
        // The install recorded it pending (its module did not build).
        let (_t, h) = host(Some(&wl_rec("pending", false, "")), None, &WL_PKGS, false);
        // No headers at all: DKMS never tried.
        let put = |p: &str| {
            let f = h.root.join(p);
            let _ = std::fs::create_dir_all(f.parent().unwrap_or(&h.root));
            let _ = std::fs::write(f, "linux\n");
        };
        put("usr/lib/modules/7.3.6-arch1-1/pkgbase");
        let r = check(&h);
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert_eq!(
            r.summary,
            "broadcom-wl (pci 0000:02:00.0 [14e4:43a0]): the wl module is not built for linux 7.3.6-arch1-1: its headers (linux-headers) are not installed"
        );
        assert_eq!(
            r.hint,
            "sudo simurvan update --add linux-headers: DKMS builds wl for it in that update; meanwhile a network cable or a phone's internet shared over USB connects this computer"
        );
        // Headers there, the build failed.
        wl_kernel(&h, false);
        let r = check(&h);
        assert_eq!(
            r.summary,
            "broadcom-wl (pci 0000:02:00.0 [14e4:43a0]): the wl module did not build for linux 7.3.6-arch1-1 (DKMS)"
        );
        assert!(
            r.hint
                .starts_with("nothing to type: every Simurvan update builds wl again"),
            "{r:?}"
        );
        // Built since: well, and the record's pending is not repeated.
        wl_kernel(&h, true);
        let r = check(&h);
        assert_eq!(r.status, Status::Pass, "{r:?}");
        assert!(!r.summary.contains("not applied"), "{r:?}");
    }

    #[test]
    fn a_held_kernel_says_the_reason_the_update_recorded_not_a_guess() {
        let held = r#","held":[{"module":"wl","kernel":"linux","release":"7.4.1-arch1-1","why":"the wl module is not built for linux 7.4.1-arch1-1: its headers (linux-headers) are not installed","todo":"sudo simurvan update --add linux-headers: DKMS builds wl for it in that update"}]"#;
        let (_t, h) = host(Some(&wl_rec("applied", false, held)), None, &WL_PKGS, false);
        wl_kernel(&h, true);
        let r = check(&h);
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert_eq!(
            r.summary,
            "broadcom-wl (pci 0000:02:00.0 [14e4:43a0]): linux 7.4.1-arch1-1 is held back (the wl module is not built for linux 7.4.1-arch1-1: its headers (linux-headers) are not installed); everything else is updated, and this computer keeps the linux it has, whose wl works"
        );
        assert_eq!(
            r.hint,
            "sudo simurvan update --add linux-headers: DKMS builds wl for it in that update; meanwhile a network cable or a phone's internet shared over USB connects this computer"
        );
    }

    #[test]
    fn wl_waiting_for_a_network_is_the_broadcom_wifi_driver_and_asks_for_a_cable_or_a_phone() {
        let (_t, h) = host(
            Some(&wl_rec("pending", true, "")),
            Some("status=waiting-network\n"),
            &[],
            true,
        );
        let r = check(&h);
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert_eq!(
            r.summary,
            "waiting for a network: the Wi-Fi driver for this computer's Broadcom card (broadcom-wl-dkms dkms linux-headers)"
        );
        assert_eq!(
            r.hint,
            "connect a network cable, or share a phone's internet over USB: it installs on its own"
        );
    }

    #[test]
    fn nothing_waits_on_a_machine_whose_plan_is_whole() {
        let (_t, h) = host(
            Some(
                r#"{"format":4,"rows":[{"row":"a","status":"applied","later":false,"packages":["x"],"nonfree":[]}]}"#,
            ),
            None,
            &["x"],
            false,
        );
        let r = check(&h);
        assert_eq!(r.status, Status::Pass, "{r:?}");
        assert_eq!(r.summary, "the hardware plan is on this machine");
        // As the ISO E2E reads it (tests/e2e/iso-guest.sh, grep -E
        // '^\[ ok \] hardware +the hardware plan is on this machine').
        assert!(
            format!("{r}")
                .starts_with("[ ok ] hardware       the hardware plan is on this machine")
        );
        let (_t, none) = host(None, None, &[], false);
        assert_eq!(check(&none).status, Status::Pass);
    }

    #[test]
    fn waiting_for_a_network_says_what_and_how_to_connect() {
        let (_t, h) = host(
            Some(REC),
            Some("status=waiting-network\n"),
            &["intel-media-driver"],
            true,
        );
        let r = check(&h);
        assert_eq!(r.status, Status::Warn);
        assert_eq!(
            r.summary,
            "waiting for a network: the NVIDIA graphics driver and the Marvell Wi-Fi firmware (linux-firmware-marvell nvidia-open nvidia-utils)"
        );
        assert!(r.hint.contains("over USB"), "{r:?}");
    }

    #[test]
    fn a_failed_try_says_why_and_that_it_tries_again() {
        let (_t, h) = host(
            Some(REC),
            Some("status=failed\nattempts=2\nerror=could not resolve host\n"),
            &["linux-firmware-marvell"],
            true,
        );
        let r = check(&h);
        assert_eq!(r.status, Status::Warn);
        assert_eq!(
            r.summary,
            "not installed yet: the NVIDIA graphics driver (nvidia-open nvidia-utils); try 2 failed: could not resolve host; installed after the install: marvell-wifi"
        );
        assert!(r.hint.starts_with("it tries again on its own"));
    }

    #[test]
    fn nvidia_s_va_api_driver_is_part_of_the_nvidia_driver_in_words() {
        // Both NVIDIA rows give libva-nvidia-driver (ADR 0047): a person
        // reads one driver, not a package name beside it.
        let pkgs = |v: &[&str]| v.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>();
        assert_eq!(
            words(&pkgs(&[
                "libva-nvidia-driver",
                "nvidia-open",
                "nvidia-utils"
            ])),
            "the NVIDIA graphics driver (libva-nvidia-driver nvidia-open nvidia-utils)"
        );
        assert_eq!(
            words(&pkgs(&[
                "libva-nvidia-driver",
                "nvidia-580xx-utils",
                "linux-firmware-marvell"
            ])),
            "the NVIDIA graphics driver and the Marvell Wi-Fi firmware (libva-nvidia-driver nvidia-580xx-utils linux-firmware-marvell)"
        );
        // Another VA-API driver is not NVIDIA's.
        assert_eq!(
            words(&pkgs(&["libva-intel-driver"])),
            "libva-intel-driver (libva-intel-driver)"
        );
    }

    #[test]
    fn installed_later_counts_from_pacman_s_database_not_the_state() {
        let (_t, h) = host(
            Some(REC),
            Some("status=failed\n"),
            &["nvidia-open", "nvidia-utils", "linux-firmware-marvell"],
            false,
        );
        let r = check(&h);
        assert_eq!(r.status, Status::Pass, "{r:?}");
        assert!(
            r.summary
                .ends_with("installed after the install: nvidia-turing-and-newer, marvell-wifi")
        );
    }

    #[test]
    fn a_disabled_timer_with_rows_waiting_is_said_with_the_fix() {
        let (_t, h) = host(Some(REC), None, &[], false);
        let r = check(&h);
        assert_eq!(r.status, Status::Warn);
        assert_eq!(
            r.hint,
            "sudo systemctl enable --now simurvan-hardware-later.timer"
        );
    }

    #[test]
    fn an_unreadable_record_is_a_warning() {
        let (_t, h) = host(Some("{"), None, &[], false);
        assert_eq!(check(&h).status, Status::Warn);
    }

    /// Audit CR-06 (ADR 0067): a record the boot made again says so, with
    /// the damaged one it kept, even when nothing waits.
    #[test]
    fn a_record_made_again_at_boot_is_said_with_the_damaged_one_kept() {
        let rec = r#"{"format":4,"source":"rebuilt","rows":[
          {"row":"intel-gpu","status":"applied","later":false,"packages":["intel-media-driver"],"nonfree":[]}]}"#;
        let (t, h) = host(Some(rec), None, &["intel-media-driver"], false);
        assert_eq!(check(&h).status, Status::Pass);
        let kept = t
            .path()
            .join(format!("{}.damaged", RECORD.trim_start_matches('/')));
        assert!(std::fs::write(&kept, "{").is_ok());
        let r = check(&h);
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert!(
            r.summary.contains("was damaged and made again at boot")
                && r.summary.contains("hardware-plan.json.damaged"),
            "{r:?}"
        );
        assert!(r.hint.contains("sudo rm"), "{r:?}");
    }

    /// A record a power cut left empty or cut short used to be "cannot be
    /// read" with a hint to look at the plan: nothing said that the
    /// hardware it holds is neither recorded nor installed from then on.
    #[test]
    fn a_damaged_record_says_it_is_damaged_and_what_that_costs() {
        for (text, why) in [("", "empty"), ("{\"format\":4,\"ro", "cut short")] {
            let (_t, h) = host(Some(text), None, &[], false);
            let r = check(&h);
            assert_eq!(r.status, Status::Warn, "{r:?}");
            assert!(
                r.summary
                    .starts_with(&format!("{RECORD} is damaged ({why}")),
                "{r:?}"
            );
            assert!(
                r.summary
                    .contains("hardware this machine needs is neither recorded nor installed"),
                "{r:?}"
            );
        }
    }
}
