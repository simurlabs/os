//! Whether this machine can be installed to, before any question is asked.

use simurvan_system::{Exec, Machine};

/// One check and its outcome, as the interface lists them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Check {
    pub name: &'static str,
    pub ok: bool,
    pub detail: String,
}

/// The memory Simurvan needs: 2 GiB of RAM.
pub const MIN_MEMORY: u64 = 2 << 30;

/// What the kernel reports as `MemTotal` on a 2 GiB machine: the firmware
/// and the kernel keep their share first (about 1.9 GiB is left on a 2 GiB
/// VM), so the check allows for 1/8 of it.
pub const MIN_MEMTOTAL: u64 = MIN_MEMORY - MIN_MEMORY / 8;

/// The machine's memory as the kernel reports it (`MemTotal`), in bytes;
/// `None` when `/proc/meminfo` cannot be read or does not say.
pub fn mem_total<E: Exec>(m: &Machine<E>) -> Option<u64> {
    std::fs::read_to_string(m.path("/proc/meminfo"))
        .ok()
        .and_then(|s| {
            s.lines()
                .find_map(|l| l.strip_prefix("MemTotal:"))
                .and_then(|v| {
                    v.split_whitespace()
                        .next()
                        .and_then(|k| k.parse::<u64>().ok())
                })
                .map(|k| k * 1024)
        })
}

/// The checks that need no network: root, the live ISO, UEFI, `x86_64`,
/// memory. The network is checked by the ISO's netcheck, which the
/// interface runs and shows separately.
pub fn checks<E: Exec>(m: &Machine<E>) -> Vec<Check> {
    let mut out = Vec::new();
    let root = m.is_root();
    out.push(Check {
        name: "root",
        ok: root,
        detail: if root {
            "running as root".into()
        } else {
            "run the installer as root (the live ISO logs you in as root)".into()
        },
    });
    let live = m.path("/run/archiso").is_dir();
    out.push(Check {
        name: "live ISO",
        ok: live,
        detail: if live {
            "started from the Simurvan ISO".into()
        } else {
            "the installer only runs from the Simurvan ISO".into()
        },
    });
    let uefi = m.path("/sys/firmware/efi").is_dir();
    out.push(Check {
        name: "UEFI",
        ok: uefi,
        detail: if uefi {
            "UEFI firmware".into()
        } else {
            "start the ISO in UEFI mode (legacy BIOS is not supported)".into()
        },
    });
    // Simurvan installs on x86_64 only (its ISO is built for no other,
    // ADR 0016 decision 9); the architecture table (ADR 0130) names the
    // rest, so an aarch64 machine is refused here, not halfway through.
    out.push(Check {
        name: "x86_64",
        ok: m.arch == simurvan_system::Arch::X86_64,
        detail: format!("this machine is {}", m.arch.name()),
    });
    let mem = mem_total(m);
    // TLS to the download servers fails on a wrong clock, and file times
    // in the new system come from it.
    let sync = m
        .exec
        .output("timedatectl", &["show", "-p", "NTPSynchronized", "--value"])
        .map(|s| s.trim() == "yes");
    out.push(Check {
        name: "clock",
        ok: true,
        detail: match sync {
            Ok(true) => "set from the network (NTP)".into(),
            Ok(false) => "not synchronised yet: if downloads fail with TLS errors, check the date (timedatectl)".into(),
            Err(_) => "cannot ask timedatectl".into(),
        },
    });
    out.push(Check {
        name: "memory",
        ok: mem.is_some_and(|b| b >= MIN_MEMTOTAL),
        detail: mem.map_or_else(
            || "cannot read /proc/meminfo".into(),
            |b| format!("{} MiB usable (2 GiB of RAM needed)", b >> 20),
        ),
    });
    out
}

/// The unattended install's answer to `checks` that did not pass, as one
/// line (`memory: 700 MiB usable (2 GiB of RAM needed)`), written to the
/// live system's event journal and a test VM's port as `refused` (ADR 0027
/// decision 2): a machine that cannot be installed to says why on the
/// event stream, as a refused medium does. `None` when every check passed;
/// nothing is written then.
pub fn refuse<E: Exec>(m: &Machine<E>, checks: &[Check]) -> Option<String> {
    let failed: Vec<String> = checks
        .iter()
        .filter(|c| !c.ok)
        .map(|c| format!("{}: {}", c.name, c.detail))
        .collect();
    if failed.is_empty() {
        return None;
    }
    let why = failed.join("; ");
    crate::events::Journal::live(&m.root).record(&crate::events::Record::Refused(why.clone()));
    Some(why)
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::fake::Script;

    #[test]
    fn names_each_missing_requirement() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        let c = checks(&m);
        let get = |n: &str| c.iter().find(|x| x.name == n).cloned();
        assert!(get("root").is_some_and(|x| !x.ok));
        assert!(get("live ISO").is_some_and(|x| !x.ok));
        assert!(get("UEFI").is_some_and(|x| !x.ok && x.detail.contains("UEFI mode")));
        assert!(get("memory").is_some_and(|x| !x.ok));
        for d in ["run/archiso", "sys/firmware/efi", "proc/self"] {
            assert!(std::fs::create_dir_all(t.path().join(d)).is_ok());
        }
        assert!(std::fs::write(t.path().join("proc/self/status"), "Uid:\t0\t0\t0\t0\n").is_ok());
        assert!(
            std::fs::write(
                t.path().join("proc/meminfo"),
                "MemTotal:        4028000 kB\n"
            )
            .is_ok()
        );
        let c = checks(&m);
        for n in ["root", "live ISO", "UEFI", "memory"] {
            assert!(c.iter().any(|x| x.name == n && x.ok), "{n}: {c:?}");
        }
    }

    /// IC-6: the architecture check reads the machine's row of the table:
    /// `x86_64` passes; an `aarch64` machine is refused before anything is
    /// written, by name.
    #[test]
    fn only_an_x86_64_machine_passes_the_architecture_check() {
        let t = tempfile::tempdir().expect("temp dir");
        for (arch, ok) in [
            (simurvan_system::Arch::X86_64, true),
            (simurvan_system::Arch::Aarch64, false),
        ] {
            let m = Machine {
                root: t.path().to_owned(),
                exec: Script::default(),
                arch,
            };
            let c = checks(&m).into_iter().find(|x| x.name == "x86_64");
            assert!(
                c.as_ref().is_some_and(
                    |x| x.ok == ok && x.detail == format!("this machine is {}", arch.name())
                ),
                "{c:?}"
            );
        }
    }

    #[test]
    fn a_2_gib_machine_passes_the_memory_check_a_1_gib_one_does_not() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(std::fs::create_dir_all(t.path().join("proc")).is_ok());
        let mem = |kb: u64| {
            assert!(
                std::fs::write(
                    t.path().join("proc/meminfo"),
                    format!("MemTotal: {kb} kB\n")
                )
                .is_ok()
            );
            checks(&m).into_iter().find(|x| x.name == "memory")
        };
        // QEMU -m 2048 with OVMF, Arch's kernel: 1.92 GiB.
        assert!(mem(2_013_000).is_some_and(|x| x.ok && x.detail.contains("2 GiB of RAM needed")));
        assert!(mem(1_000_000).is_some_and(|x| !x.ok));
    }

    #[test]
    fn a_refusal_is_on_the_event_stream_and_a_pass_writes_nothing() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        let journal = t
            .path()
            .join(crate::events::JOURNAL.trim_start_matches('/'));
        let pass = Check {
            name: "UEFI",
            ok: true,
            detail: "UEFI firmware".into(),
        };
        assert_eq!(refuse(&m, std::slice::from_ref(&pass)), None);
        assert!(!journal.exists());
        let low = Check {
            name: "memory",
            ok: false,
            detail: "700 MiB usable (2 GiB of RAM needed)".into(),
        };
        assert_eq!(
            refuse(&m, &[pass, low]).as_deref(),
            Some("memory: 700 MiB usable (2 GiB of RAM needed)")
        );
        let text = std::fs::read_to_string(&journal).unwrap_or_default();
        let lines: Vec<&str> = text.lines().collect();
        assert_eq!(lines.len(), 1, "{text}");
        let line = lines.first().copied().unwrap_or_default();
        assert!(line.contains(r#""event":"refused""#), "{line}");
        assert!(line.contains("memory: 700 MiB usable"), "{line}");
    }
}
