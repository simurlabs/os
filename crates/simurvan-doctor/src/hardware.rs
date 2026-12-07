//! `hardware`: whether the hardware plan the install chose is on the
//! machine (ADR 0042 H2a, ADR 0045).
//!
//! The install keeps its decision in `/var/lib/simurvan/hardware-plan.json`.
//! A row it left for the first boot with a network (`later`, `pending`) is
//! installed by `simurvan-hardware-later`, which keeps its state in
//! `/var/lib/simurvan/hardware-later.state`. This check reads both, and
//! pacman's database for what is installed now (the outcome, not a note of
//! it), and says what still waits, why, and the one thing to do.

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

/// What a person calls the packages that wait.
fn words(pkgs: &[String]) -> String {
    let mut out = Vec::new();
    if pkgs.iter().any(|p| nvidia(p)) {
        out.push("the NVIDIA graphics driver".to_owned());
    }
    if pkgs.iter().any(|p| p == "linux-firmware-marvell") {
        out.push("the Marvell Wi-Fi firmware".to_owned());
    }
    let rest: Vec<&str> = pkgs
        .iter()
        .filter(|p| !nvidia(p) && *p != "linux-firmware-marvell")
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
                "simurvan hardware plan shows what this machine needs",
            );
        }
    };
    let (waiting, tail) = scan(&v, &installed(host));
    if waiting.is_empty() {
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
    let wifi = waiting.iter().any(|p| p == "linux-firmware-marvell");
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
