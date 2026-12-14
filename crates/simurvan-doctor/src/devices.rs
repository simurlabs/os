//! The machine's devices, as the person uses them (ADR 0046): `renderer`
//! (the GPU the desktop draws with, and that the driver the hardware plan
//! installed is the one in use), `video` (hardware video decoding through
//! VA-API), `audio` and `wifi`. Read from `/sys`, `/proc` and `/dev`, the
//! outcome rather than a note of it; each problem is said in plain words
//! with the one thing to do.
//!
//! None of these is ever a failure: the machine works without any of them,
//! only not as well as it could. Where the kernel's view cannot be read at
//! all (`/sys` not mounted, such as in a test root) a check says so and
//! passes. In a virtual machine, a missing render node, video decoder or
//! sound card is how the machine is, not a fault, and is said as such.

use crate::{CheckResult, Host, pass, warn};
use std::collections::BTreeSet;

/// A PCI device as `/sys/bus/pci/devices/<slot>` has it, or a graphics
/// device that is not on PCI (the GPU of an arm64 system on a chip, a
/// virtio-mmio GPU), as its DRM card's `device` has it: then `slot` is the device's name, the
/// class display (0x03) and the ids 0 (audit RC-2).
#[derive(Debug, Clone, PartialEq, Eq)]
struct Pci {
    slot: String,
    class: u32,
    vendor: u16,
    device: u16,
    driver: Option<String>,
    /// On the PCI bus; `false` for a DRM card's device found off it.
    on_the_bus: bool,
}

impl Pci {
    fn base(&self) -> u32 {
        self.class >> 16
    }
    fn sub(&self) -> u32 {
        (self.class >> 8) & 0xff
    }
    fn ids(&self) -> String {
        if self.on_the_bus {
            format!("{} [{:04x}:{:04x}]", self.slot, self.vendor, self.device)
        } else {
            self.slot.clone()
        }
    }
}

fn hex<T: TryFrom<u32>>(s: Option<String>) -> Option<T> {
    let s = s?;
    let v = u32::from_str_radix(s.trim().trim_start_matches("0x"), 16).ok()?;
    T::try_from(v).ok()
}

/// Every PCI device, or `None` when `/sys/bus/pci` cannot be read.
fn pci(host: &Host) -> Option<Vec<Pci>> {
    let base = host.path("/sys/bus/pci/devices");
    let dir = std::fs::read_dir(&base).ok()?;
    let mut v: Vec<Pci> = dir
        .flatten()
        .filter_map(|e| {
            let d = e.path();
            let rd = |f: &str| std::fs::read_to_string(d.join(f)).ok();
            Some(Pci {
                slot: e.file_name().to_string_lossy().into_owned(),
                class: hex(rd("class"))?,
                vendor: hex(rd("vendor"))?,
                device: hex(rd("device"))?,
                driver: std::fs::read_link(d.join("driver"))
                    .ok()
                    .and_then(|l| l.file_name().map(|n| n.to_string_lossy().into_owned())),
                on_the_bus: true,
            })
        })
        .collect();
    v.sort_by(|a, b| a.slot.cmp(&b.slot));
    Some(v)
}

/// The last name of the link at `link`, as the kernel's `driver` and
/// `subsystem` links name a driver and a bus.
fn link_name(link: &std::path::Path) -> Option<String> {
    std::fs::read_link(link)
        .ok()?
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
}

/// The devices behind DRM cards (`/sys/class/drm/card<N>`) that are not on
/// PCI: on arm64 a GPU is usually a platform device of the system on a
/// chip, with no PCI class to find it by. `None` when `/sys/class/drm`
/// cannot be read.
fn drm_cards_off_pci(host: &Host) -> Option<Vec<Pci>> {
    let base = host.path("/sys/class/drm");
    let dir = std::fs::read_dir(&base).ok()?;
    let mut v: Vec<Pci> = Vec::new();
    for e in dir.flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        let is_card = name
            .strip_prefix("card")
            .is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()));
        if !is_card {
            continue;
        }
        let Ok(dev) = std::fs::canonicalize(e.path().join("device")) else {
            continue;
        };
        if link_name(&dev.join("subsystem")).as_deref() == Some("pci") {
            continue;
        }
        let slot = dev
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or(name);
        if v.iter().any(|g| g.slot == slot) {
            continue;
        }
        v.push(Pci {
            slot,
            class: 0x03_00_00,
            vendor: 0,
            device: 0,
            driver: link_name(&dev.join("driver")),
            on_the_bus: false,
        });
    }
    v.sort_by(|a, b| a.slot.cmp(&b.slot));
    Some(v)
}

/// The machine's graphics devices, found as its architecture's row says
/// ([`simurvan_system::arch::GpuDiscovery`]): PCI display devices, and on
/// aarch64 also the DRM cards that are not on PCI. `None` when none of the
/// places they are found in can be read.
fn gpus(host: &Host) -> Option<Vec<Pci>> {
    use simurvan_system::arch::GpuDiscovery;
    let on_pci = pci(host).map(|d| d.into_iter().filter(|d| d.base() == 0x03).collect());
    match host.arch.gpu_discovery() {
        GpuDiscovery::PciClass => on_pci,
        GpuDiscovery::PciClassAndDrmCards => {
            let off_pci = drm_cards_off_pci(host);
            if on_pci.is_none() && off_pci.is_none() {
                return None;
            }
            let mut v: Vec<Pci> = on_pci.unwrap_or_default();
            v.extend(off_pci.unwrap_or_default());
            Some(v)
        }
    }
}

/// What [`gpus`] reads, for "not checked" when it can read none of it.
fn gpu_sources(host: &Host) -> &'static str {
    use simurvan_system::arch::GpuDiscovery;
    match host.arch.gpu_discovery() {
        GpuDiscovery::PciClass => "/sys/bus/pci",
        GpuDiscovery::PciClassAndDrmCards => "/sys/bus/pci or /sys/class/drm",
    }
}

/// DMI vendor and product names hypervisors give their machines (as
/// systemd-detect-virt reads them), matched at the start of
/// `sys_vendor` or `product_name`. Hyper-V is "Microsoft Corporation"
/// with product "Virtual Machine" ([`dmi_says_virtual`]); a vendor that
/// also sells bare metal under the same name (Amazon EC2) is left out.
const HYPERVISOR_DMI: [&str; 13] = [
    "QEMU",
    "KVM",
    "VMware",
    "VMW",
    "innotek GmbH",
    "VirtualBox",
    "Xen",
    "Bochs",
    "Parallels",
    "BHYVE",
    "OpenStack",
    "KubeVirt",
    "Apple Virtualization",
];

/// The firmware's DMI tables name a hypervisor's machine.
fn dmi_says_virtual(host: &Host) -> bool {
    let read = |f: &str| {
        host.read(&format!("/sys/class/dmi/id/{f}"))
            .map(|s| s.trim().to_owned())
            .unwrap_or_default()
    };
    let (vendor, product) = (read("sys_vendor"), read("product_name"));
    HYPERVISOR_DMI
        .iter()
        .any(|h| vendor.starts_with(h) || product.starts_with(h))
        || (vendor == "Microsoft Corporation" && product == "Virtual Machine")
}

/// The machine says it runs under a hypervisor, where its architecture
/// says it ([`simurvan_system::arch::VmEvidence`]): on `x86_64` the CPU's
/// `hypervisor` flag in `/proc/cpuinfo`. arm64's `/proc/cpuinfo` has
/// `Features` and no such bit (audit RC-2), so there the firmware's
/// description is read: a device tree `hypervisor` node (Xen) or QEMU's
/// `fw-cfg@` node, `/sys/hypervisor/type`, or a hypervisor's DMI names.
fn virtual_machine(host: &Host) -> bool {
    use simurvan_system::arch::VmEvidence;
    match host.arch.vm_evidence() {
        VmEvidence::CpuFlag => host.read("/proc/cpuinfo").is_some_and(|t| {
            t.lines()
                .filter(|l| l.starts_with("flags"))
                .any(|l| l.split_whitespace().any(|f| f == "hypervisor"))
        }),
        VmEvidence::Firmware => {
            names_in(host, "/proc/device-tree")
                .iter()
                .any(|n| n == "hypervisor" || n.starts_with("fw-cfg@"))
                || host
                    .read("/sys/hypervisor/type")
                    .is_some_and(|t| !t.trim().is_empty())
                || dmi_says_virtual(host)
        }
    }
}

fn names_in(host: &Host, abs: &str) -> Vec<String> {
    let mut v: Vec<String> = std::fs::read_dir(host.path(abs))
        .map(|d| {
            d.flatten()
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    v.sort();
    v
}

/// The names in pacman's local database.
fn installed(host: &Host) -> BTreeSet<String> {
    crate::hardware::installed(host)
}

/// The GPU the desktop runs on: the firmware's boot display, else the
/// first GPU (as the hardware plan's primary GPU, without the hybrid
/// rule: on a hybrid laptop the boot display is the integrated GPU).
fn primary(host: &Host, gpus: &[&Pci]) -> Option<Pci> {
    gpus.iter()
        .find(|g| {
            host.read(&format!("/sys/bus/pci/devices/{}/boot_vga", g.slot))
                .is_some_and(|s| s.trim() == "1")
        })
        .or_else(|| gpus.first())
        .map(|g| (*g).clone())
}

/// Drivers of GPUs that only exist in virtual machines.
const VIRTUAL_GPU_DRIVERS: [&str; 7] = [
    "virtio-pci",
    "virtio_gpu",
    "bochs-drm",
    "bochs",
    "qxl",
    "vmwgfx",
    "vboxvideo",
];
/// NVIDIA's own driver packages: when one is installed, an NVIDIA GPU
/// should run on `nvidia`.
const NVIDIA_PACKAGES: [&str; 6] = [
    "nvidia-open",
    "nvidia-open-dkms",
    "nvidia",
    "nvidia-dkms",
    "nvidia-580xx",
    "nvidia-580xx-dkms",
];

const KERNEL_LOG: &str = "journalctl -k -b";

/// An NVIDIA GPU with a driver package installed that cannot drive its
/// generation (ADR 0053): NVIDIA's open modules on a Maxwell-to-Volta GPU
/// (what Arch's `nvidia` now pulls in), or a 580 or open driver on Kepler.
/// The class is the hardware table's, by device id; a GPU already on
/// `nvidia` works and is never judged.
fn wrong_nvidia_driver(g: &Pci, have: &BTreeSet<String>) -> Option<(String, String)> {
    use simurvan_install_core::nvidia;
    if g.vendor != nvidia::VENDOR || g.driver.as_deref() == Some("nvidia") {
        return None;
    }
    // Only a judged package can be wrong: without one, the table is not
    // even read (doctor stays fast).
    if !nvidia::Class::Nouveau
        .cannot_drive()
        .iter()
        .any(|p| have.contains(*p))
    {
        return None;
    }
    let class = nvidia::generation(g.device)?;
    let bad: Vec<&str> = class
        .cannot_drive()
        .iter()
        .copied()
        .filter(|p| have.contains(*p))
        .collect();
    if bad.is_empty() {
        return None;
    }
    let mut remove: Vec<&str> = bad.clone();
    for p in &bad {
        if let Some(u) = nvidia::user_space(p)
            && have.contains(u)
            && !remove.contains(&u)
        {
            remove.push(u);
        }
    }
    let runs = g.driver.as_deref().unwrap_or("no driver");
    Some((
        format!(
            "the GPU {} is {}: {} cannot drive it (it runs on {runs}); it takes {}",
            g.ids(),
            class.generation(),
            bad.join(" and "),
            class.driver()
        ),
        format!(
            "sudo pacman -Rs {} and restart; simurvan hardware plan names what it needs",
            remove.join(" ")
        ),
    ))
}

/// `renderer`: every GPU has a driver, NVIDIA's driver is the one in use
/// when it is installed, and there is a render node for apps to draw with.
pub(crate) fn renderer(host: &Host) -> CheckResult {
    const ID: &str = "renderer";
    let Some(found) = gpus(host) else {
        return pass(
            ID,
            format!("not checked: {} cannot be read here", gpu_sources(host)),
        );
    };
    let gpus: Vec<&Pci> = found.iter().collect();
    if gpus.is_empty() {
        return warn(
            ID,
            "no graphics card found: the desktop cannot draw",
            format!("{KERNEL_LOG} | grep -iE 'drm|gpu' says what the kernel saw"),
        );
    }
    let vm = virtual_machine(host);
    let have = installed(host);
    let nvidia_installed = NVIDIA_PACKAGES.iter().find(|p| have.contains(**p));
    let mut problems = Vec::new();
    let mut hints = Vec::new();
    for g in &gpus {
        if let Some((problem, hint)) = wrong_nvidia_driver(g, &have) {
            problems.push(problem);
            hints.push(hint);
            continue;
        }
        match (g.driver.as_deref(), g.vendor, nvidia_installed) {
            (None, _, _) => {
                problems.push(format!("the GPU {} has no driver", g.ids()));
                hints.push(format!(
                    "simurvan hardware plan says what it needs; {KERNEL_LOG} says why none loaded"
                ));
            }
            (Some(d), 0x10de, Some(pkg)) if d != "nvidia" => {
                problems.push(format!(
                    "NVIDIA's driver is installed ({pkg}), but the GPU {} runs on {d}",
                    g.ids()
                ));
                hints.push(format!(
                    "restart to use it; if it stays on {d}, {KERNEL_LOG} | grep -i nvidia says why (Secure Boot must be off)"
                ));
            }
            _ => {}
        }
    }
    let nodes: Vec<String> = names_in(host, "/dev/dri")
        .into_iter()
        .filter(|n| n.starts_with("renderD"))
        .collect();
    let main = primary(host, &gpus);
    let drv = main
        .as_ref()
        .and_then(|g| g.driver.clone())
        .unwrap_or_else(|| "no driver".to_owned());
    if nodes.is_empty() {
        if vm {
            if problems.is_empty() {
                return pass(
                    ID,
                    format!(
                        "a virtual GPU ({drv}) without 3D: apps draw in software, as a virtual machine does"
                    ),
                );
            }
        } else {
            problems.push(
                "no render node (/dev/dri/renderD*): apps draw with the CPU, slowly".to_owned(),
            );
            hints.push(format!("{KERNEL_LOG} | grep -i drm says why"));
        }
    }
    if !problems.is_empty() {
        hints.dedup();
        return warn(ID, problems.join("; "), hints.join("; "));
    }
    let slot = main.map(|g| g.slot).unwrap_or_default();
    pass(
        ID,
        format!(
            "the desktop draws on {drv} ({slot}); render node {}",
            nodes.join(", ")
        ),
    )
}

/// `video`: the primary GPU's VA-API driver, so videos are decoded by the
/// GPU, not the CPU.
pub(crate) fn video(host: &Host) -> CheckResult {
    const ID: &str = "video";
    let Some(found) = gpus(host) else {
        return pass(
            ID,
            format!("not checked: {} cannot be read here", gpu_sources(host)),
        );
    };
    let gpus: Vec<&Pci> = found.iter().collect();
    let Some(g) = primary(host, &gpus) else {
        return pass(ID, "not checked: no graphics card (see renderer)");
    };
    let Some(drv) = g.driver.as_deref() else {
        return pass(ID, "not checked: the GPU has no driver (see renderer)");
    };
    let dri = |f: &str| host.path("/usr/lib/dri").join(f).is_file();
    let cpu_decodes = "videos are decoded by the CPU: smooth enough for most, but slower and hungrier on a battery";
    let (want, files, hint): (&str, &[&str], &str) = match drv {
        "i915" | "xe" => (
            "Intel",
            &["iHD_drv_video.so", "i965_drv_video.so"],
            "sudo simurvan update --add intel-media-driver (Broadwell and newer; libva-intel-driver for older)",
        ),
        "amdgpu" => (
            "AMD",
            &["radeonsi_drv_video.so"],
            "Mesa decodes for AMD: sudo simurvan update --add mesa",
        ),
        "nvidia" => (
            "NVIDIA",
            &["nvidia_drv_video.so"],
            "sudo simurvan update --add libva-nvidia-driver",
        ),
        d if VIRTUAL_GPU_DRIVERS.contains(&d) => {
            return pass(
                ID,
                format!(
                    "a virtual GPU ({d}): videos are decoded by the CPU, as in any virtual machine"
                ),
            );
        }
        d => {
            return pass(
                ID,
                format!(
                    "not checked for {d}: Simurvan knows the decoders of Intel, AMD and NVIDIA's own driver"
                ),
            );
        }
    };
    match files.iter().find(|f| dri(f)) {
        Some(f) => pass(
            ID,
            format!("the {want} GPU decodes video (VA-API: /usr/lib/dri/{f})"),
        ),
        None => warn(
            ID,
            format!("no VA-API driver for the {want} GPU ({drv}): {cpu_decodes}"),
            hint,
        ),
    }
}

/// The cards ALSA lists in `/proc/asound/cards`.
fn sound_cards(text: &str) -> Vec<String> {
    text.lines()
        .filter_map(|l| {
            let l = l.trim_start();
            let (n, rest) = l.split_once(' ')?;
            n.parse::<u32>().ok()?;
            let name = rest.split_once("]:").map_or(rest, |(_, r)| r).trim();
            Some(name.split(" - ").last().unwrap_or(name).trim().to_owned())
        })
        .collect()
}

/// `audio`: a sound card came up for every sound device, and `PipeWire` is
/// there to play through it.
pub(crate) fn audio(host: &Host) -> CheckResult {
    const ID: &str = "audio";
    let devs = pci(host);
    let cards_text = host.read("/proc/asound/cards");
    if devs.is_none() && cards_text.is_none() {
        return pass(ID, "not checked: /sys and /proc/asound cannot be read here");
    }
    let cards = cards_text.as_deref().map(sound_cards).unwrap_or_default();
    let sound: Vec<Pci> = devs
        .unwrap_or_default()
        .into_iter()
        .filter(|d| d.base() == 0x04 && matches!(d.sub(), 0x01 | 0x03))
        .collect();
    let log = format!("{KERNEL_LOG} | grep -iE 'snd|sof|firmware' says why");
    if let Some(d) = sound.iter().find(|d| d.driver.is_none()) {
        return warn(
            ID,
            format!(
                "the sound device {} has no driver: no sound from it",
                d.ids()
            ),
            log,
        );
    }
    if cards.is_empty() {
        if let Some(d) = sound.first() {
            return warn(
                ID,
                format!(
                    "the sound device {} has its driver ({}), but no sound card came up: usually firmware it could not load",
                    d.ids(),
                    d.driver.as_deref().unwrap_or("?")
                ),
                log,
            );
        }
        if virtual_machine(host) {
            return pass(ID, "no sound card: this virtual machine has none");
        }
        return warn(
            ID,
            "no sound card found",
            format!("a USB or Bluetooth headset still plays; {log}"),
        );
    }
    if !host.has_binary("pipewire") && !host.path("/usr/bin/pipewire").is_file() {
        return warn(
            ID,
            format!(
                "sound card {} found, but PipeWire is not installed: nothing plays through it",
                cards.join(", ")
            ),
            "sudo simurvan update --add pipewire pipewire-pulse wireplumber",
        );
    }
    pass(ID, format!("sound card {}", cards.join(", ")))
}

/// What `/sys/class/rfkill` says of Wi-Fi: `(hard, soft)` blocked.
fn wifi_blocked(host: &Host) -> (bool, bool) {
    let mut hard = false;
    let mut soft = false;
    for n in names_in(host, "/sys/class/rfkill") {
        let at = |f: &str| {
            host.read(&format!("/sys/class/rfkill/{n}/{f}"))
                .map(|s| s.trim().to_owned())
                .unwrap_or_default()
        };
        if at("type") == "wlan" {
            hard |= at("hard") == "1";
            soft |= at("soft") == "1";
        }
    }
    (hard, soft)
}

/// `wifi`: a Wi-Fi card has its driver and firmware, and is switched on.
pub(crate) fn wifi(host: &Host) -> CheckResult {
    const ID: &str = "wifi";
    let devs = pci(host);
    let net_dir = host.path("/sys/class/net");
    if devs.is_none() && !net_dir.is_dir() {
        return pass(ID, "not checked: /sys cannot be read here");
    }
    let ifaces: Vec<String> = names_in(host, "/sys/class/net")
        .into_iter()
        .filter(|i| {
            let d = net_dir.join(i);
            d.join("wireless").exists() || d.join("phy80211").exists()
        })
        .collect();
    let cards: Vec<Pci> = devs
        .unwrap_or_default()
        .into_iter()
        .filter(|d| d.base() == 0x02 && d.sub() == 0x80)
        .collect();
    let waits = waiting_firmware(host);
    if ifaces.is_empty() {
        if let Some(r) = cards.iter().find_map(|c| wl_card(host, c)) {
            return r;
        }
        if let Some(c) = cards.iter().find(|c| c.driver.is_none()) {
            return warn(
                ID,
                format!("the Wi-Fi card {} has no driver: no Wi-Fi", c.ids()),
                if waits {
                    "its firmware waits for a network (see hardware): connect a cable, or share a phone's internet over USB".to_owned()
                } else {
                    "simurvan hardware plan says what it needs; a cable or a phone shared over USB gets you online meanwhile".to_owned()
                },
            );
        }
        if let Some(c) = cards.first() {
            return warn(
                ID,
                format!(
                    "the Wi-Fi card {} has its driver ({}), but no Wi-Fi came up: usually firmware it could not load",
                    c.ids(),
                    c.driver.as_deref().unwrap_or("?")
                ),
                format!("{KERNEL_LOG} | grep -i firmware names it"),
            );
        }
        return pass(
            ID,
            "no Wi-Fi card: a network cable or a phone over USB connects",
        );
    }
    match wifi_blocked(host) {
        (true, _) => warn(
            ID,
            format!(
                "Wi-Fi ({}) is switched off by a key or switch on the computer (airplane mode)",
                ifaces.join(", ")
            ),
            "turn it on with the computer's Wi-Fi key or switch",
        ),
        (false, true) => warn(
            ID,
            format!("Wi-Fi ({}) is turned off", ifaces.join(", ")),
            "turn it on in the bar's Wi-Fi panel, or: rfkill unblock wifi",
        ),
        (false, false) => pass(ID, format!("Wi-Fi ready ({})", ifaces.join(", "))),
    }
}

/// A Broadcom Wi-Fi card the hardware plan gives Broadcom's `wl` (ADR 0068
/// decision 3: a row with `dkms` that fired on this card), when no Wi-Fi
/// came up: what stands between it and its driver, with the one thing to
/// do. `None` for any other card, or with no record.
fn wl_card(host: &Host, c: &Pci) -> Option<CheckResult> {
    const ID: &str = "wifi";
    const ONLINE: &str =
        "a network cable or a phone's internet shared over USB connects this computer meanwhile";
    let v: serde_json::Value = serde_json::from_str(&host.read(crate::hardware::RECORD)?).ok()?;
    let word = format!("pci {}", c.ids());
    let have = installed(host);
    let row = crate::hardware::dkms_rows(host, &v, &have)
        .into_iter()
        .find(|d| d.because.contains(&word))?;
    let module = row.modules.join(", ");
    let first = row.modules.first()?.clone();
    if !row.installed {
        return Some(warn(
            ID,
            format!(
                "the Broadcom Wi-Fi card {} waits for its driver ({module}), built on this computer once it is installed",
                c.ids()
            ),
            if row.later {
                "connect a network cable, or share a phone's internet over USB: it installs on its own (see hardware)".to_owned()
            } else {
                format!("simurvan hardware plan says why it is not installed; {ONLINE}")
            },
        ));
    }
    let running = host
        .read("/proc/sys/kernel/osrelease")
        .map(|s| s.trim().to_owned())
        .unwrap_or_default();
    if let Some(g) = row
        .gaps
        .iter()
        .find(|g| g.kernel.release == running)
        .or_else(|| row.gaps.first())
    {
        return Some(warn(
            ID,
            format!("the Wi-Fi card {} has no driver: {}", c.ids(), g.text()),
            format!("{}; {ONLINE}", g.action()),
        ));
    }
    let in_use = c.driver.as_deref().is_some_and(|d| {
        row.modules
            .iter()
            .any(|m| m.replace('-', "_") == d.replace('-', "_"))
    });
    if in_use {
        return None;
    }
    // Built since this boot: a restart uses it. Built before it: the
    // kernel had it at boot and did not take the card, which its log says.
    let built_at = row
        .kernels
        .iter()
        .find(|k| k.release == running)
        .and_then(|k| simurvan_system::dkms::module_file(&host.root, k, &first))
        .and_then(|f| std::fs::metadata(f).ok())
        .and_then(|m| m.modified().ok())
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_secs());
    let booted = host.read("/proc/stat").and_then(|t| {
        t.lines()
            .find_map(|l| l.strip_prefix("btime "))
            .and_then(|b| b.trim().parse::<u64>().ok())
    });
    Some(match (built_at, booted) {
        (Some(b), Some(boot)) if b < boot => warn(
            ID,
            format!(
                "the Wi-Fi card {} has its driver ({module}) built for this kernel, but the kernel did not take the card with it at boot",
                c.ids()
            ),
            format!("{KERNEL_LOG} | grep -iw {first} says why; {ONLINE}"),
        ),
        _ => warn(
            ID,
            format!(
                "the Wi-Fi card {} has its driver ({module}) built, but it is not in use yet",
                c.ids()
            ),
            "restart the computer to use it",
        ),
    })
}

/// Whether the hardware plan has Wi-Fi firmware waiting for a network.
fn waiting_firmware(host: &Host) -> bool {
    host.read(crate::hardware::RECORD).is_some_and(|t| {
        serde_json::from_str::<serde_json::Value>(&t).is_ok_and(|v| {
            v["rows"].as_array().is_some_and(|rows| {
                rows.iter().any(|r| {
                    r["later"] == true
                        && r["status"] == "pending"
                        && r["packages"]
                            .as_array()
                            .is_some_and(|p| p.iter().any(|x| x == "linux-firmware-marvell"))
                })
            })
        })
    })
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::Status;

    struct M {
        _t: tempfile::TempDir,
        h: Host,
    }

    impl M {
        fn new() -> Self {
            let t = tempfile::tempdir().expect("temp dir");
            let h = Host {
                root: t.path().to_owned(),
                path_dirs: vec![t.path().join("usr/bin")],
                config_path: None,
                config_owner: None,
                arch: simurvan_system::Arch::X86_64,
            };
            let m = Self { _t: t, h };
            m.dir("sys/bus/pci/devices");
            m.dir("sys/class/net");
            m
        }
        /// An aarch64 machine: its `/proc/cpuinfo` has `Features`, never
        /// a `hypervisor` flag.
        fn aarch64() -> Self {
            let mut m = Self::new();
            m.h.arch = simurvan_system::Arch::Aarch64;
            m.put(
                "proc/cpuinfo",
                "processor\t: 0\nFeatures\t: fp asimd evtstrm aes pmull sha1 sha2 crc32\n",
            );
            m
        }
        /// A DRM card whose device is the platform device `name` on
        /// `driver`, linked as the kernel links them.
        fn platform_card(&self, card: &str, name: &str, driver: &str) -> &Self {
            let dev = format!("sys/devices/platform/{name}");
            self.dir(&format!("{dev}/drm/{card}"));
            self.dir("sys/bus/platform");
            self.dir(&format!("sys/bus/platform/drivers/{driver}"));
            self.dir("sys/class/drm");
            let link = |to: &str, at: &str| {
                let _ = std::os::unix::fs::symlink(to, self.h.root.join(at));
            };
            link("../../../bus/platform", &format!("{dev}/subsystem"));
            link(
                &format!("../../../bus/platform/drivers/{driver}"),
                &format!("{dev}/driver"),
            );
            link(
                &format!("../../devices/platform/{name}/drm/{card}"),
                &format!("sys/class/drm/{card}"),
            );
            link("../..", &format!("{dev}/drm/{card}/device"));
            self
        }
        fn dir(&self, rel: &str) {
            let _ = std::fs::create_dir_all(self.h.root.join(rel));
        }
        fn put(&self, rel: &str, text: &str) {
            let p = self.h.root.join(rel);
            let _ = std::fs::create_dir_all(p.parent().unwrap_or(&self.h.root));
            let _ = std::fs::write(p, text);
        }
        fn pci(&self, slot: &str, class: &str, ids: &str, drv: Option<&str>) -> &Self {
            let d = format!("sys/bus/pci/devices/{slot}");
            let (v, p) = ids.split_once(':').unwrap_or_default();
            self.put(&format!("{d}/class"), &format!("0x{class}00\n"));
            self.put(&format!("{d}/vendor"), &format!("0x{v}\n"));
            self.put(&format!("{d}/device"), &format!("0x{p}\n"));
            if let Some(drv) = drv {
                let _ = std::os::unix::fs::symlink(
                    format!("../../../bus/pci/drivers/{drv}"),
                    self.h.root.join(&d).join("driver"),
                );
            }
            self
        }
        fn pkg(&self, name: &str) -> &Self {
            self.put(
                &format!("var/lib/pacman/local/{name}-1-1/desc"),
                &format!("%NAME%\n{name}\n"),
            );
            self
        }
        fn vm(&self) -> &Self {
            self.put(
                "proc/cpuinfo",
                "processor\t: 0\nflags\t\t: fpu sse2 hypervisor\n",
            );
            self
        }
        fn real(&self) -> &Self {
            self.put("proc/cpuinfo", "processor\t: 0\nflags\t\t: fpu sse2 avx2\n");
            self
        }
    }

    #[test]
    fn nothing_readable_passes_as_not_checked() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = Host {
            root: t.path().to_owned(),
            path_dirs: vec![],
            config_path: None,
            config_owner: None,
            arch: simurvan_system::Arch::X86_64,
        };
        for r in [renderer(&h), video(&h), audio(&h), wifi(&h)] {
            assert_eq!(r.status, Status::Pass, "{r}");
            assert!(r.summary.starts_with("not checked"), "{r}");
        }
    }

    #[test]
    fn an_intel_laptop_that_works() {
        let m = M::new();
        m.real()
            .pci("0000:00:02.0", "0300", "8086:9a49", Some("i915"))
            .pci("0000:00:14.3", "0280", "8086:a0f0", Some("iwlwifi"))
            .pci(
                "0000:00:1f.3",
                "0401",
                "8086:a0c8",
                Some("sof-audio-pci-intel-tgl"),
            );
        m.put("sys/bus/pci/devices/0000:00:02.0/boot_vga", "1\n");
        m.put("dev/dri/renderD128", "");
        m.put("dev/dri/card1", "");
        m.put("usr/lib/dri/iHD_drv_video.so", "");
        m.put(
            "proc/asound/cards",
            " 0 [sofhdadsp      ]: sof-hda-dsp - sof-hda-dsp\n                      LENOVO-20XWCTO1WW\n",
        );
        m.put("usr/bin/pipewire", "");
        m.dir("sys/class/net/wlan0/wireless");
        m.dir("sys/class/net/lo");
        m.put("sys/class/rfkill/rfkill0/type", "wlan\n");
        m.put("sys/class/rfkill/rfkill0/hard", "0\n");
        m.put("sys/class/rfkill/rfkill0/soft", "0\n");
        let r = renderer(&m.h);
        assert_eq!(r.status, Status::Pass, "{r}");
        assert_eq!(
            r.summary,
            "the desktop draws on i915 (0000:00:02.0); render node renderD128"
        );
        let r = video(&m.h);
        assert_eq!(r.status, Status::Pass, "{r}");
        assert_eq!(
            r.summary,
            "the Intel GPU decodes video (VA-API: /usr/lib/dri/iHD_drv_video.so)"
        );
        let r = audio(&m.h);
        assert_eq!(
            (r.status, r.summary.as_str()),
            (Status::Pass, "sound card sof-hda-dsp")
        );
        let r = wifi(&m.h);
        assert_eq!(
            (r.status, r.summary.as_str()),
            (Status::Pass, "Wi-Fi ready (wlan0)")
        );
    }

    #[test]
    fn the_nvidia_driver_installed_but_nouveau_in_use_says_restart() {
        let m = M::new();
        m.real()
            .pci("0000:01:00.0", "0300", "10de:2684", Some("nouveau"))
            .pkg("nvidia-open")
            .pkg("nvidia-utils");
        m.put("dev/dri/renderD128", "");
        let r = renderer(&m.h);
        assert_eq!(r.status, Status::Warn);
        assert_eq!(
            r.summary,
            "NVIDIA's driver is installed (nvidia-open), but the GPU 0000:01:00.0 [10de:2684] runs on nouveau"
        );
        assert!(r.hint.starts_with("restart to use it"), "{r}");
        // nouveau: decoders not judged.
        assert_eq!(video(&m.h).status, Status::Pass);

        // After the restart: nvidia bound, but no VA-API driver for it.
        let m = M::new();
        m.real()
            .pci("0000:01:00.0", "0300", "10de:2684", Some("nvidia"))
            .pkg("nvidia-open");
        m.put("dev/dri/renderD128", "");
        assert_eq!(renderer(&m.h).status, Status::Pass);
        let r = video(&m.h);
        assert_eq!(r.status, Status::Warn);
        assert!(
            r.summary.starts_with(
                "no VA-API driver for the NVIDIA GPU (nvidia): videos are decoded by the CPU"
            ),
            "{r}"
        );
        assert_eq!(r.hint, "sudo simurvan update --add libva-nvidia-driver");
    }

    #[test]
    fn a_driver_that_cannot_drive_the_gpus_generation_is_named() {
        // ADR 0053. Arch's `nvidia` is now nvidia-open, which needs Turing's
        // GSP: on a GTX 1080 (Pascal) nothing binds, and nvidia-utils keeps
        // nouveau off. The cause is named, not "has no driver" or "restart".
        let m = M::new();
        m.real()
            .pci("0000:01:00.0", "0300", "10de:1b80", None)
            .pkg("nvidia-open")
            .pkg("nvidia-utils");
        m.put("dev/dri/renderD128", "");
        let r = renderer(&m.h);
        assert_eq!(r.status, Status::Warn);
        assert_eq!(
            r.summary,
            "the GPU 0000:01:00.0 [10de:1b80] is Maxwell, Pascal or Volta: nvidia-open cannot drive it (it runs on no driver); it takes NVIDIA's 580 legacy driver (nvidia-580xx, [simurvan-nonfree])"
        );
        assert_eq!(
            r.hint,
            "sudo pacman -Rs nvidia-open nvidia-utils and restart; simurvan hardware plan names what it needs"
        );

        // Kepler (GTX 770) with the 580 driver: 580 dropped Kepler.
        let m = M::new();
        m.real()
            .pci("0000:01:00.0", "0300", "10de:1184", Some("nouveau"))
            .pkg("nvidia-580xx")
            .pkg("nvidia-580xx-utils");
        m.put("dev/dri/renderD128", "");
        let r = renderer(&m.h);
        assert_eq!(r.status, Status::Warn);
        assert!(
            r.summary.starts_with(
                "the GPU 0000:01:00.0 [10de:1184] is Kepler or older: nvidia-580xx cannot drive it (it runs on nouveau); it takes nouveau"
            ),
            "{r}"
        );
        assert!(
            r.hint
                .starts_with("sudo pacman -Rs nvidia-580xx nvidia-580xx-utils and restart"),
            "{r}"
        );

        // The right driver for Pascal, not yet bound: the usual restart.
        let m = M::new();
        m.real()
            .pci("0000:01:00.0", "0300", "10de:1b80", Some("nouveau"))
            .pkg("nvidia-580xx")
            .pkg("nvidia-580xx-utils");
        m.put("dev/dri/renderD128", "");
        let r = renderer(&m.h);
        assert!(r.hint.starts_with("restart to use it"), "{r}");

        // A GPU on `nvidia` works, whatever is installed beside it.
        let m = M::new();
        m.real()
            .pci("0000:01:00.0", "0300", "10de:1b80", Some("nvidia"))
            .pkg("nvidia-open")
            .pkg("nvidia-580xx");
        m.put("dev/dri/renderD128", "");
        assert_eq!(renderer(&m.h).status, Status::Pass);
    }

    #[test]
    fn a_gpu_without_a_driver_or_render_node_is_said() {
        let m = M::new();
        m.real().pci("0000:03:00.0", "0300", "1002:7550", None);
        let r = renderer(&m.h);
        assert_eq!(r.status, Status::Warn);
        assert!(
            r.summary
                .starts_with("the GPU 0000:03:00.0 [1002:7550] has no driver; no render node"),
            "{r}"
        );
        assert!(
            r.hint
                .starts_with("simurvan hardware plan says what it needs"),
            "{r}"
        );
        assert!(video(&m.h).summary.contains("no driver"));

        let m = M::new();
        m.real()
            .pci("0000:03:00.0", "0300", "1002:7550", Some("amdgpu"));
        let r = video(&m.h);
        assert_eq!(r.status, Status::Warn);
        assert!(r.hint.contains("mesa"), "{r}");
        let empty = M::new();
        let r = renderer(&empty.h);
        assert_eq!(r.status, Status::Warn);
        assert!(r.summary.starts_with("no graphics card found"));
    }

    #[test]
    fn a_virtual_machine_is_never_warned_for_what_it_lacks() {
        // As the ISO E2E boots: virtio-vga (virtio-pci, a render node),
        // QEMU's std VGA and bochs-display (bochs-drm, no render node),
        // and no sound card at all. doctor must not warn about any of it.
        for (ids, drv, node) in [
            ("1af4:1050", "virtio-pci", true),
            ("1234:1111", "bochs-drm", false),
            ("1b36:0100", "qxl", false),
            ("15ad:0405", "vmwgfx", true),
        ] {
            let m = M::new();
            m.vm().pci("0000:00:01.0", "0300", ids, Some(drv)).pci(
                "0000:00:02.0",
                "0200",
                "1af4:1000",
                Some("virtio-pci"),
            );
            m.dir("sys/class/net/enp0s2");
            if node {
                m.put("dev/dri/renderD128", "");
            }
            for r in [renderer(&m.h), video(&m.h), audio(&m.h), wifi(&m.h)] {
                assert_eq!(r.status, Status::Pass, "{ids}: {r}");
            }
            assert!(video(&m.h).summary.starts_with("a virtual GPU"));
            assert_eq!(
                audio(&m.h).summary,
                "no sound card: this virtual machine has none"
            );
            assert_eq!(
                wifi(&m.h).summary,
                "no Wi-Fi card: a network cable or a phone over USB connects"
            );
        }
    }

    /// Audit RC-2: an aarch64 virtual machine has no `hypervisor` flag in
    /// `/proc/cpuinfo`, so `renderer` warned "no render node" and `audio`
    /// "no sound card found" for what every such VM lacks. Its firmware
    /// says it: QEMU's `fw-cfg` device tree node, a hypervisor's DMI
    /// names, or `/sys/hypervisor/type`.
    #[test]
    fn an_aarch64_virtual_machine_is_known_by_its_firmware() {
        let evidence: [(&str, &str); 4] = [
            (
                "proc/device-tree/fw-cfg@9020000/compatible",
                "qemu,fw-cfg-mmio",
            ),
            ("proc/device-tree/hypervisor/compatible", "xen,xen"),
            ("sys/hypervisor/type", "xen\n"),
            ("sys/class/dmi/id/sys_vendor", "QEMU\n"),
        ];
        for (file, text) in evidence {
            let m = M::aarch64();
            m.pci("0000:00:01.0", "0300", "1af4:1050", Some("virtio-pci"));
            m.put(file, text);
            let r = renderer(&m.h);
            assert_eq!(r.status, Status::Pass, "{file}: {r}");
            assert_eq!(
                r.summary,
                "a virtual GPU (virtio-pci) without 3D: apps draw in software, as a virtual machine does",
                "{file}"
            );
            let a = audio(&m.h);
            assert_eq!(a.status, Status::Pass, "{file}: {a}");
            assert_eq!(a.summary, "no sound card: this virtual machine has none");
        }
        // Hyper-V is Microsoft's "Virtual Machine"; a Surface is not one.
        for (product, vm) in [("Virtual Machine", true), ("Surface Pro 11", false)] {
            let m = M::aarch64();
            m.put("sys/class/dmi/id/sys_vendor", "Microsoft Corporation\n");
            m.put("sys/class/dmi/id/product_name", &format!("{product}\n"));
            assert_eq!(virtual_machine(&m.h), vm, "{product}");
        }
        // Real arm64 hardware says none of it.
        let m = M::aarch64();
        m.put("sys/class/dmi/id/sys_vendor", "LENOVO\n");
        m.dir("proc/device-tree/cpus");
        assert!(!virtual_machine(&m.h));
    }

    /// Audit RC-2: an arm64 GPU is usually a platform device of the system
    /// on a chip, with no PCI class: `renderer` said "no graphics card
    /// found: the desktop cannot draw" on a working desktop. Its DRM card
    /// is a GPU too, named by its device.
    #[test]
    fn an_aarch64_gpu_off_pci_is_found_by_its_drm_card() {
        let m = M::aarch64();
        m.platform_card("card0", "fde60000.gpu", "panfrost");
        m.put("dev/dri/renderD128", "");
        let r = renderer(&m.h);
        assert_eq!(r.status, Status::Pass, "{r}");
        assert_eq!(
            r.summary,
            "the desktop draws on panfrost (fde60000.gpu); render node renderD128"
        );
        let v = video(&m.h);
        assert_eq!(
            v.summary,
            "not checked for panfrost: Simurvan knows the decoders of Intel, AMD and NVIDIA's own driver"
        );
        // Without its render node the board is warned for it, as x86 is.
        let _ = std::fs::remove_file(m.h.root.join("dev/dri/renderD128"));
        let r = renderer(&m.h);
        assert_eq!(r.status, Status::Warn, "{r}");
        assert!(r.summary.contains("no render node"), "{r}");
    }

    /// RC-2 changed nothing on `x86_64`: an `x86_64` machine is judged by its
    /// CPU flag and PCI alone, whatever firmware nodes or non-PCI DRM
    /// cards its root holds, word for word as before.
    #[test]
    fn an_x86_64_machine_reads_only_its_cpu_flag_and_pci() {
        let results = |extra: bool| -> Vec<String> {
            let m = M::new();
            m.real().pci("0000:00:02.0", "0300", "8086:9a49", None).pci(
                "0000:00:1f.3",
                "0401",
                "8086:a0c8",
                Some("snd_hda_intel"),
            );
            if extra {
                m.put("proc/device-tree/fw-cfg@9020000/compatible", "qemu");
                m.put("sys/class/dmi/id/sys_vendor", "QEMU\n");
                m.put("sys/hypervisor/type", "xen\n");
                m.platform_card("card1", "simple-framebuffer.0", "simpledrm");
            }
            [renderer(&m.h), video(&m.h), audio(&m.h)]
                .iter()
                .map(ToString::to_string)
                .collect()
        };
        assert_eq!(results(true), results(false));
        let none = M::new();
        none.real();
        assert_eq!(
            renderer(&none.h).summary,
            "no graphics card found: the desktop cannot draw"
        );
    }

    #[test]
    fn sound_problems_are_said_with_where_to_look() {
        let m = M::new();
        m.real().pci("0000:00:1f.3", "0401", "8086:51c8", None);
        let r = audio(&m.h);
        assert_eq!(r.status, Status::Warn);
        assert!(r.summary.contains("has no driver"), "{r}");
        let m = M::new();
        m.real().pci(
            "0000:00:1f.3",
            "0401",
            "8086:51c8",
            Some("sof-audio-pci-intel-tgl"),
        );
        m.put("proc/asound/cards", "--- no soundcards ---\n");
        let r = audio(&m.h);
        assert!(
            r.summary
                .contains("no sound card came up: usually firmware"),
            "{r}"
        );
        let m = M::new();
        m.real();
        m.put("proc/asound/cards", "--- no soundcards ---\n");
        assert_eq!(audio(&m.h).summary, "no sound card found");
        let m = M::new();
        m.real()
            .pci("0000:00:1f.3", "0403", "8086:a348", Some("snd_hda_intel"));
        m.put("proc/asound/cards", " 0 [PCH            ]: HDA-Intel - HDA Intel PCH\n                      HDA Intel PCH at 0xa1210000 irq 141\n");
        let r = audio(&m.h);
        assert_eq!(r.status, Status::Warn);
        assert!(
            r.summary
                .starts_with("sound card HDA Intel PCH found, but PipeWire"),
            "{r}"
        );
        assert!(r.hint.contains("pipewire"));
    }

    #[test]
    fn wifi_without_driver_firmware_or_switched_off() {
        // Broadcom BCM4360: no driver in Arch's kernel.
        let m = M::new();
        m.real().pci("0000:03:00.0", "0280", "14e4:43a0", None);
        let r = wifi(&m.h);
        assert_eq!(r.status, Status::Warn);
        assert_eq!(
            r.summary,
            "the Wi-Fi card 0000:03:00.0 [14e4:43a0] has no driver: no Wi-Fi"
        );
        // Marvell, its firmware waiting for a network (ADR 0045).
        let m = M::new();
        m.real().pci("0000:03:00.0", "0280", "11ab:2b38", None);
        m.put(
            crate::hardware::RECORD.trim_start_matches('/'),
            r#"{"rows":[{"row":"marvell-wifi","status":"pending","later":true,"packages":["linux-firmware-marvell"],"nonfree":[]}]}"#,
        );
        assert!(
            wifi(&m.h)
                .hint
                .starts_with("its firmware waits for a network")
        );
        // A driver, but no interface: firmware.
        let m = M::new();
        m.real()
            .pci("0000:00:14.3", "0280", "8086:7af0", Some("iwlwifi"));
        let r = wifi(&m.h);
        assert!(
            r.summary
                .ends_with("no Wi-Fi came up: usually firmware it could not load"),
            "{r}"
        );
        // Switched off.
        let m = M::new();
        m.real()
            .pci("0000:00:14.3", "0280", "8086:7af0", Some("iwlwifi"));
        m.dir("sys/class/net/wlan0/wireless");
        m.put("sys/class/rfkill/rfkill1/type", "wlan\n");
        m.put("sys/class/rfkill/rfkill1/hard", "0\n");
        m.put("sys/class/rfkill/rfkill1/soft", "1\n");
        let r = wifi(&m.h);
        assert_eq!(r.summary, "Wi-Fi (wlan0) is turned off");
        assert!(r.hint.contains("rfkill unblock wifi"));
        m.put("sys/class/rfkill/rfkill1/hard", "1\n");
        assert!(wifi(&m.h).summary.contains("airplane mode"));
        // A wired-only desktop.
        let m = M::new();
        m.real()
            .pci("0000:02:00.0", "0200", "10ec:8168", Some("r8169"));
        assert_eq!(wifi(&m.h).status, Status::Pass);
    }

    #[test]
    fn a_wl_card_without_wifi_says_what_stands_between_it_and_wl() {
        // ADR 0068 decision 3: the BCM4360 the broadcom-wl row fired on, no
        // Wi-Fi up. Each stage says its own one thing, never the generic
        // "has no driver" of a card nothing plans for.
        const CARD: &str = "0000:03:00.0 [14e4:43a0]";
        const ONLINE: &str = "a network cable or a phone's internet shared over USB connects this computer meanwhile";
        let wl = |status: &str, later: bool| {
            format!(
                r#"{{"format":4,"rows":[{{"row":"broadcom-wl","status":"{status}","later":{later},"because":["pci {CARD}"],"packages":["broadcom-wl-dkms","dkms","linux-headers"],"nonfree":[],"dkms":["wl"]}}]}}"#
            )
        };
        let card = |drv: Option<&str>| {
            let m = M::new();
            m.real().pci("0000:03:00.0", "0280", "14e4:43a0", drv);
            m.put("proc/sys/kernel/osrelease", "7.3.6-arch1-1\n");
            m.put("usr/lib/modules/7.3.6-arch1-1/pkgbase", "linux\n");
            m
        };
        let record = crate::hardware::RECORD.trim_start_matches('/');

        // Its packages wait for a network.
        let m = card(None);
        m.put(record, &wl("pending", true));
        let r = wifi(&m.h);
        assert_eq!(r.status, Status::Warn, "{r}");
        assert_eq!(
            r.summary,
            format!(
                "the Broadcom Wi-Fi card {CARD} waits for its driver (wl), built on this computer once it is installed"
            )
        );
        assert_eq!(
            r.hint,
            "connect a network cable, or share a phone's internet over USB: it installs on its own (see hardware)"
        );
        // Not installed, and not waiting: the plan says why.
        m.put(record, &wl("pending", false));
        assert_eq!(
            wifi(&m.h).hint,
            format!("simurvan hardware plan says why it is not installed; {ONLINE}")
        );

        // Installed, but no headers for the running kernel: no module.
        let m = card(None);
        m.put(record, &wl("applied", false));
        m.pkg("broadcom-wl-dkms").pkg("dkms").pkg("linux-headers");
        let r = wifi(&m.h);
        assert_eq!(r.status, Status::Warn, "{r}");
        assert_eq!(
            r.summary,
            format!(
                "the Wi-Fi card {CARD} has no driver: the wl module is not built for linux 7.3.6-arch1-1: its headers (linux-headers) are not installed"
            )
        );
        assert_eq!(
            r.hint,
            format!(
                "sudo simurvan update --add linux-headers: DKMS builds wl for it in that update; {ONLINE}"
            )
        );

        // Built since this boot: a restart uses it.
        m.put(
            "usr/lib/modules/7.3.6-arch1-1/build/include/linux/version.h",
            "",
        );
        m.put("usr/lib/modules/7.3.6-arch1-1/updates/dkms/wl.ko.zst", "");
        m.put("proc/stat", "cpu  1 2 3\nbtime 1\n");
        let r = wifi(&m.h);
        assert_eq!(r.status, Status::Warn, "{r}");
        assert_eq!(
            r.summary,
            format!("the Wi-Fi card {CARD} has its driver (wl) built, but it is not in use yet")
        );
        assert_eq!(r.hint, "restart the computer to use it");
        // Built before this boot: the kernel had it and did not take the
        // card; its log says why.
        m.put("proc/stat", "cpu  1 2 3\nbtime 99999999999\n");
        let r = wifi(&m.h);
        assert_eq!(
            r.summary,
            format!(
                "the Wi-Fi card {CARD} has its driver (wl) built for this kernel, but the kernel did not take the card with it at boot"
            )
        );
        assert_eq!(
            r.hint,
            format!("{KERNEL_LOG} | grep -iw wl says why; {ONLINE}")
        );

        // wl drives the card: nothing of wl's to say; what came up (or not)
        // is the usual check's.
        let m = card(Some("wl"));
        m.put(record, &wl("applied", false));
        m.pkg("broadcom-wl-dkms").pkg("dkms").pkg("linux-headers");
        m.put(
            "usr/lib/modules/7.3.6-arch1-1/build/include/linux/version.h",
            "",
        );
        m.put("usr/lib/modules/7.3.6-arch1-1/updates/dkms/wl.ko.zst", "");
        assert!(
            wifi(&m.h).summary.ends_with(
                "has its driver (wl), but no Wi-Fi came up: usually firmware it could not load"
            ),
            "{}",
            wifi(&m.h)
        );
        m.dir("sys/class/net/wlan0/wireless");
        assert_eq!(wifi(&m.h).summary, "Wi-Fi ready (wlan0)");
    }

    #[test]
    fn alsa_card_names() {
        assert_eq!(
            sound_cards(
                " 0 [PCH            ]: HDA-Intel - HDA Intel PCH\n                      HDA Intel PCH at 0xa1210000\n 1 [NVidia         ]: HDA-Intel - HDA NVidia\n"
            ),
            ["HDA Intel PCH", "HDA NVidia"]
        );
        assert_eq!(sound_cards("--- no soundcards ---\n"), Vec::<String>::new());
    }
}
