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
//! on the live system of the same hardware), and from each display
//! device's `modalias` resolved through every installed kernel's
//! `modules.alias` less what modprobe.d blacklists, as udev would load
//! them ([`alias_modules`], ADR 0121): a boot with the display fallback
//! (`nomodeset`), or one whose GPU driver failed, binds none, and the
//! machine's own driver must still be its driver (audit SY-18):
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

/// Whether a `/sys/class/drm` entry is a card (`card0`), not one of its
/// connectors (`card0-HDMI-A-1`) or a render node (`renderD128`).
fn is_card(name: &str) -> bool {
    name.strip_prefix("card")
        .is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
}

/// The virtio devices under a PCI function (`virtioN`): a virtio GPU's
/// PCI function is bound by `virtio_pci`, and `virtio_gpu` drives the
/// virtio device under it. Its DRM card's device is the PCI function
/// itself (run 47133617356: card1's device is 0000:00:02.0, driver
/// virtio-pci), so only this names `virtio_gpu`.
fn virtio_devices(dev: &Path) -> Vec<std::path::PathBuf> {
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
        .map(|e| e.path())
        .collect()
}

/// The machine's display devices under `root`: its DRM cards' devices
/// (`sys/class/drm/cardN/device`) and its PCI display controllers
/// (`sys/bus/pci/devices`), each with the virtio devices under it.
fn display_devices(root: &Path) -> Vec<std::path::PathBuf> {
    let mut devs = Vec::new();
    if let Ok(cards) = std::fs::read_dir(root.join("sys/class/drm")) {
        devs.extend(
            cards
                .flatten()
                .filter(|e| is_card(&e.file_name().to_string_lossy()))
                .map(|e| e.path().join("device")),
        );
    }
    if let Ok(list) = std::fs::read_dir(root.join("sys/bus/pci/devices")) {
        devs.extend(list.flatten().map(|e| e.path()).filter(|dev| {
            is_display(&std::fs::read_to_string(dev.join("class")).unwrap_or_default())
        }));
    }
    let children: Vec<_> = devs.iter().flat_map(|d| virtio_devices(d)).collect();
    devs.extend(children);
    devs
}

/// The modules of this machine's display devices under `root`, by the
/// kernel's name (dashes as underscores), sorted: the drivers bound to
/// them now, and the drivers their `modalias` asks for ([`alias_modules`]),
/// so a boot that bound none (the display fallback's `nomodeset`, a GPU
/// driver that failed) still names the machine's own (ADR 0121). Empty
/// when sysfs cannot be read.
pub fn display_modules(root: &Path) -> BTreeSet<String> {
    let devs = display_devices(root);
    let mut found: BTreeSet<String> = devs.iter().filter_map(|d| bound_module(d)).collect();
    let aliases: Vec<String> = devs
        .iter()
        .filter_map(|d| std::fs::read_to_string(d.join("modalias")).ok())
        .map(|a| a.trim().to_owned())
        .filter(|a| !a.is_empty())
        .collect();
    found.extend(alias_modules(root, &aliases));
    found
}

/// The modules that udev would load for devices with the modaliases
/// `aliases` (`modprobe -R`): every module an `alias PATTERN MODULE` line
/// of an installed kernel's `usr/lib/modules/*/modules.alias` matches
/// (fnmatch(3) patterns, as kmod matches them), less the modules a
/// `blacklist` line of modprobe.d(5) names (`etc`, `run`, `usr/lib` and
/// `lib` `modprobe.d/*.conf`), which aliases never load. Every kernel's
/// list, not the running one's: the fallback is built for the installed
/// kernel, and an update may have removed the running one's modules.
pub fn alias_modules(root: &Path, aliases: &[String]) -> BTreeSet<String> {
    if aliases.is_empty() {
        return BTreeSet::new();
    }
    let mut found = BTreeSet::new();
    let Ok(kernels) = std::fs::read_dir(root.join("usr/lib/modules")) else {
        return found;
    };
    for k in kernels.flatten() {
        let Ok(text) = std::fs::read_to_string(k.path().join("modules.alias")) else {
            continue;
        };
        for l in text.lines() {
            let mut w = l.split_whitespace();
            let (Some("alias"), Some(pattern), Some(module), None) =
                (w.next(), w.next(), w.next(), w.next())
            else {
                continue;
            };
            if aliases
                .iter()
                .any(|a| fnmatch(pattern.as_bytes(), a.as_bytes()))
            {
                found.insert(crate::input::norm(module));
            }
        }
    }
    let blacklisted = blacklisted(root);
    found.retain(|m| !blacklisted.contains(m));
    found
}

/// The modules modprobe.d(5) blacklists under `root`, by the kernel's
/// name: the `blacklist` lines of every `*.conf` in `etc`, `run`,
/// `usr/lib` and `lib` `modprobe.d`, where a file name in an earlier
/// directory hides the same name in a later one (so `/etc` overrides a
/// package's file, and a link to `/dev/null` there disables it).
fn blacklisted(root: &Path) -> BTreeSet<String> {
    let mut files: std::collections::BTreeMap<std::ffi::OsString, std::path::PathBuf> =
        std::collections::BTreeMap::new();
    for dir in [
        "etc/modprobe.d",
        "run/modprobe.d",
        "usr/lib/modprobe.d",
        "lib/modprobe.d",
    ] {
        let Ok(list) = std::fs::read_dir(root.join(dir)) else {
            continue;
        };
        for e in list.flatten() {
            let path = e.path();
            if path.extension().is_some_and(|x| x == "conf") {
                files.entry(e.file_name()).or_insert(path);
            }
        }
    }
    files
        .values()
        .filter_map(|p| std::fs::read_to_string(p).ok())
        .flat_map(|t| {
            t.lines()
                .filter_map(|l| {
                    let mut w = l.split_whitespace();
                    (w.next() == Some("blacklist"))
                        .then(|| w.next().map(crate::input::norm))
                        .flatten()
                })
                .collect::<Vec<_>>()
        })
        .collect()
}

/// fnmatch(3) without flags, as kmod matches an alias pattern: `*` any
/// run, `?` one byte, `[...]` a set (ranges, `!` or `^` to negate, a `]`
/// first is in the set), `\` takes the next byte as itself, any other
/// byte is itself. A failed match goes back only to the last `*`, so a
/// pattern with many (`pci:v*d*sv*sd*bc*sc*i*`) costs at most its length
/// times the text's, never one try per way to split the text.
fn fnmatch(pattern: &[u8], text: &[u8]) -> bool {
    let (mut p, mut t) = (0, 0);
    // Where the last `*` was, and the text position it matched up to.
    let mut star: Option<(usize, usize)> = None;
    while t < text.len() {
        if pattern.get(p) == Some(&b'*') {
            p += 1;
            star = Some((p, t));
            continue;
        }
        if let Some(len) = one(&pattern[p..], text[t]) {
            p += len;
            t += 1;
            continue;
        }
        let Some((sp, st)) = star else {
            return false;
        };
        // The last `*` takes one more byte, and the rest is tried again.
        p = sp;
        t = st + 1;
        star = Some((sp, t));
    }
    pattern[p..].iter().all(|&b| b == b'*')
}

/// Whether the first element of `pattern` (not `*`) matches the byte `c`:
/// the element's length when it does.
fn one(pattern: &[u8], c: u8) -> Option<usize> {
    match *pattern.first()? {
        b'?' => Some(1),
        b'\\' => match pattern.get(1) {
            Some(&e) => (e == c).then_some(2),
            None => (c == b'\\').then_some(1),
        },
        b'[' => {
            let rest = &pattern[1..];
            let (negate, set) = match rest.first() {
                Some(b'!' | b'^') => (true, &rest[1..]),
                _ => (false, rest),
            };
            // A `]` right after `[` (or `[!`) is in the set; none closing
            // it makes the `[` itself.
            let Some(end) = set.iter().skip(1).position(|&b| b == b']').map(|i| i + 1) else {
                return (c == b'[').then_some(1);
            };
            let body = &set[..end];
            let mut hit = false;
            let mut i = 0;
            while i < body.len() {
                if i + 2 < body.len() && body[i + 1] == b'-' {
                    hit |= (body[i]..=body[i + 2]).contains(&c);
                    i += 3;
                } else {
                    hit |= body[i] == c;
                    i += 1;
                }
            }
            (hit != negate).then_some(pattern.len() - set.len() + end + 1)
        }
        b => (b == c).then_some(1),
    }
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

    /// Audit SY-18, ADR 0121: with the display fallback (`nomodeset`), or
    /// a GPU driver that failed this boot, no driver is bound, and the
    /// machine's own counted as another GPU's: the next update rebuilt
    /// the fallback image without it. Its modalias still names it, as
    /// udev would load it; a blacklisted module is not counted.
    #[test]
    fn a_gpu_no_driver_took_this_boot_is_named_by_its_modalias() {
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "temp dir");
        let Ok(t) = t else { return };
        let r = t.path();
        assert!(device(r, "0000:00:02.0", "0x030000", None).is_some());
        assert!(device(r, "0000:01:00.0", "0x030200", None).is_some());
        let pci = r.join("sys/devices/pci0000:00");
        let intel = "pci:v00008086d00009A49sv00001028sd00000A1Fbc03sc00i00";
        let nvidia = "pci:v000010DEd00002520sv00001028sd00000A1Fbc03sc02i00";
        assert!(std::fs::write(pci.join("0000:00:02.0/modalias"), format!("{intel}\n")).is_ok());
        assert!(std::fs::write(pci.join("0000:01:00.0/modalias"), format!("{nvidia}\n")).is_ok());
        assert_eq!(
            display_modules(r),
            BTreeSet::new(),
            "no modules.alias: nothing to resolve"
        );
        let k = r.join("usr/lib/modules/6.18.0-arch1-1");
        assert!(std::fs::create_dir_all(&k).is_ok());
        assert!(
            std::fs::write(
                k.join("modules.alias"),
                "# Aliases extracted from modules themselves.\n\
                 alias pci:v00008086d00009A49sv*sd*bc03sc*i* i915\n\
                 alias pci:v00008086d00009A40sv*sd*bc03sc*i* i915\n\
                 alias pci:v000010DEd*sv*sd*bc03sc*i* nouveau\n\
                 alias pci:v000010DEd*sv*sd*bc03sc0[02]i00* nvidia\n\
                 alias pci:v00001002d*sv*sd*bc03sc*i* amdgpu\n\
                 alias usb:v*p*d*dc*dsc*dp*ic*isc*ip*in* usbcore\n"
            )
            .is_ok()
        );
        let got: Vec<String> = display_modules(r).into_iter().collect();
        assert_eq!(got, ["i915", "nouveau", "nvidia"]);
        // nvidia-utils blacklists nouveau: udev never loads it.
        let d = r.join("usr/lib/modprobe.d");
        assert!(std::fs::create_dir_all(&d).is_ok());
        assert!(std::fs::write(d.join("nvidia-utils.conf"), "blacklist nouveau\n").is_ok());
        let present = display_modules(r);
        let got: Vec<&str> = present.iter().map(String::as_str).collect();
        assert_eq!(got, ["i915", "nvidia"]);
        // The fallback fact no longer takes the machine's own i915 for
        // another GPU's.
        let listing = "usr/lib/modules/6.18.0-arch1-1/kernel/drivers/gpu/drm/i915/i915.ko.zst\n";
        assert_eq!(foreign_drivers(listing, &present), Vec::<&str>::new());
    }

    #[test]
    fn alias_patterns_match_as_fnmatch_does() {
        for (p, t, want) in [
            ("pci:v00008086d*sv*", "pci:v00008086d00009A49sv0000", true),
            ("pci:v00008086d*sv*", "pci:v00001002d00009A49sv0000", false),
            ("a?c", "abc", true),
            ("a?c", "ac", false),
            ("sc0[02]i", "sc02i", true),
            ("sc0[02]i", "sc01i", false),
            ("sc0[!02]i", "sc01i", true),
            ("x[0-9A-F]y", "xBy", true),
            ("x[0-9A-F]y", "xby", false),
            ("x[]]y", "x]y", true),
            ("x[y", "x[y", true),
            ("*", "", true),
            ("", "a", false),
            ("a*", "a", true),
            ("*b", "ab", true),
            ("*b", "ba", false),
            ("a\\*b", "a*b", true),
            ("a\\*b", "axb", false),
            ("x[!]]y", "xay", true),
            ("x[!]]y", "x]y", false),
        ] {
            assert_eq!(fnmatch(p.as_bytes(), t.as_bytes()), want, "{p} {t}");
        }
        // A generic class alias against a long modalias that fails at its
        // end: one pass per `*`, not one try per way to split the text.
        let generic = b"pci:v*d*sv*sd*bc*sc*i*x*y*z*q";
        let alias = b"pci:v000010DEd00002520sv00001028sd00000A1Fbc03sc02i00";
        let began = std::time::Instant::now();
        assert!(!fnmatch(generic, alias));
        assert!(began.elapsed() < std::time::Duration::from_secs(1));
    }

    /// modprobe.d(5): a file in `/etc` hides the package's file of the
    /// same name, so an admin who masks a blacklist (`/dev/null`) gets the
    /// module back as udev would.
    #[test]
    fn an_etc_file_hides_the_packages_blacklist_of_the_same_name() {
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "temp dir");
        let Ok(t) = t else { return };
        let r = t.path();
        for d in ["usr/lib/modprobe.d", "etc/modprobe.d"] {
            assert!(std::fs::create_dir_all(r.join(d)).is_ok());
        }
        let pkg = r.join("usr/lib/modprobe.d/nvidia-utils.conf");
        assert!(std::fs::write(&pkg, "blacklist nouveau\n").is_ok());
        assert!(std::fs::write(r.join("usr/lib/modprobe.d/x.conf"), "blacklist radeon\n").is_ok());
        let got: Vec<String> = blacklisted(r).into_iter().collect();
        assert_eq!(got, ["nouveau", "radeon"]);
        assert!(std::fs::write(r.join("etc/modprobe.d/nvidia-utils.conf"), "").is_ok());
        let got: Vec<String> = blacklisted(r).into_iter().collect();
        assert_eq!(got, ["radeon"]);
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
