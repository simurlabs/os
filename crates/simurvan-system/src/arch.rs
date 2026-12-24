//! The processor architectures Simurvan is built for, and every value that
//! differs between them, in one table (ADR 0130; audit IC-6, SY-7, RC-2,
//! UI-17).
//!
//! Simurvan installs on `x86_64` only: the ISO is built for it (ADR 0016
//! decision 9) and the installer's preflight refuses anything else. aarch64
//! is a preview (ADR 0016 to 0018), but the `simurvan` package is built for
//! it (`arch=(x86_64 aarch64)`), so the code that runs there (updates, the
//! boot loader's binary, rollback, doctor) must never use an `x86_64` name on
//! it. Each value here comes from the standard that fixes it, and no other
//! file spells one: code asks the machine it works on
//! ([`Machine::arch`](crate::Machine::arch)) for its row.
//!
//! This is a table, not aarch64 support: it makes the `x86_64` values say
//! where they come from and keeps an aarch64 machine from being judged by
//! them. Every `x86_64` value is the one the code used before it.

/// A processor architecture, as `uname -m` and pacman name it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Arch {
    X86_64,
    Aarch64,
}

#[cfg(not(any(target_arch = "x86_64", target_arch = "aarch64")))]
compile_error!(
    "Simurvan is built for x86_64 and aarch64 only (packaging/simurvan/PKGBUILD arch=); add a row to simurvan_system::arch::Arch first"
);

/// How the release (`uname -r`) of a kernel image on the EFI partition is
/// told: what keeps [`crate::modules::prune`] from removing the modules a
/// boot entry still needs.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KernelRelease {
    /// The x86 boot protocol's setup header names it
    /// (Documentation/arch/x86/boot.rst, `kernel_version`).
    SetupHeader,
    /// Nothing in the image does (an arm64 Image has no version field, and an
    /// EFI zboot image is compressed): the image is the copy of a package's
    /// `/usr/lib/modules/<release>/vmlinuz`, which Arch's kernel packages
    /// install and mkinitcpio copies to `/boot` byte for byte.
    PackageImage,
}

/// Where a machine says it is a virtual machine.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VmEvidence {
    /// The CPU's hypervisor bit (CPUID leaf 1, ECX bit 31), which the kernel
    /// lists as `hypervisor` in `/proc/cpuinfo`'s `flags`.
    CpuFlag,
    /// The firmware's description of the machine: arm64's `/proc/cpuinfo`
    /// has `Features`, no `flags` and no such bit, so the device tree's
    /// hypervisor and QEMU `fw-cfg` nodes, `/sys/hypervisor` and the DMI
    /// vendor and product names a hypervisor gives its machines, as
    /// `systemd-detect-virt --vm` reads them.
    Firmware,
}

/// How a machine's graphics devices are found.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GpuDiscovery {
    /// PCI devices of the display class (0x03): every `x86_64` GPU is one.
    PciClass,
    /// Those, and every DRM card whose device is not on PCI: an arm64 GPU is
    /// usually a platform device of the system on a chip, with no PCI class at all.
    PciClassAndDrmCards,
}

impl Arch {
    /// The architecture this program was built for, which is the machine it
    /// runs on: [`Machine::system`](crate::Machine::system)'s.
    #[cfg(target_arch = "x86_64")]
    pub const HOST: Self = Self::X86_64;
    /// The architecture this program was built for, which is the machine it
    /// runs on: [`Machine::system`](crate::Machine::system)'s.
    #[cfg(target_arch = "aarch64")]
    pub const HOST: Self = Self::Aarch64;

    /// The name `uname -m` and pacman's `Architecture` give it.
    #[must_use]
    pub const fn name(self) -> &'static str {
        match self {
            Self::X86_64 => "x86_64",
            Self::Aarch64 => "aarch64",
        }
    }

    /// The file name UEFI starts from a disk's removable path,
    /// `\EFI\BOOT\BOOT<machine>.EFI` (UEFI 2.10, 3.5.1.1), which is also the
    /// name the limine package ships its EFI binary under.
    #[must_use]
    pub const fn removable_loader(self) -> &'static str {
        match self {
            Self::X86_64 => "BOOTX64.EFI",
            Self::Aarch64 => "BOOTAA64.EFI",
        }
    }

    /// The loaders of other systems Simurvan offers in its boot menu: shim,
    /// GRUB and systemd-boot, which carry UEFI's machine name in their file
    /// names (`shimx64.efi`, `grubaa64.efi`), in the order they are tried.
    #[must_use]
    pub const fn other_loaders(self) -> [&'static str; 3] {
        match self {
            Self::X86_64 => ["shimx64.efi", "grubx64.efi", "systemd-bootx64.efi"],
            Self::Aarch64 => ["shimaa64.efi", "grubaa64.efi", "systemd-bootaa64.efi"],
        }
    }

    /// systemd-boot's own file name in `EFI/systemd/`, the loader a machine
    /// moved to Limine came from (ADR 0021).
    #[must_use]
    pub const fn systemd_boot(self) -> &'static str {
        self.other_loaders()[2]
    }

    /// The root partition's type, as sgdisk's code: the Discoverable
    /// Partitions Specification's "Root Partition (x86-64)"
    /// 4f68bce3-e8cd-4db1-96e7-fbcaf984b709 or "Root Partition (64-bit
    /// ARM/AArch64)" b921b045-1df0-41c3-af44-4c6f280d3fae, which
    /// systemd-gpt-auto-generator and systemd-repart read per architecture.
    #[must_use]
    pub const fn root_partition_type(self) -> &'static str {
        match self {
            Self::X86_64 => "8304",
            Self::Aarch64 => "8305",
        }
    }

    /// The CPU microcode packages every install carries: Intel's and AMD's
    /// for `x86_64`; an arm64 CPU takes its updates from its firmware.
    #[must_use]
    pub const fn microcode(self) -> &'static [&'static str] {
        match self {
            Self::X86_64 => &["intel-ucode", "amd-ucode"],
            Self::Aarch64 => &[],
        }
    }

    /// Where archiso puts the live system's files on its medium:
    /// `arch/<uname -m>` (archiso's `install_dir` and the architecture).
    #[must_use]
    pub const fn archiso_dir(self) -> &'static str {
        match self {
            Self::X86_64 => "arch/x86_64",
            Self::Aarch64 => "arch/aarch64",
        }
    }

    /// How many bytes from the start of a kernel image
    /// [`Arch::is_kernel_image`] reads.
    pub const KERNEL_HEAD: usize = 0x206;

    /// Whether `head`, the first [`Arch::KERNEL_HEAD`] bytes of a file (or
    /// all of a shorter one), is a Linux kernel image the boot loader can
    /// start on this architecture: on `x86_64` a bzImage, whose setup header
    /// carries `HdrS` at 0x202 (Limine refuses an image without it,
    /// "linux: Invalid kernel signature"); on aarch64 an arm64 Image, whose
    /// header carries `ARM\x64` at 0x38 (Documentation/arch/arm64/booting.rst),
    /// or an EFI zboot image, `MZ` with `zimg` at 4
    /// (drivers/firmware/efi/libstub/zboot-header.S).
    #[must_use]
    pub fn is_kernel_image(self, head: &[u8]) -> bool {
        let at = |off: usize, sig: &[u8]| head.get(off..off + sig.len()) == Some(sig);
        match self {
            Self::X86_64 => at(0x202, b"HdrS"),
            Self::Aarch64 => at(0x38, b"ARM\x64") || (at(0, b"MZ") && at(4, b"zimg")),
        }
    }

    /// How a kernel image's release is told on this architecture.
    #[must_use]
    pub const fn kernel_release(self) -> KernelRelease {
        match self {
            Self::X86_64 => KernelRelease::SetupHeader,
            Self::Aarch64 => KernelRelease::PackageImage,
        }
    }

    /// Where this architecture says a machine is virtual.
    #[must_use]
    pub const fn vm_evidence(self) -> VmEvidence {
        match self {
            Self::X86_64 => VmEvidence::CpuFlag,
            Self::Aarch64 => VmEvidence::Firmware,
        }
    }

    /// The `/proc/cpuinfo` key that lists the CPU's instruction-set
    /// features: `flags` on `x86_64`, `Features` on aarch64
    /// (arch/arm64/kernel/cpuinfo.c, `hwcap_str`).
    #[must_use]
    pub const fn cpu_feature_key(self) -> &'static str {
        match self {
            Self::X86_64 => "flags",
            Self::Aarch64 => "Features",
        }
    }

    /// Whether the CPU encrypts AES in hardware (ADR 0309), read from a
    /// `/proc/cpuinfo` text: the `aes` flag (AES-NI) on `x86_64`, the `aes`
    /// feature (the Armv8 Cryptographic Extension) on aarch64, in the first
    /// processor's [`Arch::cpu_feature_key`] line. A text without that line
    /// (unreadable, or another architecture's) is no.
    #[must_use]
    pub fn hardware_aes(self, cpuinfo: &str) -> bool {
        let key = self.cpu_feature_key();
        cpuinfo
            .lines()
            .find_map(|l| {
                let (k, v) = l.split_once(':')?;
                (k.trim() == key).then_some(v)
            })
            .is_some_and(|v| v.split_whitespace().any(|f| f == "aes"))
    }

    /// How this architecture's graphics devices are found.
    #[must_use]
    pub const fn gpu_discovery(self) -> GpuDiscovery {
        match self {
            Self::X86_64 => GpuDiscovery::PciClass,
            Self::Aarch64 => GpuDiscovery::PciClassAndDrmCards,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// ADR 0309: hardware AES is read from each architecture's own line,
    /// the whole word `aes`, never a word that only contains it.
    #[test]
    fn hardware_aes_is_the_aes_word_on_the_architectures_own_line() {
        let x86 = "processor\t: 0\nvendor_id\t: GenuineIntel\nflags\t\t: fpu sse2 aes avx2 vaes\n\nprocessor\t: 1\n";
        let x86_none = "processor\t: 0\nflags\t\t: fpu sse2 vaes vpclmulqdq\n";
        let arm = "processor\t: 0\nBogoMIPS\t: 48.00\nFeatures\t: fp asimd evtstrm aes pmull sha1 sha2 crc32\n";
        let arm_none = "processor\t: 0\nFeatures\t: fp asimd evtstrm crc32 cpuid\n";
        assert!(Arch::X86_64.hardware_aes(x86));
        assert!(
            !Arch::X86_64.hardware_aes(x86_none),
            "vaes alone is not the aes word"
        );
        assert!(Arch::Aarch64.hardware_aes(arm));
        assert!(!Arch::Aarch64.hardware_aes(arm_none));
        assert!(
            !Arch::X86_64.hardware_aes(arm),
            "x86_64 reads flags, not Features"
        );
        assert!(
            !Arch::Aarch64.hardware_aes(x86),
            "aarch64 reads Features, not flags"
        );
        assert!(!Arch::X86_64.hardware_aes(""), "unreadable is no");
    }

    /// The `x86_64` row holds exactly the values the code spelled out before
    /// the table: moving them here changed nothing on `x86_64` (ADR 0130).
    #[test]
    fn the_x86_64_row_is_what_simurvan_always_used() {
        let a = Arch::X86_64;
        assert_eq!(a.name(), "x86_64");
        assert_eq!(a.removable_loader(), "BOOTX64.EFI");
        assert_eq!(
            a.other_loaders(),
            ["shimx64.efi", "grubx64.efi", "systemd-bootx64.efi"]
        );
        assert_eq!(a.systemd_boot(), "systemd-bootx64.efi");
        assert_eq!(a.root_partition_type(), "8304");
        assert_eq!(a.microcode(), ["intel-ucode", "amd-ucode"]);
        assert_eq!(a.archiso_dir(), "arch/x86_64");
        assert_eq!(a.kernel_release(), KernelRelease::SetupHeader);
        assert_eq!(a.vm_evidence(), VmEvidence::CpuFlag);
        assert_eq!(a.gpu_discovery(), GpuDiscovery::PciClass);
    }

    /// The aarch64 row names what UEFI, the partition specification and
    /// Arch's packages use on arm64, never an `x86_64` name.
    #[test]
    fn the_aarch64_row_names_arm64_files_and_no_x86_one() {
        let a = Arch::Aarch64;
        assert_eq!(a.name(), "aarch64");
        assert_eq!(a.removable_loader(), "BOOTAA64.EFI");
        assert_eq!(
            a.other_loaders(),
            ["shimaa64.efi", "grubaa64.efi", "systemd-bootaa64.efi"]
        );
        assert_eq!(a.root_partition_type(), "8305");
        assert_eq!(a.microcode(), &[] as &[&str]);
        assert_eq!(a.archiso_dir(), "arch/aarch64");
        assert_eq!(a.kernel_release(), KernelRelease::PackageImage);
        assert_eq!(a.vm_evidence(), VmEvidence::Firmware);
        assert_eq!(a.gpu_discovery(), GpuDiscovery::PciClassAndDrmCards);
    }

    /// The host is one of the two rows, the one `uname -m` names.
    #[test]
    fn the_host_is_the_architecture_this_was_built_for() {
        assert_eq!(Arch::HOST.name(), std::env::consts::ARCH);
    }

    /// A bzImage, an arm64 Image and an EFI zboot image as their headers
    /// have them; each is a kernel on its own architecture only.
    #[test]
    fn a_kernel_image_is_told_by_its_own_architectures_header() {
        let mut bz = vec![0_u8; Arch::KERNEL_HEAD];
        bz[0x202..0x206].copy_from_slice(b"HdrS");
        let mut image = vec![0_u8; Arch::KERNEL_HEAD];
        image[0..2].copy_from_slice(b"MZ");
        image[0x38..0x3C].copy_from_slice(b"ARM\x64");
        let mut zboot = vec![0_u8; Arch::KERNEL_HEAD];
        zboot[0..2].copy_from_slice(b"MZ");
        zboot[4..8].copy_from_slice(b"zimg");
        assert!(Arch::X86_64.is_kernel_image(&bz));
        assert!(!Arch::X86_64.is_kernel_image(&image));
        assert!(!Arch::X86_64.is_kernel_image(&zboot));
        assert!(Arch::Aarch64.is_kernel_image(&image));
        assert!(Arch::Aarch64.is_kernel_image(&zboot));
        assert!(!Arch::Aarch64.is_kernel_image(&bz));
        // A PE file that is neither (any other EFI program), and files too
        // short to hold a header, are no kernel anywhere.
        let mut pe = vec![0_u8; Arch::KERNEL_HEAD];
        pe[0..2].copy_from_slice(b"MZ");
        for a in [Arch::X86_64, Arch::Aarch64] {
            assert!(!a.is_kernel_image(&pe), "{a:?}");
            assert!(!a.is_kernel_image(b"MZ"), "{a:?}");
            assert!(!a.is_kernel_image(&[]), "{a:?}");
        }
    }
}
