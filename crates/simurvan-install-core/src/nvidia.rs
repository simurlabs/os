//! Which NVIDIA driver a GPU takes, by its PCI device id (ADR 0053).
//!
//! The hardware table's `nvidia-driver` group (ADR 0042 decision 3) is the
//! only list: [`class_in`] asks it about one device id, the same way the
//! install's plan does, and names the row that took it as a [`Class`].
//! Nothing here repeats an id, so the machine report, doctor and the
//! install can never disagree about a GPU.

use crate::hardware::Pci;
use crate::hardware_plan::{Facts, Table, plan_for};
use std::path::Path;

/// NVIDIA's PCI vendor id.
pub const VENDOR: u16 = 0x10de;
/// The table's group whose rows choose an NVIDIA driver.
pub const GROUP: &str = "nvidia-driver";

/// The driver class of an NVIDIA GPU: one per row of [`GROUP`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Class {
    /// Turing and newer (`nvidia-turing-and-newer`): NVIDIA's open kernel
    /// modules.
    Open,
    /// Maxwell, Pascal, Volta (`nvidia-maxwell-pascal-volta`): NVIDIA's 580
    /// legacy branch from `[simurvan-nonfree]`.
    Legacy580,
    /// N1X (RTX Spark) and GB10 on aarch64 (`nvidia-n1x`): no driver yet.
    N1x,
    /// Kepler and older, or an id on neither of NVIDIA's lists
    /// (`nvidia-nouveau`): the kernel's own nouveau.
    Nouveau,
}

impl Class {
    /// The class of the table row `id`, if it is one of [`GROUP`]'s.
    #[must_use]
    pub fn of_row(id: &str) -> Option<Self> {
        match id {
            "nvidia-turing-and-newer" => Some(Self::Open),
            "nvidia-maxwell-pascal-volta" => Some(Self::Legacy580),
            "nvidia-n1x" => Some(Self::N1x),
            "nvidia-nouveau" => Some(Self::Nouveau),
            _ => None,
        }
    }

    /// The table row this class is.
    #[must_use]
    pub fn row(self) -> &'static str {
        match self {
            Self::Open => "nvidia-turing-and-newer",
            Self::Legacy580 => "nvidia-maxwell-pascal-volta",
            Self::N1x => "nvidia-n1x",
            Self::Nouveau => "nvidia-nouveau",
        }
    }

    /// The GPU's generation, as a person says it.
    #[must_use]
    pub fn generation(self) -> &'static str {
        match self {
            Self::Open => "Turing or newer",
            Self::Legacy580 => "Maxwell, Pascal or Volta",
            Self::N1x => "N1X or GB10",
            Self::Nouveau => "Kepler or older",
        }
    }

    /// The driver Simurvan gives it.
    #[must_use]
    pub fn driver(self) -> &'static str {
        match self {
            Self::Open => "nvidia-open (NVIDIA's open kernel modules)",
            Self::Legacy580 => "NVIDIA's 580 legacy driver (nvidia-580xx, [simurvan-nonfree])",
            Self::N1x => "none yet (its kernel comes in a later change)",
            Self::Nouveau => "nouveau (the kernel's own driver)",
        }
    }

    /// Kernel module packages that certainly cannot drive this class:
    /// NVIDIA's open modules need the GSP processor Turing brought, and
    /// the 580 branch dropped Kepler (its last driver is 470). Arch's own
    /// `nvidia` and `nvidia-dkms` are left out: what they drive depends on
    /// their version.
    #[must_use]
    pub fn cannot_drive(self) -> &'static [&'static str] {
        match self {
            Self::Open | Self::N1x => &[],
            Self::Legacy580 => &["nvidia-open", "nvidia-open-dkms"],
            Self::Nouveau => &[
                "nvidia-open",
                "nvidia-open-dkms",
                "nvidia-580xx",
                "nvidia-580xx-dkms",
            ],
        }
    }
}

/// The user space that comes with a kernel module package: removed with
/// it, because it keeps nouveau off (Arch's nvidia-utils.conf
/// blacklists nouveau).
#[must_use]
pub fn user_space(module_package: &str) -> Option<&'static str> {
    match module_package {
        "nvidia-open" | "nvidia-open-dkms" | "nvidia" | "nvidia-dkms" => Some("nvidia-utils"),
        "nvidia-580xx" | "nvidia-580xx-dkms" => Some("nvidia-580xx-utils"),
        _ => None,
    }
}

/// The class `table` gives an NVIDIA display device with id `device` on
/// `arch`; `None` when no row of [`GROUP`] takes it (a broken table).
#[must_use]
pub fn class_in(table: &Table, device: u16, arch: &str) -> Option<Class> {
    let probe = Facts {
        arch: arch.to_owned(),
        pci: vec![Pci {
            slot: "probe".to_owned(),
            class: 0x0003_0000,
            vendor: VENDOR,
            device,
            subsystem: None,
            driver: None,
        }],
        ..Facts::default()
    };
    let in_group = |id: &str| {
        table
            .rows
            .iter()
            .any(|r| r.id == id && r.group.as_deref() == Some(GROUP))
    };
    plan_for(table, &probe)
        .fired
        .iter()
        .find(|f| in_group(&f.row))
        .and_then(|f| Class::of_row(&f.row))
}

/// [`class_in`] by the embedded table.
#[must_use]
pub fn class(device: u16, arch: &str) -> Option<Class> {
    Table::embedded()
        .ok()
        .and_then(|t| class_in(&t, device, arch))
}

/// The generation's class of device id `device`, whatever the machine:
/// read with the `x86_64` rows, where every NVIDIA generation has its row.
/// On `aarch64` the table gives Turing and newer no driver (nouveau), but
/// the GPU is no less a Turing one, and NVIDIA's open modules can drive it
/// there; what certainly cannot drive a GPU ([`Class::cannot_drive`]) is
/// judged by this.
#[must_use]
pub fn generation(device: u16) -> Option<Class> {
    class(device, "x86_64")
}

/// An NVIDIA display device on the machine, with the class it takes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Found {
    pub slot: String,
    pub device: u16,
    /// The kernel driver bound to it now.
    pub driver: Option<String>,
    pub class: Option<Class>,
}

impl Found {
    /// The machine report's line: `nvidia<TAB>slot<TAB>10de:id<TAB>row
    /// <TAB>takes driver<TAB>bound: driver`.
    #[must_use]
    pub fn line(&self) -> String {
        let (row, takes) = self
            .class
            .map_or(("?", "not in the table"), |c| (c.row(), c.driver()));
        format!(
            "nvidia\t{}\t{VENDOR:04x}:{:04x}\t{row}\t{takes}\tbound: {}",
            self.slot,
            self.device,
            self.driver.as_deref().unwrap_or("no driver")
        )
    }
}

/// Every NVIDIA display device under `root/sys`, in slot order.
#[must_use]
pub fn found(root: &Path, arch: &str) -> Vec<Found> {
    let table = Table::embedded().ok();
    crate::hardware::pci(root)
        .into_iter()
        .filter(|d| d.vendor == VENDOR && d.class >> 16 == 0x03)
        .map(|d| Found {
            class: table.as_ref().and_then(|t| class_in(t, d.device, arch)),
            slot: d.slot,
            device: d.device,
            driver: d.driver,
        })
        .collect()
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;

    fn at(device: u16, arch: &str) -> Option<Class> {
        let t = Table::embedded();
        assert!(t.is_ok(), "{t:?}");
        t.ok().and_then(|t| class_in(&t, device, arch))
    }

    #[test]
    fn every_row_of_the_group_is_a_class_and_back() {
        let t = Table::embedded();
        assert!(t.is_ok(), "{t:?}");
        let Ok(t) = t else { return };
        let rows: Vec<&str> = t
            .rows
            .iter()
            .filter(|r| r.group.as_deref() == Some(GROUP))
            .map(|r| r.id.as_str())
            .collect();
        assert_eq!(rows.len(), 4, "{rows:?}");
        for id in rows {
            let c = Class::of_row(id);
            assert!(c.is_some(), "row {id} of {GROUP} has no class");
            assert_eq!(c.map(Class::row), Some(id));
        }
    }

    #[test]
    fn turing_and_newer_take_the_open_modules() {
        // 0x1e00 is the row's first id; 0x1e02 TITAN RTX is the open
        // README's first; 0x2684 RTX 4090; 0x2b85 RTX 5090; 0x31c3 GB300 is
        // the README's last; 0xffff an id newer than the table.
        for id in [0x1e00, 0x1e02, 0x2684, 0x2b85, 0x2e12, 0x31c3, 0xffff] {
            assert_eq!(at(id, "x86_64"), Some(Class::Open), "{id:#06x}");
        }
    }

    #[test]
    fn maxwell_pascal_volta_take_the_580_branch() {
        // The 580 list's first (0x1340 GeForce 830M) and last (0x1df6)
        // ids below 0x1e00; GTX 970, GTX 1080, GTX 1050 Ti, TITAN V.
        for id in [0x1340, 0x13c2, 0x1b80, 0x1c82, 0x1d81, 0x1df6] {
            assert_eq!(at(id, "x86_64"), Some(Class::Legacy580), "{id:#06x}");
        }
    }

    #[test]
    fn kepler_and_ids_on_no_list_are_never_guessed() {
        // 0x1184 GTX 770 (Kepler GK104, desktop-nvidia-kepler.txt); 0x1dff
        // and 0x133f sit between listed ids but are on neither list.
        for id in [0x0000, 0x1184, 0x133f, 0x1dff] {
            assert_eq!(at(id, "x86_64"), Some(Class::Nouveau), "{id:#06x}");
        }
    }

    #[test]
    fn aarch64_has_n1x_and_nothing_else_from_nvidia_yet() {
        for id in [0x2e03, 0x2e06, 0x2e12, 0x2e13] {
            assert_eq!(at(id, "aarch64"), Some(Class::N1x), "{id:#06x}");
        }
        // Arch builds no nvidia-open for aarch64 in Simurvan: the table's
        // open row is x86_64 only, so an RTX on aarch64 stays on nouveau.
        assert_eq!(at(0x2684, "aarch64"), Some(Class::Nouveau));
        assert_eq!(at(0x1b80, "aarch64"), Some(Class::Nouveau));
    }

    #[test]
    fn the_generation_is_the_same_on_every_arch() {
        assert_eq!(generation(0x2684), Some(Class::Open));
        assert_eq!(generation(0x1b80), Some(Class::Legacy580));
        assert_eq!(generation(0x1184), Some(Class::Nouveau));
    }

    #[test]
    fn what_cannot_drive_a_class_is_certain_only() {
        assert_eq!(Class::Open.cannot_drive(), [] as [&str; 0]);
        assert_eq!(
            Class::Legacy580.cannot_drive(),
            ["nvidia-open", "nvidia-open-dkms"]
        );
        assert!(Class::Nouveau.cannot_drive().contains(&"nvidia-580xx"));
        // Nouveau's list is the widest: every judged package is in it
        // (doctor reads the table only when one of them is installed).
        for c in [Class::Open, Class::Legacy580, Class::N1x] {
            for p in c.cannot_drive() {
                assert!(Class::Nouveau.cannot_drive().contains(p), "{p}");
            }
        }
        // Version-dependent packages are never judged.
        for c in [Class::Open, Class::Legacy580, Class::N1x, Class::Nouveau] {
            assert!(!c.cannot_drive().contains(&"nvidia"));
            assert!(!c.cannot_drive().contains(&"nvidia-dkms"));
            for p in c.cannot_drive() {
                assert!(user_space(p).is_some(), "{p} has no user space");
            }
        }
    }

    #[test]
    fn the_machine_report_lines_come_from_pci() {
        let t = tempfile::tempdir().expect("temp dir");
        let built = crate::fake::machine(
            t.path(),
            "pci 0000:00:02.0 0300 8086:9a49 i915\n\
             pci 0000:01:00.0 0300 10de:1b80 -\n\
             pci 0000:02:00.0 0302 10de:2684 nvidia\n\
             pci 0000:02:00.1 0403 10de:22ba snd_hda_intel\n",
        );
        assert!(built.is_ok(), "{built:?}");
        let lines: Vec<String> = found(t.path(), "x86_64").iter().map(Found::line).collect();
        assert_eq!(
            lines,
            [
                "nvidia\t0000:01:00.0\t10de:1b80\tnvidia-maxwell-pascal-volta\tNVIDIA's 580 legacy driver (nvidia-580xx, [simurvan-nonfree])\tbound: no driver",
                "nvidia\t0000:02:00.0\t10de:2684\tnvidia-turing-and-newer\tnvidia-open (NVIDIA's open kernel modules)\tbound: nvidia",
            ]
        );
    }
}
