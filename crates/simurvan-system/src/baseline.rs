//! Every machine is the same machine (ADR 0222): what a fresh install
//! gives every Simurvan machine of an architecture, the packages, the
//! units it enables and masks and the files it copies into `/etc`, defined
//! once and brought to machines installed before a line was added.
//!
//! The data is two files: `installer/packages/base.txt` (with the
//! installer's own base set, [`package_list`]) and
//! `system/usr/share/simurvan/baseline.conf`. The ISO's installer compiles
//! both in ([`BASE_TXT`], [`BASELINE_CONF`]), `installer/install.sh` reads
//! them from its checkout, and the simurvan package ships them
//! ([`SHIPPED_BASE_TXT`], [`SHIPPED_BASELINE`]), so the update that
//! upgrades simurvan reads the new lines right after its transaction and
//! its state facts ([`crate::state`]: `packages`, `units`, `configs`) apply
//! them inside the same snapshot pair.
//!
//! What a machine has had is written down ([`RECORD`]): a base package, a
//! unit or a file Simurvan placed or found in place once and the person
//! later removed, disabled, unmasked or edited is theirs, kept and named by
//! `simurvan state` and doctor, never put back on every update (ADR 0222
//! decision 3).

use crate::{Arch, Error, Exec, Machine, firmware, io_err};
use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

/// The base system, its kernel and the firmware that kernel loads: the
/// first packages installed besides `installer/packages/base.txt`
/// ([`base_packages`]).
pub const BASE_KERNEL: [&str; 5] = [
    "base",
    "linux",
    "linux-firmware",
    // Sound on most Intel laptops since 2019 (the SOF DSP): without it the
    // kernel logs a missing firmware and there is no audio device.
    "sof-firmware",
    // The kernel's Wi-Fi regulatory database: without it every boot logs
    // "failed to load regulatory.db" and Wi-Fi keeps the world's narrowest
    // channel rules.
    "wireless-regdb",
];

/// The rest of what is installed besides `installer/packages/base.txt`,
/// after [`BASE_KERNEL`] and the CPU's microcode ([`base_packages`]).
pub const BASE_TOOLS: [&str; 31] = [
    "btrfs-progs",
    "dosfstools",
    "cryptsetup",
    "plymouth",
    "limine",
    "efibootmgr",
    "networkmanager",
    "sudo",
    "zram-generator",
    "pipewire",
    // Real-time scheduling for PipeWire (no crackling under load).
    "rtkit",
    // The portals Hyprland's does not offer (file chooser, access). Here,
    // not in base.txt, until the aarch64 lock carries it (the next snapshot
    // move).
    "xdg-desktop-portal-gtk",
    "pipewire-alsa",
    "pipewire-pulse",
    "wireplumber",
    "openssh",
    // powerprofilesctl is Python and needs GObject; without it `simurvan
    // status` reads no power mode and the Battery panel hides Power mode
    // (ADR 0291). Here, not in base.txt, until the aarch64 lock carries it.
    "python-gobject",
    // The Wi-Fi panel's Share code (ADR 0197). Here, not in base.txt, until
    // the aarch64 lock carries it; the shell hides Share where it is missing.
    "qrencode",
    // Firmware versions and updates from the device makers (ADR 0221, ADR
    // 0068 decision 5). It pulls in passim (its peer cache), which the
    // install masks; nothing asks the LVFS until the person says yes
    // (fwupd-refresh.timer masked, the LVFS remote off). Here, not in
    // base.txt, until the aarch64 lock carries it (ADR 0224); the Firmware
    // panel says so where it is missing.
    "fwupd",
    // A theme's own film as its moving wallpaper (ADR 0355): QtMultimedia
    // and its FFmpeg backend (hardware decoding through VA-API where there
    // is one). Here, not in base.txt, until the aarch64 lock carries them;
    // without them the wallpaper shows the theme's still.
    "qt6-multimedia",
    "qt6-multimedia-ffmpeg",
    // A theme's WebP pictures in the wallpaper and the wallpaper changer
    // (ADR 0421): Qt reads PNG and JPEG itself, WebP through this plugin.
    // Here, not in base.txt, until the aarch64 lock carries it; without it
    // a WebP picture is not drawn (the lock screen still has it).
    "qt6-imageformats",
    // The terminal (ADR 0220): Tab completion for commands' options, and
    // which package has a program not installed (pkgfile; its list is
    // refreshed daily by pkgfile-update.timer). Here, not in base.txt,
    // until the aarch64 lock carries them (ADR 0224); the bashrc reads
    // each only where it is installed.
    "bash-completion",
    "pkgfile",
    // An external screen's brightness over DDC/CI (ADR 0314), asked on
    // that screen's own bus only. Here, not in base.txt, until the aarch64
    // lock carries it (ADR 0224); `simurvan monitors brightness` says so
    // where it is missing.
    "ddcutil",
    // Drives plugged in (ADR 0316): `simurvan drives watch` asks UDisks2
    // which drives may be mounted without asking and has it mount them
    // and unlock encrypted ones. Here, not in base.txt, until the aarch64
    // lock carries it (ADR 0224); with none the watcher waits.
    "udisks2",
    // The fingerprint reader (ADR 0325): the Fingerprint room sets a
    // finger with fprintd-enroll; libfprint drives the reader. Here, not in
    // base.txt, until the aarch64 lock carries it (ADR 0224); with no
    // reader the menu has no Fingerprint.
    "fprintd",
    // The menu's Emoji tab (ADR 0330): the emoji list, the words for them
    // in every language, and the typing of one into the window in front.
    // Here, not in base.txt, until the aarch64 lock carries them.
    "unicode-emoji",
    "unicode-cldr-annotations",
    "wtype",
    // The sign-in sheet (ADR 0331): a network's own sign-in page in a
    // private web view of its own process (qml6 with an off-the-record
    // profile), never the person's browser. Here, not in base.txt, until
    // the aarch64 lock carries it; without it the sheet says the page
    // could not open.
    "qt6-webengine",
];

/// Packages installed besides `installer/packages/base.txt` on a machine
/// of `arch`, in order: [`BASE_KERNEL`], the CPU's microcode for that
/// architecture ([`Arch::microcode`]: Intel's and AMD's on `x86_64`, none on
/// aarch64, whose CPUs take theirs from the firmware), then [`BASE_TOOLS`].
#[must_use]
pub fn base_packages(arch: Arch) -> Vec<&'static str> {
    BASE_KERNEL
        .iter()
        .chain(arch.microcode())
        .chain(BASE_TOOLS.iter())
        .copied()
        .collect()
}

/// The default apps and the programmer's and machine-learning tools every
/// install gets (ADR 0028 decisions 6, 9): the apps the keys open (Nautilus,
/// Neovim; foot and fuzzel are in base.txt; Chromium is on the medium for
/// `x86_64` since ADR 0233, [`APPS_X86_64`]), the build and
/// Python tool chain, everyday command-line tools and rootless containers
/// (Podman, with its Docker-compatible command). GPU compute (CUDA, `ROCm`)
/// is not here: the hardware report names it. Here, not in base.txt,
/// until the aarch64 lock carries them (the next snapshot move), as with
/// xdg-desktop-portal-gtk above.
pub const DEVELOPER: [&str; 15] = [
    "nautilus",
    "neovim",
    "xdg-utils",
    "git",
    "base-devel",
    "python",
    "python-pip",
    "uv",
    "ripgrep",
    "fd",
    "fzf",
    "jq",
    "btop",
    "podman",
    "podman-docker",
];

/// The essential apps an `x86_64` install has with no network (ADR 0233):
/// on the medium and installed with the system, never fetched at the first
/// boot. Everything else (languages, other browsers, Docker, office,
/// media) is a choice in the Simurvan menu's Install section. Not on
/// aarch64 until its copy carries them (ADR 0017).
pub const APPS_X86_64: [&str; 33] = [
    // The browser (simurvan-apps-online, ADR 0028 decision 6, finds it
    // installed and stands down).
    "chromium",
    // The editor's companions: Git in a window, the parser tool, and the
    // language servers, formatters and linters for what every machine
    // has (Lua, shell, JSON, YAML, TOML, Markdown, and Python, which the
    // programmer's defaults install), so Neovim needs no network.
    "lazygit",
    "tree-sitter-cli",
    "lua-language-server",
    "bash-language-server",
    "vscode-json-languageserver",
    "yaml-language-server",
    "marksman",
    "taplo-cli",
    "stylua",
    "prettier",
    "shfmt",
    "shellcheck",
    "pyright",
    "ruff",
    // Python's debugger for Neovim's debugger UI (ADR 0235); the other
    // languages' debuggers come with them from the Install section.
    "python-debugpy",
    // The terminal's everyday tools.
    "bat",
    "eza",
    "zoxide",
    "fastfetch",
    "tldr",
    "man-db",
    "unzip",
    // Everyday apps: video, pictures, PDF, a calculator, screenshots with
    // notes, screen recording, disks.
    "mpv",
    "imv",
    "papers",
    "gnome-calculator",
    "satty",
    "wf-recorder",
    // A colour from the screen, the Shelf's Pick a colour (ADR 0341).
    "hyprpicker",
    "gnome-disk-utility",
    // The terminal's font with its icons.
    "ttf-jetbrains-mono-nerd",
    // The GTK 3 apps in the theme's colours (ADR 0237): the GTK 3 theme
    // `simurvan theme apply` writes is drawn over its adw-gtk3 (about
    // 2 MiB).
    "adw-gtk-theme",
];

/// [`base_packages`] for `arch`, [`DEVELOPER`], [`APPS_X86_64`] on `x86_64`
/// and the package names of a `base.txt` (comments and blank lines
/// dropped, each name once): what
/// pacstrap installs, what the ISO's system image is built from
/// (`simurvan-installer --packages`), and what `simurvan update` holds
/// every machine of `arch` to (ADR 0222).
#[must_use]
pub fn package_list(arch: Arch, base_txt: &str) -> Vec<String> {
    let mut out: Vec<String> = base_packages(arch).into_iter().map(str::to_owned).collect();
    let apps: &[&str] = if arch == Arch::X86_64 {
        &APPS_X86_64
    } else {
        &[]
    };
    for &p in DEVELOPER.iter().chain(apps) {
        if !out.iter().any(|x| x == p) {
            out.push(p.to_owned());
        }
    }
    for l in base_txt.lines() {
        let l = l.split('#').next().unwrap_or("").trim();
        if !l.is_empty() && !out.iter().any(|x| x == l) {
            out.push(l.to_owned());
        }
    }
    out
}

/// `installer/packages/base.txt` as this program was built with it.
pub const BASE_TXT: &str = include_str!("../../../installer/packages/base.txt");
/// `system/usr/share/simurvan/baseline.conf` as this program was built
/// with it: what the ISO's installer applies.
pub const BASELINE_CONF: &str = include_str!("../../../system/usr/share/simurvan/baseline.conf");
/// Where the simurvan package ships `base.txt` (packaging/stage.sh).
pub const SHIPPED_BASE_TXT: &str = "/usr/share/simurvan/packages/base.txt";
/// Where the simurvan package ships `baseline.conf`.
pub const SHIPPED_BASELINE: &str = "/usr/share/simurvan/baseline.conf";
/// What this machine has had of the base set (ADR 0222 decision 3). In the
/// root, not in the update's directory: an update that is undone did not
/// bring what it recorded.
pub const RECORD: &str = "/var/lib/simurvan/baseline.json";

/// One line of `baseline.conf`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Line {
    Enable(String),
    Mask(String),
    /// Masked until the firmware consent is yes (ADR 0221).
    MaskUntilConsent(String),
    Config {
        mode: u32,
        source: String,
        target: String,
    },
}

fn valid_unit(u: &str) -> bool {
    !u.is_empty()
        && u.chars()
            .all(|c| c.is_ascii_alphanumeric() || "@._-".contains(c))
        && [".service", ".timer", ".socket", ".path"]
            .iter()
            .any(|s| u.ends_with(s))
}

fn valid_path(p: &str, under: &str) -> bool {
    p.starts_with(under)
        && p.len() > under.len()
        && !p.split('/').any(|s| s == "..")
        && p.chars()
            .all(|c| c.is_ascii_alphanumeric() || "/._-".contains(c))
}

/// The lines of a `baseline.conf`.
///
/// # Errors
///
/// Names the first line that is not one of the four kinds, a unit that is
/// not a plain unit name, a mode that is not octal, or a file outside
/// `/usr/share/simurvan/` (source) or `/etc/` (target): a damaged file
/// changes nothing.
pub fn parse(text: &str) -> Result<Vec<Line>, String> {
    let mut out = Vec::new();
    for (n, raw) in text.lines().enumerate() {
        let l = raw.split('#').next().unwrap_or("").trim();
        if l.is_empty() {
            continue;
        }
        let w: Vec<&str> = l.split_whitespace().collect();
        let bad = || format!("baseline line {}: {raw}", n + 1);
        let line = match w.as_slice() {
            ["enable", u] if valid_unit(u) => Line::Enable((*u).to_owned()),
            ["mask", u] if valid_unit(u) => Line::Mask((*u).to_owned()),
            ["mask-until-consent", u] if valid_unit(u) => Line::MaskUntilConsent((*u).to_owned()),
            ["config", mode, source, target]
                if valid_path(source, "/usr/share/simurvan/") && valid_path(target, "/etc/") =>
            {
                let mode = u32::from_str_radix(mode, 8)
                    .ok()
                    .filter(|m| *m <= 0o777)
                    .ok_or_else(bad)?;
                Line::Config {
                    mode,
                    source: (*source).to_owned(),
                    target: (*target).to_owned(),
                }
            }
            _ => return Err(bad()),
        };
        out.push(line);
    }
    Ok(out)
}

/// The compiled-in lines ([`BASELINE_CONF`]), for the installer; the
/// tests hold the file to [`parse`].
#[must_use]
pub fn compiled() -> Vec<Line> {
    parse(BASELINE_CONF).unwrap_or_default()
}

/// Units to enable, in the file's order.
#[must_use]
pub fn enabled(lines: &[Line]) -> Vec<&str> {
    lines
        .iter()
        .filter_map(|l| match l {
            Line::Enable(u) => Some(u.as_str()),
            _ => None,
        })
        .collect()
}

/// Units to mask, in the file's order; a [`Line::MaskUntilConsent`] only
/// when `consent` is not yes.
#[must_use]
pub fn masked(lines: &[Line], consent: bool) -> Vec<&str> {
    lines
        .iter()
        .filter_map(|l| match l {
            Line::Mask(u) => Some(u.as_str()),
            Line::MaskUntilConsent(u) if !consent => Some(u.as_str()),
            _ => None,
        })
        .collect()
}

/// Files to copy: `(mode, source, target)`, in the file's order.
#[must_use]
pub fn configs(lines: &[Line]) -> Vec<(u32, &str, &str)> {
    lines
        .iter()
        .filter_map(|l| match l {
            Line::Config {
                mode,
                source,
                target,
            } => Some((*mode, source.as_str(), target.as_str())),
            _ => None,
        })
        .collect()
}

// ---- What the machine has

/// The base set this machine is held to: the shipped `base.txt` with the
/// installer's own base set, and the shipped `baseline.conf`. `None`
/// without the shipped files (not a Simurvan machine, or a simurvan
/// package from before ADR 0222): nothing to hold, nothing is changed.
#[derive(Debug, Clone)]
pub struct Shipped {
    pub packages: Vec<String>,
    pub lines: Vec<Line>,
}

/// The shipped base set ([`Shipped`]). A `baseline.conf` that does not
/// parse gives no lines (its packages still count).
#[must_use]
pub fn shipped<E: Exec>(m: &Machine<E>) -> Option<Shipped> {
    let base = std::fs::read_to_string(m.path(SHIPPED_BASE_TXT)).ok()?;
    let lines = std::fs::read_to_string(m.path(SHIPPED_BASELINE))
        .ok()
        .and_then(|t| parse(&t).ok())
        .unwrap_or_default();
    Some(Shipped {
        packages: package_list(m.arch, &base),
        lines,
    })
}

/// Every name pacman's local database under `root` holds, with what each
/// package provides (`%PROVIDES%`, without a version): a base package
/// replaced by one that provides it is not missing.
#[must_use]
pub fn installed(root: &Path) -> BTreeSet<String> {
    let Ok(dirs) = std::fs::read_dir(root.join("var/lib/pacman/local")) else {
        return BTreeSet::new();
    };
    let mut out = BTreeSet::new();
    for d in dirs.flatten() {
        let Ok(desc) = std::fs::read_to_string(d.path().join("desc")) else {
            continue;
        };
        let mut section = "";
        for l in desc.lines().map(str::trim) {
            if l.starts_with('%') && l.ends_with('%') {
                section = l;
                continue;
            }
            if l.is_empty() {
                continue;
            }
            match section {
                "%NAME%" => {
                    out.insert(l.to_owned());
                }
                "%PROVIDES%" => {
                    let name = l.split(['=', '<', '>']).next().unwrap_or(l);
                    out.insert(name.to_owned());
                }
                _ => {}
            }
        }
    }
    out
}

/// The md5 pacman recorded for `target` (`%BACKUP%` of the package that
/// owns it): the package's own copy, unedited, has it.
fn package_md5(root: &Path, target: &str) -> Option<String> {
    let rel = target.trim_start_matches('/');
    let dirs = std::fs::read_dir(root.join("var/lib/pacman/local")).ok()?;
    for d in dirs.flatten() {
        let Ok(desc) = std::fs::read_to_string(d.path().join("desc")) else {
            continue;
        };
        let mut inside = false;
        for l in desc.lines() {
            if l.starts_with('%') {
                inside = l == "%BACKUP%";
            } else if inside
                && let Some((path, sum)) = l.split_once('\t')
                && path == rel
            {
                return Some(sum.trim().to_owned());
            }
        }
    }
    None
}

/// The record of what this machine has had ([`RECORD`]).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Record {
    pub packages: BTreeSet<String>,
    pub enabled: BTreeSet<String>,
    pub masked: BTreeSet<String>,
    /// Each file Simurvan placed, with the md5 of what it wrote: a copy
    /// still holding it is Simurvan's (an older one), not the person's.
    pub configs: BTreeMap<String, String>,
    /// The base packages Simurvan installed itself (the installer, the
    /// `packages` fact, an update's transaction): only these leave a
    /// machine when they leave the base set (ADR 0223). A package found
    /// installed is in [`Record::packages`], never here.
    pub placed: BTreeSet<String>,
    /// Packages Simurvan marked as a dependency after they left the base
    /// set (`pacman -D --asdeps`) and kept because another package needs
    /// them: they leave with the last one. Marked explicit again by the
    /// person, they are theirs.
    pub demoted: BTreeSet<String>,
    /// The base packages an update's own transaction is about to install
    /// ([`intend`]): moved to [`Record::placed`] by [`remember`] when
    /// they are there.
    pub placing: BTreeSet<String>,
    /// The hash of the base set this machine last settled on
    /// ([`shipped_hash`]): the same again, nothing new has left it and
    /// nothing is asked of pacman about leaving packages.
    pub shipped: String,
}

impl Record {
    /// The record as JSON.
    #[must_use]
    pub fn to_json(&self) -> String {
        format!(
            "{}\n",
            serde_json::json!({
                "version": 1,
                "packages": self.packages,
                "enabled": self.enabled,
                "masked": self.masked,
                "configs": self.configs,
                "placed": self.placed,
                "demoted": self.demoted,
                "placing": self.placing,
                "shipped": self.shipped,
            })
        )
    }

    /// A record from its JSON; `None` for anything else.
    #[must_use]
    pub fn from_json(text: &str) -> Option<Self> {
        let v: serde_json::Value = serde_json::from_str(text).ok()?;
        if v.get("version")?.as_u64()? != 1 {
            return None;
        }
        let set = |k: &str| -> BTreeSet<String> {
            v.get(k)
                .and_then(serde_json::Value::as_array)
                .map(|a| {
                    a.iter()
                        .filter_map(|x| x.as_str().map(str::to_owned))
                        .collect()
                })
                .unwrap_or_default()
        };
        let configs = v
            .get("configs")
            .and_then(serde_json::Value::as_object)
            .map(|o| {
                o.iter()
                    .filter_map(|(k, x)| x.as_str().map(|s| (k.clone(), s.to_owned())))
                    .collect()
            })
            .unwrap_or_default();
        Some(Self {
            packages: set("packages"),
            enabled: set("enabled"),
            masked: set("masked"),
            configs,
            placed: set("placed"),
            demoted: set("demoted"),
            placing: set("placing"),
            shipped: v
                .get("shipped")
                .and_then(serde_json::Value::as_str)
                .unwrap_or_default()
                .to_owned(),
        })
    }
}

/// The record under `root`; empty when there is none (a machine from
/// before ADR 0222: everything it lacks is brought once).
#[must_use]
pub fn read_record(root: &Path) -> Record {
    std::fs::read_to_string(root.join(RECORD.trim_start_matches('/')))
        .ok()
        .and_then(|t| Record::from_json(&t))
        .unwrap_or_default()
}

/// Where a unit's `systemctl enable` links are, from its `[Install]`
/// section, relative to `root`.
fn links(root: &Path, unit: &str) -> Vec<String> {
    crate::hardware_rows::install_links(root, unit)
}

/// Enabled: every link `systemctl enable` makes is there and names this
/// unit. A unit with nothing to enable counts as enabled.
#[must_use]
pub fn unit_enabled(root: &Path, unit: &str) -> bool {
    links(root, unit).iter().all(|l| link_is(root, l, unit))
}

fn link_is(root: &Path, link: &str, unit: &str) -> bool {
    std::fs::read_link(root.join(link))
        .ok()
        .and_then(|t| t.file_name().map(|n| n.to_string_lossy() == unit))
        .unwrap_or(false)
}

/// An alias of `unit` held by another unit (`display-manager.service` of
/// another login manager): enabling `unit` would fail, and the other one
/// is the admin's choice.
fn alias_taken(root: &Path, unit: &str) -> Option<String> {
    links(root, unit).into_iter().find(|l| {
        !l.contains(".wants/")
            && !l.contains(".requires/")
            && std::fs::symlink_metadata(root.join(l)).is_ok()
            && !link_is(root, l, unit)
    })
}

/// Masked: `/etc/systemd/system/<unit>` is a link to `/dev/null`.
#[must_use]
pub fn unit_masked(root: &Path, unit: &str) -> bool {
    crate::hardware_rows::unit_masked(root, unit)
}

/// The firmware consent is yes (ADR 0221).
fn consent_yes(root: &Path) -> bool {
    firmware::read_consent(root) == firmware::Consent::Yes
}

/// What Simurvan writes to `target` from `source`'s text, given the
/// consent: the LVFS remote's `Enabled=` follows it (ADR 0221).
fn wanted_text(target: &str, source: &str, consent: bool) -> String {
    if target == firmware::LVFS_CONF {
        firmware::set_remote_enabled(source, consent)
    } else {
        source.to_owned()
    }
}

/// Whether `current` is Simurvan's text for `target`: the shipped text,
/// for the LVFS remote with either `Enabled=`.
fn is_ours(target: &str, current: &str, source: &str) -> bool {
    if target == firmware::LVFS_CONF {
        current == source
            || firmware::set_remote_enabled(current, false)
                == firmware::set_remote_enabled(source, false)
    } else {
        current == source
    }
}

// ---- The three facts

/// The base packages a fresh install has and this machine lacks, minus
/// those it had and lost on purpose ([`Record::packages`]). Not asked of
/// the repositories: [`offered`] filters these.
#[must_use]
pub fn missing_packages<E: Exec>(m: &Machine<E>) -> (Vec<String>, Vec<String>) {
    let Some(s) = shipped(m) else {
        return (Vec::new(), Vec::new());
    };
    let have = installed(&m.root);
    let rec = read_record(&m.root);
    s.packages
        .into_iter()
        .filter(|p| !have.contains(p))
        .partition(|p| !rec.packages.contains(p))
}

/// Of `names`, those the synced repositories offer (`pacman -Slq`), and
/// those they do not. When pacman cannot say, all are taken as offered:
/// pacman then names what it cannot find.
pub fn offered<E: Exec>(m: &Machine<E>, names: Vec<String>) -> (Vec<String>, Vec<String>) {
    if names.is_empty() {
        return (names, Vec::new());
    }
    match m.exec.output("pacman", &["-Slq"]) {
        Ok(list) => {
            let have: BTreeSet<&str> = list.lines().map(str::trim).collect();
            names.into_iter().partition(|n| have.contains(n.as_str()))
        }
        Err(_) => (names, Vec::new()),
    }
}

/// One package of pacman's local database, as [`local_db`] reads it.
#[derive(Debug, Clone, Default)]
pub struct Local {
    /// Installed explicitly (no `%REASON%` 1).
    pub explicit: bool,
    /// What it depends on, without versions.
    pub depends: Vec<String>,
    /// What it provides, without versions.
    pub provides: Vec<String>,
}

fn bare(dep: &str) -> &str {
    dep.split(['=', '<', '>', ':']).next().unwrap_or(dep).trim()
}

/// Every package in pacman's local database under `root`, by name: read
/// from the files, never by asking pacman (ADR 0223 decision 4).
#[must_use]
pub fn local_db(root: &Path) -> BTreeMap<String, Local> {
    let Ok(dirs) = std::fs::read_dir(root.join("var/lib/pacman/local")) else {
        return BTreeMap::new();
    };
    let mut out = BTreeMap::new();
    for d in dirs.flatten() {
        let Ok(desc) = std::fs::read_to_string(d.path().join("desc")) else {
            continue;
        };
        let mut section = "";
        let mut name = None;
        let mut pkg = Local {
            explicit: true,
            ..Local::default()
        };
        for l in desc.lines().map(str::trim) {
            if l.starts_with('%') && l.ends_with('%') {
                section = l;
                continue;
            }
            if l.is_empty() {
                continue;
            }
            match section {
                "%NAME%" => name = Some(l.to_owned()),
                "%REASON%" => pkg.explicit = l != "1",
                "%DEPENDS%" => pkg.depends.push(bare(l).to_owned()),
                "%PROVIDES%" => pkg.provides.push(bare(l).to_owned()),
                _ => {}
            }
        }
        if let Some(n) = name {
            out.insert(n, pkg);
        }
    }
    out
}

/// One `baseline.conf` line, written as the file has it.
fn line_text(l: &Line) -> String {
    match l {
        Line::Enable(u) => format!("enable {u}"),
        Line::Mask(u) => format!("mask {u}"),
        Line::MaskUntilConsent(u) => format!("mask-until-consent {u}"),
        Line::Config {
            mode,
            source,
            target,
        } => format!("config {mode:04o} {source} {target}"),
    }
}

/// The hash of a base set: its packages (in any order) and its lines.
/// [`Record::shipped`] holds the last one a machine settled on.
#[must_use]
pub fn shipped_hash(packages: &[String], lines: &[Line]) -> String {
    let mut p: Vec<&str> = packages.iter().map(String::as_str).collect();
    p.sort_unstable();
    p.dedup();
    let mut text = p.join("\n");
    text.push_str("\n--\n");
    for l in lines {
        text.push_str(&line_text(l));
        text.push('\n');
    }
    md5_hex(text.as_bytes())
}

/// What leaves this machine because it left the base set (ADR 0223).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Leaving {
    /// Removed (`pacman -Rsu`): Simurvan installed it, it left the base
    /// set, and nothing that stays needs it.
    pub remove: Vec<String>,
    /// Marked as a dependency first (`pacman -D --asdeps`): Simurvan's,
    /// explicit only because Simurvan installed it.
    pub demote: Vec<String>,
    /// Kept, each with why: needed by a package that stays, installed
    /// again by the person, or never installed by Simurvan.
    pub kept: Vec<String>,
}

/// The packages that leave this machine, given the shipped set `s` and the
/// record. The same base set the machine last settled on, with nothing
/// waiting as a dependency, reads nothing at all.
fn leaving(root: &Path, s: &Shipped, rec: &Record, have: &BTreeSet<String>) -> Leaving {
    let mut out = Leaving::default();
    let base: BTreeSet<&str> = s.packages.iter().map(String::as_str).collect();
    // Found installed, never installed by Simurvan: the person's, kept.
    for p in &rec.packages {
        if !base.contains(p.as_str())
            && !rec.placed.contains(p)
            && !rec.demoted.contains(p)
            && have.contains(p)
        {
            out.kept.push(format!("{p} not installed by Simurvan"));
        }
    }
    let settled = rec.shipped == shipped_hash(&s.packages, &s.lines);
    let candidates: BTreeSet<&String> = if settled {
        rec.demoted.iter().collect()
    } else {
        rec.placed.iter().chain(&rec.demoted).collect()
    };
    let candidates: BTreeSet<&String> = candidates
        .into_iter()
        .filter(|p| !base.contains(p.as_str()) && have.contains(p.as_str()))
        .collect();
    if candidates.is_empty() {
        return out;
    }
    let db = local_db(root);
    let mut going: BTreeSet<&str> = BTreeSet::new();
    for p in &candidates {
        let Some(pkg) = db.get(p.as_str()) else {
            continue;
        };
        if rec.demoted.contains(*p) && pkg.explicit {
            out.kept
                .push(format!("{p} installed again on this machine, stays"));
            continue;
        }
        going.insert(p.as_str());
    }
    // What stays and needs one of them keeps it, until nothing changes.
    let needs = |p: &str, going: &BTreeSet<&str>| -> Option<String> {
        let pkg = db.get(p)?;
        let names: Vec<&str> = std::iter::once(p)
            .chain(pkg.provides.iter().map(String::as_str))
            .collect();
        db.iter()
            .filter(|(q, _)| !going.contains(q.as_str()))
            .find(|(_, other)| {
                other.depends.iter().any(|d| {
                    names.contains(&d.as_str())
                        // Another package that stays provides it too.
                        && !db.iter().any(|(r, x)| {
                            r.as_str() != p
                                && !going.contains(r.as_str())
                                && (r == d || x.provides.iter().any(|v| v == d))
                        })
                })
            })
            .map(|(q, _)| q.clone())
    };
    let mut needed: BTreeMap<String, String> = BTreeMap::new();
    loop {
        let stay: Vec<(&str, String)> = going
            .iter()
            .filter_map(|p| needs(p, &going).map(|q| (*p, q)))
            .collect();
        if stay.is_empty() {
            break;
        }
        for (p, q) in stay {
            going.remove(p);
            needed.insert(p.to_owned(), q);
        }
    }
    for p in &candidates {
        let Some(pkg) = db.get(p.as_str()) else {
            continue;
        };
        let adopted = rec.demoted.contains(*p) && pkg.explicit;
        if adopted {
            continue;
        }
        if pkg.explicit {
            out.demote.push((*p).clone());
        }
        if going.contains(p.as_str()) {
            out.remove.push((*p).clone());
        } else if let Some(q) = needed.get(p.as_str()) {
            out.kept.push(format!(
                "{p} still needed by {q}: a dependency now, it leaves with it"
            ));
        }
    }
    out
}

/// What `pacman -Si` says each named package conflicts with and replaces,
/// without versions.
fn conflicts(info: &str) -> BTreeMap<String, Vec<String>> {
    let mut out: BTreeMap<String, Vec<String>> = BTreeMap::new();
    let mut name = String::new();
    let mut key = String::new();
    for l in info.lines() {
        let (k, v) = if l.starts_with(char::is_whitespace) {
            (key.clone(), l.trim())
        } else if let Some((k, v)) = l.split_once(':') {
            k.trim().clone_into(&mut key);
            (key.clone(), v.trim())
        } else {
            continue;
        };
        match k.as_str() {
            "Name" => v.clone_into(&mut name),
            "Conflicts With" | "Replaces" if v != "None" && !name.is_empty() => {
                out.entry(name.clone())
                    .or_default()
                    .extend(v.split_whitespace().map(|w| bare(w).to_owned()));
            }
            _ => {}
        }
    }
    out
}

/// The base packages: what an update adds, what leaves, and why others
/// are as they are.
#[derive(Debug, Clone, Default)]
pub struct Plan {
    /// Missing, not removed on purpose, offered: installed with the
    /// update's transaction or by the `packages` fact.
    pub add: Vec<String>,
    /// Of the missing, those that take the place of a leaving package
    /// (they conflict with it or replace it): installed by the `packages`
    /// fact in one transaction that removes the old one, so neither is
    /// ever missing (`--ask=4` says yes to that conflict alone).
    pub replace: Vec<String>,
    /// Removed on this machine on purpose, not put back.
    pub removed: Vec<String>,
    /// Not in this machine's repositories.
    pub absent: Vec<String>,
    pub leaving: Leaving,
}

/// The [`Plan`] for this machine: one `pacman -Slq` when a base package is
/// missing, one `pacman -Si` when one is missing and another leaves under
/// a new base set, nothing otherwise.
pub fn plan<E: Exec>(m: &Machine<E>) -> Plan {
    let Some(s) = shipped(m) else {
        return Plan::default();
    };
    let have = installed(&m.root);
    let rec = read_record(&m.root);
    let (add, removed): (Vec<String>, Vec<String>) = s
        .packages
        .iter()
        .filter(|p| !have.contains(*p))
        .cloned()
        .partition(|p| !rec.packages.contains(p));
    let (mut add, absent) = offered(m, add);
    let leaving = leaving(&m.root, &s, &rec, &have);
    let mut replace = Vec::new();
    if !add.is_empty()
        && !leaving.remove.is_empty()
        && rec.shipped != shipped_hash(&s.packages, &s.lines)
    {
        let mut args = vec!["-Si", "--"];
        args.extend(add.iter().map(String::as_str));
        if let Ok(info) = m.exec.output("pacman", &args) {
            let db = local_db(&m.root);
            let old_names = |p: &str| -> Vec<String> {
                let mut v = vec![p.to_owned()];
                v.extend(db.get(p).map(|x| x.provides.clone()).unwrap_or_default());
                v
            };
            let leave: BTreeSet<String> =
                leaving.remove.iter().flat_map(|p| old_names(p)).collect();
            for (new, against) in conflicts(&info) {
                let hits_old = against.iter().any(|c| leave.contains(c));
                // Every installed package it conflicts with leaves: never
                // one of the person's.
                let only_old = against.iter().all(|c| {
                    leave.contains(c)
                        || db
                            .iter()
                            .all(|(n, x)| n != c && !x.provides.iter().any(|v| v == c))
                });
                if hits_old && only_old && add.contains(&new) {
                    replace.push(new);
                }
            }
            add.retain(|p| !replace.contains(p));
        }
    }
    Plan {
        add,
        replace,
        removed,
        absent,
        leaving,
    }
}

/// The base packages an update installs in its own transaction: missing,
/// not removed on purpose, offered by the repositories, and not taking the
/// place of a leaving one ([`Plan::replace`], the `packages` fact's).
pub fn packages_to_add<E: Exec>(m: &Machine<E>) -> Vec<String> {
    plan(m).add
}

/// What a dry run lists of the base packages: `NAME (new)` for each one
/// added, `NAME (dropped)` for each one that leaves (ADR 0223).
pub fn dry_run_lines<E: Exec>(m: &Machine<E>, new: &str, dropped: &str) -> Vec<String> {
    let p = plan(m);
    let mut out: Vec<String> = p
        .replace
        .iter()
        .chain(&p.add)
        .map(|n| format!("{n} {new}"))
        .collect();
    out.extend(p.leaving.remove.iter().map(|n| format!("{n} {dropped}")));
    out
}

/// Where the base packages stand, for the `packages` fact.
pub(crate) fn packages_status<E: Exec>(m: &Machine<E>) -> crate::state::Status {
    use crate::state::Status;
    let p = plan(m);
    let mut kept = Vec::new();
    if !p.removed.is_empty() {
        kept.push(format!(
            "removed on this machine, not put back: {}",
            p.removed.join(" ")
        ));
    }
    if !p.absent.is_empty() {
        kept.push(format!(
            "not in this machine's repositories: {}",
            p.absent.join(" ")
        ));
    }
    if !p.leaving.kept.is_empty() {
        kept.push(format!(
            "left the base set, kept: {}",
            p.leaving.kept.join("; ")
        ));
    }
    let mut why = Vec::new();
    let add: Vec<&str> = p.replace.iter().chain(&p.add).map(String::as_str).collect();
    if !add.is_empty() {
        why.push(format!("a fresh install has {}", add.join(" ")));
    }
    if !p.leaving.remove.is_empty() {
        why.push(format!(
            "leaves, no longer part of every Simurvan system: {}",
            p.leaving.remove.join(" ")
        ));
    }
    let demote_only: Vec<&str> = p
        .leaving
        .demote
        .iter()
        .filter(|d| !p.leaving.remove.contains(d))
        .map(String::as_str)
        .collect();
    if !demote_only.is_empty() {
        why.push(format!(
            "left the base set, becomes a dependency: {}",
            demote_only.join(" ")
        ));
    }
    if !why.is_empty() {
        let mut why = why.join("; ");
        if !kept.is_empty() {
            why = format!("{why}; {}", kept.join("; "));
        }
        return Status::Differs(why);
    }
    if kept.is_empty() {
        Status::Holds
    } else {
        Status::Kept(format!("differs from a fresh install: {}", kept.join("; ")))
    }
}

fn pacman_live<E: Exec>(m: &Machine<E>, args: &[&str], what: String) -> Result<(), Error> {
    let mut all = vec!["SNAP_PAC_SKIP=y", "pacman"];
    all.extend_from_slice(args);
    match m.exec.live("env", &all)? {
        0 => Ok(()),
        code => Err(Error::Failed {
            program: "pacman".into(),
            code: Some(code),
            stderr: what,
        }),
    }
}

/// Bring the base packages to the shipped set, in the update's snapshot
/// pair (snap-pac skipped, as for the update's own transaction): the
/// leaving ones Simurvan installed marked as dependencies, each new one
/// that takes a leaving one's place installed in one transaction with it
/// leaving, the other missing ones installed, then the leaving ones that
/// nothing which stays needs removed (`pacman -Rsu`: never a package
/// installed explicitly, never a cascade). Each step is written down in
/// the record as it is done.
///
/// # Errors
///
/// pacman failed; [`crate::state::converge`] tells whether it changed
/// anything first (then the whole update is undone).
pub(crate) fn add_packages<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let p = plan(m);
    if !p.leaving.demote.is_empty() {
        let mut args = vec!["-D", "--asdeps", "--"];
        args.extend(p.leaving.demote.iter().map(String::as_str));
        m.exec.output("pacman", &args)?;
        note(m, |r| r.demoted.extend(p.leaving.demote.iter().cloned()))?;
    }
    for (list, extra, what) in [
        (&p.replace, &["--ask=4"][..], "could not put in place"),
        (&p.add, &[][..], "could not install"),
    ] {
        if list.is_empty() {
            continue;
        }
        let mut args = vec!["-S", "--needed", "--noconfirm"];
        args.extend_from_slice(extra);
        args.push("--");
        args.extend(list.iter().map(String::as_str));
        pacman_live(m, &args, format!("{what} {}", list.join(" ")))?;
        note(m, |r| r.placed.extend(list.iter().cloned()))?;
    }
    let have = local_db(&m.root);
    let remove: Vec<&str> = p
        .leaving
        .remove
        .iter()
        .filter(|n| have.contains_key(n.as_str()))
        .map(String::as_str)
        .collect();
    if !remove.is_empty() {
        let mut args = vec!["-Rsu", "--noconfirm", "--"];
        args.extend(remove.iter().copied());
        pacman_live(m, &args, format!("could not remove {}", remove.join(" ")))?;
    }
    Ok(())
}

/// Change the record now (a step of [`add_packages`] that pacman did).
fn note<E: Exec>(m: &Machine<E>, f: impl FnOnce(&mut Record)) -> Result<(), Error> {
    let mut rec = read_record(&m.root);
    f(&mut rec);
    write_record(m, &rec)
}

fn write_record<E: Exec>(m: &Machine<E>, rec: &Record) -> Result<(), Error> {
    let path = m.path(RECORD);
    if let Some(d) = path.parent() {
        std::fs::create_dir_all(d).map_err(io_err(d))?;
    }
    crate::write_atomic(&path, rec.to_json().as_bytes())
}

/// The base packages an update's own transaction is about to install
/// (ADR 0223): written down, so [`remember`] counts those that arrived as
/// Simurvan's. Each whole upgrade writes it again, emptied when it adds
/// nothing.
///
/// # Errors
///
/// The record cannot be written.
pub fn intend<E: Exec>(m: &Machine<E>, base: &[String]) -> Result<(), Error> {
    let rec = read_record(&m.root);
    let want: BTreeSet<String> = base.iter().cloned().collect();
    if rec.placing == want {
        return Ok(());
    }
    note(m, |r| r.placing = want)
}

/// The units to enable and to mask that are not, and why others are kept.
struct Units {
    enable: Vec<String>,
    mask: Vec<String>,
    /// Enabled by Simurvan, no longer in `baseline.conf`, still as it
    /// left them (ADR 0223).
    disable: Vec<String>,
    /// Masked by Simurvan, no longer in `baseline.conf`, still masked.
    unmask: Vec<String>,
    kept: Vec<String>,
}

fn units<E: Exec>(m: &Machine<E>) -> Option<Units> {
    let s = shipped(m)?;
    let root = &m.root;
    let rec = read_record(root);
    let consent = consent_yes(root);
    let mut u = Units {
        enable: Vec::new(),
        mask: Vec::new(),
        disable: Vec::new(),
        unmask: Vec::new(),
        kept: Vec::new(),
    };
    // What Simurvan enabled or masked and the lines no longer name
    // (ADR 0223): undone where it still is as Simurvan left it.
    let want_enabled = enabled(&s.lines);
    let want_masked = masked(&s.lines, false);
    for name in rec
        .enabled
        .iter()
        .filter(|n| !want_enabled.contains(&n.as_str()))
    {
        if unit_masked(root, name) {
            u.kept.push(format!(
                "{name} left the base set; masked on this machine, kept"
            ));
        } else if crate::hardware_rows::unit_exists(root, name)
            && !links(root, name).is_empty()
            && unit_enabled(root, name)
        {
            u.disable.push(name.clone());
        }
    }
    for name in rec
        .masked
        .iter()
        .filter(|n| !want_masked.contains(&n.as_str()))
    {
        if unit_masked(root, name) {
            u.unmask.push(name.clone());
        }
    }
    for name in enabled(&s.lines) {
        if unit_masked(root, name) {
            u.kept.push(format!("{name} masked on this machine"));
        } else if !crate::hardware_rows::unit_exists(root, name) {
            u.kept.push(format!("{name} not installed"));
        } else if unit_enabled(root, name) {
            // Holds.
        } else if rec.enabled.contains(name) {
            u.kept.push(format!("{name} disabled on this machine"));
        } else if let Some(other) = alias_taken(root, name) {
            u.kept.push(format!(
                "{name} not enabled: /{other} is another unit's on this machine"
            ));
        } else {
            u.enable.push(name.to_owned());
        }
    }
    for name in masked(&s.lines, consent) {
        let own = root.join("etc/systemd/system").join(name);
        if unit_masked(root, name) {
            // Holds.
        } else if rec.masked.contains(name) {
            u.kept.push(format!("{name} unmasked on this machine"));
        } else if std::fs::symlink_metadata(&own).is_ok() {
            u.kept
                .push(format!("/etc/systemd/system/{name} is the admin's"));
        } else {
            u.mask.push(name.to_owned());
        }
    }
    if consent {
        for l in &s.lines {
            if let Line::MaskUntilConsent(name) = l
                && unit_masked(root, name)
            {
                u.kept.push(format!(
                    "{name} masked although firmware updates are on (pkexec simurvan firmware consent on unmasks it)"
                ));
            }
        }
    }
    Some(u)
}

pub(crate) fn units_status<E: Exec>(m: &Machine<E>) -> crate::state::Status {
    use crate::state::Status;
    let Some(u) = units(m) else {
        return Status::Holds;
    };
    let mut why = Vec::new();
    if !u.enable.is_empty() {
        why.push(format!("not enabled: {}", u.enable.join(" ")));
    }
    if !u.mask.is_empty() {
        why.push(format!("not masked: {}", u.mask.join(" ")));
    }
    if !u.disable.is_empty() {
        why.push(format!(
            "left the base set, still enabled: {}",
            u.disable.join(" ")
        ));
    }
    if !u.unmask.is_empty() {
        why.push(format!(
            "left the base set, still masked: {}",
            u.unmask.join(" ")
        ));
    }
    if !why.is_empty() {
        if !u.kept.is_empty() {
            why.push(format!("kept: {}", u.kept.join("; ")));
        }
        return Status::Differs(why.join("; "));
    }
    if u.kept.is_empty() {
        Status::Holds
    } else {
        Status::Kept(format!(
            "differs from a fresh install: {}",
            u.kept.join("; ")
        ))
    }
}

pub(crate) fn apply_units<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let Some(u) = units(m) else {
        return Ok(());
    };
    if !u.enable.is_empty() {
        let mut args = vec!["enable", "--quiet"];
        args.extend(u.enable.iter().map(String::as_str));
        m.exec.output("systemctl", &args)?;
    }
    if !u.mask.is_empty() {
        let mut args = vec!["mask", "--quiet"];
        args.extend(u.mask.iter().map(String::as_str));
        m.exec.output("systemctl", &args)?;
    }
    if !u.disable.is_empty() {
        let mut args = vec!["disable", "--quiet"];
        args.extend(u.disable.iter().map(String::as_str));
        m.exec.output("systemctl", &args)?;
    }
    if !u.unmask.is_empty() {
        let mut args = vec!["unmask", "--quiet"];
        args.extend(u.unmask.iter().map(String::as_str));
        m.exec.output("systemctl", &args)?;
    }
    Ok(())
}

/// The files a failed `units` fact puts back: each link it may make.
pub(crate) fn unit_paths<E: Exec>(m: &Machine<E>) -> Vec<String> {
    let Some(u) = units(m) else {
        return Vec::new();
    };
    let mut out: Vec<String> = u
        .enable
        .iter()
        .flat_map(|n| links(&m.root, n))
        .map(|l| format!("/{l}"))
        .collect();
    out.extend(
        u.mask
            .iter()
            .chain(&u.unmask)
            .map(|n| format!("/etc/systemd/system/{n}")),
    );
    out.extend(
        u.disable
            .iter()
            .flat_map(|n| links(&m.root, n))
            .map(|l| format!("/{l}")),
    );
    out
}

/// A file to write: its target, mode and text, and why.
struct Write {
    target: String,
    mode: u32,
    text: String,
    why: String,
}

/// The files Simurvan placed that the lines no longer name and that
/// still hold what it wrote: removed (ADR 0223). Those edited since are
/// kept and named.
fn dropped_configs(root: &Path, lines: &[Line], rec: &Record) -> (Vec<String>, Vec<String>) {
    let want: Vec<&str> = configs(lines).into_iter().map(|(_, _, t)| t).collect();
    let mut delete = Vec::new();
    let mut kept = Vec::new();
    for (target, sum) in &rec.configs {
        if want.contains(&target.as_str()) {
            continue;
        }
        let Ok(cur) = std::fs::read(root.join(target.trim_start_matches('/'))) else {
            continue;
        };
        if &md5_hex(&cur) == sum {
            delete.push(target.clone());
        } else {
            kept.push(format!(
                "{target} left the base set; edited on this machine, kept"
            ));
        }
    }
    (delete, kept)
}

/// What the configs fact would do: the files to write, the files to
/// remove, those kept (each with why), and those it could not read, which
/// are left alone and make the fact unchecked: fwupd's settings are 0640,
/// root's alone, and a person's `simurvan doctor` cannot see them.
type ConfigsPlan = (Vec<Write>, Vec<String>, Vec<String>, Vec<String>);

fn configs_plan<E: Exec>(m: &Machine<E>) -> Option<ConfigsPlan> {
    let s = shipped(m)?;
    let root = &m.root;
    let rec = read_record(root);
    let consent = consent_yes(root);
    let mut writes = Vec::new();
    let mut kept = Vec::new();
    let mut unread = Vec::new();
    for (mode, source, target) in configs(&s.lines) {
        let Ok(src) = std::fs::read_to_string(m.path(source)) else {
            kept.push(format!("{source} is not installed"));
            continue;
        };
        let want = wanted_text(target, &src, consent);
        let w = |text: String, why: String| Write {
            target: target.to_owned(),
            mode,
            text,
            why,
        };
        let cur = match std::fs::read_to_string(m.path(target)) {
            Ok(cur) => cur,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                writes.push(w(want, format!("{target} is missing")));
                continue;
            }
            Err(e) if e.kind() == std::io::ErrorKind::PermissionDenied => {
                unread.push(format!("only root can read {target}"));
                continue;
            }
            // Not text, or unreadable otherwise: never written over.
            Err(e) => {
                kept.push(format!("{target} cannot be read ({e})"));
                continue;
            }
        };
        let lvfs = target == firmware::LVFS_CONF;
        if cur == want
            || (lvfs && is_ours(target, &cur, &src) && firmware::remote_enabled(&cur) == consent)
        {
            continue;
        }
        let sum = md5_hex(cur.as_bytes());
        if lvfs && is_ours(target, &cur, &src) {
            writes.push(w(
                want,
                format!("{target}: the LVFS remote does not follow the firmware answer"),
            ));
        } else if rec.configs.get(target) == Some(&sum) {
            writes.push(w(want, format!("{target} is an older Simurvan copy")));
        } else if package_md5(root, target).as_deref() == Some(sum.as_str()) {
            writes.push(w(
                want,
                format!("{target} is the package's own, not Simurvan's"),
            ));
        } else if lvfs && !consent && firmware::remote_enabled(&cur) {
            // The person's edit is kept, but the remote follows the answer
            // (ADR 0221): nothing asks the LVFS without a yes.
            writes.push(w(
                firmware::set_remote_enabled(&cur, false),
                format!("{target}: the LVFS remote is on without a yes"),
            ));
            kept.push(format!("{target} edited on this machine"));
        } else {
            kept.push(format!("{target} edited on this machine"));
        }
    }
    let (delete, gone_kept) = dropped_configs(root, &s.lines, &rec);
    kept.extend(gone_kept);
    Some((writes, delete, kept, unread))
}

pub(crate) fn configs_status<E: Exec>(m: &Machine<E>) -> crate::state::Status {
    use crate::state::Status;
    let Some((writes, delete, kept, unread)) = configs_plan(m) else {
        return Status::Holds;
    };
    if !writes.is_empty() || !delete.is_empty() {
        let mut why: Vec<String> = writes.into_iter().map(|w| w.why).collect();
        if !delete.is_empty() {
            why.push(format!(
                "left the base set, still as Simurvan placed it: {}",
                delete.join(" ")
            ));
        }
        if !kept.is_empty() {
            why.push(format!("kept: {}", kept.join("; ")));
        }
        if !unread.is_empty() {
            why.push(format!("not checked: {}", unread.join("; ")));
        }
        return Status::Differs(why.join("; "));
    }
    if !unread.is_empty() {
        return Status::Unchecked(unread.join("; "));
    }
    if kept.is_empty() {
        Status::Holds
    } else {
        Status::Kept(format!("differs from a fresh install: {}", kept.join("; ")))
    }
}

pub(crate) fn apply_configs<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    use std::os::unix::fs::PermissionsExt as _;
    let Some((writes, delete, _, _)) = configs_plan(m) else {
        return Ok(());
    };
    for target in delete {
        let p = m.path(&target);
        std::fs::remove_file(&p).map_err(io_err(&p))?;
    }
    for w in writes {
        let p = m.path(&w.target);
        if let Some(d) = p.parent() {
            std::fs::create_dir_all(d).map_err(io_err(d))?;
        }
        crate::write_atomic(&p, w.text.as_bytes())?;
        std::fs::set_permissions(&p, std::fs::Permissions::from_mode(w.mode))
            .map_err(io_err(&p))?;
    }
    Ok(())
}

/// The files a failed `configs` fact puts back.
pub(crate) fn config_paths<E: Exec>(m: &Machine<E>) -> Vec<String> {
    shipped(m).map_or_else(Vec::new, |s| {
        let mut out: Vec<String> = configs(&s.lines)
            .into_iter()
            .map(|(_, _, t)| t.to_owned())
            .collect();
        out.extend(dropped_configs(&m.root, &s.lines, &read_record(&m.root)).0);
        out
    })
}

/// What the machine under `root` has of `packages` and `lines` now, added
/// to `rec`: each base package installed, each unit enabled or masked as
/// the lines want, each file holding Simurvan's text (with its md5).
#[must_use]
pub fn observe(root: &Path, packages: &[String], lines: &[Line], mut rec: Record) -> Record {
    let have = installed(root);
    rec.packages
        .extend(packages.iter().filter(|p| have.contains(*p)).cloned());
    let consent = consent_yes(root);
    for u in enabled(lines) {
        if !unit_masked(root, u)
            && crate::hardware_rows::unit_exists(root, u)
            && unit_enabled(root, u)
        {
            rec.enabled.insert(u.to_owned());
        }
    }
    for u in masked(lines, false) {
        if unit_masked(root, u) {
            rec.masked.insert(u.to_owned());
        } else if consent && lines.contains(&Line::MaskUntilConsent(u.to_owned())) {
            // Unmasked by the consent: not the person's undoing.
            rec.masked.remove(u);
        }
    }
    for (_, source, target) in configs(lines) {
        let (Ok(src), Ok(cur)) = (
            std::fs::read_to_string(root.join(source.trim_start_matches('/'))),
            std::fs::read_to_string(root.join(target.trim_start_matches('/'))),
        ) else {
            continue;
        };
        if is_ours(target, &cur, &src) {
            rec.configs
                .insert(target.to_owned(), md5_hex(cur.as_bytes()));
        }
    }
    rec
}

/// What left the machine, taken out of the record (ADR 0223): a package
/// Simurvan installed that is gone (removed by the person while in the
/// base set, which stays theirs, or left with it), one marked explicit
/// again by the person after Simurvan made it a dependency, the base
/// packages an update's transaction brought ([`intend`]), and units and
/// files the lines no longer name that are no longer as Simurvan left them.
#[must_use]
pub fn prune(root: &Path, packages: &[String], lines: &[Line], mut rec: Record) -> Record {
    let names = || local_db(root);
    let base: BTreeSet<&str> = packages.iter().map(String::as_str).collect();
    if !rec.placed.is_empty() || !rec.demoted.is_empty() || !rec.placing.is_empty() {
        let db = names();
        let placing = std::mem::take(&mut rec.placing);
        rec.placed
            .extend(placing.into_iter().filter(|p| db.contains_key(p)));
        let gone: Vec<String> = rec
            .placed
            .iter()
            .chain(&rec.demoted)
            .filter(|p| !db.contains_key(p.as_str()))
            .cloned()
            .collect();
        for p in gone {
            rec.placed.remove(&p);
            rec.demoted.remove(&p);
            if !base.contains(p.as_str()) {
                // Left with the base set: should it come back, it is
                // brought again.
                rec.packages.remove(&p);
            }
        }
        let adopted: Vec<String> = rec
            .demoted
            .iter()
            .filter(|p| db.get(p.as_str()).is_some_and(|x| x.explicit))
            .cloned()
            .collect();
        for p in adopted {
            rec.placed.remove(&p);
            rec.demoted.remove(&p);
        }
    }
    let want_enabled = enabled(lines);
    rec.enabled.retain(|u| {
        want_enabled.contains(&u.as_str()) || unit_masked(root, u) || {
            crate::hardware_rows::unit_exists(root, u)
                && !links(root, u).is_empty()
                && unit_enabled(root, u)
        }
    });
    let want_masked = masked(lines, false);
    rec.masked
        .retain(|u| want_masked.contains(&u.as_str()) || unit_masked(root, u));
    let want: Vec<&str> = configs(lines).into_iter().map(|(_, _, t)| t).collect();
    rec.configs
        .retain(|t, _| want.contains(&t.as_str()) || root.join(t.trim_start_matches('/')).exists());
    rec
}

/// Write down what the machine has now ([`observe`] and [`prune`] with
/// the shipped set), when that changes the record. `settled`: the
/// `packages` fact holds or is kept, so the base set it was judged
/// against is the one the machine is on ([`Record::shipped`]).
///
/// # Errors
///
/// The record cannot be written.
pub fn remember<E: Exec>(m: &Machine<E>, settled: bool) -> Result<(), Error> {
    let Some(s) = shipped(m) else {
        return Ok(());
    };
    let before = read_record(&m.root);
    let mut after = observe(&m.root, &s.packages, &s.lines, before.clone());
    after = prune(&m.root, &s.packages, &s.lines, after);
    if settled {
        after.shipped = shipped_hash(&s.packages, &s.lines);
    }
    if after == before && m.path(RECORD).exists() {
        return Ok(());
    }
    write_record(m, &after)
}

/// The record a fresh install leaves on the system under `root`: what it
/// has of `packages` and of the compiled-in lines, every base package
/// installed counted as Simurvan's ([`Record::placed`]), settled on this
/// base set.
#[must_use]
pub fn install_record(root: &Path, packages: &[String]) -> String {
    let lines = compiled();
    let mut rec = observe(root, packages, &lines, Record::default());
    rec.placed = rec.packages.clone();
    rec.shipped = shipped_hash(packages, &lines);
    rec.to_json()
}

/// MD5 (RFC 1321) of `data`, in hex: what pacman records for a package's
/// backup files. Used to tell a file's untouched package copy, and an
/// older Simurvan copy, from the person's edit; never for security.
#[must_use]
#[expect(
    clippy::many_single_char_names,
    reason = "RFC 1321's own names: a b c d, f g, k s w"
)]
pub fn md5_hex(data: &[u8]) -> String {
    const S: [u32; 64] = [
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 5, 9, 14, 20, 5, 9, 14, 20, 5,
        9, 14, 20, 5, 9, 14, 20, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 6, 10,
        15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
    ];
    let k: Vec<u32> = (0..64u32)
        .map(|i| {
            let v = (f64::from(i + 1).sin().abs() * 4_294_967_296.0).floor();
            #[expect(
                clippy::cast_possible_truncation,
                clippy::cast_sign_loss,
                reason = "RFC 1321's table: floor(abs(sin(i + 1)) * 2^32), below 2^32"
            )]
            let v = v as u32;
            v
        })
        .collect();
    let mut msg = data.to_vec();
    let bits = (data.len() as u64).wrapping_mul(8);
    msg.push(0x80);
    while msg.len() % 64 != 56 {
        msg.push(0);
    }
    msg.extend_from_slice(&bits.to_le_bytes());
    let (mut a0, mut b0, mut c0, mut d0) = (
        0x6745_2301_u32,
        0xefcd_ab89_u32,
        0x98ba_dcfe_u32,
        0x1032_5476_u32,
    );
    for chunk in msg.chunks(64) {
        let w: Vec<u32> = chunk
            .chunks(4)
            .map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
            .collect();
        let (mut a, mut b, mut c, mut d) = (a0, b0, c0, d0);
        for i in 0..64 {
            let (f, g) = match i / 16 {
                0 => ((b & c) | (!b & d), i),
                1 => ((d & b) | (!d & c), (5 * i + 1) % 16),
                2 => (b ^ c ^ d, (3 * i + 5) % 16),
                _ => (c ^ (b | !d), (7 * i) % 16),
            };
            let f = f.wrapping_add(a).wrapping_add(k[i]).wrapping_add(w[g]);
            a = d;
            d = c;
            c = b;
            b = b.wrapping_add(f.rotate_left(S[i]));
        }
        a0 = a0.wrapping_add(a);
        b0 = b0.wrapping_add(b);
        c0 = c0.wrapping_add(c);
        d0 = d0.wrapping_add(d);
    }
    [a0, b0, c0, d0].iter().flat_map(|x| x.to_le_bytes()).fold(
        String::with_capacity(32),
        |mut out, b| {
            use std::fmt::Write as _;
            let _ = write!(out, "{b:02x}");
            out
        },
    )
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::fake::{Reply, Script};
    use crate::state::{self, Scope, Status};
    use std::os::unix::fs::PermissionsExt as _;
    use std::path::{Path, PathBuf};

    const LINES: &str = "\
enable pkgfile-update.timer
mask-until-consent fwupd-refresh.timer
mask passim.service
config 0640 /usr/share/simurvan/fwupd/fwupd.conf /etc/fwupd/fwupd.conf
config 0644 /usr/share/simurvan/fwupd/lvfs.conf /etc/fwupd/remotes.d/lvfs.conf
";
    const FWUPD: &str = "[fwupd]\nP2pPolicy=nothing\n";
    const LVFS: &str = "[fwupd Remote]\nEnabled=false\nTitle=LVFS\n";
    const PACMAN_S: &str = "env SNAP_PAC_SKIP=y pacman -S --needed --noconfirm -- fzf";

    fn put(root: &Path, abs: &str, text: &str) {
        let p = root.join(abs.trim_start_matches('/'));
        std::fs::create_dir_all(p.parent().expect("parent")).expect("dir");
        std::fs::write(p, text).expect("write");
    }

    fn install(root: &Path, name: &str) {
        put(
            root,
            &format!("/var/lib/pacman/local/{name}-1-1/desc"),
            &format!("%NAME%\n{name}\n\n%VERSION%\n1-1\n"),
        );
    }

    fn uninstall(root: &Path, name: &str) {
        std::fs::remove_dir_all(root.join(format!("var/lib/pacman/local/{name}-1-1"))).expect("rm");
    }

    fn base() -> String {
        "fzf\nfwupd\n".to_owned()
    }

    /// A machine with the shipped lists, every base package but `fzf`
    /// installed, the timer's unit file, fwupd's shipped files, and no
    /// record: one installed before ADR 0222 that lacks a package added
    /// since.
    fn old_machine() -> tempfile::TempDir {
        let t = tempfile::tempdir().expect("tmp");
        let r = t.path();
        put(r, SHIPPED_BASE_TXT, &base());
        put(r, SHIPPED_BASELINE, LINES);
        for p in package_list(Arch::X86_64, &base()) {
            if p != "fzf" {
                install(r, &p);
            }
        }
        put(
            r,
            "/usr/lib/systemd/system/pkgfile-update.timer",
            "[Timer]\nOnCalendar=daily\n[Install]\nWantedBy=timers.target\n",
        );
        put(r, "/usr/share/simurvan/fwupd/fwupd.conf", FWUPD);
        put(r, "/usr/share/simurvan/fwupd/lvfs.conf", LVFS);
        t
    }

    fn machine(r: &Path, s: Script) -> Machine<Script> {
        Machine {
            root: r.to_owned(),
            exec: s,
            arch: Arch::X86_64,
        }
    }

    fn link(root: &Path, at: &str, to: &str) {
        let p = root.join(at.trim_start_matches('/'));
        std::fs::create_dir_all(p.parent().expect("parent")).expect("dir");
        let _ = std::fs::remove_file(&p);
        std::os::unix::fs::symlink(to, p).expect("link");
    }

    const WANTS: &str = "/etc/systemd/system/timers.target.wants/pkgfile-update.timer";

    /// What `systemctl enable` and `mask` and `pacman -S fzf` do.
    fn enable_effect(r: &Path) -> impl Fn() + 'static {
        let r: PathBuf = r.to_owned();
        move || link(&r, WANTS, "/usr/lib/systemd/system/pkgfile-update.timer")
    }
    fn mask_effect(r: &Path, units: &'static [&'static str]) -> impl Fn() + 'static {
        let r: PathBuf = r.to_owned();
        move || {
            for u in units {
                link(&r, &format!("/etc/systemd/system/{u}"), "/dev/null");
            }
        }
    }
    fn install_effect(r: &Path, name: &'static str) -> impl Fn() + 'static {
        let r: PathBuf = r.to_owned();
        move || install(&r, name)
    }

    fn status(m: &Machine<Script>, name: &str) -> Option<Status> {
        state::check(m)
            .into_iter()
            .find(|f| f.name == name)
            .map(|f| f.status)
    }

    /// The whole convergence of an old machine: the missing base package
    /// installed, the timer enabled, the firmware units masked, fwupd's
    /// files in place; then everything recorded.
    fn converge_old(r: &Path) -> Machine<Script> {
        let s = Script::default()
            // check: what the repositories offer, for the missing package
            .out("pacman -Slq", "fzf\nlinux\n")
            // the packages fact
            .out("pacman -Slq", "fzf\nlinux\n")
            .effect(PACMAN_S, install_effect(r, "fzf"), Reply::Code(0))
            .effect(
                "systemctl enable --quiet pkgfile-update.timer",
                enable_effect(r),
                Reply::Code(0),
            )
            .effect(
                "systemctl mask --quiet fwupd-refresh.timer passim.service",
                mask_effect(r, &["fwupd-refresh.timer", "passim.service"]),
                Reply::Code(0),
            );
        let m = machine(r, s);
        let done = state::converge_in(&m, Scope::Synced).expect("converge");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(done.skipped.is_empty(), "{done:?}");
        let names: Vec<&str> = done
            .changed
            .iter()
            .filter_map(|c| c.split(':').next())
            .collect();
        assert_eq!(names, ["packages", "units", "configs"], "{done:?}");
        m
    }

    #[test]
    fn an_old_machine_gets_what_a_fresh_install_has() {
        let t = old_machine();
        let r = t.path();
        let m = machine(r, Script::default().out("pacman -Slq", "fzf\n"));
        assert_eq!(
            status(&m, "packages"),
            Some(Status::Differs("a fresh install has fzf".into()))
        );
        assert!(
            matches!(status(&m, "units"), Some(Status::Differs(w)) if w.contains("not enabled: pkgfile-update.timer") && w.contains("not masked: fwupd-refresh.timer passim.service"))
        );
        assert!(
            matches!(status(&m, "configs"), Some(Status::Differs(w)) if w.contains("/etc/fwupd/fwupd.conf is missing"))
        );

        let m = converge_old(r);
        assert!(installed(r).contains("fzf"));
        assert!(unit_enabled(r, "pkgfile-update.timer"));
        assert!(unit_masked(r, "passim.service") && unit_masked(r, "fwupd-refresh.timer"));
        assert_eq!(
            std::fs::read_to_string(r.join("etc/fwupd/fwupd.conf"))
                .ok()
                .as_deref(),
            Some(FWUPD)
        );
        let mode = std::fs::metadata(r.join("etc/fwupd/fwupd.conf"))
            .map(|md| md.permissions().mode() & 0o777);
        assert_eq!(mode.ok(), Some(0o640));
        let rec = read_record(r);
        assert!(rec.packages.contains("fzf") && rec.packages.contains("linux"));
        assert!(rec.enabled.contains("pkgfile-update.timer"));
        assert!(rec.masked.contains("passim.service"));
        assert_eq!(
            rec.configs.get(firmware::FWUPD_CONF),
            Some(&md5_hex(FWUPD.as_bytes()))
        );
        for f in ["packages", "units", "configs"] {
            assert_eq!(status(&m, f), Some(Status::Holds), "{f}");
        }
    }

    /// fwupd's settings are root's alone (0640, as fwupd installs them and
    /// the installer places them): a person's `simurvan doctor` cannot
    /// read them. That is unchecked, never "missing" (which said a fresh
    /// install was not up to date), and nothing is planned over a file
    /// that could not be read.
    #[test]
    fn a_config_only_root_can_read_is_unchecked_not_missing() {
        let t = old_machine();
        let r = t.path();
        let _ = converge_old(r);
        let conf = r.join("etc/fwupd/fwupd.conf");
        assert!(std::fs::set_permissions(&conf, std::fs::Permissions::from_mode(0o000)).is_ok());
        let readable = std::fs::read(&conf).is_ok();
        let m = machine(r, Script::default());
        let got = status(&m, "configs");
        let planned = configs_plan(&m).map(|(w, _, _, _)| w.len());
        assert!(std::fs::set_permissions(&conf, std::fs::Permissions::from_mode(0o640)).is_ok());
        if readable {
            return; // run as root: the mode stops nothing
        }
        assert!(
            matches!(got, Some(Status::Unchecked(ref w)) if w.contains("only root can read /etc/fwupd/fwupd.conf")),
            "{got:?}"
        );
        assert_eq!(planned, Some(0));
    }

    /// A unit whose package the `packages` fact installs in this same
    /// update is enabled in it too, not one update later.
    #[test]
    fn a_unit_of_a_package_installed_now_is_enabled_now() {
        let t = old_machine();
        let r = t.path();
        std::fs::remove_file(r.join("usr/lib/systemd/system/pkgfile-update.timer")).expect("rm");
        let unit_too = {
            let r = r.to_owned();
            move || {
                install(&r, "fzf");
                put(
                    &r,
                    "/usr/lib/systemd/system/pkgfile-update.timer",
                    "[Timer]\n[Install]\nWantedBy=timers.target\n",
                );
            }
        };
        let s = Script::default()
            .out("pacman -Slq", "fzf\n")
            .out("pacman -Slq", "fzf\n")
            .effect(PACMAN_S, unit_too, Reply::Code(0))
            .effect(
                "systemctl enable --quiet pkgfile-update.timer",
                enable_effect(r),
                Reply::Code(0),
            )
            .effect(
                "systemctl mask --quiet fwupd-refresh.timer passim.service",
                mask_effect(r, &["fwupd-refresh.timer", "passim.service"]),
                Reply::Code(0),
            );
        let m = machine(r, s);
        state::converge_in(&m, Scope::Synced).expect("converge");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(unit_enabled(r, "pkgfile-update.timer"));
    }

    #[test]
    fn a_second_run_changes_nothing() {
        let t = old_machine();
        let r = t.path();
        converge_old(r);
        let record = std::fs::read(r.join(RECORD.trim_start_matches('/'))).expect("record");
        let m = machine(r, Script::default());
        assert_eq!(
            state::converge_in(&m, Scope::Synced).ok(),
            Some(state::Converged::default())
        );
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        assert_eq!(
            std::fs::read(r.join(RECORD.trim_start_matches('/'))).ok(),
            Some(record)
        );
    }

    #[test]
    fn what_the_person_removed_on_purpose_is_kept_and_said() {
        let t = old_machine();
        let r = t.path();
        converge_old(r);
        uninstall(r, "fzf");
        std::fs::remove_file(r.join(WANTS.trim_start_matches('/'))).expect("disable");
        std::fs::remove_file(r.join("etc/systemd/system/passim.service")).expect("unmask");
        let m = machine(r, Script::default());
        assert_eq!(
            status(&m, "packages"),
            Some(Status::Kept(
                "differs from a fresh install: removed on this machine, not put back: fzf".into()
            ))
        );
        assert!(
            matches!(status(&m, "units"), Some(Status::Kept(w)) if w.contains("pkgfile-update.timer disabled on this machine") && w.contains("passim.service unmasked on this machine"))
        );
        assert_eq!(
            state::converge_in(&m, Scope::Synced).ok(),
            Some(state::Converged::default())
        );
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        assert!(!installed(r).contains("fzf"));
    }

    #[test]
    fn the_firmware_consent_is_never_undone() {
        let t = old_machine();
        let r = t.path();
        put(
            r,
            firmware::CONSENT_FILE,
            &firmware::consent_file_text(true),
        );
        install(r, "fzf");
        let s = Script::default()
            .effect(
                "systemctl enable --quiet pkgfile-update.timer",
                enable_effect(r),
                Reply::Code(0),
            )
            .effect(
                "systemctl mask --quiet passim.service",
                mask_effect(r, &["passim.service"]),
                Reply::Code(0),
            );
        let m = machine(r, s);
        state::converge_in(&m, Scope::Synced).expect("converge");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(!unit_masked(r, "fwupd-refresh.timer"));
        let lvfs = std::fs::read_to_string(r.join("etc/fwupd/remotes.d/lvfs.conf")).expect("lvfs");
        assert!(firmware::remote_enabled(&lvfs), "{lvfs}");
        assert_eq!(status(&m, "units"), Some(Status::Holds));
        assert_eq!(status(&m, "configs"), Some(Status::Holds));
        // Turned off again (`consent off` masks the timer and the remote):
        // the record does not count the timer as the person's unmasking.
        assert!(!read_record(r).masked.contains("fwupd-refresh.timer"));
    }

    #[test]
    fn without_consent_the_remote_follows_the_answer_even_when_edited() {
        let t = old_machine();
        let r = t.path();
        install(r, "fzf");
        put(
            r,
            firmware::LVFS_CONF,
            "[fwupd Remote]\nEnabled=true\nTitle=mine\n",
        );
        let m = machine(r, Script::default());
        assert!(
            matches!(status(&m, "configs"), Some(Status::Differs(w)) if w.contains("on without a yes"))
        );
        baseline_apply_configs(&m);
        let lvfs = std::fs::read_to_string(r.join("etc/fwupd/remotes.d/lvfs.conf")).expect("lvfs");
        assert!(
            !firmware::remote_enabled(&lvfs) && lvfs.contains("Title=mine"),
            "{lvfs}"
        );
    }

    fn baseline_apply_configs(m: &Machine<Script>) {
        apply_configs(m).expect("configs");
    }

    #[test]
    fn an_edited_file_is_kept_and_the_packages_own_is_replaced() {
        let t = old_machine();
        let r = t.path();
        install(r, "fzf");
        put(r, firmware::FWUPD_CONF, "[fwupd]\nP2pPolicy=metadata\n");
        let m = machine(r, Script::default());
        assert!(
            matches!(status(&m, "configs"), Some(Status::Differs(w)) if w.contains("kept: /etc/fwupd/fwupd.conf edited on this machine"))
        );
        apply_configs(&m).expect("configs");
        assert_eq!(
            std::fs::read_to_string(r.join("etc/fwupd/fwupd.conf"))
                .ok()
                .as_deref(),
            Some("[fwupd]\nP2pPolicy=metadata\n")
        );
        // The same text as fwupd's own unedited copy (pacman's %BACKUP%):
        // Simurvan's replaces it, as on a fresh install.
        let stock = "[fwupd]\n# the package's\n";
        put(r, firmware::FWUPD_CONF, stock);
        put(
            r,
            "/var/lib/pacman/local/fwupd-1-1/desc",
            &format!(
                "%NAME%\nfwupd\n\n%BACKUP%\netc/fwupd/fwupd.conf\t{}\n",
                md5_hex(stock.as_bytes())
            ),
        );
        assert!(
            matches!(status(&m, "configs"), Some(Status::Differs(w)) if w.contains("the package's own"))
        );
        apply_configs(&m).expect("configs");
        assert_eq!(
            std::fs::read_to_string(r.join("etc/fwupd/fwupd.conf"))
                .ok()
                .as_deref(),
            Some(FWUPD)
        );
    }

    #[test]
    fn a_failed_install_that_changed_nothing_is_skipped() {
        let t = old_machine();
        let r = t.path();
        let s = Script::default()
            .out("pacman -Slq", "fzf\n")
            .out("pacman -Slq", "fzf\n")
            .code(PACMAN_S, 1)
            .effect(
                "systemctl enable --quiet pkgfile-update.timer",
                enable_effect(r),
                Reply::Code(0),
            )
            .effect(
                "systemctl mask --quiet fwupd-refresh.timer passim.service",
                mask_effect(r, &["fwupd-refresh.timer", "passim.service"]),
                Reply::Code(0),
            )
            // after: fzf still missing
            .out("pacman -Slq", "fzf\n");
        let m = machine(r, s);
        let done = state::converge_in(&m, Scope::Synced).expect("converge");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(
            done.skipped.iter().any(|s| s.starts_with("packages:")),
            "{done:?}"
        );
        assert!(
            crate::pending::read(&m)
                .iter()
                .any(|p| p.fact == "packages")
        );
        // Not recorded: the next update tries again.
        assert!(!read_record(r).packages.contains("fzf"));
    }

    #[test]
    fn a_failed_install_that_changed_the_system_fails_the_update() {
        let t = old_machine();
        let r = t.path();
        let m = machine(
            r,
            Script::default()
                .out("pacman -Slq", "fzf\n")
                .out("pacman -Slq", "fzf\n")
                .effect(PACMAN_S, install_effect(r, "fzf-half"), Reply::Code(1)),
        );
        let done = state::converge_in(&m, Scope::Synced);
        assert!(
            matches!(&done, Err(Error::Invalid(w)) if w.contains("pacman had already changed the system")),
            "{done:?}"
        );
    }

    #[test]
    fn a_package_the_repositories_lack_is_said_not_tried() {
        let t = old_machine();
        let r = t.path();
        let m = machine(r, Script::default().out("pacman -Slq", "linux\n"));
        assert_eq!(
            status(&m, "packages"),
            Some(Status::Kept(
                "differs from a fresh install: not in this machine's repositories: fzf".into()
            ))
        );
    }

    #[test]
    fn state_only_installs_no_package() {
        let t = old_machine();
        let r = t.path();
        let s = Script::default()
            .effect(
                "systemctl enable --quiet pkgfile-update.timer",
                enable_effect(r),
                Reply::Code(0),
            )
            .effect(
                "systemctl mask --quiet fwupd-refresh.timer passim.service",
                mask_effect(r, &["fwupd-refresh.timer", "passim.service"]),
                Reply::Code(0),
            );
        let m = machine(r, s);
        let done = state::converge_in(&m, Scope::NoPacman).expect("converge");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(done.skipped.is_empty(), "{done:?}");
        assert!(
            !m.exec.seen().iter().any(|c| c.contains("pacman")),
            "{:?}",
            m.exec.seen()
        );
        assert!(!installed(r).contains("fzf"));
    }

    #[test]
    fn another_login_manager_is_kept() {
        let t = old_machine();
        let r = t.path();
        put(r, SHIPPED_BASELINE, "enable greetd.service\n");
        install(r, "fzf");
        put(
            r,
            "/usr/lib/systemd/system/greetd.service",
            "[Service]\n[Install]\nAlias=display-manager.service\n",
        );
        link(
            r,
            "/etc/systemd/system/display-manager.service",
            "/usr/lib/systemd/system/other-dm.service",
        );
        let m = machine(r, Script::default());
        assert!(
            matches!(status(&m, "units"), Some(Status::Kept(w)) if w.contains("display-manager.service is another unit's"))
        );
    }

    #[test]
    fn a_machine_without_the_shipped_lists_is_left_alone() {
        let t = tempfile::tempdir().expect("tmp");
        let m = machine(t.path(), Script::default());
        for f in ["packages", "units", "configs"] {
            assert_eq!(status(&m, f), Some(Status::Holds), "{f}");
        }
        assert_eq!(packages_to_add(&m), Vec::<String>::new());
        assert_eq!(m.exec.seen(), Vec::<String>::new());
    }

    #[test]
    fn a_dry_run_lists_the_base_packages_it_adds() {
        let t = old_machine();
        let r = t.path();
        let s = Script::default()
            .code(
                "env CHECKUPDATES_DB=/tmp/checkup-db-0 checkupdates --nocolor",
                2,
            )
            .out("pacman -Slq", "fzf\n");
        let m = machine(r, s);
        let opts = crate::update::Options {
            dry_run: true,
            yes: false,
            snapshot: false,
            keep_snapshots: None,
            add: Vec::new(),
            state_only: false,
        };
        assert_eq!(
            crate::update::run(&m, &opts).ok(),
            Some(crate::update::Outcome::Pending(vec!["fzf (new)".into()]))
        );
    }

    #[test]
    fn the_shipped_lines_parse_and_damaged_ones_change_nothing() {
        let lines = parse(BASELINE_CONF).expect("baseline.conf");
        assert_eq!(compiled(), lines);
        assert!(enabled(&lines).contains(&"pkgfile-update.timer"));
        assert_eq!(
            masked(&lines, false),
            ["fwupd-refresh.timer", "passim.service"]
        );
        assert_eq!(masked(&lines, true), ["passim.service"]);
        assert_eq!(
            configs(&lines),
            [
                (0o640, firmware::SHIPPED_FWUPD_CONF, firmware::FWUPD_CONF),
                (0o644, firmware::SHIPPED_LVFS_CONF, firmware::LVFS_CONF)
            ]
        );
        for bad in [
            "enable ../x.service",
            "enable x",
            "mask /dev/null",
            "config 0640 /etc/shadow /etc/x",
            "config 0640 /usr/share/simurvan/a /usr/bin/x",
            "config 0640 /usr/share/simurvan/../a /etc/x",
            "config 9999 /usr/share/simurvan/a /etc/x",
            "run rm -rf /",
        ] {
            assert!(parse(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn a_record_reads_back_and_rejects_others() {
        let mut r = Record::default();
        r.packages.insert("fzf".into());
        r.configs.insert("/etc/x".into(), "ab".into());
        assert_eq!(Record::from_json(&r.to_json()), Some(r));
        assert_eq!(Record::from_json("{\"version\":2}"), None);
        assert_eq!(Record::from_json("nonsense"), None);
    }

    #[test]
    fn md5_is_rfc_1321s() {
        assert_eq!(md5_hex(b""), "d41d8cd98f00b204e9800998ecf8427e");
        assert_eq!(md5_hex(b"abc"), "900150983cd24fb0d6963f7d28e17f72");
        assert_eq!(
            md5_hex(b"The quick brown fox jumps over the lazy dog"),
            "9e107d9d372bb6826bd81d3542a419d6"
        );
        assert_eq!(
            md5_hex(
                b"12345678901234567890123456789012345678901234567890123456789012345678901234567890"
            ),
            "57edf4a22be3c955ac49da2e2107b67a"
        );
    }

    // ---- ADR 0223: what leaves the base leaves every machine

    /// A package in pacman's local database, with its install reason,
    /// what it depends on and what it provides.
    fn install_pkg(root: &Path, name: &str, explicit: bool, depends: &[&str], provides: &[&str]) {
        let mut desc = format!("%NAME%\n{name}\n\n%VERSION%\n1-1\n\n");
        if !explicit {
            desc.push_str("%REASON%\n1\n\n");
        }
        if !depends.is_empty() {
            desc.push_str("%DEPENDS%\n");
            desc.push_str(&depends.join("\n"));
            desc.push_str("\n\n");
        }
        if !provides.is_empty() {
            desc.push_str("%PROVIDES%\n");
            desc.push_str(&provides.join("\n"));
            desc.push_str("\n\n");
        }
        put(
            root,
            &format!("/var/lib/pacman/local/{name}-1-1/desc"),
            &desc,
        );
    }

    fn set_reason(root: &Path, name: &str, explicit: bool) {
        let p = root.join(format!("var/lib/pacman/local/{name}-1-1/desc"));
        let desc = std::fs::read_to_string(&p).expect("desc");
        let mut out = desc.replace("%REASON%\n1\n\n", "");
        if !explicit {
            out.push_str("%REASON%\n1\n\n");
        }
        std::fs::write(p, out).expect("write");
    }

    fn reason_effect(r: &Path, names: &'static [&'static str]) -> impl Fn() + 'static {
        let r: PathBuf = r.to_owned();
        move || {
            for n in names {
                set_reason(&r, n, false);
            }
        }
    }

    fn uninstall_effect(r: &Path, names: &'static [&'static str]) -> impl Fn() + 'static {
        let r: PathBuf = r.to_owned();
        move || {
            for n in names {
                uninstall(&r, n);
            }
        }
    }

    fn edit_record(r: &Path, f: impl FnOnce(&mut Record)) {
        let mut rec = read_record(r);
        f(&mut rec);
        put(r, RECORD, &rec.to_json());
    }

    /// A converged machine whose base set also had `placed` (installed by
    /// Simurvan, explicit) and `found` (in the base set, found installed),
    /// settled on that set; then the base set drops them all.
    fn dropped_machine(r: &Path, placed: &[&str], found: &[&str]) {
        converge_old(r);
        let mut with = base();
        for p in placed.iter().chain(found) {
            install_pkg(r, p, true, &[], &[]);
            with.push_str(p);
            with.push('\n');
        }
        put(r, SHIPPED_BASE_TXT, &with);
        let m = machine(r, Script::default());
        let s = shipped(&m).expect("shipped");
        edit_record(r, |rec| {
            rec.packages
                .extend(placed.iter().chain(found).map(|p| (*p).to_owned()));
            rec.placed.extend(placed.iter().map(|p| (*p).to_owned()));
            rec.shipped = shipped_hash(&s.packages, &s.lines);
        });
        put(r, SHIPPED_BASE_TXT, &base());
    }

    const DEMOTE: &str = "pacman -D --asdeps -- libthing old-tool";
    const REMOVE: &str = "env SNAP_PAC_SKIP=y pacman -Rsu --noconfirm -- old-tool";

    #[test]
    fn a_dropped_package_leaves_and_the_persons_and_the_needed_stay() {
        let t = old_machine();
        let r = t.path();
        dropped_machine(r, &["old-tool", "libthing"], &["mine"]);
        // The person's own program needs libthing.
        install_pkg(r, "app", true, &["libthing>=1"], &[]);
        let m = machine(r, Script::default());
        assert!(
            matches!(status(&m, "packages"), Some(Status::Differs(w)) if w.contains("leaves, no longer part of every Simurvan system: old-tool") && !w.contains("leaves, no longer part of every Simurvan system: libthing")),
            "{:?}",
            status(&m, "packages")
        );
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        let script = Script::default()
            .effect(
                DEMOTE,
                reason_effect(r, &["libthing", "old-tool"]),
                Reply::Out(String::new()),
            )
            .effect(REMOVE, uninstall_effect(r, &["old-tool"]), Reply::Code(0));
        let m = machine(r, script);
        let done = state::converge_in(&m, Scope::Synced).expect("converge");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(done.skipped.is_empty(), "{done:?}");
        let have = installed(r);
        assert!(!have.contains("old-tool"));
        assert!(have.contains("libthing") && have.contains("mine") && have.contains("app"));
        let db = local_db(r);
        assert!(!db["libthing"].explicit, "marked as a dependency");
        assert!(db["mine"].explicit && db["app"].explicit);
        let rec = read_record(r);
        assert!(!rec.placed.contains("old-tool") && !rec.packages.contains("old-tool"));
        assert!(rec.demoted.contains("libthing"));
        let st = status(&m, "packages");
        assert!(
            matches!(&st, Some(Status::Kept(w)) if w.contains("libthing still needed by app") && w.contains("mine not installed by Simurvan")),
            "{st:?}"
        );

        // A second run: nothing to do, not one command.
        let m = machine(r, Script::default());
        assert_eq!(
            state::converge_in(&m, Scope::Synced).ok(),
            Some(state::Converged::default())
        );
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());

        // The person removes their program: libthing leaves with it.
        uninstall(r, "app");
        let script = Script::default().effect(
            "env SNAP_PAC_SKIP=y pacman -Rsu --noconfirm -- libthing",
            uninstall_effect(r, &["libthing"]),
            Reply::Code(0),
        );
        let m = machine(r, script);
        state::converge_in(&m, Scope::Synced).expect("converge");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(!installed(r).contains("libthing"));
        assert!(read_record(r).demoted.is_empty());
    }

    #[test]
    fn a_dependency_marked_explicit_again_is_the_persons() {
        let t = old_machine();
        let r = t.path();
        dropped_machine(r, &["libthing"], &[]);
        install_pkg(r, "app", true, &["libthing"], &[]);
        let script = Script::default().effect(
            "pacman -D --asdeps -- libthing",
            reason_effect(r, &["libthing"]),
            Reply::Out(String::new()),
        );
        let m = machine(r, script);
        state::converge_in(&m, Scope::Synced).expect("converge");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        // `pacman -D --asexplicit libthing`, then the program goes.
        set_reason(r, "libthing", true);
        uninstall(r, "app");
        let m = machine(r, Script::default());
        assert!(
            matches!(status(&m, "packages"), Some(Status::Kept(w)) if w.contains("libthing installed again on this machine")),
            "{:?}",
            status(&m, "packages")
        );
        state::converge_in(&m, Scope::Synced).expect("converge");
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        assert!(installed(r).contains("libthing"));
        let rec = read_record(r);
        assert!(!rec.placed.contains("libthing") && !rec.demoted.contains("libthing"));
    }

    #[test]
    fn a_replacement_is_one_transaction() {
        let t = old_machine();
        let r = t.path();
        dropped_machine(r, &["old-net"], &[]);
        install_pkg(r, "old-net", true, &[], &["netthing"]);
        put(r, SHIPPED_BASE_TXT, &format!("{}new-net\n", base()));
        let info = "Repository      : extra\nName            : new-net\nVersion         : 2-1\nProvides        : netthing\nConflicts With  : old-net  netthing\nReplaces        : None\n";
        let swap = {
            let r = r.to_owned();
            move || {
                install_pkg(&r, "new-net", true, &[], &["netthing"]);
                uninstall(&r, "old-net");
            }
        };
        let script = Script::default()
            // check
            .out("pacman -Slq", "new-net\nfzf\n")
            .out("pacman -Si -- new-net", info)
            // the packages fact
            .out("pacman -Slq", "new-net\nfzf\n")
            .out("pacman -Si -- new-net", info)
            .effect(
                "pacman -D --asdeps -- old-net",
                reason_effect(r, &["old-net"]),
                Reply::Out(String::new()),
            )
            .effect(
                "env SNAP_PAC_SKIP=y pacman -S --needed --noconfirm --ask=4 -- new-net",
                swap,
                Reply::Code(0),
            );
        let m = machine(r, script);
        let done = state::converge_in(&m, Scope::Synced).expect("converge");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(done.skipped.is_empty(), "{done:?}");
        let have = installed(r);
        assert!(have.contains("new-net") && !have.contains("old-net"));
        let rec = read_record(r);
        assert!(rec.placed.contains("new-net") && !rec.placed.contains("old-net"));
        assert_eq!(status(&m, "packages"), Some(Status::Holds));
    }

    #[test]
    fn a_dry_run_lists_what_leaves() {
        let t = old_machine();
        let r = t.path();
        dropped_machine(r, &["old-tool"], &[]);
        let script = Script::default().code(
            "env CHECKUPDATES_DB=/tmp/checkup-db-0 checkupdates --nocolor",
            2,
        );
        let m = machine(r, script);
        let opts = crate::update::Options {
            dry_run: true,
            yes: false,
            snapshot: false,
            keep_snapshots: None,
            add: Vec::new(),
            state_only: false,
        };
        assert_eq!(
            crate::update::run(&m, &opts).ok(),
            Some(crate::update::Outcome::Pending(vec![
                "old-tool (dropped)".into()
            ]))
        );
    }

    #[test]
    fn nothing_changed_asks_pacman_nothing() {
        let t = old_machine();
        let r = t.path();
        converge_old(r);
        install_pkg(r, "old-tool", true, &[], &[]);
        put(r, SHIPPED_BASE_TXT, &format!("{}old-tool\n", base()));
        let m = machine(r, Script::default());
        let s = shipped(&m).expect("shipped");
        edit_record(r, |rec| {
            rec.packages.insert("old-tool".into());
            rec.placed.insert("old-tool".into());
            rec.shipped = shipped_hash(&s.packages, &s.lines);
        });
        // The same base set: no pacman, no change, the record untouched.
        let before = std::fs::read(r.join(RECORD.trim_start_matches('/'))).expect("record");
        let m = machine(r, Script::default());
        assert_eq!(status(&m, "packages"), Some(Status::Holds));
        assert_eq!(
            state::converge_in(&m, Scope::Synced).ok(),
            Some(state::Converged::default())
        );
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        assert_eq!(
            std::fs::read(r.join(RECORD.trim_start_matches('/'))).ok(),
            Some(before)
        );
        // A new base set that drops nothing: still no pacman, and the
        // record settles on it.
        edit_record(r, |rec| rec.shipped = "an older set".into());
        let m = machine(r, Script::default());
        state::converge_in(&m, Scope::Synced).expect("converge");
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        assert_eq!(read_record(r).shipped, shipped_hash(&s.packages, &s.lines));
    }

    #[test]
    fn a_failed_removal_that_changed_the_system_fails_the_update() {
        let t = old_machine();
        let r = t.path();
        dropped_machine(r, &["old-tool"], &[]);
        install_pkg(r, "old-tool-data", false, &[], &[]);
        install_pkg(r, "old-tool", true, &["old-tool-data"], &[]);
        let script = Script::default()
            .effect(
                "pacman -D --asdeps -- old-tool",
                reason_effect(r, &["old-tool"]),
                Reply::Out(String::new()),
            )
            .effect(
                REMOVE,
                uninstall_effect(r, &["old-tool-data"]),
                Reply::Code(1),
            );
        let m = machine(r, script);
        let done = state::converge_in(&m, Scope::Synced);
        assert!(
            matches!(&done, Err(Error::Invalid(w)) if w.contains("pacman had already changed the system")),
            "{done:?}"
        );
    }

    #[test]
    fn a_failed_removal_that_changed_nothing_is_skipped_and_tried_again() {
        let t = old_machine();
        let r = t.path();
        dropped_machine(r, &["old-tool"], &[]);
        let script = Script::default()
            .effect(
                "pacman -D --asdeps -- old-tool",
                reason_effect(r, &["old-tool"]),
                Reply::Out(String::new()),
            )
            .code(REMOVE, 1);
        let m = machine(r, script);
        let done = state::converge_in(&m, Scope::Synced).expect("converge");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(
            done.skipped.iter().any(|x| x.starts_with("packages:")),
            "{done:?}"
        );
        // Not settled: the next update removes it, without marking again.
        let rec = read_record(r);
        assert!(rec.demoted.contains("old-tool"));
        let m = machine(r, Script::default().code(REMOVE, 0));
        state::converge_in(&m, Scope::Synced).expect("converge");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    #[test]
    fn a_unit_and_a_file_that_leave_the_base_set_leave_the_machine() {
        let t = old_machine();
        let r = t.path();
        converge_old(r);
        put(
            r,
            SHIPPED_BASELINE,
            "mask-until-consent fwupd-refresh.timer\nconfig 0644 /usr/share/simurvan/fwupd/lvfs.conf /etc/fwupd/remotes.d/lvfs.conf\n",
        );
        let m = machine(r, Script::default());
        assert!(
            matches!(status(&m, "units"), Some(Status::Differs(w)) if w.contains("left the base set, still enabled: pkgfile-update.timer") && w.contains("left the base set, still masked: passim.service")),
            "{:?}",
            status(&m, "units")
        );
        let unlink = {
            let r = r.to_owned();
            move || std::fs::remove_file(r.join(WANTS.trim_start_matches('/'))).expect("rm")
        };
        let unmask = {
            let r = r.to_owned();
            move || std::fs::remove_file(r.join("etc/systemd/system/passim.service")).expect("rm")
        };
        let script = Script::default()
            .effect(
                "systemctl disable --quiet pkgfile-update.timer",
                unlink,
                Reply::Code(0),
            )
            .effect(
                "systemctl unmask --quiet passim.service",
                unmask,
                Reply::Code(0),
            );
        let m = machine(r, script);
        state::converge_in(&m, Scope::Synced).expect("converge");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(!r.join("etc/fwupd/fwupd.conf").exists());
        assert!(r.join("etc/fwupd/remotes.d/lvfs.conf").exists());
        let rec = read_record(r);
        assert!(!rec.enabled.contains("pkgfile-update.timer"));
        assert!(!rec.masked.contains("passim.service"));
        assert!(!rec.configs.contains_key(firmware::FWUPD_CONF));
        for f in ["units", "configs"] {
            assert_eq!(status(&m, f), Some(Status::Holds), "{f}");
        }
    }

    #[test]
    fn a_unit_and_a_file_the_person_changed_are_kept_when_they_leave() {
        let t = old_machine();
        let r = t.path();
        converge_old(r);
        put(
            r,
            SHIPPED_BASELINE,
            "mask-until-consent fwupd-refresh.timer\n",
        );
        put(r, firmware::FWUPD_CONF, "[fwupd]\nP2pPolicy=metadata\n");
        // Masked by the person after Simurvan enabled it.
        link(r, "/etc/systemd/system/pkgfile-update.timer", "/dev/null");
        let unmask = {
            let r = r.to_owned();
            move || std::fs::remove_file(r.join("etc/systemd/system/passim.service")).expect("rm")
        };
        let m = machine(
            r,
            Script::default().effect(
                "systemctl unmask --quiet passim.service",
                unmask,
                Reply::Code(0),
            ),
        );
        state::converge_in(&m, Scope::Synced).expect("converge");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(r.join("etc/fwupd/fwupd.conf").exists());
        assert!(
            matches!(status(&m, "configs"), Some(Status::Kept(w)) if w.contains("/etc/fwupd/fwupd.conf left the base set; edited on this machine, kept")),
            "{:?}",
            status(&m, "configs")
        );
        assert!(
            matches!(status(&m, "units"), Some(Status::Kept(w)) if w.contains("pkgfile-update.timer left the base set; masked on this machine, kept")),
            "{:?}",
            status(&m, "units")
        );
        let m = machine(r, Script::default());
        state::converge_in(&m, Scope::Synced).expect("converge");
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
    }

    #[test]
    fn a_record_from_before_adr_0223_reads_and_the_installer_places_its_packages() {
        let old =
            "{\"version\":1,\"packages\":[\"fzf\"],\"enabled\":[],\"masked\":[],\"configs\":{}}";
        let rec = Record::from_json(old).expect("record");
        assert!(rec.placed.is_empty() && rec.shipped.is_empty());
        let t = tempfile::tempdir().expect("tmp");
        install(t.path(), "fzf");
        let rec = Record::from_json(&install_record(t.path(), &["fzf".into(), "jq".into()]))
            .expect("record");
        assert_eq!(rec.placed, BTreeSet::from(["fzf".to_owned()]));
        assert_eq!(
            rec.shipped,
            shipped_hash(&["jq".into(), "fzf".into()], &compiled())
        );
    }

    #[test]
    fn provides_count_as_installed() {
        let t = tempfile::tempdir().expect("tmp");
        put(
            t.path(),
            "/var/lib/pacman/local/nm-iwd-1-1/desc",
            "%NAME%\nnm-iwd\n\n%PROVIDES%\nnetworkmanager=1.50\n",
        );
        let have = installed(t.path());
        assert!(have.contains("nm-iwd") && have.contains("networkmanager"));
    }

    /// ADR 0237: the GTK apps follow the theme only with adw-gtk3 under
    /// the GTK 3 theme and the settings portal that hands libadwaita the
    /// theme's dark or light; both are on an `x86_64` install, and neither
    /// is promised where the aarch64 copy lacks them.
    #[test]
    fn the_apps_that_follow_the_theme_have_what_they_need_on_x86_64() {
        let x86 = package_list(Arch::X86_64, BASE_TXT);
        for p in [
            "adw-gtk-theme",
            "xdg-desktop-portal-gtk",
            "btop",
            "fzf",
            "bat",
            "lazygit",
            "mpv",
            "chromium",
        ] {
            assert!(
                x86.iter().any(|x| x == p),
                "{p} missing from the x86_64 install"
            );
        }
        let arm = package_list(Arch::Aarch64, BASE_TXT);
        assert!(!arm.iter().any(|x| x == "adw-gtk-theme"));
    }
}
