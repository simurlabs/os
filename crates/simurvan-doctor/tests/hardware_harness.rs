//! The hardware harness's machines (ADR 0068 decision 7) held to the
//! matcher, the install's decision and doctor, before any VM runs.
//!
//! Each file in `tests/e2e/hardware/machines/` says what a VM claims to be
//! and what Simurvan must decide on it; `tests/e2e/hardware-x86_64.sh`
//! proves it in the VM. Here the same file is laid out as the kernel shows
//! that machine (`/sys`, `/proc/cpuinfo`, the harness VM's own PCI
//! functions beside the claimed ones), and its expectations are checked
//! against the code that makes them true:
//!
//! * the rows the plan fires, in order, each with its `because` lines, and
//!   the packages and services the table gives each;
//! * the install's decision from the system image with the ISO's driver
//!   cache (every table package but those `iso/driver-cache.conf` leaves
//!   out, `driver_cache::leave_out`): which rows are applied and which
//!   wait for the first boot with a network;
//! * doctor's `hardware` check on that record, with the applied rows'
//!   packages installed and the later timer enabled as the install leaves
//!   them, word for word as the machine file says;
//! * the desktop's notice (`hardware-notice`, run once with
//!   `tests/e2e/hardware/notify-send.sh` as `notify-send`, as
//!   `hardware-guest.sh` runs it) on that record, before the later run
//!   (no state: waiting for a network), word for word. Its `pacman` and
//!   `simurvan` are stand-ins: `pacman -Qq -- NAME` reads the laid-out
//!   database, and `simurvan hardware modules` says nothing, as the real
//!   one says nothing the notice reads (`missing`, `held`) while no row's
//!   DKMS packages are installed; no machine here installs any.
//!
//! An expectation that is wrong fails here, in seconds, instead of in a
//! VM run on CI. A machine that claims no CPU runs on QEMU's CPU, whose
//! vendor is the runner's: it is checked as an Intel and as an AMD guest.
//! The file format is `tests/e2e/hardware/machine.py`'s; this parser
//! refuses any key that one does not know too.

#![allow(clippy::expect_used, clippy::panic, clippy::unwrap_used)]

use serde::Deserialize;
use simurvan_doctor::{Host, run_all};
use simurvan_install_core::driver_cache;
use simurvan_install_core::hardware_install::{
    Checks, Decision, Source, nonfree_not_in_image, not_in_cache,
};
use simurvan_install_core::hardware_plan::{self, Table};
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct MachineFile {
    machine: String,
    #[allow(dead_code, reason = "read by the harness, said here for the format")]
    what: String,
    #[allow(dead_code, reason = "read by the harness, said here for the format")]
    sources: Vec<String>,
    #[serde(default)]
    battery: bool,
    #[serde(default)]
    dmi: BTreeMap<String, String>,
    cpu: Option<Cpu>,
    #[serde(default)]
    pci: Vec<Pci>,
    #[serde(default)]
    acpi: Vec<Acpi>,
    expect: Expect,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Cpu {
    vendor: String,
    family: u32,
    model: u32,
    stepping: u32,
    model_id: String,
    hypervisor: bool,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Pci {
    slot: String,
    vendor: u16,
    device: u16,
    class: u32,
    subsystem_vendor: Option<u16>,
    subsystem_device: Option<u16>,
    #[allow(dead_code, reason = "served by the harness; no row reads it")]
    revision: Option<u8>,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Acpi {
    hid: String,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Expect {
    #[serde(default)]
    row: Vec<Row>,
    doctor: String,
    notice: String,
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Row {
    id: String,
    because: Vec<String>,
    status: String,
    later: bool,
    packages: Vec<String>,
    services: Vec<String>,
}

fn machines_dir() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/e2e/hardware/machines")
}

fn machines() -> Vec<(PathBuf, MachineFile)> {
    let mut files: Vec<PathBuf> = fs::read_dir(machines_dir())
        .expect("the harness's machines")
        .map(|e| e.expect("entry").path())
        .filter(|p| p.extension().is_some_and(|x| x == "toml"))
        .collect();
    files.sort();
    assert!(
        !files.is_empty(),
        "no machine in {}",
        machines_dir().display()
    );
    files
        .into_iter()
        .map(|p| {
            let text = fs::read_to_string(&p).expect("read");
            let m: MachineFile =
                toml::from_str(&text).unwrap_or_else(|e| panic!("{}: {e}", p.display()));
            assert_eq!(
                Some(m.machine.as_str()),
                p.file_stem().and_then(|s| s.to_str()),
                "{}: `machine` is not the file's name",
                p.display()
            );
            (p, m)
        })
        .collect()
}

fn put(root: &Path, rel: &str, text: &str) {
    let p = root.join(rel);
    fs::create_dir_all(p.parent().expect("parent")).expect("mkdir");
    fs::write(p, text).expect("write");
}

/// The harness VM's own PCI functions (tests/e2e/hardware-x86_64.sh):
/// QEMU q35's host bridge and ICH9 functions, the standard VGA, the
/// virtio network card the live system fetches its scripts through, the
/// installed system's virtio disk and the virtio-serial port the facts
/// come back on, each at the slot the runner pins. As
/// `tests/fixtures/hardware/qemu-q35-ovmf.txt` saw the first ones in CI.
/// `tests/e2e/hardware/machine.py` keeps claims off these slots too.
const VM_PCI: [(&str, u32, u16, u16); 8] = [
    ("0000:00:00.0", 0x06_00_00, 0x8086, 0x29c0),
    ("0000:00:01.0", 0x03_00_00, 0x1234, 0x1111),
    ("0000:00:02.0", 0x02_00_00, 0x1af4, 0x1000),
    ("0000:00:03.0", 0x01_00_00, 0x1af4, 0x1001),
    ("0000:00:04.0", 0x07_80_00, 0x1af4, 0x1003),
    ("0000:00:1f.0", 0x06_01_00, 0x8086, 0x2918),
    ("0000:00:1f.2", 0x01_06_01, 0x8086, 0x2922),
    ("0000:00:1f.3", 0x0c_05_00, 0x8086, 0x2930),
];

/// The machine under `root` as the kernel shows it; `host_vendor` is the
/// CPU's vendor when the machine claims none (QEMU's, on the runner).
fn lay_out(root: &Path, m: &MachineFile, host_vendor: &str) {
    for (field, value) in &m.dmi {
        put(
            root,
            &format!("sys/class/dmi/id/{field}"),
            &format!("{value}\n"),
        );
    }
    let pci = |slot: &str, class: u32, vendor: u16, device: u16, sub: (u16, u16)| {
        let d = format!("sys/bus/pci/devices/{slot}");
        put(root, &format!("{d}/class"), &format!("0x{class:06x}\n"));
        put(root, &format!("{d}/vendor"), &format!("0x{vendor:04x}\n"));
        put(root, &format!("{d}/device"), &format!("0x{device:04x}\n"));
        put(
            root,
            &format!("{d}/subsystem_vendor"),
            &format!("0x{:04x}\n", sub.0),
        );
        put(
            root,
            &format!("{d}/subsystem_device"),
            &format!("0x{:04x}\n", sub.1),
        );
    };
    for (slot, class, vendor, device) in VM_PCI {
        assert!(
            m.pci.iter().all(|p| p.slot != slot),
            "{}: {slot} is the harness VM's own",
            m.machine
        );
        pci(slot, class, vendor, device, (0x1af4, 0x1100));
    }
    for p in &m.pci {
        pci(
            &p.slot,
            p.class,
            p.vendor,
            p.device,
            (
                p.subsystem_vendor.unwrap_or(p.vendor),
                p.subsystem_device.unwrap_or(0),
            ),
        );
    }
    for (i, a) in m.acpi.iter().enumerate() {
        put(
            root,
            &format!("sys/bus/acpi/devices/{}:{i:02}/hid", a.hid),
            &format!("{}\n", a.hid),
        );
    }
    let base_flags = "fpu vme de pse tsc msr pae mce cx8 apic sep mtrr pge mca cmov pat pse36 clflush mmx fxsr sse sse2 ht syscall nx lm";
    let cpuinfo = match &m.cpu {
        Some(c) => format!(
            "processor\t: 0\nvendor_id\t: {}\ncpu family\t: {}\nmodel\t\t: {}\nmodel name\t: {}\nstepping\t: {}\nflags\t\t: {base_flags}{}\n\n",
            c.vendor,
            c.family,
            c.model,
            c.model_id,
            c.stepping,
            if c.hypervisor { " hypervisor" } else { "" }
        ),
        None => format!(
            "processor\t: 0\nvendor_id\t: {host_vendor}\ncpu family\t: 25\nmodel\t\t: 1\nflags\t\t: {base_flags} hypervisor\n\n"
        ),
    };
    put(root, "proc/cpuinfo", &cpuinfo);
    if m.battery {
        put(root, "sys/class/power_supply/BAT0/type", "Battery\n");
        put(root, "sys/class/power_supply/BAT0/status", "Discharging\n");
        put(root, "sys/class/power_supply/BAT0/capacity", "80\n");
    }
}

/// The install's decision from the system image (ADR 0027) with the ISO's
/// driver cache (ADR 0045): a row's packages come with the install unless
/// the cache leaves one out, as `steps` checks them against the cache's
/// index; `[simurvan-nonfree]` never comes from the image.
fn decide(table: &Table, plan: hardware_plan::Plan) -> Decision {
    let leave_out = driver_cache::leave_out();
    Decision::decide(
        table,
        plan,
        "x86_64",
        Source::Image,
        &[],
        &mut Checks {
            arch: &mut |miss: &[String]| {
                let lacking: Vec<String> = miss
                    .iter()
                    .filter(|p| leave_out.contains(p))
                    .cloned()
                    .collect();
                if lacking.is_empty() {
                    Ok(())
                } else {
                    Err(not_in_cache(
                        miss,
                        &format!("it lacks {}", lacking.join(", ")),
                    ))
                }
            },
            nonfree: &mut |_: &[String], nf: &[String]| Err(nonfree_not_in_image(nf)),
        },
    )
}

/// The installed system as the install leaves it: the record, the applied
/// rows' packages in pacman's database, the later timer when a row waits.
fn install(root: &Path, d: &Decision) {
    put(root, "var/lib/simurvan/hardware-plan.json", &d.to_json());
    for o in d.rows.iter().filter(|o| o.status == "applied") {
        for p in o.packages.iter().chain(&o.nonfree) {
            put(
                root,
                &format!("var/lib/pacman/local/{p}-1-1/desc"),
                &format!("%NAME%\n{p}\n"),
            );
        }
    }
    if !d.later.is_empty() {
        put(
            root,
            "etc/systemd/system/timers.target.wants/simurvan-hardware-later.timer",
            "",
        );
    }
}

/// The desktop's notice on the installed system under `root`, as
/// `hardware-guest.sh` runs it: each notification, one line.
fn notice(root: &Path) -> Vec<String> {
    let repo = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let bin = root.join("notice-bin");
    let stub = |name: &str, text: &str| {
        put(&bin, name, text);
        let mut perm = fs::metadata(bin.join(name)).expect("stub").permissions();
        std::os::unix::fs::PermissionsExt::set_mode(&mut perm, 0o755);
        fs::set_permissions(bin.join(name), perm).expect("chmod");
    };
    stub(
        "notify-send",
        &fs::read_to_string(repo.join("tests/e2e/hardware/notify-send.sh"))
            .expect("notify-send.sh"),
    );
    stub(
        "pacman",
        "#!/bin/sh\n[ \"$1\" = -Qq ] && [ \"$2\" = -- ] && [ -e \"$HW_ROOT/var/lib/pacman/local/$3-1-1/desc\" ]\n",
    );
    stub(
        "simurvan",
        "#!/bin/sh\n[ \"$1 $2\" = \"hardware modules\" ] || exit 2\n",
    );
    // hardware-notice says nothing when jq cannot read the record: a
    // missing jq here would pass a machine whose notice says nothing.
    assert!(
        std::process::Command::new("jq")
            .arg("--version")
            .output()
            .is_ok_and(|o| o.status.success()),
        "hardware-notice needs jq, and this host has none: install jq (CI's Arch job does)"
    );
    let out = root.join("notice.txt");
    fs::write(&out, "").expect("notice.txt");
    let path = format!(
        "{}:{}",
        bin.display(),
        std::env::var("PATH").unwrap_or_default()
    );
    let run = std::process::Command::new("bash")
        .arg(repo.join("system/usr/share/simurvan/bin/hardware-notice"))
        .env("PATH", path)
        .env("HOME", root)
        .env("HW_ROOT", root)
        .env("HW_NOTICE_OUT", &out)
        .env("SIMURVAN_HW_NOTICE_ONCE", "1")
        .env(
            "SIMURVAN_HW_RECORD",
            root.join("var/lib/simurvan/hardware-plan.json"),
        )
        .env(
            "SIMURVAN_HW_STATE",
            root.join("var/lib/simurvan/hardware-later.state"),
        )
        .env("SIMURVAN_HW_TOLD", root.join("told"))
        .env("SIMURVAN_HW_TOLD_MODULES", root.join("told-modules"))
        .output()
        .expect("bash runs hardware-notice");
    assert!(
        run.status.success(),
        "hardware-notice: {:?} {}",
        run.status,
        String::from_utf8_lossy(&run.stderr)
    );
    fs::read_to_string(&out)
        .expect("notice.txt")
        .lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| l.trim_end().to_owned())
        .collect()
}

fn hosts_for(m: &MachineFile) -> Vec<&'static str> {
    if m.cpu.is_some() {
        vec!["(claimed)"]
    } else {
        vec!["GenuineIntel", "AuthenticAMD"]
    }
}

#[test]
fn every_harness_machine_is_decided_as_its_file_expects() {
    let table = Table::embedded().expect("the embedded table");
    for (path, m) in machines() {
        for host in hosts_for(&m) {
            let what = format!("{} on {host}", path.display());
            let t = tempfile::tempdir().expect("temp dir");
            lay_out(t.path(), &m, host);
            let plan = hardware_plan::plan(t.path(), "x86_64").expect("plan");

            // The rows that fire, in the table's order, and why.
            let fired: Vec<(&str, &[String])> = plan
                .fired
                .iter()
                .map(|f| (f.row.as_str(), f.because.as_slice()))
                .collect();
            let want: Vec<(&str, &[String])> = m
                .expect
                .row
                .iter()
                .map(|r| (r.id.as_str(), r.because.as_slice()))
                .collect();
            assert_eq!(
                fired, want,
                "{what}: the rows that fire and their because lines"
            );

            // What the table gives each, and what the install does with it.
            let d = decide(&table, plan);
            for (e, o) in m.expect.row.iter().zip(&d.rows) {
                assert_eq!(o.row, e.id, "{what}");
                let mut pk = e.packages.clone();
                pk.sort();
                assert_eq!(o.packages, pk, "{what}: {}'s packages", e.id);
                let mut sv = e.services.clone();
                sv.sort();
                assert_eq!(o.services, sv, "{what}: {}'s services", e.id);
                assert_eq!(
                    (o.status, o.later),
                    (e.status.as_str(), e.later),
                    "{what}: {} applied or left for later ({:?})",
                    e.id,
                    o.why
                );
            }

            // Doctor's words on the installed system.
            install(t.path(), &d);
            let host = Host {
                root: t.path().to_owned(),
                path_dirs: Vec::new(),
                config_path: None,
                config_owner: None,
                arch: simurvan_system::Arch::X86_64,
            };
            let hw = run_all(&host)
                .into_iter()
                .find(|r| r.id == "hardware")
                .expect("doctor has a hardware check");
            let got: Vec<String> = format!("{hw}").lines().map(str::to_owned).collect();
            let want: Vec<String> = m
                .expect
                .doctor
                .trim_matches('\n')
                .lines()
                .map(|l| l.trim_end().to_owned())
                .collect();
            assert_eq!(got, want, "{what}: doctor's hardware check");

            // The desktop's notice on the installed system.
            let want: Vec<String> = m
                .expect
                .notice
                .trim_matches('\n')
                .lines()
                .filter(|l| !l.trim().is_empty())
                .map(|l| l.trim_end().to_owned())
                .collect();
            assert_eq!(notice(t.path()), want, "{what}: the desktop's notice");
        }
    }
}

/// The harness's three ways in (ADR 0068 decision 7) are each used by at
/// least one machine whose expectations hold today, and a machine that
/// claims nothing is there as the control.
#[test]
fn the_machines_use_every_claim_and_keep_a_control() {
    let ms = machines();
    let any = |f: &dyn Fn(&MachineFile) -> bool| ms.iter().any(|(_, m)| f(m));
    assert!(any(&|m| !m.dmi.is_empty()), "no machine claims DMI strings");
    assert!(
        any(&|m| m.cpu.as_ref().is_some_and(|c| !c.hypervisor)),
        "no machine claims a CPU"
    );
    assert!(
        any(&|m| !m.pci.is_empty()),
        "no machine claims a PCI function"
    );
    assert!(any(&|m| !m.acpi.is_empty()), "no machine claims an ACPI id");
    assert!(any(&|m| m.battery), "no machine claims a battery");
    assert!(
        any(&|m| m.dmi.is_empty()
            && m.cpu.is_none()
            && m.pci.is_empty()
            && m.acpi.is_empty()
            && !m.battery
            && m.expect.row.is_empty()),
        "no control machine (nothing claimed, no row expected)"
    );
    // Both outcomes of a row with packages: installed with the install,
    // and left for the first boot with a network.
    assert!(any(&|m| m
        .expect
        .row
        .iter()
        .any(|r| r.status == "applied" && !r.packages.is_empty())));
    assert!(any(&|m| m.expect.row.iter().any(|r| r.later)));
}
