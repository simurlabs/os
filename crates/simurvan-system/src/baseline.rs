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
pub const BASE_TOOLS: [&str; 17] = [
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
    // The Wi-Fi panel's Share code (ADR 0197). Here, not in base.txt, until
    // the aarch64 lock carries it; the shell hides Share where it is missing.
    "qrencode",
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
/// Neovim; foot and fuzzel are in base.txt; Chromium is not on the ISO:
/// simurvan-apps-online installs it on the first boot with internet), the build and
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

/// [`base_packages`] for `arch`, [`DEVELOPER`] and the package names of a
/// `base.txt` (comments and blank lines dropped, each name once): what
/// pacstrap installs, what the ISO's system image is built from
/// (`simurvan-installer --packages`), and what `simurvan update` holds
/// every machine of `arch` to (ADR 0222).
#[must_use]
pub fn package_list(arch: Arch, base_txt: &str) -> Vec<String> {
    let mut out: Vec<String> = base_packages(arch).into_iter().map(str::to_owned).collect();
    for p in DEVELOPER {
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

/// The base packages an update installs: missing, not removed on purpose,
/// and offered by the repositories.
pub fn packages_to_add<E: Exec>(m: &Machine<E>) -> Vec<String> {
    let (add, _) = missing_packages(m);
    offered(m, add).0
}

/// Where the base packages stand, for the `packages` fact.
pub(crate) fn packages_status<E: Exec>(m: &Machine<E>) -> crate::state::Status {
    use crate::state::Status;
    let (add, removed) = missing_packages(m);
    let (add, absent) = offered(m, add);
    let mut kept = Vec::new();
    if !removed.is_empty() {
        kept.push(format!(
            "removed on this machine, not put back: {}",
            removed.join(" ")
        ));
    }
    if !absent.is_empty() {
        kept.push(format!(
            "not in this machine's repositories: {}",
            absent.join(" ")
        ));
    }
    if !add.is_empty() {
        let mut why = format!("a fresh install has {}", add.join(" "));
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

/// Install the base packages [`packages_to_add`] names, in the update's
/// snapshot pair (snap-pac skipped, as for the update's own transaction).
///
/// # Errors
///
/// pacman failed; [`crate::state::converge`] tells whether it changed
/// anything first.
pub(crate) fn add_packages<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let add = packages_to_add(m);
    if add.is_empty() {
        return Ok(());
    }
    let mut args = vec![
        "SNAP_PAC_SKIP=y",
        "pacman",
        "-S",
        "--needed",
        "--noconfirm",
        "--",
    ];
    args.extend(add.iter().map(String::as_str));
    match m.exec.live("env", &args)? {
        0 => Ok(()),
        code => Err(Error::Failed {
            program: "pacman".into(),
            code: Some(code),
            stderr: format!("could not install {}", add.join(" ")),
        }),
    }
}

/// The units to enable and to mask that are not, and why others are kept.
struct Units {
    enable: Vec<String>,
    mask: Vec<String>,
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
        kept: Vec::new(),
    };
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
    out.extend(u.mask.iter().map(|n| format!("/etc/systemd/system/{n}")));
    out
}

/// A file to write: its target, mode and text, and why.
struct Write {
    target: String,
    mode: u32,
    text: String,
    why: String,
}

fn configs_plan<E: Exec>(m: &Machine<E>) -> Option<(Vec<Write>, Vec<String>)> {
    let s = shipped(m)?;
    let root = &m.root;
    let rec = read_record(root);
    let consent = consent_yes(root);
    let mut writes = Vec::new();
    let mut kept = Vec::new();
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
        let Ok(cur) = std::fs::read_to_string(m.path(target)) else {
            writes.push(w(want, format!("{target} is missing")));
            continue;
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
    Some((writes, kept))
}

pub(crate) fn configs_status<E: Exec>(m: &Machine<E>) -> crate::state::Status {
    use crate::state::Status;
    let Some((writes, kept)) = configs_plan(m) else {
        return Status::Holds;
    };
    if !writes.is_empty() {
        let mut why: Vec<String> = writes.into_iter().map(|w| w.why).collect();
        if !kept.is_empty() {
            why.push(format!("kept: {}", kept.join("; ")));
        }
        return Status::Differs(why.join("; "));
    }
    if kept.is_empty() {
        Status::Holds
    } else {
        Status::Kept(format!("differs from a fresh install: {}", kept.join("; ")))
    }
}

pub(crate) fn apply_configs<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    use std::os::unix::fs::PermissionsExt as _;
    let Some((writes, _)) = configs_plan(m) else {
        return Ok(());
    };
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
        configs(&s.lines)
            .into_iter()
            .map(|(_, _, t)| t.to_owned())
            .collect()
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

/// Write down what the machine has now ([`observe`] with the shipped
/// set), when that adds anything to the record.
///
/// # Errors
///
/// The record cannot be written.
pub fn remember<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let Some(s) = shipped(m) else {
        return Ok(());
    };
    let before = read_record(&m.root);
    let after = observe(&m.root, &s.packages, &s.lines, before.clone());
    let path = m.path(RECORD);
    if after == before && path.exists() {
        return Ok(());
    }
    if let Some(d) = path.parent() {
        std::fs::create_dir_all(d).map_err(io_err(d))?;
    }
    crate::write_atomic(&path, after.to_json().as_bytes())
}

/// The record a fresh install leaves on the system under `root`: what it
/// has of `packages` and of the compiled-in lines.
#[must_use]
pub fn install_record(root: &Path, packages: &[String]) -> String {
    observe(root, packages, &compiled(), Record::default()).to_json()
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
            .code("checkupdates --nocolor", 2)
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
}
