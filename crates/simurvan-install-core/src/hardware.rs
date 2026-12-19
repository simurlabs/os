//! What this machine needs, before any disk is chosen (ADR 0025 decision 3).
//!
//! The report reads the machine the way the kernel sees it: PCI and USB
//! devices and their bound drivers from `/sys`, wireless and Bluetooth
//! interfaces, firmware files the kernel could not load (its log), the
//! firmware mode and Secure Boot, memory, and each disk's own health
//! verdict (`smartctl`). Each line is *ok*, *note* or *stop*:
//!
//! * *stop* on legacy BIOS firmware or with Secure Boot on blocks the
//!   install; on a failing disk it blocks only installing to that disk
//!   (ADR 0025: only these three stop).
//! * *note* says what will not work, or may not, and what to do.
//!
//! The same text is saved on the new system as [`INSTALLED_RECORD`], what
//! `simurvan doctor` and bug reports quote. [`Machine`]s in tests are a
//! directory tree, so every mapping is tested from recorded machines
//! (`tests/fixtures/hardware/`).

use simurvan_system::{Exec, Machine};
use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::path::Path;

/// Where the live system keeps the report it showed.
pub const LIVE_RECORD: &str = "/run/simurvan/hardware.txt";
/// Where the installed system keeps it.
pub const INSTALLED_RECORD: &str = "/var/log/simurvan/hardware.txt";

const SECURE_BOOT: &str =
    "/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c";

/// Battery charge under which, on battery, the install does not start.
pub const LOW_BATTERY: u8 = 30;

/// A laptop's power, from `/sys/class/power_supply`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Power {
    /// A charger is connected (or the battery says it is charging or full).
    pub on_ac: bool,
    /// The lowest charge of its batteries, when they say.
    pub percent: Option<u8>,
}

impl Power {
    /// On battery and below [`LOW_BATTERY`]: the install waits.
    pub fn too_low(self) -> bool {
        !self.on_ac && self.percent.is_some_and(|p| p < LOW_BATTERY)
    }
}

/// The machine's power; `None` without a system battery (a desktop, a VM).
pub fn power(root: &Path) -> Option<Power> {
    let dir = root.join("sys/class/power_supply");
    let read = |p: &Path, f: &str| {
        std::fs::read_to_string(p.join(f))
            .map(|s| s.trim().to_owned())
            .unwrap_or_default()
    };
    let mut battery = false;
    let mut on_ac = false;
    let mut percent: Option<u8> = None;
    let mut entries: Vec<_> = std::fs::read_dir(&dir).ok()?.flatten().collect();
    entries.sort_by_key(std::fs::DirEntry::file_name);
    for e in entries {
        let p = e.path();
        match read(&p, "type").as_str() {
            // A mouse's or headset's battery says "Device" in scope.
            "Battery" if read(&p, "scope") != "Device" => {
                battery = true;
                if matches!(read(&p, "status").as_str(), "Charging" | "Full") {
                    on_ac = true;
                }
                if let Ok(n) = read(&p, "capacity").parse::<u8>() {
                    percent = Some(percent.map_or(n, |m| m.min(n)));
                }
            }
            "Mains" | "USB" | "USB_C" | "USB_PD" if read(&p, "online") == "1" => on_ac = true,
            _ => {}
        }
    }
    battery.then_some(Power { on_ac, percent })
}

/// How much a line matters.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Level {
    Ok,
    Note,
    Stop,
}

impl Level {
    pub fn word(self) -> &'static str {
        match self {
            Self::Ok => "ok",
            Self::Note => "note",
            Self::Stop => "stop",
        }
    }
    fn parse(s: &str) -> Option<Self> {
        match s {
            "ok" => Some(Self::Ok),
            "note" => Some(Self::Note),
            "stop" => Some(Self::Stop),
            _ => None,
        }
    }
}

/// One line of the report.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Item {
    pub level: Level,
    /// `firmware`, `secure boot`, `gpu`, `gpu compute`, `wifi`,
    /// `bluetooth`, `memory`, or `disk /dev/…`.
    pub what: String,
    /// What was found, in words.
    pub found: String,
    /// What to do about it; empty on *ok*.
    pub todo: String,
}

/// The whole report.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Report {
    pub items: Vec<Item>,
}

impl Report {
    /// The lines that stop any install (not a disk's).
    pub fn blockers(&self) -> Vec<&Item> {
        self.items
            .iter()
            .filter(|i| i.level == Level::Stop && !i.what.starts_with("disk "))
            .collect()
    }

    /// Why `disk` cannot be installed to, when its own line says so.
    pub fn refuses(&self, disk: &str) -> Option<&Item> {
        self.items
            .iter()
            .find(|i| i.level == Level::Stop && i.what.strip_prefix("disk ") == Some(disk))
    }

    /// Why an install to `disk` must not begin, if anything says so.
    pub fn stops_install_to(&self, disk: &str) -> Option<String> {
        self.blockers()
            .first()
            .copied()
            .or_else(|| self.refuses(disk))
            .map(|i| format!("{}: {}. {}", i.what, i.found, i.todo))
    }

    /// Why this machine's keyboard could not unlock an encrypted disk
    /// (ADR 0033), when the report says so.
    pub fn against_encryption(&self) -> Option<&Item> {
        self.items.iter().find(|i| i.what == "encryption")
    }

    /// The report as saved: one line per item, `level<TAB>what<TAB>found`
    /// and, when there is one, `<TAB>todo`, under a comment.
    pub fn render(&self) -> String {
        let mut s = String::from("# Simurvan hardware report (ADR 0025): ok, note or stop\n");
        for i in &self.items {
            let _ = write!(s, "{}\t{}\t{}", i.level.word(), i.what, clean(&i.found));
            if !i.todo.is_empty() {
                let _ = write!(s, "\t{}", clean(&i.todo));
            }
            s.push('\n');
        }
        s
    }

    /// A report read back from [`Report::render`]'s text.
    pub fn parse(text: &str) -> Self {
        let items = text
            .lines()
            .filter(|l| !l.starts_with('#'))
            .filter_map(|l| {
                let mut f = l.split('\t');
                let level = Level::parse(f.next()?)?;
                let what = f.next()?.to_owned();
                let found = f.next()?.to_owned();
                let todo = f.next().unwrap_or_default().to_owned();
                Some(Item {
                    level,
                    what,
                    found,
                    todo,
                })
            })
            .collect();
        Self { items }
    }

    fn push(&mut self, level: Level, what: &str, found: impl Into<String>, todo: &str) {
        self.items.push(Item {
            level,
            what: what.to_owned(),
            found: found.into(),
            todo: todo.to_owned(),
        });
    }
}

fn clean(s: &str) -> String {
    s.replace(['\t', '\n'], " ")
}

/// A PCI device as `/sys/bus/pci/devices/<slot>` has it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pci {
    pub slot: String,
    pub class: u32,
    pub vendor: u16,
    pub device: u16,
    /// `(subsystem_vendor, subsystem_device)`: the maker of the board the
    /// chip is on and its own id for it. A few drivers take a chip only on
    /// some boards (brcmfmac takes Broadcom's 14e4:4365 only as 14e4:4365,
    /// ADR 0068); `None` where sysfs does not say.
    pub subsystem: Option<(u16, u16)>,
    pub driver: Option<String>,
}

/// A USB interface as `/sys/bus/usb/devices/<id>:<cfg>.<if>` has it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UsbIf {
    pub id: String,
    pub class: u8,
    pub subclass: u8,
    pub protocol: u8,
    pub vendor: u16,
    pub product: u16,
    pub driver: Option<String>,
}

fn read(m_root: &Path, p: &str) -> Option<String> {
    std::fs::read_to_string(m_root.join(p.trim_start_matches('/')))
        .ok()
        .map(|s| s.trim().to_owned())
}

fn hex<T: TryFrom<u64>>(s: Option<String>) -> Option<T> {
    let s = s?;
    let v = u64::from_str_radix(s.trim().trim_start_matches("0x"), 16).ok()?;
    T::try_from(v).ok()
}

fn link_name(p: &Path) -> Option<String> {
    std::fs::read_link(p)
        .ok()
        .and_then(|t| t.file_name().map(|n| n.to_string_lossy().into_owned()))
}

fn entries(dir: &Path) -> Vec<String> {
    let mut v: Vec<String> = std::fs::read_dir(dir)
        .map(|it| {
            it.filter_map(Result::ok)
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    v.sort();
    v
}

/// Every PCI device.
pub fn pci(root: &Path) -> Vec<Pci> {
    let base = root.join("sys/bus/pci/devices");
    entries(&base)
        .into_iter()
        .filter_map(|slot| {
            let d = base.join(&slot);
            let rd = |f: &str| std::fs::read_to_string(d.join(f)).ok();
            Some(Pci {
                class: hex(rd("class"))?,
                vendor: hex(rd("vendor"))?,
                device: hex(rd("device"))?,
                subsystem: hex(rd("subsystem_vendor")).zip(hex(rd("subsystem_device"))),
                driver: link_name(&d.join("driver")),
                slot,
            })
        })
        .collect()
}

/// Every USB interface.
pub fn usb(root: &Path) -> Vec<UsbIf> {
    let base = root.join("sys/bus/usb/devices");
    entries(&base)
        .into_iter()
        .filter(|n| n.contains(':'))
        .filter_map(|id| {
            let d = base.join(&id);
            let parent = base.join(id.split(':').next()?);
            let rd = |p: &Path, f: &str| std::fs::read_to_string(p.join(f)).ok();
            Some(UsbIf {
                class: hex(rd(&d, "bInterfaceClass"))?,
                subclass: hex(rd(&d, "bInterfaceSubClass")).unwrap_or(0),
                protocol: hex(rd(&d, "bInterfaceProtocol")).unwrap_or(0),
                vendor: hex(rd(&parent, "idVendor")).unwrap_or(0),
                product: hex(rd(&parent, "idProduct")).unwrap_or(0),
                driver: link_name(&d.join("driver")),
                id,
            })
        })
        .collect()
}

/// Names of PCI vendors and devices from `pci.ids` (hwdata), for the ids
/// asked; missing ids are simply not named.
pub fn pci_names(ids_file: &str, want: &[(u16, u16)]) -> BTreeMap<(u16, Option<u16>), String> {
    let mut out = BTreeMap::new();
    let mut vendor: Option<u16> = None;
    for line in ids_file.lines() {
        if line.starts_with('#') || line.trim().is_empty() {
            continue;
        }
        if line.starts_with("C ") {
            break; // the class list follows the vendors
        }
        if let Some(rest) = line.strip_prefix('\t') {
            if rest.starts_with('\t') {
                continue; // subsystems
            }
            let (Some(v), Some((id, name))) = (vendor, rest.split_once("  ")) else {
                continue;
            };
            if let Ok(d) = u16::from_str_radix(id.trim(), 16)
                && want.contains(&(v, d))
            {
                out.insert((v, Some(d)), name.trim().to_owned());
            }
        } else if let Some((id, name)) = line.split_once("  ") {
            vendor = u16::from_str_radix(id.trim(), 16).ok();
            if let Some(v) = vendor
                && want.iter().any(|(wv, _)| *wv == v)
            {
                out.insert((v, None), name.trim().to_owned());
            }
        }
    }
    out
}

/// Firmware files the kernel could not load, by the driver that asked
/// (`<driver> <device>: Direct firmware load for <file> failed …`).
pub fn missing_firmware(kernel_log: &str) -> BTreeMap<String, Vec<String>> {
    let mut out: BTreeMap<String, Vec<String>> = BTreeMap::new();
    for l in kernel_log.lines() {
        let Some((head, rest)) = l.split_once("Direct firmware load for ") else {
            continue;
        };
        if !rest.contains("failed") {
            continue;
        }
        let Some(file) = rest.split_whitespace().next() else {
            continue;
        };
        let driver = head
            .split_whitespace()
            .next()
            .unwrap_or("kernel")
            .to_owned();
        let files = out.entry(driver).or_default();
        if !files.iter().any(|f| f == file) {
            files.push(file.to_owned());
        }
    }
    out
}

/// A disk's own health verdict from `smartctl -H -j`: `Some(true)` passed,
/// `Some(false)` failing, `None` when the disk does not say.
pub fn smart_passed(json: &str) -> Option<bool> {
    let v: serde_json::Value = serde_json::from_str(json).ok()?;
    v.get("smart_status")?.get("passed")?.as_bool()
}

const CLASS_GPU: [u32; 3] = [0x0300, 0x0302, 0x0380];
const CLASS_WIFI: u32 = 0x0280;

struct Named<'a> {
    names: &'a BTreeMap<(u16, Option<u16>), String>,
}

impl Named<'_> {
    fn of(&self, vendor: u16, device: u16) -> String {
        match (
            self.names.get(&(vendor, None)),
            self.names.get(&(vendor, Some(device))),
        ) {
            (Some(v), Some(d)) => format!("{v} {d}"),
            (Some(v), None) => format!("{v} [{vendor:04x}:{device:04x}]"),
            _ => format!("[{vendor:04x}:{device:04x}]"),
        }
    }
}

/// Everything [`report`] reads that is not under `/sys` or `/proc`.
#[derive(Debug, Clone, Default)]
pub struct Extra {
    /// The kernel's log of this boot.
    pub kernel_log: String,
    /// `pci.ids`, for names.
    pub pci_ids: String,
    /// Each disk to report on, with `smartctl -H -j`'s output.
    pub disks: Vec<(String, String)>,
    /// The machine's architecture (`x86_64`, `aarch64`): which of the
    /// hardware table's rows apply, as in the install's plan.
    pub arch: String,
}

/// Gather [`Extra`] on a machine: the kernel log, `pci.ids` and each
/// disk's health, through the machine's [`Exec`].
pub fn extra<E: Exec>(m: &Machine<E>, disks: &[String]) -> Extra {
    let kernel_log = m
        .exec
        .output("journalctl", &["-k", "-b", "-o", "cat", "--no-pager"])
        .unwrap_or_default();
    let pci_ids = std::fs::read_to_string(m.path("/usr/share/hwdata/pci.ids")).unwrap_or_default();
    let disks = disks
        .iter()
        .map(|d| {
            // smartctl's exit status is a bit mask (a failing disk sets
            // one); its JSON says the verdict either way.
            let j = m
                .exec
                .output(
                    "sh",
                    &["-c", "smartctl -H -j -- \"$1\" || :", "sh", d.as_str()],
                )
                .unwrap_or_default();
            (d.clone(), j)
        })
        .collect();
    Extra {
        kernel_log,
        pci_ids,
        disks,
        arch: std::env::consts::ARCH.to_owned(),
    }
}

/// The report for the machine under `root`.
#[allow(
    clippy::too_many_lines,
    reason = "one section per kind of hardware, read top to bottom"
)]
pub fn report(root: &Path, x: &Extra) -> Report {
    let mut r = Report::default();
    let devs = pci(root);
    let usbs = usb(root);
    let ids: Vec<(u16, u16)> = devs.iter().map(|d| (d.vendor, d.device)).collect();
    let names = pci_names(&x.pci_ids, &ids);
    let label = Named { names: &names };
    let fw = missing_firmware(&x.kernel_log);

    // Firmware mode and Secure Boot.
    let uefi = root.join("sys/firmware/efi").is_dir();
    if uefi {
        r.push(Level::Ok, "firmware", "UEFI", "");
        match std::fs::read(root.join(SECURE_BOOT.trim_start_matches('/'))) {
            // 4 bytes of attributes, then the value.
            Ok(b) if b.get(4) == Some(&1) => r.push(
                Level::Stop,
                "secure boot",
                "on",
                "Simurvan's boot loader is not signed yet: turn Secure Boot off in the firmware settings, then start the ISO again",
            ),
            Ok(b) if b.get(4) == Some(&0) => r.push(Level::Ok, "secure boot", "off", ""),
            // UEFI defines SecureBoot on every firmware that has it: with
            // the variables readable and no SecureBoot among them, it has
            // none, and nothing is checked.
            Err(_) if has_efivars(root) => r.push(
                Level::Ok,
                "secure boot",
                "off (the firmware has no Secure Boot)",
                "",
            ),
            _ => r.push(
                Level::Note,
                "secure boot",
                "the firmware does not say",
                "if the new system does not start, turn Secure Boot off in the firmware settings",
            ),
        }
    } else {
        r.push(
            Level::Stop,
            "firmware",
            "legacy BIOS",
            "Simurvan needs UEFI: switch the firmware to UEFI mode (CSM or Legacy off), then start the ISO again",
        );
    }

    // Power: a laptop that dies half way leaves a disk that starts nothing.
    if let Some(p) = power(root) {
        let pct = p.percent.map(|n| format!(", {n}%")).unwrap_or_default();
        if p.on_ac {
            r.push(Level::Ok, "power", format!("on the charger{pct}"), "");
        } else {
            r.push(
                Level::Note,
                "power",
                format!("on battery{pct}"),
                &format!("plug in the charger; under {LOW_BATTERY}% the install waits for it"),
            );
        }
    }

    // Graphics.
    let gpus: Vec<&Pci> = devs
        .iter()
        .filter(|d| CLASS_GPU.contains(&(d.class >> 8)))
        .collect();
    let has_igpu = gpus.iter().any(|g| matches!(g.vendor, 0x8086 | 0x1002));
    // The driver the install's plan gives an NVIDIA GPU, by the table's
    // own rows (ADR 0053), so this report and the plan never disagree:
    // `None` for any other GPU and for an NVIDIA one left on nouveau.
    let table = crate::hardware_plan::Table::embedded().ok();
    let nv_driver = |g: &Pci| {
        table
            .as_ref()
            .filter(|_| g.vendor == crate::nvidia::VENDOR)
            .and_then(|t| crate::nvidia::class_in(t, g.device, &x.arch))
            .filter(|c| {
                matches!(
                    c,
                    crate::nvidia::Class::Open | crate::nvidia::Class::Legacy580
                )
            })
    };
    if gpus.is_empty() {
        r.push(
            Level::Note,
            "gpu",
            "none found",
            "the desktop needs a GPU with 3D acceleration",
        );
    }
    for g in &gpus {
        let name = label.of(g.vendor, g.device);
        let drv = g.driver.as_deref();
        let missing = drv.and_then(|d| fw.get(d));
        // An NVIDIA GPU the plan gives a driver: named as the plan names it.
        if let Some(c) = nv_driver(g) {
            let todo = if has_igpu {
                "the desktop runs on the other GPU; Simurvan adds this one's driver in the install when it can download it, otherwise at the first boot with a network"
            } else {
                "Simurvan adds this driver in the install when it can download it, otherwise at the first boot with a network; until then the GPU runs on nouveau"
            };
            r.push(
                Level::Note,
                "gpu",
                format!("{name}: {}, driver {}", c.generation(), c.driver()),
                todo,
            );
            continue;
        }
        let (level, found, todo): (Level, String, String) = match (g.vendor, drv) {
            (0x8086, Some(d @ ("i915" | "xe"))) | (0x1002, Some(d @ "amdgpu")) => match missing {
                Some(f) => (
                    Level::Note,
                    format!("{name}, driver {d}, firmware missing: {}", f.join(", ")),
                    "the screen may stay at a low resolution; linux-firmware is installed with Simurvan, and a newer one may have these files".into(),
                ),
                None => (Level::Ok, format!("{name}, driver {d} with Mesa"), String::new()),
            },
            (0x1002, Some("radeon")) => (
                Level::Note,
                format!("{name}, driver radeon (an older AMD GPU)"),
                "Hyprland may be slow or not start on it".into(),
            ),
            (0x10de, _) if has_igpu => (
                Level::Note,
                format!("{name}: no supported NVIDIA driver yet"),
                "the desktop runs on the other GPU; this one stays unused".into(),
            ),
            (0x10de, _) => (
                Level::Note,
                format!("{name}: no supported NVIDIA driver yet"),
                "the desktop may not start: the installer does not install NVIDIA's driver yet (ADR 0042)".into(),
            ),
            (0x1af4, Some(d)) => (
                Level::Ok,
                format!("virtual GPU (virtio), driver {d}"),
                String::new(),
            ),
            (0x15ad, Some("vmwgfx")) => (
                Level::Note,
                "VMware's virtual GPU, driver vmwgfx".into(),
                "the login screen and the shell draw in software here (ADR 0036); virtio-gpu with 3D is faster".into(),
            ),
            (0x1234 | 0x15ad | 0x80ee | 0x1b36, _) => (
                Level::Note,
                format!("virtual GPU without 3D ({name})"),
                "use virtio-gpu with OpenGL (3D acceleration) in the virtual machine's settings".into(),
            ),
            (_, Some(d)) => (
                Level::Note,
                format!("{name}, driver {d}"),
                "not a GPU Simurvan is tested on".into(),
            ),
            (_, None) => (
                Level::Note,
                format!("{name}, no driver"),
                "the desktop needs a GPU with a working driver".into(),
            ),
        };
        r.push(level, "gpu", found, &todo);
    }
    // GPU compute for machine learning (ADR 0028): never installed by
    // default, named here so the owner knows what the machine can run.
    if let Some(g) = gpus.iter().find(|g| g.vendor == 0x10de) {
        r.push(
            Level::Note,
            "gpu compute",
            format!("CUDA possible on {}", label.of(g.vendor, g.device)),
            if nv_driver(g).is_some() {
                "not installed: CUDA runs on NVIDIA's driver, which Simurvan adds for this GPU"
            } else {
                "not installed: CUDA needs NVIDIA's own driver, which the installer does not install yet (ADR 0042)"
            },
        );
    } else if let Some(g) = gpus
        .iter()
        .find(|g| g.vendor == 0x1002 && g.driver.as_deref() == Some("amdgpu"))
    {
        r.push(
            Level::Note,
            "gpu compute",
            format!("ROCm possible on {}", label.of(g.vendor, g.device)),
            "not installed: after the install, sudo pacman -S rocm-hip-runtime",
        );
    }

    // Wi-Fi: PCI wireless controllers, and any wireless interface (USB).
    let net = root.join("sys/class/net");
    let wireless: Vec<(String, Option<String>, Option<String>)> = entries(&net)
        .into_iter()
        .filter(|n| net.join(n).join("wireless").is_dir() || net.join(n).join("phy80211").exists())
        .map(|n| {
            let dev = net.join(&n).join("device");
            let slot = link_name(&dev);
            let drv = link_name(&dev.join("driver"));
            (n, slot, drv)
        })
        .collect();
    let mut wifi_done = Vec::new();
    for d in devs.iter().filter(|d| d.class >> 8 == CLASS_WIFI) {
        let name = label.of(d.vendor, d.device);
        let iface = wireless
            .iter()
            .find(|(_, slot, _)| slot.as_deref() == Some(d.slot.as_str()));
        let missing = d.driver.as_deref().and_then(|x| fw.get(x));
        match (iface, d.driver.as_deref(), missing) {
            (Some((n, ..)), Some(drv), _) => {
                r.push(Level::Ok, "wifi", format!("{name}, {n}, driver {drv}"), "");
                wifi_done.push(n.clone());
            }
            (None, Some(drv), Some(f)) => r.push(
                Level::Note,
                "wifi",
                format!("{name}, driver {drv}, firmware missing: {}", f.join(", ")),
                "Wi-Fi will not work until that firmware is installed: use a cable for the install",
            ),
            (None, Some(drv), None) => r.push(
                Level::Note,
                "wifi",
                format!("{name}, driver {drv}, no interface"),
                "Wi-Fi may not work: use a cable for the install",
            ),
            (Some((n, ..)), None, _) => {
                r.push(Level::Ok, "wifi", format!("{name}, {n}"), "");
                wifi_done.push(n.clone());
            }
            (None, None, _) => r.push(
                Level::Note,
                "wifi",
                format!("{name}, no driver for it"),
                "Wi-Fi will not work: use a cable, or a USB Wi-Fi adapter Linux supports",
            ),
        }
    }
    for (n, _, drv) in wireless.iter().filter(|(n, ..)| !wifi_done.contains(n)) {
        let drv = drv.as_deref().unwrap_or("unknown driver");
        r.push(Level::Ok, "wifi", format!("{n}, driver {drv}"), "");
    }
    if !r.items.iter().any(|i| i.what == "wifi") {
        r.push(Level::Ok, "wifi", "none (a cable works by itself)", "");
    }

    // Bluetooth: a working controller is an hci device; a USB one without
    // it is found by its interface class (wireless controller, Bluetooth).
    let hcis = entries(&root.join("sys/class/bluetooth"))
        .into_iter()
        .filter(|n| n.starts_with("hci") && !n.contains(':'))
        .collect::<Vec<_>>();
    let bt_usb: Vec<&UsbIf> = usbs
        .iter()
        .filter(|u| u.class == 0xe0 && u.subclass == 0x01 && u.protocol == 0x01)
        .collect();
    if !hcis.is_empty() {
        r.push(Level::Ok, "bluetooth", hcis.join(", "), "");
    } else if let Some(u) = bt_usb.first() {
        let drv = u.driver.as_deref();
        let f = drv.and_then(|d| fw.get(d)).or_else(|| fw.get("Bluetooth:"));
        match f {
            Some(f) => r.push(
                Level::Note,
                "bluetooth",
                format!(
                    "USB [{:04x}:{:04x}], firmware missing: {}",
                    u.vendor,
                    u.product,
                    f.join(", ")
                ),
                "Bluetooth will not work until that firmware is installed",
            ),
            None => r.push(
                Level::Note,
                "bluetooth",
                format!(
                    "USB [{:04x}:{:04x}], {}",
                    u.vendor,
                    u.product,
                    drv.map_or("no driver".into(), |d| format!("driver {d}, no controller"))
                ),
                "Bluetooth may not work on this machine",
            ),
        }
    } else {
        r.push(Level::Ok, "bluetooth", "none", "");
    }

    // Memory.
    let mem = read(root, "proc/meminfo").and_then(|s| {
        s.lines()
            .find_map(|l| l.strip_prefix("MemTotal:"))
            .and_then(|v| v.split_whitespace().next())
            .and_then(|k| k.parse::<u64>().ok())
    });
    match mem {
        Some(k) if k >= 3_800_000 => r.push(Level::Ok, "memory", mib(k), ""),
        Some(k) if k >= 1_900_000 => r.push(
            Level::Note,
            "memory",
            mib(k),
            "the desktop works, but 4 GiB or more is recommended",
        ),
        // Below 2 GiB the welcome screen's own check already holds the
        // install back (preflight); the report says it in its terms.
        Some(k) => r.push(
            Level::Note,
            "memory",
            mib(k),
            "Simurvan needs at least 2 GiB of memory",
        ),
        None => r.push(Level::Note, "memory", "cannot read /proc/meminfo", ""),
    }

    keyboard(root, &mut r);

    // Disks.
    for (d, json) in &x.disks {
        let what = format!("disk {d}");
        match smart_passed(json) {
            Some(true) => r.push(Level::Ok, &what, "the disk reports itself healthy", ""),
            Some(false) => r.push(
                Level::Stop,
                &what,
                "the disk reports that it is failing",
                "back up what is on it and install to another disk",
            ),
            None => r.push(Level::Ok, &what, "the disk does not report its health", ""),
        }
    }
    r
}

/// What the encrypted install's boot screen needs to read keys (ADR 0033).
/// The item `encryption` is how the *How* screen knows to offer no
/// encryption first.
fn keyboard(root: &Path, r: &mut Report) {
    use simurvan_system::input;
    let mods = input::keyboard_modules(root);
    if mods.is_empty() {
        r.push(
            Level::Note,
            "keyboard",
            "none found",
            "if you encrypt the disk, plug in a USB keyboard before you start: the passphrase is typed before the disk opens",
        );
        return;
    }
    let kernel =
        std::fs::read_to_string(root.join("proc/sys/kernel/osrelease")).unwrap_or_default();
    let dir = root.join("usr/lib/modules").join(kernel.trim());
    let dep = std::fs::read_to_string(dir.join("modules.dep")).unwrap_or_default();
    let builtin = std::fs::read_to_string(dir.join("modules.builtin")).unwrap_or_default();
    let names: Vec<&str> = mods.iter().map(String::as_str).collect();
    let missing = if kernel.trim().is_empty() || dep.is_empty() {
        Vec::new()
    } else {
        input::not_in_kernel(&mods, &dep, &builtin)
    };
    if missing.is_empty() {
        r.push(Level::Ok, "keyboard", names.join(" "), "");
    } else {
        r.push(Level::Note, "keyboard", names.join(" "), "");
        r.push(
            Level::Note,
            "encryption",
            format!("the keyboard needs {}, which the kernel does not include", missing.join(" ")),
            "an encrypted disk could not be unlocked with this keyboard: install without encryption, or use a USB keyboard",
        );
    }
}

/// Whether the firmware's variables can be read (efivarfs mounted, with
/// at least one variable).
fn has_efivars(root: &Path) -> bool {
    std::fs::read_dir(root.join("sys/firmware/efi/efivars")).is_ok_and(|mut d| d.next().is_some())
}

fn mib(kib: u64) -> String {
    format!("{} MiB", kib / 1024)
}

/// Gather the report on a machine and keep it where the install finds it
/// ([`LIVE_RECORD`]).
///
/// # Errors
///
/// When the report cannot be written to `/run`.
pub fn gather<E: Exec>(m: &Machine<E>, disks: &[String]) -> Result<Report, String> {
    let r = report(&m.root, &extra(m, disks));
    let p = m.path(LIVE_RECORD);
    if let Some(dir) = p.parent() {
        std::fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    }
    std::fs::write(&p, r.render()).map_err(|e| format!("{}: {e}", p.display()))?;
    Ok(r)
}

/// The report the interface showed, when there is one.
pub fn current<E: Exec>(m: &Machine<E>) -> Option<Report> {
    std::fs::read_to_string(m.path(LIVE_RECORD))
        .ok()
        .map(|t| Report::parse(&t))
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;

    /// The machine of a fixture (format: [`crate::fake::machine`]), with
    /// the few lines of `pci.ids` the tests name devices by.
    fn build(root: &Path, fixture: &str) -> Result<Extra, String> {
        let mut x = crate::fake::machine(root, fixture)?;
        x.pci_ids = PCI_IDS.to_owned();
        x.arch = "x86_64".to_owned();
        Ok(x)
    }

    /// The report of a fixture's machine (`None`, after a failed assert,
    /// when the fixture cannot be built).
    fn report_of(fixture: &str) -> Option<Report> {
        let t = tempfile::tempdir().ok()?;
        let x = build(t.path(), fixture);
        assert!(x.is_ok(), "{x:?}");
        Some(report(t.path(), &x.ok()?))
    }

    const PCI_IDS: &str = "# a few lines of pci.ids
8086  Intel Corporation
\t9a49  TigerLake-LP GT2 [Iris Xe Graphics]
\ta0f0  Wi-Fi 6 AX201
\t\t8086 0244  Wi-Fi 6 AX201 160MHz
10de  NVIDIA Corporation
\t2520  GA106M [GeForce RTX 3060 Mobile / Max-Q]
1002  Advanced Micro Devices, Inc. [AMD/ATI]
\t1681  Rembrandt [Radeon 680M]
C 00  Unclassified device
";

    fn fixture(name: &str) -> String {
        crate::fake::fixture(name)
    }

    fn line(r: &Report, what: &str) -> Item {
        let i = r.items.iter().find(|i| i.what == what).cloned();
        assert!(i.is_some(), "no {what} line in {r:?}");
        i.unwrap_or(Item {
            level: Level::Ok,
            what: String::new(),
            found: String::new(),
            todo: String::new(),
        })
    }

    #[test]
    fn the_keyboards_modules_decide_whether_encryption_is_offered_first() {
        let t = tempfile::tempdir().expect("temp dir");
        crate::fake::virtio_keyboard(t.path());
        let k = t.path().join("usr/lib/modules/6.17.9-arch1-1");
        assert!(std::fs::create_dir_all(&k).is_ok());
        assert!(std::fs::create_dir_all(t.path().join("proc/sys/kernel")).is_ok());
        assert!(
            std::fs::write(
                t.path().join("proc/sys/kernel/osrelease"),
                "6.17.9-arch1-1\n"
            )
            .is_ok()
        );
        let dep = |text: &str| assert!(std::fs::write(k.join("modules.dep"), text).is_ok());
        dep(
            "kernel/drivers/virtio/virtio_pci.ko.zst:\nkernel/drivers/virtio/virtio_input.ko.zst:\n",
        );
        let r = report(t.path(), &Extra::default());
        assert_eq!(line(&r, "keyboard").level, Level::Ok);
        assert_eq!(line(&r, "keyboard").found, "virtio_input virtio_pci");
        assert!(r.against_encryption().is_none());
        // A module the kernel does not ship (out of tree): encryption second.
        dep("kernel/drivers/virtio/virtio_pci.ko.zst:\n");
        let r = report(t.path(), &Extra::default());
        let against = r.against_encryption().map(|i| (i.level, i.found.clone()));
        assert_eq!(
            against,
            Some((
                Level::Note,
                "the keyboard needs virtio_input, which the kernel does not include".into()
            ))
        );
        assert!(
            !r.items
                .iter()
                .any(|i| i.level == Level::Stop && (i.what == "keyboard" || i.what == "encryption")),
            "a note, never a stop: {r:?}"
        );
        // No keyboard at all: a note, encryption stays first.
        let u = tempfile::tempdir().expect("temp dir");
        let r = report(u.path(), &Extra::default());
        assert_eq!(line(&r, "keyboard").level, Level::Note);
        assert!(r.against_encryption().is_none());
        // The saved report reads back the same.
        assert_eq!(Report::parse(&r.render()), r);
    }

    #[test]
    fn qemu_virtual_machine_is_ready() {
        let r = report_of(&fixture("qemu-q35-ovmf.txt")).expect("test fixture");
        assert_eq!(r.blockers().len(), 0, "{r:?}");
        let gpu = line(&r, "gpu");
        assert_eq!(gpu.level, Level::Note);
        assert!(gpu.found.starts_with("virtual GPU without 3D"), "{gpu:?}");
        assert!(gpu.todo.contains("virtio-gpu"));
        assert_eq!(line(&r, "firmware").found, "UEFI");
        assert_eq!(
            line(&r, "secure boot").found,
            "off (the firmware has no Secure Boot)"
        );
        assert_eq!(line(&r, "wifi").found, "none (a cable works by itself)");
        assert_eq!(line(&r, "disk /dev/vda").level, Level::Ok);
        assert!(r.stops_install_to("/dev/vda").is_none());
    }

    #[test]
    fn intel_laptop_with_nvidia_and_missing_wifi_firmware() {
        let r = report_of(&fixture("laptop-intel-nvidia.txt")).expect("test fixture");
        let gpus: Vec<&Item> = r.items.iter().filter(|i| i.what == "gpu").collect();
        assert_eq!(gpus.len(), 2);
        assert_eq!(gpus[0].level, Level::Ok);
        assert!(gpus[0].found.contains("Iris Xe") && gpus[0].found.contains("i915"));
        assert_eq!(gpus[1].level, Level::Note);
        assert!(gpus[1].found.contains("RTX 3060") && gpus[1].todo.contains("other GPU"));
        // ADR 0028: CUDA is named, never installed by default.
        let c = line(&r, "gpu compute");
        assert_eq!(c.level, Level::Note);
        assert!(
            c.found.contains("CUDA possible on") && c.found.contains("RTX 3060"),
            "{c:?}"
        );
        assert!(c.todo.starts_with("not installed"));
        let w = line(&r, "wifi");
        assert_eq!(w.level, Level::Note);
        assert!(w.found.contains("AX201") && w.found.contains("iwlwifi-QuZ-a0-hr-b0-77.ucode"));
        assert!(w.todo.contains("cable"));
        assert_eq!(line(&r, "bluetooth").level, Level::Ok);
        assert_eq!(r.blockers().len(), 0);
        assert_eq!(line(&r, "memory").found, "15751 MiB");
    }

    /// Audit IM-02: the report names the driver the install's plan gives
    /// an NVIDIA GPU (the table's `nvidia-driver` rows), never "no
    /// driver" for one the plan installs a driver for.
    #[test]
    fn an_nvidia_gpu_the_plan_gives_a_driver_is_reported_with_it() {
        let dir = tempfile::tempdir().expect("temp dir");
        let extra = build(
            dir.path(),
            "efi secureboot=0\nmem 16384000\npci 0000:01:00.0 0300 10de:2504 nouveau\nbootvga 0000:01:00.0\ndisk /dev/nvme0n1 passed\n",
        )
        .expect("test fixture");
        let r = report(dir.path(), &extra);
        assert!(
            !r.items
                .iter()
                .any(|i| i.found.contains("no supported NVIDIA driver")
                    || i.todo.contains("does not install NVIDIA")),
            "{r:?}"
        );
        let gpu = line(&r, "gpu");
        assert!(gpu.found.contains("nvidia-open"), "{gpu:?}");
        assert!(gpu.todo.contains("first boot with a network"), "{gpu:?}");
        let compute = line(&r, "gpu compute");
        assert!(compute.todo.starts_with("not installed"), "{compute:?}");
        assert!(
            compute.todo.contains("which Simurvan adds for this GPU"),
            "{compute:?}"
        );

        // Maxwell, Pascal, Volta: NVIDIA's 580 driver.
        let r = report_of(&fixture("desktop-nvidia-pascal.txt")).expect("test fixture");
        let gpu = line(&r, "gpu");
        assert!(gpu.found.contains("nvidia-580xx"), "{gpu:?}");
        assert!(!gpu.todo.contains("does not install"), "{gpu:?}");
        assert!(line(&r, "gpu compute").todo.contains("which Simurvan adds"));

        // Kepler: nouveau, and the report says no NVIDIA driver comes.
        let r = report_of(&fixture("desktop-nvidia-kepler.txt")).expect("test fixture");
        let gpu = line(&r, "gpu");
        assert!(gpu.found.contains("no supported NVIDIA driver"), "{gpu:?}");
        assert!(gpu.todo.contains("does not install NVIDIA"), "{gpu:?}");
        assert!(line(&r, "gpu compute").todo.contains("does not install"));

        // On aarch64 the table gives Turing and newer no driver yet.
        let arm = tempfile::tempdir().expect("temp dir");
        let mut arm_extra = build(
            arm.path(),
            "efi secureboot=0\nmem 16384000\npci 0000:01:00.0 0300 10de:2504 nouveau\nbootvga 0000:01:00.0\n",
        )
        .expect("test fixture");
        arm_extra.arch = "aarch64".into();
        let gpu = line(&report(arm.path(), &arm_extra), "gpu");
        assert!(gpu.found.contains("no supported NVIDIA driver"), "{gpu:?}");
    }

    #[test]
    fn amd_desktop_with_failing_disk_and_secure_boot() {
        let r = report_of(&fixture("desktop-amd-secureboot.txt")).expect("test fixture");
        assert!(line(&r, "gpu").found.contains("Radeon 680M"));
        assert!(
            line(&r, "gpu compute")
                .found
                .starts_with("ROCm possible on")
        );
        assert_eq!(line(&r, "secure boot").level, Level::Stop);
        assert_eq!(r.blockers().len(), 1);
        let why = r.stops_install_to("/dev/nvme0n1").unwrap_or_default();
        assert!(why.starts_with("secure boot: on."), "{why}");
        // The failing disk refuses itself only.
        assert!(r.refuses("/dev/sda").is_some());
        assert!(r.refuses("/dev/nvme0n1").is_none());
        let bt = line(&r, "bluetooth");
        assert_eq!(bt.level, Level::Note);
        assert!(bt.found.contains("rtl_bt/rtl8761bu_fw.bin"), "{bt:?}");
    }

    #[test]
    fn legacy_bios_stops_and_little_memory_is_a_note() {
        let r = report_of("bios\nmem 1500000\npci 0000:00:02.0 0300 1234:1111 bochs-drm\n")
            .expect("test fixture");
        let stops: Vec<&str> = r.blockers().iter().map(|i| i.what.as_str()).collect();
        assert_eq!(stops, ["firmware"]);
        assert_eq!(line(&r, "memory").level, Level::Note);
        assert!(!r.items.iter().any(|i| i.what == "secure boot"));
        assert!(line(&r, "gpu").todo.contains("3D acceleration"));
    }

    #[test]
    fn virtio_gpu_with_its_driver_is_ok() {
        let r = report_of("efi secureboot=0\npci 0000:00:01.0 0300 1af4:1050 virtio-pci\n")
            .expect("test fixture");
        let gpu = line(&r, "gpu");
        assert_eq!(gpu.level, Level::Ok);
        assert_eq!(gpu.found, "virtual GPU (virtio), driver virtio-pci");
    }

    #[test]
    fn secure_boot_absent_from_readable_variables_is_off() {
        // OVMF without Secure Boot: variables, none named SecureBoot.
        let r = report_of("efi\nefivar Boot0000\nmem 4000000\n").expect("test fixture");
        let sb = line(&r, "secure boot");
        assert_eq!(sb.level, Level::Ok);
        assert!(sb.found.starts_with("off"), "{sb:?}");
        // Variables not readable: the report cannot say.
        let r = report_of("efi\nmem 4000000\n").expect("test fixture");
        assert_eq!(line(&r, "secure boot").level, Level::Note);
    }

    #[test]
    fn the_saved_text_reads_back_the_same() {
        let r = report_of(&fixture("desktop-amd-secureboot.txt")).expect("test fixture");
        let text = r.render();
        assert!(text.starts_with("# Simurvan hardware report"));
        assert!(
            text.lines()
                .any(|l| l.starts_with("stop\tsecure boot\ton\t"))
        );
        assert_eq!(Report::parse(&text), r);
    }

    #[test]
    fn parses_what_the_kernel_could_not_load() {
        let f = missing_firmware(
            "iwlwifi 0000:00:14.3: Direct firmware load for iwlwifi-QuZ-a0-hr-b0-77.ucode failed with error -2\n\
             iwlwifi 0000:00:14.3: Direct firmware load for iwlwifi-QuZ-a0-hr-b0-77.ucode failed with error -2\n\
             Bluetooth: hci0: Direct firmware load for rtl_bt/x.bin failed with error -2\n\
             i915 0000:00:02.0: [drm] Finished loading DMC firmware\n",
        );
        assert_eq!(f["iwlwifi"], ["iwlwifi-QuZ-a0-hr-b0-77.ucode"]);
        assert_eq!(f["Bluetooth:"], ["rtl_bt/x.bin"]);
        assert_eq!(f.len(), 2);
    }

    #[test]
    fn smart_verdicts() {
        assert_eq!(
            smart_passed(r#"{"smart_status":{"passed":true}}"#),
            Some(true)
        );
        assert_eq!(
            smart_passed(r#"{"smart_status":{"passed":false}}"#),
            Some(false)
        );
        assert_eq!(smart_passed(r#"{"smartctl":{"exit_status":4}}"#), None);
        assert_eq!(smart_passed(""), None);
    }

    #[test]
    fn gather_keeps_the_report_for_the_install() {
        let t = tempfile::tempdir().expect("temp dir");
        assert!(build(t.path(), &fixture("qemu-q35-ovmf.txt")).is_ok());
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::fake::Script::default()
                .ok("journalctl -k", "")
                .ok("sh -c", r#"{"smart_status":{"passed":false}}"#),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = gather(&m, &["/dev/vda".into()]);
        assert!(
            r.as_ref().is_ok_and(|r| r.refuses("/dev/vda").is_some()),
            "{r:?}"
        );
        assert_eq!(current(&m), r.ok());
        assert_eq!(
            m.exec.seen()[1],
            "sh -c smartctl -H -j -- \"$1\" || : sh /dev/vda"
        );
    }

    #[test]
    fn power_from_power_supply() {
        let t = tempfile::tempdir().expect("temp dir");
        let ps = t.path().join("sys/class/power_supply");
        let w = |d: &str, f: &str, v: &str| {
            assert!(std::fs::create_dir_all(ps.join(d)).is_ok());
            assert!(std::fs::write(ps.join(d).join(f), format!("{v}\n")).is_ok());
        };
        // No battery: a desktop.
        w("AC", "type", "Mains");
        w("AC", "online", "0");
        assert_eq!(power(t.path()), None);
        w("BAT0", "type", "Battery");
        w("BAT0", "status", "Discharging");
        w("BAT0", "capacity", "25");
        // A mouse's battery does not count.
        w("hidpp_battery_0", "type", "Battery");
        w("hidpp_battery_0", "scope", "Device");
        w("hidpp_battery_0", "capacity", "5");
        let p = power(t.path());
        assert_eq!(
            p,
            Some(Power {
                on_ac: false,
                percent: Some(25)
            })
        );
        assert!(p.is_some_and(Power::too_low));
        let text = report(t.path(), &Extra::default()).render();
        assert!(text.contains("on battery, 25%"), "{text}");
        w("AC", "online", "1");
        let p = power(t.path());
        assert!(p.is_some_and(|p| p.on_ac && !p.too_low()));
        w("AC", "online", "0");
        w("BAT0", "capacity", "60");
        assert!(power(t.path()).is_some_and(|p| !p.too_low()));
    }
}
