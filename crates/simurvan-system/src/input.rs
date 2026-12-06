//! The keyboard before the disk is unlocked (ADR 0033): the kernel modules
//! every keyboard of this machine needs, read from sysfs, so the initramfs
//! has them even when mkinitcpio's `keyboard` hook would not (a keyboard
//! behind a platform bus, I2C, SPI or virtio).
//!
//! A keyboard is an input device that has letter keys. Its modules are the
//! drivers' modules of the device and of every device above it, up to the
//! root of `/sys/devices`. A driver built into the kernel has no module and
//! needs nothing. A keyboard that cannot work before the disk is unlocked
//! anyway (Bluetooth, or a virtual device made by a program) is left out.

use std::collections::BTreeSet;
use std::path::Path;

/// The drop-in the installer writes; mkinitcpio reads it after its own.
pub const CONF: &str = "/etc/mkinitcpio.conf.d/simurvan-input.conf";

/// `KEY_Q`..`KEY_P`, `KEY_A`..`KEY_L`, `KEY_Z`..`KEY_M` (linux/input-event-codes.h).
const LETTERS: [std::ops::RangeInclusive<u32>; 3] = [16..=25, 30..=38, 44..=50];

/// Whether an input device's `capabilities/key` bitmap has every letter.
/// The bitmap is hex words, most significant first, each as wide as the
/// kernel's `long` (64 bits here; the width is the same for every word).
pub fn has_letters(bitmap: &str) -> bool {
    let words: Vec<u64> = bitmap
        .split_whitespace()
        .rev()
        .map(|w| u64::from_str_radix(w, 16))
        .collect::<Result<_, _>>()
        .unwrap_or_default();
    let bit = |code: u32| {
        let (word, shift) = ((code / 64) as usize, code % 64);
        words.get(word).is_some_and(|w| w >> shift & 1 == 1)
    };
    LETTERS.iter().all(|r| r.clone().all(bit))
}

/// A module name as the kernel keeps it (`/sys/module`): dashes become
/// underscores, the way `modprobe` treats them.
pub fn norm(name: &str) -> String {
    name.replace('-', "_")
}

/// The module of the driver bound to the sysfs device `dev`, if any.
fn driver_module(dev: &Path) -> Option<String> {
    let link = std::fs::read_link(dev.join("driver/module")).ok()?;
    Some(norm(&link.file_name()?.to_string_lossy()))
}

/// The name of the subsystem `dev` belongs to (`usb`, `bluetooth`, ...).
fn subsystem(dev: &Path) -> Option<String> {
    let link = std::fs::read_link(dev.join("subsystem")).ok()?;
    Some(link.file_name()?.to_string_lossy().into_owned())
}

/// The modules one keyboard needs: its device and every one above it in
/// `devices` (the real `/sys/devices` under the machine's root). `None` for
/// a keyboard the initramfs cannot use (Bluetooth, virtual).
fn chain(devices: &Path, dev: &Path) -> Option<BTreeSet<String>> {
    if !dev.starts_with(devices) || dev.starts_with(devices.join("virtual")) {
        return None;
    }
    let mut mods = BTreeSet::new();
    let mut at = Some(dev);
    while let Some(d) = at.filter(|d| *d != devices) {
        if subsystem(d).as_deref() == Some("bluetooth") {
            return None;
        }
        mods.extend(driver_module(d));
        at = d.parent();
    }
    Some(mods)
}

/// Every module the keyboards of the machine under `root` need, sorted.
pub fn keyboard_modules(root: &Path) -> BTreeSet<String> {
    let class = root.join("sys/class/input");
    let Ok(devices) = std::fs::canonicalize(root.join("sys/devices")) else {
        return BTreeSet::new();
    };
    let Ok(list) = std::fs::read_dir(&class) else {
        return BTreeSet::new();
    };
    let mut mods = BTreeSet::new();
    for e in list.flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        // inputN only; eventN and mouseN are its children.
        if !name.starts_with("input") {
            continue;
        }
        let Ok(dev) = std::fs::canonicalize(e.path()) else {
            continue;
        };
        let keys = std::fs::read_to_string(dev.join("capabilities/key")).unwrap_or_default();
        if !has_letters(&keys) {
            continue;
        }
        if let Some(m) = chain(&devices, &dev) {
            mods.extend(m);
        }
    }
    mods
}

/// The drop-in for `mods`: each optional (`?`), so a module a later kernel
/// renamed or dropped never stops mkinitcpio.
pub fn conf(mods: &BTreeSet<String>) -> String {
    let list: Vec<&str> = mods
        .iter()
        .map(String::as_str)
        .filter(|m| !m.is_empty() && m.chars().all(|c| c.is_ascii_alphanumeric() || c == '_'))
        .collect();
    format!(
        "# Written by simurvan-installer (ADR 0033): the modules of this machine's\n\
         # keyboards, so the passphrase can be typed before the disk is unlocked.\n\
         # Each is added when the kernel being built has it (built in or as a\n\
         # module), so a later kernel that renamed or dropped one still builds.\n\
         # Not `name?`: mkinitcpio's systemd hook copies MODULES as it is into the\n\
         # image's modules-load.d, where `name?` names no module.\n\
         for _simurvan_kbd in {}; do\n\
         \x20   modinfo -k \"${{KERNELVERSION:-$(uname -r)}}\" -- \"$_simurvan_kbd\" >/dev/null 2>&1 && MODULES+=(\"$_simurvan_kbd\")\n\
         done\n\
         unset _simurvan_kbd\n",
        list.join(" ")
    )
}

/// The modules of `mods` that a kernel's `modules.dep` and
/// `modules.builtin` (the texts of those files) do not have.
pub fn not_in_kernel(mods: &BTreeSet<String>, dep: &str, builtin: &str) -> Vec<String> {
    let known: BTreeSet<String> = dep
        .lines()
        .filter_map(|l| l.split(':').next())
        .chain(builtin.lines())
        .filter_map(module_of_path)
        .collect();
    mods.iter()
        .filter(|m| !known.contains(*m))
        .cloned()
        .collect()
}

/// `kernel/drivers/hid/hid-generic.ko.zst` -> `hid_generic`.
fn module_of_path(path: &str) -> Option<String> {
    let file = path.trim().rsplit('/').next()?;
    let (stem, rest) = file.split_once(".ko")?;
    // `name.ko`, or compressed: `name.ko.zst`, `.ko.xz`, `.ko.gz`.
    (!stem.is_empty() && (rest.is_empty() || rest.starts_with('.'))).then(|| norm(stem))
}

/// The modules of `mods` an initramfs lacks, from `lsinitcpio -l`'s list.
/// A module built into the kernel (`builtin`, the text of its
/// `modules.builtin`) is never a file in the image and is never missing.
pub fn not_in_image(mods: &BTreeSet<String>, listing: &str, builtin: &str) -> Vec<String> {
    let present: BTreeSet<String> = listing
        .lines()
        .chain(builtin.lines())
        .filter_map(module_of_path)
        .collect();
    mods.iter()
        .filter(|m| !present.contains(*m))
        .cloned()
        .collect()
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;

    #[test]
    fn only_module_files_name_modules() {
        let found: Vec<Option<String>> = [
            "usr/lib/modules/6.17.9-arch1-1/kernel/drivers/hid/hid-generic.ko.zst",
            "kernel/drivers/input/serio/i8042.ko",
            "usr/lib/modules/6.17.9-arch1-1/kernel/",
            "usr/lib/modules/6.17.9-arch1-1/modules.dep",
            "usr/share/doc/notes.kobj",
            ".ko",
        ]
        .iter()
        .map(|p| module_of_path(p))
        .collect();
        assert_eq!(
            found,
            vec![
                Some("hid_generic".into()),
                Some("i8042".into()),
                None,
                None,
                None,
                None
            ]
        );
    }
    use std::os::unix::fs::symlink;
    use std::path::PathBuf;

    /// A letter-keyboard bitmap as the kernel prints it (AT keyboard).
    const KEYBOARD: &str = "402000000 3803078f800d001 feffffdfffefffff fffffffffffffffe";
    /// The power button: `KEY_POWER` only.
    const POWER: &str = "10000000000000 0";

    struct Sys {
        root: PathBuf,
    }

    impl Sys {
        fn new(root: &Path) -> Self {
            assert!(std::fs::create_dir_all(root.join("sys/class/input")).is_ok());
            assert!(std::fs::create_dir_all(root.join("sys/module")).is_ok());
            Self {
                root: root.to_owned(),
            }
        }
        /// A device at `rel` under sys/devices, bound to `module`'s driver.
        fn device(&self, rel: &str, subsys: &str, module: Option<&str>) {
            let dev = self.root.join("sys/devices").join(rel);
            assert!(std::fs::create_dir_all(&dev).is_ok());
            let bus = self.root.join("sys/bus").join(subsys);
            assert!(std::fs::create_dir_all(&bus).is_ok());
            assert!(symlink(&bus, dev.join("subsystem")).is_ok());
            if let Some(name) = module {
                let drv = self
                    .root
                    .join("sys/bus")
                    .join(subsys)
                    .join("drivers")
                    .join(name);
                assert!(std::fs::create_dir_all(&drv).is_ok());
                let modp = self.root.join("sys/module").join(norm(name));
                assert!(std::fs::create_dir_all(&modp).is_ok());
                if !drv.join("module").exists() {
                    assert!(symlink(&modp, drv.join("module")).is_ok());
                }
                assert!(symlink(&drv, dev.join("driver")).is_ok());
            }
        }
        /// An input device `inputN` under `parent` with `keys`.
        fn input(&self, parent: &str, n: u32, keys: &str) {
            let rel = format!("{parent}/input/input{n}");
            self.device(&rel, "input", None);
            let dev = self.root.join("sys/devices").join(&rel);
            assert!(std::fs::create_dir_all(dev.join("capabilities")).is_ok());
            assert!(std::fs::write(dev.join("capabilities/key"), format!("{keys}\n")).is_ok());
            let class = self.root.join(format!("sys/class/input/input{n}"));
            assert!(symlink(&dev, class).is_ok());
        }
    }

    fn set(names: &[&str]) -> BTreeSet<String> {
        names.iter().map(|s| (*s).to_owned()).collect()
    }

    #[test]
    fn letters_are_read_from_the_kernels_bitmap() {
        assert!(has_letters(KEYBOARD));
        assert!(!has_letters(POWER));
        assert!(!has_letters(""));
        assert!(!has_letters("zz"));
    }

    #[test]
    fn usb_ps2_i2c_and_virtio_keyboards_bring_their_whole_chain() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Sys::new(t.path());
        // USB: xhci on PCI, a hub (usbcore's "usb" driver), the interface, HID.
        s.device("pci0000:00/0000:00:14.0", "pci", Some("xhci_pci"));
        s.device("pci0000:00/0000:00:14.0/usb1/1-1", "usb", Some("usbcore"));
        s.device(
            "pci0000:00/0000:00:14.0/usb1/1-1/1-1:1.0",
            "usb",
            Some("usbhid"),
        );
        s.device(
            "pci0000:00/0000:00:14.0/usb1/1-1/1-1:1.0/0003:046D:C31C.0001",
            "hid",
            Some("hid-generic"),
        );
        s.input(
            "pci0000:00/0000:00:14.0/usb1/1-1/1-1:1.0/0003:046D:C31C.0001",
            3,
            KEYBOARD,
        );
        // PS/2 with i8042 built in (no module) and atkbd as a module.
        s.device("platform/i8042", "platform", None);
        s.device("platform/i8042/serio0", "serio", Some("atkbd"));
        s.input("platform/i8042/serio0", 1, KEYBOARD);
        // I2C HID behind Intel LPSS.
        s.device("pci0000:00/0000:00:15.0", "pci", Some("intel-lpss-pci"));
        s.device(
            "pci0000:00/0000:00:15.0/i2c_designware.0",
            "platform",
            Some("i2c_designware_platform"),
        );
        s.device(
            "pci0000:00/0000:00:15.0/i2c_designware.0/i2c-1/i2c-ELAN0001:00",
            "i2c",
            Some("i2c_hid_acpi"),
        );
        s.input(
            "pci0000:00/0000:00:15.0/i2c_designware.0/i2c-1/i2c-ELAN0001:00",
            5,
            KEYBOARD,
        );
        // virtio keyboard; and a power button, which is not a keyboard.
        s.device("pci0000:00/0000:00:03.0", "pci", Some("virtio-pci"));
        s.device(
            "pci0000:00/0000:00:03.0/virtio1",
            "virtio",
            Some("virtio_input"),
        );
        s.input("pci0000:00/0000:00:03.0/virtio1", 7, KEYBOARD);
        s.device("LNXSYSTM:00/LNXPWRBN:00", "acpi", Some("button"));
        s.input("LNXSYSTM:00/LNXPWRBN:00", 0, POWER);
        assert_eq!(
            keyboard_modules(t.path()),
            set(&[
                "atkbd",
                "hid_generic",
                "i2c_designware_platform",
                "i2c_hid_acpi",
                "intel_lpss_pci",
                "usbcore",
                "usbhid",
                "virtio_input",
                "virtio_pci",
                "xhci_pci",
            ])
        );
    }

    #[test]
    fn bluetooth_and_virtual_keyboards_are_left_out() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Sys::new(t.path());
        s.device("pci0000:00/0000:00:14.0", "pci", Some("xhci_pci"));
        s.device(
            "pci0000:00/0000:00:14.0/usb1/1-2/1-2:1.0",
            "usb",
            Some("btusb"),
        );
        s.device(
            "pci0000:00/0000:00:14.0/usb1/1-2/1-2:1.0/bluetooth/hci0",
            "bluetooth",
            None,
        );
        s.device(
            "pci0000:00/0000:00:14.0/usb1/1-2/1-2:1.0/bluetooth/hci0/hci0:256",
            "bluetooth",
            Some("hidp"),
        );
        s.input(
            "pci0000:00/0000:00:14.0/usb1/1-2/1-2:1.0/bluetooth/hci0/hci0:256",
            9,
            KEYBOARD,
        );
        s.device(
            "virtual/misc/uhid/0005:004C:0267.0002",
            "hid",
            Some("hid-generic"),
        );
        s.input("virtual/misc/uhid/0005:004C:0267.0002", 10, KEYBOARD);
        assert_eq!(keyboard_modules(t.path()), BTreeSet::new());
        let u = tempfile::tempdir().expect("temp dir");
        assert_eq!(keyboard_modules(u.path()), BTreeSet::new());
    }

    #[test]
    fn the_drop_in_adds_only_the_modules_the_kernel_has_and_never_a_question_mark() {
        let text = conf(&set(&["atkbd", "virtio_input", "bad name;rm"]));
        assert!(text.starts_with("# Written by simurvan-installer (ADR 0033)"));
        assert!(
            text.contains("for _simurvan_kbd in atkbd virtio_input; do"),
            "{text}"
        );
        // Sourced the way mkinitcpio sources a drop-in, with a modinfo that
        // knows atkbd only (the kernel being built has no virtio_input).
        let t = tempfile::tempdir().expect("temp dir");
        let bin = t.path().join("modinfo");
        assert!(
            std::fs::write(
                &bin,
                "#!/bin/sh\n[ \"$1\" = -k ] && [ \"$2\" = 7.3.6-arch1-1 ] && [ \"$4\" = atkbd ]\n"
            )
            .is_ok()
        );
        assert!(
            std::fs::set_permissions(&bin, std::os::unix::fs::PermissionsExt::from_mode(0o755))
                .is_ok()
        );
        let conf_file = t.path().join("simurvan-input.conf");
        assert!(std::fs::write(&conf_file, &text).is_ok());
        let path = format!(
            "{}:{}",
            t.path().display(),
            std::env::var("PATH").unwrap_or_default()
        );
        // What the systemd hook writes into the image's modules-load.d.
        let out = std::process::Command::new("bash")
            .args([
                "-c",
                "MODULES=(); . \"$1\"; printf '%s\\n' \"${MODULES[@]}\"",
                "-",
            ])
            .arg(&conf_file)
            .env("PATH", path)
            .env("KERNELVERSION", "7.3.6-arch1-1")
            .output();
        let out = out.expect("bash runs the hook");
        assert!(out.status.success(), "{out:?}");
        assert_eq!(String::from_utf8_lossy(&out.stdout), "atkbd\n");
    }

    #[test]
    fn modules_are_found_in_the_kernel_and_in_the_image() {
        let mods = set(&["hid_generic", "i8042", "apple_bce"]);
        let dep = "kernel/drivers/hid/hid-generic.ko.zst: kernel/drivers/hid/hid.ko.zst\n";
        let builtin = "kernel/drivers/input/serio/i8042.ko\n";
        assert_eq!(not_in_kernel(&mods, dep, builtin), ["apple_bce"]);
        let listing = "usr/lib/modules/6.17.9-arch1-1/kernel/drivers/hid/hid-generic.ko.zst\nusr/lib/modules/6.17.9-arch1-1/kernel/drivers/hid/hid.ko.zst\nusr/bin/kmod\n";
        assert_eq!(
            not_in_image(
                &set(&["hid_generic", "i8042", "virtio_input"]),
                listing,
                builtin
            ),
            ["virtio_input"]
        );
        assert_eq!(module_of_path("usr/bin/kmod"), None);
    }
}
