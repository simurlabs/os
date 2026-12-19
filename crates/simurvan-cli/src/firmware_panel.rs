//! `simurvan firmware ...`: the Firmware entry of the Update group (ADR
//! 0221). The work is `simurvan_system::firmware`'s; this only prints it.
//!
//! `status` and `devices` read the machine with no network and need no
//! root. `consent on|off` and `update` change the system and need root
//! (the shell runs them through pkexec); `refresh` asks the LVFS, only
//! with consent.

use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE};
use simurvan_system::firmware::{self as fw, Consent};
use simurvan_system::{Error, Machine};
use std::fmt::Write as _;
use std::process::ExitCode;
use std::time::Duration;

/// How long a reading fwupdmgr gets: its daemon starts on the first call
/// and enumerates every device, which takes a few seconds on a big machine.
const READ_LIMIT: Duration = Duration::from_secs(60);

fn reading() -> Machine<simurvan_system::Bounded> {
    Machine {
        root: "/".into(),
        exec: simurvan_system::Bounded(READ_LIMIT),
        arch: simurvan_system::Arch::HOST,
    }
}

fn fail(e: &Error) -> ExitCode {
    tell!("error: {e}");
    ExitCode::from(match e {
        Error::Invalid(_) | Error::NotRoot => EXIT_USAGE,
        Error::Io { .. } | Error::Spawn { .. } => EXIT_IO,
        _ => EXIT_FAILED,
    })
}

fn done(line: &str) -> ExitCode {
    crate::emit(&format!("{line}\n"))
        .err()
        .unwrap_or(ExitCode::SUCCESS)
}

/// `simurvan firmware status`: everything, as one line of JSON (the shell
/// reads it). Always exit 0 when it printed: what cannot be done is in it.
pub fn status() -> ExitCode {
    let st = fw::read_status(&reading());
    done(&fw::status_json(&st).to_string())
}

/// The devices as a person reads them.
pub fn devices_text(st: &fw::Status) -> String {
    let mut out = String::new();
    if !st.problem.is_empty() {
        let _ = writeln!(out, "{}", st.problem);
    }
    for d in &st.devices {
        let (_, why) = fw::device_state(d, &st.facts, st.consent, st.checked);
        let version = if d.version.is_empty() {
            "version not given"
        } else {
            d.version.as_str()
        };
        let _ = writeln!(out, "{}  {version}\n  {why}\n  id {}", d.name, d.id);
    }
    if st.daemon && st.devices.is_empty() {
        let _ = writeln!(out, "fwupd lists no device with firmware it can read.");
    }
    for n in &st.notes {
        let _ = writeln!(out, "note: {n}");
    }
    if st.consent != Consent::Yes {
        let _ = writeln!(
            out,
            "Firmware updates are off: nothing is asked of the LVFS. `simurvan firmware consent` says what turning them on sends."
        );
    }
    out
}

/// `simurvan firmware devices`.
pub fn devices() -> ExitCode {
    let st = fw::read_status(&reading());
    let code = crate::emit(&devices_text(&st))
        .err()
        .unwrap_or(ExitCode::SUCCESS);
    if st.problem.is_empty() {
        code
    } else {
        ExitCode::from(EXIT_FAILED)
    }
}

/// `simurvan firmware consent [on|off]`: with no answer, the words and the
/// answer kept now.
pub fn consent(answer: Option<bool>) -> ExitCode {
    let Some(yes) = answer else {
        let now = match fw::read_consent(std::path::Path::new("/")) {
            Consent::Yes => "on",
            Consent::No => "off",
            Consent::NotAsked => "off (not asked yet)",
        };
        return done(&format!(
            "{}\n\nFirmware updates are {now}. Turn them on: pkexec simurvan firmware consent on",
            fw::CONSENT_WORDS
        ));
    };
    match fw::set_consent(&Machine::system(), yes) {
        Ok(line) => done(&line),
        Err(e) => fail(&e),
    }
}

/// `simurvan firmware refresh`.
pub fn refresh() -> ExitCode {
    match fw::refresh(&reading()) {
        Ok(line) => done(&line),
        Err(e) => fail(&e),
    }
}

/// What `update` says before it applies anything.
pub fn update_plan_text(d: &fw::Device, r: &fw::Release) -> String {
    let mut t = format!(
        "{} ({}) from {} to {}",
        d.name, d.vendor, d.version, r.version
    );
    if !r.summary.is_empty() {
        let _ = write!(t, ": {}", r.summary);
    }
    let _ = write!(
        t,
        ".\nA snapshot of the system is taken first.\n{}",
        fw::CANNOT_UNDO
    );
    if d.needs_reboot() {
        t.push_str("\nIt is written when the computer starts again.");
    }
    t
}

/// `simurvan firmware update DEVICE [--yes]`: without `--yes` it only says
/// what would be done and what cannot be undone.
pub fn update(device: &str, yes: bool) -> ExitCode {
    if !yes {
        let st = fw::read_status(&reading());
        return match fw::plan(&st, device) {
            Ok((d, r)) => {
                let _ = crate::emit(&format!(
                    "{}\nNothing was changed. To apply it: pkexec simurvan firmware update {device} --yes\n",
                    update_plan_text(d, r)
                ));
                ExitCode::from(EXIT_USAGE)
            }
            Err(e) => fail(&e),
        };
    }
    match fw::apply(&Machine::system(), device) {
        Ok(line) => done(&line),
        Err(e) => fail(&e),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn device(updatable: bool, reboot: bool) -> fw::Device {
        let mut flags = Vec::new();
        if updatable {
            flags.push("updatable".to_owned());
        }
        if reboot {
            flags.push("needs-reboot".to_owned());
        }
        fw::Device {
            id: "a".repeat(40),
            name: "System Firmware".into(),
            vendor: "LENOVO".into(),
            version: "0.1.58".into(),
            plugin: "uefi_capsule".into(),
            flags,
            ..fw::Device::default()
        }
    }

    fn status(devices: Vec<fw::Device>, consent: Consent) -> fw::Status {
        fw::Status {
            installed: true,
            daemon: true,
            problem: String::new(),
            consent,
            lvfs_enabled: consent == Consent::Yes,
            checked: consent == Consent::Yes,
            devices,
            facts: fw::Facts {
                uefi: true,
                esp: Some("/boot".into()),
                ..fw::Facts::default()
            },
            notes: Vec::new(),
        }
    }

    #[test]
    fn the_plan_says_what_cannot_be_undone_before_anything() {
        let r = fw::Release {
            version: "0.1.60".into(),
            summary: "System Firmware".into(),
            ..fw::Release::default()
        };
        let t = update_plan_text(&device(true, true), &r);
        assert!(t.contains("from 0.1.58 to 0.1.60"), "{t}");
        assert!(t.contains("snapshot of the system is taken first"), "{t}");
        assert!(t.contains("cannot be undone"), "{t}");
        assert!(t.contains("starts again"), "{t}");
    }

    #[test]
    fn devices_are_listed_with_their_versions_and_why() {
        let t = devices_text(&status(vec![device(false, false)], Consent::NotAsked));
        assert!(t.contains("System Firmware  0.1.58"), "{t}");
        assert!(t.contains("does not offer updates"), "{t}");
        assert!(t.contains("Firmware updates are off"), "{t}");
        let t = devices_text(&status(vec![device(true, true)], Consent::Yes));
        assert!(t.contains("No newer version"), "{t}");
        assert!(!t.contains("Firmware updates are off"), "{t}");
    }

    #[test]
    fn a_machine_fwupd_cannot_read_says_why() {
        let mut st = status(Vec::new(), Consent::NotAsked);
        st.daemon = false;
        st.problem = "The firmware service (fwupd) did not answer".into();
        let t = devices_text(&st);
        assert!(
            t.starts_with("The firmware service (fwupd) did not answer"),
            "{t}"
        );
        st.daemon = true;
        st.problem.clear();
        assert!(devices_text(&st).contains("fwupd lists no device"));
    }
}
