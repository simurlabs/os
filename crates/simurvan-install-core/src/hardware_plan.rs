//! What this machine needs, read from the machine itself (ADR 0042).
//!
//! The hardware report ([`crate::hardware`], ADR 0025) says what works and
//! what does not. This module says what to do about it: which packages,
//! kernel arguments, module options and services this machine's hardware
//! needs, and why. It is a pure function of two things:
//!
//! * **the table**, [`TABLE`]: `system/usr/share/simurvan/config/hardware.toml`,
//!   embedded here when the crate is built. Each row recognises hardware
//!   (PCI and USB ids, DMI strings, the CPU, a battery) and names what it
//!   needs, with a reason and the sources the row was written from. It is
//!   data, not a script: a new machine is a new row, reviewed like any
//!   change, and every row is checked by [`Table::problems`] in the tests.
//! * **the machine**, a directory laid out like `/` ([`plan`]'s `root`):
//!   `/sys/bus/pci`, `/sys/bus/usb`, `/sys/class/dmi/id`,
//!   `/sys/class/power_supply` and `/proc/cpuinfo`, read the way the
//!   hardware report reads them, so the tests run on recorded machines
//!   (`tests/fixtures/hardware/`).
//!
//! The [`Plan`] is deterministic: sorted, without duplicates, and each row
//! that fired says what on the machine made it fire. Nothing here changes
//! the machine; installing the plan is the installer's step (ADR 0042 H2),
//! and the plan read again at every boot is H3's.
//!
//! NVIDIA's driver is chosen by the GPU's device id from NVIDIA's own lists
//! (ADR 0042 decision 3), which supersedes ADR 0005's Intel/AMD-only scope.

use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;
use std::path::Path;

/// The table this build of Simurvan judges machines by (ADR 0042).
pub const TABLE: &str = include_str!("../../../system/usr/share/simurvan/config/hardware.toml");

/// A note that says part of the machine does not work (ADR 0068): such a
/// row also says what works instead (`warn`). "May not work" is not it.
fn says_does_not_work(note: &str) -> bool {
    ["will not work", "does not work", "not supported"]
        .iter()
        .any(|w| note.contains(w))
}

/// The table's format version this code reads.
const VERSION: u32 = 1;

/// The kernel every Simurvan machine has (the base set's `linux`, never
/// removed: ADR 0068 decision 4), and its headers: a row that builds a
/// module with DKMS (`dkms`) gives them, so the module is built for it.
pub const STOCK_KERNEL: (&str, &str) = ("linux", "linux-headers");

/// Why the table cannot be used.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// The text is not a table (TOML, or a field the format does not have).
    #[error("hardware table: {0}")]
    Parse(String),
    /// The table reads, but rows are wrong (one line per problem).
    #[error("hardware table: {}", .0.join("; "))]
    Invalid(Vec<String>),
}

/// The whole table.
#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Table {
    pub version: u32,
    /// Groups in which only one row may fire on a machine.
    #[serde(default)]
    pub exclusive: Vec<String>,
    #[serde(rename = "row")]
    pub rows: Vec<Row>,
}

/// One row: hardware it recognises, and what that hardware needs.
#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Row {
    pub id: String,
    /// Rows of one group classify PCI devices: each device goes to the
    /// first row of the group that matches it.
    #[serde(default)]
    pub group: Option<String>,
    pub reason: String,
    /// Where the row's facts come from.
    pub source: Vec<String>,
    #[serde(default)]
    pub packages: Vec<String>,
    /// Packages not in Arch's repositories that Simurvan builds for its
    /// own `[simurvan]` repository, each from a recipe under `packaging/`
    /// (ADR 0042 H2b; the tests refuse a name no recipe builds).
    #[serde(default)]
    pub simurvan: Vec<String>,
    /// Packages that are not free software, which Simurvan builds for its
    /// `[simurvan-nonfree]` repository (ADR 0043: GitHub only, never
    /// mirrored), each one of `NONFREE_PACKAGES` in `packaging/repo.conf`
    /// (the tests refuse any other).
    #[serde(default)]
    pub nonfree: Vec<String>,
    #[serde(default)]
    pub cmdline: Vec<String>,
    #[serde(default)]
    pub modprobe: Vec<String>,
    #[serde(default)]
    pub services: Vec<String>,
    /// Kernel modules the row's packages build on the machine with DKMS,
    /// for every kernel installed there (ADR 0068 decision 3). Each must be
    /// in every installed kernel's module tree once its packages are in: a
    /// row whose module is missing for a kernel has failed, said with the
    /// kernel and why, and an update that would leave a kernel without it
    /// is undone (the kernel is held back). A row with `dkms` gives the
    /// `dkms` package and the headers of the kernel every machine has
    /// ([`STOCK_KERNEL`]); a kernel another row brings comes with its own.
    #[serde(default)]
    pub dkms: Vec<String>,
    #[serde(default)]
    pub note: Option<String>,
    /// What works instead, for a note that says part of the machine does
    /// not work: doctor warns with the note and this (ADR 0068).
    #[serde(default)]
    pub warn: Option<String>,
    /// The row fires when any of these matches.
    pub when: Vec<When>,
}

/// One way a row can match: every condition given must hold.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct When {
    #[serde(default)]
    pub arch: Vec<String>,
    pub pci: Option<PciMatch>,
    /// Another PCI device the machine must also have (hybrid graphics).
    pub with_pci: Option<PciMatch>,
    pub usb: Option<UsbMatch>,
    pub dmi: Option<DmiMatch>,
    pub cpu: Option<CpuMatch>,
    /// `true`: the machine has a system battery; `false`: it has none.
    pub battery: Option<bool>,
}

/// A PCI device. Lists that are empty do not restrict.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PciMatch {
    /// The vendor; left out only with `drivers` (any device the kernel
    /// bound that driver to, whoever made it: Thunderbolt and USB4 hosts,
    /// ADR 0044).
    pub vendor: Option<u16>,
    /// The base class byte (`0x03`: any display controller).
    pub class: Option<u8>,
    #[serde(default)]
    pub devices: Vec<u16>,
    /// `[first, last]`, both included.
    #[serde(default)]
    pub ranges: Vec<[u16; 2]>,
    /// The driver the kernel bound to the device.
    #[serde(default)]
    pub drivers: Vec<String>,
    /// `[subsystem_vendor, subsystem_device]` pairs this match leaves out:
    /// a device on one of these boards does not match (ADR 0068: brcmfmac
    /// takes Broadcom's 14e4:4365 only on 14e4:4365's own board). Only
    /// beside `devices`.
    #[serde(default)]
    pub not_subsystems: Vec<[u16; 2]>,
}

/// A USB device; no products: any product of the vendor.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct UsbMatch {
    pub vendor: u16,
    #[serde(default)]
    pub products: Vec<u16>,
}

/// `/sys/class/dmi/id` patterns: `*` is any text, case is not counted.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DmiMatch {
    pub sys_vendor: Option<String>,
    pub product_name: Option<String>,
    pub product_family: Option<String>,
    pub product_version: Option<String>,
    pub board_vendor: Option<String>,
    pub board_name: Option<String>,
}

impl DmiMatch {
    fn fields(&self) -> [(&'static str, Option<&str>); 6] {
        [
            ("sys_vendor", self.sys_vendor.as_deref()),
            ("product_name", self.product_name.as_deref()),
            ("product_family", self.product_family.as_deref()),
            ("product_version", self.product_version.as_deref()),
            ("board_vendor", self.board_vendor.as_deref()),
            ("board_name", self.board_name.as_deref()),
        ]
    }
}

/// The CPU, from `/proc/cpuinfo`'s first processor.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CpuMatch {
    /// `vendor_id`: `GenuineIntel`, `AuthenticAMD`.
    pub vendor: Option<String>,
    /// `cpu family`.
    pub family: Option<u32>,
    /// `model`, this or higher.
    pub min_model: Option<u32>,
    /// Every one of these flags is present.
    #[serde(default)]
    pub flags: Vec<String>,
    /// None of these flags is present (`hypervisor`: a virtual machine).
    #[serde(default)]
    pub without_flags: Vec<String>,
}

impl Table {
    /// The embedded table, checked.
    ///
    /// # Errors
    ///
    /// When it does not parse or [`Table::problems`] finds any (the tests
    /// make sure the shipped table has none).
    pub fn embedded() -> Result<Self, Error> {
        Self::parse(TABLE)
    }

    /// Every package of Arch's repositories a row can give on `arch`
    /// (`packages`, not `simurvan` nor `nonfree`), sorted, each once: what
    /// the ISO's driver cache is made from (ADR 0045).
    #[must_use]
    pub fn arch_packages(&self, arch: &str) -> Vec<String> {
        self.rows
            .iter()
            .filter(|r| {
                r.when
                    .iter()
                    .any(|w| w.arch.is_empty() || w.arch.iter().any(|a| a == arch))
            })
            .flat_map(|r| r.packages.iter().cloned())
            .collect::<std::collections::BTreeSet<_>>()
            .into_iter()
            .collect()
    }

    /// A table from its text, checked.
    ///
    /// # Errors
    ///
    /// As [`Table::embedded`].
    pub fn parse(text: &str) -> Result<Self, Error> {
        let t: Self = toml::from_str(text).map_err(|e| Error::Parse(e.to_string()))?;
        let p = t.problems();
        if p.is_empty() {
            Ok(t)
        } else {
            Err(Error::Invalid(p))
        }
    }

    /// Everything wrong with the table, one line each; empty when it is
    /// sound. A row that could only be wrong on some machine is wrong here:
    /// a kernel argument given two values by two rows (except a key read
    /// at every occurrence, `hardware_rows::REPEATABLE_KERNEL_ARGS`), a package both
    /// official and to be built, a row that gives nothing.
    #[allow(
        clippy::too_many_lines,
        reason = "one check after another, each with its own message"
    )]
    pub fn problems(&self) -> Vec<String> {
        let mut out = Vec::new();
        if self.version != VERSION {
            out.push(format!(
                "version {} (this Simurvan reads {VERSION})",
                self.version
            ));
        }
        let mut ids = BTreeSet::new();
        let groups: BTreeSet<&str> = self
            .rows
            .iter()
            .filter_map(|r| r.group.as_deref())
            .collect();
        for g in &self.exclusive {
            if !groups.contains(g.as_str()) {
                out.push(format!("exclusive group {g} has no row"));
            }
        }
        let mut args: BTreeMap<&str, (&str, &str)> = BTreeMap::new();
        for r in &self.rows {
            let id = r.id.as_str();
            let bad = |what: String| format!("row {id}: {what}");
            if !ids.insert(id) {
                out.push(bad("id used twice".into()));
            }
            if id.is_empty()
                || !id
                    .chars()
                    .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
            {
                out.push(bad("id is not lowercase-with-dashes".into()));
            }
            if r.reason.trim().is_empty() {
                out.push(bad("no reason".into()));
            }
            if r.source.iter().all(|s| s.trim().is_empty()) {
                out.push(bad("no source".into()));
            }
            if r.packages.is_empty()
                && r.simurvan.is_empty()
                && r.nonfree.is_empty()
                && r.cmdline.is_empty()
                && r.modprobe.is_empty()
                && r.services.is_empty()
                && r.note.is_none()
            {
                out.push(bad("gives nothing (no package, setting or note)".into()));
            }
            if r.note.as_deref().is_some_and(|n| n.trim().is_empty()) {
                out.push(bad("empty note".into()));
            }
            match (r.note.as_deref(), r.warn.as_deref()) {
                (_, Some(w)) if w.trim().is_empty() => out.push(bad("empty warn".into())),
                (None, Some(_)) => out.push(bad("warn without a note".into())),
                (Some(n), None) if says_does_not_work(n) => out.push(bad(
                    "its note says part of this machine does not work: warn says what works instead"
                        .into(),
                )),
                _ => {}
            }
            for p in r.packages.iter().chain(&r.simurvan).chain(&r.nonfree) {
                if p.is_empty()
                    || !p.chars().all(|c| {
                        c.is_ascii_lowercase() || c.is_ascii_digit() || "@._+-".contains(c)
                    })
                {
                    out.push(bad(format!("package name {p:?}")));
                }
            }
            for p in &r.simurvan {
                if r.packages.contains(p) {
                    out.push(bad(format!("{p} is both in packages and simurvan")));
                }
            }
            for p in &r.nonfree {
                if r.packages.contains(p) || r.simurvan.contains(p) {
                    out.push(bad(format!(
                        "{p} is in nonfree and in packages or simurvan"
                    )));
                }
            }
            for a in &r.cmdline {
                if !simurvan_system::hardware_rows::valid_kernel_arg(a) {
                    out.push(bad(format!("kernel argument {a:?}")));
                    continue;
                }
                let (k, v) = a.split_once('=').unwrap_or((a.as_str(), ""));
                if simurvan_system::hardware_rows::repeatable_kernel_arg(k) {
                    continue;
                }
                match args.get(k) {
                    Some((other, ov)) if *ov != v => out.push(bad(format!(
                        "kernel argument {k} is {v:?} here and {ov:?} in row {other}"
                    ))),
                    _ => {
                        args.insert(k, (id, v));
                    }
                }
            }
            for m in &r.modprobe {
                if !simurvan_system::hardware_rows::valid_modprobe_line(m) {
                    out.push(bad(format!(
                        "modprobe line {m:?} (options … or blacklist …)"
                    )));
                }
            }
            for module in &r.dkms {
                if module.is_empty()
                    || !module
                        .chars()
                        .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_')
                {
                    out.push(bad(format!("dkms module name {module:?}")));
                }
            }
            if !r.dkms.is_empty() {
                for need in ["dkms", STOCK_KERNEL.1] {
                    if !r.packages.iter().any(|p| p == need) {
                        out.push(bad(format!(
                            "builds {} with DKMS but does not give {need}",
                            r.dkms.join(", ")
                        )));
                    }
                }
            }
            for s in &r.services {
                if !simurvan_system::hardware_rows::valid_unit(s) {
                    out.push(bad(format!("unit {s:?}")));
                }
            }
            if r.when.is_empty() {
                out.push(bad("no [[row.when]]".into()));
            }
            for (n, w) in r.when.iter().enumerate() {
                let bad = |what: &str| format!("row {id}: when #{}: {what}", n + 1);
                if w.pci.is_none()
                    && w.usb.is_none()
                    && w.dmi.is_none()
                    && w.cpu.is_none()
                    && w.battery.is_none()
                {
                    out.push(bad("matches no hardware (only arch, or nothing)"));
                }
                if w.with_pci.is_some() && w.pci.is_none() {
                    out.push(bad("with_pci without pci"));
                }
                for a in &w.arch {
                    if !matches!(a.as_str(), "x86_64" | "aarch64") {
                        out.push(bad(&format!("arch {a:?}")));
                    }
                }
                for p in w.pci.iter().chain(w.with_pci.as_ref()) {
                    if p.vendor.is_none() && p.drivers.is_empty() {
                        out.push(bad("pci without vendor or drivers"));
                    }
                    if p.vendor.is_none() && !(p.devices.is_empty() && p.ranges.is_empty()) {
                        out.push(bad("pci devices or ranges without vendor"));
                    }
                    for [a, b] in &p.ranges {
                        if a > b {
                            out.push(bad(&format!("range [{a:#06x}, {b:#06x}] is backwards")));
                        }
                    }
                    let mut seen = BTreeSet::new();
                    for d in &p.devices {
                        if !seen.insert(d) {
                            out.push(bad(&format!("device {d:#06x} listed twice")));
                        }
                    }
                    if !p.not_subsystems.is_empty() && p.devices.is_empty() {
                        out.push(bad("not_subsystems without devices"));
                    }
                    let mut subs = BTreeSet::new();
                    for [v, d] in &p.not_subsystems {
                        if !subs.insert((v, d)) {
                            out.push(bad(&format!("subsystem {v:04x}:{d:04x} listed twice")));
                        }
                    }
                }
                if let Some(d) = &w.dmi {
                    if d.fields().iter().all(|(_, v)| v.is_none()) {
                        out.push(bad("dmi with no field"));
                    }
                    if d.fields().iter().any(|(_, v)| v.is_some_and(str::is_empty)) {
                        out.push(bad("dmi with an empty pattern"));
                    }
                }
                if let Some(c) = &w.cpu
                    && c.vendor.is_none()
                    && c.family.is_none()
                    && c.min_model.is_none()
                    && c.flags.is_empty()
                    && c.without_flags.is_empty()
                {
                    out.push(bad("cpu with no condition"));
                }
            }
        }
        out
    }
}

/// The machine as the table reads it.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Facts {
    /// `x86_64` or `aarch64`.
    pub arch: String,
    pub pci: Vec<crate::hardware::Pci>,
    /// PCI slots whose `boot_vga` is 1: the firmware's boot display.
    pub boot_vga: Vec<String>,
    /// USB devices as `(vendor, product)`, sorted, once each.
    pub usb: Vec<(u16, u16)>,
    /// `/sys/class/dmi/id` fields that are there, trimmed.
    pub dmi: BTreeMap<String, String>,
    pub cpu: Option<Cpu>,
    pub battery: bool,
}

/// `/proc/cpuinfo`'s first processor.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Cpu {
    pub vendor: String,
    pub family: Option<u32>,
    pub model: Option<u32>,
    pub flags: BTreeSet<String>,
}

const DMI_FIELDS: [&str; 6] = [
    "sys_vendor",
    "product_name",
    "product_family",
    "product_version",
    "board_vendor",
    "board_name",
];

/// The first processor of a `/proc/cpuinfo` text.
pub fn cpu(cpuinfo: &str) -> Option<Cpu> {
    let mut c = Cpu::default();
    let mut any = false;
    for l in cpuinfo.lines() {
        if l.trim().is_empty() {
            if any {
                break; // the first processor's block ends
            }
            continue;
        }
        let Some((k, v)) = l.split_once(':') else {
            continue;
        };
        let (k, v) = (k.trim(), v.trim());
        any = true;
        match k {
            "vendor_id" => v.clone_into(&mut c.vendor),
            "cpu family" => c.family = v.parse().ok(),
            "model" => c.model = v.parse().ok(),
            "flags" => c.flags = v.split_whitespace().map(str::to_owned).collect(),
            _ => {}
        }
    }
    (any && !c.vendor.is_empty()).then_some(c)
}

/// Read the machine under `root` (`/` on a real one).
pub fn facts(root: &Path, arch: &str) -> Facts {
    let pci = crate::hardware::pci(root);
    let boot_vga = pci
        .iter()
        .filter(|d| {
            std::fs::read_to_string(
                root.join("sys/bus/pci/devices")
                    .join(&d.slot)
                    .join("boot_vga"),
            )
            .is_ok_and(|s| s.trim() == "1")
        })
        .map(|d| d.slot.clone())
        .collect();
    let usb: BTreeSet<(u16, u16)> = crate::hardware::usb(root)
        .iter()
        .map(|u| (u.vendor, u.product))
        .collect();
    let dmi = DMI_FIELDS
        .iter()
        .filter_map(|f| {
            let v = std::fs::read_to_string(root.join("sys/class/dmi/id").join(f)).ok()?;
            Some(((*f).to_owned(), v.trim().to_owned()))
        })
        .collect();
    let cpu = std::fs::read_to_string(root.join("proc/cpuinfo"))
        .ok()
        .and_then(|t| cpu(&t));
    Facts {
        arch: arch.to_owned(),
        pci,
        boot_vga,
        usb: usb.into_iter().collect(),
        dmi,
        cpu,
        battery: crate::hardware::power(root).is_some(),
    }
}

/// A row that fired.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Fired {
    pub row: String,
    pub reason: String,
    /// What on the machine made it fire, e.g. `pci 0000:01:00.0 [10de:1f91]`.
    pub because: Vec<String>,
}

/// What this machine needs (ADR 0042). Every list is sorted, once each.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct Plan {
    /// From Arch's official repositories.
    pub packages: Vec<String>,
    /// From Simurvan's own `[simurvan]` repository (ADR 0042 H2b).
    pub simurvan: Vec<String>,
    /// From `[simurvan-nonfree]` (ADR 0043): not free software.
    pub nonfree: Vec<String>,
    pub cmdline: Vec<String>,
    pub modprobe: Vec<String>,
    pub services: Vec<String>,
    /// Kernel modules DKMS builds on the machine (ADR 0068 decision 3).
    pub dkms: Vec<String>,
    /// The PCI slot of the GPU the desktop runs on: on a laptop with an
    /// NVIDIA GPU beside an Intel or AMD one, the Intel or AMD one;
    /// otherwise the firmware's boot display, else the first GPU.
    pub primary_gpu: Option<String>,
    /// The rows that fired, in the table's order.
    pub fired: Vec<Fired>,
    /// `(row, note)`: what the owner should know, in the table's order.
    pub notes: Vec<(String, String)>,
}

impl Plan {
    /// The plan as text: one `kind<TAB>value` line each, under a comment;
    /// what `simurvan hardware plan` prints.
    pub fn render(&self) -> String {
        let mut s = String::from("# Simurvan hardware plan (ADR 0042): what this machine needs\n");
        if let Some(g) = &self.primary_gpu {
            let _ = writeln!(s, "primary-gpu\t{g}");
        }
        for (kind, list) in [
            ("package", &self.packages),
            ("simurvan", &self.simurvan),
            ("nonfree", &self.nonfree),
            ("cmdline", &self.cmdline),
            ("modprobe", &self.modprobe),
            ("service", &self.services),
            ("dkms", &self.dkms),
        ] {
            for v in list {
                let _ = writeln!(s, "{kind}\t{v}");
            }
        }
        for f in &self.fired {
            let _ = writeln!(s, "row\t{}\t{}\t{}", f.row, f.because.join("; "), f.reason);
        }
        for (row, n) in &self.notes {
            let _ = writeln!(s, "note\t{row}\t{n}");
        }
        s
    }
}

const DISPLAY: u8 = 0x03;

fn base_class(d: &crate::hardware::Pci) -> u8 {
    u8::try_from(d.class >> 16).unwrap_or(0)
}

impl PciMatch {
    fn matches(&self, d: &crate::hardware::Pci) -> bool {
        self.vendor.is_none_or(|v| d.vendor == v)
            && self.class.is_none_or(|c| base_class(d) == c)
            && (self.devices.is_empty() && self.ranges.is_empty()
                || self.devices.contains(&d.device)
                || self
                    .ranges
                    .iter()
                    .any(|[a, b]| (*a..=*b).contains(&d.device)))
            && (self.drivers.is_empty()
                || d.driver
                    .as_deref()
                    .is_some_and(|x| self.drivers.iter().any(|w| w == x)))
            && d.subsystem
                .is_none_or(|(v, s)| !self.not_subsystems.contains(&[v, s]))
    }
}

/// `pattern` with `*` as any text, against `text`, ASCII case not counted.
pub fn glob(pattern: &str, text: &str) -> bool {
    let (p, t) = (pattern.to_ascii_lowercase(), text.to_ascii_lowercase());
    let parts: Vec<&str> = p.split('*').collect();
    let [first, middle @ .., last] = parts.as_slice() else {
        return p == t; // no `*` at all
    };
    let Some(mut rest) = t.strip_prefix(first) else {
        return false;
    };
    for m in middle {
        let Some(i) = rest.find(m) else {
            return false;
        };
        rest = &rest[i + m.len()..];
    }
    rest.len() >= last.len() && rest.ends_with(last)
}

fn pci_word(d: &crate::hardware::Pci) -> String {
    format!("pci {} [{:04x}:{:04x}]", d.slot, d.vendor, d.device)
}

/// Whether `w` holds on `m`: `None` when it does not, otherwise what made
/// it hold and the PCI devices it took (`pci`, not `with_pci`).
fn holds<'a>(
    w: &When,
    m: &'a Facts,
    free: &dyn Fn(&crate::hardware::Pci) -> bool,
) -> Option<(Vec<String>, Vec<&'a crate::hardware::Pci>)> {
    let mut because = Vec::new();
    if !w.arch.is_empty() && !w.arch.contains(&m.arch) {
        return None;
    }
    if let Some(b) = w.battery {
        if b != m.battery {
            return None;
        }
        because.push(if b { "battery" } else { "no battery" }.to_owned());
    }
    let mut took = Vec::new();
    if let Some(p) = &w.pci {
        took = m.pci.iter().filter(|d| p.matches(d) && free(d)).collect();
        if took.is_empty() {
            return None;
        }
        because.extend(took.iter().map(|d| pci_word(d)));
    }
    if let Some(p) = &w.with_pci {
        let others: Vec<_> = m
            .pci
            .iter()
            .filter(|d| p.matches(d) && !took.iter().any(|t| t.slot == d.slot))
            .collect();
        if others.is_empty() {
            return None;
        }
        because.extend(others.iter().map(|d| format!("with {}", pci_word(d))));
    }
    if let Some(u) = &w.usb {
        let hit: Vec<_> = m
            .usb
            .iter()
            .filter(|(v, p)| *v == u.vendor && (u.products.is_empty() || u.products.contains(p)))
            .collect();
        if hit.is_empty() {
            return None;
        }
        because.extend(hit.iter().map(|(v, p)| format!("usb [{v:04x}:{p:04x}]")));
    }
    if let Some(d) = &w.dmi {
        for (field, pat) in d.fields() {
            let Some(pat) = pat else { continue };
            let have = m.dmi.get(field)?;
            if !glob(pat, have) {
                return None;
            }
            because.push(format!("dmi {field}={have}"));
        }
    }
    if let Some(c) = &w.cpu {
        let have = m.cpu.as_ref()?;
        if c.vendor.as_ref().is_some_and(|v| *v != have.vendor)
            || c.family.is_some_and(|f| have.family != Some(f))
            || c.min_model
                .is_some_and(|n| have.model.is_none_or(|x| x < n))
            || c.flags.iter().any(|f| !have.flags.contains(f))
            || c.without_flags.iter().any(|f| have.flags.contains(f))
        {
            return None;
        }
        let mut word = format!("cpu {}", have.vendor);
        if c.family.is_some() || c.min_model.is_some() {
            let _ = write!(
                word,
                " family {} model {}",
                have.family.unwrap_or_default(),
                have.model.unwrap_or_default()
            );
        }
        because.push(word);
    }
    Some((because, took))
}

/// The plan for the machine `m` by `table`.
pub fn plan_for(table: &Table, m: &Facts) -> Plan {
    // Per group, which PCI slots a row of it already took.
    let mut taken: BTreeMap<&str, BTreeSet<String>> = BTreeMap::new();
    // Exclusive groups: the row that won, and the devices it left out.
    let mut won: BTreeMap<&str, &str> = BTreeMap::new();
    let mut plan = Plan::default();
    let (mut packages, mut simurvan, mut nonfree, mut cmdline, mut modprobe, mut services) = (
        BTreeSet::new(),
        BTreeSet::new(),
        BTreeSet::new(),
        BTreeSet::new(),
        BTreeSet::new(),
        BTreeSet::new(),
    );
    let mut dkms = BTreeSet::new();
    let mut left_out: Vec<(String, String)> = Vec::new();
    for r in &table.rows {
        let group = r.group.as_deref();
        let held: BTreeSet<String> = group
            .and_then(|g| taken.get(g))
            .cloned()
            .unwrap_or_default();
        let free = |d: &crate::hardware::Pci| !held.contains(&d.slot);
        let mut because: Vec<String> = Vec::new();
        let mut took: Vec<String> = Vec::new();
        for w in &r.when {
            if let Some((b, t)) = holds(w, m, &free) {
                for x in b {
                    if !because.contains(&x) {
                        because.push(x);
                    }
                }
                took.extend(t.iter().map(|d| d.slot.clone()));
            }
        }
        if because.is_empty() {
            continue;
        }
        if let Some(g) = group {
            taken.entry(g).or_default().extend(took.iter().cloned());
            if table.exclusive.iter().any(|e| e == g) {
                if let Some(first) = won.get(g) {
                    left_out.push((
                        r.id.clone(),
                        format!(
                            "{} would need row {}, but only one row of {g} is installed ({first} came first): it stays without its driver",
                            because.join(", "),
                            r.id
                        ),
                    ));
                    continue;
                }
                won.insert(g, r.id.as_str());
            }
        }
        packages.extend(r.packages.iter().cloned());
        simurvan.extend(r.simurvan.iter().cloned());
        nonfree.extend(r.nonfree.iter().cloned());
        cmdline.extend(r.cmdline.iter().cloned());
        modprobe.extend(r.modprobe.iter().cloned());
        services.extend(r.services.iter().cloned());
        dkms.extend(r.dkms.iter().cloned());
        plan.fired.push(Fired {
            row: r.id.clone(),
            reason: r.reason.clone(),
            because,
        });
        if let Some(n) = &r.note {
            plan.notes.push((r.id.clone(), n.clone()));
        }
    }
    plan.notes.extend(left_out);
    plan.packages = packages.into_iter().collect();
    plan.simurvan = simurvan.into_iter().collect();
    plan.nonfree = nonfree.into_iter().collect();
    plan.cmdline = cmdline.into_iter().collect();
    plan.modprobe = modprobe.into_iter().collect();
    plan.services = services.into_iter().collect();
    plan.dkms = dkms.into_iter().collect();
    plan.primary_gpu = primary_gpu(m);
    plan
}

/// The GPU the desktop runs on (see [`Plan::primary_gpu`]).
fn primary_gpu(m: &Facts) -> Option<String> {
    let gpus: Vec<&crate::hardware::Pci> =
        m.pci.iter().filter(|d| base_class(d) == DISPLAY).collect();
    let mesa = gpus.iter().find(|d| matches!(d.vendor, 0x8086 | 0x1002));
    let nvidia = gpus.iter().any(|d| d.vendor == 0x10de);
    if m.battery
        && nvidia
        && let Some(g) = mesa
    {
        return Some(g.slot.clone());
    }
    gpus.iter()
        .find(|d| m.boot_vga.contains(&d.slot))
        .or_else(|| gpus.first())
        .map(|d| d.slot.clone())
}

/// The plan for the machine under `root` by the embedded table.
///
/// # Errors
///
/// When the embedded table is unusable (never for a tested build).
pub fn plan(root: &Path, arch: &str) -> Result<Plan, Error> {
    Ok(plan_for(&Table::embedded()?, &facts(root, arch)))
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;

    fn table() -> Table {
        let t = Table::embedded();
        assert!(t.is_ok(), "{t:?}");
        t.unwrap_or(Table {
            version: 0,
            exclusive: Vec::new(),
            rows: Vec::new(),
        })
    }

    /// The plan of a fixture's machine (format: [`crate::fake::machine`]).
    fn plan_of(fixture: &str, arch: &str) -> Plan {
        let t = tempfile::tempdir().expect("temp dir");
        let built = crate::fake::machine(t.path(), fixture);
        assert!(built.is_ok(), "{built:?}");
        let p = plan(t.path(), arch);
        assert!(p.is_ok(), "{p:?}");
        p.unwrap_or_default()
    }

    fn file(name: &str) -> Plan {
        plan_of(&crate::fake::fixture(name), "x86_64")
    }

    fn rows(p: &Plan) -> Vec<&str> {
        p.fired.iter().map(|f| f.row.as_str()).collect()
    }

    fn strs(v: &[String]) -> Vec<&str> {
        v.iter().map(String::as_str).collect()
    }

    const NVIDIA_ARGS: [&str; 2] = ["nvidia_drm.fbdev=1", "nvidia_drm.modeset=1"];

    #[test]
    fn the_shipped_table_is_sound() {
        let t = table();
        assert_eq!(t.problems(), Vec::<String>::new());
        assert!(t.rows.len() >= 15, "{} rows", t.rows.len());
        // Every package the table installs is named once per row.
        for r in &t.rows {
            let set: BTreeSet<_> = r.packages.iter().collect();
            assert_eq!(set.len(), r.packages.len(), "row {}", r.id);
        }
    }

    #[test]
    fn nvidia_rows_never_overlap() {
        // The legacy list is all below Turing's first id, so a device is
        // never both; the open row starts exactly there.
        let t = table();
        let row = |id: &str| t.rows.iter().find(|r| r.id == id).cloned();
        let legacy = row("nvidia-maxwell-pascal-volta");
        let open = row("nvidia-turing-and-newer");
        let ids: Vec<u16> = legacy
            .iter()
            .flat_map(|r| &r.when)
            .filter_map(|w| w.pci.as_ref())
            .flat_map(|p| p.devices.clone())
            .collect();
        assert_eq!(
            ids.len(),
            160,
            "NVIDIA 580.196.07 lists 160 ids below 0x1e00"
        );
        assert!(ids.iter().all(|d| *d < 0x1e00));
        let ranges: Vec<[u16; 2]> = open
            .iter()
            .flat_map(|r| &r.when)
            .filter_map(|w| w.pci.as_ref())
            .flat_map(|p| p.ranges.clone())
            .collect();
        assert_eq!(ranges, [[0x1e00, 0xffff]]);
    }

    /// One NVIDIA GPU alone on a desktop: the row that takes it.
    fn nvidia_row(device: u16, arch: &str) -> Vec<String> {
        let p = plan_of(
            &format!("pci 0000:01:00.0 0300 10de:{device:04x} nouveau\n"),
            arch,
        );
        p.fired.into_iter().map(|f| f.row).collect()
    }

    #[test]
    fn nvidia_generations_by_device_id() {
        let open = ["nvidia-turing-and-newer"];
        let legacy = ["nvidia-maxwell-pascal-volta"];
        let nouveau = ["nvidia-nouveau"];
        for (id, want, what) in [
            (0x1e02, &open[..], "TITAN RTX, Turing's first id"),
            (0x1f91, &open, "GTX 1650 Mobile, Turing TU117"),
            (0x2520, &open, "RTX 3060 Laptop, Ampere"),
            (0x2684, &open, "RTX 4090, Ada"),
            (0x2b85, &open, "RTX 5090, Blackwell"),
            (0x2e12, &open, "GB10 on x86_64 (the id is the open list's)"),
            (0x3f00, &open, "an id newer than the table: newest-safe"),
            (0x1380, &legacy, "GTX 750 Ti, Maxwell"),
            (0x17c2, &legacy, "GTX TITAN X, Maxwell GM200"),
            (0x1b80, &legacy, "GTX 1080, Pascal"),
            (0x1d01, &legacy, "GT 1030, Pascal"),
            (0x1d81, &legacy, "TITAN V, Volta"),
            (0x1180, &nouveau, "GTX 680, Kepler"),
            (0x1184, &nouveau, "GTX 770, Kepler"),
            (0x0de1, &nouveau, "GT 430, Fermi"),
            (
                0x1d60,
                &nouveau,
                "an unknown id below Turing: never a guess",
            ),
            (
                0x1dff,
                &nouveau,
                "the last id below Turing, not on NVIDIA's list",
            ),
        ] {
            assert_eq!(nvidia_row(id, "x86_64"), want, "{id:#06x} {what}");
        }
        // aarch64: N1X and GB10 are the placeholder; others are nouveau.
        assert_eq!(nvidia_row(0x2e03, "aarch64"), ["nvidia-n1x"]);
        assert_eq!(nvidia_row(0x2e12, "aarch64"), ["nvidia-n1x"]);
        assert_eq!(nvidia_row(0x2684, "aarch64"), ["nvidia-nouveau"]);
        // NVIDIA's HDMI sound function is not a GPU.
        let p = plan_of("pci 0000:01:00.1 0403 10de:22bb snd_hda_intel\n", "x86_64");
        assert!(p.fired.is_empty(), "{p:?}");
    }

    #[test]
    fn intel_tiger_lake_laptop() {
        let p = file("laptop-intel-gen12.txt");
        // Gen12: Intel's VPL runtime too (ADR 0044).
        assert_eq!(
            strs(&p.packages),
            [
                "intel-media-driver",
                "intel-ucode",
                "thermald",
                "vpl-gpu-rt",
                "vulkan-intel"
            ]
        );
        assert!(p.simurvan.is_empty() && p.cmdline.is_empty() && p.modprobe.is_empty());
        assert_eq!(strs(&p.services), ["thermald.service"]);
        assert_eq!(rows(&p), ["intel-microcode", "intel-thermald", "intel-gpu"]);
        assert_eq!(p.primary_gpu.as_deref(), Some("0000:00:02.0"));
        assert!(p.notes.is_empty(), "{:?}", p.notes);
        let gpu = &p.fired[2];
        assert_eq!(gpu.because, ["pci 0000:00:02.0 [8086:9a49]"]);
        assert_eq!(
            p.fired[1].because,
            ["battery", "cpu GenuineIntel family 6 model 140"]
        );
    }

    #[test]
    fn intel_haswell_laptop_gets_the_older_va_driver() {
        let p = file("laptop-intel-haswell.txt");
        assert_eq!(
            strs(&p.packages),
            [
                "intel-ucode",
                "libsmbios",
                "libva-intel-driver",
                "thermald",
                "vulkan-intel"
            ]
        );
        // A Dell Latitude: Dell's firmware tools too (ADR 0047).
        assert_eq!(
            rows(&p),
            [
                "intel-microcode",
                "intel-thermald",
                "intel-gpu-gen7",
                "dell"
            ]
        );
        assert!(!p.packages.iter().any(|x| x == "intel-media-driver"));
    }

    #[test]
    fn amd_apu_laptop() {
        let p = file("laptop-amd-apu.txt");
        assert_eq!(strs(&p.packages), ["amd-ucode", "vulkan-radeon"]);
        assert_eq!(rows(&p), ["amd-microcode", "amd-gpu"]);
        assert!(p.services.is_empty() && p.cmdline.is_empty());
        assert_eq!(p.primary_gpu.as_deref(), Some("0000:c4:00.0"));
    }

    #[test]
    fn intel_laptop_with_nvidia_turing_keeps_the_intel_gpu_primary() {
        let p = file("laptop-intel-nvidia-turing.txt");
        assert_eq!(
            strs(&p.packages),
            [
                "intel-media-driver",
                "intel-ucode",
                "libva-nvidia-driver",
                "nvidia-open",
                "nvidia-prime",
                "nvidia-utils",
                "thermald",
                "vulkan-intel"
            ]
        );
        assert_eq!(strs(&p.cmdline), NVIDIA_ARGS);
        // The open modules keep video memory across suspend on their own
        // (595+): no suspend services (ADR 0047), only thermald's.
        assert_eq!(strs(&p.services), ["thermald.service"]);
        assert_eq!(
            rows(&p),
            [
                "intel-microcode",
                "intel-thermald",
                "intel-gpu-gen8-to-gen11",
                "nvidia-turing-and-newer",
                "nvidia-hybrid"
            ]
        );
        assert_eq!(p.primary_gpu.as_deref(), Some("0000:00:02.0"));
        let hybrid = &p.fired[4];
        assert_eq!(
            hybrid.because,
            [
                "battery",
                "pci 0000:01:00.0 [10de:1f91]",
                "with pci 0000:00:02.0 [8086:3e9b]"
            ]
        );
        // The older recorded laptop (Tiger Lake, RTX 3060, Ampere): the same
        // driver, and no CPU line in that recording, so no microcode.
        let q = file("laptop-intel-nvidia.txt");
        assert_eq!(
            rows(&q),
            ["intel-gpu", "nvidia-turing-and-newer"],
            "no battery recorded: no hybrid row"
        );
    }

    #[test]
    fn amd_laptop_with_nvidia_ampere_keeps_the_amd_gpu_primary() {
        // The AMD half of the hybrid row: a Ryzen laptop's Radeon draws the
        // desktop, the RTX GPU gets the open driver and prime-run.
        let p = file("laptop-amd-nvidia-ampere.txt");
        assert_eq!(
            rows(&p),
            [
                "amd-microcode",
                "amd-gpu",
                "nvidia-turing-and-newer",
                "nvidia-hybrid"
            ]
        );
        assert_eq!(
            strs(&p.packages),
            [
                "amd-ucode",
                "libva-nvidia-driver",
                "nvidia-open",
                "nvidia-prime",
                "nvidia-utils",
                "vulkan-radeon"
            ]
        );
        assert_eq!(strs(&p.cmdline), NVIDIA_ARGS);
        assert!(p.services.is_empty(), "open modules: no suspend services");
        assert_eq!(p.primary_gpu.as_deref(), Some("0000:06:00.0"));
        assert_eq!(
            p.fired[3].because,
            [
                "battery",
                "pci 0000:01:00.0 [10de:2520]",
                "with pci 0000:06:00.0 [1002:1681]"
            ]
        );
    }

    #[test]
    fn hybrid_laptops_on_nvidia_s_580_driver_get_prime_run_too() {
        // prime-run only sets the render offload variables; NVIDIA's 580
        // driver honours them as its open one does.
        let p = file("laptop-intel-nvidia-pascal.txt");
        assert_eq!(
            rows(&p),
            [
                "intel-microcode",
                "intel-thermald",
                "intel-gpu-gen8-to-gen11",
                "nvidia-maxwell-pascal-volta",
                "nvidia-hybrid"
            ]
        );
        assert_eq!(strs(&p.nonfree), ["nvidia-580xx", "nvidia-580xx-utils"]);
        assert!(p.packages.iter().any(|x| x == "nvidia-prime"), "{p:?}");
        assert_eq!(p.primary_gpu.as_deref(), Some("0000:00:02.0"));
        assert_eq!(
            p.fired[4].because,
            [
                "battery",
                "pci 0000:01:00.0 [10de:1c8d]",
                "with pci 0000:00:02.0 [8086:591b]"
            ]
        );
        let q = file("laptop-amd-nvidia-pascal.txt");
        assert_eq!(
            rows(&q),
            [
                "amd-microcode",
                "amd-gpu",
                "nvidia-maxwell-pascal-volta",
                "nvidia-hybrid"
            ]
        );
        assert_eq!(q.primary_gpu.as_deref(), Some("0000:04:00.0"));
        assert_eq!(
            q.fired[3].because,
            [
                "battery",
                "pci 0000:01:00.0 [10de:1d10]",
                "with pci 0000:04:00.0 [1002:15dd]"
            ]
        );
        // Beside either maker's GPU, any id of the 580 list; never on a
        // desktop, and never for a GPU left on nouveau (Kepler, or an id
        // on no NVIDIA list), which has no render offload to start.
        let laptop = |igpu: &str, nvidia: u16, battery: bool| {
            let mut m = format!(
                "pci 0000:00:02.0 0300 {igpu} -\nbootvga 0000:00:02.0\n\
                 pci 0000:01:00.0 0302 10de:{nvidia:04x} nouveau\n"
            );
            if battery {
                m.push_str("battery BAT0 50 Discharging\n");
            }
            rows(&plan_of(&m, "x86_64")).contains(&"nvidia-hybrid")
        };
        for igpu in ["8086:5916", "1002:15d8"] {
            for (id, what) in [
                (0x134d, "940MX, Maxwell"),
                (0x139b, "GTX 960M, Maxwell"),
                (0x1c8d, "GTX 1050 Mobile, Pascal"),
                (0x1d10, "MX150, Pascal"),
                (0x1f91, "GTX 1650 Mobile, Turing"),
            ] {
                assert!(laptop(igpu, id, true), "{igpu} + {id:#06x} {what}");
                assert!(!laptop(igpu, id, false), "a desktop: {igpu} + {id:#06x}");
            }
            for (id, what) in [
                (0x1292, "GT 740M, Kepler"),
                (0x1d60, "an id on no list below Turing"),
            ] {
                assert!(
                    !laptop(igpu, id, true),
                    "nouveau: {igpu} + {id:#06x} {what}"
                );
            }
        }
    }

    #[test]
    fn the_hybrid_row_takes_exactly_the_gpus_an_nvidia_driver_row_takes() {
        // The hybrid row repeats the 580 row's ids (the table has no way to
        // name another row's list): they are held equal here, for both
        // makers' integrated GPUs, so a new id on one is never missed on
        // the other.
        let t = table();
        let row = |id: &str| t.rows.iter().find(|r| r.id == id).cloned();
        let pci = |id: &str| -> Vec<PciMatch> {
            row(id)
                .iter()
                .flat_map(|r| r.when.clone())
                .filter_map(|w| w.pci)
                .collect()
        };
        let legacy: BTreeSet<u16> = pci("nvidia-maxwell-pascal-volta")
            .into_iter()
            .flat_map(|p| p.devices)
            .collect();
        let open: Vec<[u16; 2]> = pci("nvidia-turing-and-newer")
            .into_iter()
            .flat_map(|p| p.ranges)
            .collect();
        assert_eq!(legacy.len(), 160);
        let hybrid = row("nvidia-hybrid");
        assert!(hybrid.is_some(), "the hybrid row is in the table");
        for vendor in [0x8086, 0x1002] {
            let whens: Vec<When> = hybrid
                .iter()
                .flat_map(|r| r.when.clone())
                .filter(|w| w.with_pci.as_ref().and_then(|p| p.vendor) == Some(vendor))
                .collect();
            let devices: Vec<u16> = whens
                .iter()
                .filter_map(|w| w.pci.as_ref())
                .flat_map(|p| p.devices.clone())
                .collect();
            let ranges: Vec<[u16; 2]> = whens
                .iter()
                .filter_map(|w| w.pci.as_ref())
                .flat_map(|p| p.ranges.clone())
                .collect();
            assert_eq!(devices.len(), legacy.len(), "{vendor:#06x}: each id once");
            assert_eq!(
                devices.into_iter().collect::<BTreeSet<_>>(),
                legacy,
                "{vendor:#06x}: the 580 row's ids"
            );
            assert_eq!(ranges, open, "{vendor:#06x}: the open row's range");
        }
    }

    #[test]
    fn desktop_nvidia_pascal_needs_the_legacy_driver_from_simurvan_nonfree() {
        let p = file("desktop-nvidia-pascal.txt");
        // Simurvan's prebuilt modules: no DKMS, so no linux-headers.
        // VA-API on NVDEC comes from Arch (ADR 0047).
        assert_eq!(strs(&p.packages), ["amd-ucode", "libva-nvidia-driver"]);
        // NVIDIA's own modules keep video memory across suspend only with
        // its three services (ADR 0047).
        assert_eq!(
            strs(&p.services),
            [
                "nvidia-hibernate.service",
                "nvidia-resume.service",
                "nvidia-suspend.service"
            ]
        );
        // Not free software: [simurvan-nonfree] (ADR 0043), not [simurvan].
        assert_eq!(strs(&p.nonfree), ["nvidia-580xx", "nvidia-580xx-utils"]);
        assert!(p.simurvan.is_empty(), "{p:?}");
        assert_eq!(strs(&p.cmdline), NVIDIA_ARGS);
        assert_eq!(rows(&p), ["amd-microcode", "nvidia-maxwell-pascal-volta"]);
        assert_eq!(p.primary_gpu.as_deref(), Some("0000:01:00.0"));
        assert_eq!(p.notes.len(), 1);
        assert!(p.notes[0].1.contains("[simurvan-nonfree]"), "{:?}", p.notes);
        assert!(p.render().contains("\nnonfree\tnvidia-580xx\n"));
    }

    /// The `pkgname`s Simurvan's recipes build (`packaging/*/PKGBUILD`,
    /// a `pkgname=` line each).
    fn recipes() -> BTreeSet<String> {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../packaging");
        let mut out = BTreeSet::new();
        for e in std::fs::read_dir(&dir).into_iter().flatten().flatten() {
            let Ok(text) = std::fs::read_to_string(e.path().join("PKGBUILD")) else {
                continue;
            };
            out.extend(
                text.lines()
                    .filter_map(|l| l.strip_prefix("pkgname="))
                    .map(|n| n.trim_matches(|c| c == '\'' || c == '"').to_owned()),
            );
        }
        out
    }

    #[test]
    fn every_simurvan_package_of_the_table_has_a_recipe() {
        let built = recipes();
        assert!(
            built.contains("hyprland") && built.contains("nvidia-580xx"),
            "packaging/ not read: {built:?}"
        );
        let t = table();
        let named: Vec<&String> = t
            .rows
            .iter()
            .flat_map(|r| r.simurvan.iter().chain(&r.nonfree))
            .collect();
        assert!(
            !named.is_empty(),
            "the table names no package Simurvan builds"
        );
        for p in named {
            assert!(
                built.contains(p),
                "{p} is in the table's simurvan or nonfree list, but no packaging/*/PKGBUILD builds it"
            );
        }
    }

    /// `NONFREE_PACKAGES` of `packaging/repo.conf`: what `[simurvan-nonfree]`
    /// may carry (ADR 0043).
    fn nonfree_packages() -> BTreeSet<String> {
        let p = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../packaging/repo.conf");
        std::fs::read_to_string(p)
            .unwrap_or_default()
            .lines()
            .filter_map(|l| l.strip_prefix("NONFREE_PACKAGES="))
            .flat_map(|v| v.trim_matches('"').split_whitespace())
            .map(str::to_owned)
            .collect()
    }

    #[test]
    fn every_nonfree_package_of_the_table_is_one_the_nonfree_repository_carries() {
        // A package the table calls nonfree but repo.conf does not would be
        // refused by every publish (publish-github.sh), and one that is not
        // free but listed under packages or simurvan would end up in the
        // mirrored [simurvan]: both are caught here.
        let carried = nonfree_packages();
        assert!(
            carried.contains("nvidia-580xx") && carried.contains("nvidia-580xx-utils"),
            "packaging/repo.conf not read: {carried:?}"
        );
        let t = table();
        for r in &t.rows {
            for p in &r.nonfree {
                assert!(
                    carried.contains(p),
                    "row {}: {p} is nonfree here but not in NONFREE_PACKAGES",
                    r.id
                );
            }
            for p in r.packages.iter().chain(&r.simurvan) {
                assert!(
                    !carried.contains(p),
                    "row {}: {p} is not free software: it belongs under nonfree",
                    r.id
                );
            }
        }
    }

    #[test]
    fn desktop_nvidia_kepler_stays_on_nouveau() {
        let p = file("desktop-nvidia-kepler.txt");
        assert_eq!(strs(&p.packages), ["intel-ucode"]);
        assert!(p.simurvan.is_empty() && p.cmdline.is_empty(), "{p:?}");
        assert_eq!(rows(&p), ["intel-microcode", "nvidia-nouveau"]);
        assert!(p.notes[0].1.contains("nouveau"));
    }

    #[test]
    fn desktop_nvidia_blackwell() {
        let p = file("desktop-nvidia-blackwell.txt");
        assert_eq!(
            strs(&p.packages),
            [
                "amd-ucode",
                "libva-nvidia-driver",
                "nvidia-open",
                "nvidia-utils",
                "vulkan-radeon"
            ]
        );
        assert_eq!(strs(&p.cmdline), NVIDIA_ARGS);
        assert_eq!(
            rows(&p),
            ["amd-microcode", "amd-gpu", "nvidia-turing-and-newer"]
        );
        assert!(p.services.is_empty(), "open modules: no suspend services");
        // A desktop: the screen is where the firmware showed its own.
        assert_eq!(p.primary_gpu.as_deref(), Some("0000:01:00.0"));
        assert!(!rows(&p).contains(&"nvidia-hybrid"));
    }

    // ---------------------------------------- current generation (ADR 0044)

    #[test]
    fn intel_lunar_lake_and_panther_lake_laptops() {
        for name in [
            "laptop-intel-lunar-lake.txt",
            "laptop-intel-panther-lake.txt",
        ] {
            let p = file(name);
            // The Lunar Lake laptop is a Dell XPS 13: Dell's firmware tools
            // too (ADR 0047); the Panther Lake one is a ThinkPad: nothing.
            let dell = name.contains("lunar");
            let mut want_rows = vec![
                "intel-microcode",
                "intel-thermald",
                "intel-gpu",
                "intel-npu",
                "intel-ipu7-camera",
                "sensor-hub",
                "thunderbolt",
            ];
            let mut want_pkgs = vec![
                "bolt",
                "iio-sensor-proxy",
                "intel-media-driver",
                "intel-ucode",
                "libcamera",
                "pipewire-libcamera",
                "thermald",
                "vpl-gpu-rt",
                "vulkan-intel",
            ];
            if dell {
                want_rows.push("dell");
                want_pkgs.insert(5, "libsmbios");
            }
            assert_eq!(rows(&p), want_rows, "{name}");
            assert_eq!(strs(&p.packages), want_pkgs, "{name}");
            assert_eq!(strs(&p.services), ["thermald.service"], "{name}");
            assert!(p.cmdline.is_empty() && p.modprobe.is_empty(), "{name}");
            assert_eq!(p.primary_gpu.as_deref(), Some("0000:00:02.0"));
            let noted: Vec<&str> = p.notes.iter().map(|(r, _)| r.as_str()).collect();
            let mut want_notes = vec![
                "intel-npu",
                "intel-ipu7-camera",
                "sensor-hub",
                "thunderbolt",
            ];
            if dell {
                want_notes.push("dell");
            }
            assert_eq!(noted, want_notes, "{name}");
            // The NPU's user space is said, not installed.
            assert!(p.notes[0].1.contains("intel-npu-driver"), "{:?}", p.notes);
            assert!(!p.packages.iter().any(|x| x == "intel-npu-driver"));
            // Wi-Fi 7 and Bluetooth need nothing but the base set.
            assert!(
                !p.fired
                    .iter()
                    .any(|f| f.because.iter().any(|b| b.contains("0000:00:14."))),
                "{name}: a row took the Wi-Fi or Bluetooth"
            );
        }
        let lnl = file("laptop-intel-lunar-lake.txt");
        assert_eq!(lnl.fired[2].because, ["pci 0000:00:02.0 [8086:64a0]"]);
        assert_eq!(lnl.fired[6].because, ["pci 0000:00:0d.2 [8086:a833]"]);
    }

    #[test]
    fn intel_nova_lake_laptop_is_cpu_family_18() {
        // Nova Lake is family 18 in /proc/cpuinfo, not 6 (ADR 0047): the
        // laptop gets thermald, by its own block of the row.
        let p = file("laptop-intel-nova-lake.txt");
        assert_eq!(rows(&p), ["intel-microcode", "intel-thermald", "intel-gpu"]);
        assert_eq!(
            p.fired[1].because,
            ["battery", "cpu GenuineIntel family 18 model 3"]
        );
        assert_eq!(
            strs(&p.packages),
            [
                "intel-media-driver",
                "intel-ucode",
                "thermald",
                "vpl-gpu-rt",
                "vulkan-intel"
            ]
        );
        assert_eq!(strs(&p.services), ["thermald.service"]);
        assert_eq!(p.primary_gpu.as_deref(), Some("0000:00:02.0"));
    }

    /// The rows a machine of one CPU line (`cpu VENDOR FAMILY MODEL
    /// FLAGS`) fires, with or without a battery.
    fn cpu_rows(cpu: &str, battery: bool) -> Vec<String> {
        let mut m = format!("cpu {cpu}\n");
        if battery {
            m.push_str("battery BAT0 50 Discharging\n");
        }
        plan_of(&m, "x86_64")
            .fired
            .into_iter()
            .map(|f| f.row)
            .collect()
    }

    #[test]
    fn thermald_by_cpu_family_and_model_and_never_elsewhere() {
        let both = ["intel-microcode", "intel-thermald"];
        let ucode = ["intel-microcode"];
        for (cpu, battery, want, what) in [
            (
                "GenuineIntel 18 3 fpu",
                true,
                &both[..],
                "Nova Lake-P laptop",
            ),
            (
                "GenuineIntel 18 1 fpu",
                true,
                &both,
                "Nova Lake-S in a laptop",
            ),
            (
                "GenuineIntel 18 6 fpu",
                true,
                &both,
                "Razor Lake: the same family",
            ),
            (
                "GenuineIntel 18 3 fpu",
                false,
                &ucode,
                "Nova Lake desktop: no thermald",
            ),
            (
                "GenuineIntel 18 3 fpu hypervisor",
                true,
                &[],
                "a VM's guest: neither",
            ),
            (
                "GenuineIntel 19 1 fpu",
                true,
                &ucode,
                "family 19 is Xeon: thermald does not know it",
            ),
            (
                "GenuineIntel 6 42 fpu",
                true,
                &both,
                "Sandy Bridge, the first thermald knows",
            ),
            (
                "GenuineIntel 6 41 fpu",
                true,
                &ucode,
                "older than Sandy Bridge",
            ),
            (
                "GenuineIntel 15 3 fpu",
                true,
                &ucode,
                "a Pentium 4 (family 15): not family 18",
            ),
            (
                "AuthenticAMD 26 36 fpu",
                true,
                &["amd-microcode"],
                "AMD Zen 5 laptop",
            ),
        ] {
            assert_eq!(cpu_rows(cpu, battery), want, "{what}: {cpu}");
        }
    }

    #[test]
    fn dell_laptops_get_dell_s_tools_and_nothing_else_does() {
        let dell = |dmi: &str, battery: bool| {
            let mut m = format!("dmi sys_vendor {dmi}\n");
            if battery {
                m.push_str("battery BAT0 50 Discharging\n");
            }
            plan_of(&m, "x86_64")
        };
        let p = dell("Dell Inc.", true);
        assert_eq!(rows(&p), ["dell"]);
        assert_eq!(strs(&p.packages), ["libsmbios"]);
        assert_eq!(p.fired[0].because, ["battery", "dmi sys_vendor=Dell Inc."]);
        assert!(p.notes[0].1.contains("smbios-battery-ctl"), "{:?}", p.notes);
        // The case of a DMI string is not counted.
        assert_eq!(rows(&dell("DELL INC.", true)), ["dell"]);
        // A Dell desktop or server: no battery, no row.
        assert_eq!(rows(&dell("Dell Inc.", false)), Vec::<&str>::new());
        // Other makers: nothing of Dell's.
        for other in ["LENOVO", "HP", "Dell Computer Corporation", "Alienware"] {
            assert!(dell(other, true).fired.is_empty(), "{other}");
        }
        // And not on aarch64 (libsmbios is x86's SMBIOS).
        let m = "dmi sys_vendor Dell Inc.\nbattery BAT0 50 Discharging\n";
        assert_eq!(rows(&plan_of(m, "aarch64")), Vec::<&str>::new());
    }

    #[test]
    fn nvidia_suspend_services_only_for_nvidia_s_own_modules() {
        // ADR 0047: NVIDIA's open modules (595+) keep video memory across
        // suspend through the kernel's notifiers, and Arch disables the
        // services for them; NVIDIA's own 580 modules need all three.
        let t = table();
        let row = |id: &str| t.rows.iter().find(|r| r.id == id);
        let (Some(open), Some(legacy)) = (
            row("nvidia-turing-and-newer"),
            row("nvidia-maxwell-pascal-volta"),
        ) else {
            assert!(
                t.rows.is_empty(),
                "both NVIDIA driver rows are in the table"
            );
            return;
        };
        assert!(open.services.is_empty(), "{:?}", open.services);
        assert_eq!(
            strs(&legacy.services),
            [
                "nvidia-hibernate.service",
                "nvidia-resume.service",
                "nvidia-suspend.service"
            ]
        );
        // VA-API on NVDEC wherever NVIDIA's driver is; nouveau and the
        // aarch64 placeholder get nothing of it.
        for r in [open, legacy] {
            assert!(
                r.packages.iter().any(|p| p == "libva-nvidia-driver"),
                "{}",
                r.id
            );
        }
        for id in ["nvidia-nouveau", "nvidia-n1x", "nvidia-hybrid"] {
            let r = row(id);
            assert!(r.is_some(), "{id}");
            assert!(
                r.is_some_and(|r| r.services.is_empty()
                    && !r.packages.iter().any(|p| p == "libva-nvidia-driver")),
                "{id}"
            );
        }
        // And on a machine: a Kepler GPU on nouveau gets neither.
        let p = file("desktop-nvidia-kepler.txt");
        assert!(!p.packages.iter().any(|x| x == "libva-nvidia-driver") && p.services.is_empty());
    }

    #[test]
    fn intel_arrow_lake_desktop() {
        let p = file("desktop-intel-arrow-lake.txt");
        assert_eq!(rows(&p), ["intel-microcode", "intel-gpu", "intel-npu"]);
        assert_eq!(
            strs(&p.packages),
            [
                "intel-media-driver",
                "intel-ucode",
                "vpl-gpu-rt",
                "vulkan-intel"
            ]
        );
        assert!(p.services.is_empty(), "a desktop: no thermald");
    }

    #[test]
    fn intel_arrow_lake_laptop_with_nvidia_blackwell() {
        let p = file("laptop-intel-arrow-lake-nvidia-blackwell.txt");
        assert_eq!(
            rows(&p),
            [
                "intel-microcode",
                "intel-thermald",
                "intel-gpu",
                "nvidia-turing-and-newer",
                "nvidia-hybrid",
                "intel-npu",
                "intel-ipu-camera",
                "thunderbolt"
            ]
        );
        assert_eq!(
            strs(&p.packages),
            [
                "bolt",
                "intel-media-driver",
                "intel-ucode",
                "libcamera",
                "libva-nvidia-driver",
                "nvidia-open",
                "nvidia-prime",
                "nvidia-utils",
                "pipewire-libcamera",
                "thermald",
                "vpl-gpu-rt",
                "vulkan-intel"
            ]
        );
        assert_eq!(strs(&p.cmdline), NVIDIA_ARGS);
        assert!(p.nonfree.is_empty() && p.simurvan.is_empty(), "{p:?}");
        assert_eq!(p.primary_gpu.as_deref(), Some("0000:00:02.0"));
        assert_eq!(p.fired[3].because, ["pci 0000:01:00.0 [10de:2d58]"]);
    }

    #[test]
    fn amd_strix_point_and_strix_halo() {
        let p = file("laptop-amd-strix-point.txt");
        assert_eq!(
            rows(&p),
            [
                "amd-microcode",
                "amd-gpu",
                "amd-npu",
                "sensor-hub",
                "thunderbolt"
            ]
        );
        assert_eq!(
            strs(&p.packages),
            ["amd-ucode", "bolt", "iio-sensor-proxy", "vulkan-radeon"]
        );
        // amd-pstate's EPP is the kernel's default and power-profiles-daemon
        // is in the base set: nothing to set (ADR 0044).
        assert!(p.cmdline.is_empty() && p.services.is_empty(), "{p:?}");
        assert!(p.notes[0].1.contains("xrt-plugin-amdxdna"), "{:?}", p.notes);
        // The USB4 host is taken by its bound driver, whoever made it.
        assert_eq!(p.fired[4].because, ["pci 0000:c6:00.5 [1022:1668]"]);
        let h = file("laptop-amd-strix-halo.txt");
        assert_eq!(rows(&h), ["amd-microcode", "amd-gpu", "amd-npu"]);
        assert_eq!(strs(&h.packages), ["amd-ucode", "vulkan-radeon"]);
    }

    #[test]
    fn amd_zen5_desktop_with_rdna4() {
        let p = file("desktop-amd-rdna4.txt");
        assert_eq!(rows(&p), ["amd-microcode", "amd-gpu"]);
        assert_eq!(strs(&p.packages), ["amd-ucode", "vulkan-radeon"]);
        assert_eq!(
            p.fired[1].because,
            [
                "pci 0000:03:00.0 [1002:7550]",
                "pci 0000:7a:00.0 [1002:13c0]"
            ]
        );
        assert_eq!(p.primary_gpu.as_deref(), Some("0000:03:00.0"));
    }

    #[test]
    fn marvell_wifi_gets_its_firmware() {
        // The Surface Pro's 88W8897: linux-firmware does not pull
        // linux-firmware-marvell (found by the coverage test, ADR 0044).
        let p = plan_of("pci 0000:01:00.0 0280 11ab:2b38 mwifiex_pcie\n", "x86_64");
        assert_eq!(rows(&p), ["marvell-wifi"]);
        assert_eq!(strs(&p.packages), ["linux-firmware-marvell"]);
        let p = plan_of("pci 0000:01:00.0 0280 8086:2725 iwlwifi\n", "x86_64");
        assert!(p.fired.is_empty(), "Intel Wi-Fi needs only the base set");
    }

    /// The plan the `broadcom-wl` row gives, alone, for `because` (ADR
    /// 0068 decision 3): exactly this, nothing else.
    fn broadcom_wl(because: &str) -> Plan {
        let t = table();
        let row = t.rows.iter().find(|r| r.id == "broadcom-wl");
        assert!(
            row.is_some_and(|r| r.note.is_some()),
            "the broadcom-wl row says its note"
        );
        Plan {
            packages: vec![
                "broadcom-wl-dkms".into(),
                "dkms".into(),
                "linux-headers".into(),
            ],
            dkms: vec!["wl".into()],
            fired: vec![Fired {
                row: "broadcom-wl".into(),
                reason: row.map(|r| r.reason.clone()).unwrap_or_default(),
                because: vec![because.into()],
            }],
            notes: vec![(
                "broadcom-wl".into(),
                row.and_then(|r| r.note.clone()).unwrap_or_default(),
            )],
            ..Plan::default()
        }
    }

    #[test]
    fn broadcom_wifi_only_wl_drives_gets_wl_built_by_dkms() {
        // BCM4360 behind bcma (no core driver takes it): wl.
        assert_eq!(
            plan_of(
                "pci 0000:03:00.0 0280 14e4:43a0 bcma-pci-bridge\n",
                "x86_64"
            ),
            broadcom_wl("pci 0000:03:00.0 [14e4:43a0]")
        );
        // BCM4331 (b43's, whose firmware is in no package) and BCM4352.
        for (ids, drv) in [("14e4:4331", "bcma-pci-bridge"), ("14e4:43b1", "-")] {
            assert_eq!(
                plan_of(&format!("pci 0000:02:00.0 0280 {ids} {drv}\n"), "x86_64"),
                broadcom_wl(&format!("pci 0000:02:00.0 [{ids}]")),
                "{ids}"
            );
        }
        // BCM4311 behind ssb: b43's, firmware in no package: wl.
        assert_eq!(
            plan_of("pci 0000:04:00.0 0280 14e4:4311 b43-pci-bridge\n", "x86_64"),
            broadcom_wl("pci 0000:04:00.0 [14e4:4311]")
        );
        // Only on x86_64: wl's binary is x86-64.
        assert_eq!(
            plan_of(
                "pci 0000:03:00.0 0280 14e4:43a0 bcma-pci-bridge\n",
                "aarch64"
            ),
            Plan::default()
        );
    }

    #[test]
    fn a_broadcom_id_brcmfmac_takes_on_one_board_is_wls_on_every_other() {
        // 14e4:4365 on Dell's board 1028:0016 is BCM43142: wl's alone
        // (bcma binds it there, no core driver takes it).
        assert_eq!(
            plan_of(
                "pci 0000:02:00.0 0280 14e4:4365 bcma-pci-bridge sub=1028:0016\n",
                "x86_64"
            ),
            broadcom_wl("pci 0000:02:00.0 [14e4:4365]")
        );
        // On Broadcom's own board 14e4:4365 it is BCM4366: brcmfmac's.
        assert_eq!(
            plan_of(
                "pci 0000:02:00.0 0280 14e4:4365 brcmfmac sub=14e4:4365\n",
                "x86_64"
            ),
            Plan::default()
        );
        // 14e4:4355 the same way.
        assert_eq!(
            plan_of(
                "pci 0000:02:00.0 0280 14e4:4355 brcmfmac sub=14e4:4355\n",
                "x86_64"
            ),
            Plan::default()
        );
        assert_eq!(
            plan_of(
                "pci 0000:02:00.0 0280 14e4:4355 - sub=17aa:0001\n",
                "x86_64"
            ),
            broadcom_wl("pci 0000:02:00.0 [14e4:4355]")
        );
        // sysfs not saying the board: wl's (only brcmfmac's own board is
        // left out, and that one is said).
        assert_eq!(
            plan_of("pci 0000:02:00.0 0280 14e4:4365 -\n", "x86_64"),
            broadcom_wl("pci 0000:02:00.0 [14e4:4365]")
        );
    }

    #[test]
    fn a_broadcom_chip_the_kernel_drives_gets_no_wl() {
        for line in [
            // brcmsmac on bcma: BCM4313, BCM43224, BCM43225.
            "pci 0000:02:00.0 0280 14e4:4727 bcma-pci-bridge",
            "pci 0000:02:00.0 0280 14e4:4353 bcma-pci-bridge",
            "pci 0000:02:00.0 0280 14e4:4357 bcma-pci-bridge",
            // brcmfmac on every board: BCM4350, BCM4356 PCIe.
            "pci 0000:02:00.0 0280 14e4:4354 brcmfmac",
            "pci 0000:02:00.0 0280 14e4:43a3 brcmfmac",
            // Not wl's: BCM4306 behind ssb (b43's, firmware in no
            // package: unsupported), BCM43227 behind bcma (the same), a
            // Broadcom Ethernet.
            "pci 0000:02:00.0 0280 14e4:4306 b43-pci-bridge",
            "pci 0000:02:00.0 0280 14e4:a8db bcma-pci-bridge",
            "pci 0000:02:00.0 0200 14e4:1677 tg3",
        ] {
            assert_eq!(
                plan_of(&format!("{line}\n"), "x86_64"),
                Plan::default(),
                "{line}"
            );
        }
    }

    #[test]
    fn a_dkms_row_and_a_board_exception_are_held_to_their_form() {
        let bad = Table::parse(
            r#"
version = 1
[[row]]
id = "t"
reason = "r"
source = ["s"]
packages = ["x-dkms"]
dkms = ["Bad-Name", ""]
[[row.when]]
[row.when.pci]
vendor = 0x14e4
not_subsystems = [[0x14e4, 0x4365], [0x14e4, 0x4365]]
"#,
        );
        let all = match bad {
            Err(Error::Invalid(p)) => p.join("\n"),
            other => format!("not refused: {other:?}"),
        };
        for want in [
            r#"dkms module name "Bad-Name""#,
            r#"dkms module name """#,
            "does not give dkms",
            "does not give linux-headers",
            "not_subsystems without devices",
            "subsystem 14e4:4365 listed twice",
        ] {
            assert!(all.contains(want), "{want}: {all}");
        }
    }

    #[test]
    fn a_gma500_is_not_an_intel_gpu_of_mesa() {
        let p = plan_of("pci 0000:00:02.0 0300 8086:0be1 gma500_gfx\n", "x86_64");
        assert_eq!(rows(&p), ["intel-gpu-gma500"]);
        assert!(p.packages.is_empty(), "{p:?}");
    }

    #[test]
    fn a_driver_row_takes_any_maker() {
        // vendor may be left out only with drivers.
        let t = Table::parse(
            r#"
version = 1
[[row]]
id = "t"
reason = "r"
source = ["s"]
packages = ["bolt"]
[[row.when]]
[row.when.pci]
drivers = ["thunderbolt"]
"#,
        );
        assert!(t.is_ok(), "{t:?}");
        let Ok(t) = t else { return };
        for v in [0x8086, 0x1022, 0x1b21] {
            let m = Facts {
                pci: vec![crate::hardware::Pci {
                    slot: "0000:00:0d.2".into(),
                    class: 0x0c_0340,
                    vendor: v,
                    device: 0x1234,
                    subsystem: None,
                    driver: Some("thunderbolt".into()),
                }],
                ..Facts::default()
            };
            assert_eq!(rows(&plan_for(&t, &m)), ["t"], "{v:#06x}");
        }
        let bad = Table::parse(
            r#"
version = 1
[[row]]
id = "t"
reason = "r"
source = ["s"]
note = "n"
[[row.when]]
[row.when.pci]
class = 0x03
devices = [1]
"#,
        );
        let all = match bad {
            Err(Error::Invalid(p)) => p.join("\n"),
            other => format!("not refused: {other:?}"),
        };
        assert!(all.contains("pci without vendor or drivers"), "{all}");
        assert!(
            all.contains("pci devices or ranges without vendor"),
            "{all}"
        );
    }

    /// ADR 0068 (decided 2026-12-07): a note that says part of the
    /// machine does not work names what works instead (`warn`), which
    /// doctor gives with its warning; `warn` is only for such a note.
    #[test]
    fn a_note_that_says_hardware_does_not_work_names_what_works_instead() {
        let t = table();
        let warned: Vec<&str> = t
            .rows
            .iter()
            .filter(|r| r.warn.is_some())
            .map(|r| r.id.as_str())
            .collect();
        assert_eq!(warned, ["microsoft-surface", "apple-t2"]);
        let row = |extra: &str| {
            format!(
                "version = 1\n[[row]]\nid = \"t\"\nreason = \"r\"\nsource = [\"s\"]\n{extra}\n[[row.when]]\n[row.when.dmi]\nsys_vendor = \"X\"\n"
            )
        };
        let refused = |extra: &str| match Table::parse(&row(extra)) {
            Err(Error::Invalid(p)) => p.join("\n"),
            other => format!("not refused: {other:?}"),
        };
        for note in [
            "the touch screen is not supported yet",
            "the keyboard will not work",
            "sound does not work",
        ] {
            assert!(
                refused(&format!("note = \"{note}\""))
                    .contains("says part of this machine does not work"),
                "{note}"
            );
            assert!(
                Table::parse(&row(&format!("note = \"{note}\"\nwarn = \"a USB mouse\""))).is_ok()
            );
        }
        assert!(
            refused("packages = [\"x\"]\nwarn = \"a USB mouse\"").contains("warn without a note")
        );
        assert!(refused("note = \"n will not work\"\nwarn = \" \"").contains("empty warn"));
        // A note that only says something may be slow or may not work
        // asks for nothing.
        assert!(Table::parse(&row("note = \"the camera may not work at all\"")).is_ok());
    }

    #[test]
    fn virtual_machines_get_no_gpu_driver() {
        for name in ["qemu-q35-ovmf.txt", "qemu-virtio-gpu.txt"] {
            let p = file(name);
            assert_eq!(
                p,
                Plan {
                    primary_gpu: p.primary_gpu.clone(),
                    ..Plan::default()
                },
                "{name}"
            );
        }
        assert_eq!(
            file("qemu-virtio-gpu.txt").primary_gpu.as_deref(),
            Some("0000:00:01.0")
        );
    }

    #[test]
    fn a_vmware_machine_gets_its_guest_tools_and_no_gpu_driver() {
        // ADR 0253: without vmtoolsd the virtual GPU prefers 1280x800 and
        // the host stretches it; with it, the host's size is preferred.
        let p = file("vmware-workstation.txt");
        assert_eq!(rows(&p), ["vmware-guest"]);
        assert_eq!(strs(&p.packages), ["open-vm-tools"]);
        assert_eq!(strs(&p.services), ["vmtoolsd.service"]);
        assert_eq!(p.fired[0].because, ["dmi sys_vendor=VMware, Inc."]);
        // QEMU's machines are not VMware's: still nothing.
        assert_eq!(rows(&file("qemu-virtio-gpu.txt")), Vec::<&str>::new());
    }

    #[test]
    fn microsoft_surface() {
        let p = file("surface-laptop-3.txt");
        assert_eq!(
            strs(&p.packages),
            [
                "intel-media-driver",
                "intel-ucode",
                "thermald",
                "vulkan-intel"
            ]
        );
        assert_eq!(
            rows(&p),
            [
                "intel-microcode",
                "intel-thermald",
                "intel-gpu-gen8-to-gen11",
                "microsoft-surface"
            ]
        );
        assert_eq!(
            p.fired[3].because,
            [
                "dmi sys_vendor=Microsoft Corporation",
                "dmi product_name=Surface Laptop 3"
            ]
        );
        assert_eq!(p.notes.len(), 1);
        assert_eq!(p.notes[0].0, "microsoft-surface");
    }

    #[test]
    fn framework_laptop() {
        let p = file("framework-13-intel.txt");
        assert_eq!(
            strs(&p.packages),
            [
                "framework-system",
                "intel-media-driver",
                "intel-ucode",
                "thermald",
                "vpl-gpu-rt",
                "vulkan-intel"
            ]
        );
        assert_eq!(
            rows(&p),
            [
                "intel-microcode",
                "intel-thermald",
                "intel-gpu",
                "framework"
            ]
        );
        assert_eq!(p.fired[3].because, ["dmi sys_vendor=Framework"]);
    }

    #[test]
    fn asus_rog_by_its_name_or_by_its_keyboard() {
        let p = plan_of(
            "dmi sys_vendor ASUSTeK COMPUTER INC.\ndmi product_family ROG Zephyrus G14\n",
            "x86_64",
        );
        assert_eq!(rows(&p), ["asus-rog"]);
        assert_eq!(strs(&p.packages), ["asusctl"]);
        let p = plan_of("usb 1-3:1.0 03/01/01 0b05:19b6 usbhid\n", "x86_64");
        assert_eq!(p.fired[0].because, ["usb [0b05:19b6]"]);
        // An ASUS that is neither: nothing.
        let p = plan_of(
            "dmi sys_vendor ASUSTeK COMPUTER INC.\ndmi product_family Vivobook\n",
            "x86_64",
        );
        assert!(p.fired.is_empty(), "{p:?}");
    }

    #[test]
    fn an_old_amd_gpu_on_radeon_gets_no_vulkan() {
        let p = plan_of(
            "pci 0000:01:00.0 0300 1002:6798 radeon\npci 0000:05:00.0 0300 1002:1681 amdgpu\n",
            "x86_64",
        );
        // Each GPU is classified on its own: the old card by radeon, the
        // other by amdgpu.
        assert_eq!(rows(&p), ["amd-gpu-radeon-driver", "amd-gpu"]);
        assert_eq!(strs(&p.packages), ["vulkan-radeon"]);
        assert_eq!(p.fired[0].because, ["pci 0000:01:00.0 [1002:6798]"]);
        assert_eq!(p.fired[1].because, ["pci 0000:05:00.0 [1002:1681]"]);
    }

    #[test]
    fn two_nvidia_drivers_never_both() {
        // A Turing card and a Pascal card: one driver only, the first row;
        // the plan says which GPU it leaves out.
        let p = plan_of(
            "pci 0000:01:00.0 0300 10de:1e07 nouveau\npci 0000:02:00.0 0300 10de:1b80 nouveau\n",
            "x86_64",
        );
        assert_eq!(rows(&p), ["nvidia-turing-and-newer"]);
        assert_eq!(p.simurvan, Vec::<String>::new());
        assert_eq!(p.nonfree, Vec::<String>::new());
        assert_eq!(p.notes.len(), 1);
        assert_eq!(p.notes[0].0, "nvidia-maxwell-pascal-volta");
        assert!(p.notes[0].1.contains("0000:02:00.0"), "{:?}", p.notes);
    }

    #[test]
    fn the_plan_is_the_same_every_time() {
        let a = file("laptop-intel-nvidia-turing.txt");
        let b = file("laptop-intel-nvidia-turing.txt");
        assert_eq!(a, b);
        assert_eq!(a.render(), b.render());
        let text = a.render();
        assert!(text.starts_with("# Simurvan hardware plan (ADR 0042)"));
        assert!(text.contains("\nprimary-gpu\t0000:00:02.0\n"), "{text}");
        assert!(text.contains("\npackage\tnvidia-open\n"));
        assert!(text.contains("\ncmdline\tnvidia_drm.modeset=1\n"));
        assert!(text.contains("\nrow\tnvidia-turing-and-newer\tpci 0000:01:00.0 [10de:1f91]\t"));
        assert!(serde_json::to_string(&a).is_ok_and(|j| j.contains("\"primary_gpu\"")));
    }

    #[test]
    fn a_bad_table_is_refused_with_every_reason() {
        let t = Table::parse(
            r#"
version = 1
exclusive = ["nope"]
[[row]]
id = "A"
reason = ""
source = []
packages = ["Bad Name"]
simurvan = ["Bad Name"]
nonfree = ["Bad Name"]
cmdline = ["x=1"]
modprobe = ["install foo /bin/true"]
services = ["foo"]
[[row.when]]
arch = ["riscv64"]
[row.when.pci]
vendor = 0x10de
ranges = [[0x2000, 0x1000]]
devices = [1, 1]
[[row]]
id = "b"
reason = "r"
source = ["s"]
cmdline = ["x=2"]
[[row.when]]
battery = true
[row.when.dmi]
"#,
        );
        assert!(matches!(t, Err(Error::Invalid(_))), "not refused: {t:?}");
        let all = match t {
            Err(Error::Invalid(p)) => p.join("\n"),
            _ => String::new(),
        };
        for want in [
            "exclusive group nope has no row",
            "row A: id is not lowercase-with-dashes",
            "row A: no reason",
            "row A: no source",
            "row A: package name \"Bad Name\"",
            "row A: Bad Name is both in packages and simurvan",
            "row A: Bad Name is in nonfree and in packages or simurvan",
            "row A: modprobe line",
            "row A: unit \"foo\"",
            "row A: when #1: arch \"riscv64\"",
            "row A: when #1: range [0x2000, 0x1000] is backwards",
            "row A: when #1: device 0x0001 listed twice",
            "row b: kernel argument x is \"2\" here and \"1\" in row A",
            "row b: when #1: dmi with no field",
        ] {
            assert!(all.contains(want), "missing {want:?} in:\n{all}");
        }
        // A field the format does not have is refused too.
        assert!(matches!(
            Table::parse("version = 1\nrow = []\ncolour = 1\n"),
            Err(Error::Parse(_))
        ));
    }

    #[test]
    fn modprobe_and_services_reach_the_plan() {
        // The shipped table has no modprobe row yet; a table of one shows
        // the way through.
        let t = Table::parse(
            r#"
version = 1
[[row]]
id = "t"
reason = "r"
source = ["s"]
modprobe = ["options snd_hda_intel power_save=0"]
services = ["b.service", "a.service"]
[[row.when]]
[row.when.usb]
vendor = 0x046d
"#,
        );
        assert!(t.is_ok(), "{t:?}");
        let Ok(t) = t else { return };
        let m = Facts {
            usb: vec![(0x046d, 0xc52b)],
            ..Facts::default()
        };
        let p = plan_for(&t, &m);
        assert_eq!(strs(&p.modprobe), ["options snd_hda_intel power_save=0"]);
        assert_eq!(strs(&p.services), ["a.service", "b.service"]);
    }

    #[test]
    fn globs() {
        assert!(glob("Surface*", "Surface Laptop 3"));
        assert!(glob("*ROG*", "ROG Zephyrus G14"));
        assert!(glob("asus*", "ASUSTeK COMPUTER INC."));
        assert!(glob("Framework", "Framework"));
        assert!(!glob("Framework", "Framework Computer"));
        assert!(!glob("*TUF*", "Vivobook"));
        assert!(glob("a*b*c", "a-b-b-c"));
        assert!(!glob("a*bc", "abc-"));
        assert!(!glob("ab*ba", "aba"));
    }

    #[test]
    fn cpuinfo_first_processor() {
        let c = cpu(
            "processor\t: 0\nvendor_id\t: GenuineIntel\ncpu family\t: 6\nmodel\t\t: 140\nflags\t\t: fpu vme hypervisor\n\nprocessor\t: 1\nvendor_id\t: Other\n",
        );
        assert_eq!(
            c.map(|c| (c.vendor, c.family, c.model, c.flags.contains("hypervisor"))),
            Some(("GenuineIntel".into(), Some(6), Some(140), true))
        );
        // aarch64's cpuinfo has no vendor_id: no CPU rows fire.
        assert_eq!(
            cpu("processor\t: 0\nBogoMIPS\t: 48.00\nCPU implementer\t: 0x41\n"),
            None
        );
        assert_eq!(cpu(""), None);
    }
}
