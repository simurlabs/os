//! Limine, the boot loader (ADR 0021): the one place that knows its files.
//!
//! Everything about booting goes through here: the installer, `simurvan
//! update`, recovery, rollback and doctor call these functions and never
//! write the EFI partition or the boot variables themselves.
//!
//! Layout on the EFI partition (mounted at `/boot`, FAT):
//!
//! * `/EFI/simurvan/BOOTX64.EFI` (with a firmware boot entry) and the
//!   removable copy `/EFI/BOOT/BOOTX64.EFI`. `/EFI/simurvan` holds no
//!   config, so the firmware entry's Limine reads [`CONFIG`]. Once a trial
//!   was blessed, `/EFI/BOOT` holds [`KNOWN_GOOD_CONFIG`], which Limine
//!   started from there reads first: one entry, the slot of a kernel that
//!   booted, never rewritten during an update (ADR 0059).
//! * [`CONFIG`]: a static config ([`standard`]) listing, in this order,
//!   [`Own::Current`] (`Simurvan`) and, in the collapsed [`ADVANCED`]
//!   directory (ADR 0178), [`Own::PreviousA`], [`Own::PreviousB`],
//!   [`Own::Trial`] (always, so a boot whose menu lacks it did not read
//!   this config: [`trial_on_offer`]) and, when there is a fallback
//!   initramfs, [`Own::Fallback`]; then the other systems. It never sets `default_entry` or
//!   `remember_last_entry`, so the `LoaderEntryDefault` EFI variable
//!   decides what boots ([`EfiVars`]); the probe in tests/limine/probe.sh
//!   checks that on real firmware.
//! * Two slots, [`SLOT_A`] and [`SLOT_B`], each a copy of a kernel, its
//!   microcode and its initramfs, with a manifest written last
//!   ([`fill_slot`], [`slot_ok`]).

use crate::{Arch, Error, Exec, Machine, io_err};
use std::fmt::Write as _;
use std::path::{Path, PathBuf};

/// The EFI partition.
pub const ESP: &str = "/boot";
/// The single config, relative to the EFI partition.
pub const CONFIG: &str = "limine/limine.conf";
/// The config before the last change.
pub const CONFIG_PREV: &str = "limine/limine.conf.prev";
/// The removable path's own config (ADR 0059). Limine 12.11.1 tries the
/// directory it was started from before any other name, so the copy at
/// `/EFI/BOOT` reads this file and never [`CONFIG`]: a [`CONFIG`] damaged
/// by a power cut during its rename still leaves this way to boot. It
/// names only the slot of a kernel that booted, and is written only after
/// a trial is blessed, never while an update runs.
pub const KNOWN_GOOD_CONFIG: &str = "EFI/BOOT/limine.conf";
/// The slot entry [`KNOWN_GOOD_CONFIG`] is to name, from a blessed trial
/// until the config is written ([`place_known_good`]).
pub const KNOWN_GOOD_PENDING: &str = "simurvan/known-good-pending";
/// Fallback slots, relative to the EFI partition.
pub const SLOT_A: &str = "simurvan/slot-a";
pub const SLOT_B: &str = "simurvan/slot-b";
/// The directory Simurvan's menu keeps its other entries in (ADR 0178):
/// collapsed, so the menu shows Simurvan, this, and the other systems.
pub const ADVANCED: &str = "Advanced options";
/// What the menu says about [`ADVANCED`] while it is selected.
pub const ADVANCED_COMMENT: &str = "Earlier kernels and other ways to start Simurvan";

/// How Simurvan's entries are laid out in a config (ADR 0178). The
/// identifier the Boot Loader Interface variables carry for an entry is
/// Limine's, derived from its place and title ([`bli_id`]), so it depends
/// on the layout: a variable written for one layout names nothing in the
/// other.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Layout {
    /// One level, each title a plain identifier (`simurvan-previous-a`):
    /// every config before ADR 0178, and the removable path's
    /// [`KNOWN_GOOD_CONFIG`], whose one entry boots without a menu.
    Flat,
    /// [`Own::Current`] as `Simurvan` on top, the others as readable
    /// titles inside the collapsed [`ADVANCED`] directory.
    #[default]
    Menu,
}

/// One of Simurvan's own menu entries. What the menu shows ([`Own::title`])
/// and what the Boot Loader Interface variables name ([`Own::id`]) are kept
/// apart: Limine derives the identifier from the title and its directory.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum Own {
    /// The current kernel: what every boot starts unless a fallback or a
    /// trial is set.
    Current,
    /// The kernel in [`SLOT_A`].
    PreviousA,
    /// The kernel in [`SLOT_B`].
    PreviousB,
    /// The current kernel with [`TRIAL_ARGS`]: what a new kernel's first
    /// boot starts, once (`LoaderEntryOneShot`).
    Trial,
    /// The current kernel with its fallback initramfs.
    Fallback,
}

impl Own {
    /// Every one of them, in the order [`standard`] writes them.
    pub const ALL: [Self; 5] = [
        Self::Current,
        Self::PreviousA,
        Self::PreviousB,
        Self::Trial,
        Self::Fallback,
    ];

    /// What the menu shows ([`Layout::Menu`]).
    #[must_use]
    pub const fn title(self) -> &'static str {
        match self {
            Self::Current => "Simurvan",
            Self::PreviousA => "Previous kernel (A)",
            Self::PreviousB => "Previous kernel (B)",
            Self::Trial => "New kernel (trial)",
            Self::Fallback => "All drivers (fallback)",
        }
    }

    /// Its title, and identifier, in a [`Layout::Flat`] config.
    #[must_use]
    pub const fn flat(self) -> &'static str {
        match self {
            Self::Current => "simurvan",
            Self::PreviousA => "simurvan-previous-a",
            Self::PreviousB => "simurvan-previous-b",
            Self::Trial => "simurvan-trial",
            Self::Fallback => "simurvan-fallback-initramfs",
        }
    }

    /// Whether [`Layout::Menu`] puts it inside [`ADVANCED`].
    #[must_use]
    pub const fn advanced(self) -> bool {
        !matches!(self, Self::Current)
    }

    /// Its identifier in a [`Layout::Menu`] config: [`bli_id`] of its path
    /// (`Advanced options/Previous kernel (A)`), written out so a match
    /// can use it (a test holds each to [`bli_id`]).
    #[must_use]
    pub const fn menu_id(self) -> &'static str {
        match self {
            Self::Current => "Simurvan",
            Self::PreviousA => "Advanced-options.Previous-kernel--A-",
            Self::PreviousB => "Advanced-options.Previous-kernel--B-",
            Self::Trial => "Advanced-options.New-kernel--trial-",
            Self::Fallback => "Advanced-options.All-drivers--fallback-",
        }
    }

    /// The identifier the Boot Loader Interface variables carry for it in
    /// a config of `layout` (`LoaderEntryDefault`, `LoaderEntryOneShot`,
    /// `LoaderEntrySelected`, `LoaderEntries`).
    #[must_use]
    pub const fn id(self, layout: Layout) -> &'static str {
        match layout {
            Layout::Flat => self.flat(),
            Layout::Menu => self.menu_id(),
        }
    }

    /// The entry an identifier names, in either layout: a variable or a
    /// marker written before the config changed layout is still read.
    #[must_use]
    pub fn from_id(id: &str) -> Option<Self> {
        Self::ALL
            .into_iter()
            .find(|o| o.flat() == id || o.menu_id() == id)
    }

    /// The slot it boots, for [`Own::PreviousA`] and [`Own::PreviousB`].
    #[must_use]
    pub const fn slot(self) -> Option<&'static str> {
        match self {
            Self::PreviousA => Some(SLOT_A),
            Self::PreviousB => Some(SLOT_B),
            _ => None,
        }
    }

    /// What the menu says about it while it is selected, in a config of
    /// `layout`. [`Own::Current`] says nothing in the menu: its title says
    /// it all, and the line under the entries stays empty until another is
    /// chosen. A flat config keeps the words it always had.
    #[must_use]
    pub const fn comment(self, layout: Layout) -> Option<&'static str> {
        match (self, layout) {
            (Self::PreviousA | Self::PreviousB, _) => {
                Some("Simurvan with a kernel from before an update")
            }
            (Self::Trial, _) => Some("Simurvan, first boot of a new kernel"),
            (Self::Fallback, _) => {
                Some("Simurvan with every disk and keyboard driver in the initramfs")
            }
            (Self::Current, Layout::Flat) => Some("Simurvan"),
            (Self::Current, Layout::Menu) => None,
        }
    }

    /// Whether `comment` is one Simurvan writes for it, in either layout.
    fn is_own_comment(self, comment: &str) -> bool {
        [Layout::Flat, Layout::Menu]
            .into_iter()
            .any(|l| self.comment(l) == Some(comment))
    }
}

impl std::fmt::Display for Own {
    /// The title the menu shows, for what Simurvan says to people.
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.title())
    }
}

/// The Boot Loader Interface identifier Limine 12.11.1 gives the entry at
/// `path` (`Advanced options/Previous kernel (A)`, names separated by `/`),
/// as its `bli_entry_base_id` derives it (common/menu.c:1093-1128): `\`,
/// `/` and `#` in a name escaped with `\`, then `/` mapped to `.` and every
/// byte outside `[A-Za-z0-9+_.@-]` to `-`, at most 232 bytes, and `-` added
/// to an empty, `.` or `..` one. The `-N` Limine adds to a later entry
/// with the same identifier is not: Simurvan's entries come first.
#[must_use]
pub fn bli_id(path: &str) -> String {
    let mut escaped = Vec::new();
    for (i, name) in path.split('/').enumerate() {
        if i > 0 {
            escaped.push(b'/');
        }
        for b in name.bytes() {
            if matches!(b, b'\\' | b'/' | b'#') {
                escaped.push(b'\\');
            }
            escaped.push(b);
        }
    }
    let mut out: String = escaped
        .iter()
        .take(256 - 24)
        .map(|&b| match b {
            b'0'..=b'9' | b'a'..=b'z' | b'A'..=b'Z' | b'+' | b'_' | b'.' | b'@' | b'-' => {
                char::from(b)
            }
            b'/' => '.',
            _ => '-',
        })
        .collect();
    if out.is_empty() || out == "." || out == ".." {
        out.push('-');
    }
    out
}

/// Present while a slot is the default for an update; holds its entry.
pub const ARMED: &str = "simurvan/armed";
/// Present while a new kernel waits for its trial boot to be confirmed.
pub const TRIAL: &str = "simurvan/trial";
/// A line of [`TRIAL`]: after a boot that did not offer the trial, its
/// one-shot could not be set again, so the next boot is not judged either
/// (see [`Check::OneShotLost`]).
pub const ONESHOT_LOST: &str = "oneshot=lost";
/// Present while a new Limine binary waits for a boot through it before it
/// replaces the removable copy too.
pub const LIMINE_PENDING: &str = "simurvan/limine-pending";
/// The limine package's EFI binary for `arch`. The package ships it under
/// the name UEFI starts from a removable path, and so does every copy of
/// it on the EFI partition: one name per architecture, from
/// [`Arch::removable_loader`] (ADR 0130).
#[must_use]
pub fn limine_shipped(arch: Arch) -> String {
    format!("/usr/share/limine/{}", arch.removable_loader())
}

/// The copy Simurvan's firmware entry starts, on the EFI partition.
#[must_use]
pub fn limine_primary(arch: Arch) -> String {
    format!("EFI/simurvan/{}", arch.removable_loader())
}

/// The copy on the disk's removable path, which every firmware tries when
/// no entry of its own starts anything, on the EFI partition.
#[must_use]
pub fn limine_removable(arch: Arch) -> String {
    format!("EFI/BOOT/{}", arch.removable_loader())
}

/// [`limine_primary`] as a firmware boot entry names it
/// (`\EFI\simurvan\BOOTX64.EFI`): what efibootmgr's `--loader` is given,
/// and what tells Simurvan's entry among the firmware's.
#[must_use]
pub fn limine_loader_path(arch: Arch) -> String {
    format!("\\{}", limine_primary(arch).replace('/', "\\"))
}
/// Left by a trial that did not reach the boot check, or reached it and
/// failed the health check: the machine runs the previous kernel (from the
/// next boot, in the second case); doctor and `simurvan status` report it.
/// Its first line says what happened; the lines after it ([`fingerprint`]) name the
/// files that failed, so the same kernel is never tried again (ADR 0057).
pub const TRIAL_FAILED: &str = "simurvan/trial-failed";
/// What the first line of [`TRIAL_FAILED`] says of a trial that booted but
/// whose system failed the health check ([`Check::Unhealthy`]); doctor
/// tells it apart from a trial that did not boot by it.
pub const UNHEALTHY: &str = "failed the health check";
/// The running boot's id (a new one every boot).
const BOOT_ID: &str = "/proc/sys/kernel/random/boot_id";
/// Added to the command line of a kernel's first, trial boot (ADR 0021
/// decision 6): a panic or a failed initramfs reboots instead of waiting.
pub const TRIAL_ARGS: &str = "panic=10 rd.shell=0 rd.emergency=reboot";
/// The slot manifest, written after the files.
const MANIFEST: &str = "manifest";

/// The Boot Loader Interface's vendor GUID (systemd's, which Limine uses).
pub const LOADER_GUID: &str = "4a67b082-0a4c-41cf-b6c7-440b29bb8c4f";
/// Where the kernel exposes EFI variables.
pub const EFIVARS: &str = "/sys/firmware/efi/efivars";

/// One of Simurvan's menu entries (Linux protocol only: all Simurvan
/// boots). Its title and identifier come from [`Own`] and the config's
/// [`Layout`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub own: Own,
    /// The kernel, a path on the EFI partition (`vmlinuz-linux`).
    pub kernel: String,
    /// Microcode then initramfs, paths on the EFI partition.
    pub modules: Vec<String>,
    pub cmdline: String,
    /// Options the admin added to this entry that Simurvan does not
    /// write (`resolution: 1920x1080`, a `comment` of their own), each
    /// line verbatim; kept where they are (ADR 0131). Empty for an entry
    /// Simurvan makes.
    pub extra: Vec<String>,
}

/// Another system on the machine, chainloaded from its own EFI partition
/// (ADR 0023 decision 3). Simurvan never writes that partition.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Chain {
    /// What the menu shows ([`MICROSOFT_TITLE`], a directory's name): a
    /// readable name ([`menu_title_ok`]).
    pub title: String,
    /// The loader on its own partition: `guid(<PARTUUID>):/EFI/...`.
    pub path: String,
    /// What the menu says about it (`Microsoft Boot Manager`).
    pub comment: String,
    /// Options the admin added to this entry, verbatim, as
    /// [`Entry::extra`].
    pub extra: Vec<String>,
}

impl Chain {
    /// The GPT partition GUID its loader is on, lowercase: what ties a menu
    /// entry to a partition lsblk lists.
    #[must_use]
    pub fn partuuid(&self) -> Option<String> {
        let rest = self.path.strip_prefix("guid(")?;
        let (uuid, _) = rest.split_once("):/")?;
        Some(uuid.to_ascii_lowercase())
    }
    /// Whether this is Microsoft's boot manager, by its loader's place on the
    /// EFI partition (FAT ignores case), not by the menu's words: a loader
    /// directory merely named after the vendor is not it.
    #[must_use]
    pub fn is_microsoft_boot_manager(&self) -> bool {
        self.path
            .to_ascii_lowercase()
            .ends_with("/microsoft/boot/bootmgfw.efi")
    }
}

/// The config Simurvan writes: its global options, Simurvan's entries, then
/// the other systems found on the machine.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Config {
    /// Seconds before the default boots; 0 boots at once without a menu.
    pub timeout: u32,
    /// Simurvan's look in the menu ([`LOOK`], ADR 0023 decision 4).
    pub look: bool,
    /// How Simurvan's entries are laid out, which decides their titles and
    /// identifiers ([`Own::id`]). [`write_config`] writes [`Layout::Menu`]
    /// only while no boot variable or marker names an entry.
    pub layout: Layout,
    pub entries: Vec<Entry>,
    /// Other systems, after Simurvan's entries (ADR 0023 decision 3).
    pub chains: Vec<Chain>,
    /// The admin's options and entries (ADR 0131). [`write_config`]
    /// writes the drop-in directory's, whatever this holds.
    pub admin: Admin,
}

/// The menu waits this long when another system is on the machine.
pub const TIMEOUT_WITH_OTHERS: u32 = 5;
/// Simurvan's wallpaper on the EFI partition, and where the package ships it.
pub const WALLPAPER: &str = "limine/simurvan.png";
pub const WALLPAPER_SHIPPED: &str = "/usr/share/simurvan/boot/limine.png";
/// Simurvan's look (Zafaran night, ADR 0176; it replaced the Chini look of
/// ADR 0023 decision 4): the boot screen's night as the backdrop, the gilt
/// Simurgh of the wallpaper above the entries, saffron text, no name and no
/// Limine version (the branding set, empty). Every option from Limine
/// 12.11.1's CONFIG.md. Written in this order; [`Config::parse`] accepts
/// exactly these values, and those of [`LOOK_BEFORE`].
pub const LOOK: [(&str, &str); 14] = [
    ("interface_branding", ""),
    ("interface_branding_colour", "B4AFA5"),
    ("interface_help_hidden", "yes"),
    ("interface_help_colour", "B4AFA5"),
    ("interface_help_colour_bright", "D9B66C"),
    ("wallpaper", "boot():/limine/simurvan.png"),
    ("wallpaper_style", "centered"),
    ("backdrop", "1A1D24"),
    ("term_foreground", "D9B66C"),
    ("term_foreground_bright", "F0D79C"),
    ("term_background", "FF1A1D24"),
    (
        "term_palette",
        "1A1D24;E07A6A;8FBF9A;E3A15A;D9B66C;A8894A;B4AFA5;E9E4DA",
    ),
    (
        "term_palette_bright",
        "B4AFA5;E07A6A;8FBF9A;F0D79C;F0D79C;D9B66C;7FB8B0;F7F3EA",
    ),
    ("terse", "yes"),
];

/// The Chini look Simurvan wrote before ADR 0176 (cobalt ink on milk
/// glaze). A config carrying these values is in Simurvan's look, not the
/// admin's: it is read as [`LOOK`] and written again in the night
/// ([`refresh_config`]).
pub const LOOK_BEFORE: [(&str, &str); 12] = [
    ("interface_branding", "Simurvan"),
    ("interface_branding_colour", "1D44C2"),
    ("interface_help_hidden", "yes"),
    ("wallpaper", "boot():/limine/simurvan.png"),
    ("wallpaper_style", "centered"),
    ("backdrop", "F6F3EC"),
    ("term_foreground", "13203F"),
    ("term_foreground_bright", "1D44C2"),
    ("term_background", "80F6F3EC"),
    (
        "term_palette",
        "13203F;B3261E;23774A;9A5B00;1D44C2;7B2E8F;0A6E6D;D6DCE8",
    ),
    (
        "term_palette_bright",
        "5D6785;8E1D17;1A6440;7A4800;15339A;5E2070;08585A;FFFDF8",
    ),
    ("terse", "yes"),
];

/// Whether `value` is Simurvan's for look option `key`, now or before.
fn is_simurvans_look(key: &str, value: &str) -> bool {
    LOOK.iter()
        .chain(LOOK_BEFORE.iter())
        .any(|(k, v)| *k == key && *v == value)
}

/// Whether `text` holds a line of the look before ADR 0176 that Simurvan
/// wrote (a value only [`LOOK_BEFORE`] has, as Simurvan's or in an
/// admin-owned mark): such a config is written again in the night.
fn has_look_before(text: &str) -> bool {
    split_lines(text).any(|raw| {
        let line = raw.trim();
        if let Some(m) = line.strip_prefix(OWNED.trim_end()) {
            return m.split_once(OWNED_VALUE.trim_end()).is_some_and(|(k, v)| {
                let (k, v) = (k.trim(), v.trim());
                LOOK_BEFORE.iter().any(|(lk, lv)| *lk == k && *lv == v)
                    && !LOOK.iter().any(|(lk, lv)| *lk == k && *lv == v)
            });
        }
        option_of(raw).is_some_and(|(k, v)| {
            LOOK_BEFORE.iter().any(|(lk, lv)| *lk == k && *lv == v)
                && !LOOK.iter().any(|(lk, lv)| *lk == k && *lv == v)
        })
    })
}

/// Whether `t` can be a menu title Limine reads back as written: one line
/// of printable ASCII, at most 64 characters, starting with a letter or a
/// digit (a `/` or `+` there would be read as nesting or as expanded), not
/// ending in a space (Limine keeps it, so an entry's path would too), and
/// without `/`, `\\` or `#`, which an entry path escapes.
#[must_use]
pub fn menu_title_ok(t: &str) -> bool {
    t.len() <= 64
        && t.starts_with(|c: char| c.is_ascii_alphanumeric())
        && !t.ends_with(' ')
        && t.chars()
            .all(|c| (c.is_ascii_graphic() || c == ' ') && !matches!(c, '/' | '\\' | '#'))
}

/// `guid(<uuid>):/<path>`: a loader on another partition, by its GPT
/// partition GUID, without a hash.
fn chain_path_ok(p: &str) -> bool {
    let Some(rest) = p.strip_prefix("guid(") else {
        return false;
    };
    let Some((uuid, path)) = rest.split_once("):/") else {
        return false;
    };
    let groups: Vec<&str> = uuid.split('-').collect();
    let lens = [8, 4, 4, 4, 12];
    groups.len() == 5
        && groups
            .iter()
            .zip(lens)
            .all(|(g, n)| g.len() == n && g.chars().all(|c| c.is_ascii_hexdigit()))
        && !path.is_empty()
        && !path.contains('#')
        && !path.contains("..")
        && path.chars().all(|c| c.is_ascii_graphic() && c != '\\')
}

/// Every global option of Limine 12 (its CONFIG.md), by the name Limine
/// looks up first. A line with one of these keys after the first menu
/// entry is ignored by Limine without a word (the options of an entry are
/// read only by their own names), so the parser moves such a line above
/// the entries instead of keeping it where it does nothing (ADR 0131).
const GLOBAL_OPTIONS: [&str; 41] = [
    "timeout",
    "quiet",
    "serial",
    "serial_baudrate",
    "global_dtb",
    "default_entry",
    "remember_last_entry",
    "graphics",
    "wallpaper",
    "wallpaper_style",
    "backdrop",
    "verbose",
    "terse",
    "randomise_memory",
    "hash_mismatch_panic",
    "measured_boot",
    "firmware_logo",
    "keyboard_layout",
    "mouse",
    "interface_resolution",
    "interface_rotation",
    "interface_branding",
    "interface_branding_colour",
    "interface_help_hidden",
    "interface_help_colour",
    "interface_help_colour_bright",
    "term_font",
    "term_font_size",
    "term_font_scale",
    "term_font_spacing",
    "term_palette",
    "term_palette_bright",
    "term_background",
    "term_foreground",
    "term_background_bright",
    "term_foreground_bright",
    "term_margin",
    "term_margin_gradient",
    "editor_enabled",
    "editor_highlighting",
    "editor_validation",
];

/// Other names Limine accepts for an option, and the name they stand for.
/// An admin's `interface_branding_color` is the same option as Simurvan's
/// `interface_branding_colour`: both in one file would leave one ignored.
const ALIASES: [(&str, &str); 7] = [
    ("interface_branding_color", "interface_branding_colour"),
    ("interface_help_color", "interface_help_colour"),
    (
        "interface_help_color_bright",
        "interface_help_colour_bright",
    ),
    ("randomize_memory", "randomise_memory"),
    ("kernel_cmdline", "cmdline"),
    ("kernel_path", "path"),
    ("image_path", "path"),
];

/// Global options that may be given more than once (Limine picks one of
/// the wallpapers at random); every other one counts once, the first line.
pub(crate) const MULTI_VALUED: [&str; 1] = ["wallpaper"];

/// The options `key: value` of a line, its key lowercased and with an
/// alias put to the name it stands for; `None` for a comment, a blank
/// line, a macro definition (`${NAME}=value`) or an entry's title. A `#`
/// inside a value is part of it: Limine has comments only on their own
/// lines (path hashes and `\#` in titles carry it).
#[must_use]
pub fn option_of(line: &str) -> Option<(String, &str)> {
    let l = line.trim();
    if l.is_empty() || l.starts_with('#') || l.starts_with('/') || l.starts_with("${") {
        return None;
    }
    let (k, v) = l.split_once(':')?;
    let k = k.trim().to_ascii_lowercase();
    let k = ALIASES
        .iter()
        .find(|(a, _)| *a == k)
        .map_or(k.clone(), |(_, to)| (*to).to_owned());
    Some((k, v.trim()))
}

/// Whether `key` is one of Limine's global options.
#[must_use]
pub fn is_global(key: &str) -> bool {
    GLOBAL_OPTIONS.contains(&key)
}

/// The global options Simurvan writes, in the order it writes them.
fn simurvan_keys() -> impl Iterator<Item = &'static str> {
    std::iter::once("timeout").chain(LOOK.iter().map(|(k, _)| *k))
}

/// The lines of `text` without their `\n`, a `\r` before it kept: the
/// admin's lines go back byte for byte (Limine strips it when it reads).
pub(crate) fn split_lines(text: &str) -> impl Iterator<Item = &str> {
    text.split_inclusive('\n')
        .map(|l| l.strip_suffix('\n').unwrap_or(l))
}

/// First line of Simurvan's block of entries in [`CONFIG`]: own-line
/// comments, which the menu never shows (ADR 0131). Every line outside
/// the block, but for Simurvan's own global options, is the admin's.
pub const BLOCK_BEGIN: &str = "# simurvan:begin";
/// Last line of Simurvan's block; the admin's own entries come after it.
pub const BLOCK_END: &str = "# simurvan:end";
/// Marks a global option of Simurvan's that the admin owns, on the line
/// before the admin's value: `# simurvan:admin-owned timeout; Simurvan's
/// value: 0` (or `; Simurvan writes none`). It keeps what Simurvan would
/// write, so taking the option back ([`crate::boot_admin::reset`]) needs
/// nothing but the file.
const OWNED: &str = "# simurvan:admin-owned ";
const OWNED_VALUE: &str = "; Simurvan's value: ";
const OWNED_NONE: &str = "; Simurvan writes none";

/// The comment Simurvan writes at the top of [`CONFIG`].
const HEADER: &str = "\
# Written by simurvan (ADR 0021, ADR 0131). Your own options and menu entries
# go in /etc/simurvan/boot/limine.d/*.conf, which is written into this file
# at every change; an edit made here is moved there. `sudo simurvan boot reset
# <option>` gives an option back to Simurvan. A kernel parameter added to a
# cmdline line of Simurvan's entries is kept (ADR 0029).
";
/// The header of configs written before ADR 0131: Simurvan's, not the
/// admin's, when such a config is read.
const LEGACY_HEADER: [&str; 2] = [
    "# Written by simurvan (ADR 0021). A kernel parameter added to a cmdline",
    "# line is kept; `simurvan update` adds only those Simurvan requires (ADR 0029).",
];

/// The admin's part of [`CONFIG`] (ADR 0131): kept verbatim, written by
/// [`Config::render`] around Simurvan's own lines, never changed by
/// Simurvan. Its source is the drop-in directory
/// ([`crate::boot_admin::DROP_IN`]), inside the snapshot pair, so it rolls
/// back with the system it belongs to.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Admin {
    /// Global lines, each verbatim without its line ending: options (one
    /// Simurvan also writes is then the admin's: [`Admin::owns`]), macro
    /// definitions, comments, blank lines. Those for Simurvan's options
    /// come first, in the order Simurvan writes them ([`Admin::normalized`]).
    pub globals: Vec<String>,
    /// The admin's own menu entries, verbatim, after Simurvan's block.
    pub entries: Vec<String>,
}

impl Admin {
    /// The admin's lines for option `key`.
    #[must_use]
    pub fn lines_for(&self, key: &str) -> Vec<&str> {
        self.globals
            .iter()
            .map(String::as_str)
            .filter(|l| option_of(l).is_some_and(|(k, _)| k == key))
            .collect()
    }

    /// Whether the admin sets option `key`.
    #[must_use]
    pub fn owns(&self, key: &str) -> bool {
        !self.lines_for(key).is_empty()
    }

    /// The options the admin sets, each once, in order.
    #[must_use]
    pub fn options(&self) -> Vec<String> {
        let mut out: Vec<String> = Vec::new();
        for (k, _) in self.globals.iter().filter_map(|l| option_of(l)) {
            if !out.contains(&k) {
                out.push(k);
            }
        }
        out
    }

    /// The canonical form [`Config::render`] and [`Config::parse`] agree
    /// on, and what changed to get there, in words for the admin: a global
    /// option inside an entry (ignored there by Limine) moved above the
    /// entries, and the lines of Simurvan's options first, in Simurvan's
    /// order.
    #[must_use]
    pub fn normalized(&self) -> (Self, Vec<String>) {
        let mut said = Vec::new();
        let mut globals = self.globals.clone();
        let mut entries = Vec::new();
        let mut title = String::new();
        for l in &self.entries {
            if let Some(t) = l.trim().strip_prefix('/') {
                t.trim().clone_into(&mut title);
            }
            match option_of(l) {
                Some((k, _)) if is_global(&k) => {
                    said.push(format!(
                        "`{}` was inside the entry `{title}`, where Limine ignores a global option; it now comes before the entries",
                        l.trim()
                    ));
                    globals.push(l.trim().to_owned());
                }
                _ => entries.push(l.clone()),
            }
        }
        let mut ordered: Vec<String> = Vec::new();
        for k in simurvan_keys() {
            ordered.extend(
                globals
                    .iter()
                    .filter(|l| option_of(l).is_some_and(|(o, _)| o == k))
                    .cloned(),
            );
        }
        ordered.extend(
            globals
                .iter()
                .filter(|l| option_of(l).is_none_or(|(o, _)| !simurvan_keys().any(|k| k == o)))
                .cloned(),
        );
        trim_blank_end(&mut ordered);
        (
            Self {
                globals: ordered,
                entries,
            },
            said,
        )
    }

    /// A drop-in file's text as the admin's part: global lines up to the
    /// first menu entry, entries from there. `name` is for the errors.
    ///
    /// # Errors
    ///
    /// Fails on an option Simurvan cannot let anyone set
    /// ([`refused_option`]) and on a line that would pass for Simurvan's
    /// own marks.
    pub fn from_drop_in(text: &str, name: &str) -> Result<Self, Error> {
        let mut admin = Self::default();
        let mut in_entries = false;
        for (n, line) in split_lines(text).enumerate() {
            let at = || format!("{name} line {}", n + 1);
            if line.trim_start().starts_with("# simurvan:") {
                return Err(Error::Invalid(format!(
                    "{}: lines starting `# simurvan:` are Simurvan's marks in {CONFIG}; take it out of the drop-in",
                    at()
                )));
            }
            if let Some((k, _)) = option_of(line)
                && let Some(why) = refused_option(&k)
            {
                return Err(Error::Invalid(format!("{}: {why}", at())));
            }
            in_entries |= line.trim_start().starts_with('/');
            if in_entries {
                admin.entries.push(line.to_owned());
            } else {
                admin.globals.push(line.to_owned());
            }
        }
        Ok(admin)
    }
}

/// Why option `key` cannot be the admin's, or `None` when it can. The
/// boot default is Simurvan's to set, through the `LoaderEntryDefault` EFI
/// variable (ADR 0021): the fallback slot after an update and the trial of
/// a new kernel depend on it, and Limine reads that variable only while
/// neither of these is set.
#[must_use]
pub fn refused_option(key: &str) -> Option<String> {
    matches!(key, "default_entry" | "remember_last_entry").then(|| format!(
        "`{key}` would decide what boots instead of the LoaderEntryDefault EFI variable, which Simurvan's update fallback and new-kernel trial set (ADR 0021); remove the line"
    ))
}

/// `lines` without the blank lines at their end.
fn trim_blank_end(lines: &mut Vec<String>) {
    while lines.last().is_some_and(|l| l.trim().is_empty()) {
        lines.pop();
    }
}

/// What the files of a kernel are called, on the EFI partition or in a slot.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KernelFiles {
    pub kernel: String,
    pub ucode: Option<String>,
    pub initramfs: String,
    pub fallback_initramfs: Option<String>,
}

impl KernelFiles {
    /// Arch's `linux` package with mkinitcpio's default preset.
    pub fn arch_linux(ucode: Option<&str>) -> Self {
        Self {
            kernel: "vmlinuz-linux".into(),
            ucode: ucode.map(str::to_owned),
            initramfs: "initramfs-linux.img".into(),
            fallback_initramfs: Some("initramfs-linux-fallback.img".into()),
        }
    }
    fn modules(&self, dir: &str, initramfs: &str) -> Vec<String> {
        let at = |n: &str| {
            if dir.is_empty() {
                n.to_owned()
            } else {
                format!("{dir}/{n}")
            }
        };
        self.ucode
            .iter()
            .map(|u| at(u))
            .chain(std::iter::once(at(initramfs)))
            .collect()
    }
    /// Every file, in slot order (kernel, microcode, initramfs).
    pub(crate) fn all(&self) -> Vec<&str> {
        let mut v = vec![self.kernel.as_str()];
        v.extend(self.ucode.as_deref());
        v.push(&self.initramfs);
        v
    }
}

/// The config of ADR 0021: the current kernel, the two slots, the current
/// kernel with its fallback initramfs.
pub fn standard(files: &KernelFiles, cmdline: &str) -> Config {
    let slot = |own: Own, dir: &str| Entry {
        own,
        kernel: format!("{dir}/{}", files.kernel),
        modules: files.modules(dir, &files.initramfs),
        cmdline: cmdline.into(),
        extra: Vec::new(),
    };
    let mut entries = vec![
        Entry {
            own: Own::Current,
            kernel: files.kernel.clone(),
            modules: files.modules("", &files.initramfs),
            cmdline: cmdline.into(),
            extra: Vec::new(),
        },
        slot(Own::PreviousA, SLOT_A),
        slot(Own::PreviousB, SLOT_B),
    ];
    entries.push(Entry {
        own: Own::Trial,
        kernel: files.kernel.clone(),
        modules: files.modules("", &files.initramfs),
        cmdline: format!("{cmdline} {TRIAL_ARGS}"),
        extra: Vec::new(),
    });
    if let Some(fb) = &files.fallback_initramfs {
        entries.push(Entry {
            own: Own::Fallback,
            kernel: files.kernel.clone(),
            modules: files.modules("", fb),
            cmdline: cmdline.into(),
            extra: Vec::new(),
        });
    }
    Config {
        timeout: 0,
        look: false,
        layout: Layout::Menu,
        entries,
        chains: Vec::new(),
        admin: Admin::default(),
    }
}

/// `config` with [`Own::Trial`] put back as [`standard`] writes it: the
/// current entry's kernel and modules, its command line with
/// [`TRIAL_ARGS`], right after the current and slot entries (fourth in a
/// standard config, well inside the list Limine publishes, see
/// [`trial_on_offer`]). `None` when it is there already.
///
/// # Errors
///
/// Fails when the config has no current entry to make it from.
pub fn with_trial_entry(config: &Config) -> Result<Option<Config>, Error> {
    if config.entry(Own::Trial).is_some() {
        return Ok(None);
    }
    let current = config
        .entry(Own::Current)
        .ok_or_else(|| Error::Invalid(format!("{CONFIG} has no `{}` entry", Own::Current)))?;
    let trial = Entry {
        own: Own::Trial,
        kernel: current.kernel.clone(),
        modules: current.modules.clone(),
        cmdline: format!("{} {TRIAL_ARGS}", current.cmdline),
        extra: Vec::new(),
    };
    let mut next = config.clone();
    let at = next
        .entries
        .iter()
        .rposition(|e| [Own::Current, Own::PreviousA, Own::PreviousB].contains(&e.own))
        .map_or(0, |i| i + 1);
    next.entries.insert(at, trial);
    Ok(Some(next))
}

/// Before a one-shot names [`Own::Trial`]: the config must have it, or
/// Limine ignores the one-shot, boots the default slot, and the new kernel
/// never gets its trial (audit SYS-13). A config without it (the first
/// config layout, 81fc615, or a hand-written one) gets it back
/// ([`with_trial_entry`], written by [`write_config`]).
///
/// # Errors
///
/// Fails, with the config as it was, when it cannot be read or written;
/// the caller then sets no one-shot.
/// Returns its identifier in the config as it is then ([`Own::id`]).
fn ensure_trial_entry<E: Exec>(m: &Machine<E>) -> Result<&'static str, Error> {
    let config = read_config(m)?;
    let Some(next) = with_trial_entry(&config)? else {
        return Ok(config.id(Own::Trial));
    };
    write_config(m, &next).map_err(|e| {
        Error::Invalid(format!(
            "{CONFIG} has no `{}` entry, so a one-shot naming it would be ignored, and putting it back failed ({e}); no trial is set, and the kernel from before the update stays the default",
            Own::Trial
        ))
    })?;
    // Read again: the write keeps the layout on the disk while a marker
    // names an entry, but the one-shot must name what is there now.
    Ok(read_config(m)?.id(Own::Trial))
}

impl Config {
    /// With Simurvan's look (the wallpaper must be on the EFI partition).
    #[must_use]
    pub fn with_look(mut self) -> Self {
        self.look = true;
        self
    }

    /// With the other systems found on the machine: the menu waits
    /// [`TIMEOUT_WITH_OTHERS`] seconds when there is one, else none.
    #[must_use]
    pub fn with_chains(mut self, chains: Vec<Chain>) -> Self {
        self.timeout = if chains.is_empty() {
            0
        } else {
            TIMEOUT_WITH_OTHERS
        };
        self.chains = chains;
        self
    }

    /// The text Limine reads: Simurvan's header and global options (the
    /// admin's value in place of Simurvan's for an option the admin owns,
    /// marked), the admin's other global lines, Simurvan's block of
    /// entries between [`BLOCK_BEGIN`] and [`BLOCK_END`], then the admin's
    /// own entries, verbatim (ADR 0131).
    pub fn render(&self) -> String {
        let mut s = String::from(HEADER);
        for key in simurvan_keys() {
            let ours = if key == "timeout" {
                Some(self.timeout.to_string())
            } else {
                LOOK.iter()
                    .find(|(k, _)| *k == key)
                    .filter(|_| self.look)
                    .map(|(_, v)| (*v).to_owned())
            };
            let theirs = self.admin.lines_for(key);
            if theirs.is_empty() {
                if let Some(v) = ours {
                    // An empty value (the branding) without a space after
                    // the colon.
                    let sep = if v.is_empty() { ":" } else { ": " };
                    let _ = writeln!(s, "{key}{sep}{v}");
                }
                continue;
            }
            match ours {
                Some(v) => {
                    let value = OWNED_VALUE.trim_end();
                    let sep = if v.is_empty() { "" } else { " " };
                    let _ = writeln!(s, "{OWNED}{key}{value}{sep}{v}");
                }
                None => {
                    let _ = writeln!(s, "{OWNED}{key}{OWNED_NONE}");
                }
            }
            for l in theirs {
                let _ = writeln!(s, "{l}");
            }
        }
        for l in &self.admin.globals {
            if option_of(l).is_none_or(|(k, _)| !simurvan_keys().any(|o| o == k)) {
                let _ = writeln!(s, "{l}");
            }
        }
        let _ = writeln!(s, "{BLOCK_BEGIN}");
        let mut dir_open = false;
        for e in self.in_menu_order() {
            let comment = e
                .extra
                .iter()
                .find(|l| option_of(l).is_some_and(|(k, _)| k == "comment"))
                .cloned()
                .or_else(|| {
                    e.own
                        .comment(self.layout)
                        .map(|c| format!("    comment: {c}"))
                });
            let (depth, title) = match self.layout {
                Layout::Flat => ("/", e.own.flat()),
                Layout::Menu if e.own.advanced() => ("//", e.own.title()),
                Layout::Menu => ("/", e.own.title()),
            };
            if depth == "//" && !dir_open {
                // Collapsed: Limine draws it as `[+]`, and Enter opens it.
                let _ = write!(s, "\n/{ADVANCED}\n    comment: {ADVANCED_COMMENT}\n");
                dir_open = true;
            }
            let _ = write!(s, "\n{depth}{title}\n");
            if let Some(c) = &comment {
                let _ = writeln!(s, "{c}");
            }
            let _ = write!(s, "    protocol: linux\n    path: boot():/{}\n", e.kernel);
            for m in &e.modules {
                let _ = writeln!(s, "    module_path: boot():/{m}");
            }
            let _ = writeln!(s, "    cmdline: {}", e.cmdline);
            for l in e.extra.iter().filter(|l| Some(*l) != comment.as_ref()) {
                let _ = writeln!(s, "{l}");
            }
        }
        for c in &self.chains {
            let _ = write!(
                s,
                "\n/{}\n    comment: {}\n    protocol: efi\n    path: {}\n",
                c.title, c.comment, c.path
            );
            for l in &c.extra {
                let _ = writeln!(s, "{l}");
            }
        }
        let _ = writeln!(s, "\n{BLOCK_END}");
        for l in &self.admin.entries {
            let _ = writeln!(s, "{l}");
        }
        s
    }

    /// Read a config: Simurvan's options and entries, and the admin's part
    /// kept verbatim ([`Admin`]). Simurvan's entries are known by their
    /// titles and places ([`Own`]), in either [`Layout`] (a config with
    /// both is refused); every other entry is the admin's and comes after
    /// Simurvan's block. A value of one of Simurvan's options
    /// other than Simurvan's own, or a second line for it, is the admin's
    /// (Limine reads the first line, so a value added below Simurvan's
    /// would otherwise do nothing). An option of Simurvan's entries that
    /// Simurvan does not write is kept on that entry. Line endings and
    /// text that is not ASCII come back as they were. A config written
    /// before ADR 0131, without the block's marks, reads the same way.
    ///
    /// # Errors
    ///
    /// Fails on what would break the boot Simurvan sets up, naming the
    /// line: an option that would take the boot default from Simurvan
    /// ([`refused_option`]), a sub-entry under one of Simurvan's entries or
    /// an entry of someone else's in its [`ADVANCED`] directory, a
    /// Simurvan entry without a kernel or with a path that is not a plain
    /// file on the EFI partition, and a `timeout` of Simurvan's that is not
    /// a whole number of seconds.
    #[allow(
        clippy::too_many_lines,
        reason = "one reader for the whole grammar, top to bottom"
    )]
    pub fn parse(text: &str) -> Result<Self, Error> {
        #[derive(PartialEq)]
        enum Part {
            Globals,
            Block,
            Admins,
        }
        struct Raw {
            title: String,
            /// Its own entry, by title and place, and in which layout.
            own: Option<(Own, Layout)>,
            /// Simurvan's [`ADVANCED`] directory itself.
            dir: bool,
            lines: Vec<(usize, String)>,
        }
        let bad = |n: usize, why: &str| Error::Invalid(format!("{CONFIG} line {}: {why}", n + 1));
        let keys: Vec<&str> = simurvan_keys().collect();
        let mut part = Part::Globals;
        let mut marked: Option<String> = None;
        let mut timeout: Option<u32> = None;
        let mut timeout_line: Option<String> = None;
        let mut look = false;
        let mut look_seen: Vec<String> = Vec::new();
        let mut owned: Vec<Vec<String>> = vec![Vec::new(); keys.len()];
        let mut rest: Vec<String> = Vec::new();
        let mut raws: Vec<Raw> = Vec::new();
        let mut in_advanced = false;
        let mut moved: Vec<String> = Vec::new();
        let mut admins: Vec<String> = Vec::new();
        let mut header = HEADER.lines().chain(LEGACY_HEADER).collect::<Vec<_>>();
        for (n, raw) in split_lines(text).enumerate() {
            let line = raw.trim();
            // Anywhere: moved above the entries, an entry's copy would count.
            if let Some(why) = option_of(raw).and_then(|(k, _)| refused_option(&k)) {
                return Err(bad(n, &why));
            }
            if part == Part::Admins {
                admins.push(raw.to_owned());
                continue;
            }
            if part == Part::Globals {
                if line == BLOCK_BEGIN {
                    part = Part::Block;
                    trim_blank_end(&mut rest);
                    continue;
                }
                if let Some(i) = header.iter().position(|h| *h == line) {
                    header.remove(i);
                    continue;
                }
                if let Some(m) = line.strip_prefix(OWNED.trim_end()).map(str::trim) {
                    let (key, ours) = m
                        .split_once(OWNED_VALUE.trim_end())
                        .map(|(k, v)| (k.trim(), Some(v.trim())))
                        .or_else(|| m.strip_suffix(OWNED_NONE).map(|k| (k.trim(), None)))
                        .ok_or_else(|| bad(n, "a `# simurvan:admin-owned` line Simurvan did not write; take it out"))?;
                    if !keys.contains(&key) {
                        return Err(bad(n, &format!("`{key}` is not an option Simurvan writes")));
                    }
                    match (key, ours) {
                        ("timeout", Some(v)) => {
                            timeout = Some(v.parse().map_err(|_| {
                                bad(n, "Simurvan's timeout is not a whole number of seconds")
                            })?);
                        }
                        ("timeout", None) => {
                            return Err(bad(n, "Simurvan always writes a timeout"));
                        }
                        (_, Some(_)) => look = true,
                        (_, None) => {}
                    }
                    marked = Some(key.to_owned());
                    continue;
                }
                if line.starts_with('/') {
                    part = Part::Block;
                    trim_blank_end(&mut rest);
                } else {
                    match option_of(raw) {
                        Some((k, v)) if keys.contains(&k.as_str()) => {
                            let i = keys.iter().position(|o| *o == k).unwrap_or_default();
                            if marked.as_deref() == Some(k.as_str()) {
                                owned[i].push(raw.to_owned());
                            } else if k == "timeout"
                                && timeout.is_none()
                                && timeout_line.is_none()
                                && owned[i].is_empty()
                                && v.parse::<u32>().is_ok()
                            {
                                // Simurvan's, unless it is not the value
                                // Simurvan writes: decided below, once
                                // the other systems are known.
                                timeout_line = Some(raw.to_owned());
                            } else if is_simurvans_look(&k, v)
                                && !look_seen.contains(&k)
                                && owned[i].is_empty()
                            {
                                look = true;
                                look_seen.push(k);
                            } else {
                                owned[i].push(raw.to_owned());
                            }
                        }
                        _ => {
                            marked = None;
                            rest.push(raw.to_owned());
                        }
                    }
                    continue;
                }
            }
            // Simurvan's block, or the entries of a config without its marks.
            if line == BLOCK_END {
                part = Part::Admins;
                continue;
            }
            if line.is_empty() {
                continue;
            }
            if line.starts_with('#') {
                // An admin's comment among Simurvan's entries: kept, above them.
                rest.push(raw.to_owned());
                continue;
            }
            if let Some(title) = line.strip_prefix('/') {
                // Limine's name: after the slashes, an optional `+`
                // (expanded), then blanks.
                let depth = 1 + title.len() - title.trim_start_matches('/').len();
                let name = title.trim_start_matches('/').trim_start_matches('+').trim();
                if depth == 1 && name == ADVANCED {
                    in_advanced = true;
                    // Simurvan's directory: written again from what is in it.
                    raws.push(Raw {
                        title: ADVANCED.to_owned(),
                        own: None,
                        dir: true,
                        lines: vec![(n, raw.to_owned())],
                    });
                    continue;
                }
                if depth == 1 {
                    in_advanced = false;
                }
                let own = if depth == 2 && in_advanced {
                    let own = Own::ALL
                        .into_iter()
                        .find(|o| o.advanced() && o.title() == name)
                        .ok_or_else(|| bad(n, &format!(
                            "`{name}` inside `{ADVANCED}`: that directory is Simurvan's and holds only its own entries; put your entries in /etc/simurvan/boot/limine.d/"
                        )))?;
                    Some((own, Layout::Menu))
                } else if depth == 1 {
                    Own::ALL.into_iter().find_map(|o| {
                        if o.flat() == name {
                            Some((o, Layout::Flat))
                        } else if !o.advanced() && o.title() == name {
                            Some((o, Layout::Menu))
                        } else {
                            None
                        }
                    })
                } else {
                    if in_advanced {
                        return Err(bad(
                            n,
                            &format!(
                                "a sub-entry inside `{ADVANCED}` would make Simurvan's entry there a directory that boots nothing; put your entries in /etc/simurvan/boot/limine.d/"
                            ),
                        ));
                    }
                    let under = raws.last().and_then(|r| r.own);
                    if let Some((o, l)) = under {
                        return Err(bad(
                            n,
                            &format!(
                                "a sub-entry would make Simurvan's entry `{}` a directory that boots nothing; put your entries in /etc/simurvan/boot/limine.d/",
                                o.id(l)
                            ),
                        ));
                    }
                    None
                };
                raws.push(Raw {
                    // A sub-entry keeps a `/` of its own: never one of Simurvan's.
                    title: if depth == 1 || own.is_some() {
                        name.to_owned()
                    } else {
                        title.trim().to_owned()
                    },
                    own,
                    dir: false,
                    lines: vec![(n, raw.to_owned())],
                });
                continue;
            }
            if let Some(r) = raws.last_mut() {
                r.lines.push((n, raw.to_owned()));
            }
        }
        let mut entries = Vec::new();
        let mut chains = Vec::new();
        let mut layouts: Vec<Layout> = Vec::new();
        for r in raws {
            if r.dir {
                // Simurvan's directory: its comment is Simurvan's too.
                continue;
            }
            let opts: Vec<(usize, String, String, String)> = r
                .lines
                .iter()
                .skip(1)
                .filter_map(|(n, l)| option_of(l).map(|(k, v)| (*n, k, v.to_owned(), l.clone())))
                .collect();
            let protocol = opts
                .iter()
                .find(|(_, k, _, _)| k == "protocol")
                .map(|(_, _, v, _)| v.as_str());
            let ours = r.own.is_some() && protocol == Some("linux");
            if let Some((o, Layout::Menu)) = r.own
                && o.advanced()
                && !ours
            {
                return Err(bad(
                    r.lines[0].0,
                    &format!(
                        "Simurvan's entry `{o}` must boot Linux (`protocol: linux`); Simurvan writes it, so put an entry of your own in /etc/simurvan/boot/limine.d/ instead"
                    ),
                ));
            }
            let chain = protocol.is_some_and(|p| matches!(p, "efi" | "efi_chainload" | "uefi"))
                && opts
                    .iter()
                    .find(|(_, k, _, _)| k == "path")
                    .is_some_and(|(_, _, v, _)| chain_path_ok(v));
            if !ours && !chain {
                // The admin's entry: kept whole, after Simurvan's block.
                moved.extend(r.lines.into_iter().map(|(_, l)| l));
                continue;
            }
            let mut seen: Vec<String> = Vec::new();
            let mut extra: Vec<String> = Vec::new();
            let mut path = String::new();
            let mut modules = Vec::new();
            let mut cmdline = String::new();
            let mut comment = String::new();
            for (n, k, v, l) in opts {
                if is_global(&k) {
                    let i = keys.iter().position(|o| *o == k);
                    match i {
                        Some(i) => owned[i].push(l.trim().to_owned()),
                        None => rest.push(l.trim().to_owned()),
                    }
                    continue;
                }
                let first = !seen.contains(&k);
                seen.push(k.clone());
                match k.as_str() {
                    "protocol" if first => {}
                    "path" if first && ours => {
                        path = v
                            .strip_prefix("boot():/")
                            .filter(|p| !p.is_empty() && !p.contains('#') && !p.starts_with('/'))
                            .map(str::to_owned)
                            .ok_or_else(|| {
                                bad(n, &format!("the kernel of Simurvan's entry `{}` must be `boot():/<file>` on the EFI partition, without a hash; Simurvan writes this line, so put an entry of your own in /etc/simurvan/boot/limine.d/ instead", r.title))
                            })?;
                    }
                    "path" if first => path = v,
                    "module_path" if ours => modules.push(
                        v.strip_prefix("boot():/")
                            .filter(|p| !p.is_empty() && !p.contains('#') && !p.starts_with('/'))
                            .map(str::to_owned)
                            .ok_or_else(|| {
                                bad(n, &format!("a module of Simurvan's entry `{}` must be `boot():/<file>` on the EFI partition, without a hash; Simurvan writes this line, so put an entry of your own in /etc/simurvan/boot/limine.d/ instead", r.title))
                            })?,
                    ),
                    "cmdline" if first && ours => cmdline = v,
                    "comment" if first && !ours => comment = v,
                    "comment" if first && r.own.is_some_and(|(o, _)| o.is_own_comment(&v)) => {}
                    "comment" if first => extra.insert(0, l),
                    _ => extra.push(l),
                }
            }
            if let Some((own, layout)) = r.own.filter(|_| ours) {
                if path.is_empty() {
                    return Err(Error::Invalid(format!(
                        "{CONFIG}: Simurvan's entry `{}` has no kernel (`path`); a rollback (`sudo simurvan rollback --list`, then `sudo simurvan rollback N`) or the installer's repair writes it again",
                        r.title
                    )));
                }
                if !layouts.contains(&layout) {
                    layouts.push(layout);
                }
                entries.push(Entry {
                    own,
                    kernel: path,
                    modules,
                    cmdline,
                    extra,
                });
            } else {
                chains.push(Chain {
                    title: r.title,
                    path,
                    comment,
                    extra,
                });
            }
        }
        let wants = if chains.is_empty() {
            0
        } else {
            TIMEOUT_WITH_OTHERS
        };
        let timeout = match (timeout, timeout_line) {
            (Some(t), Some(l)) => {
                owned[0].insert(0, l);
                t
            }
            (Some(t), None) => t,
            (None, Some(l)) if option_of(&l).is_some_and(|(_, v)| v.parse() == Ok(wants)) => wants,
            (None, Some(l)) => {
                owned[0].insert(0, l);
                wants
            }
            (None, None) => wants,
        };
        let layout = match layouts.as_slice() {
            [] => Layout::Menu,
            [one] => *one,
            _ => {
                return Err(Error::Invalid(format!(
                    "{CONFIG} has Simurvan's entries both as plain identifiers (`{}`) and in its menu (`{}`, `{ADVANCED}`); which of them the boot variables name cannot be told: restore {CONFIG_PREV} or run the installer's repair",
                    Own::Current.flat(),
                    Own::Current.title()
                )));
            }
        };
        let mut globals: Vec<String> = owned.into_iter().flatten().collect();
        globals.extend(rest);
        moved.extend(admins);
        Ok(Self {
            timeout,
            look,
            layout,
            entries,
            chains,
            admin: Admin {
                globals,
                entries: moved,
            },
        })
    }

    /// Problems that would stop a boot, checked against the files on the
    /// EFI partition `esp`: another system's title that Limine would not
    /// read back ([`menu_title_ok`]), a title or an entry twice, a file
    /// missing or empty, no entries.
    pub fn problems(&self, esp: &Path) -> Vec<String> {
        let mut out = Vec::new();
        if self.entries.is_empty() {
            out.push("no entries".to_owned());
        }
        let mut seen = std::collections::BTreeSet::new();
        if self.look {
            match std::fs::metadata(esp.join(WALLPAPER)) {
                Ok(md) if md.is_file() && md.len() > 0 => {}
                _ => out.push(format!("the wallpaper {WALLPAPER} is missing or empty")),
            }
        }
        for e in &self.entries {
            seen.insert(e.own.title());
            seen.insert(e.own.flat());
        }
        seen.insert(ADVANCED);
        for c in &self.chains {
            if !menu_title_ok(&c.title) {
                out.push(format!(
                    "entry title `{}` is not one line of plain text Limine reads back",
                    c.title
                ));
            }
            if !seen.insert(c.title.as_str()) {
                out.push(format!("entry `{}` appears twice", c.title));
            }
            if !chain_path_ok(&c.path) {
                out.push(format!(
                    "entry `{}`: `{}` is not a loader on a partition",
                    c.title, c.path
                ));
            }
            if c.comment.contains('\n') || c.comment.is_empty() {
                out.push(format!("entry `{}`: the comment must be one line", c.title));
            }
        }
        let mut owns = std::collections::BTreeSet::new();
        for e in &self.entries {
            let title = e.own.id(self.layout);
            if !owns.insert(e.own) {
                out.push(format!("entry `{title}` appears twice"));
            }
            if e.cmdline.contains('\n') {
                out.push(format!("entry `{title}`: command line has a line break"));
            }
            for f in std::iter::once(&e.kernel).chain(&e.modules) {
                match std::fs::metadata(esp.join(f)) {
                    Ok(md) if md.is_file() && md.len() > 0 => {}
                    Ok(_) => out.push(format!("entry `{title}`: {f} is empty or not a file")),
                    Err(_) => out.push(format!("entry `{title}`: {f} is missing")),
                }
            }
        }
        out
    }

    /// Simurvan's entry `own`, when the config has it.
    #[must_use]
    pub fn entry(&self, own: Own) -> Option<&Entry> {
        self.entries.iter().find(|e| e.own == own)
    }

    /// The entry the Boot Loader Interface identifier `id` names in this
    /// config: only an identifier of its own [`Layout`] does, as for Limine.
    #[must_use]
    pub fn entry_by_id(&self, id: &str) -> Option<&Entry> {
        self.entries.iter().find(|e| e.own.id(self.layout) == id)
    }

    /// The title `own` has in this config's text: its readable title in
    /// [`Layout::Menu`], its identifier in [`Layout::Flat`]. What Simurvan
    /// says about an entry of the file names it so.
    #[must_use]
    pub const fn title_of(&self, own: Own) -> &'static str {
        match self.layout {
            Layout::Flat => own.flat(),
            Layout::Menu => own.title(),
        }
    }

    /// The identifier the Boot Loader Interface variables carry for `own`
    /// in this config ([`Own::id`]).
    #[must_use]
    pub const fn id(&self, own: Own) -> &'static str {
        own.id(self.layout)
    }

    /// Simurvan's entries in the order Limine lists them: in
    /// [`Layout::Menu`] those on top first, then those in [`ADVANCED`],
    /// each group as [`Config::entries`] has it.
    fn in_menu_order(&self) -> impl Iterator<Item = &Entry> {
        let menu = self.layout == Layout::Menu;
        let top = self
            .entries
            .iter()
            .filter(move |e| !menu || !e.own.advanced());
        let inside = self
            .entries
            .iter()
            .filter(move |e| menu && e.own.advanced());
        top.chain(inside)
    }

    /// Whether Simurvan's [`Own::Current`], the entry every boot starts
    /// unless a trial or a fallback is on, names the root to mount
    /// (`root=`). Without it the initramfs waits for a root that never
    /// comes: no write of Simurvan's takes it out, and an update does not
    /// start on a machine whose entry lacks it (ADR 0131, the boot path is
    /// critical whoever changed it).
    #[must_use]
    pub fn names_the_root(&self) -> bool {
        self.entry(Own::Current).is_some_and(|e| {
            e.cmdline
                .split_whitespace()
                .any(|w| w.strip_prefix("root=").is_some_and(|v| !v.is_empty()))
        })
    }
}

/// The [`Layout`] a write of [`CONFIG`] takes (ADR 0178). A boot variable
/// or a marker that names one of Simurvan's entries names it in the
/// layout on the disk, and Limine finds an entry only by its own layout's
/// identifier: one named in the other boots the first entry instead, the
/// current kernel, even while a fallback must start. So the config changes
/// layout only while nothing names an entry ([`names_an_entry`]): then
/// [`Layout::Menu`]. While something does, it keeps the layout on the disk
/// (or `asked`, when there is none to read). A config written for another
/// root (`admin` is not the running one: a rollback) is [`Layout::Flat`],
/// which every Simurvan reads, so a restored system from before ADR 0178
/// still finds its entries; its boot check gives it the menu once it knows
/// it ([`settle_menu`]).
fn layout_to_write<E: Exec>(
    m: &Machine<E>,
    admin: &Path,
    on_disk: Option<Layout>,
    asked: Layout,
) -> Layout {
    if admin != m.root.as_path() {
        Layout::Flat
    } else if !names_an_entry(m) {
        Layout::Menu
    } else {
        on_disk.unwrap_or(asked)
    }
}

/// Whether a boot variable or a marker on the EFI partition names one of
/// Simurvan's entries: `LoaderEntryDefault` or `LoaderEntryOneShot` (in
/// either layout), or an update armed ([`ARMED`]) or a trial waiting
/// ([`TRIAL`]). A variable that cannot be read is taken to name one.
fn names_an_entry<E: Exec>(m: &Machine<E>) -> bool {
    let esp = m.path(ESP);
    let vars = EfiVars::of(m);
    let names = |name: &str| {
        let file = vars.file(name);
        file.exists() && vars.get(name).is_none_or(|v| Own::from_id(&v).is_some())
    };
    esp.join(ARMED).exists()
        || esp.join(TRIAL).exists()
        || names("LoaderEntryDefault")
        || names("LoaderEntryOneShot")
}

/// Give a config written before ADR 0178 Simurvan's menu: written again in
/// [`Layout::Menu`] when nothing names an entry ([`layout_to_write`]),
/// under the update lock. Run by the boot check after the kernel's
/// verdict, which is what leaves nothing named once a trial is blessed.
/// Returns whether it wrote; nothing on a machine without Limine's config,
/// one already in the menu, or while a finished rollback waits for the
/// restart (the config is then the restored root's).
///
/// # Errors
///
/// Fails when the config cannot be read or written; it is then as it was,
/// and still boots.
pub fn settle_menu<E: Exec>(m: &Machine<E>) -> Result<bool, Error> {
    if !configured(m) || crate::rollback::refuse_if_reboot_pending(m).is_err() {
        return Ok(false);
    }
    let _lock = crate::update::wait_lock(m)?;
    let config = read_config(m)?;
    if config.layout == Layout::Menu || names_an_entry(m) {
        return Ok(false);
    }
    write_config(m, &config)?;
    Ok(true)
}

/// Read and parse the machine's config.
///
/// # Errors
///
/// Fails when it is missing or holds what would break Simurvan's boot
/// ([`Config::parse`]).
pub fn read_config<E: Exec>(m: &Machine<E>) -> Result<Config, Error> {
    let p = m.path(ESP).join(CONFIG);
    let text = std::fs::read_to_string(&p).map_err(io_err(&p))?;
    Config::parse(&text)
}

/// Where Limine keeps an enrolled config checksum in its EFI binary: this
/// mark, then the checksum's hex digits, all `0` while none is enrolled
/// (Limine's `common/lib/config.c`, `limine enroll-config`).
const B2SUM_MARK: &[u8] = b"++CONFIG_B2SUM_SIGNATURE++";
/// The longest checksum slot after [`B2SUM_MARK`]: 128 hex digits for a
/// `BLAKE2b` checksum, 256 in a Limine whose slot also takes `BLAKE3`
/// (`common/crypt/hash.c`, `HASH_MAX_HEX_CHARS`).
const B2SUM_SLOT: usize = 256;

/// Whether the checksum slot after [`B2SUM_MARK`] holds an enrolled
/// checksum: like Limine's `hash_enrolled_empty`, any digit that is not
/// `0` (a checksum may well start with one).
fn slot_enrolled(slot: &[u8]) -> bool {
    slot.iter()
        .take(B2SUM_SLOT)
        .take_while(|b| b.is_ascii_hexdigit())
        .any(|b| *b != b'0')
}

/// The Limine binary on the EFI partition that has a config checksum
/// enrolled, if one has: that Limine panics ("CHECKSUM MISMATCH FOR CONFIG
/// FILE") at the first byte of the config that changes.
#[must_use]
pub fn enrolled_config_hash<E: Exec>(m: &Machine<E>) -> Option<String> {
    let esp = m.path(ESP);
    [limine_primary(m.arch), limine_removable(m.arch)]
        .into_iter()
        .find(|rel| {
            std::fs::read(esp.join(rel)).is_ok_and(|bin| {
                bin.windows(B2SUM_MARK.len())
                    .position(|w| w == B2SUM_MARK)
                    .and_then(|i| bin.get(i + B2SUM_MARK.len()..))
                    .is_some_and(slot_enrolled)
            })
        })
}

/// Refuse to change a config a Limine binary checks against an enrolled
/// checksum (ADR 0131): the next boot would stop at Limine's panic.
/// Enrolling the new checksum would change the binary, which breaks its
/// Secure Boot signature, and Simurvan holds no key to sign it again, so
/// the admin who enrolled it decides.
pub(crate) fn refuse_enrolled_hash<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    match enrolled_config_hash(m) {
        Some(bin) => Err(Error::Invalid(format!(
            "{bin} on the EFI partition has a config checksum enrolled (limine enroll-config), so any change to {CONFIG} would stop the next boot at Limine's checksum panic; Simurvan changed nothing and does not enroll a new checksum, which would change the binary and break its Secure Boot signature (ADR 0131). To let Simurvan write the boot menu again, put back Limine's binary without a checksum (sudo cp {shipped} {ESP}/{bin}; sign it again first if your firmware checks your own Secure Boot key), then run the command again; until then every command that writes the boot menu, `simurvan update` included, stops here before changing anything",
            shipped = limine_shipped(m.arch)
        ))),
        None => Ok(()),
    }
}

/// Write `config` as the machine's config, after checking it: it must parse
/// back to itself and name only files that exist and are not empty. The
/// current config is kept as [`CONFIG_PREV`] first. The admin's part is
/// the drop-ins' ([`crate::boot_admin::current`]), whatever `config` holds,
/// after a hand edit of the current config is kept among them (ADR 0131).
///
/// FAT has no atomic replace (ADR 0010): the new text is written beside,
/// synced, and renamed over, then synced again under its name. This runs
/// at install, at migration, at `simurvan boot config`, at a rollback
/// ([`crate::state::after_rollback`]), and inside `simurvan update` when a
/// state fact changes the entries ([`crate::state::converge`], whose undo
/// writes the kept config back). The slot entries are in this same file,
/// so a power cut during that rename can leave a config that boots
/// nothing; [`KNOWN_GOOD_CONFIG`], which no update writes, is the way back
/// then (ADR 0059; audit SYS-05).
///
/// # Errors
///
/// Fails, leaving the current config in place, when the config does not
/// check out or a write before the rename fails. When the file read back
/// after the rename differs from what was written, the new config is
/// already in place and the error says so; the one before it is
/// [`CONFIG_PREV`].
pub fn write_config<E: Exec>(m: &Machine<E>, config: &Config) -> Result<(), Error> {
    write_config_for(m, config, &m.root)
}

/// [`write_config`] with the admin's part from the drop-ins of the root at
/// `admin` ([`crate::boot_admin::current_for`]): a rollback writes the
/// restored root's while the replaced one runs (ADR 0131 d9).
///
/// # Errors
///
/// As [`write_config`].
pub fn write_config_for<E: Exec>(
    m: &Machine<E>,
    config: &Config,
    admin: &Path,
) -> Result<(), Error> {
    refuse_enrolled_hash(m)?;
    let path = m.path(ESP).join(CONFIG);
    // What is on the disk now, to tell at the rename whether someone saved
    // the file meanwhile (ADR 0131): their edit is then not overwritten.
    let seen = std::fs::read(&path).ok();
    let on_disk = seen
        .as_deref()
        .and_then(|b| std::str::from_utf8(b).ok())
        .and_then(|t| Config::parse(t).ok())
        .map(|c| c.layout);
    let layout = layout_to_write(m, admin, on_disk, config.layout);
    let (admin, _) = crate::boot_admin::current_for(m, admin)?;
    let mut config = Config {
        layout,
        admin,
        ..config.clone()
    };
    // Limine lists the entries on top before its directory's: the order
    // the config reads back in.
    let order: Vec<Entry> = config.in_menu_order().cloned().collect();
    config.entries = order;
    let config = &config;
    let esp = m.path(ESP);
    let text = config.render();
    if Config::parse(&text)? != *config {
        return Err(Error::Invalid(
            "the config does not read back as written".into(),
        ));
    }
    let mut problems = config.problems(&esp);
    let had_root = seen
        .as_deref()
        .and_then(|b| std::str::from_utf8(b).ok())
        .and_then(|t| Config::parse(t).ok())
        .is_some_and(|c| c.names_the_root());
    if had_root && !config.names_the_root() {
        problems.push(format!(
            "entry `{}` would no longer name the root (`root=`) it has now",
            Own::Current
        ));
    }
    if !problems.is_empty() {
        return Err(Error::Invalid(format!(
            "refusing to write {CONFIG}: {}",
            problems.join("; ")
        )));
    }
    if path.exists() {
        let prev = esp.join(CONFIG_PREV);
        crate::fail_point("limine.config:prev")?;
        let tmp = crate::boot::stage(&path, &prev)?;
        std::fs::rename(&tmp, &prev).map_err(io_err(&prev))?;
        crate::settle_rename(&prev).map_err(io_err(&prev))?;
    }
    crate::fail_point("limine.config:before-rename")?;
    if std::fs::read(&path).ok() != seen {
        return Err(Error::Busy(format!(
            "{CONFIG} was saved by someone else while Simurvan was writing it; nothing was written over it. Run the command again: the edit is then kept in {}",
            crate::boot_admin::DROP_IN
        )));
    }
    crate::fail_point("limine.config:write")?;
    crate::write_atomic(&path, text.as_bytes())?;
    // What was written, recorded only now: a hand edit is told from
    // Simurvan's write by it (ADR 0131). A record left from before (the
    // write failed, or a cut came first) makes the next write read the
    // config as edited and keep the admin's part it holds, which is the
    // drop-ins' again: nothing is lost or brought back.
    crate::boot_admin::record_written(m, &text)?;
    // The look's colours and its picture go together (ADR 0176): the
    // wallpaper the package ships, on the EFI partition with the config.
    // Best effort: the copy there is still a picture Limine shows.
    if config.look {
        let _ = place_wallpaper(m);
    }
    // Read it back from the disk: what Limine will see. The rename is done,
    // so whatever went wrong, the new file is what Limine reads now.
    let differs = match std::fs::read_to_string(&path) {
        Ok(back) if back == text => crate::fail_point("limine.config:read-back")
            .err()
            .map(|e| e.to_string()),
        Ok(_) => Some("it reads back different from what was written".to_owned()),
        Err(e) => Some(format!("it cannot be read back: {e}")),
    };
    match differs {
        None => Ok(()),
        Some(why) => Err(Error::Invalid(format!(
            "the new {CONFIG} is already in place, but {why}; the config before it is kept as {CONFIG_PREV}"
        ))),
    }
}

/// GPT partition type of an EFI system partition.
pub const ESP_TYPE: &str = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b";

/// `name` in `dir`, ignoring case as FAT does.
fn find_ci(dir: &Path, name: &str) -> Option<PathBuf> {
    std::fs::read_dir(dir).ok()?.flatten().find_map(|e| {
        e.file_name()
            .to_str()
            .is_some_and(|n| n.eq_ignore_ascii_case(name))
            .then(|| e.path())
    })
}

/// The other systems on one EFI partition, mounted at `root` (a path on
/// the machine), as [`Chain`]s on partition `partuuid`: Microsoft's boot
/// manager, then each other loader directory under `/EFI` (shim, GRUB or
/// systemd-boot, by their names for `arch`: `shimx64.efi`, `grubaa64.efi`,
/// [`Arch::other_loaders`]), never `BOOT` (the removable copy of whichever
/// system put it there) or Simurvan's own.
fn loaders_on(arch: Arch, dir: &Path, partuuid: &str) -> Vec<Chain> {
    let mut out = Vec::new();
    let Some(efi) = find_ci(dir, "EFI") else {
        return out;
    };
    // Paths as the partition spells them: Limine matches a name longer
    // than 8.3 case sensitively (CONFIG.md, "Paths").
    let name_of = |p: &Path| {
        p.file_name()
            .and_then(|n| n.to_str())
            .unwrap_or_default()
            .to_owned()
    };
    let efi_name = name_of(&efi);
    let at = |rel: &str| format!("guid({partuuid}):/{efi_name}/{rel}");
    if let Some(ms) = find_ci(&efi, "Microsoft")
        && let Some(boot) = find_ci(&ms, "Boot")
        && let Some(f) = find_ci(&boot, "bootmgfw.efi")
        && f.is_file()
    {
        out.push(Chain {
            title: MICROSOFT_TITLE.into(),
            path: at(&format!(
                "{}/{}/{}",
                name_of(&ms),
                name_of(&boot),
                name_of(&f)
            )),
            comment: "Microsoft Boot Manager".into(),
            extra: Vec::new(),
        });
    }
    let mut dirs: Vec<(String, PathBuf)> = std::fs::read_dir(&efi)
        .map(|r| {
            r.flatten()
                .filter(|e| e.path().is_dir())
                .filter_map(|e| e.file_name().to_str().map(|n| (n.to_owned(), e.path())))
                .collect()
        })
        .unwrap_or_default();
    dirs.sort();
    for (name, d) in dirs {
        let lower = name.to_ascii_lowercase();
        if matches!(lower.as_str(), "boot" | "microsoft" | "simurvan") {
            continue;
        }
        let ident: String = lower
            .chars()
            .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
            .collect();
        if ident.trim_matches('-').is_empty()
            || !name.chars().all(|c| c.is_ascii_graphic() && c != '\\')
        {
            continue;
        }
        for loader in arch.other_loaders() {
            if let Some(f) = find_ci(&d, loader).filter(|f| f.is_file()) {
                let file = f
                    .file_name()
                    .and_then(|n| n.to_str())
                    .unwrap_or(loader)
                    .to_owned();
                out.push(Chain {
                    title: system_title(&name),
                    path: at(&format!("{name}/{file}")),
                    comment: name.clone(),
                    extra: Vec::new(),
                });
                break;
            }
        }
    }
    out
}

/// What [`other_systems`] found: the other systems, and the EFI
/// partitions it could not look into.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Others {
    /// The systems found, then, in their partition's place, the menu
    /// entries kept for a partition that could not be looked into.
    pub chains: Vec<Chain>,
    /// Each EFI partition that could not be looked into: the caller says
    /// so (ADR 0062 decision 5).
    pub unread: Vec<Unread>,
}

/// An EFI partition [`other_systems`] could not look into.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Unread {
    /// The device lsblk lists (`/dev/nvme0n1p1`).
    pub device: String,
    /// Why: mount's first line, or what lsblk shows instead of an EFI
    /// partition with a vfat file system.
    pub why: String,
    /// What the menu says about each entry kept for it (`Microsoft Boot Manager`), since
    /// the partition is still on the machine (ADR 0062 decision 6). Empty
    /// when the menu had none: a system on it is in no menu.
    pub kept: Vec<String>,
}

impl std::fmt::Display for Unread {
    /// `<device> (<why>)`.
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{} ({})", self.device, self.why)
    }
}

/// What the menu calls Microsoft's boot manager (ADR 0178): the name of
/// its system, as people know it. The one place the tree writes it
/// (`tests/no_foreign_os_names_test.sh` allows this line by name).
pub const MICROSOFT_TITLE: &str = "Windows";

/// What the menu calls the system whose loader is in `/EFI/<dir>` (ADR
/// 0178): the directory's own name, its first letter a capital and `_` a
/// space (a distribution names its directory after itself), but for the
/// loaders known by another spelling; `Other system` when that would not
/// be a title Limine reads back ([`menu_title_ok`]).
#[must_use]
pub fn system_title(dir: &str) -> String {
    const KNOWN: [(&str, &str); 4] = [
        ("arch", "Arch Linux"),
        ("grub", "GRUB"),
        ("refind", "rEFInd"),
        ("systemd", "systemd-boot"),
    ];
    if let Some((_, t)) = KNOWN.iter().find(|(d, _)| d.eq_ignore_ascii_case(dir)) {
        return (*t).to_owned();
    }
    let mut t = dir.replace('_', " ");
    if let Some(first) = t.get_mut(..1) {
        first.make_ascii_uppercase();
    }
    if menu_title_ok(&t) && t != ADVANCED {
        t
    } else {
        "Other system".to_owned()
    }
}

/// Add `c` to `chains` unless an entry already boots the same loader; a
/// title already taken gets ` (2)`, ` (3)`...
fn push_chain(chains: &mut Vec<Chain>, mut c: Chain) {
    if chains.iter().any(|x| x.path.eq_ignore_ascii_case(&c.path)) {
        return;
    }
    let base = c.title.clone();
    let mut n = 1;
    while chains.iter().any(|x| x.title == c.title) {
        n += 1;
        c.title = format!("{base} ({n})");
    }
    chains.push(c);
}

/// Every other system on the machine (ADR 0023 decision 3): each EFI
/// partition except Simurvan's own (`own_partuuid`) is looked into, where
/// it is already mounted or else mounted read-only under `scratch` for the
/// look and unmounted again; nothing on it is written. A partition that
/// cannot be mounted never stops an install or a config write and is named
/// in [`Others::unread`]. `menu` is the config's other systems as they are:
/// the entries on a partition lsblk still lists but that cannot be looked
/// into (it does not mount, or lsblk no longer reads it as an EFI
/// partition with a vfat file system) are kept as they were, in its place
/// (ADR 0062 decision 6); an entry whose partition lsblk no longer lists
/// goes. Titles stay unique (` (2)`, ` (3)`...) and no loader is listed twice.
///
/// # Errors
///
/// Fails only when lsblk cannot list the partitions.
pub fn other_systems<E: Exec>(
    m: &Machine<E>,
    own_partuuid: Option<&str>,
    scratch: &str,
    menu: &[Chain],
) -> Result<Others, Error> {
    let out = m.exec.output(
        "lsblk",
        &[
            "-J",
            "-l",
            "-o",
            "PATH,PARTTYPE,PARTUUID,FSTYPE,MOUNTPOINTS",
        ],
    )?;
    let l: serde_json::Value = serde_json::from_str(&out)
        .map_err(|e| Error::Invalid(format!("cannot read lsblk's output: {e}")))?;
    let devs = l
        .get("blockdevices")
        .and_then(serde_json::Value::as_array)
        .ok_or_else(|| Error::Invalid("lsblk printed no blockdevices".into()))?;
    let field = |d: &serde_json::Value, k: &str| {
        d.get(k)
            .and_then(serde_json::Value::as_str)
            .map(str::to_owned)
    };
    let own = own_partuuid.map(str::to_ascii_lowercase);
    let mut chains: Vec<Chain> = Vec::new();
    let mut unread: Vec<Unread> = Vec::new();
    // A partition that cannot be looked into keeps the entries the menu
    // has on it, and is named with what the menu says about them.
    let mut keep = |chains: &mut Vec<Chain>, device: String, why: String, uuid: &str| {
        let on_it: Vec<&Chain> = menu
            .iter()
            .filter(|c| c.partuuid().as_deref() == Some(uuid))
            .collect();
        let kept = on_it.iter().map(|c| c.comment.clone()).collect();
        for c in on_it {
            push_chain(chains, c.clone());
        }
        unread.push(Unread { device, why, kept });
    };
    for (i, d) in devs.iter().enumerate() {
        let is_esp = field(d, "parttype").is_some_and(|t| t.eq_ignore_ascii_case(ESP_TYPE));
        let (Some(path), Some(uuid)) = (
            field(d, "path"),
            field(d, "partuuid").map(|u| u.to_ascii_lowercase()),
        ) else {
            continue;
        };
        if own.as_deref() == Some(uuid.as_str()) {
            continue;
        }
        let fstype = field(d, "fstype");
        if !is_esp || fstype.as_deref() != Some("vfat") {
            // Not an EFI partition to look into. Said only when the menu
            // boots a system from it: it was one, and still is on the
            // machine (ADR 0062 decision 6).
            if menu
                .iter()
                .any(|c| c.partuuid().as_deref() == Some(uuid.as_str()))
            {
                let why = match (is_esp, fstype) {
                    (false, _) => "lsblk no longer shows it as an EFI partition".to_owned(),
                    (true, None) => "lsblk sees no file system on it".to_owned(),
                    (true, Some(t)) => format!("lsblk sees a {t} file system on it, not vfat"),
                };
                keep(&mut chains, path, why, &uuid);
            }
            continue;
        }
        let mounted = d
            .get("mountpoints")
            .and_then(serde_json::Value::as_array)
            .and_then(|a| {
                a.iter()
                    .filter_map(serde_json::Value::as_str)
                    .find(|x| !x.is_empty())
            })
            .map(str::to_owned);
        let (dir, ours) = if let Some(mp) = mounted {
            (mp, false)
        } else {
            let d = format!("{scratch}/{i}");
            let mounted = m.exec.output("mkdir", &["-p", &d]).and_then(|_| {
                m.exec.output(
                    "mount",
                    &["-t", "vfat", "-o", "ro,nosuid,nodev,noexec", &path, &d],
                )
            });
            if let Err(e) = mounted {
                let why = e.to_string();
                let why = why
                    .lines()
                    .find(|l| !l.trim().is_empty())
                    .unwrap_or("mount failed without a message")
                    .trim()
                    .to_owned();
                keep(&mut chains, path, why, &uuid);
                continue;
            }
            (d, true)
        };
        for c in loaders_on(m.arch, &m.path(&dir), &uuid) {
            push_chain(&mut chains, c);
        }
        if ours {
            let _ = m.exec.output("umount", &[&dir]);
        }
    }
    Ok(Others { chains, unread })
}

/// Put Simurvan's wallpaper on the EFI partition when the package ships one
/// and the copy there differs. Returns whether it is there now.
///
/// # Errors
///
/// Fails when the copy cannot be written.
pub fn place_wallpaper<E: Exec>(m: &Machine<E>) -> Result<bool, Error> {
    let src = m.path(WALLPAPER_SHIPPED);
    let dst = m.path(ESP).join(WALLPAPER);
    let Ok(want) = std::fs::read(&src) else {
        return Ok(dst.is_file());
    };
    if want.is_empty() {
        return Ok(dst.is_file());
    }
    if std::fs::read(&dst).ok().as_deref() != Some(want.as_slice()) {
        if let Some(d) = dst.parent() {
            std::fs::create_dir_all(d).map_err(io_err(d))?;
        }
        crate::write_atomic(&dst, &want)?;
    }
    Ok(true)
}

/// Write the config again from what it is now (ADR 0023): the same
/// Simurvan entries, Simurvan's look when its wallpaper is on the EFI
/// partition, and the other systems found on the machine now (one added
/// since the install shows up, one whose partition is gone goes, one whose
/// partition is still there but cannot be looked into stays as it was:
/// ADR 0062 decision 6). Returns whether the config changed, and the EFI
/// partitions that could not be looked into ([`Others::unread`]).
/// `simurvan boot config` runs it.
///
/// # Errors
///
/// Fails, leaving the config as it was, when it cannot be read or the new
/// one does not check out. Refused while a finished rollback waits for the
/// restart: the menu would be the old root's (ADR 0100, audit RX-SY-11).
pub fn refresh_config<E: Exec>(m: &Machine<E>, scratch: &str) -> Result<Refresh, Error> {
    crate::rollback::refuse_if_reboot_pending(m)?;
    let p = m.path(ESP).join(CONFIG);
    let text = std::fs::read_to_string(&p).map_err(io_err(&p))?;
    let now = Config::parse(&text)?;
    let look = place_wallpaper(m)?;
    let own = m
        .exec
        .output("findmnt", &["-n", "-o", "PARTUUID", ESP])
        .ok()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty());
    let Others { mut chains, unread } = other_systems(m, own.as_deref(), scratch, &now.chains)?;
    // Options the admin added to a system still found stay with it.
    for c in &mut chains {
        if let Some(was) = now.chains.iter().find(|w| w.path == c.path) {
            c.extra.clone_from(&was.extra);
        }
    }
    let mut next = Config {
        timeout: 0,
        look,
        // The menu when nothing names an entry; else the layout as it is.
        layout: layout_to_write(m, &m.root, Some(now.layout), now.layout),
        entries: now.entries.clone(),
        chains: Vec::new(),
        admin: now.admin.clone(),
    }
    .with_chains(chains);
    if !look {
        next.look = false;
    }
    // A config in the look before ADR 0176 reads as Simurvan's look, the
    // same Config: written again, in the night. (A value of that look the
    // admin set again is theirs and stays, written as it is: no rewrite.)
    let old_look = next.look && has_look_before(&text) && now.render() != text;
    let changed = next != now || old_look;
    if changed {
        write_config(m, &next)?;
    }
    Ok(Refresh { changed, unread })
}

/// What [`refresh_config`] did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Refresh {
    /// Whether the config was written again.
    pub changed: bool,
    /// The EFI partitions that could not be looked into for other systems.
    pub unread: Vec<Unread>,
}

/// The Boot Loader Interface variables, read and written in efivarfs.
#[derive(Debug, Clone)]
pub struct EfiVars {
    pub dir: PathBuf,
}

/// Non-volatile, boot service and runtime access.
const ATTRS: [u8; 4] = [7, 0, 0, 0];

impl EfiVars {
    pub fn of<E: Exec>(m: &Machine<E>) -> Self {
        Self {
            dir: m.path(EFIVARS),
        }
    }
    fn file(&self, name: &str) -> PathBuf {
        self.dir.join(format!("{name}-{LOADER_GUID}"))
    }
    /// A string variable (UTF-16LE, NUL terminated), or `None` when unset.
    pub fn get(&self, name: &str) -> Option<String> {
        let bytes = std::fs::read(self.file(name)).ok()?;
        let data = bytes.get(4..)?;
        let units: Vec<u16> = data
            .as_chunks::<2>()
            .0
            .iter()
            .map(|c| u16::from_le_bytes(*c))
            .take_while(|&u| u != 0)
            .collect();
        String::from_utf16(&units).ok()
    }
    /// A list variable (UTF-16LE strings, each NUL terminated, one after
    /// the other, as `LoaderEntries`): `Ok(None)` when unset.
    ///
    /// # Errors
    ///
    /// Fails when it is set but cannot be read, or is not whole UTF-16
    /// strings: a value that cannot be trusted is never read as a list.
    pub fn get_list(&self, name: &str) -> Result<Option<Vec<String>>, Error> {
        let f = self.file(name);
        let bytes = match std::fs::read(&f) {
            Ok(b) => b,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(io_err(&f)(e)),
        };
        let garbled = || {
            Error::Invalid(format!(
                "EFI variable {name} is not a list of UTF-16 strings"
            ))
        };
        let (units, rest) = bytes.get(4..).ok_or_else(garbled)?.as_chunks::<2>();
        if !rest.is_empty() {
            return Err(garbled());
        }
        let units: Vec<u16> = units.iter().map(|c| u16::from_le_bytes(*c)).collect();
        units
            .split(|&u| u == 0)
            .filter(|s| !s.is_empty())
            .map(|s| String::from_utf16(s).map_err(|_| garbled()))
            .collect::<Result<Vec<_>, _>>()
            .map(Some)
    }
    /// Set a string variable. efivarfs takes the attributes and the value in
    /// one write, and an existing variable is immutable until `chattr -i`.
    ///
    /// # Errors
    ///
    /// Fails when the variable cannot be written or reads back different.
    pub fn set<E: Exec>(&self, exec: &E, name: &str, value: &str) -> Result<(), Error> {
        let f = self.file(name);
        let mut bytes = ATTRS.to_vec();
        for u in value.encode_utf16().chain(std::iter::once(0)) {
            bytes.extend_from_slice(&u.to_le_bytes());
        }
        if f.exists() {
            exec.output("chattr", &["-i", &f.to_string_lossy()])?;
        }
        crate::fail_point(&format!("efivar:{name}"))?;
        std::fs::write(&f, &bytes).map_err(io_err(&f))?;
        if self.get(name).as_deref() != Some(value) {
            return Err(Error::Invalid(format!(
                "EFI variable {name} reads back different from `{value}`"
            )));
        }
        Ok(())
    }
    /// Remove a variable; an unset one is fine.
    ///
    /// # Errors
    ///
    /// Fails when it exists and cannot be removed.
    pub fn remove<E: Exec>(&self, exec: &E, name: &str) -> Result<(), Error> {
        let f = self.file(name);
        if !f.exists() {
            return Ok(());
        }
        exec.output("chattr", &["-i", &f.to_string_lossy()])?;
        crate::fail_point(&format!("efivar-rm:{name}"))?;
        std::fs::remove_file(&f).map_err(io_err(&f))
    }
}

/// FNV-1a over a file: slot manifests name files by content (integrity,
/// not security: everything on the EFI partition is checked by the
/// firmware's own limits, and Secure Boot is out of scope, ADR 0021).
fn content_hash(p: &Path) -> Result<String, Error> {
    use std::io::Read;
    let mut f = std::fs::File::open(p).map_err(io_err(p))?;
    let mut buf = vec![0u8; 1 << 20];
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    loop {
        let n = f.read(&mut buf).map_err(io_err(p))?;
        if n == 0 {
            return Ok(format!("{h:016x}"));
        }
        for &b in &buf[..n] {
            h ^= u64::from(b);
            h = h.wrapping_mul(0x0100_0000_01b3);
        }
    }
}

/// Fill `slot` (on the EFI partition `esp`) with the files `from` names,
/// read from `src`. Files go in under new names and are renamed into place,
/// each synced; the manifest (name, size, hash per file) is written last,
/// so a slot cut off half way has no valid manifest and [`slot_ok`] says so.
/// The slot must not be the one `LoaderEntryDefault` names: callers pick the
/// other ([`spare_slot`]).
///
/// # Errors
///
/// Fails on a missing source file or a failed write; the slot is then
/// incomplete and must not be made the default.
pub fn fill_slot(esp: &Path, slot: &str, src: &Path, from: &KernelFiles) -> Result<(), Error> {
    let dir = esp.join(slot);
    std::fs::create_dir_all(&dir).map_err(io_err(&dir))?;
    let man = dir.join(MANIFEST);
    if man.exists() {
        std::fs::remove_file(&man).map_err(io_err(&man))?;
        crate::boot::sync_dir(&dir)?;
    }
    let mut manifest = String::new();
    for name in from.all() {
        let s = src.join(name);
        let to = dir.join(name);
        let hash = content_hash(&s)?;
        // A file of another size is not the same: not read (audit SY-23).
        let same_size = matches!(
            (std::fs::metadata(&s), std::fs::metadata(&to)),
            (Ok(a), Ok(b)) if a.len() == b.len()
        );
        let fresh = same_size && content_hash(&to)? == hash;
        if !fresh {
            crate::fail_point(&format!("limine.slot:{name}"))?;
            let tmp = crate::boot::stage(&s, &to)?;
            if let Err(e) = std::fs::rename(&tmp, &to) {
                let _ = std::fs::remove_file(&tmp);
                return Err(io_err(&to)(e));
            }
            crate::settle_rename(&to).map_err(io_err(&to))?;
        }
        let size = std::fs::metadata(&to).map_err(io_err(&to))?.len();
        let _ = writeln!(manifest, "{name} {size} {hash}");
    }
    crate::fail_point("limine.slot:manifest")?;
    crate::write_atomic(&man, manifest.as_bytes())
}

/// Whether `slot` holds a complete, unchanged copy: a manifest, and every
/// file it names with that size and hash.
///
/// # Errors
///
/// Says what is wrong with the slot.
pub fn slot_ok(esp: &Path, slot: &str) -> Result<(), String> {
    let dir = esp.join(slot);
    let text = std::fs::read_to_string(dir.join(MANIFEST))
        .map_err(|_| format!("{slot}: no manifest (never filled, or cut off while filling)"))?;
    let mut n = 0;
    for line in text.lines() {
        let mut w = line.split_whitespace();
        let (Some(name), Some(size), Some(hash)) = (w.next(), w.next(), w.next()) else {
            return Err(format!("{slot}: bad manifest line `{line}`"));
        };
        let p = dir.join(name);
        let md = std::fs::metadata(&p).map_err(|_| format!("{slot}: {name} is missing"))?;
        if md.len().to_string() != size {
            return Err(format!(
                "{slot}: {name} is {} bytes, the manifest says {size}",
                md.len()
            ));
        }
        if content_hash(&p).map_err(|e| e.to_string())? != hash {
            return Err(format!("{slot}: {name} has changed since it was copied"));
        }
        n += 1;
    }
    if n == 0 {
        return Err(format!("{slot}: empty manifest"));
    }
    Ok(())
}

/// The slot [`KNOWN_GOOD_CONFIG`] boots, when there is one that parses and
/// names a slot.
pub fn known_good_slot(esp: &Path) -> Option<&'static str> {
    let text = std::fs::read_to_string(esp.join(KNOWN_GOOD_CONFIG)).ok()?;
    let c = Config::parse(&text).ok()?;
    c.entries.first()?.own.slot()
}

/// The slot to fill before an update: never the one [`KNOWN_GOOD_CONFIG`]
/// boots, so that config always names a complete kernel (ADR 0059); else
/// the one that is not the default ([`spare_slot`]).
pub fn slot_to_fill(esp: &Path, vars: &EfiVars) -> (&'static str, Own) {
    match known_good_slot(esp) {
        Some(SLOT_A) => (SLOT_B, Own::PreviousB),
        Some(_) => (SLOT_A, Own::PreviousA),
        None => spare_slot(vars),
    }
}

/// The slot and entry that are not the current default: the one to fill
/// before an update when there is no [`KNOWN_GOOD_CONFIG`].
pub fn spare_slot(vars: &EfiVars) -> (&'static str, Own) {
    let default = vars.get("LoaderEntryDefault");
    if default.as_deref().and_then(Own::from_id) == Some(Own::PreviousA) {
        (SLOT_B, Own::PreviousB)
    } else {
        (SLOT_A, Own::PreviousA)
    }
}

/// The slot entry `LoaderEntryDefault` names, when it names one, after
/// checking that its slot is whole ([`slot_ok`]).
///
/// A slot that is the default is what this machine falls back to: the
/// kernel from before one that waits for its trial or failed it, or from
/// before an update still under way. Its files are never taken from the
/// current entry, which is then that untried or failed kernel (ADR 0021,
/// amendment of 2026-11-30): an update keeps the default slot as it is.
///
/// # Errors
///
/// When the default names a slot that is not whole: the machine then has
/// no kernel known to boot to fall back on, and filling a slot from the
/// current entry would make the untried or failed kernel the fallback.
/// The update refuses before anything changes and points to `simurvan
/// doctor` (audit SYS-12; Saman, 2026-12-07 12:22 +0330).
pub fn default_slot(esp: &Path, vars: &EfiVars) -> Result<Option<Own>, Error> {
    let Some(id) = vars.get("LoaderEntryDefault") else {
        return Ok(None);
    };
    let Some((own, slot)) = Own::from_id(&id).and_then(|o| o.slot().map(|s| (o, s))) else {
        return Ok(None);
    };
    slot_ok(esp, slot).map_err(|why| {
        Error::Invalid(format!(
            "LoaderEntryDefault boots `{own}` ({id}), the kernel this machine falls back to, but {why}: an update now would have no kernel known to boot to fall back on, so it does not start and nothing was changed; run `sudo simurvan doctor`"
        ))
    })?;
    Ok(Some(own))
}

/// The EFI partition as the system sees it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EspState {
    pub source: String,
    pub fstype: String,
    pub avail: u64,
}

/// Check that the EFI partition is mounted at [`ESP`] as FAT, writable, and
/// has `need` bytes free.
///
/// # Errors
///
/// Names what is wrong: not mounted, not FAT, read-only, or too full.
pub fn esp_check<E: Exec>(m: &Machine<E>, need: u64) -> Result<EspState, Error> {
    let out = m
        .exec
        .output(
            "findmnt",
            &["-n", "-o", "SOURCE,FSTYPE,OPTIONS", "--mountpoint", ESP],
        )
        .map_err(|_| Error::Layout(format!("the EFI partition is not mounted at {ESP}")))?;
    let mut w = out.split_whitespace();
    let (Some(source), Some(fstype), Some(opts)) = (w.next(), w.next(), w.next()) else {
        return Err(Error::Layout(format!(
            "the EFI partition is not mounted at {ESP}"
        )));
    };
    if fstype != "vfat" {
        return Err(Error::Layout(format!(
            "{ESP} is {fstype}, not a FAT EFI partition"
        )));
    }
    if opts.split(',').any(|o| o == "ro") {
        return Err(Error::Layout(format!(
            "{ESP} is mounted read-only (a FAT error makes the kernel do that: run fsck.fat on {source})"
        )));
    }
    let df = m.exec.output("df", &["-B1", "--output=avail", ESP])?;
    let avail = df
        .lines()
        .find_map(|l| l.trim().parse::<u64>().ok())
        .ok_or_else(|| Error::Invalid(format!("cannot read free space of {ESP}")))?;
    if avail < need {
        return Err(Error::NoSpace(format!(
            "{ESP} has {} MiB free, {} MiB are needed for a copy of the kernel",
            avail >> 20,
            need.div_ceil(1 << 20)
        )));
    }
    Ok(EspState {
        source: source.to_owned(),
        fstype: fstype.to_owned(),
        avail,
    })
}

/// Bytes a slot copy of `files` (read from `src`) needs, minus what the
/// slot already holds identically.
///
/// # Errors
///
/// Fails when a source file is missing.
pub fn slot_need(esp: &Path, slot: &str, src: &Path, files: &KernelFiles) -> Result<u64, Error> {
    let mut need = 0;
    for name in files.all() {
        let s = src.join(name);
        let len = std::fs::metadata(&s).map_err(io_err(&s))?.len();
        let t = esp.join(slot).join(name);
        if !(t.exists() && crate::boot::same_file(&s, &t)) {
            need += len;
        }
    }
    Ok(need)
}

/// Whether this machine is set up for Limine: its config is on the ESP.
/// That alone says nothing about how the running system was booted; see
/// [`state`] for the installed, configured, registered and running parts.
///
/// Only for callers that run as root (the update, the boot check, the
/// installer): for anyone else the EFI partition is mounted `dmask=0077`,
/// the config cannot be seen and this says `false`. Code that may run as
/// a user asks [`config_present`], which tells "absent" from "unreadable".
pub fn configured<E: Exec>(m: &Machine<E>) -> bool {
    m.path(ESP).join(CONFIG).is_file()
}

/// Whether Limine's config is on the ESP, `Err` when that cannot be told:
/// the EFI partition is mounted `fmask=0077,dmask=0077` (the installer's
/// mount, copied into fstab), so for a user every look inside it is
/// `PermissionDenied`, which is not the same as "no Limine here".
///
/// # Errors
///
/// Fails when the config's place cannot be looked at (for a user, the
/// root-only EFI partition): neither present nor absent can be said.
pub fn config_present<E: Exec>(m: &Machine<E>) -> std::io::Result<bool> {
    match std::fs::metadata(m.path(ESP).join(CONFIG)) {
        Ok(md) => Ok(md.is_file()),
        Err(e)
            if matches!(
                e.kind(),
                std::io::ErrorKind::NotFound | std::io::ErrorKind::NotADirectory
            ) =>
        {
            Ok(false)
        }
        Err(e) => Err(e),
    }
}

/// The UEFI global variable GUID (`Boot####`, `BootOrder`).
pub const GLOBAL_GUID: &str = "8be4df61-93ca-11d2-aa0d-00e098032b8c";

/// The loader that started the running system, as the Boot Loader
/// Interface says. Never guessed: no `LoaderInfo` is [`Loader::Unknown`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Loader {
    /// `LoaderInfo` is `Limine <version>`.
    Limine(String),
    /// Another loader set `LoaderInfo` (systemd-boot, …), as it wrote it.
    Other(String),
    /// Not started by UEFI firmware (no `/sys/firmware/efi`).
    NotUefi,
    /// UEFI, but no loader said who it is, or efivarfs is not readable.
    Unknown,
}

/// The loader that started this boot.
pub fn running_loader<E: Exec>(m: &Machine<E>) -> Loader {
    if !m.path("/sys/firmware/efi").is_dir() {
        return Loader::NotUefi;
    }
    match EfiVars::of(m).get("LoaderInfo") {
        Some(i) => match i.strip_prefix("Limine ") {
            Some(v) if !v.trim().is_empty() => Loader::Limine(v.trim().to_owned()),
            _ => Loader::Other(i),
        },
        None => Loader::Unknown,
    }
}

/// One `Boot####` firmware entry.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FirmwareEntry {
    pub number: u16,
    pub description: String,
    /// The file it starts, as the firmware has it (`\EFI\simurvan\BOOTX64.EFI`).
    pub path: String,
    /// The GPT partition GUID of its hard drive node, lower case.
    pub partition: Option<String>,
    /// Whether `BootOrder` lists it.
    pub in_order: bool,
}

fn le16(b: &[u8], at: usize) -> Option<u16> {
    Some(u16::from_le_bytes([*b.get(at)?, *b.get(at + 1)?]))
}

fn utf16z(b: &[u8]) -> (String, usize) {
    let mut units = Vec::new();
    let mut used = 0;
    for c in b.as_chunks::<2>().0 {
        used += 2;
        let u = u16::from_le_bytes(*c);
        if u == 0 {
            break;
        }
        units.push(u);
    }
    (String::from_utf16_lossy(&units), used)
}

fn guid_text(g: &[u8]) -> Option<String> {
    let g: &[u8; 16] = g.try_into().ok()?;
    Some(format!(
        "{:08x}-{:04x}-{:04x}-{:02x}{:02x}-{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}",
        u32::from_le_bytes([g[0], g[1], g[2], g[3]]),
        u16::from_le_bytes([g[4], g[5]]),
        u16::from_le_bytes([g[6], g[7]]),
        g[8],
        g[9],
        g[10],
        g[11],
        g[12],
        g[13],
        g[14],
        g[15]
    ))
}

/// Parse an `EFI_LOAD_OPTION` (UEFI 2.10, 3.1.3), the value of a `Boot####`
/// variable without efivarfs' four attribute bytes. `None` when malformed.
fn parse_load_option(number: u16, b: &[u8]) -> Option<FirmwareEntry> {
    let list_len = usize::from(le16(b, 4)?);
    let (description, used) = utf16z(b.get(6..)?);
    let list = b.get(6 + used..6 + used + list_len)?;
    let (mut path, mut partition, mut at) = (String::new(), None, 0);
    while at + 4 <= list.len() {
        let (kind, sub) = (list[at], list[at + 1]);
        let len = usize::from(le16(list, at + 2)?);
        if len < 4 {
            return None;
        }
        let node = list.get(at + 4..at + len)?;
        match (kind, sub) {
            (0x7f, 0xff) => break,
            // Media, hard drive: partition number (4), start (8), size (8),
            // signature (16), format (1, 2 = GPT), signature type (1, 2 = GUID):
            // bytes 20..36, 36 and 37 of the node data.
            (4, 1) if node.get(36) == Some(&2) && node.get(37) == Some(&2) => {
                partition = guid_text(node.get(20..36)?);
            }
            // Media, file path.
            (4, 4) => path.push_str(&utf16z(node).0),
            _ => {}
        }
        at += len;
    }
    Some(FirmwareEntry {
        number,
        description,
        path,
        partition,
        in_order: false,
    })
}

/// The firmware's `BootOrder`, first entry first, or `None` when it cannot
/// be read (unset, or efivarfs not readable).
pub fn boot_order<E: Exec>(m: &Machine<E>) -> Option<Vec<u16>> {
    let b = std::fs::read(m.path(EFIVARS).join(format!("BootOrder-{GLOBAL_GUID}"))).ok()?;
    Some(
        b.get(4..)?
            .as_chunks::<2>()
            .0
            .iter()
            .map(|c| u16::from_le_bytes(*c))
            .collect(),
    )
}

/// Every `Boot####` entry the firmware has, or `None` when efivarfs cannot
/// be read (not booted by UEFI, or not mounted).
pub fn firmware_entries<E: Exec>(m: &Machine<E>) -> Option<Vec<FirmwareEntry>> {
    let dir = m.path(EFIVARS);
    let read = std::fs::read_dir(&dir).ok()?;
    let order = boot_order(m).unwrap_or_default();
    let mut out: Vec<FirmwareEntry> = read
        .filter_map(Result::ok)
        .filter_map(|e| {
            let name = e.file_name().to_string_lossy().into_owned();
            let hex = name
                .strip_prefix("Boot")?
                .strip_suffix(&format!("-{GLOBAL_GUID}"))?;
            if hex.len() != 4 || !hex.bytes().all(|c| c.is_ascii_hexdigit()) {
                return None;
            }
            let n = u16::from_str_radix(hex, 16).ok()?;
            let b = std::fs::read(e.path()).ok()?;
            let mut fe = parse_load_option(n, b.get(4..)?)?;
            fe.in_order = order.contains(&n);
            Some(fe)
        })
        .collect();
    out.sort_by_key(|e| e.number);
    Some(out)
}

/// The firmware entry that starts Simurvan's Limine on a machine of `arch`,
/// if any.
pub fn simurvan_entry(arch: Arch, entries: &[FirmwareEntry]) -> Option<&FirmwareEntry> {
    let want = limine_loader_path(arch);
    entries
        .iter()
        .find(|e| e.path.replace('/', "\\").eq_ignore_ascii_case(&want))
}

/// A partition GUID as text (`12345678-1234-5678-9abc-def011223344`) in
/// the mixed-endian bytes of a hard drive node, for tests here and in the
/// installer. `None` when it is not a GUID.
#[doc(hidden)]
pub fn guid_bytes(text: &str) -> Option<[u8; 16]> {
    let hex: String = text.chars().filter(|c| *c != '-').collect();
    if hex.len() != 32 || !hex.bytes().all(|c| c.is_ascii_hexdigit()) {
        return None;
    }
    let mut raw = [0u8; 16];
    for (slot, at) in raw.iter_mut().zip((0..32).step_by(2)) {
        *slot = u8::from_str_radix(hex.get(at..at + 2)?, 16).ok()?;
    }
    raw[0..4].reverse();
    raw[4..6].reverse();
    raw[6..8].reverse();
    Some(raw)
}

/// A `Boot####` variable as efivarfs holds it (attributes, then an
/// `EFI_LOAD_OPTION` with a GPT hard drive node and a file path node), for
/// tests here and in doctor.
#[doc(hidden)]
pub fn load_option_bytes(description: &str, partition: [u8; 16], path: &str) -> Vec<u8> {
    let utf16z = |t: &str| -> Vec<u8> {
        t.encode_utf16()
            .chain([0])
            .flat_map(u16::to_le_bytes)
            .collect()
    };
    let mut list = vec![4u8, 1, 42, 0];
    list.extend_from_slice(&1u32.to_le_bytes());
    list.extend_from_slice(&2048u64.to_le_bytes());
    list.extend_from_slice(&2_097_152u64.to_le_bytes());
    list.extend_from_slice(&partition);
    list.extend_from_slice(&[2, 2]);
    let p = utf16z(path);
    list.extend_from_slice(&[4, 4]);
    list.extend_from_slice(&u16::try_from(p.len() + 4).unwrap_or(u16::MAX).to_le_bytes());
    list.extend_from_slice(&p);
    list.extend_from_slice(&[0x7f, 0xff, 4, 0]);
    let mut b = ATTRS.to_vec();
    b.extend_from_slice(&1u32.to_le_bytes());
    b.extend_from_slice(&u16::try_from(list.len()).unwrap_or(u16::MAX).to_le_bytes());
    b.extend_from_slice(&utf16z(description));
    b.extend_from_slice(&list);
    b
}

/// Limine on this machine, in four separate parts that are never inferred
/// from one another.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct State {
    /// The limine package's full version (`12.11.1-1`), if installed.
    pub installed: Option<String>,
    /// The config is on the ESP ([`configured`]).
    pub configured: bool,
    /// A firmware entry starts `/EFI/simurvan/BOOTX64.EFI` and `BootOrder`
    /// lists it; `None` when the firmware's entries cannot be read.
    pub registered: Option<bool>,
    /// The loader that started this boot.
    pub running: Loader,
}

/// Versions the snapshot pins, written by the simurvan-snapshot package
/// from `packaging/snapshot.conf` (one `name version` per line).
pub const PINS: &str = "/usr/lib/simurvan-snapshot/pins";

/// The limine version the installed snapshot pins (`12.11.1-1`): the one
/// whose Boot Loader Interface behaviour `tests/limine/probe.sh` proved.
/// `None` when the snapshot package predates the pin.
pub fn pinned_limine<E: Exec>(m: &Machine<E>) -> Option<String> {
    std::fs::read_to_string(m.path(PINS))
        .ok()?
        .lines()
        .find_map(|l| match l.split_whitespace().collect::<Vec<_>>()[..] {
            ["limine", v] => Some(v.to_owned()),
            _ => None,
        })
}

/// Read all four parts of [`State`].
pub fn state<E: Exec>(m: &Machine<E>) -> State {
    State {
        installed: installed_limine_package(m),
        configured: configured(m),
        registered: firmware_entries(m)
            .map(|es| simurvan_entry(m.arch, &es).is_some_and(|e| e.in_order)),
        running: running_loader(m),
    }
}

/// The kernel files the current entry boots, as slot file names.
///
/// # Errors
///
/// Fails when the config has no current entry, or it names files outside
/// the top of the ESP or more than one microcode image.
pub fn current_files(c: &Config) -> Result<KernelFiles, Error> {
    let e = c
        .entry(Own::Current)
        .ok_or_else(|| Error::Invalid(format!("{CONFIG} has no `{}` entry", Own::Current)))?;
    let top = |f: &str| {
        if f.contains('/') {
            Err(Error::Invalid(format!(
                "{CONFIG}: `{f}` is not at the top of the EFI partition"
            )))
        } else {
            Ok(f.to_owned())
        }
    };
    let (initramfs, ucode) = match e.modules.as_slice() {
        [i] => (top(i)?, None),
        [u, i] => (top(i)?, Some(top(u)?)),
        _ => {
            return Err(Error::Invalid(format!(
                "{CONFIG}: `{}` needs an initramfs and at most one microcode image",
                Own::Current
            )));
        }
    };
    let fallback = c
        .entry(Own::Fallback)
        .and_then(|f| f.modules.last().cloned());
    Ok(KernelFiles {
        kernel: top(&e.kernel)?,
        ucode,
        initramfs,
        fallback_initramfs: fallback,
    })
}

/// Free space kept on the EFI partition beyond a slot copy when arming.
pub const ARM_HEADROOM: u64 = 16 << 20;

/// Before an update: copy the running kernel into the slot that is not the
/// default and make that slot the default, so an update cut off half way
/// boots the kernel from before it (ADR 0021 decision 5). Returns `false`
/// when the machine does not boot through Limine.
///
/// # Errors
///
/// Fails, leaving the default as it was, when the ESP is not mounted, not
/// FAT, read-only or too full, or a copy does not verify. A failure after
/// the default changed (a variable or the pending trial marker) leaves the
/// armed marker in place, so [`disarm`] puts the default back.
pub fn arm<E: Exec>(m: &Machine<E>) -> Result<bool, Error> {
    if !configured(m) {
        return Ok(false);
    }
    let esp = m.path(ESP);
    let cfg = read_config(m)?;
    let files = current_files(&cfg)?;
    let vars = EfiVars::of(m);
    let own = if let Some(own) = default_slot(&esp, &vars)? {
        esp_check(m, ARM_HEADROOM)?;
        own
    } else {
        let (slot, own) = slot_to_fill(&esp, &vars);
        let need = slot_need(&esp, slot, &esp, &files)?;
        esp_check(m, need + ARM_HEADROOM)?;
        fill_slot(&esp, slot, &esp, &files)?;
        slot_ok(&esp, slot).map_err(Error::Invalid)?;
        own
    };
    if cfg.entry(own).is_none() {
        return Err(Error::Invalid(format!("{CONFIG} has no `{own}` entry")));
    }
    // The identifier of the config as it is: no config is written in
    // another layout while this marker is there ([`write_config`]).
    let entry = cfg.id(own);
    // The marker goes first: once the default names the slot, any later
    // step can fail, and [`disarm`] (the update's answer to a failed arm)
    // only finds the default to take back through this marker. A marker
    // whose slot never became the default is harmless: disarm sees the
    // same kernel in the slot and clears the default (audit SYS-07).
    // The marker names the slot as every Simurvan reads it (flat): a
    // recovery after a rollback to one from before ADR 0178 still finds it.
    crate::write_atomic(&esp.join(ARMED), format!("{}\n", own.flat()).as_bytes())?;
    vars.set(&m.exec, "LoaderEntryDefault", entry)?;
    // A trial still pending from an earlier update is for the kernel this
    // update is about to replace: booting it as a one-shot while pacman
    // rewrites it could start a half-written one. The slot that was the
    // default stays so; the end of this update decides afresh.
    vars.remove(&m.exec, "LoaderEntryOneShot")?;
    let trial = esp.join(TRIAL);
    if trial.exists() {
        std::fs::remove_file(&trial).map_err(io_err(&trial))?;
    }
    crate::boot::sync_dir(&esp.join("simurvan"))?;
    Ok(true)
}

/// After a rollback put the snapshot's kernel files in `/boot`: the next
/// boot is that system with its own kernel through the current entry, so
/// no slot stays the default and no trial, or failed trial, is pending.
/// Then every other way to boot follows it ([`slots_follow_the_current_kernel`]).
/// Nothing on a machine that does not boot through Limine.
///
/// # Errors
///
/// Fails when a variable or marker cannot be removed, or a slot or the
/// known-good config cannot be written.
pub fn after_rollback<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    if !configured(m) {
        return Ok(());
    }
    let esp = m.path(ESP);
    let vars = EfiVars::of(m);
    vars.remove(&m.exec, "LoaderEntryOneShot")?;
    vars.remove(&m.exec, "LoaderEntryDefault")?;
    for f in [TRIAL, TRIAL_FAILED, ARMED] {
        let p = esp.join(f);
        if p.exists() {
            std::fs::remove_file(&p).map_err(io_err(&p))?;
        }
    }
    crate::boot::sync_dir(&esp.join("simurvan"))?;
    slots_follow_the_current_kernel(m)
}

/// The way back from a rollback that got as far as [`after_rollback`]:
/// that filled both slots with the restored root's kernel, and the root put
/// back has no modules for it, so the fallback made the default again, a
/// "previous" entry or the removable path's known-good config would start
/// a kernel it cannot load a module for. Each slot that holds the restored
/// root's kernel (`theirs`, that root's copy of its kernel files,
/// [`crate::boot::source_in`]), or that a fill cut short left without a
/// whole copy, is filled again from `ours`, the root put back's own copy:
/// the files the current entry names. A slot that holds anything else (the
/// fallback, the previous kernel) is left as it is, and a slot never
/// filled stays empty. Filling a slot that already holds `ours` writes
/// nothing, so it can run again. Returns the slots it filled. Nothing on a
/// machine that does not boot through Limine.
///
/// Run before the fallback is made the default again: [`after_rollback`]
/// took the default off before it touched a slot, and a slot the default
/// still names (a way back before that step) is never written.
///
/// # Errors
///
/// Fails when the config cannot be read, `ours` lacks a file the entry
/// names, or a slot cannot be written or does not verify.
pub fn slots_back<E: Exec>(
    m: &Machine<E>,
    ours: &Path,
    theirs: &Path,
) -> Result<Vec<&'static str>, Error> {
    if !configured(m) {
        return Ok(Vec::new());
    }
    let esp = m.path(ESP);
    let files = current_files(&read_config(m)?)?;
    // The slot the boot default names is what starts now: never written
    // while it is (fill_slot), whatever it holds.
    let default = EfiVars::of(m)
        .get("LoaderEntryDefault")
        .and_then(|id| Own::from_id(&id))
        .and_then(Own::slot);
    let mut filled = Vec::new();
    for slot in [SLOT_A, SLOT_B] {
        if default == Some(slot) {
            continue;
        }
        let dir = esp.join(slot);
        let holds = |src: &Path| {
            files
                .all()
                .iter()
                .all(|n| crate::boot::same_file(&dir.join(n), &src.join(n)))
        };
        let theirs_kernel =
            crate::boot::same_file(&dir.join(&files.kernel), &theirs.join(&files.kernel));
        let whole = slot_ok(&esp, slot).is_ok();
        let cut_short = dir.exists() && !whole;
        if (whole && holds(ours)) || !(theirs_kernel || cut_short) {
            continue;
        }
        fill_slot(&esp, slot, ours, &files)?;
        slot_ok(&esp, slot).map_err(Error::Invalid)?;
        filled.push(slot);
    }
    Ok(filled)
}

/// The slot entry that boots `slot`.
fn slot_entry(slot: &str) -> Own {
    if slot == SLOT_A {
        Own::PreviousA
    } else {
        Own::PreviousB
    }
}

/// After a rollback (audit SY-10): the slots hold kernels of the root that
/// was replaced, and their modules went with it, so "previous" in the menu
/// and the removable path's [`KNOWN_GOOD_CONFIG`] would start a kernel the
/// restored root cannot load a module for. Both slots get the current
/// entry's kernel, the restored root's own. The slot the known-good config
/// names is filled last: first the other one, then the config is pointed
/// at it, so the removable path names a whole slot at every moment (ADR
/// 0059). [`KNOWN_GOOD_PENDING`] then has the boot check write that config
/// again once this kernel has booted, from the entries as the rollback
/// leaves them. Filling a slot that already holds these files writes
/// nothing, so a recovery that runs this again finishes it.
///
/// # Errors
///
/// Fails when a slot or the known-good config cannot be written or does
/// not verify.
fn slots_follow_the_current_kernel<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let esp = m.path(ESP);
    let files = current_files(&read_config(m)?)?;
    let named = known_good_slot(&esp);
    let (first, last) = if named == Some(SLOT_A) {
        (SLOT_B, SLOT_A)
    } else {
        (SLOT_A, SLOT_B)
    };
    fill_slot(&esp, first, &esp, &files)?;
    slot_ok(&esp, first).map_err(Error::Invalid)?;
    if named.is_some() {
        write_known_good(m, first)?;
        crate::write_atomic(
            &esp.join(KNOWN_GOOD_PENDING),
            format!("{}\n", slot_entry(first).flat()).as_bytes(),
        )?;
    }
    fill_slot(&esp, last, &esp, &files)?;
    slot_ok(&esp, last).map_err(Error::Invalid)
}

/// The kernel image the armed slot boots, while one is armed: what starts
/// if the machine is cut off before [`disarm`] (ADR 0094).
pub fn armed_kernel<E: Exec>(m: &Machine<E>) -> Option<PathBuf> {
    let esp = m.path(ESP);
    let marker = std::fs::read_to_string(esp.join(ARMED)).ok()?;
    let slot = slot_of(marker.trim())?;
    let files = current_files(&read_config(m).ok()?).ok()?;
    Some(esp.join(slot).join(files.kernel))
}

/// Whether a slot is the default for an update now.
pub fn is_armed<E: Exec>(m: &Machine<E>) -> bool {
    m.path(ESP).join(ARMED).exists()
}

/// The slot an entry's identifier boots, in either [`Layout`]: markers
/// written before the config changed layout name it the old way.
fn slot_of(id: &str) -> Option<&'static str> {
    Own::from_id(id).and_then(Own::slot)
}

/// After an update, verified or undone. If the kernel the machine will boot
/// is the one in the armed slot (nothing changed, or the undo put it back),
/// the default goes back to the current entry. If it is a new kernel, its
/// first boot is a trial (ADR 0021 decision 6): the slot stays the default,
/// `LoaderEntryOneShot` names [`Own::Trial`] for one boot, and
/// [`boot_check`] confirms it once it has booted.
///
/// # Errors
///
/// Fails when a variable or marker cannot be written; the slot (the kernel
/// from before the update) then stays the default, which still boots.
pub fn disarm<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let esp = m.path(ESP);
    let armed = esp.join(ARMED);
    let Ok(marker) = std::fs::read_to_string(&armed) else {
        return Ok(());
    };
    let vars = EfiVars::of(m);
    // arm writes the marker first and makes the slot the default only
    // after it (audit SY-21). A power cut on FAT can leave the marker
    // empty: if arm got as far as the default, the default names the
    // slot; if it did not, neither names one, the case below. When neither
    // names a slot, or the config cannot be read,
    // nothing says whether the kernel changed: the slot stays the default
    // (it boots the kernel from before the update) and the marker stays
    // for the next try (audit SYS-11).
    let default = vars.get("LoaderEntryDefault");
    let (entry, slot) = [Some(marker.trim()), default.as_deref()]
        .into_iter()
        .flatten()
        .find_map(|e| slot_of(e).map(|slot| (e.to_owned(), slot)))
        .ok_or_else(|| {
            Error::Invalid(format!(
                "{} and LoaderEntryDefault name no fallback slot, so whether this update changed the kernel cannot be told and the boot default stays as it is; run `simurvan doctor`, and when no update is running, remove {} and run `sudo simurvan update` again",
                armed.display(),
                armed.display()
            ))
        })?;
    let files = current_files(&read_config(m)?)?;
    let changed = files
        .all()
        .iter()
        .any(|f| !crate::boot::same_file(&esp.join(f), &esp.join(slot).join(f)));
    // The kernel that would get a trial is the very one whose trial failed
    // (an update that brought no new kernel, or a state-only run): it is
    // never tried again, so no boot hangs on it twice. The slot that booted
    // stays the default, and the failure stays on record until a different
    // kernel boots (ADR 0057; audit SYS-01).
    let failed_again = changed
        && failed_fingerprint(&esp).is_some_and(|was| fingerprint(&esp, &files) == Some(was));
    if failed_again {
        std::fs::remove_file(&armed).map_err(io_err(&armed))?;
        return crate::boot::sync_dir(&esp.join("simurvan"));
    }
    if changed {
        // The marker stays when this fails: the next update's disarm, or
        // the recovery at boot, tries again (audit SYS-13).
        let trial_id = ensure_trial_entry(m)?;
        vars.set(&m.exec, "LoaderEntryOneShot", trial_id)?;
        // The boot that armed the trial is not the trial: a recovery that
        // re-arms one early in a boot must not see that same boot judged
        // as the trial that failed (see [`boot_check`]).
        let stamp = this_boot(m).map_or_else(String::new, |id| format!("boot={id}\n"));
        crate::write_atomic(&esp.join(TRIAL), format!("{entry}\n{stamp}").as_bytes())?;
    } else {
        vars.remove(&m.exec, "LoaderEntryDefault")?;
    }
    std::fs::remove_file(&armed).map_err(io_err(&armed))?;
    crate::boot::sync_dir(&esp.join("simurvan"))
}

/// What a kernel is, byte for byte: one line per file of the current entry
/// (`file NAME LENGTH FNV1A64`), in a fixed order. Two equal fingerprints
/// are the same kernel, initramfs and microcode. The hash only tells our
/// own files apart from each other (whoever can write the EFI partition is
/// root already), so a short non-cryptographic one is enough; a collision
/// would keep the previous kernel the default, which still boots. `None`
/// when a file cannot be read.
pub fn fingerprint(esp: &Path, files: &KernelFiles) -> Option<String> {
    use std::fmt::Write as _;
    use std::io::Read;
    let mut out = String::new();
    for name in files.all() {
        let mut f = std::fs::File::open(esp.join(name)).ok()?;
        let (mut hash, mut len) = (0xcbf2_9ce4_8422_2325_u64, 0_u64);
        let mut buf = vec![0u8; 1 << 20];
        loop {
            let n = f.read(&mut buf).ok()?;
            if n == 0 {
                break;
            }
            for b in &buf[..n] {
                hash = (hash ^ u64::from(*b)).wrapping_mul(0x0000_0100_0000_01b3);
            }
            len += n as u64;
        }
        let _ = writeln!(out, "file {name} {len} {hash:016x}");
    }
    Some(out)
}

/// The fingerprint a failed trial recorded, when it recorded one (a marker
/// from before ADR 0057 has only its first line).
fn failed_fingerprint(esp: &Path) -> Option<String> {
    let t = std::fs::read_to_string(esp.join(TRIAL_FAILED)).ok()?;
    let f: String = t
        .lines()
        .filter(|l| l.starts_with("file "))
        .flat_map(|l| [l, "\n"])
        .collect();
    (!f.is_empty()).then_some(f)
}

/// The kernel's id of the running boot, when it can be read.
fn this_boot<E: Exec>(m: &Machine<E>) -> Option<String> {
    std::fs::read_to_string(m.path(BOOT_ID))
        .ok()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
}

/// Whether the trial marker was written during the running boot: then the
/// trial is the next boot, and this one says nothing about it.
fn armed_this_boot<E: Exec>(m: &Machine<E>, trial: &Path) -> bool {
    let Some(id) = this_boot(m) else {
        return false;
    };
    std::fs::read_to_string(trial).is_ok_and(|t| {
        t.lines()
            .any(|l| l.strip_prefix("boot=").is_some_and(|b| b.trim() == id))
    })
}

/// What [`boot_check`] found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Check {
    /// No trial pending.
    Nothing,
    /// The new kernel booted (as the trial): it is the default now.
    Blessed,
    /// A trial was pending but this boot is not it: the new kernel did not
    /// boot. The previous kernel stays the default.
    Failed { booted: String },
    /// A trial was pending, but nothing proves this boot offered it
    /// ([`trial_on_offer`]; `why` is never [`Offer::Offered`]), so it says
    /// nothing about the new kernel: it is not judged, the trial keeps
    /// waiting and its one-shot is set again for the next boot (ADR 0059
    /// decisions 8 and 9).
    NotOffered { booted: String, why: Offer },
    /// This boot's menu had the trial, but not as the entry to start: an
    /// earlier boot that did not offer it could not set the one-shot again
    /// ([`ONESHOT_LOST`]). Not judged either; the one-shot is set now.
    OneShotLost { booted: String },
    /// This boot is the trial, but the system it brought up fails the
    /// update's health check with problems the update did not already
    /// have and that can be the kernel's (ADR 0021 decision 6;
    /// [`crate::update::blames_the_kernel`]). It is not blessed: the
    /// previous kernel stays the default, so the next boot starts it again.
    Unhealthy { problems: Vec<String> },
    /// The trial booted and is blessed as with [`Check::Blessed`], but the
    /// system has new problems that are not the kernel's: a program that
    /// does not start, pacman's database (audit SY-20). They are said; the
    /// previous kernel would not fix them, so it is not kept in their name.
    BlessedWithProblems { problems: Vec<String> },
}

/// Run once per boot, after the system came up (`simurvan-boot-check`):
/// confirms a new kernel whose trial boot reached this point. Only the
/// kernel's verdict: the Limine binary's promotion ([`promote_binary`]) is
/// a separate step the caller runs after it, so a failing copy of the
/// binary never keeps a kernel from its verdict (ADR 0057; audit SYS-02).
///
/// A trial boot is blessed only when it also passes the update's health
/// check ([`crate::update::trial_problems`]), as ADR 0021 decision 6 says:
/// reaching this point proves the kernel starts, not that the system it
/// starts works (audit SYS-03).
///
/// It holds the update lock, waiting for it when an update a quick login
/// started holds it (audit RX-SY-6): an update that armed the boot entries
/// meanwhile is seen ([`armed_this_boot`]), never undone by this check's
/// changes to them.
///
/// # Errors
///
/// Fails when a variable or marker cannot be changed.
pub fn boot_check<E: Exec>(m: &Machine<E>) -> Result<Check, Error> {
    let _lock = crate::update::wait_lock(m)?;
    // Every boot, before the EFI partition's room is counted on again.
    crate::sweep_stale_temps(m);
    judge_trial(m, || crate::update::trial_problems(m))
}

/// [`boot_check`], with the health check of a trial boot given as
/// `new_problems` (the problems the update did not already know about).
/// It runs only when this boot is the trial, before anything is changed.
fn judge_trial<E: Exec>(
    m: &Machine<E>,
    new_problems: impl FnOnce() -> Vec<crate::update::Problem>,
) -> Result<Check, Error> {
    let esp = m.path(ESP);
    let trial = esp.join(TRIAL);
    if !trial.exists() {
        return Ok(Check::Nothing);
    }
    if armed_this_boot(m, &trial) {
        return Ok(Check::Nothing);
    }
    let vars = EfiVars::of(m);
    let booted = vars.get("LoaderEntrySelected").unwrap_or_default();
    if Own::from_id(&booted) == Some(Own::Trial) {
        let (problems, not_the_kernel): (Vec<_>, Vec<_>) = new_problems()
            .into_iter()
            .partition(crate::update::blames_the_kernel);
        let problems: Vec<String> = problems.into_iter().map(|p| p.text).collect();
        let not_the_kernel: Vec<String> = not_the_kernel.into_iter().map(|p| p.text).collect();
        if !problems.is_empty() {
            // The previous kernel's slot is still the default and the
            // one-shot is used up: the next boot starts the previous kernel.
            // On record like a trial that did not boot, so doctor shows it
            // and the next update does not try this kernel again.
            let why = format!(
                "booted {booted} ({}), but it {UNHEALTHY}: {}",
                Own::Trial,
                problems.join("; ")
            );
            record_failed_trial(m, &esp, &why)?;
            std::fs::remove_file(&trial).map_err(io_err(&trial))?;
            crate::boot::sync_dir(&esp.join("simurvan"))?;
            return Ok(Check::Unhealthy { problems });
        }
        // The slot the trial was armed on holds the kernel that ran before
        // it, which booted: the removable path's config may name it now
        // (ADR 0059). Noted before the trial marker goes, so a cut here
        // still gets it written on a later boot.
        let slot_entry = std::fs::read_to_string(&trial)
            .ok()
            .and_then(|t| t.lines().next().map(str::trim).map(str::to_owned))
            .filter(|e| slot_of(e).is_some());
        if let Some(e) = &slot_entry {
            crate::write_atomic(&esp.join(KNOWN_GOOD_PENDING), format!("{e}\n").as_bytes())?;
        }
        // Then the markers, synced, and only then the variables: a
        // blessing cut off after the markers leaves the slot the default
        // (the kernel from before, which boots, until the next update arms
        // afresh) and this check's error, never a pending trial that the
        // next boot would record as failed for a kernel that booted (audit
        // SYS-14).
        std::fs::remove_file(&trial).map_err(io_err(&trial))?;
        // A trial that failed before this one is answered: a kernel booted.
        let failed = esp.join(TRIAL_FAILED);
        if failed.exists() {
            std::fs::remove_file(&failed).map_err(io_err(&failed))?;
        }
        crate::boot::sync_dir(&esp.join("simurvan"))?;
        vars.remove(&m.exec, "LoaderEntryDefault")?;
        vars.remove(&m.exec, "LoaderEntryOneShot")?;
        // The kept modules of a kernel no entry starts any more can go;
        // failing that is not a reason to doubt the new kernel.
        let _ = crate::modules::unstash(m);
        let _ = crate::modules::prune(m);
        // Written here when it can be; when not, the marker stays and the
        // boot check's own step ([`place_known_good`]) says why and tries
        // again on the next boot. The kernel's verdict is made either way.
        let _ = place_known_good(m);
        return Ok(if not_the_kernel.is_empty() {
            Check::Blessed
        } else {
            Check::BlessedWithProblems {
                problems: not_the_kernel,
            }
        });
    }
    // A kernel is recorded as failed only when this boot is proved to have
    // offered its trial: Limine started it and its menu had the trial
    // entry. Recording a boot that never offered it would keep a kernel
    // that never started from ever being tried (ADR 0057 d2), and a failed
    // trial cannot be taken back. Every other boot (the removable path's
    // known-good config, another loader, no loader named, a Limine that
    // published no list) is no verdict: the one-shot that boot used up is
    // set again and the trial marker stays (ADR 0059 decisions 8 and 9;
    // Saman, 2026-12-06 23:14 and 2026-12-07 00:15 +0330). A list that
    // cannot be read is no evidence either way: not judged, the one-shot is
    // set again, and the error says why.
    let oneshot_lost =
        std::fs::read_to_string(&trial).is_ok_and(|t| t.lines().any(|l| l == ONESHOT_LOST));
    match trial_on_offer(m) {
        Ok(Offer::Offered) if oneshot_lost => {
            rearm_trial(m, &trial, oneshot_lost)?;
            Ok(Check::OneShotLost { booted })
        }
        Ok(Offer::Offered) => {
            record_failed_trial(
                m,
                &esp,
                &format!("booted {booted} instead of {}", Own::Trial),
            )?;
            std::fs::remove_file(&trial).map_err(io_err(&trial))?;
            crate::boot::sync_dir(&esp.join("simurvan"))?;
            Ok(Check::Failed { booted })
        }
        Ok(why) => {
            if let Err(r) = rearm_trial(m, &trial, oneshot_lost) {
                return Err(Error::Invalid(format!(
                    "this boot ({booted}) is no verdict on the new kernel ({}), but setting its trial's one-shot again failed: {r}; the trial still waits, and the next boot through Limine is not judged either",
                    why.why_not()
                )));
            }
            Ok(Check::NotOffered { booted, why })
        }
        Err(e) => {
            let rearmed = match rearm_trial(m, &trial, oneshot_lost) {
                Ok(()) => String::new(),
                Err(r) => format!("; setting its one-shot again failed too: {r}"),
            };
            Err(Error::Invalid(format!(
                "this boot ({booted}) is not the trial, but whether its menu offered the trial cannot be told ({e}); the new kernel is not judged and its trial waits for the next boot{rearmed}"
            )))
        }
    }
}

/// Set [`Own::Trial`] as the one-shot again after a boot that did not
/// offer it. When that fails, the trial marker says so first
/// ([`ONESHOT_LOST`]): the next boot then has the trial in its menu but
/// not as the entry to start, and must not be read as a trial that failed.
/// Once the one-shot is set, a marker that said so is rewritten without it.
fn rearm_trial<E: Exec>(m: &Machine<E>, trial: &Path, marked: bool) -> Result<(), Error> {
    let esp = m.path(ESP);
    let text = std::fs::read_to_string(trial).map_err(io_err(trial))?;
    // A menu without the trial entry would ignore the one-shot again
    // (audit SYS-13). When it cannot be put back, the trial keeps waiting
    // and the caller says why; the one-shot was not lost, so no marker.
    let trial_id = ensure_trial_entry(m)?;
    if let Err(e) = EfiVars::of(m).set(&m.exec, "LoaderEntryOneShot", trial_id) {
        if !marked {
            crate::write_atomic(trial, format!("{text}{ONESHOT_LOST}\n").as_bytes())?;
            crate::boot::sync_dir(&esp.join("simurvan"))?;
        }
        return Err(e);
    }
    if marked {
        let kept: String = text
            .lines()
            .filter(|l| *l != ONESHOT_LOST)
            .flat_map(|l| [l, "\n"])
            .collect();
        crate::write_atomic(trial, kept.as_bytes())?;
        crate::boot::sync_dir(&esp.join("simurvan"))?;
    }
    Ok(())
}

/// What this boot's menu offered of [`Own::Trial`], as far as the Boot
/// Loader Interface proves it ([`trial_on_offer`]). Only
/// [`Offer::Offered`] lets a boot that started another entry count as a
/// failed trial; every other answer is no verdict (ADR 0059 decisions 8
/// and 9).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Offer {
    /// Limine started this boot, and the entries it published for its menu
    /// (`LoaderEntries`) have [`Own::Trial`].
    Offered,
    /// Limine started this boot from a menu without [`Own::Trial`].
    /// [`CONFIG`] always has it while a trial waits, so this was the
    /// removable path's [`KNOWN_GOOD_CONFIG`]: the firmware lost or ignored
    /// Simurvan's boot entry.
    KnownGoodOnly,
    /// Another loader started this boot (its `LoaderInfo`, as written).
    OtherLoader(String),
    /// Limine (this version) started this boot but published no
    /// `LoaderEntries`. Limine has published it since 12.7.0, which also
    /// began starting a one-shot given as an identifier; an older copy (a
    /// removable one not promoted yet) could not have started the trial.
    NoEntryList(String),
    /// UEFI, but no loader said which one it is (no `LoaderInfo`, or
    /// efivarfs cannot be read).
    UnknownLoader,
    /// Not started by UEFI firmware; Simurvan's Limine is UEFI only.
    NotUefi,
}

impl Offer {
    /// Why a boot with this answer is no verdict on a waiting trial, in
    /// the words the boot check and doctor show; empty for
    /// [`Offer::Offered`].
    pub fn why_not(&self) -> String {
        match self {
            Self::Offered => String::new(),
            Self::KnownGoodOnly => format!(
                "booted via the removable path's known-good config (/{KNOWN_GOOD_CONFIG}): the firmware lost or ignored Simurvan's boot entry"
            ),
            Self::OtherLoader(info) => format!("booted via another loader: {info}"),
            Self::NoEntryList(v) => format!(
                "booted via Limine {v}, which published no LoaderEntries, so whether its menu offered the trial cannot be proved"
            ),
            Self::UnknownLoader => "no loader said which one started this boot (no LoaderInfo variable, or the EFI variables cannot be read), so whether the trial was offered cannot be proved".to_owned(),
            Self::NotUefi => "this boot did not come through UEFI firmware, so Simurvan's Limine did not start it".to_owned(),
        }
    }
}

/// Whether the menu of this boot offered [`Own::Trial`]. Only Limine's
/// own list is evidence: the entries it published for this boot in
/// `LoaderEntries` (volatile, written on every UEFI boot before the
/// one-shot is read: Limine 12.11.1 menu.c:1932-1934, bli.c:235;
/// [`Own::Trial`] is fourth in [`CONFIG`], well inside the list's 2048
/// characters). Without `LoaderInfo` naming Limine, or without the list,
/// nothing proves the trial was offered.
///
/// # Errors
///
/// Fails when this boot came through Limine and the variable is set but
/// cannot be read as a list.
pub fn trial_on_offer<E: Exec>(m: &Machine<E>) -> Result<Offer, Error> {
    match running_loader(m) {
        Loader::Limine(v) => Ok(match EfiVars::of(m).get_list("LoaderEntries")? {
            None => Offer::NoEntryList(v),
            Some(offered) if offered.iter().any(|e| Own::from_id(e) == Some(Own::Trial)) => {
                Offer::Offered
            }
            Some(_) => Offer::KnownGoodOnly,
        }),
        Loader::Other(info) => Ok(Offer::OtherLoader(info)),
        Loader::Unknown => Ok(Offer::UnknownLoader),
        Loader::NotUefi => Ok(Offer::NotUefi),
    }
}

/// Write [`TRIAL_FAILED`]: `why` on its one first line, then the files that
/// failed, so the next update tries only a different kernel (see
/// [`disarm`]).
fn record_failed_trial<E: Exec>(m: &Machine<E>, esp: &Path, why: &str) -> Result<(), Error> {
    let what = read_config(m)
        .and_then(|c| current_files(&c))
        .ok()
        .and_then(|f| fingerprint(esp, &f))
        .unwrap_or_default();
    // A problem's text can carry a tool's multi-line output; the first line
    // is what doctor shows, and only the lines after it name files.
    let why = why.replace(['\n', '\r'], " ");
    crate::write_atomic(&esp.join(TRIAL_FAILED), format!("{why}\n{what}").as_bytes())
}

/// When a blessed trial left [`KNOWN_GOOD_PENDING`]: write
/// [`KNOWN_GOOD_CONFIG`] naming that slot, with the entry exactly as
/// [`CONFIG`] has it now, then drop the marker. Run by the boot check after
/// the kernel's verdict, never while an update is armed: that config is
/// the way back while [`CONFIG`] is being rewritten, so the two are never
/// written in the same window (ADR 0059). Returns whether it wrote.
///
/// # Errors
///
/// Fails when [`CONFIG`] cannot be read, has no such entry, the slot is not
/// complete, or the write does not read back; the marker then stays for
/// the next boot and the config before stays as it was.
pub fn place_known_good<E: Exec>(m: &Machine<E>) -> Result<bool, Error> {
    let esp = m.path(ESP);
    let pending = esp.join(KNOWN_GOOD_PENDING);
    let Ok(entry) = std::fs::read_to_string(&pending) else {
        return Ok(false);
    };
    if is_armed(m) {
        return Ok(false);
    }
    let entry = entry.trim();
    let slot = slot_of(entry).ok_or_else(|| {
        Error::Invalid(format!("{KNOWN_GOOD_PENDING} names `{entry}`, not a slot"))
    })?;
    write_known_good(m, slot)?;
    std::fs::remove_file(&pending).map_err(io_err(&pending))?;
    crate::boot::sync_dir(&esp.join("simurvan"))?;
    Ok(true)
}

/// Write [`KNOWN_GOOD_CONFIG`] with [`CONFIG`]'s entry for `slot` alone,
/// and read it back.
///
/// # Errors
///
/// Fails when the slot is not whole, [`CONFIG`] has no entry for it or
/// names a missing file, or the write does not read back; the config
/// before stays as it was.
fn write_known_good<E: Exec>(m: &Machine<E>, slot: &str) -> Result<(), Error> {
    refuse_enrolled_hash(m)?;
    let esp = m.path(ESP);
    let own = slot_entry(slot);
    slot_ok(&esp, slot).map_err(Error::Invalid)?;
    let e = read_config(m)?
        .entry(own)
        .cloned()
        .ok_or_else(|| Error::Invalid(format!("{CONFIG} has no `{own}` entry")))?;
    // One entry, booted without a menu: flat, as before ADR 0178, so a
    // boot through it names the slot as every Simurvan reads it.
    let config = Config {
        timeout: 0,
        look: false,
        layout: Layout::Flat,
        entries: vec![e],
        chains: Vec::new(),
        admin: Admin::default(),
    };
    let problems = config.problems(&esp);
    if !problems.is_empty() {
        return Err(Error::Invalid(format!(
            "refusing to write {KNOWN_GOOD_CONFIG}: {}",
            problems.join("; ")
        )));
    }
    let text = config.render();
    let path = esp.join(KNOWN_GOOD_CONFIG);
    if let Some(d) = path.parent() {
        std::fs::create_dir_all(d).map_err(io_err(d))?;
    }
    crate::fail_point("limine.known-good:write")?;
    crate::write_atomic(&path, text.as_bytes())?;
    if std::fs::read_to_string(&path).ok().as_deref() != Some(text.as_str()) {
        return Err(Error::Invalid(format!(
            "{KNOWN_GOOD_CONFIG} reads back different from what was written"
        )));
    }
    Ok(())
}

/// After the limine package changed: the copy the firmware entry starts gets
/// the new binary (written beside, synced, renamed, checked). The removable
/// copy keeps the previous one, which the firmware still finds when the new
/// one cannot be loaded, until a boot through the new one (see
/// [`promote_binary`]). Returns whether anything changed. `simurvan boot
/// limine-update` runs it.
///
/// # Errors
///
/// Fails when the package's binary is missing or a write does not verify;
/// the removable copy is untouched either way. Refused while a finished
/// rollback waits for the restart: the binary would be the old root's
/// (ADR 0100, audit RX-SY-11).
pub fn update_binary<E: Exec>(m: &Machine<E>) -> Result<bool, Error> {
    crate::rollback::refuse_if_reboot_pending(m)?;
    write_binary(m)
}

/// [`update_binary`]'s work, also what [`restore_binary`] puts back.
fn write_binary<E: Exec>(m: &Machine<E>) -> Result<bool, Error> {
    if !configured(m) {
        return Ok(false);
    }
    let esp = m.path(ESP);
    let (shipped_name, primary_name) = (limine_shipped(m.arch), limine_primary(m.arch));
    let shipped = m.path(&shipped_name);
    let primary = esp.join(&primary_name);
    if !shipped.is_file() {
        return Err(Error::Invalid(format!(
            "{shipped_name} is missing (is the limine package installed?)"
        )));
    }
    if primary.exists() && crate::boot::same_file(&shipped, &primary) {
        return Ok(false);
    }
    let len = std::fs::metadata(&shipped).map_err(io_err(&shipped))?.len();
    esp_check(m, len + (1 << 20))?;
    if let Some(d) = primary.parent() {
        std::fs::create_dir_all(d).map_err(io_err(d))?;
    }
    crate::fail_point("limine.binary:primary")?;
    let tmp = crate::boot::stage(&shipped, &primary)?;
    if let Err(e) = std::fs::rename(&tmp, &primary) {
        let _ = std::fs::remove_file(&tmp);
        return Err(io_err(&primary)(e));
    }
    crate::settle_rename(&primary).map_err(io_err(&primary))?;
    if !crate::boot::same_file(&shipped, &primary) {
        return Err(Error::Invalid(format!(
            "{primary_name} reads back different from {shipped_name}"
        )));
    }
    crate::write_atomic(
        &esp.join(LIMINE_PENDING),
        b"new Limine at /EFI/simurvan; /EFI/BOOT keeps the previous one\n",
    )?;
    Ok(true)
}

/// After an update was undone (audit SY-5): the root holds the limine
/// package from before it again, so the copy the firmware entry starts
/// goes back to that package's binary ([`update_binary`] rewrites it when
/// they differ), and a new Limine is no longer pending once the firmware
/// entry's copy is the removable one again. Without this, an undone update
/// left the new, untried Limine as the machine's loader. Returns whether
/// anything changed. Does nothing on a machine without Limine.
///
/// # Errors
///
/// Fails when the binary cannot be written back or the marker removed;
/// the undo then fails and is tried again.
pub fn restore_binary<E: Exec>(m: &Machine<E>) -> Result<bool, Error> {
    if !configured(m) {
        return Ok(false);
    }
    let mut changed = write_binary(m)?;
    let esp = m.path(ESP);
    let pending = esp.join(LIMINE_PENDING);
    let removable = esp.join(limine_removable(m.arch));
    if pending.exists()
        && removable.is_file()
        && crate::boot::same_file(&esp.join(limine_primary(m.arch)), &removable)
    {
        std::fs::remove_file(&pending).map_err(io_err(&pending))?;
        if let Some(d) = pending.parent() {
            crate::boot::sync_dir(d)?;
        }
        changed = true;
    }
    Ok(changed)
}

/// For a repair of a machine that cannot boot (the ISO's rescue, which
/// runs it before the system's own tools): every copy of Limine on the
/// EFI partition that is not whole is put back from the limine package's
/// binary, and returns the copies it put back. Each copy is written
/// beside its place, synced, renamed over it and read back, so a write
/// that fails (an EFI partition that is full) leaves the copy as it was
/// and no temp file behind, and the repair is run again until every copy
/// is whole. A copy that is another whole binary is kept, see
/// [`copy_lost`]; [`update_binary`] is what moves the firmware entry's
/// copy to a new package.
///
/// # Errors
///
/// Fails when a copy that is not whole cannot be put back: the package's
/// binary is missing, or a write or its read-back fails.
pub fn mend_binaries<E: Exec>(m: &Machine<E>) -> Result<Vec<String>, Error> {
    let esp = m.path(ESP);
    let shipped_name = limine_shipped(m.arch);
    let shipped = m.path(&shipped_name);
    let mut mended = Vec::new();
    for name in [limine_primary(m.arch), limine_removable(m.arch)] {
        let to = esp.join(&name);
        if !copy_lost(&to, &shipped)? {
            continue;
        }
        if !shipped.is_file() {
            return Err(Error::Invalid(format!(
                "{name} is missing or cut short, and {shipped_name} to put it back from is missing (is the limine package installed?)"
            )));
        }
        if let Some(d) = to.parent() {
            std::fs::create_dir_all(d).map_err(io_err(d))?;
        }
        let tmp = crate::boot::stage(&shipped, &to)?;
        let placed = crate::fail_point("limine.binary:mend")
            .and_then(|()| std::fs::rename(&tmp, &to).map_err(io_err(&to)));
        if let Err(e) = placed {
            let _ = std::fs::remove_file(&tmp);
            return Err(e);
        }
        crate::settle_rename(&to).map_err(io_err(&to))?;
        if !crate::boot::same_file(&shipped, &to) {
            return Err(Error::Invalid(format!(
                "{name} reads back different from {shipped_name}"
            )));
        }
        mended.push(name);
    }
    Ok(mended)
}

/// Whether the copy of Limine at `copy` is not whole: gone, empty, or the
/// start of `shipped` cut short (a copy straight onto its place that ran
/// out of space, or a power cut on FAT). A copy as long as `shipped` or
/// longer that differs from it is another whole binary and is kept: the
/// removable copy holds the previous Limine on purpose while a new one
/// waits for a boot through it ([`LIMINE_PENDING`]), and the firmware's
/// own loader while a move to Limine waits for its trial
/// ([`crate::migrate`]).
///
/// # Errors
///
/// Fails when the copy's place holds something that is not a file, or a
/// file there cannot be read.
fn copy_lost(copy: &Path, shipped: &Path) -> Result<bool, Error> {
    let md = match std::fs::metadata(copy) {
        Ok(md) => md,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(true),
        Err(e) => return Err(io_err(copy)(e)),
    };
    if !md.is_file() {
        return Err(Error::Invalid(format!("{} is not a file", copy.display())));
    }
    if md.len() == 0 {
        return Ok(true);
    }
    let Ok(whole) = std::fs::read(shipped) else {
        // Nothing to tell a cut copy by, and nothing to put back from.
        return Ok(false);
    };
    if md.len() >= u64::try_from(whole.len()).unwrap_or(u64::MAX) {
        return Ok(false);
    }
    let have = std::fs::read(copy).map_err(io_err(copy))?;
    Ok(whole.starts_with(&have))
}

/// The installed limine package's upstream version (`12.11.1` of
/// `12.11.1-1`), from pacman's database.
pub fn installed_limine_version<E: Exec>(m: &Machine<E>) -> Option<String> {
    let v = installed_limine_package(m)?;
    let v = v.rsplit_once('-').map_or(v.as_str(), |(up, _)| up);
    let v = v.split_once(':').map_or(v, |(_, up)| up);
    Some(v.to_owned())
}

/// The installed limine package's full version (`12.11.1-1`), from
/// pacman's database.
pub fn installed_limine_package<E: Exec>(m: &Machine<E>) -> Option<String> {
    let dir = m.path("/var/lib/pacman/local");
    let entry = std::fs::read_dir(dir)
        .ok()?
        .filter_map(Result::ok)
        .find(|e| {
            let n = e.file_name().to_string_lossy().into_owned();
            n.strip_prefix("limine-")
                .is_some_and(|r| r.starts_with(|c: char| c.is_ascii_digit()))
        })?;
    let desc = std::fs::read_to_string(entry.path().join("desc")).ok()?;
    let mut lines = desc.lines();
    while let Some(l) = lines.next() {
        if l == "%VERSION%" {
            return lines.next().map(str::to_owned);
        }
    }
    None
}

/// Whether this boot came through the copy at `/EFI/simurvan`: the loader
/// names it in `LoaderImageIdentifier`, or `LoaderInfo` holds a brand only
/// that copy carries. Limine 12.11 sets `LoaderInfo` ("Limine 12.11.1")
/// but not `LoaderImageIdentifier` (ISO E2E run 46332926536). A rebuild of
/// one upstream version (12.11.1-1 to 12.11.1-2) carries the brand of the
/// removable copy too, so then `LoaderInfo` proves nothing and the new
/// binary keeps waiting (audit L1). Only copies read whole count: a copy
/// that cannot be read proves nothing either way.
fn booted_through_primary<E: Exec>(m: &Machine<E>, esp: &Path) -> bool {
    let vars = EfiVars::of(m);
    let image = vars
        .get("LoaderImageIdentifier")
        .unwrap_or_default()
        .replace('/', "\\")
        .to_ascii_lowercase();
    if image.contains("\\efi\\simurvan\\") {
        return true;
    }
    vars.get("LoaderInfo")
        .filter(|info| info.starts_with("Limine "))
        .is_some_and(|info| {
            let brand = wide(&info);
            holds(&esp.join(limine_primary(m.arch)), &brand) == Some(true)
                && holds(&esp.join(limine_removable(m.arch)), &brand) == Some(false)
        })
}

/// `text` as a UEFI binary carries it (`L"Limine 12.11.1"`): UTF-16LE with
/// its NUL.
fn wide(text: &str) -> Vec<u8> {
    text.encode_utf16()
        .chain([0])
        .flat_map(u16::to_le_bytes)
        .collect()
}

/// Whether the file at `path` holds `needle`; `None` when it cannot be
/// read, so a failed read is never taken for an answer.
fn holds(path: &Path, needle: &[u8]) -> Option<bool> {
    let bytes = std::fs::read(path).ok()?;
    Some(bytes.windows(needle.len()).any(|w| w == needle))
}

/// During the boot check: when a new Limine is pending and this boot came
/// through the copy at `/EFI/simurvan` ([`booted_through_primary`]), the
/// removable copy gets it too. Without that evidence nothing changes: the
/// previous binary stays the fallback.
///
/// # Errors
///
/// Fails when a write does not verify.
pub fn promote_binary<E: Exec>(m: &Machine<E>) -> Result<bool, Error> {
    let esp = m.path(ESP);
    let pending = esp.join(LIMINE_PENDING);
    if !pending.exists() || !booted_through_primary(m, &esp) {
        return Ok(false);
    }
    let (primary_name, removable_name) = (limine_primary(m.arch), limine_removable(m.arch));
    let primary = esp.join(&primary_name);
    let removable = esp.join(&removable_name);
    if let Some(d) = removable.parent() {
        std::fs::create_dir_all(d).map_err(io_err(d))?;
    }
    crate::fail_point("limine.binary:removable")?;
    let tmp = crate::boot::stage(&primary, &removable)?;
    if let Err(e) = std::fs::rename(&tmp, &removable) {
        let _ = std::fs::remove_file(&tmp);
        return Err(io_err(&removable)(e));
    }
    crate::settle_rename(&removable).map_err(io_err(&removable))?;
    if !crate::boot::same_file(&primary, &removable) {
        return Err(Error::Invalid(format!(
            "{removable_name} reads back different from {primary_name}"
        )));
    }
    std::fs::remove_file(&pending).map_err(io_err(&pending))?;
    Ok(true)
}

/// Files every entry of the config names, as `(entry, file)`, for the
/// update's health check.
pub fn entry_files(esp: &Path) -> Vec<(String, String)> {
    let Ok(text) = std::fs::read_to_string(esp.join(CONFIG)) else {
        return Vec::new();
    };
    let Ok(c) = Config::parse(&text) else {
        return vec![(CONFIG.to_owned(), CONFIG.to_owned() + " (does not parse)")];
    };
    c.entries
        .iter()
        .flat_map(|e| {
            std::iter::once(&e.kernel)
                .chain(&e.modules)
                .map(|f| (c.title_of(e.own).to_owned(), f.clone()))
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
    use crate::fake::Script;

    // The identifiers the boot variables carry for Simurvan's entries in
    // the menu every config is written in here (ADR 0178).
    const ENTRY_CURRENT: &str = Own::Current.menu_id();
    const ENTRY_PREVIOUS_A: &str = Own::PreviousA.menu_id();
    const ENTRY_PREVIOUS_B: &str = Own::PreviousB.menu_id();
    const ENTRY_TRIAL: &str = Own::Trial.menu_id();
    const ENTRY_FALLBACK: &str = Own::Fallback.menu_id();

    fn files() -> KernelFiles {
        KernelFiles::arch_linux(Some("intel-ucode.img"))
    }
    fn esp_with_kernel(t: &Path) -> PathBuf {
        let esp = t.join("boot");
        for (n, body) in [
            ("vmlinuz-linux", "K1"),
            ("intel-ucode.img", "U1"),
            ("initramfs-linux.img", "I1"),
            ("initramfs-linux-fallback.img", "F1"),
        ] {
            assert!(std::fs::create_dir_all(&esp).is_ok());
            assert!(std::fs::write(esp.join(n), body).is_ok());
        }
        esp
    }
    fn m(t: &Path, s: Script) -> Machine<Script> {
        Machine {
            root: t.to_owned(),
            exec: s,
            arch: crate::Arch::X86_64,
        }
    }

    fn efi(t: &Path, name: &str, guid: &str, bytes: &[u8]) {
        let d = t.join("sys/firmware/efi/efivars");
        assert!(std::fs::create_dir_all(&d).is_ok());
        assert!(std::fs::write(d.join(format!("{name}-{guid}")), bytes).is_ok());
    }
    fn info(t: &Path, v: &str) {
        let mut b = ATTRS.to_vec();
        b.extend(v.encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
        efi(t, "LoaderInfo", LOADER_GUID, &b);
    }
    const PART: [u8; 16] = [
        0x78, 0x56, 0x34, 0x12, 0x34, 0x12, 0x78, 0x56, 0x9a, 0xbc, 0xde, 0xf0, 0x11, 0x22, 0x33,
        0x44,
    ];

    #[test]
    fn the_four_parts_of_limine_state_are_read_separately() {
        let t = tempfile::tempdir().expect("temp dir");
        let mm = m(t.path(), Script::default());
        // Nothing at all: not UEFI, nothing installed, unreadable entries.
        assert_eq!(
            state(&mm),
            State {
                installed: None,
                configured: false,
                registered: None,
                running: Loader::NotUefi,
            }
        );
        // A stale config alone is "configured", never "running".
        let conf = t.path().join("boot/limine");
        assert!(std::fs::create_dir_all(&conf).is_ok());
        assert!(std::fs::write(conf.join("limine.conf"), "timeout: 0\n").is_ok());
        assert!(std::fs::create_dir_all(t.path().join("sys/firmware/efi/efivars")).is_ok());
        let st = state(&mm);
        assert!(st.configured);
        assert_eq!(st.running, Loader::Unknown);
        assert_eq!(st.registered, Some(false));
        // Another loader started this boot.
        info(t.path(), "systemd-boot 258.2-1-arch");
        assert_eq!(
            running_loader(&mm),
            Loader::Other("systemd-boot 258.2-1-arch".into())
        );
        // Limine started it; the entry exists but BootOrder leaves it out.
        info(t.path(), "Limine 12.11.1");
        assert_eq!(running_loader(&mm), Loader::Limine("12.11.1".into()));
        efi(
            t.path(),
            "Boot0003",
            GLOBAL_GUID,
            &load_option_bytes("Simurvan", PART, "\\EFI\\simurvan\\BOOTX64.EFI"),
        );
        efi(
            t.path(),
            "Boot0000",
            GLOBAL_GUID,
            &load_option_bytes(
                "Microsoft Boot Manager",
                PART,
                "\\EFI\\Microsoft\\Boot\\bootmgfw.efi",
            ),
        );
        assert_eq!(state(&mm).registered, Some(false));
        efi(
            t.path(),
            "BootOrder",
            GLOBAL_GUID,
            &[7, 0, 0, 0, 3, 0, 0, 0],
        );
        assert_eq!(state(&mm).registered, Some(true));
        let es = firmware_entries(&mm).unwrap_or_default();
        assert_eq!(es.len(), 2);
        let ours = simurvan_entry(Arch::X86_64, &es);
        assert_eq!(ours.map(|e| e.number), Some(3));
        assert_eq!(ours.map(|e| e.description.as_str()), Some("Simurvan"));
        assert_eq!(
            ours.and_then(|e| e.partition.clone()).as_deref(),
            Some("12345678-1234-5678-9abc-def011223344")
        );
        // Installed and pinned versions, from pacman's database and the pins file.
        let db = t.path().join("var/lib/pacman/local/limine-12.11.1-1");
        assert!(std::fs::create_dir_all(&db).is_ok());
        assert!(
            std::fs::write(db.join("desc"), "%NAME%\nlimine\n\n%VERSION%\n12.11.1-1\n").is_ok()
        );
        assert_eq!(state(&mm).installed.as_deref(), Some("12.11.1-1"));
        assert_eq!(installed_limine_version(&mm).as_deref(), Some("12.11.1"));
        assert_eq!(pinned_limine(&mm), None);
        let pins = t.path().join("usr/lib/simurvan-snapshot");
        assert!(std::fs::create_dir_all(&pins).is_ok());
        assert!(std::fs::write(pins.join("pins"), "# pins\nlimine 12.11.1-1\n").is_ok());
        assert_eq!(pinned_limine(&mm).as_deref(), Some("12.11.1-1"));
    }

    #[test]
    fn malformed_firmware_entries_are_skipped_not_misread() {
        let t = tempfile::tempdir().expect("temp dir");
        let mm = m(t.path(), Script::default());
        let good = load_option_bytes("Simurvan", PART, "\\EFI\\simurvan\\BOOTX64.EFI");
        // Cut inside the device path, a zero-length node, a name that is not Boot####.
        efi(t.path(), "Boot0001", GLOBAL_GUID, &good[..good.len() - 10]);
        let mut zero = good.clone();
        let at = zero.len() - 4 - (2 * 26 + 4) - 42;
        zero[at + 2] = 0;
        zero[at + 3] = 0;
        efi(t.path(), "Boot0002", GLOBAL_GUID, &zero);
        efi(t.path(), "BootNext", GLOBAL_GUID, &good);
        efi(
            t.path(),
            "Boot0004",
            "00000000-0000-0000-0000-000000000000",
            &good,
        );
        assert_eq!(firmware_entries(&mm), Some(vec![]));
        assert_eq!(running_loader(&mm), Loader::Unknown);
    }

    #[test]
    fn standard_config_renders_and_reads_back() {
        let c = standard(&files(), "root=UUID=x rw rootflags=subvol=@ quiet");
        assert_eq!(c.entries.len(), 5);
        assert_eq!(c.entries[3].own, Own::Trial);
        assert!(c.entries[3].cmdline.ends_with(TRIAL_ARGS));
        assert_eq!(c.entries[0].own, Own::Current);
        assert_eq!(c.entries[1].kernel, "simurvan/slot-a/vmlinuz-linux");
        assert_eq!(
            c.entries[1].modules,
            vec![
                "simurvan/slot-a/intel-ucode.img",
                "simurvan/slot-a/initramfs-linux.img"
            ]
        );
        assert_eq!(
            c.entries[4].modules,
            vec!["intel-ucode.img", "initramfs-linux-fallback.img"]
        );
        let text = c.render();
        assert!(
            text.contains("\n/Simurvan\n    protocol: linux\n    path: boot():/vmlinuz-linux\n")
        );
        assert!(!text.contains("default_entry"));
        assert_eq!(Config::parse(&text).ok(), Some(c));
    }

    fn boot_manager() -> Chain {
        Chain {
            title: MICROSOFT_TITLE.into(),
            path: "guid(0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f):/EFI/Microsoft/Boot/bootmgfw.efi"
                .into(),
            comment: "Microsoft Boot Manager".into(),
            extra: Vec::new(),
        }
    }

    #[test]
    fn the_look_and_other_systems_render_and_read_back() {
        let c = standard(&files(), "quiet")
            .with_look()
            .with_chains(vec![boot_manager()]);
        assert_eq!(c.timeout, TIMEOUT_WITH_OTHERS);
        let text = c.render();
        // No name and no Limine version over the menu (ADR 0176): the
        // branding set, empty, without a space after the colon.
        assert!(text.contains("\ninterface_branding:\n"));
        assert!(text.contains("wallpaper: boot():/limine/simurvan.png\n"));
        // Other systems close Simurvan's block (ADR 0131: the admin's own
        // entries come after its end mark).
        assert!(text.ends_with(&format!(
            "\n/{MICROSOFT_TITLE}\n    comment: Microsoft Boot Manager\n    protocol: efi\n    path: guid(0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f):/EFI/Microsoft/Boot/bootmgfw.efi\n\n# simurvan:end\n"
        )));
        // Global options come before the first entry.
        let first_entry = text.find("\n/").unwrap_or(0);
        assert!(text.find("terse: yes").is_some_and(|i| i < first_entry));
        assert_eq!(Config::parse(&text).ok(), Some(c.clone()));
        // No other system: no menu, as ADR 0021 had it.
        assert_eq!(c.with_chains(vec![]).timeout, 0);
    }

    #[test]
    fn the_look_is_simurvans_and_a_value_of_the_admins_is_theirs() {
        let one = "timeout: 0\n/simurvan\n protocol: linux\n path: boot():/k\n";
        let look = LOOK.iter().fold(String::new(), |mut acc, (k, v)| {
            let _ = writeln!(acc, "{k}: {v}");
            acc
        });
        let full = format!("timeout: 0\n{look}/simurvan\n protocol: linux\n path: boot():/k\n");
        assert!(Config::parse(&full).is_ok_and(|c| c.look && c.admin == Admin::default()));
        assert!(Config::parse(one).is_ok_and(|c| !c.look));
        // A line of the look taken out: the look is still Simurvan's, and
        // the next write puts the line back (an admin who wants it
        // otherwise sets a value of their own).
        let partial = format!(
            "timeout: 0\n{}/simurvan\n protocol: linux\n path: boot():/k\n",
            &look[..look.find("wallpaper").unwrap_or(0)]
        );
        let c = Config::parse(&partial);
        assert!(c.as_ref().is_ok_and(|c| c.look), "{c:?}");
        assert!(c.is_ok_and(|c| c.render().contains("\nwallpaper_style: centered\n")));
        // Another value: the admin's, written in place of Simurvan's.
        let changed = full.replace("backdrop: 1A1D24", "backdrop: 000000");
        let c = Config::parse(&changed);
        assert!(
            c.as_ref()
                .is_ok_and(|c| c.look && c.admin.globals == ["backdrop: 000000"]),
            "{c:?}"
        );
        let text = c.map(|c| c.render()).unwrap_or_default();
        assert!(text.contains(
            "\n# simurvan:admin-owned backdrop; Simurvan's value: 1A1D24\nbackdrop: 000000\n"
        ));
        assert!(!text.contains("backdrop: 1A1D24\n"), "{text}");
        assert!(Config::parse(&text).is_ok_and(|b| b.render() == text));
        // The same value twice: the second line is the admin's.
        let twice = full.replace("terse: yes\n", "terse: yes\nterse: yes\n");
        assert!(Config::parse(&twice).is_ok_and(|c| c.admin.globals == ["terse: yes"]));
    }

    #[test]
    fn other_systems_are_chainloaded_by_partition_and_come_last() {
        let lin = "timeout: 5\n/simurvan\n protocol: linux\n path: boot():/k\n";
        let ok = format!(
            "{lin}/w\n comment: Microsoft Boot Manager\n protocol: efi\n path: guid(0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f):/EFI/Microsoft/Boot/bootmgfw.efi\n"
        );
        assert!(
            Config::parse(&ok).is_ok_and(
                |c| c.chains.len() == 1 && c.chains[0].comment == "Microsoft Boot Manager"
            )
        );
        for bad in [
            // A loader on Simurvan's own partition, or by drive number, or hashed.
            format!("{lin}/w\n protocol: efi\n path: boot():/EFI/x.efi\n"),
            format!("{lin}/w\n protocol: efi\n path: hdd(1:1):/EFI/x.efi\n"),
            format!(
                "{lin}/w\n protocol: efi\n path: guid(0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f):/EFI/x.efi#ab\n"
            ),
            format!("{lin}/w\n protocol: efi\n path: guid(not-a-guid):/EFI/x.efi\n"),
            format!(
                "{lin}/w\n protocol: efi\n path: guid(0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f):/../x.efi\n"
            ),
            // Two protocols.
            format!("{lin}/w\n protocol: efi\n protocol: linux\n path: boot():/k\n"),
        ] {
            // Not a system Simurvan chainloads (ADR 0023 decision 3): the
            // admin's own entry, kept as it is after Simurvan's (ADR 0131).
            let c = Config::parse(&bad);
            assert!(
                c.as_ref().is_ok_and(|c| c.chains.is_empty()
                    && c.admin.entries.first().map(String::as_str) == Some("/w")),
                "{bad:?}: {c:?}"
            );
        }
        // An option the admin added to a system Simurvan found stays on it.
        let res = format!(
            "{lin}/w\n comment: Microsoft Boot Manager\n protocol: efi\n path: guid(0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f):/EFI/x.efi\n cmdline: x\n"
        );
        assert!(
            Config::parse(&res)
                .is_ok_and(|c| c.chains.len() == 1 && c.chains[0].extra == [" cmdline: x"])
        );
        // Simurvan's entries come first however the file had them.
        let after = "timeout: 5\n/w\n protocol: efi\n path: guid(0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f):/EFI/x.efi\n/simurvan\n protocol: linux\n path: boot():/k\n";
        let c = Config::parse(after);
        assert!(
            c.as_ref()
                .is_ok_and(|c| c.entries.len() == 1 && c.chains.len() == 1),
            "{c:?}"
        );
        let text = c.map(|c| c.render()).unwrap_or_default();
        assert!(text.find("/simurvan\n") < text.find("/w\n"), "{text}");
    }

    #[test]
    fn problems_cover_the_wallpaper_and_other_systems() {
        let t = tempfile::tempdir().expect("temp dir");
        let esp = esp_with_kernel(t.path());
        let mut c = standard(&files(), "quiet").with_look();
        c.entries.truncate(1);
        assert!(c.problems(&esp).iter().any(|p| p.contains("wallpaper")));
        assert!(std::fs::create_dir_all(esp.join("limine")).is_ok());
        assert!(std::fs::write(esp.join(WALLPAPER), "png").is_ok());
        assert_eq!(c.problems(&esp), Vec::<String>::new());
        let mut w = boot_manager();
        w.title = ENTRY_CURRENT.into();
        let c2 = c.clone().with_chains(vec![w]);
        assert!(c2.problems(&esp).iter().any(|p| p.contains("twice")));
        let mut w = boot_manager();
        w.comment = String::new();
        assert!(
            c.with_chains(vec![w])
                .problems(&esp)
                .iter()
                .any(|p| p.contains("comment"))
        );
    }

    /// Audit UI-17: the libalpm hook that runs `simurvan boot
    /// limine-update` triggered only on `usr/share/limine/BOOTX64.EFI`, so
    /// on aarch64 (the package is `arch=(x86_64 aarch64)`) a new Limine
    /// never reached the EFI partition. It names the shipped binary of
    /// every row of the architecture table, and nothing else.
    #[test]
    fn the_limine_hook_fires_for_every_architectures_binary() {
        let hook = include_str!("../../../system/usr/share/libalpm/hooks/96-simurvan-limine.hook");
        let targets: Vec<&str> = hook
            .lines()
            .filter_map(|l| l.strip_prefix("Target = "))
            .collect();
        let want: Vec<String> = [Arch::X86_64, Arch::Aarch64]
            .into_iter()
            .map(|a| limine_shipped(a).trim_start_matches('/').to_owned())
            .collect();
        assert_eq!(targets, want);
    }

    /// Audit SY-7: other systems' loaders carry UEFI's machine name in
    /// their file names; an arm64 machine looked only for `shimx64.efi`,
    /// `grubx64.efi` and `systemd-bootx64.efi`, so it offered none of its
    /// own systems. Each machine looks for its own architecture's names.
    #[test]
    fn other_systems_are_found_by_their_own_architectures_loader_names() {
        let t = tempfile::tempdir().expect("temp dir");
        for rel in [
            "EFI/otheros/shimaa64.efi",
            "EFI/otheros/grubaa64.efi",
            "EFI/arch/systemd-bootaa64.efi",
            "EFI/thirdos/grubx64.efi",
        ] {
            let p = t.path().join(rel);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(&p)).is_ok());
            assert!(std::fs::write(&p, "efi").is_ok());
        }
        let found = |arch| -> Vec<String> {
            loaders_on(arch, t.path(), "0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f")
                .into_iter()
                .map(|c| c.path.rsplit('/').next().unwrap_or_default().to_owned())
                .collect()
        };
        let mut arm = found(Arch::Aarch64);
        arm.sort();
        assert_eq!(arm, ["shimaa64.efi", "systemd-bootaa64.efi"]);
        assert_eq!(found(Arch::X86_64), ["grubx64.efi"]);
    }

    #[test]
    fn other_systems_are_found_on_every_esp_but_simurvans_and_nothing_is_written() {
        let t = tempfile::tempdir().expect("temp dir");
        let mk = |rel: &str| {
            let p = t.path().join(rel);
            if let Some(d) = p.parent() {
                let _ = std::fs::create_dir_all(d);
            }
            let _ = std::fs::write(&p, "efi");
        };
        // The other system's ESP, not mounted: mounted read-only under the scratch dir.
        mk("tmp/s/0/EFI/Microsoft/Boot/bootmgfw.efi");
        mk("tmp/s/0/EFI/Boot/bootx64.efi");
        mk("tmp/s/0/EFI/otheros/shimx64.efi");
        mk("tmp/s/0/EFI/otheros/grubx64.efi");
        // A second disk's ESP, already mounted somewhere.
        mk("media/esp2/efi/thirdos/grubx64.efi");
        mk("media/esp2/efi/empty/readme.txt");
        let json = r#"{"blockdevices":[
          {"path":"/dev/nvme0n1p1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"0F6A1D7C-2B3E-4C5D-8E9F-0A1B2C3D4E5F","fstype":"vfat","mountpoints":[null]},
          {"path":"/dev/nvme0n1p2","parttype":"e3c9e316-0b5c-4db8-817d-f92df00215ae","partuuid":"11111111-2222-3333-4444-555555555555","fstype":null,"mountpoints":[null]},
          {"path":"/dev/nvme0n1p3","parttype":"ebd0a0a2-b9e5-4433-87c0-68b6b72699c7","partuuid":"22222222-2222-3333-4444-555555555555","fstype":"ntfs","mountpoints":[null]},
          {"path":"/dev/nvme0n1p4","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee","fstype":"vfat","mountpoints":["/boot"]},
          {"path":"/dev/sda1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"33333333-2222-3333-4444-555555555555","fstype":"vfat","mountpoints":["/media/esp2"]},
          {"path":"/dev/sdb1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"44444444-2222-3333-4444-555555555555","fstype":"vfat","mountpoints":[null]}
        ]}"#;
        let s = Script::default()
            .out(
                "lsblk -J -l -o PATH,PARTTYPE,PARTUUID,FSTYPE,MOUNTPOINTS",
                json,
            )
            .out("mkdir -p /tmp/s/0", "")
            .out(
                "mount -t vfat -o ro,nosuid,nodev,noexec /dev/nvme0n1p1 /tmp/s/0",
                "",
            )
            .out("umount /tmp/s/0", "")
            // A damaged ESP that will not mount is skipped.
            .out("mkdir -p /tmp/s/5", "")
            .fail(
                "mount -t vfat -o ro,nosuid,nodev,noexec /dev/sdb1 /tmp/s/5",
                "bad superblock",
            );
        let mm = m(t.path(), s);
        let found = other_systems(
            &mm,
            Some("AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"),
            "/tmp/s",
            &[],
        );
        assert!(mm.exec.done(), "{:?}", mm.exec.seen());
        let Others {
            chains: found,
            unread,
        } = found.unwrap_or_default();
        // The damaged ESP is named, with mount's words (ADR 0062 decision 5).
        assert_eq!(unread.len(), 1, "{unread:?}");
        assert!(
            unread[0].to_string().starts_with("/dev/sdb1 (")
                && unread[0].to_string().contains("bad superblock")
                && unread[0].kept.is_empty(),
            "{unread:?}"
        );
        let titles: Vec<&str> = found.iter().map(|c| c.title.as_str()).collect();
        assert_eq!(titles, [MICROSOFT_TITLE, "Otheros", "Thirdos"], "{found:?}");
        assert_eq!(
            found[0].path,
            "guid(0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f):/EFI/Microsoft/Boot/bootmgfw.efi"
        );
        assert_eq!(
            found[1].path,
            "guid(0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f):/EFI/otheros/shimx64.efi"
        );
        assert!(found[2].path.ends_with("):/efi/thirdos/grubx64.efi"));
        // Only Microsoft's boot manager counts (ADR 0062: the clock).
        let managers: Vec<bool> = found.iter().map(Chain::is_microsoft_boot_manager).collect();
        assert_eq!(managers, [true, false, false]);
        let named_alike = Chain {
            title: "other-microsoftold".into(),
            path: "guid(0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f):/EFI/MicrosoftOld/grubx64.efi".into(),
            comment: "Microsoft Boot Manager".into(),
            extra: Vec::new(),
        };
        assert!(!named_alike.is_microsoft_boot_manager());
        // Every one of them is a config Simurvan would write.
        let c = standard(&files(), "quiet").with_chains(found);
        assert!(Config::parse(&c.render()).is_ok_and(|r| r == c));
    }

    /// SY-8: an option Simurvan does not write, added by hand, is read and
    /// kept instead of stopping every update before its snapshot.
    #[test]
    fn a_hand_added_global_option_is_read_and_kept() {
        let mut text = standard(&files(), "quiet").render();
        text = text.replacen(
            "timeout: 0\n",
            "timeout: 0\nverbose: yes\ngraphics: no\n",
            1,
        );
        let c = Config::parse(&text);
        assert!(c.is_ok(), "{c:?}");
        let back = c.map(|c| c.render()).unwrap_or_default();
        assert!(back.contains("\nverbose: yes\n"), "{back}");
        assert!(back.contains("\ngraphics: no\n"), "{back}");
    }

    /// SY-8: an admin's own menu entry, after Simurvan's, is read and kept
    /// byte for byte; a `#` inside a value is part of it, not a comment.
    #[test]
    fn an_admins_own_entry_is_kept_with_its_inline_hash() {
        let mine = "/my-arch\n    protocol: linux\n    path: boot():/vmlinuz-linux-lts#0123abcd\n    cmdline: root=LABEL=x#1 quiet\n";
        let text = format!("{}\n{mine}", standard(&files(), "quiet").render());
        let c = Config::parse(&text);
        assert!(c.is_ok(), "{c:?}");
        let back = c.map(|c| c.render()).unwrap_or_default();
        assert!(back.ends_with(mine), "{back}");
    }

    /// SY-8: a config saved with CRLF line endings and an entry title that
    /// is not ASCII reads, and the admin's lines keep their bytes.
    #[test]
    fn a_crlf_config_with_a_non_ascii_title_reads_and_keeps_its_bytes() {
        let mine = "/سیستم قدیمی\r\n    protocol: efi\r\n    path: guid(0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f):/EFI/Microsoft/Boot/bootmgfw.efi\r\n";
        let text = format!(
            "{}\r\n{mine}",
            standard(&files(), "quiet").render().replace('\n', "\r\n")
        );
        let c = Config::parse(&text);
        assert!(c.is_ok(), "{c:?}");
        let back = c.map(|c| c.render()).unwrap_or_default();
        assert!(back.contains(mine), "{back:?}");
    }

    #[test]
    fn parse_refuses_what_would_break_simurvans_boot() {
        let ok = "timeout: 0\n/simurvan\n protocol: linux\n path: boot():/k\n";
        assert!(Config::parse(ok).is_ok());
        for bad in [
            "timeout: 0\ndefault_entry: 2\n/simurvan\n protocol: linux\n path: boot():/k\n",
            "timeout: 0\nremember_last_entry: yes\n/simurvan\n protocol: linux\n path: boot():/k\n",
            // In an entry Limine ignores it, but no one should think it set.
            "timeout: 0\n/mine\n protocol: linux\n path: boot():/k\n default_entry: 2\n",
            "timeout: 0\n/simurvan\n protocol: linux\n path: hdd(1:1):/k\n",
            "timeout: 0\n/simurvan\n protocol: linux\n path: boot():/k#abc\n",
            "timeout: 0\n/simurvan\n protocol: linux\n module_path: boot():/k#abc\n path: boot():/k\n",
            "timeout: 0\n/simurvan\n protocol: linux\n",
            "timeout: 0\n/simurvan\n//b\n protocol: linux\n path: boot():/k\n",
            "# simurvan:admin-owned timeout; Simurvan's value: soon\ntimeout: 3\n",
            "# simurvan:admin-owned verbose; Simurvan's value: yes\nverbose: yes\n",
        ] {
            assert!(Config::parse(bad).is_err(), "accepted: {bad:?}");
        }
        // What the admin may write: their own options and entries, a
        // Simurvan title with another protocol (not Simurvan's then), and
        // lines Limine itself would not understand, all kept verbatim.
        for (text, globals, entries) in [
            ("timeout: 0\nwallpaper: boot():/w.png\n", 1, 0),
            ("timeout: soon\n", 1, 0),
            ("timeout 0\n", 1, 0),
            ("/simurvan\n path: boot():/k\n", 0, 2),
            (
                "timeout: 0\n/a\n protocol: linux\n path: boot():/k#abc\n//b\n protocol: linux\n",
                0,
                5,
            ),
        ] {
            let c = Config::parse(text);
            assert!(
                c.as_ref().is_ok_and(|c| c.admin.globals.len() == globals
                    && c.admin.entries.len() == entries
                    && c.entries.is_empty()),
                "{text:?}: {c:?}"
            );
        }
    }

    #[test]
    fn problems_name_missing_and_empty_files_and_bad_titles() {
        let t = tempfile::tempdir().expect("temp dir");
        let esp = esp_with_kernel(t.path());
        let mut c = standard(&files(), "quiet");
        // The slots are empty: those entries name missing files.
        let p = c.problems(&esp);
        assert!(
            p.iter()
                .any(|x| x.contains("simurvan/slot-a/vmlinuz-linux is missing")),
            "{p:?}"
        );
        c.entries.truncate(1);
        assert_eq!(c.problems(&esp), Vec::<String>::new());
        assert!(std::fs::write(esp.join("initramfs-linux.img"), "").is_ok());
        assert!(c.problems(&esp).iter().any(|x| x.contains("empty")));
        c.entries.push(c.entries[0].clone());
        assert!(c.problems(&esp).iter().any(|x| x.contains("twice")));
        c.chains.push(Chain {
            title: "/nested".into(),
            path: "guid(01234567-89ab-cdef-0123-456789abcdef):/EFI/x/x.efi".into(),
            comment: "x".into(),
            extra: Vec::new(),
        });
        assert!(
            c.problems(&esp)
                .iter()
                .any(|x| x.contains("not one line of plain text"))
        );
        assert!(
            Config {
                timeout: 0,
                look: false,
                layout: Layout::Menu,
                entries: vec![],
                chains: vec![],
                admin: Admin::default(),
            }
            .problems(&esp)
            .contains(&"no entries".to_owned())
        );
    }

    #[test]
    fn write_config_checks_keeps_prev_and_reads_back() {
        let t = tempfile::tempdir().expect("temp dir");
        let esp = esp_with_kernel(t.path());
        let mm = m(t.path(), Script::default());
        let full = standard(&files(), "quiet");
        // Slots empty: refused, nothing written.
        assert!(write_config(&mm, &full).is_err());
        assert!(!esp.join(CONFIG).exists());
        let mut one = full.clone();
        one.entries.truncate(1);
        assert!(write_config(&mm, &one).is_ok());
        assert_eq!(read_config(&mm).ok(), Some(one.clone()));
        // Fill both slots, then the full config goes in; the old one is kept.
        assert!(fill_slot(&esp, SLOT_A, &esp, &files()).is_ok());
        assert!(fill_slot(&esp, SLOT_B, &esp, &files()).is_ok());
        assert!(write_config(&mm, &full).is_ok());
        assert_eq!(read_config(&mm).ok(), Some(full));
        let prev = std::fs::read_to_string(esp.join(CONFIG_PREV)).unwrap_or_default();
        assert_eq!(Config::parse(&prev).ok(), Some(one));
    }

    #[test]
    fn a_failed_config_write_leaves_the_current_one() {
        let t = tempfile::tempdir().expect("temp dir");
        let esp = esp_with_kernel(t.path());
        let mm = m(t.path(), Script::default());
        let mut one = standard(&files(), "quiet");
        one.entries.truncate(1);
        assert!(write_config(&mm, &one).is_ok());
        let mut two = one.clone();
        two.entries[0].cmdline = "quiet splash".into();
        for fp in ["limine.config:prev", "limine.config:write"] {
            crate::failpoint::arm(fp);
            assert!(write_config(&mm, &two).is_err());
            crate::failpoint::disarm_all();
            assert_eq!(read_config(&mm).ok(), Some(one.clone()), "after {fp}");
        }
        let _ = esp;
    }

    #[test]
    fn a_config_that_reads_back_wrong_says_it_already_replaced_the_old_one() {
        // The read-back runs after the rename: by then the new file is the
        // config Limine reads, and the error must not suggest otherwise
        // (audit SYS-05).
        let t = tempfile::tempdir().expect("temp dir");
        let esp = esp_with_kernel(t.path());
        let mm = m(t.path(), Script::default());
        let mut one = standard(&files(), "quiet");
        one.entries.truncate(1);
        assert!(write_config(&mm, &one).is_ok());
        let mut two = one.clone();
        two.entries[0].cmdline = "quiet splash".into();
        crate::failpoint::arm("limine.config:read-back");
        let e = write_config(&mm, &two)
            .err()
            .map(|e| e.to_string())
            .unwrap_or_default();
        crate::failpoint::disarm_all();
        assert!(e.contains("already in place"), "{e}");
        assert!(e.contains(CONFIG_PREV), "{e}");
        let prev = std::fs::read_to_string(esp.join(CONFIG_PREV)).unwrap_or_default();
        assert_eq!(Config::parse(&prev).ok(), Some(one));
    }

    #[test]
    fn efivars_round_trip_utf16_and_need_chattr_when_present() {
        let t = tempfile::tempdir().expect("temp dir");
        let dir = t.path().join("sys/firmware/efi/efivars");
        assert!(std::fs::create_dir_all(&dir).is_ok());
        let f = dir.join(format!("LoaderEntryDefault-{LOADER_GUID}"));
        let s = Script::default().out(&format!("chattr -i {}", f.display()), "");
        let mm = m(t.path(), s);
        let v = EfiVars::of(&mm);
        assert_eq!(v.get("LoaderEntryDefault"), None);
        assert!(
            v.set(&mm.exec, "LoaderEntryDefault", ENTRY_PREVIOUS_A)
                .is_ok()
        );
        let raw = std::fs::read(&f).unwrap_or_default();
        assert_eq!(&raw[..4], &[7, 0, 0, 0]);
        assert_eq!(&raw[4..8], &[b'A', 0, b'd', 0]);
        assert_eq!(&raw[raw.len() - 2..], &[0, 0]);
        assert_eq!(
            v.get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A)
        );
        // Now it exists: changing it needs chattr -i first (scripted above).
        assert!(
            v.set(&mm.exec, "LoaderEntryDefault", ENTRY_PREVIOUS_B)
                .is_ok()
        );
        assert_eq!(spare_slot(&v), (SLOT_A, Own::PreviousA));
        assert!(mm.exec.done());
    }

    #[test]
    fn efivar_failures_are_reported() {
        let t = tempfile::tempdir().expect("temp dir");
        let dir = t.path().join("sys/firmware/efi/efivars");
        assert!(std::fs::create_dir_all(&dir).is_ok());
        let mm = m(t.path(), Script::default());
        let v = EfiVars::of(&mm);
        crate::failpoint::arm("efivar:LoaderEntryOneShot");
        assert!(
            v.set(&mm.exec, "LoaderEntryOneShot", ENTRY_CURRENT)
                .is_err()
        );
        crate::failpoint::disarm_all();
        assert_eq!(v.get("LoaderEntryOneShot"), None);
        assert!(v.remove(&mm.exec, "LoaderEntryOneShot").is_ok());
        assert_eq!(spare_slot(&v), (SLOT_A, Own::PreviousA));
    }

    #[test]
    fn slots_fill_verify_and_detect_damage() {
        let t = tempfile::tempdir().expect("temp dir");
        let esp = esp_with_kernel(t.path());
        assert!(slot_ok(&esp, SLOT_A).is_err());
        assert!(fill_slot(&esp, SLOT_A, &esp, &files()).is_ok());
        assert_eq!(slot_ok(&esp, SLOT_A), Ok(()));
        // Truncated or changed file: caught.
        assert!(std::fs::write(esp.join(SLOT_A).join("initramfs-linux.img"), "I2").is_ok());
        assert!(slot_ok(&esp, SLOT_A).is_err_and(|e| e.contains("changed")));
        assert!(std::fs::write(esp.join(SLOT_A).join("initramfs-linux.img"), "").is_ok());
        assert!(slot_ok(&esp, SLOT_A).is_err_and(|e| e.contains("bytes")));
        assert!(std::fs::remove_file(esp.join(SLOT_A).join("vmlinuz-linux")).is_ok());
        assert!(slot_ok(&esp, SLOT_A).is_err_and(|e| e.contains("missing")));
        // Filled again: whole again.
        assert!(fill_slot(&esp, SLOT_A, &esp, &files()).is_ok());
        assert_eq!(slot_ok(&esp, SLOT_A), Ok(()));
    }

    #[test]
    fn a_slot_cut_off_at_any_step_has_no_valid_manifest() {
        let t = tempfile::tempdir().expect("temp dir");
        let esp = esp_with_kernel(t.path());
        assert!(fill_slot(&esp, SLOT_B, &esp, &files()).is_ok());
        // A new kernel: refilling is cut off at each step in turn.
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "K2").is_ok());
        assert!(std::fs::write(esp.join("initramfs-linux.img"), "I2").is_ok());
        for fp in [
            "boot.copy:vmlinuz-linux",
            "limine.slot:vmlinuz-linux",
            "limine.slot:initramfs-linux.img",
            "limine.slot:manifest",
        ] {
            crate::failpoint::arm(fp);
            assert!(fill_slot(&esp, SLOT_B, &esp, &files()).is_err(), "{fp}");
            crate::failpoint::disarm_all();
            assert!(
                slot_ok(&esp, SLOT_B).is_err(),
                "slot looked whole after {fp}"
            );
        }
        assert!(fill_slot(&esp, SLOT_B, &esp, &files()).is_ok());
        assert_eq!(slot_ok(&esp, SLOT_B), Ok(()));
        assert_eq!(slot_need(&esp, SLOT_B, &esp, &files()).ok(), Some(0));
    }

    #[test]
    fn esp_check_names_each_problem() {
        let t = tempfile::tempdir().expect("temp dir");
        let find = "findmnt -n -o SOURCE,FSTYPE,OPTIONS --mountpoint /boot";
        let df = "df -B1 --output=avail /boot";
        let ok = Script::default()
            .out(find, "/dev/vda1 vfat rw,relatime\n")
            .out(df, "     Avail\n 524288000\n");
        assert_eq!(
            esp_check(&m(t.path(), ok), 1 << 20).map(|s| s.avail).ok(),
            Some(524_288_000)
        );
        let unmounted = Script::default().fail(find, "");
        assert!(
            matches!(esp_check(&m(t.path(), unmounted), 1), Err(Error::Layout(e)) if e.contains("not mounted"))
        );
        let ext4 = Script::default().out(find, "/dev/vda1 ext4 rw\n");
        assert!(
            matches!(esp_check(&m(t.path(), ext4), 1), Err(Error::Layout(e)) if e.contains("not a FAT"))
        );
        let ro = Script::default().out(find, "/dev/vda1 vfat ro,relatime\n");
        assert!(
            matches!(esp_check(&m(t.path(), ro), 1), Err(Error::Layout(e)) if e.contains("read-only"))
        );
        let full = Script::default()
            .out(find, "/dev/vda1 vfat rw\n")
            .out(df, "Avail\n1048576\n");
        assert!(matches!(
            esp_check(&m(t.path(), full), 300 << 20),
            Err(Error::NoSpace(_))
        ));
    }

    /// A Limine machine: ESP with a kernel, both slots, the standard config,
    /// efivarfs.
    fn limine_machine(t: &Path, s: Script) -> Machine<Script> {
        let esp = esp_with_kernel(t);
        assert!(std::fs::create_dir_all(t.join("sys/firmware/efi/efivars")).is_ok());
        for slot in [SLOT_A, SLOT_B] {
            assert!(fill_slot(&esp, slot, &esp, &files()).is_ok());
        }
        let mm = m(t, s);
        assert!(write_config(&mm, &standard(&files(), "root=UUID=x rw quiet")).is_ok());
        mm
    }
    #[test]
    fn refresh_adds_the_look_and_a_system_installed_later_and_keeps_the_entries() {
        let t = tempfile::tempdir().expect("temp dir");
        let lsblk_none = r#"{"blockdevices":[{"path":"/dev/vda1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee","fstype":"vfat","mountpoints":["/boot"]}]}"#;
        let lsblk_win = r#"{"blockdevices":[{"path":"/dev/vda1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee","fstype":"vfat","mountpoints":["/boot"]},
            {"path":"/dev/vdb1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f","fstype":"vfat","mountpoints":[null]}]}"#;
        let find = "findmnt -n -o PARTUUID /boot";
        let s = Script::default()
            // 1: nothing new (no wallpaper shipped, no other system).
            .out(find, "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\n")
            .out(
                "lsblk -J -l -o PATH,PARTTYPE,PARTUUID,FSTYPE,MOUNTPOINTS",
                lsblk_none,
            )
            // 2: the package ships the wallpaper, the other system is on a second disk.
            .out(find, "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\n")
            .out(
                "lsblk -J -l -o PATH,PARTTYPE,PARTUUID,FSTYPE,MOUNTPOINTS",
                lsblk_win,
            )
            .out("mkdir -p /run/s/1", "")
            .out(
                "mount -t vfat -o ro,nosuid,nodev,noexec /dev/vdb1 /run/s/1",
                "",
            )
            .out("umount /run/s/1", "");
        let mm = limine_machine(t.path(), s);
        let before = read_config(&mm).ok();
        assert!(
            matches!(refresh_config(&mm, "/run/s"), Ok(Refresh { changed: false, unread }) if unread.is_empty())
        );
        assert_eq!(read_config(&mm).ok(), before);
        let w = t.path().join("usr/share/simurvan/boot/limine.png");
        assert!(std::fs::create_dir_all(w.parent().unwrap_or(t.path())).is_ok());
        assert!(std::fs::write(&w, "png").is_ok());
        let bm = t.path().join("run/s/1/EFI/Microsoft/Boot/bootmgfw.efi");
        assert!(std::fs::create_dir_all(bm.parent().unwrap_or(t.path())).is_ok());
        assert!(std::fs::write(&bm, "efi").is_ok());
        assert!(
            matches!(refresh_config(&mm, "/run/s"), Ok(Refresh { changed: true, unread }) if unread.is_empty())
        );
        assert!(mm.exec.done(), "{:?}", mm.exec.seen());
        let after = read_config(&mm).unwrap_or_else(|_| standard(&files(), ""));
        assert!(after.look);
        assert_eq!(after.timeout, TIMEOUT_WITH_OTHERS);
        assert_eq!(after.chains.len(), 1);
        assert_eq!(Some(after.entries), before.map(|b| b.entries));
        assert_eq!(
            std::fs::read(t.path().join("boot").join(WALLPAPER)).ok(),
            Some(b"png".to_vec())
        );
    }

    /// The Chini look every config carried before ADR 0176, as written then.
    const CHINI_LOOK: &str = "interface_branding: Simurvan\ninterface_branding_colour: 1D44C2\ninterface_help_hidden: yes\nwallpaper: boot():/limine/simurvan.png\nwallpaper_style: centered\nbackdrop: F6F3EC\nterm_foreground: 13203F\nterm_foreground_bright: 1D44C2\nterm_background: 80F6F3EC\nterm_palette: 13203F;B3261E;23774A;9A5B00;1D44C2;7B2E8F;0A6E6D;D6DCE8\nterm_palette_bright: 5D6785;8E1D17;1A6440;7A4800;15339A;5E2070;08585A;FFFDF8\nterse: yes\n";

    /// ADR 0176: the menu is the boot screen's night. A config written in
    /// the Chini look before it is read as Simurvan's look, not as eleven
    /// values of the admin's, and is written again in the night.
    #[test]
    fn a_config_in_the_chini_look_is_simurvans_and_is_written_in_the_night() {
        let text =
            format!("timeout: 0\n{CHINI_LOOK}/simurvan\n protocol: linux\n path: boot():/k\n");
        let c = Config::parse(&text);
        assert!(
            c.as_ref()
                .is_ok_and(|c| c.look && c.admin == Admin::default()),
            "{c:?}"
        );
        let next = c.map(|c| c.render()).unwrap_or_default();
        assert!(next.contains("\nbackdrop: 1A1D24\n"), "{next}");
        assert!(next.contains("\nterm_background: FF1A1D24\n"), "{next}");
        assert!(next.contains("\ninterface_branding:\n"), "{next}");
        assert!(next.contains("\ninterface_help_colour: B4AFA5\n"), "{next}");
        for old in ["F6F3EC", "13203F", "1D44C2", "admin-owned"] {
            assert!(!next.contains(old), "{old} in {next}");
        }
        assert!(Config::parse(&next).is_ok_and(|c| c.look && c.render() == next));
        // A value of the Chini look the admin set again after the night
        // came (two lines of one option) stays the admin's.
        let twice = format!(
            "timeout: 0\n{}backdrop: F6F3EC\n/simurvan\n protocol: linux\n path: boot():/k\n",
            LOOK.iter().fold(String::new(), |mut acc, (k, v)| {
                let _ = writeln!(acc, "{k}: {v}");
                acc
            })
        );
        assert!(Config::parse(&twice).is_ok_and(|c| c.admin.globals == ["backdrop: F6F3EC"]));
    }

    /// ADR 0176: `simurvan boot config` writes a Chini config again, with
    /// the night's wallpaper, though its entries are the same.
    #[test]
    fn refresh_writes_a_config_in_the_chini_look_again_in_the_night() {
        let t = tempfile::tempdir().expect("temp dir");
        let lsblk = r#"{"blockdevices":[{"path":"/dev/vda1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee","fstype":"vfat","mountpoints":["/boot"]}]}"#;
        let s = Script::default()
            .out(
                "findmnt -n -o PARTUUID /boot",
                "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\n",
            )
            .out(
                "lsblk -J -l -o PATH,PARTTYPE,PARTUUID,FSTYPE,MOUNTPOINTS",
                lsblk,
            );
        let mm = limine_machine(t.path(), s);
        let cfg = t.path().join("boot").join(CONFIG);
        let now = std::fs::read_to_string(&cfg).unwrap_or_default();
        let chini = now.replacen("timeout: 0\n", &format!("timeout: 0\n{CHINI_LOOK}"), 1);
        assert!(std::fs::write(&cfg, &chini).is_ok());
        assert!(crate::boot_admin::record_written(&mm, &chini).is_ok());
        let esp_wall = t.path().join("boot").join(WALLPAPER);
        assert!(std::fs::create_dir_all(esp_wall.parent().unwrap_or(t.path())).is_ok());
        assert!(std::fs::write(&esp_wall, "chini png").is_ok());
        let w = t.path().join("usr/share/simurvan/boot/limine.png");
        assert!(std::fs::create_dir_all(w.parent().unwrap_or(t.path())).is_ok());
        assert!(std::fs::write(&w, "night png").is_ok());
        let r = refresh_config(&mm, "/run/s");
        assert!(matches!(r, Ok(Refresh { changed: true, .. })), "{r:?}");
        let text = std::fs::read_to_string(&cfg).unwrap_or_default();
        assert!(
            text.contains("\nbackdrop: 1A1D24\n") && !text.contains("F6F3EC"),
            "{text}"
        );
        assert_eq!(std::fs::read(&esp_wall).ok(), Some(b"night png".to_vec()));
        // Written once, it is the night: nothing to do the next time.
        let s = Script::default()
            .out(
                "findmnt -n -o PARTUUID /boot",
                "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\n",
            )
            .out(
                "lsblk -J -l -o PATH,PARTTYPE,PARTUUID,FSTYPE,MOUNTPOINTS",
                lsblk,
            );
        let again = m(t.path(), s);
        assert!(matches!(
            refresh_config(&again, "/run/s"),
            Ok(Refresh { changed: false, .. })
        ));
    }

    /// ADR 0176: any write of the config with Simurvan's look (an update's
    /// new kernel, a rollback) puts the wallpaper the package ships on the
    /// EFI partition too, so the colours and the picture change together.
    #[test]
    fn a_config_written_with_the_look_brings_the_shipped_wallpaper() {
        let t = tempfile::tempdir().expect("temp dir");
        let mm = limine_machine(t.path(), Script::default());
        let esp_wall = t.path().join("boot").join(WALLPAPER);
        assert!(std::fs::create_dir_all(esp_wall.parent().unwrap_or(t.path())).is_ok());
        assert!(std::fs::write(&esp_wall, "chini png").is_ok());
        let w = t.path().join("usr/share/simurvan/boot/limine.png");
        assert!(std::fs::create_dir_all(w.parent().unwrap_or(t.path())).is_ok());
        assert!(std::fs::write(&w, "night png").is_ok());
        // Without the look the picture is left alone.
        assert!(write_config(&mm, &standard(&files(), "root=UUID=x rw quiet")).is_ok());
        assert_eq!(std::fs::read(&esp_wall).ok(), Some(b"chini png".to_vec()));
        let r = write_config(&mm, &standard(&files(), "root=UUID=x rw quiet").with_look());
        assert!(r.is_ok(), "{r:?}");
        assert_eq!(std::fs::read(&esp_wall).ok(), Some(b"night png".to_vec()));
    }

    /// ADR 0062 decision 5: an EFI partition `simurvan boot config` could
    /// not mount is left out of the menu as before, and named to the caller.
    #[test]
    fn refresh_names_an_efi_partition_it_could_not_look_into() {
        let t = tempfile::tempdir().expect("temp dir");
        let lsblk = r#"{"blockdevices":[{"path":"/dev/vda1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee","fstype":"vfat","mountpoints":["/boot"]},
            {"path":"/dev/vdb1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f","fstype":"vfat","mountpoints":[null]}]}"#;
        let s = Script::default()
            .out(
                "findmnt -n -o PARTUUID /boot",
                "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\n",
            )
            .out(
                "lsblk -J -l -o PATH,PARTTYPE,PARTUUID,FSTYPE,MOUNTPOINTS",
                lsblk,
            )
            .out("mkdir -p /run/s/1", "")
            .fail(
                "mount -t vfat -o ro,nosuid,nodev,noexec /dev/vdb1 /run/s/1",
                "mount: /run/s/1: can't read superblock on /dev/vdb1.",
            );
        let mm = limine_machine(t.path(), s);
        let r = refresh_config(&mm, "/run/s");
        assert!(mm.exec.done(), "{:?}", mm.exec.seen());
        assert!(
            matches!(&r, Ok(Refresh { changed: false, unread })
                if unread.len() == 1
                    && unread[0].to_string().starts_with("/dev/vdb1 (")
                    && unread[0].to_string().contains("can't read superblock")
                    && unread[0].kept.is_empty()),
            "{r:?}"
        );
        assert!(read_config(&mm).is_ok_and(|c| c.chains.is_empty()));
    }

    /// The menu `simurvan boot config` starts from: Simurvan's entries,
    /// Microsoft's boot manager on 0f6a1d7c-... and another system on a second disk (33333333-...).
    fn limine_machine_with_others(t: &Path, s: Script) -> Machine<Script> {
        let mm = limine_machine(t, s);
        let thirdos = Chain {
            title: "Thirdos".into(),
            path: "guid(33333333-2222-3333-4444-555555555555):/EFI/thirdos/shimx64.efi".into(),
            comment: "thirdos".into(),
            extra: Vec::new(),
        };
        assert!(
            write_config(
                &mm,
                &standard(&files(), "root=UUID=x rw quiet")
                    .with_chains(vec![boot_manager(), thirdos])
            )
            .is_ok()
        );
        mm
    }
    const OWN_ESP: &str = r#"{"path":"/dev/vda1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee","fstype":"vfat","mountpoints":["/boot"]}"#;

    /// Saman's decision (2026-12-07, ADR 0062 decision 6): the other system's EFI
    /// partition is still on the machine but cannot be mounted. Its menu
    /// entry stays, once, and the partition is named; the system whose
    /// partition is gone from lsblk goes.
    #[test]
    fn an_efi_partition_that_is_present_but_unreadable_keeps_its_entry() {
        let t = tempfile::tempdir().expect("temp dir");
        let lsblk = format!(
            r#"{{"blockdevices":[{OWN_ESP},
            {{"path":"/dev/vdb1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"0F6A1D7C-2B3E-4C5D-8E9F-0A1B2C3D4E5F","fstype":"vfat","mountpoints":[null]}}]}}"#
        );
        let s = Script::default()
            .out(
                "findmnt -n -o PARTUUID /boot",
                "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\n",
            )
            .out(
                "lsblk -J -l -o PATH,PARTTYPE,PARTUUID,FSTYPE,MOUNTPOINTS",
                &lsblk,
            )
            .out("mkdir -p /run/s/1", "")
            .fail(
                "mount -t vfat -o ro,nosuid,nodev,noexec /dev/vdb1 /run/s/1",
                "mount: /run/s/1: can't read superblock on /dev/vdb1.",
            );
        let mm = limine_machine_with_others(t.path(), s);
        let r = refresh_config(&mm, "/run/s");
        assert!(mm.exec.done(), "{:?}", mm.exec.seen());
        assert!(
            matches!(&r, Ok(Refresh { changed: true, unread, .. })
                if unread.len() == 1
                    && unread[0].to_string().starts_with("/dev/vdb1 (")
                    && unread[0].to_string().contains("can't read superblock")
                    && unread[0].kept == vec!["Microsoft Boot Manager".to_owned()]),
            "{r:?}"
        );
        let after = read_config(&mm);
        assert!(
            after
                .as_ref()
                .is_ok_and(|c| c.chains == vec![boot_manager()] && c.timeout == TIMEOUT_WITH_OTHERS),
            "{after:?}"
        );
    }

    /// The same when lsblk still lists the partition by its GUID but no
    /// longer sees a vfat file system on it (a damaged boot sector): the
    /// entry stays and the partition is named.
    #[test]
    fn a_present_partition_lsblk_no_longer_reads_as_vfat_keeps_its_entry() {
        let t = tempfile::tempdir().expect("temp dir");
        let lsblk = format!(
            r#"{{"blockdevices":[{OWN_ESP},
            {{"path":"/dev/vdb1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f","fstype":null,"mountpoints":[null]}},
            {{"path":"/dev/vdc1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"33333333-2222-3333-4444-555555555555","fstype":null,"mountpoints":[null]}}]}}"#
        );
        let s = Script::default()
            .out(
                "findmnt -n -o PARTUUID /boot",
                "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\n",
            )
            .out(
                "lsblk -J -l -o PATH,PARTTYPE,PARTUUID,FSTYPE,MOUNTPOINTS",
                &lsblk,
            );
        let mm = limine_machine_with_others(t.path(), s);
        let before = read_config(&mm).ok();
        let r = refresh_config(&mm, "/run/s");
        assert!(mm.exec.done(), "{:?}", mm.exec.seen());
        assert!(
            matches!(&r, Ok(Refresh { changed: false, unread, .. })
                if unread.len() == 2
                    && unread[0].to_string()
                        == "/dev/vdb1 (lsblk sees no file system on it)"
                    && unread[0].kept == vec!["Microsoft Boot Manager".to_owned()]
                    && unread[1].kept == vec!["thirdos".to_owned()]),
            "{r:?}"
        );
        assert_eq!(read_config(&mm).ok(), before);
    }

    /// A partition that is gone from lsblk takes its entry with it, as
    /// before: no warning, since there is nothing left to look into.
    #[test]
    fn an_efi_partition_that_is_gone_drops_its_entry() {
        let t = tempfile::tempdir().expect("temp dir");
        let lsblk = format!(r#"{{"blockdevices":[{OWN_ESP}]}}"#);
        let s = Script::default()
            .out(
                "findmnt -n -o PARTUUID /boot",
                "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\n",
            )
            .out(
                "lsblk -J -l -o PATH,PARTTYPE,PARTUUID,FSTYPE,MOUNTPOINTS",
                &lsblk,
            );
        let mm = limine_machine_with_others(t.path(), s);
        let r = refresh_config(&mm, "/run/s");
        assert!(mm.exec.done(), "{:?}", mm.exec.seen());
        assert!(
            matches!(&r, Ok(Refresh { changed: true, unread, .. }) if unread.is_empty()),
            "{r:?}"
        );
        let after = read_config(&mm);
        assert!(
            after
                .as_ref()
                .is_ok_and(|c| c.chains.is_empty() && c.timeout == 0),
            "{after:?}"
        );
    }

    /// A partition that can be looked into is read afresh, as before: what
    /// is on it now replaces its old entries (the boot manager removed, another system
    /// added); nothing old is kept beside it.
    #[test]
    fn a_readable_efi_partition_is_read_afresh_and_nothing_old_is_kept() {
        let t = tempfile::tempdir().expect("temp dir");
        let lsblk = format!(
            r#"{{"blockdevices":[{OWN_ESP},
            {{"path":"/dev/vdb1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f","fstype":"vfat","mountpoints":[null]}}]}}"#
        );
        let s = Script::default()
            .out(
                "findmnt -n -o PARTUUID /boot",
                "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\n",
            )
            .out(
                "lsblk -J -l -o PATH,PARTTYPE,PARTUUID,FSTYPE,MOUNTPOINTS",
                &lsblk,
            )
            .out("mkdir -p /run/s/1", "")
            .out(
                "mount -t vfat -o ro,nosuid,nodev,noexec /dev/vdb1 /run/s/1",
                "",
            )
            .out("umount /run/s/1", "");
        let mm = limine_machine_with_others(t.path(), s);
        let shim = t.path().join("run/s/1/EFI/otheros/shimx64.efi");
        assert!(std::fs::create_dir_all(shim.parent().unwrap_or(t.path())).is_ok());
        assert!(std::fs::write(&shim, "efi").is_ok());
        let r = refresh_config(&mm, "/run/s");
        assert!(mm.exec.done(), "{:?}", mm.exec.seen());
        assert!(
            matches!(&r, Ok(Refresh { changed: true, unread, .. }) if unread.is_empty()),
            "{r:?}"
        );
        let after = read_config(&mm);
        assert!(
            after.as_ref().is_ok_and(|c| c.chains
                == vec![Chain {
                    title: "Otheros".into(),
                    path: "guid(0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f):/EFI/otheros/shimx64.efi"
                        .into(),
                    comment: "otheros".into(),
                    extra: Vec::new(),
                }]),
            "{after:?}"
        );
    }

    const FIND: &str = "findmnt -n -o SOURCE,FSTYPE,OPTIONS --mountpoint /boot";
    const DF: &str = "df -B1 --output=avail /boot";
    fn var(t: &Path, name: &str) -> PathBuf {
        t.join(format!("sys/firmware/efi/efivars/{name}-{LOADER_GUID}"))
    }

    #[test]
    fn an_update_that_changes_the_kernel_ends_in_a_trial_then_a_blessing() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        assert_eq!(arm(&mm).ok(), Some(true));
        let v = EfiVars::of(&mm);
        assert_eq!(
            v.get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A)
        );
        assert!(is_armed(&mm));
        // pacman installs a new kernel.
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "K2").is_ok());
        assert!(disarm(&mm).is_ok());
        assert!(!is_armed(&mm));
        assert_eq!(
            v.get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A),
            "the old kernel stays the default"
        );
        assert_eq!(v.get("LoaderEntryOneShot").as_deref(), Some(ENTRY_TRIAL));
        // Limine consumed the one-shot and booted the trial; it came up.
        assert!(std::fs::remove_file(var(t.path(), "LoaderEntryOneShot")).is_ok());
        assert!(
            std::fs::write(
                var(t.path(), "LoaderEntrySelected"),
                [
                    &[6u8, 0, 0, 0][..],
                    &ENTRY_TRIAL
                        .encode_utf16()
                        .chain([0])
                        .flat_map(u16::to_le_bytes)
                        .collect::<Vec<u8>>()
                ]
                .concat()
            )
            .is_ok()
        );
        // The system it brought up passes the health check (that check
        // itself is tested in update.rs, on a whole machine).
        assert_eq!(judge_trial(&mm, Vec::new).ok(), Some(Check::Blessed));
        assert_eq!(v.get("LoaderEntryDefault"), None);
        assert_eq!(boot_check(&mm).ok(), Some(Check::Nothing));
    }

    /// Which config Limine 12.11.1 opens on the EFI partition when it was
    /// started from `app_dir`: its own directory first, then the four fixed
    /// names, the first that opens wins (common/lib/config.c, lines 166-171
    /// at v12.11.1). The partition holding the binary is scanned first
    /// (common/entry.s3.c), and Simurvan's ESP is that partition.
    fn limine_reads(esp: &Path, app_dir: &str) -> Option<PathBuf> {
        [
            format!("{app_dir}/limine.conf"),
            "boot/limine/limine.conf".into(),
            "boot/limine.conf".into(),
            "limine/limine.conf".into(),
            "limine.conf".into(),
        ]
        .into_iter()
        .map(|p| esp.join(p))
        .find(|p| p.is_file())
    }

    fn select(t: &Path, entry: &str) {
        assert!(
            std::fs::write(
                var(t, "LoaderEntrySelected"),
                [
                    &[6u8, 0, 0, 0][..],
                    &entry
                        .encode_utf16()
                        .chain([0])
                        .flat_map(u16::to_le_bytes)
                        .collect::<Vec<u8>>()
                ]
                .concat()
            )
            .is_ok()
        );
    }

    /// The script of one update's arm on the fixture: the ESP check, then
    /// `chattr -i` for each boot variable that already exists.
    fn update_calls(s: Script, chattrs: usize) -> Script {
        let mut s = s
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n");
        for _ in 0..chattrs {
            s = s.any_out("chattr -i", "");
        }
        s
    }

    /// One update that brings `kernel`, its trial boot, and the verdict
    /// `booted` (the entry Limine started).
    fn update_with_trial(mm: &Machine<Script>, t: &Path, kernel: &str, booted: &str) -> Check {
        assert_eq!(arm(mm).ok(), Some(true), "{:?}", mm.exec.seen());
        assert!(std::fs::write(t.join("boot/vmlinuz-linux"), kernel).is_ok());
        assert!(disarm(mm).is_ok(), "{:?}", mm.exec.seen());
        let _ = std::fs::remove_file(var(t, "LoaderEntryOneShot"));
        select(t, booted);
        limine_booted(t);
        judge_trial(mm, Vec::new).expect("verdict")
    }

    fn known_good(t: &Path) -> Option<Config> {
        let text = std::fs::read_to_string(t.join("boot/EFI/BOOT/limine.conf")).ok()?;
        Config::parse(&text).ok()
    }

    #[test]
    fn a_damaged_limine_conf_still_leaves_a_config_that_boots_the_previous_slot() {
        // A power cut while limine.conf is renamed over can leave a file
        // Limine cannot use. The Limine on the removable path reads its own
        // config beside it, and that one names the slot of a kernel that
        // booted (ADR 0059; audit SYS-05).
        let t = tempfile::tempdir().expect("temp dir");
        let s = update_calls(Script::default(), 1);
        let mm = limine_machine(t.path(), s);
        assert_eq!(
            update_with_trial(&mm, t.path(), "K2", ENTRY_TRIAL),
            Check::Blessed
        );
        assert!(mm.exec.done(), "{:?}", mm.exec.seen());
        let esp = t.path().join("boot");
        assert!(std::fs::write(esp.join(CONFIG), b"\0\0\0\xff garbage").is_ok());
        assert_eq!(
            limine_reads(&esp, "EFI/BOOT"),
            Some(esp.join("EFI/BOOT/limine.conf"))
        );
        assert_eq!(limine_reads(&esp, "EFI/simurvan"), Some(esp.join(CONFIG)));
        let kg = known_good(t.path()).expect("a known-good config that parses");
        assert_eq!(kg.entries.len(), 1, "{kg:?}");
        let e = &kg.entries[0];
        assert_eq!(e.own, Own::PreviousA);
        assert!(e.kernel.starts_with(SLOT_A), "{e:?}");
        for f in std::iter::once(&e.kernel).chain(&e.modules) {
            assert!(esp.join(f).is_file(), "{f}");
        }
        assert!(slot_ok(&esp, SLOT_A).is_ok());
        assert_eq!(
            std::fs::read_to_string(esp.join(SLOT_A).join("vmlinuz-linux")).ok(),
            Some("K1".into()),
            "the kernel from before the update, which booted"
        );
    }

    #[test]
    fn an_update_never_rewrites_the_known_good_config_or_its_slot() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = update_calls(Script::default(), 1);
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        // The known-good config names slot A (K1); the running kernel is K2.
        let a = read_config(&mm)
            .ok()
            .and_then(|c| c.entry(Own::PreviousA).cloned())
            .expect("slot A entry");
        let kg = Config {
            timeout: 0,
            look: false,
            layout: Layout::Flat,
            entries: vec![a],
            chains: Vec::new(),
            admin: Admin::default(),
        };
        assert!(std::fs::create_dir_all(esp.join("EFI/BOOT")).is_ok());
        assert!(std::fs::write(esp.join("EFI/BOOT/limine.conf"), kg.render()).is_ok());
        let before = std::fs::read(esp.join("EFI/BOOT/limine.conf")).ok();
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "K2").is_ok());
        assert_eq!(arm(&mm).ok(), Some(true), "{:?}", mm.exec.seen());
        assert_eq!(
            EfiVars::of(&mm).get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_B),
            "the arm filled the slot the known-good config does not name"
        );
        // A state fact rewrites limine.conf mid-update; a new kernel lands.
        assert!(write_config(&mm, &standard(&files(), "root=UUID=x rw quiet nomodeset")).is_ok());
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "K3").is_ok());
        assert!(disarm(&mm).is_ok(), "{:?}", mm.exec.seen());
        assert_eq!(std::fs::read(esp.join("EFI/BOOT/limine.conf")).ok(), before);
        assert!(slot_ok(&esp, SLOT_A).is_ok());
        assert_eq!(
            std::fs::read_to_string(esp.join(SLOT_A).join("vmlinuz-linux")).ok(),
            Some("K1".into())
        );
    }

    #[test]
    fn the_known_good_config_moves_only_after_a_blessed_trial() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = update_calls(Script::default(), 1);
        let s = update_calls(s, 0);
        let s = update_calls(s, 2);
        let mm = limine_machine(t.path(), s);
        let title = |t: &Path| known_good(t).map(|c| c.entries[0].own.flat().to_owned());
        // 1: K2 is blessed; the kernel from before it (slot A) is known good.
        assert_eq!(
            update_with_trial(&mm, t.path(), "K2", ENTRY_TRIAL),
            Check::Blessed
        );
        assert_eq!(title(t.path()).as_deref(), Some(Own::PreviousA.flat()));
        let kg = std::fs::read(t.path().join("boot/EFI/BOOT/limine.conf")).ok();
        // 2: K3's trial fails; nothing is blessed, nothing moves.
        assert!(matches!(
            update_with_trial(&mm, t.path(), "K3", ENTRY_PREVIOUS_B),
            Check::Failed { .. }
        ));
        assert_eq!(
            std::fs::read(t.path().join("boot/EFI/BOOT/limine.conf")).ok(),
            kg
        );
        // 3: K4 is blessed; slot B (K2, which booted) is known good now.
        assert_eq!(
            update_with_trial(&mm, t.path(), "K4", ENTRY_TRIAL),
            Check::Blessed
        );
        assert_eq!(title(t.path()).as_deref(), Some(Own::PreviousB.flat()));
        assert_eq!(
            std::fs::read_to_string(t.path().join("boot").join(SLOT_B).join("vmlinuz-linux")).ok(),
            Some("K2".into())
        );
    }

    #[test]
    fn a_boot_through_the_known_good_config_is_no_verdict_on_the_new_kernel() {
        // Firmware that loses or ignores its boot entries (ADR 0021 d2: what
        // the removable path is for) starts /EFI/BOOT, whose Limine reads the
        // known-good config: one entry, so the trial entry is never offered
        // (Limine publishes that config's entries in LoaderEntries).
        let t = tempfile::tempdir().expect("temp dir");
        let s = update_calls(Script::default(), 1);
        let s = update_calls(s, 0);
        // The blessing of the later trial takes LoaderEntryDefault back.
        let s = s.any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        assert_eq!(
            update_with_trial(&mm, t.path(), "K2", ENTRY_TRIAL),
            Check::Blessed
        );
        assert!(known_good(t.path()).is_some());
        assert!(arm(&mm).ok() == Some(true), "{:?}", mm.exec.seen());
        assert!(std::fs::write(t.path().join("boot/vmlinuz-linux"), "K3").is_ok());
        assert!(disarm(&mm).is_ok(), "{:?}", mm.exec.seen());
        let _ = std::fs::remove_file(var(t.path(), "LoaderEntryOneShot"));
        select(t.path(), ENTRY_PREVIOUS_A);
        limine_booted(t.path());
        assert!(
            std::fs::write(
                var(t.path(), "LoaderEntries"),
                loader_entries(&[ENTRY_PREVIOUS_A])
            )
            .is_ok()
        );
        let verdict = judge_trial(&mm, Vec::new).expect("verdict");
        assert!(
            !matches!(verdict, Check::Failed { .. }),
            "K3 was never offered, yet it is recorded as failed: {verdict:?}"
        );
        // No verdict: the trial keeps waiting, nothing is on record as
        // failed, and the one-shot Limine used up is set again.
        assert_eq!(
            verdict,
            Check::NotOffered {
                booted: ENTRY_PREVIOUS_A.into(),
                why: Offer::KnownGoodOnly
            }
        );
        let esp = t.path().join("boot");
        assert!(esp.join(TRIAL).exists());
        assert!(!esp.join(TRIAL_FAILED).exists());
        assert_eq!(
            EfiVars::of(&mm).get("LoaderEntryOneShot").as_deref(),
            Some(ENTRY_TRIAL)
        );
        // The next boot comes through the firmware entry again, whose menu
        // offers the trial: that one is judged as always.
        let _ = std::fs::remove_file(var(t.path(), "LoaderEntryOneShot"));
        assert!(
            std::fs::write(
                var(t.path(), "LoaderEntries"),
                loader_entries(&[ENTRY_CURRENT, ENTRY_TRIAL])
            )
            .is_ok()
        );
        select(t.path(), ENTRY_TRIAL);
        assert_eq!(judge_trial(&mm, Vec::new).ok(), Some(Check::Blessed));
    }

    /// `LoaderEntries` as Limine writes it: volatile attributes, then each
    /// identifier NUL terminated.
    fn loader_entries(ids: &[&str]) -> Vec<u8> {
        let mut b = vec![6u8, 0, 0, 0];
        for id in ids {
            b.extend(id.encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
        }
        b
    }

    /// This boot came through Limine 12.11.1 from the firmware entry: its
    /// `LoaderInfo`, and the entries of [`CONFIG`] it published for the
    /// menu in `LoaderEntries`, as it does on every UEFI boot. A test of
    /// another menu writes its own list over it.
    fn limine_booted(t: &Path) {
        let mut b = vec![6u8, 0, 0, 0];
        b.extend(
            "Limine 12.11.1"
                .encode_utf16()
                .chain([0])
                .flat_map(u16::to_le_bytes),
        );
        assert!(std::fs::write(var(t, "LoaderInfo"), b).is_ok());
        assert!(std::fs::write(var(t, "LoaderEntries"), loader_entries(&CONFIG_IDS)).is_ok());
    }

    /// An update that brings K2 and arms its trial; the trial boot's
    /// one-shot is then used up by Limine, and `booted` started instead.
    fn trial_pending_then_booted(t: &Path, s: Script, booted: &str) -> Machine<Script> {
        let mm = limine_machine(t, s);
        assert!(arm(&mm).ok() == Some(true), "{:?}", mm.exec.seen());
        assert!(std::fs::write(t.join("boot/vmlinuz-linux"), "K2").is_ok());
        assert!(disarm(&mm).is_ok(), "{:?}", mm.exec.seen());
        let _ = std::fs::remove_file(var(t, "LoaderEntryOneShot"));
        select(t, booted);
        limine_booted(t);
        mm
    }

    const CONFIG_IDS: [&str; 5] = [
        ENTRY_CURRENT,
        ENTRY_PREVIOUS_A,
        ENTRY_PREVIOUS_B,
        ENTRY_TRIAL,
        ENTRY_FALLBACK,
    ];

    #[test]
    fn a_boot_whose_menu_offered_the_trial_but_started_another_entry_is_a_failed_trial() {
        // The firmware entry's menu (CONFIG) had the trial; another entry
        // booted (the one-shot timed out on a panic, or someone chose it).
        let t = tempfile::tempdir().expect("temp dir");
        let mm = trial_pending_then_booted(
            t.path(),
            update_calls(Script::default(), 1),
            ENTRY_PREVIOUS_A,
        );
        assert!(
            std::fs::write(var(t.path(), "LoaderEntries"), loader_entries(&CONFIG_IDS)).is_ok()
        );
        assert_eq!(trial_on_offer(&mm).ok(), Some(Offer::Offered));
        assert_eq!(
            judge_trial(&mm, Vec::new).ok(),
            Some(Check::Failed {
                booted: ENTRY_PREVIOUS_A.into()
            })
        );
        assert!(t.path().join("boot").join(TRIAL_FAILED).exists());
        assert_eq!(EfiVars::of(&mm).get("LoaderEntryOneShot"), None);
    }

    /// The trial waits, untouched: its marker stays, nothing is on record
    /// as failed, and its one-shot is set for the next boot.
    fn trial_still_waits(mm: &Machine<Script>, t: &Path) {
        let esp = t.join("boot");
        assert!(esp.join(TRIAL).exists(), "the trial marker is gone");
        assert!(
            !esp.join(TRIAL_FAILED).exists(),
            "recorded as failed: {:?}",
            std::fs::read_to_string(esp.join(TRIAL_FAILED))
        );
        assert_eq!(
            EfiVars::of(mm).get("LoaderEntryOneShot").as_deref(),
            Some(ENTRY_TRIAL)
        );
    }

    #[test]
    fn a_boot_through_another_loader_is_no_verdict_on_the_trial() {
        // systemd-boot (left on the EFI partition, or picked in the
        // firmware's menu) started this boot: Limine offered nothing, so
        // the kernel waiting for its trial was never offered (Saman,
        // 2026-12-07 00:15 +0330: a kernel is never recorded failed if it
        // was never offered). Its own list says nothing about Limine's
        // config, even garbled.
        let t = tempfile::tempdir().expect("temp dir");
        let mm = trial_pending_then_booted(
            t.path(),
            update_calls(Script::default(), 1),
            "simurvan.conf",
        );
        let mut b = vec![6u8, 0, 0, 0];
        b.extend(
            "systemd-boot 258.2-1-arch"
                .encode_utf16()
                .chain([0])
                .flat_map(u16::to_le_bytes),
        );
        assert!(std::fs::write(var(t.path(), "LoaderInfo"), b).is_ok());
        assert!(std::fs::write(var(t.path(), "LoaderEntries"), [6u8, 0, 0, 0, 0x41]).is_ok());
        let verdict = judge_trial(&mm, Vec::new);
        assert!(
            !matches!(verdict, Ok(Check::Failed { .. })),
            "never offered, yet failed: {verdict:?}"
        );
        trial_still_waits(&mm, t.path());
        let why = Offer::OtherLoader("systemd-boot 258.2-1-arch".into());
        assert_eq!(
            verdict.ok(),
            Some(Check::NotOffered {
                booted: "simurvan.conf".into(),
                why: why.clone()
            })
        );
        assert_eq!(
            why.why_not(),
            "booted via another loader: systemd-boot 258.2-1-arch"
        );
        // Every later boot through it is no verdict too, and the trial still
        // waits for Limine.
        let _ = std::fs::remove_file(var(t.path(), "LoaderEntryOneShot"));
        assert!(matches!(
            judge_trial(&mm, Vec::new),
            Ok(Check::NotOffered { .. })
        ));
        trial_still_waits(&mm, t.path());
    }

    #[test]
    fn a_boot_that_names_no_loader_is_no_verdict_on_the_trial() {
        // UEFI, but no LoaderInfo at all (a loader without the Boot Loader
        // Interface, or efivarfs that does not show it): nothing proves
        // Limine offered the trial.
        let t = tempfile::tempdir().expect("temp dir");
        let mm = trial_pending_then_booted(
            t.path(),
            update_calls(Script::default(), 1),
            ENTRY_PREVIOUS_A,
        );
        assert!(std::fs::remove_file(var(t.path(), "LoaderInfo")).is_ok());
        let verdict = judge_trial(&mm, Vec::new);
        assert!(
            !matches!(verdict, Ok(Check::Failed { .. })),
            "never shown offered, yet failed: {verdict:?}"
        );
        trial_still_waits(&mm, t.path());
        // A list left without LoaderInfo is not Limine's word either.
        assert_eq!(
            verdict.ok(),
            Some(Check::NotOffered {
                booted: ENTRY_PREVIOUS_A.into(),
                why: Offer::UnknownLoader
            })
        );
    }

    #[test]
    fn a_limine_boot_that_published_no_entries_is_no_verdict_on_the_trial() {
        // Limine before 12.7.0 (a removable copy not promoted yet) has no
        // LoaderEntries, and cannot start an entry by its identifier
        // either: whether the trial was offered cannot be proved.
        let t = tempfile::tempdir().expect("temp dir");
        let mm = trial_pending_then_booted(
            t.path(),
            update_calls(Script::default(), 1),
            ENTRY_PREVIOUS_A,
        );
        assert!(std::fs::remove_file(var(t.path(), "LoaderEntries")).is_ok());
        let verdict = judge_trial(&mm, Vec::new);
        assert!(
            !matches!(verdict, Ok(Check::Failed { .. })),
            "never shown offered, yet failed: {verdict:?}"
        );
        trial_still_waits(&mm, t.path());
        assert_eq!(
            verdict.ok(),
            Some(Check::NotOffered {
                booted: ENTRY_PREVIOUS_A.into(),
                why: Offer::NoEntryList("12.11.1".into())
            })
        );
    }

    #[test]
    fn a_boot_not_started_by_uefi_is_no_verdict_and_says_the_one_shot_was_not_set() {
        // No /sys/firmware/efi: Limine (UEFI only) did not start this boot.
        // The one-shot cannot be set; the marker says so and the boot check
        // fails its unit with why, but the kernel is not recorded failed.
        let t = tempfile::tempdir().expect("temp dir");
        let mm = trial_pending_then_booted(
            t.path(),
            update_calls(Script::default(), 1),
            ENTRY_PREVIOUS_A,
        );
        assert!(std::fs::remove_dir_all(t.path().join("sys/firmware/efi")).is_ok());
        let verdict = judge_trial(&mm, Vec::new);
        assert!(
            !matches!(verdict, Ok(Check::Failed { .. })),
            "never offered, yet failed: {verdict:?}"
        );
        let esp = t.path().join("boot");
        assert!(esp.join(TRIAL).exists());
        assert!(!esp.join(TRIAL_FAILED).exists());
        let e = verdict.expect_err("the one-shot cannot be set").to_string();
        assert!(
            e.contains("no verdict") && e.contains("did not come through UEFI"),
            "{e}"
        );
        let marker = std::fs::read_to_string(esp.join(TRIAL)).unwrap_or_default();
        assert!(marker.lines().any(|l| l == ONESHOT_LOST), "{marker}");
    }

    #[test]
    fn loader_entries_is_read_whole_or_not_at_all() {
        let t = tempfile::tempdir().expect("temp dir");
        let mm = limine_machine(t.path(), Script::default());
        let v = EfiVars::of(&mm);
        assert_eq!(v.get_list("LoaderEntries").ok(), Some(None));
        assert!(
            std::fs::write(var(t.path(), "LoaderEntries"), loader_entries(&CONFIG_IDS)).is_ok()
        );
        assert_eq!(
            v.get_list("LoaderEntries").ok(),
            Some(Some(CONFIG_IDS.iter().map(|s| (*s).to_owned()).collect()))
        );
        // No terminating NUL on the last one still reads it.
        let mut b = loader_entries(&[ENTRY_PREVIOUS_B]);
        b.truncate(b.len() - 2);
        assert!(std::fs::write(var(t.path(), "LoaderEntries"), b).is_ok());
        assert_eq!(
            v.get_list("LoaderEntries").ok(),
            Some(Some(vec![ENTRY_PREVIOUS_B.to_owned()]))
        );
        // An odd length, a lone surrogate, or no attributes: not a list.
        for garbled in [
            vec![6u8, 0, 0, 0, 0x41, 0, 0],
            vec![6u8, 0, 0, 0, 0x00, 0xd8, 0, 0],
            vec![6u8, 0],
        ] {
            assert!(std::fs::write(var(t.path(), "LoaderEntries"), &garbled).is_ok());
            assert!(v.get_list("LoaderEntries").is_err(), "{garbled:?}");
        }
    }

    #[test]
    fn a_boot_whose_offered_entries_cannot_be_read_is_no_verdict_and_says_why() {
        // A failed trial cannot be taken back; a list that cannot be read
        // proves nothing, so the trial waits and the one-shot is set again.
        let t = tempfile::tempdir().expect("temp dir");
        let mm = trial_pending_then_booted(
            t.path(),
            update_calls(Script::default(), 1),
            ENTRY_PREVIOUS_A,
        );
        assert!(std::fs::write(var(t.path(), "LoaderEntries"), [6u8, 0, 0, 0, 0x41]).is_ok());
        let r = judge_trial(&mm, Vec::new);
        let e = r.expect_err("no verdict").to_string();
        assert!(
            e.contains("cannot be told") && e.contains("not judged"),
            "{e}"
        );
        let esp = t.path().join("boot");
        assert!(esp.join(TRIAL).exists());
        assert!(!esp.join(TRIAL_FAILED).exists());
        assert_eq!(
            EfiVars::of(&mm).get("LoaderEntryOneShot").as_deref(),
            Some(ENTRY_TRIAL)
        );
    }

    #[test]
    fn a_one_shot_that_could_not_be_set_again_keeps_the_next_boot_from_judging_the_trial() {
        let t = tempfile::tempdir().expect("temp dir");
        let mm = trial_pending_then_booted(
            t.path(),
            update_calls(Script::default(), 1),
            ENTRY_PREVIOUS_A,
        );
        assert!(
            std::fs::write(
                var(t.path(), "LoaderEntries"),
                loader_entries(&[ENTRY_PREVIOUS_A])
            )
            .is_ok()
        );
        crate::failpoint::arm("efivar:LoaderEntryOneShot");
        let r = judge_trial(&mm, Vec::new);
        crate::failpoint::disarm_all();
        assert!(r.is_err(), "{r:?}");
        let esp = t.path().join("boot");
        let marker = || std::fs::read_to_string(esp.join(TRIAL)).unwrap_or_default();
        assert!(marker().lines().any(|l| l == ONESHOT_LOST), "{}", marker());
        assert!(!esp.join(TRIAL_FAILED).exists());
        // The next boot comes through the firmware entry, whose menu has
        // the trial, but without the one-shot the default slot starts: no
        // verdict either, and the one-shot is set this time.
        assert!(
            std::fs::write(var(t.path(), "LoaderEntries"), loader_entries(&CONFIG_IDS)).is_ok()
        );
        assert_eq!(
            judge_trial(&mm, Vec::new).ok(),
            Some(Check::OneShotLost {
                booted: ENTRY_PREVIOUS_A.into()
            })
        );
        assert!(!marker().lines().any(|l| l == ONESHOT_LOST), "{}", marker());
        assert!(marker().starts_with(Own::PreviousA.flat()), "{}", marker());
        assert_eq!(
            EfiVars::of(&mm).get("LoaderEntryOneShot").as_deref(),
            Some(ENTRY_TRIAL)
        );
        // And the boot after that, the trial, is judged as always.
        let _ = std::fs::remove_file(var(t.path(), "LoaderEntryOneShot"));
        select(t.path(), ENTRY_TRIAL);
        assert_eq!(judge_trial(&mm, Vec::new).ok(), Some(Check::Blessed));
    }

    #[test]
    fn a_known_good_config_that_could_not_be_written_at_the_blessing_is_written_later() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = update_calls(Script::default(), 1);
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        crate::failpoint::arm("limine.known-good:write");
        let verdict = update_with_trial(&mm, t.path(), "K2", ENTRY_TRIAL);
        crate::failpoint::disarm_all();
        assert_eq!(verdict, Check::Blessed, "the verdict never waits on it");
        assert!(known_good(t.path()).is_none());
        assert!(esp.join(KNOWN_GOOD_PENDING).exists());
        // Never while an update is armed: that is when CONFIG is rewritten.
        assert!(std::fs::write(esp.join(ARMED), format!("{ENTRY_PREVIOUS_B}\n")).is_ok());
        assert_eq!(place_known_good(&mm).ok(), Some(false));
        assert!(std::fs::remove_file(esp.join(ARMED)).is_ok());
        // The boot check's own step, on a later boot.
        assert_eq!(place_known_good(&mm).ok(), Some(true));
        assert_eq!(
            known_good(t.path()).map(|c| c.entries[0].own),
            Some(Own::PreviousA)
        );
        assert!(!esp.join(KNOWN_GOOD_PENDING).exists());
        assert_eq!(place_known_good(&mm).ok(), Some(false));
    }

    #[test]
    fn the_boot_check_unit_starts_for_every_marker_it_acts_on() {
        // A marker the unit does not list never gets its boot: a known-good
        // config left waiting alone (its trial blessed, or after a
        // rollback) would never be written.
        let unit =
            include_str!("../../../system/usr/lib/systemd/system/simurvan-boot-check.service");
        let starts: Vec<&str> = unit
            .lines()
            .filter_map(|l| l.trim().strip_prefix("ConditionPathExists=|"))
            .collect();
        for marker in [
            TRIAL,
            LIMINE_PENDING,
            KNOWN_GOOD_PENDING,
            crate::migrate::MARKER,
        ] {
            let path = format!("{ESP}/{marker}");
            assert!(starts.contains(&path.as_str()), "{path} not in {starts:?}");
        }
        assert!(
            !unit
                .lines()
                .any(|l| l.trim().starts_with("ConditionPathExists=/")),
            "a condition without `|` would have to hold on its own"
        );
    }

    #[test]
    fn an_arm_that_fails_after_setting_the_default_can_be_taken_back() {
        // The update's answer to a failed arm is `fallback::disarm`; it must
        // find what to undo however far the arm got (audit SYS-07).
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        let v = EfiVars::of(&mm);
        // A one-shot left from before: the arm removes it, and that fails.
        assert!(v.set(&mm.exec, "LoaderEntryOneShot", ENTRY_TRIAL).is_ok());
        crate::failpoint::arm("efivar-rm:LoaderEntryOneShot");
        assert!(arm(&mm).is_err());
        crate::failpoint::disarm_all();
        assert!(crate::fallback::disarm(&mm).is_ok());
        assert_eq!(
            v.get("LoaderEntryDefault"),
            None,
            "the slot stayed the default"
        );
        assert!(!is_armed(&mm));
    }

    #[test]
    fn disarm_keeps_the_slot_when_it_cannot_tell_whether_the_kernel_changed() {
        // When disarm cannot compare the kernel with the slot, it must not
        // drop the slot (the kernel from before the update) from the
        // default: the new kernel would then boot with no trial (audit
        // SYS-11).
        let armed_machine = |t: &Path| {
            let s = Script::default()
                .out(FIND, "/dev/vda1 vfat rw\n")
                .out(DF, "Avail\n900000000\n")
                .any_out("chattr -i", "")
                .any_out("chattr -i", "")
                .any_out("chattr -i", "");
            let mm = limine_machine(t, s);
            assert_eq!(arm(&mm).ok(), Some(true));
            assert!(std::fs::write(t.join("boot/vmlinuz-linux"), "K2").is_ok());
            mm
        };

        // A config it cannot read: nothing changes, and it says so.
        let t = tempfile::tempdir().expect("temp dir");
        let mm = armed_machine(t.path());
        assert!(std::fs::write(t.path().join("boot").join(CONFIG), "garbage\n").is_ok());
        assert!(disarm(&mm).is_err());
        assert_eq!(
            EfiVars::of(&mm).get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A)
        );
        assert!(is_armed(&mm), "the marker stays for the next try");

        // A marker a power cut left empty: the default still names the
        // slot, so the new kernel gets its trial.
        let t = tempfile::tempdir().expect("temp dir");
        let mm = armed_machine(t.path());
        assert!(std::fs::write(t.path().join("boot").join(ARMED), "").is_ok());
        assert!(disarm(&mm).is_ok());
        let v = EfiVars::of(&mm);
        assert_eq!(
            v.get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A)
        );
        assert_eq!(v.get("LoaderEntryOneShot").as_deref(), Some(ENTRY_TRIAL));
        assert!(!is_armed(&mm));

        // Neither the marker nor the default names a slot: kept, and an
        // error, never a silent "unchanged".
        let t = tempfile::tempdir().expect("temp dir");
        let mm = armed_machine(t.path());
        assert!(std::fs::write(t.path().join("boot").join(ARMED), "").is_ok());
        assert!(std::fs::remove_file(var(t.path(), "LoaderEntryDefault")).is_ok());
        assert!(disarm(&mm).is_err());
        assert!(is_armed(&mm));
        assert_eq!(EfiVars::of(&mm).get("LoaderEntryOneShot"), None);
    }

    #[test]
    fn a_blessing_cut_off_half_way_is_never_a_failed_trial() {
        // The trial booted; its blessing stops at a variable it cannot
        // remove (a crash there). The next boot, through whatever entry is
        // then the default and with Limine having offered the trial (the
        // proof a failed trial needs, ADR 0059 d9), must not record that
        // kernel as failed (audit SYS-14).
        for (cut, next_boot) in [
            ("LoaderEntryDefault", ENTRY_PREVIOUS_A),
            ("LoaderEntryOneShot", ENTRY_CURRENT),
        ] {
            let t = tempfile::tempdir().expect("temp dir");
            let s = Script::default()
                .out(FIND, "/dev/vda1 vfat rw\n")
                .out(DF, "Avail\n900000000\n")
                .any_out("chattr -i", "")
                .any_out("chattr -i", "")
                .any_out("chattr -i", "")
                .any_out("chattr -i", "");
            let mm = limine_machine(t.path(), s);
            assert_eq!(arm(&mm).ok(), Some(true));
            assert!(std::fs::write(t.path().join("boot/vmlinuz-linux"), "K2").is_ok());
            assert!(disarm(&mm).is_ok());
            // The trial booted; the one-shot is still set when the cut is
            // at its removal.
            if cut == "LoaderEntryDefault" {
                assert!(std::fs::remove_file(var(t.path(), "LoaderEntryOneShot")).is_ok());
            }
            select(t.path(), ENTRY_TRIAL);
            limine_booted(t.path());
            crate::failpoint::arm(&format!("efivar-rm:{cut}"));
            let blessing = judge_trial(&mm, Vec::new);
            crate::failpoint::disarm_all();
            assert!(blessing.is_err(), "{cut}: {blessing:?}");
            select(t.path(), next_boot);
            limine_booted(t.path());
            let next = judge_trial(&mm, Vec::new);
            assert!(!matches!(next, Ok(Check::Failed { .. })), "{cut}: {next:?}");
            assert!(!t.path().join("boot").join(TRIAL_FAILED).exists(), "{cut}");
        }
    }

    #[test]
    fn a_trial_that_did_not_boot_leaves_the_previous_kernel_and_says_so() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        assert_eq!(arm(&mm).ok(), Some(true));
        assert!(std::fs::write(esp.join("initramfs-linux.img"), "broken").is_ok());
        assert!(disarm(&mm).is_ok());
        // The trial panicked; the firmware came back through the default.
        assert!(
            std::fs::write(
                var(t.path(), "LoaderEntrySelected"),
                [
                    &[6u8, 0, 0, 0][..],
                    &ENTRY_PREVIOUS_A
                        .encode_utf16()
                        .chain([0])
                        .flat_map(u16::to_le_bytes)
                        .collect::<Vec<u8>>()
                ]
                .concat()
            )
            .is_ok()
        );
        // Through the firmware entry's Limine, whose menu had the trial.
        limine_booted(t.path());
        assert_eq!(
            boot_check(&mm).ok(),
            Some(Check::Failed {
                booted: ENTRY_PREVIOUS_A.into()
            })
        );
        assert!(esp.join(TRIAL_FAILED).exists());
        assert_eq!(
            EfiVars::of(&mm).get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A)
        );
    }

    #[test]
    fn a_trial_that_boots_unhealthy_keeps_the_previous_kernel_and_says_why() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        assert_eq!(arm(&mm).ok(), Some(true));
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "K2").is_ok());
        assert!(disarm(&mm).is_ok());
        let v = EfiVars::of(&mm);
        assert!(v.set(&mm.exec, "LoaderEntrySelected", ENTRY_TRIAL).is_ok());
        let problem =
            "/usr/lib/modules/6.18.0-arch1-1/modules.dep is missing: line one\nline two".to_owned();
        let found = crate::update::Problem {
            key: "modules:6.18.0-arch1-1".into(),
            text: problem.clone(),
        };
        assert_eq!(
            judge_trial(&mm, || vec![found.clone()]).ok(),
            Some(Check::Unhealthy {
                problems: vec![problem.clone()]
            })
        );
        assert_eq!(
            v.get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A)
        );
        assert!(!esp.join(TRIAL).exists());
        let record = std::fs::read_to_string(esp.join(TRIAL_FAILED)).unwrap_or_default();
        let first = record.lines().next().unwrap_or_default();
        assert!(first.contains("failed the health check"), "{record}");
        assert!(first.contains("line one line two"), "{record}");
        // The kernel that failed is named, so no update tries it again.
        assert!(failed_fingerprint(&esp).is_some(), "{record}");
        // Nothing pending any more: the next check has nothing to judge.
        assert_eq!(boot_check(&mm).ok(), Some(Check::Nothing));
    }

    fn write_boot_id(root: &Path, id: &str) {
        let p = root.join("proc/sys/kernel/random/boot_id");
        assert!(
            p.parent()
                .is_some_and(|d| std::fs::create_dir_all(d).is_ok())
        );
        assert!(std::fs::write(p, format!("{id}\n")).is_ok());
    }

    #[test]
    fn a_trial_armed_during_this_boot_is_judged_on_the_next_one() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        // A boot that came up through the slot (after a power cut) undoes
        // the update; the kernel files it puts back were never tried.
        write_boot_id(t.path(), "recovery-boot");
        assert_eq!(arm(&mm).ok(), Some(true));
        assert!(std::fs::write(esp.join("initramfs-linux.img"), "untried").is_ok());
        assert!(disarm(&mm).is_ok());
        let selected = [
            &[6u8, 0, 0, 0][..],
            &ENTRY_PREVIOUS_A
                .encode_utf16()
                .chain([0])
                .flat_map(u16::to_le_bytes)
                .collect::<Vec<u8>>(),
        ]
        .concat();
        assert!(std::fs::write(var(t.path(), "LoaderEntrySelected"), selected).is_ok());
        limine_booted(t.path());
        // The boot check of that same boot leaves the trial for the next.
        assert_eq!(boot_check(&mm).ok(), Some(Check::Nothing));
        assert!(esp.join(TRIAL).exists());
        assert!(!esp.join(TRIAL_FAILED).exists());
        assert_eq!(
            EfiVars::of(&mm).get("LoaderEntryOneShot").as_deref(),
            Some(ENTRY_TRIAL)
        );
        // The next boot did not come through the trial: that one failed.
        write_boot_id(t.path(), "next-boot");
        assert_eq!(
            boot_check(&mm).ok(),
            Some(Check::Failed {
                booted: ENTRY_PREVIOUS_A.into()
            })
        );
        assert!(esp.join(TRIAL_FAILED).exists());
    }

    #[test]
    fn a_new_update_cancels_a_pending_trial_before_pacman_runs() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        assert_eq!(arm(&mm).ok(), Some(true));
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "K2").is_ok());
        assert!(disarm(&mm).is_ok());
        assert!(esp.join(TRIAL).exists());
        // Another update before any reboot: the trial of K2 is called off,
        // and K2, never booted, does not become the fallback: slot A (K1,
        // which booted) stays the default and slot B is not written.
        assert_eq!(arm(&mm).ok(), Some(true));
        let v = EfiVars::of(&mm);
        assert_eq!(v.get("LoaderEntryOneShot"), None);
        assert!(!esp.join(TRIAL).exists());
        assert_eq!(
            v.get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A)
        );
        assert_eq!(slot_ok(&esp, SLOT_A), Ok(()));
        assert_eq!(
            std::fs::read_to_string(esp.join(SLOT_B).join("vmlinuz-linux"))
                .ok()
                .as_deref(),
            Some("K1"),
            "slot B not written"
        );
        assert_eq!(
            std::fs::read_to_string(esp.join(ARMED)).ok().as_deref(),
            Some("simurvan-previous-a\n")
        );
    }

    #[test]
    fn after_a_failed_trial_the_slot_that_boots_stays_the_fallback() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        assert_eq!(arm(&mm).ok(), Some(true));
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "BAD").is_ok());
        assert!(disarm(&mm).is_ok());
        // The trial never came up: the firmware booted slot A, through the
        // firmware entry's Limine, whose menu had the trial.
        let v = EfiVars::of(&mm);
        assert!(
            v.set(&mm.exec, "LoaderEntrySelected", ENTRY_PREVIOUS_A)
                .is_ok()
        );
        limine_booted(t.path());
        assert!(matches!(boot_check(&mm), Ok(Check::Failed { .. })));
        assert!(esp.join(TRIAL_FAILED).exists());
        // The next update (the fixed kernel) keeps slot A, never the bad one.
        let armed = arm(&mm);
        assert!(armed.is_ok(), "{armed:?} {:?}", mm.exec.seen());
        assert_eq!(
            v.get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A)
        );
        assert_eq!(
            std::fs::read_to_string(esp.join(SLOT_B).join("vmlinuz-linux"))
                .ok()
                .as_deref(),
            Some("K1")
        );
        assert!(!crate::boot::same_file(
            &esp.join("vmlinuz-linux"),
            &esp.join(SLOT_A).join("vmlinuz-linux")
        ));
        // Its kernel boots as the trial: the failure is answered.
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "GOOD").is_ok());
        assert!(disarm(&mm).is_ok());
        assert!(v.set(&mm.exec, "LoaderEntrySelected", ENTRY_TRIAL).is_ok());
        assert_eq!(judge_trial(&mm, Vec::new).ok(), Some(Check::Blessed));
        assert!(!esp.join(TRIAL_FAILED).exists());
        assert_eq!(v.get("LoaderEntryDefault"), None);
    }

    /// Audit SYS-01 (ADR 0057): after a failed trial, an update that brings
    /// no new kernel never arms a trial of the kernel that already failed;
    /// a different kernel still gets its trial.
    #[test]
    fn the_kernel_whose_trial_failed_is_never_tried_again() {
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "{t:?}");
        let Ok(t) = t else { return };
        // The fake runs commands in order: each arm checks the ESP, then
        // each EFI variable written is one `chattr -i`.
        let mut s = Script::default();
        for chattrs in [0, 2, 4] {
            s = s
                .out(FIND, "/dev/vda1 vfat rw\n")
                .out(DF, "Avail\n900000000\n");
            for _ in 0..chattrs {
                s = s.any_out("chattr -i", "");
            }
        }
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        let v = EfiVars::of(&mm);
        assert_eq!(arm(&mm).ok(), Some(true));
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "K2 hangs").is_ok());
        assert!(disarm(&mm).is_ok());
        assert_eq!(v.get("LoaderEntryOneShot").as_deref(), Some(ENTRY_TRIAL));
        assert!(
            v.set(&mm.exec, "LoaderEntrySelected", ENTRY_PREVIOUS_A)
                .is_ok()
        );
        limine_booted(t.path());
        assert!(matches!(boot_check(&mm), Ok(Check::Failed { .. })));
        let record = std::fs::read_to_string(esp.join(TRIAL_FAILED)).unwrap_or_default();
        assert!(
            record.starts_with(&format!(
                "booted {ENTRY_PREVIOUS_A} instead of {}\n",
                Own::Trial
            )),
            "{record}"
        );
        assert!(record.contains("\nfile vmlinuz-linux 8 "), "{record}");
        // An update with nothing new (or a state-only run): K2 is still the
        // current entry's kernel. No trial, no one-shot; slot A stays the
        // default; the failure stays on record.
        let second = arm(&mm);
        assert_eq!(
            second.as_ref().ok(),
            Some(&true),
            "{second:?} {:?}",
            mm.exec.seen()
        );
        assert!(disarm(&mm).is_ok());
        assert_eq!(v.get("LoaderEntryOneShot"), None);
        assert!(!esp.join(TRIAL).exists());
        assert!(!esp.join(ARMED).exists());
        assert_eq!(
            v.get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A)
        );
        assert!(esp.join(TRIAL_FAILED).exists());
        // A different kernel (K3) arrives: it gets its trial.
        assert_eq!(arm(&mm).ok(), Some(true));
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "K3").is_ok());
        assert!(disarm(&mm).is_ok());
        assert_eq!(v.get("LoaderEntryOneShot").as_deref(), Some(ENTRY_TRIAL));
        assert!(esp.join(TRIAL).exists());
    }

    /// A failure marker from before ADR 0057 names no files: the next
    /// update arms a trial as before, never guesses the kernel failed.
    #[test]
    fn a_failure_marker_without_files_never_blocks_a_trial() {
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "{t:?}");
        let Ok(t) = t else { return };
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        assert_eq!(arm(&mm).ok(), Some(true));
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "K2").is_ok());
        assert!(
            std::fs::write(
                esp.join(TRIAL_FAILED),
                "booted x instead of simurvan-trial\n"
            )
            .is_ok()
        );
        assert!(disarm(&mm).is_ok());
        assert_eq!(
            EfiVars::of(&mm).get("LoaderEntryOneShot").as_deref(),
            Some(ENTRY_TRIAL)
        );
    }

    /// Audit SYS-02 (ADR 0057): the kernel's verdict never waits on the
    /// Limine binary's promotion, which the boot check no longer runs.
    #[test]
    fn a_failing_limine_promotion_never_holds_back_the_verdict() {
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "{t:?}");
        let Ok(t) = t else { return };
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        assert_eq!(arm(&mm).ok(), Some(true));
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "K2").is_ok());
        assert!(disarm(&mm).is_ok());
        // A new Limine waits for promotion, and this boot came through it.
        assert!(std::fs::create_dir_all(esp.join("EFI/BOOT")).is_ok());
        assert!(std::fs::create_dir_all(esp.join("EFI/simurvan")).is_ok());
        assert!(std::fs::write(esp.join(limine_primary(Arch::X86_64)), "limine-new").is_ok());
        assert!(std::fs::write(esp.join(limine_removable(Arch::X86_64)), "limine-old").is_ok());
        assert!(std::fs::write(esp.join(LIMINE_PENDING), "pending").is_ok());
        let v = EfiVars::of(&mm);
        assert!(
            v.set(
                &mm.exec,
                "LoaderImageIdentifier",
                "\\EFI\\simurvan\\BOOTX64.EFI"
            )
            .is_ok()
        );
        assert!(v.set(&mm.exec, "LoaderEntrySelected", ENTRY_TRIAL).is_ok());
        crate::failpoint::arm("limine.binary:removable");
        let r = judge_trial(&mm, Vec::new);
        crate::failpoint::disarm_all();
        assert_eq!(r.ok(), Some(Check::Blessed));
        assert!(!esp.join(TRIAL).exists());
        assert_eq!(v.get("LoaderEntryDefault"), None);
        // The binary is still pending, for the CLI's separate step.
        assert!(esp.join(LIMINE_PENDING).exists());
    }

    #[test]
    fn a_rollback_leaves_no_slot_default_and_no_trial() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "")
            .any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        assert_eq!(arm(&mm).ok(), Some(true));
        assert!(std::fs::write(esp.join(TRIAL_FAILED), "booted x\n").is_ok());
        assert!(after_rollback(&mm).is_ok());
        let v = EfiVars::of(&mm);
        assert_eq!(v.get("LoaderEntryDefault"), None);
        assert_eq!(v.get("LoaderEntryOneShot"), None);
        for f in [TRIAL, TRIAL_FAILED, ARMED] {
            assert!(!esp.join(f).exists(), "{f}");
        }
    }

    #[test]
    fn the_way_back_never_writes_the_slot_the_default_still_names() {
        // A rollback cut off before its boot steps: the update's fallback
        // slot is still the default, and the root put back has the same
        // kernel as the snapshot with another initramfs. That slot is what
        // starts now, so the way back leaves it whole and as it is; only
        // the other slot gets the root's own files.
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default().any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        let dir = |name: &str, initramfs: &str| {
            let d = t.path().join(name);
            assert!(std::fs::create_dir_all(&d).is_ok());
            for (n, body) in [
                ("vmlinuz-linux", "K1"),
                ("intel-ucode.img", "U1"),
                ("initramfs-linux.img", initramfs),
                ("initramfs-linux-fallback.img", "F1"),
            ] {
                assert!(std::fs::write(d.join(n), body).is_ok());
            }
            d
        };
        let ours = dir("ours", "I-ours");
        let theirs = dir("theirs", "I-theirs");
        let v = EfiVars::of(&mm);
        assert!(
            v.set(&mm.exec, "LoaderEntryDefault", ENTRY_PREVIOUS_A)
                .is_ok()
        );
        let got = slots_back(&mm, &ours, &theirs);
        assert_eq!(got.ok(), Some(vec![SLOT_B]));
        assert_eq!(
            std::fs::read_to_string(esp.join(SLOT_A).join("initramfs-linux.img")).ok(),
            Some("I1".to_owned()),
            "the default slot was written"
        );
        assert_eq!(slot_ok(&esp, SLOT_A), Ok(()));
        assert_eq!(
            std::fs::read_to_string(esp.join(SLOT_B).join("initramfs-linux.img")).ok(),
            Some("I-ours".to_owned())
        );
        assert_eq!(slot_ok(&esp, SLOT_B), Ok(()));
        assert_eq!(
            v.get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A)
        );
    }

    #[test]
    fn an_undone_update_simply_goes_back_to_the_current_entry() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "");
        let mm = limine_machine(t.path(), s);
        assert_eq!(arm(&mm).ok(), Some(true));
        // Kernel unchanged (or put back by the undo).
        assert!(disarm(&mm).is_ok());
        let v = EfiVars::of(&mm);
        assert_eq!(v.get("LoaderEntryDefault"), None);
        assert_eq!(v.get("LoaderEntryOneShot"), None);
        assert!(!t.path().join("boot").join(TRIAL).exists());
        // Next update uses the other slot? No: the default is unset, so slot A again.
        assert_eq!(spare_slot(&v), (SLOT_A, Own::PreviousA));
    }

    #[test]
    fn arm_refuses_a_full_or_missing_esp_and_changes_nothing() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n1000\n");
        let mm = limine_machine(t.path(), s);
        // A new kernel needs copying into slot A, and there is no room.
        assert!(std::fs::write(t.path().join("boot/vmlinuz-linux"), "K-new-and-bigger").is_ok());
        assert!(matches!(arm(&mm), Err(Error::NoSpace(_))));
        assert_eq!(EfiVars::of(&mm).get("LoaderEntryDefault"), None);
        assert!(!is_armed(&mm));
        let s = Script::default().fail(FIND, "");
        let mm = Machine {
            root: t.path().to_owned(),
            exec: s,
            arch: crate::Arch::X86_64,
        };
        assert!(matches!(arm(&mm), Err(Error::Layout(_))));
    }

    #[test]
    fn health_lists_every_file_the_config_names() {
        let t = tempfile::tempdir().expect("temp dir");
        let _mm = limine_machine(t.path(), Script::default());
        let f = entry_files(&t.path().join("boot"));
        assert!(f.contains(&(
            Own::PreviousB.title().to_owned(),
            "simurvan/slot-b/initramfs-linux.img".to_owned()
        )));
        assert!(f.contains(&(Own::Trial.title().to_owned(), "vmlinuz-linux".to_owned())));
        assert_eq!(current_files(&standard(&files(), "q")).ok(), Some(files()));
    }

    /// Audit RX-SY-6: the boot's check waits for an update that holds the
    /// lock (one a quick login started) before it touches the boot entries,
    /// then makes its verdict.
    #[test]
    fn the_boot_check_waits_for_a_running_update() {
        let t = tempfile::tempdir().expect("temp dir");
        let root = t.path().to_owned();
        let held = crate::update::lock(&m(&root, Script::default())).expect("the lock is free");
        let (tx, rx) = std::sync::mpsc::channel();
        let checker = std::thread::spawn(move || {
            let checked = boot_check(&m(&root, Script::default()));
            let _ = tx.send(matches!(checked, Ok(Check::Nothing)));
        });
        assert!(
            rx.recv_timeout(std::time::Duration::from_millis(300))
                .is_err(),
            "the boot check ran beside the update"
        );
        drop(held);
        assert_eq!(
            rx.recv_timeout(std::time::Duration::from_secs(10)),
            Ok(true)
        );
        assert!(checker.join().is_ok());
    }

    /// Audit RX-SY-11, ADR 0100: after a rollback, until the restart,
    /// neither Limine's binary nor its menu is written from the root that
    /// is going away.
    #[test]
    fn nothing_writes_the_efi_partition_while_a_rollback_waits_for_the_restart() {
        let t = tempfile::tempdir().expect("temp dir");
        let mm = limine_machine(t.path(), Script::default());
        let w = |p: &str, b: &str| {
            let p = t.path().join(p);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(t.path())).is_ok());
            assert!(std::fs::write(p, b).is_ok());
        };
        w("usr/share/limine/BOOTX64.EFI", "limine-12.11.3");
        w("boot/EFI/simurvan/BOOTX64.EFI", "limine-12.11.1");
        w(
            crate::rollback::REBOOT_PENDING.trim_start_matches('/'),
            "simurvan: the rollback to snapshot 4 is done; restart it now\n",
        );
        let config = read_config(&mm).ok();
        let busy = |r: Result<(), Error>| matches!(r, Err(Error::Busy(why)) if why.contains("restart it now"));
        assert!(busy(update_binary(&mm).map(drop)));
        assert!(busy(refresh_config(&mm, "/run/s").map(drop)));
        assert_eq!(
            std::fs::read_to_string(t.path().join("boot").join(limine_primary(Arch::X86_64)))
                .unwrap_or_default(),
            "limine-12.11.1"
        );
        assert_eq!(read_config(&mm).ok(), config);
        assert!(mm.exec.seen().is_empty(), "{:?}", mm.exec.seen());
    }

    #[test]
    fn a_new_limine_goes_to_the_primary_copy_then_after_a_boot_through_it_to_the_removable_one() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        let w = |p: &str, b: &str| {
            let p = t.path().join(p);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(t.path())).is_ok());
            assert!(std::fs::write(p, b).is_ok());
        };
        w("usr/share/limine/BOOTX64.EFI", "limine-12.11.3");
        w("boot/EFI/simurvan/BOOTX64.EFI", "limine-12.11.1");
        w("boot/EFI/BOOT/BOOTX64.EFI", "limine-12.11.1");
        assert_eq!(update_binary(&mm).ok(), Some(true));
        assert_eq!(
            std::fs::read_to_string(esp.join(limine_primary(Arch::X86_64))).unwrap_or_default(),
            "limine-12.11.3"
        );
        assert_eq!(
            std::fs::read_to_string(esp.join(limine_removable(Arch::X86_64))).unwrap_or_default(),
            "limine-12.11.1",
            "the fallback moved too early"
        );
        // A boot that does not say it came through /EFI/simurvan changes nothing.
        assert_eq!(promote_binary(&mm).ok(), Some(false));
        assert!(esp.join(LIMINE_PENDING).exists());
        let mut v = vec![6u8, 0, 0, 0];
        v.extend(
            "\\EFI\\simurvan\\BOOTX64.EFI"
                .encode_utf16()
                .chain([0])
                .flat_map(u16::to_le_bytes),
        );
        assert!(std::fs::write(var(t.path(), "LoaderImageIdentifier"), v).is_ok());
        assert_eq!(promote_binary(&mm).ok(), Some(true));
        assert_eq!(
            std::fs::read_to_string(esp.join(limine_removable(Arch::X86_64))).unwrap_or_default(),
            "limine-12.11.3"
        );
        assert!(!esp.join(LIMINE_PENDING).exists());
        // Nothing new: nothing to do.
        assert_eq!(update_binary(&mm).ok(), Some(false));
    }

    #[test]
    fn a_failed_primary_write_leaves_both_copies_bootable() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        for (p, b) in [
            ("usr/share/limine/BOOTX64.EFI", "new"),
            ("boot/EFI/simurvan/BOOTX64.EFI", "old"),
            ("boot/EFI/BOOT/BOOTX64.EFI", "old"),
        ] {
            let p = t.path().join(p);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(t.path())).is_ok());
            assert!(std::fs::write(p, b).is_ok());
        }
        crate::failpoint::arm("limine.binary:primary");
        assert!(update_binary(&mm).is_err());
        crate::failpoint::disarm_all();
        assert_eq!(
            std::fs::read_to_string(esp.join(limine_primary(Arch::X86_64))).unwrap_or_default(),
            "old"
        );
        assert_eq!(
            std::fs::read_to_string(esp.join(limine_removable(Arch::X86_64))).unwrap_or_default(),
            "old"
        );
        assert!(!esp.join(LIMINE_PENDING).exists());
    }

    /// The ESP of a machine whose limine package ships `new`, with the
    /// firmware entry's copy and the removable copy as given (`None`: gone).
    fn mend_machine(t: &Path, primary: Option<&[u8]>, removable: Option<&[u8]>) -> Machine<Script> {
        let w = |p: &str, b: &[u8]| {
            let p = t.join(p);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(t)).is_ok());
            assert!(std::fs::write(p, b).is_ok());
        };
        w(
            "usr/share/limine/BOOTX64.EFI",
            b"limine-12.11.3 whole binary",
        );
        if let Some(b) = primary {
            w("boot/EFI/simurvan/BOOTX64.EFI", b);
        }
        if let Some(b) = removable {
            w("boot/EFI/BOOT/BOOTX64.EFI", b);
        }
        m(t, Script::default())
    }

    fn bytes_of(p: &Path) -> Option<Vec<u8>> {
        std::fs::read(p).ok()
    }

    /// Files left in `dir` by a write that did not finish (temp files are
    /// `.NAME.simurvan-PID.tmp`).
    fn temps(dir: &Path) -> Vec<String> {
        std::fs::read_dir(dir)
            .map(|d| {
                d.filter_map(Result::ok)
                    .map(|e| e.file_name().to_string_lossy().into_owned())
                    .filter(|n| n.starts_with('.'))
                    .collect()
            })
            .unwrap_or_default()
    }

    /// Review of #285: an EFI partition that fills up while the removable
    /// copy is written leaves that copy as it was (here gone) and no temp
    /// file, and says so; the repair run again then puts it back whole.
    #[test]
    fn a_full_efi_partition_leaves_the_fallback_copy_as_it_was_and_a_retry_completes_it() {
        let t = tempfile::tempdir().expect("temp dir");
        let mm = mend_machine(t.path(), Some(b"limine-12.11.3 whole binary"), None);
        let esp = t.path().join("boot");
        let removable = esp.join(limine_removable(Arch::X86_64));
        crate::failpoint::arm("boot.copy:BOOTX64.EFI");
        let r = mend_binaries(&mm);
        crate::failpoint::disarm_all();
        assert!(r.is_err(), "{r:?}");
        assert!(!removable.exists());
        assert_eq!(temps(&esp.join("EFI/BOOT")), Vec::<String>::new());
        assert_eq!(
            mend_binaries(&mm).ok(),
            Some(vec![limine_removable(Arch::X86_64)])
        );
        assert_eq!(
            bytes_of(&removable),
            Some(b"limine-12.11.3 whole binary".to_vec())
        );
        assert_eq!(mend_binaries(&mm).ok(), Some(Vec::new()));
    }

    /// A copy cut short by an earlier copy straight onto its place is put
    /// back; a write of it that fails before the rename leaves the cut copy
    /// untouched (not a second, shorter one) and its temp file removed.
    #[test]
    fn a_cut_short_copy_is_put_back_and_a_failed_rename_leaves_it_untouched() {
        let t = tempfile::tempdir().expect("temp dir");
        let mm = mend_machine(
            t.path(),
            Some(b"limine-12.11.3 whole binary"),
            Some(b"limine-12.11.3 who"),
        );
        let esp = t.path().join("boot");
        let removable = esp.join(limine_removable(Arch::X86_64));
        crate::failpoint::arm("limine.binary:mend");
        let r = mend_binaries(&mm);
        crate::failpoint::disarm_all();
        assert!(r.is_err(), "{r:?}");
        assert_eq!(bytes_of(&removable), Some(b"limine-12.11.3 who".to_vec()));
        assert_eq!(temps(&esp.join("EFI/BOOT")), Vec::<String>::new());
        assert_eq!(
            mend_binaries(&mm).ok(),
            Some(vec![limine_removable(Arch::X86_64)])
        );
        assert_eq!(
            bytes_of(&removable),
            Some(b"limine-12.11.3 whole binary".to_vec())
        );
    }

    /// Both copies gone or empty: both put back. Whole copies of another
    /// binary are kept: the previous Limine on the removable path while a
    /// new one waits for a boot through it.
    #[test]
    fn copies_gone_or_empty_are_put_back_and_another_whole_binary_is_kept() {
        let t = tempfile::tempdir().expect("temp dir");
        let mm = mend_machine(t.path(), None, Some(b""));
        let esp = t.path().join("boot");
        assert_eq!(
            mend_binaries(&mm).ok(),
            Some(vec![
                limine_primary(Arch::X86_64),
                limine_removable(Arch::X86_64)
            ])
        );
        for copy in [limine_primary(Arch::X86_64), limine_removable(Arch::X86_64)] {
            assert_eq!(
                bytes_of(&esp.join(copy)),
                Some(b"limine-12.11.3 whole binary".to_vec())
            );
        }
        let t = tempfile::tempdir().expect("temp dir");
        let mm = mend_machine(
            t.path(),
            Some(b"limine-12.11.3 whole binary"),
            Some(b"limine-12.11.1 whole binary"),
        );
        assert_eq!(mend_binaries(&mm).ok(), Some(Vec::new()));
        assert_eq!(
            bytes_of(&t.path().join("boot").join(limine_removable(Arch::X86_64))),
            Some(b"limine-12.11.1 whole binary".to_vec())
        );
    }

    /// A copy that cannot be put back because the package's binary is gone
    /// is an error naming it, not a repair that reports success.
    #[test]
    fn a_lost_copy_with_no_package_binary_is_an_error() {
        let t = tempfile::tempdir().expect("temp dir");
        let mm = mend_machine(t.path(), Some(b"x"), None);
        assert!(std::fs::remove_file(t.path().join("usr/share/limine/BOOTX64.EFI")).is_ok());
        let r = mend_binaries(&mm);
        assert!(
            matches!(&r, Err(Error::Invalid(why)) if why.contains("limine package")),
            "{r:?}"
        );
    }

    /// The slot that is the default boots this machine's fallback kernel:
    /// the one from before a kernel that waits for its trial or failed it.
    /// When that slot is damaged, an update must not start: the spare slot
    /// would be filled from the current entry, which is that untried or
    /// failed kernel, and an update cut off half way would "fall back" to
    /// it (ADR 0021, amendment of 2026-11-30; audit SYS-12).
    #[test]
    fn a_damaged_default_slot_is_never_replaced_by_an_untried_kernel() {
        for failed in [false, true] {
            let t = tempfile::tempdir().expect("temp dir");
            let mm = limine_machine(t.path(), update_calls(Script::default(), 3));
            let esp = t.path().join("boot");
            assert_eq!(arm(&mm).ok(), Some(true), "{:?}", mm.exec.seen());
            assert!(std::fs::write(esp.join("vmlinuz-linux"), "K2").is_ok());
            assert!(disarm(&mm).is_ok(), "{:?}", mm.exec.seen());
            let v = EfiVars::of(&mm);
            assert_eq!(
                v.get("LoaderEntryDefault").as_deref(),
                Some(ENTRY_PREVIOUS_A)
            );
            if failed {
                assert!(
                    std::fs::write(
                        esp.join(TRIAL_FAILED),
                        "booted simurvan-previous-a instead of simurvan-trial\n"
                    )
                    .is_ok()
                );
            }
            // One file of the default slot changes on the disk.
            assert!(std::fs::write(esp.join(SLOT_A).join("vmlinuz-linux"), "K?").is_ok());
            let spare = std::fs::read(esp.join(SLOT_B).join("vmlinuz-linux")).ok();
            let refused = arm(&mm);
            assert!(
                matches!(&refused, Err(Error::Invalid(msg))
                    if msg.contains(ENTRY_PREVIOUS_A)
                        && msg.contains("has changed since it was copied")
                        && msg.contains("sudo simurvan doctor")),
                "{refused:?}"
            );
            assert_eq!(
                std::fs::read(esp.join(SLOT_B).join("vmlinuz-linux")).ok(),
                spare,
                "the spare slot never takes the untried kernel"
            );
            assert_eq!(spare.as_deref(), Some(&b"K1"[..]));
            assert_eq!(
                v.get("LoaderEntryDefault").as_deref(),
                Some(ENTRY_PREVIOUS_A),
                "the default is left as it was"
            );
            assert!(!is_armed(&mm));
            assert_eq!(
                default_slot(&esp, &v).err().map(|e| e.to_string()),
                refused.err().map(|e| e.to_string())
            );
        }
    }

    /// A default that names no slot, or a slot that is whole, is no reason
    /// to refuse (audit SYS-12).
    #[test]
    fn a_whole_default_slot_or_none_is_no_reason_to_refuse() {
        let t = tempfile::tempdir().expect("temp dir");
        let mm = limine_machine(t.path(), Script::default());
        let esp = t.path().join("boot");
        let v = EfiVars::of(&mm);
        assert_eq!(default_slot(&esp, &v).ok(), Some(None));
        let set = |entry: &str| {
            let mut b = vec![7u8, 0, 0, 0];
            b.extend(entry.encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
            assert!(std::fs::write(var(t.path(), "LoaderEntryDefault"), b).is_ok());
        };
        set(ENTRY_CURRENT);
        assert_eq!(default_slot(&esp, &v).ok(), Some(None));
        set(ENTRY_PREVIOUS_B);
        assert_eq!(default_slot(&esp, &v).ok(), Some(Some(Own::PreviousB)));
        assert!(std::fs::remove_file(esp.join(SLOT_B).join(MANIFEST)).is_ok());
        assert!(
            matches!(default_slot(&esp, &v), Err(Error::Invalid(e)) if e.contains("no manifest"))
        );
    }

    /// `limine_machine`, with a config that has no trial entry: the first
    /// config layout (81fc615) had none, and a hand-written one may not.
    fn limine_machine_without_trial(t: &Path, s: Script) -> Machine<Script> {
        let mm = limine_machine(t, s);
        let mut c = standard(&files(), "root=UUID=x rw quiet");
        c.entries.retain(|e| e.own != Own::Trial);
        assert!(write_config(&mm, &c).is_ok());
        assert!(read_config(&mm).is_ok_and(|c| c.entry(Own::Trial).is_none()));
        mm
    }

    /// A one-shot that names an entry the config does not have is ignored
    /// by Limine: the default slot boots, and the new kernel's trial never
    /// happens. Before the one-shot is set, the trial entry is put back as
    /// [`standard`] writes it, from the current entry (audit SYS-13; Saman,
    /// 2026-12-07 12:22 +0330).
    #[test]
    fn a_config_without_the_trial_entry_gets_it_back_before_a_trial_is_armed() {
        let t = tempfile::tempdir().expect("temp dir");
        let mm = limine_machine_without_trial(t.path(), update_calls(Script::default(), 3));
        assert_eq!(arm(&mm).ok(), Some(true), "{:?}", mm.exec.seen());
        assert!(std::fs::write(t.path().join("boot/vmlinuz-linux"), "K2").is_ok());
        assert!(disarm(&mm).is_ok(), "{:?}", mm.exec.seen());
        let v = EfiVars::of(&mm);
        assert_eq!(v.get("LoaderEntryOneShot").as_deref(), Some(ENTRY_TRIAL));
        assert_eq!(
            read_config(&mm).ok(),
            Some(standard(&files(), "root=UUID=x rw quiet")),
            "the trial entry is back, fourth, as standard() writes it"
        );
        // And the trial runs as it does on any machine.
        let _ = std::fs::remove_file(var(t.path(), "LoaderEntryOneShot"));
        select(t.path(), ENTRY_TRIAL);
        limine_booted(t.path());
        assert_eq!(judge_trial(&mm, Vec::new).ok(), Some(Check::Blessed));
    }

    /// When the trial entry cannot be put back, no one-shot names it: the
    /// error says why, the slot (the kernel from before the update) stays
    /// the default and the marker stays for the next try (audit SYS-13).
    #[test]
    fn no_trial_is_armed_for_an_entry_the_config_does_not_have() {
        let t = tempfile::tempdir().expect("temp dir");
        let mm = limine_machine_without_trial(t.path(), update_calls(Script::default(), 3));
        assert_eq!(arm(&mm).ok(), Some(true), "{:?}", mm.exec.seen());
        assert!(std::fs::write(t.path().join("boot/vmlinuz-linux"), "K2").is_ok());
        crate::failpoint::arm("limine.config:write");
        let r = disarm(&mm);
        crate::failpoint::disarm_all();
        assert!(
            matches!(&r, Err(Error::Invalid(e))
                if e.contains(&format!("no `{}` entry", Own::Trial))
                    && e.contains("the kernel from before the update stays the default")),
            "{r:?}"
        );
        let v = EfiVars::of(&mm);
        assert_eq!(v.get("LoaderEntryOneShot"), None);
        assert_eq!(
            v.get("LoaderEntryDefault").as_deref(),
            Some(ENTRY_PREVIOUS_A)
        );
        assert!(is_armed(&mm), "the marker stays for the next try");
        assert!(!t.path().join("boot").join(TRIAL).exists());
        assert!(read_config(&mm).is_ok_and(|c| c.entry(Own::Trial).is_none()));
        // The next try puts it back and arms the trial.
        assert!(disarm(&mm).is_ok(), "{:?}", mm.exec.seen());
        assert_eq!(v.get("LoaderEntryOneShot").as_deref(), Some(ENTRY_TRIAL));
        assert!(read_config(&mm).is_ok_and(|c| c.entry(Own::Trial).is_some()));
    }

    /// A trial that waits on a config which lost its trial entry (a
    /// hand-edited config, or `simurvan boot config` from an older
    /// release): the boot that did not offer it puts the entry back before
    /// it sets the one-shot again, so the next boot can start it (audit
    /// SYS-13; ADR 0059 decision 9).
    #[test]
    fn a_waiting_trial_whose_entry_is_gone_gets_it_back_at_the_boot_check() {
        let t = tempfile::tempdir().expect("temp dir");
        let mm = trial_pending_then_booted(
            t.path(),
            update_calls(Script::default(), 3),
            ENTRY_PREVIOUS_A,
        );
        let mut c = read_config(&mm).expect("config");
        c.entries.retain(|e| e.own != Own::Trial);
        assert!(write_config(&mm, &c).is_ok());
        // The menu of this boot had no trial: no verdict.
        assert!(
            std::fs::write(
                var(t.path(), "LoaderEntries"),
                loader_entries(&[ENTRY_CURRENT, ENTRY_PREVIOUS_A, ENTRY_PREVIOUS_B])
            )
            .is_ok()
        );
        let r = judge_trial(&mm, Vec::new);
        assert!(
            matches!(&r, Ok(Check::NotOffered { booted, .. }) if booted == ENTRY_PREVIOUS_A),
            "{r:?}"
        );
        assert_eq!(
            EfiVars::of(&mm).get("LoaderEntryOneShot").as_deref(),
            Some(ENTRY_TRIAL)
        );
        let back = read_config(&mm).expect("config");
        let trial = back.entry(Own::Trial).expect("the trial entry is back");
        let current = back.entry(Own::Current).expect("current entry");
        assert_eq!(trial.kernel, current.kernel);
        assert_eq!(trial.modules, current.modules);
        assert_eq!(trial.cmdline, format!("{} {TRIAL_ARGS}", current.cmdline));
        assert_eq!(back.entries[3].own, Own::Trial);
        assert!(!t.path().join("boot").join(TRIAL_FAILED).exists());
    }

    #[test]
    fn loader_info_with_the_new_version_promotes_the_binary() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        let (new, old) = (
            limine_binary("new", "12.11.3"),
            limine_binary("old", "12.11.1"),
        );
        for (p, b) in [
            ("usr/share/limine/BOOTX64.EFI", new.as_slice()),
            ("boot/EFI/simurvan/BOOTX64.EFI", old.as_slice()),
            ("boot/EFI/BOOT/BOOTX64.EFI", old.as_slice()),
            (
                "var/lib/pacman/local/limine-12.11.3-1/desc",
                b"%NAME%\nlimine\n\n%VERSION%\n12.11.3-1\n",
            ),
        ] {
            let p = t.path().join(p);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(t.path())).is_ok());
            assert!(std::fs::write(p, b).is_ok());
        }
        assert_eq!(installed_limine_version(&mm).as_deref(), Some("12.11.3"));
        assert_eq!(update_binary(&mm).ok(), Some(true));
        let info = |v: &str| {
            let mut b = vec![6u8, 0, 0, 0];
            b.extend(v.encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
            assert!(std::fs::write(var(t.path(), "LoaderInfo"), b).is_ok());
        };
        // Booted through the old binary (the firmware fell back): no.
        info("Limine 12.11.1");
        assert_eq!(promote_binary(&mm).ok(), Some(false));
        info("Limine 12.11.3");
        assert_eq!(promote_binary(&mm).ok(), Some(true));
        assert_eq!(
            std::fs::read(esp.join(limine_removable(Arch::X86_64))).unwrap_or_default(),
            new
        );
    }

    /// A stand-in Limine binary: `tag`, then the `LoaderInfo` it sets,
    /// built in as Limine builds it (`L"Limine <version>"`).
    fn limine_binary(tag: &str, version: &str) -> Vec<u8> {
        [tag.as_bytes(), &wide(&format!("Limine {version}"))].concat()
    }

    /// ADR 0178: the menu shows Simurvan, the collapsed `Advanced options`
    /// and Microsoft's system, each by a name people read; the rest is
    /// inside the directory. Written against what main also has
    /// (`standard`, `render`, `loaders_on`), so it ran there first and
    /// failed.
    #[test]
    fn the_menu_is_simurvan_advanced_options_and_the_other_systems() {
        let t = tempfile::tempdir().expect("temp dir");
        let boot = t.path().join("EFI/Microsoft/Boot");
        assert!(std::fs::create_dir_all(&boot).is_ok());
        assert!(std::fs::write(boot.join("bootmgfw.efi"), "MZ").is_ok());
        let found = loaders_on(
            Arch::X86_64,
            t.path(),
            "0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f",
        );
        let text = standard(&files(), "root=UUID=x rw")
            .with_chains(found)
            .render();
        let titles: Vec<&str> = text.lines().filter(|l| l.starts_with('/')).collect();
        let microsoft = format!("/{MICROSOFT_TITLE}");
        assert_eq!(
            titles,
            [
                "/Simurvan",
                "/Advanced options",
                "//Previous kernel (A)",
                "//Previous kernel (B)",
                "//New kernel (trial)",
                "//All drivers (fallback)",
                microsoft.as_str(),
            ],
            "{text}"
        );
        // Collapsed (no `+`), with no arrow of its own: Limine draws `[+]`.
        assert!(!text.contains("/+"), "{text}");
        assert!(!text.contains('▸'), "{text}");
    }

    /// Each identifier Simurvan writes to a boot variable is the one Limine
    /// 12.11.1 derives for the entry (common/menu.c, `bli_entry_base_id`),
    /// and the probe on OVMF uses the same titles and identifiers.
    #[test]
    fn the_menus_identifiers_are_limines() {
        for o in Own::ALL {
            let path = if o.advanced() {
                format!("{ADVANCED}/{}", o.title())
            } else {
                o.title().to_owned()
            };
            assert_eq!(bli_id(&path), o.menu_id(), "{o:?}");
            assert_eq!(bli_id(o.flat()), o.flat(), "{o:?}");
            assert_eq!(Own::from_id(o.menu_id()), Some(o));
            assert_eq!(Own::from_id(o.flat()), Some(o));
            assert!(menu_title_ok(o.title()), "{o:?}");
        }
        assert_eq!(bli_id("OSes/Arch Linux"), "OSes.Arch-Linux");
        assert_eq!(bli_id("a#b"), "a--b", "`#` is escaped, then mapped");
        assert_eq!(bli_id(".."), "..-");
        assert_eq!(bli_id(&"x".repeat(300)).len(), 232);
        assert_eq!(Own::from_id(MICROSOFT_TITLE), None);
        let probe = std::fs::read_to_string(
            Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/limine/probe.sh"),
        )
        .expect("tests/limine/probe.sh");
        for needle in [
            format!("\n/{}\n", Own::Current.title()),
            format!("\n/{ADVANCED}\n"),
            format!("\n//{}\n", Own::PreviousA.title()),
            format!("\n//{}\n", Own::Trial.title()),
            Own::PreviousA.menu_id().to_owned(),
            Own::Trial.menu_id().to_owned(),
            Own::PreviousA.flat().to_owned(),
        ] {
            assert!(probe.contains(&needle), "probe.sh lacks {needle:?}");
        }
    }

    #[test]
    fn the_menu_reads_back_and_a_flat_config_stays_flat_when_read() {
        let menu = standard(&files(), "root=UUID=x rw").with_chains(vec![boot_manager()]);
        let back = Config::parse(&menu.render()).expect("parses");
        assert_eq!(back, menu);
        assert_eq!(back.layout, Layout::Menu);
        assert_eq!(
            back.entry_by_id(Own::PreviousA.menu_id()).map(|e| e.own),
            Some(Own::PreviousA)
        );
        assert!(back.entry_by_id(Own::PreviousA.flat()).is_none());
        let flat = Config {
            layout: Layout::Flat,
            ..menu.clone()
        };
        let text = flat.render();
        assert!(text.contains("\n/simurvan-previous-a\n"), "{text}");
        assert!(!text.contains(ADVANCED), "{text}");
        let back = Config::parse(&text).expect("parses");
        assert_eq!(back, flat);
        assert_eq!(back.id(Own::Trial), "simurvan-trial");
        // Both at once: the boot variables could name either; refused.
        let both = format!(
            "{}\n/simurvan-trial\n    protocol: linux\n    path: boot():/vmlinuz-linux\n    cmdline: q\n",
            menu.render().replace(&format!("\n{BLOCK_END}"), "")
        );
        assert!(Config::parse(&both).is_err_and(|e| e.to_string().contains("both")));
        // The directory is Simurvan's: an entry of someone else's in it is
        // refused, never moved out as a child without its parent.
        let theirs = menu
            .render()
            .replace("//All drivers (fallback)", "//My kernel");
        assert!(
            Config::parse(&theirs)
                .is_err_and(|e| e.to_string().contains("inside `Advanced options`"))
        );
        // Expanded by hand (`+`) is still Simurvan's directory.
        let plus = menu
            .render()
            .replace("\n/Advanced options\n", "\n/+Advanced options\n");
        assert_eq!(Config::parse(&plus).ok(), Some(menu));
    }

    /// The migration E2E (`tests/e2e/migrate-live.sh`) reads Simurvan's
    /// entry from the config the installer wrote with a line of awk. Run
    /// that very line on the config `standard` renders, in the menu
    /// (ADR 0178) and in the flat form before it: it finds the current
    /// kernel's entry, its command line and its modules, in both.
    #[test]
    fn the_migration_e2e_reads_simurvans_entry_in_either_layout() {
        let script = include_str!("../../../tests/e2e/migrate-live.sh");
        let line = script
            .lines()
            .find(|l| l.starts_with("entry=$(awk "))
            .expect("migrate-live.sh reads the entry with awk");
        let menu = standard(&files(), "root=UUID=x rw").with_chains(vec![boot_manager()]);
        let flat = Config {
            layout: Layout::Flat,
            ..menu.clone()
        };
        let current = menu
            .entries
            .iter()
            .find(|e| e.own == Own::Current)
            .expect("the current entry");
        for config in [&menu, &flat] {
            let t = tempfile::tempdir().expect("temp dir");
            let conf = t.path().join("limine.conf");
            let text = config.render();
            assert!(std::fs::write(&conf, &text).is_ok());
            let out = std::process::Command::new("bash")
                .arg("-c")
                .arg(format!("{line}\nprintf '%s' \"$entry\""))
                .env("conf", &conf)
                .output()
                .expect("bash runs");
            let entry = String::from_utf8_lossy(&out.stdout);
            assert!(
                entry
                    .lines()
                    .any(|l| l == format!("    cmdline: {}", current.cmdline)),
                "{:?}: {entry:?}\n{text}",
                config.layout
            );
            assert!(
                entry.contains("    module_path: boot():/"),
                "{:?}: {entry:?}\n{text}",
                config.layout
            );
            assert!(
                !entry.contains(TRIAL_ARGS),
                "{:?}: {entry:?}",
                config.layout
            );
        }
    }

    /// ADR 0178's migration on a machine whose config is from before it:
    /// the flat config and its identifiers stay while an update or a trial
    /// names an entry, through the blessing; the boot check after it gives
    /// the menu, and the next update names the menu's identifiers.
    #[test]
    fn a_flat_config_gets_the_menu_only_once_nothing_names_an_entry() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n")
            .any_out("chattr -i", "")
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        let flat = Config {
            layout: Layout::Flat,
            ..read_config(&mm).expect("config")
        };
        assert!(std::fs::write(esp.join(CONFIG), flat.render()).is_ok());
        let layout = || read_config(&mm).map(|c| c.layout).ok();
        assert_eq!(layout(), Some(Layout::Flat));
        assert_eq!(arm(&mm).ok(), Some(true));
        let v = EfiVars::of(&mm);
        assert_eq!(
            v.get("LoaderEntryDefault").as_deref(),
            Some("simurvan-previous-a")
        );
        // What the update writes keeps the layout the default names.
        assert!(write_config(&mm, &read_config(&mm).expect("config")).is_ok());
        assert_eq!(layout(), Some(Layout::Flat));
        assert!(std::fs::write(esp.join("vmlinuz-linux"), "K2").is_ok());
        assert!(disarm(&mm).is_ok());
        assert_eq!(
            v.get("LoaderEntryOneShot").as_deref(),
            Some("simurvan-trial")
        );
        assert_eq!(settle_menu(&mm).ok(), Some(false), "a trial waits");
        assert_eq!(layout(), Some(Layout::Flat));
        // Limine booted the trial by its flat identifier; it came up.
        assert!(std::fs::remove_file(var(t.path(), "LoaderEntryOneShot")).is_ok());
        let selected: Vec<u8> = [6u8, 0, 0, 0]
            .into_iter()
            .chain(
                "simurvan-trial"
                    .encode_utf16()
                    .chain([0])
                    .flat_map(u16::to_le_bytes),
            )
            .collect();
        assert!(std::fs::write(var(t.path(), "LoaderEntrySelected"), selected).is_ok());
        let judged = judge_trial(&mm, Vec::new);
        assert!(
            matches!(judged, Ok(Check::Blessed)),
            "{judged:?} {:?}",
            mm.exec.seen()
        );
        // The removable path's config stays flat, by design.
        assert_eq!(known_good(t.path()).map(|c| c.layout), Some(Layout::Flat));
        assert_eq!(settle_menu(&mm).ok(), Some(true));
        assert_eq!(layout(), Some(Layout::Menu));
        assert_eq!(settle_menu(&mm).ok(), Some(false), "once");
        let text = std::fs::read_to_string(esp.join(CONFIG)).unwrap_or_default();
        assert!(
            text.contains("\n/Advanced options\n//Previous kernel (A)\n")
                || text.contains("\n//Previous kernel (A)\n"),
            "{text}"
        );
        // The next update names the menu's identifier, which the config has.
        assert_eq!(arm(&mm).ok(), Some(true));
        let d = v.get("LoaderEntryDefault").unwrap_or_default();
        assert_eq!(
            Own::from_id(&d),
            Some(Own::PreviousB),
            "slot A is known good"
        );
        assert_eq!(d, Own::PreviousB.menu_id());
        assert!(read_config(&mm).is_ok_and(|c| c.entry_by_id(&d).is_some()));
    }

    #[test]
    fn a_config_for_another_root_is_flat_and_a_one_shot_is_not_moved() {
        let t = tempfile::tempdir().expect("temp dir");
        let mm = limine_machine(t.path(), Script::default());
        assert_eq!(read_config(&mm).map(|c| c.layout).ok(), Some(Layout::Menu));
        // A rollback writes the restored root's: every Simurvan reads it.
        let restored = t.path().join("restored");
        assert!(std::fs::create_dir_all(&restored).is_ok());
        let c = read_config(&mm).expect("config");
        assert!(write_config_for(&mm, &c, &restored).is_ok());
        assert_eq!(read_config(&mm).map(|c| c.layout).ok(), Some(Layout::Flat));
        // A one-shot set for the flat config keeps it flat.
        let mm = m(t.path(), Script::default().any_out("chattr -i", ""));
        assert!(
            EfiVars::of(&mm)
                .set(&mm.exec, "LoaderEntryOneShot", "simurvan-trial")
                .is_ok()
        );
        assert!(write_config(&mm, &c).is_ok());
        assert_eq!(read_config(&mm).map(|c| c.layout).ok(), Some(Layout::Flat));
        // Another loader's value names none of Simurvan's entries.
        assert!(std::fs::remove_file(var(t.path(), "LoaderEntryOneShot")).is_ok());
        assert!(
            EfiVars::of(&mm)
                .set(&mm.exec, "LoaderEntryDefault", MICROSOFT_TITLE)
                .is_ok()
        );
        assert!(write_config(&mm, &c).is_ok());
        assert_eq!(read_config(&mm).map(|c| c.layout).ok(), Some(Layout::Menu));
    }

    #[test]
    fn a_trial_is_on_offer_by_either_identifier() {
        for id in [Own::Trial.flat(), Own::Trial.menu_id()] {
            let t = tempfile::tempdir().expect("temp dir");
            let mm = limine_machine(t.path(), Script::default());
            let utf16 = |v: &str, attrs: u8| -> Vec<u8> {
                [attrs, 0, 0, 0]
                    .into_iter()
                    .chain(v.encode_utf16().chain([0]).flat_map(u16::to_le_bytes))
                    .collect()
            };
            assert!(
                std::fs::write(var(t.path(), "LoaderInfo"), utf16("Limine 12.11.1", 6)).is_ok()
            );
            assert!(std::fs::write(var(t.path(), "LoaderEntries"), utf16(id, 6)).is_ok());
            assert_eq!(trial_on_offer(&mm).ok(), Some(Offer::Offered), "{id}");
        }
    }

    #[test]
    fn other_systems_have_the_names_people_know() {
        assert_eq!(system_title("thirdos"), "Thirdos");
        assert_eq!(system_title("GRUB"), "GRUB");
        assert_eq!(system_title("refind"), "rEFInd");
        assert_eq!(system_title("my_os"), "My os");
        assert_eq!(system_title("-x"), "Other system");
        assert_eq!(system_title("a#b"), "Other system");
        let mut chains = Vec::new();
        push_chain(&mut chains, boot_manager());
        let mut second = boot_manager();
        second.path = second.path.replace("0f6a", "1f6a");
        push_chain(&mut chains, second);
        let titles: Vec<&str> = chains.iter().map(|c| c.title.as_str()).collect();
        assert_eq!(
            titles,
            [MICROSOFT_TITLE.to_owned(), format!("{MICROSOFT_TITLE} (2)")]
        );
    }

    /// Audit L1: a new Limine waits at /EFI/simurvan until a boot through
    /// it; the removable copy keeps the previous binary until then. A new
    /// package of the same upstream version (12.11.1-1 to 12.11.1-2, a
    /// rebuild) reports the same `LoaderInfo` as the previous binary, so a
    /// boot through the untried copy cannot be told from one through the
    /// removable copy by `LoaderInfo`; this boot came through the removable
    /// copy (the old one) and must not promote the untried one over it.
    #[test]
    fn audit_l1_a_boot_through_the_old_copy_of_the_same_version_promotes_nothing() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        let (untried, old) = (
            limine_binary("12.11.1-2 (untried)", "12.11.1"),
            limine_binary("12.11.1-1", "12.11.1"),
        );
        for (p, b) in [
            ("usr/share/limine/BOOTX64.EFI", untried.as_slice()),
            ("boot/EFI/simurvan/BOOTX64.EFI", old.as_slice()),
            ("boot/EFI/BOOT/BOOTX64.EFI", old.as_slice()),
            (
                "var/lib/pacman/local/limine-12.11.1-2/desc",
                b"%NAME%\nlimine\n\n%VERSION%\n12.11.1-2\n",
            ),
        ] {
            let p = t.path().join(p);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(t.path())).is_ok());
            assert!(std::fs::write(p, b).is_ok());
        }
        assert_eq!(update_binary(&mm).ok(), Some(true));
        // The firmware started /EFI/BOOT (the old 12.11.1-1 binary), which
        // says what every 12.11.1 says, and no LoaderImageIdentifier.
        let mut b = vec![6u8, 0, 0, 0];
        b.extend(wide("Limine 12.11.1"));
        assert!(std::fs::write(var(t.path(), "LoaderInfo"), b).is_ok());
        let promoted = promote_binary(&mm);
        assert_eq!(
            std::fs::read(esp.join(limine_removable(Arch::X86_64))).unwrap_or_default(),
            old,
            "the fallback copy was replaced by a binary no boot went through (promote_binary: {promoted:?})"
        );
        assert!(esp.join(LIMINE_PENDING).exists());
    }

    /// Audit L1, review: a fallback copy that cannot be read is no proof
    /// that this boot skipped it. The removable copy stands in as a
    /// directory, which reading as a file fails on; the new binary keeps
    /// waiting and nothing is written over the fallback.
    #[test]
    fn audit_l1_a_fallback_that_cannot_be_read_proves_nothing() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .out(FIND, "/dev/vda1 vfat rw\n")
            .out(DF, "Avail\n900000000\n");
        let mm = limine_machine(t.path(), s);
        let esp = t.path().join("boot");
        let primary = esp.join(limine_primary(Arch::X86_64));
        let removable = esp.join(limine_removable(Arch::X86_64));
        assert!(std::fs::create_dir_all(primary.parent().unwrap_or(t.path())).is_ok());
        assert!(std::fs::write(&primary, limine_binary("12.11.3-1", "12.11.3")).is_ok());
        assert!(std::fs::create_dir_all(&removable).is_ok());
        assert!(std::fs::write(esp.join(LIMINE_PENDING), "pending").is_ok());
        let mut b = vec![6u8, 0, 0, 0];
        b.extend(wide("Limine 12.11.3"));
        assert!(std::fs::write(var(t.path(), "LoaderInfo"), b).is_ok());
        assert_eq!(promote_binary(&mm).ok(), Some(false));
        assert!(removable.is_dir(), "the unreadable fallback was replaced");
        assert!(esp.join(LIMINE_PENDING).exists());
    }
}
