//! This machine's GPUs, for the fallback initramfs (ADR 0035).
//!
//! The fallback image is built without mkinitcpio's `autodetect`, so its
//! `kms` hook would add every DRM driver of the kernel and, through each
//! driver's `firmware` list, every GPU's firmware: most of the image, and
//! a block too large for some firmware to hand the boot loader. Simurvan's
//! fallback adds instead the drivers of the display devices this machine
//! has ([`display_modules`], through the `simurvan-kms` hook), so it still
//! reaches the disk and types on any machine (every storage and input
//! driver stays) while carrying firmware only for GPUs that are here.
//!
//! The modules come from sysfs, as bound now (the drivers this machine
//! really uses: Simurvan's own builds run on this machine, the installer's
//! on the live system of the same hardware):
//!
//! - every PCI device of class `0x03` (VGA, XGA, 3D or other display
//!   controller): its driver, and the drivers of the virtio devices under
//!   it. A virtio GPU's PCI function is bound by the bus driver
//!   `virtio_pci`; `virtio_gpu` drives the virtio device under it.
//! - every DRM card (`/sys/class/drm/cardN`): the driver of its device,
//!   for a GPU that is not a PCI display controller (a USB display, a
//!   platform GPU on an ARM machine). For a PCI GPU it is the same PCI
//!   function, so nothing new.
//!
//! A driver built into the kernel has no module and needs nothing (the
//! firmware framebuffer's simpledrm is one); a device no driver took has
//! nothing to add, and the boot screen still draws on the firmware's
//! framebuffer through the built-in simpledrm.

use std::collections::BTreeSet;
use std::path::Path;

/// The PCI class of display controllers (`class` in sysfs, the top byte).
const DISPLAY_CLASS: u32 = 0x03;

/// GPU drivers whose firmware is what makes an unfiltered fallback large.
/// The fallback fact ([`crate::state`]) reports a fallback image that holds
/// one of these for a GPU this machine does not have.
pub const FIRMWARE_DRIVERS: [&str; 5] = ["amdgpu", "i915", "nouveau", "radeon", "xe"];

/// Whether a sysfs `class` value (`0x030000`) is a display controller.
fn is_display(class: &str) -> bool {
    class
        .trim()
        .strip_prefix("0x")
        .and_then(|h| u32::from_str_radix(h, 16).ok())
        .is_some_and(|c| c >> 16 == DISPLAY_CLASS)
}

/// The module of the driver bound to the device at `dev`, by the kernel's
/// name; `None` when no driver took it or the driver is built in.
fn bound_module(dev: &Path) -> Option<String> {
    let link = std::fs::read_link(dev.join("driver/module")).ok()?;
    Some(crate::input::norm(&link.file_name()?.to_string_lossy()))
}

/// The modules of the virtio devices under a PCI function (`virtioN`): a
/// virtio GPU's PCI function is bound by `virtio_pci`, and `virtio_gpu`
/// drives the virtio device under it. Its DRM card's device is the PCI
/// function itself (run 47133617356: card1's device is 0000:00:02.0,
/// driver virtio-pci), so only this names `virtio_gpu`.
fn virtio_children(dev: &Path) -> Vec<String> {
    let Ok(list) = std::fs::read_dir(dev) else {
        return Vec::new();
    };
    list.flatten()
        .filter(|e| {
            e.file_name()
                .to_string_lossy()
                .strip_prefix("virtio")
                .is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
        })
        .filter_map(|e| bound_module(&e.path()))
        .collect()
}

/// Whether a `/sys/class/drm` entry is a card (`card0`), not one of its
/// connectors (`card0-HDMI-A-1`) or a render node (`renderD128`).
fn is_card(name: &str) -> bool {
    name.strip_prefix("card")
        .is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
}

/// The modules of the drivers bound to the display devices of the machine
/// under `root`: those of its DRM cards' devices (`sys/class/drm/cardN/
/// device`) and of its PCI display controllers (`sys/bus/pci/devices`), by
/// the kernel's name (dashes as underscores), sorted. Empty when sysfs
/// cannot be read.
pub fn display_modules(root: &Path) -> BTreeSet<String> {
    let mut found = BTreeSet::new();
    if let Ok(cards) = std::fs::read_dir(root.join("sys/class/drm")) {
        found.extend(
            cards
                .flatten()
                .filter(|e| is_card(&e.file_name().to_string_lossy()))
                .flat_map(|e| {
                    let dev = e.path().join("device");
                    bound_module(&dev).into_iter().chain(virtio_children(&dev))
                }),
        );
    }
    if let Ok(list) = std::fs::read_dir(root.join("sys/bus/pci/devices")) {
        found.extend(
            list.flatten()
                .map(|e| e.path())
                .filter(|dev| {
                    is_display(&std::fs::read_to_string(dev.join("class")).unwrap_or_default())
                })
                .flat_map(|dev| bound_module(&dev).into_iter().chain(virtio_children(&dev))),
        );
    }
    found
}

/// The GPU drivers among [`FIRMWARE_DRIVERS`] that an initramfs listing
/// (`lsinitcpio -l`) holds although `present` (this machine's display
/// modules) does not name them: firmware for GPUs that are not here.
pub fn foreign_drivers(listing: &str, present: &BTreeSet<String>) -> Vec<&'static str> {
    FIRMWARE_DRIVERS
        .iter()
        .copied()
        .filter(|d| !present.contains(*d))
        .filter(|d| {
            listing.lines().any(|l| {
                l.contains("/kernel/drivers/gpu/drm/")
                    && l.rsplit('/')
                        .next()
                        .and_then(|f| f.split_once(".ko"))
                        .is_some_and(|(stem, _)| crate::input::norm(stem) == *d)
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    /// A PCI device in a fake sysfs: its class and, when bound, its driver
    /// (`builtin` for a driver with no module).
    fn device(root: &Path, slot: &str, class: &str, driver: Option<&str>) -> Option<()> {
        let devices = root.join("sys/devices/pci0000:00");
        let dev = devices.join(slot);
        std::fs::create_dir_all(&dev).ok()?;
        std::fs::write(dev.join("class"), format!("{class}\n")).ok()?;
        if let Some(d) = driver {
            let drv = root.join("sys/bus/pci/drivers").join(d);
            std::fs::create_dir_all(&drv).ok()?;
            if d != "builtin" {
                let module = root.join("sys/module").join(d);
                std::fs::create_dir_all(&module).ok()?;
                symlink(&module, drv.join("module")).ok()?;
            }
            symlink(&drv, dev.join("driver")).ok()?;
        }
        let bus = root.join("sys/bus/pci/devices");
        std::fs::create_dir_all(&bus).ok()?;
        symlink(&dev, bus.join(slot)).ok()
    }

    #[test]
    fn only_bound_display_devices_count() {
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "temp dir");
        let Ok(t) = t else { return };
        let r = t.path();
        for (slot, class, driver) in [
            // An AMD GPU and its HDMI audio function.
            ("0000:03:00.0", "0x030000", Some("amdgpu")),
            ("0000:03:00.1", "0x040300", Some("snd_hda_intel")),
            // A hybrid laptop's second GPU, a 3D controller.
            ("0000:01:00.0", "0x030200", Some("nouveau")),
            // A display device no driver took, and one built in.
            ("0000:04:00.0", "0x038000", None),
            ("0000:05:00.0", "0x030000", Some("builtin")),
            // A network card and an NVMe disk: not displays.
            ("0000:02:00.0", "0x020000", Some("r8169")),
            ("0000:06:00.0", "0x010802", Some("nvme")),
        ] {
            assert!(device(r, slot, class, driver).is_some(), "{slot}");
        }
        let got: Vec<String> = display_modules(r).into_iter().collect();
        assert_eq!(got, vec!["amdgpu".to_owned(), "nouveau".to_owned()]);
    }

    /// The running kernel's module index: `aliases` as modules.alias has
    /// them (`alias PATTERN MODULE`), `paths` as modules.dep names files.
    fn module_index(root: &Path, release: &str, aliases: &str, paths: &[&str]) -> Option<()> {
        let dir = root.join("usr/lib/modules").join(release);
        std::fs::create_dir_all(&dir).ok()?;
        std::fs::write(dir.join("modules.alias"), aliases).ok()?;
        let dep: String = paths.iter().map(|p| format!("{p}:\n")).collect();
        std::fs::write(dir.join("modules.dep"), dep).ok()?;
        let proc = root.join("proc/sys/kernel");
        std::fs::create_dir_all(&proc).ok()?;
        std::fs::write(proc.join("osrelease"), format!("{release}\n")).ok()
    }

    #[test]
    fn a_gpu_no_driver_took_this_boot_keeps_the_drivers_made_for_it() {
        // audit SY-18: booted with nomodeset (the display fallback), or after
        // its driver failed, the Intel GPU is bound to nothing; its own
        // i915 then counted as another GPU's and the fallback image was
        // built again without it. The kernel's own index says which DRM
        // drivers are made for the device.
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "temp dir");
        let Ok(t) = t else { return };
        let r = t.path();
        assert!(device(r, "0000:00:02.0", "0x030000", None).is_some());
        let dev = r.join("sys/devices/pci0000:00/0000:00:02.0");
        let modalias = "pci:v00008086d00009A49sv00001028sd00000A38bc03sc00i00\n";
        assert!(std::fs::write(dev.join("modalias"), modalias).is_ok());
        assert!(
            module_index(
                r,
                "7.3.6-arch1-1",
                "\
# Aliases extracted from modules themselves.
alias pci:v00008086d00009A49sv*sd*bc03sc*i* i915
alias pci:v00008086d0000A7A0sv*sd*bc03sc*i* xe
alias pci:v00001002d*sv*sd*bc03sc*i* amdgpu
alias pci:v00008086d*sv*sd*bc*sc*i* intel_vsec
alias pci:v*d*sv*sd*bc03sc00i00* nvidia
",
                &[
                    "kernel/drivers/gpu/drm/i915/i915.ko.zst",
                    "kernel/drivers/gpu/drm/xe/xe.ko.zst",
                    "kernel/drivers/gpu/drm/amd/amdgpu/amdgpu.ko.zst",
                    "kernel/drivers/platform/x86/intel/vsec.ko.zst",
                    "extramodules/nvidia.ko.zst",
                ],
            )
            .is_some()
        );
        let got: Vec<String> = display_modules(r).into_iter().collect();
        assert_eq!(got, vec!["i915".to_owned()]);
        // A device its driver took is named by that driver only.
        let t2 = tempfile::tempdir();
        assert!(t2.is_ok(), "temp dir");
        let Ok(t2) = t2 else { return };
        let r2 = t2.path();
        assert!(device(r2, "0000:00:02.0", "0x030000", Some("i915")).is_some());
        let dev = r2.join("sys/devices/pci0000:00/0000:00:02.0");
        assert!(std::fs::write(dev.join("modalias"), modalias).is_ok());
        assert!(
            module_index(
                r2,
                "7.3.6-arch1-1",
                "alias pci:v00008086d00009A49sv*sd*bc03sc*i* xe\n",
                &["kernel/drivers/gpu/drm/xe/xe.ko.zst"],
            )
            .is_some()
        );
        let got: Vec<String> = display_modules(r2).into_iter().collect();
        assert_eq!(got, vec!["i915".to_owned()]);
    }

    #[test]
    fn a_dashed_module_is_named_as_the_kernel_names_it() {
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "temp dir");
        let Ok(t) = t else { return };
        assert!(device(t.path(), "0000:00:02.0", "0x030000", Some("virtio-gpu")).is_some());
        let got: Vec<String> = display_modules(t.path()).into_iter().collect();
        assert_eq!(got, vec!["virtio_gpu".to_owned()]);
    }

    /// A DRM card in a fake sysfs, on a device bound to `driver` (`builtin`
    /// for one with no module) on bus `bus`, with its connector beside it.
    fn drm_card(root: &Path, card: &str, devpath: &str, bus: &str, driver: &str) -> Option<()> {
        let dev = root.join("sys/devices").join(devpath);
        let node = dev.join("drm").join(card);
        std::fs::create_dir_all(&node).ok()?;
        symlink(&dev, node.join("device")).ok()?;
        let drv = root.join("sys/bus").join(bus).join("drivers").join(driver);
        std::fs::create_dir_all(&drv).ok()?;
        if driver != "builtin" {
            let module = root.join("sys/module").join(driver);
            std::fs::create_dir_all(&module).ok()?;
            symlink(&module, drv.join("module")).ok()?;
        }
        symlink(&drv, dev.join("driver")).ok()?;
        let class = root.join("sys/class/drm");
        std::fs::create_dir_all(&class).ok()?;
        symlink(&node, class.join(card)).ok()?;
        let conn = dev.join("drm").join(format!("{card}-Virtual-1"));
        std::fs::create_dir_all(&conn).ok()?;
        symlink(&conn, class.join(format!("{card}-Virtual-1"))).ok()
    }

    /// A virtio device `name` under the PCI function `slot`, bound to
    /// `driver` (a module).
    fn virtio_child(root: &Path, slot: &str, name: &str, driver: &str) -> Option<()> {
        let dev = root.join("sys/devices/pci0000:00").join(slot).join(name);
        std::fs::create_dir_all(&dev).ok()?;
        let drv = root.join("sys/bus/virtio/drivers").join(driver);
        std::fs::create_dir_all(&drv).ok()?;
        let module = root.join("sys/module").join(driver);
        std::fs::create_dir_all(&module).ok()?;
        symlink(&module, drv.join("module")).ok()?;
        symlink(&drv, dev.join("driver")).ok()
    }

    #[test]
    fn a_virtio_gpu_is_named_by_the_driver_of_its_virtio_device() {
        // QEMU's virtio-vga as run 47133617356 saw it: the PCI function
        // (class 0x030000) is bound by virtio-pci and is the DRM card's
        // device too; virtio_gpu drives the virtio device under it. The
        // fallback needs both.
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "temp dir");
        let Ok(t) = t else { return };
        let r = t.path();
        assert!(device(r, "0000:00:02.0", "0x030000", Some("virtio-pci")).is_some());
        assert!(virtio_child(r, "0000:00:02.0", "virtio1", "virtio_gpu").is_some());
        let pci = r.join("sys/devices/pci0000:00/0000:00:02.0");
        let card = pci.join("drm/card1");
        assert!(std::fs::create_dir_all(&card).is_ok());
        assert!(symlink(&pci, card.join("device")).is_ok());
        assert!(std::fs::create_dir_all(r.join("sys/class/drm")).is_ok());
        assert!(symlink(&card, r.join("sys/class/drm/card1")).is_ok());
        // Not a virtio device: a name that only starts like one.
        assert!(std::fs::create_dir_all(pci.join("virtio_extra")).is_ok());
        // The firmware framebuffer's card: simpledrm is built in.
        assert!(
            drm_card(
                r,
                "card0",
                "platform/simple-framebuffer.0",
                "platform",
                "builtin"
            )
            .is_some()
        );
        let got: Vec<String> = display_modules(r).into_iter().collect();
        assert_eq!(got, vec!["virtio_gpu".to_owned(), "virtio_pci".to_owned()]);
    }

    #[test]
    fn a_gpu_with_no_pci_display_class_is_found_by_its_card() {
        // A USB display adapter: no PCI device of class 0x03 at all.
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "temp dir");
        let Ok(t) = t else { return };
        assert!(
            drm_card(
                t.path(),
                "card0",
                "pci0000:00/usb1/1-1/1-1:1.0",
                "usb",
                "udl"
            )
            .is_some()
        );
        let got: Vec<String> = display_modules(t.path()).into_iter().collect();
        assert_eq!(got, vec!["udl".to_owned()]);
    }

    #[test]
    fn only_cards_count_not_connectors_or_render_nodes() {
        assert!(is_card("card0"));
        assert!(is_card("card12"));
        assert!(!is_card("card0-Virtual-1"));
        assert!(!is_card("card"));
        assert!(!is_card("renderD128"));
    }

    #[test]
    fn no_sysfs_means_no_modules() {
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "temp dir");
        let Ok(t) = t else { return };
        assert_eq!(display_modules(t.path()), BTreeSet::new());
    }

    #[test]
    fn classes_are_read_as_numbers() {
        assert!(is_display("0x030000\n"));
        assert!(is_display("0x030200"));
        assert!(is_display("0x038000"));
        assert!(!is_display("0x040300"));
        assert!(!is_display("0x003000"));
        assert!(!is_display("030000"));
        assert!(!is_display(""));
    }

    #[test]
    fn a_fallback_with_other_gpus_drivers_is_found() {
        let listing = "\
usr/lib/modules/7.3.6-arch1-1/kernel/drivers/gpu/drm/amd/amdgpu/amdgpu.ko.zst
usr/lib/modules/7.3.6-arch1-1/kernel/drivers/gpu/drm/i915/i915.ko.zst
usr/lib/modules/7.3.6-arch1-1/kernel/drivers/gpu/drm/ttm/ttm.ko.zst
usr/lib/modules/7.3.6-arch1-1/kernel/drivers/gpu/drm/tiny/bochs.ko.zst
usr/lib/firmware/amdgpu/navi10_me.bin.zst
usr/lib/modules/7.3.6-arch1-1/kernel/drivers/net/xen-netfront.ko.zst
";
        let amd: BTreeSet<String> = ["amdgpu".to_owned()].into();
        assert_eq!(foreign_drivers(listing, &amd), vec!["i915"]);
        let vm: BTreeSet<String> = ["bochs".to_owned()].into();
        assert_eq!(foreign_drivers(listing, &vm), vec!["amdgpu", "i915"]);
        let filtered = "usr/lib/modules/7.3.6-arch1-1/kernel/drivers/gpu/drm/tiny/bochs.ko.zst\n";
        assert_eq!(foreign_drivers(filtered, &vm), Vec::<&str>::new());
        // A file that only starts like a driver's name is not that driver.
        let lookalike = "usr/lib/modules/k/kernel/drivers/gpu/drm/xe/xe_helper.ko.zst\n";
        assert_eq!(foreign_drivers(lookalike, &vm), Vec::<&str>::new());
    }
}
