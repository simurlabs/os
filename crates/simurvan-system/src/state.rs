//! The machine's system state as facts (ADR 0029): what the installer set
//! once, made true again on every `simurvan update`, so a fix reaches
//! machines installed before it.
//!
//! A fact compares what takes effect (each Limine entry's command line, the
//! unit's link in `/etc`), never a note that something was done. Running
//! [`converge`] twice changes nothing the second time. What the admin
//! changed is kept: a kernel parameter whose key the entry already has with
//! another value, a masked unit.
//!
//! [`converge`] runs only inside `simurvan update` (between pacman and the
//! post snapshot). The Limine config is on the EFI partition, which no
//! snapshot sees, so the config from before is kept in [`CONFIG_BEFORE`]
//! (in the update's own directory, which snapper leaves alone) and written
//! back by the update's undo ([`restore_config`]).

use crate::{Error, Exec, Machine, baseline, display, gpu, hardware_rows, io_err, limine};

/// Kernel parameters every Simurvan boot entry carries, added to the
/// entries of machines installed before them. The installer writes them
/// too (`simurvan-install-core`'s command line holds each). Flags every
/// install has had (`quiet`, `splash`) are not listed: taking one out is
/// the admin's choice and cannot be told apart from never having had it.
///
/// * `fbcon=nodefer` (2026-12-02): the console is bound as the DRM driver
///   loads, so the console setup runs once, early; Arch's deferred
///   take-over met tty1 as the login screen took it (EIO).
/// * `initramfs_async=0` (2026-12-02, ADR 0034): the kernel finishes
///   unpacking the initramfs before it runs init, so Plymouth starts on a
///   whole file system and holds the passphrase prompt. Costs well under a
///   second with Simurvan's autodetected image.
/// * `vt.default_red=26 vt.default_grn=29 vt.default_blu=36` (ADR 0040,
///   ADR 0070): the console's colour 0 ("black") is the boot screen's
///   night, Zafaran night, rgb(26, 29, 36). greetd puts tty1 back in text
///   mode before the login screen, and the kernel then shows the console
///   whatever holds the display; with this the console between the boot
///   screen and the login screen is the boot screen's night, not black.
///   Only colour 0 changes.
pub const CMDLINE_PARAMS: &[&str] = &[
    "fbcon=nodefer",
    "initramfs_async=0",
    "vt.default_red=26",
    "vt.default_grn=29",
    "vt.default_blu=36",
];

/// Values Simurvan itself wrote for keys of [`CMDLINE_PARAMS`] before it
/// changed them. An entry holding one has Simurvan's old value, not the
/// admin's, so the update replaces it instead of keeping it.
///
/// * `vt.default_red=10 vt.default_grn=16 vt.default_blu=39`: ADR 0040's
///   night (2026-12-04), until ADR 0070 made it Zafaran night.
const RETIRED_PARAMS: &[&str] = &[
    "vt.default_red=10",
    "vt.default_grn=16",
    "vt.default_blu=39",
];

/// The words of `cmdline` that are not one of [`RETIRED_PARAMS`].
fn current_words(cmdline: &str) -> Vec<&str> {
    cmdline
        .split_whitespace()
        .filter(|w| !RETIRED_PARAMS.contains(w))
        .collect()
}

/// The install's record of the hardware plan (ADR 0042 H2a).
pub const HARDWARE_RECORD: &str = hardware_rows::RECORD;

/// The kernel arguments of the hardware plan's rows the install left for
/// later (ADR 0045: `later` and `pending` in [`HARDWARE_RECORD`]; a row
/// found at boot is recorded so too, ADR 0046) whose packages are all
/// installed now, sorted, each once. `simurvan-hardware-later` installs
/// those packages through `simurvan update --add`, and this fact then
/// writes the row's arguments in the same update (its snapshot pair,
/// health check and undo), as the `modprobe` and `services` facts write
/// the rest of the row: the row applied whole. A row whose packages are
/// not all there gives none, so no driver's argument is ever written for a
/// driver that is not installed.
pub fn hardware_params<E: Exec>(m: &Machine<E>) -> Vec<String> {
    let Some(rows) = hardware_rows::read(&m.root) else {
        return Vec::new();
    };
    let installed = hardware_rows::installed_names(&m.root);
    hardware_rows::cmdline(hardware_rows::later_installed(&rows, &installed))
}

/// Every parameter the entries must carry: [`CMDLINE_PARAMS`] and
/// [`hardware_params`].
fn wanted<E: Exec>(m: &Machine<E>) -> Vec<String> {
    CMDLINE_PARAMS
        .iter()
        .map(|p| (*p).to_owned())
        .chain(hardware_params(m))
        .collect()
}

/// The unit trimming SSDs weekly (`util-linux`).
pub const FSTRIM_TIMER: &str = "fstrim.timer";
const FSTRIM_UNIT: &str = "/usr/lib/systemd/system/fstrim.timer";
const FSTRIM_WANTS: &str = "/etc/systemd/system/timers.target.wants/fstrim.timer";
const FSTRIM_ADMIN: &str = "/etc/systemd/system/fstrim.timer";

/// The Limine config from before [`converge`] changed it, for the undo.
/// Inside the update's directory: snapper's filter keeps it out of the
/// snapshots, so an undo of the root does not take it away.
pub const CONFIG_BEFORE: &str = "/var/lib/simurvan/update/limine.conf.before";

/// mkinitcpio's preset for Arch's `linux` package.
pub const PRESET: &str = "/etc/mkinitcpio.d/linux.preset";
/// The template mkinitcpio writes [`PRESET`] from when the kernel is
/// installed (`%PKGBASE%` is the package's name).
const PRESET_TEMPLATE: &str = "/usr/share/mkinitcpio/hook.preset";
/// The fallback image, at the top of the EFI partition.
pub const FALLBACK_IMAGE: &str = "initramfs-linux-fallback.img";
/// The first line of Simurvan's [`PRESET`]: a preset without it that is not
/// mkinitcpio's own is the admin's (ADR 0029 decision 4).
const PRESET_MARK: &str = "# simurvan-state: fallback (ADR 0035)";

/// Simurvan's preset (ADR 0035): the default image, autodetected, and a
/// fallback that reaches the disk and types on any machine (every storage
/// and input driver) with only this machine's GPU drivers and firmware
/// (the `simurvan-kms` hook in `/etc/initcpio/install`), instead of every
/// GPU's. mkinitcpio 42's own preset builds no fallback at all.
pub const FALLBACK_PRESET: &str = "\
# simurvan-state: fallback (ADR 0035)
# Written by simurvan; a preset without the line above is the admin's.
# The default image is autodetected. The fallback has every storage and
# input driver, for this machine or another, but only this machine's GPU
# drivers and their firmware (simurvan-kms) instead of every GPU's.

ALL_kver=\"/boot/vmlinuz-linux\"

PRESETS=('default' 'fallback')

default_image=\"/boot/initramfs-linux.img\"

fallback_image=\"/boot/initramfs-linux-fallback.img\"
fallback_options=(-S autodetect,kms -A simurvan-kms)
";

/// What a fallback image may take on the EFI partition (ADR 0035): the size
/// the install E2E holds it to, and the room the `fallback` fact wants free
/// before it builds one. Measured at 69,035,660 bytes (65.8 MiB, QEMU with
/// bochs, run 47002518049); the rest is room for the modules and firmware
/// later kernels add, as the live image's budget has.
pub const FALLBACK_BUDGET: u64 = 80 << 20;

/// Where [`converge`] builds a new fallback image, beside the one the
/// fallback entry boots: mkinitcpio writes its output in place, so a build
/// cut short would otherwise leave the entry a broken image. Checked, then
/// renamed over [`FALLBACK_IMAGE`] (ADR 0131).
pub const FALLBACK_STAGED: &str = "initramfs-linux-fallback.img.simurvan-new";

/// How [`converge`] builds the fallback image alone, with the options of
/// [`FALLBACK_PRESET`]'s `fallback` entry, into [`FALLBACK_STAGED`]. Not
/// `mkinitcpio -p linux`: that writes the default image again too, and an
/// update must leave the image its packages wrote (a kernel upgrade's, or
/// one its health check would find broken) as they left it.
pub const FALLBACK_BUILD: [&str; 8] = [
    "-k",
    "/boot/vmlinuz-linux",
    "-g",
    "/boot/initramfs-linux-fallback.img.simurvan-new",
    "-S",
    "autodetect,kms",
    "-A",
    "simurvan-kms",
];

/// Where one fact stands.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Status {
    /// The machine has it.
    Holds,
    /// The next `simurvan update` changes this.
    Differs(String),
    /// Changed by the admin; never written.
    Kept(String),
    /// On disk, not in the running system until the next boot.
    Reboot(String),
    /// Cannot be made true on this machine now (no room for it); the
    /// update leaves it and says what would free the way.
    Blocked(String),
    /// Cannot be checked by whoever asks: the fact lives on the EFI
    /// partition, which only root can read. Says nothing either way.
    Unchecked(String),
}

/// One fact and where it stands.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Report {
    pub name: &'static str,
    pub status: Status,
    /// Whether leaving it as it is can stop the next boot or leave the
    /// hardware without what it needs ([`is_critical`]): such a fact that
    /// cannot be made true undoes the update; any other is skipped, and
    /// the update goes on (ADR 0131).
    pub critical: bool,
}

/// What [`converge`] did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Converged {
    /// The facts it made true, one line each.
    pub changed: Vec<String>,
    /// The facts it could not make true and left as they were, one line
    /// each with why: none of them can stop the next boot, each is written
    /// down ([`crate::pending`]) and tried again.
    pub skipped: Vec<String>,
    /// The facts this machine has no room for now ([`Status::Blocked`]),
    /// one line each with what frees the way: left as they are, said as a
    /// warning, and made true by the first update that finds the room.
    pub blocked: Vec<String>,
}

/// Every fact, in the order [`check`] gives them. `packages`, `units` and
/// `configs` hold every machine to a fresh install (ADR 0222,
/// [`baseline`]); `packages` comes before the other two, whose units and
/// files its packages may bring.
const FACTS: [&str; 9] = [
    "cmdline", "fstrim", "modprobe", "services", "fallback", "display", "packages", "units",
    "configs",
];

/// The fact that installs packages: only in an update that synced the
/// databases and upgraded (or added) from them ([`Scope::Synced`]), never
/// in `--state-only`, which runs no pacman (ADR 0222).
pub const PACKAGES: &str = "packages";

/// What a [`converge`] may do.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Scope {
    /// After a transaction from freshly synced databases: every fact,
    /// base packages included.
    Synced,
    /// No pacman (`--state-only`): every fact but [`PACKAGES`], which is
    /// left as it is, neither applied nor written down as skipped.
    NoPacman,
}

impl Scope {
    fn allows(self, name: &str) -> bool {
        self == Self::Synced || name != PACKAGES
    }
}

/// For a fact kept in Limine's config: `None` when the config is there to
/// compare against, otherwise where the fact stands without it. A machine
/// without the config is not booted by Limine; one whose config cannot be
/// seen (a user's `simurvan state` or doctor) is unchecked, not "kept".
fn without_limine_config<E: Exec>(m: &Machine<E>) -> Option<Status> {
    match limine::config_present(m) {
        Ok(true) => None,
        Ok(false) => Some(Status::Kept("not booted by Limine".into())),
        Err(e) if e.kind() == std::io::ErrorKind::PermissionDenied => Some(Status::Unchecked(
            format!("only root can read the EFI partition at {}", limine::ESP),
        )),
        Err(e) => Some(Status::Differs(format!(
            "the Limine config cannot be read: {e}"
        ))),
    }
}

/// Every fact and where it stands. [`converge`] applies the critical ones
/// first.
pub fn check<E: Exec>(m: &Machine<E>) -> Vec<Report> {
    FACTS
        .iter()
        .map(|name| Report {
            name,
            status: status_of(m, name),
            critical: is_critical(m, name),
        })
        .collect()
}

/// [`check`] of the facts `scope` allows; the others are not read at all
/// (`--state-only` asks pacman nothing).
pub fn check_in<E: Exec>(m: &Machine<E>, scope: Scope) -> Vec<Report> {
    FACTS
        .iter()
        .filter(|name| scope.allows(name))
        .map(|name| Report {
            name,
            status: status_of(m, name),
            critical: is_critical(m, name),
        })
        .collect()
}

fn status_of<E: Exec>(m: &Machine<E>, name: &str) -> Status {
    match name {
        "cmdline" => cmdline_status(m),
        "fstrim" => fstrim_status(m),
        "modprobe" => modprobe_status(m),
        "services" => services_status(m),
        "fallback" => fallback_status(m),
        "packages" => baseline::packages_status(m),
        "units" => baseline::units_status(m),
        "configs" => baseline::configs_status(m),
        _ => display_status(m),
    }
}

/// Whether fact `name`, left as it is, can stop the next boot or leave
/// required hardware unusable (ADR 0131, by consequence, not by kind). The
/// display fallback, the hardware rows' module lines and services, and a
/// hardware row's kernel parameter not yet on an entry are: the machine
/// would come up with a black screen or without a driver its row needs.
/// Simurvan's own kernel parameters ([`CMDLINE_PARAMS`]), the weekly TRIM
/// and the fallback image are not: the next boot starts all the same,
/// with the console colour, the trim or the second way in of the boot
/// before. The rest of the boot path (the config, the kernel and
/// initramfs of the default entry, `root=`) is checked before the update
/// starts and by its health check, and Simurvan's writes never take it out
/// ([`limine::write_config`]).
fn is_critical<E: Exec>(m: &Machine<E>, name: &str) -> bool {
    match name {
        // A base package, unit or file of a fresh install that a machine
        // lacks does not stop its boot (ADR 0222): never a reason to undo
        // an update.
        "fstrim" | "fallback" | "packages" | "units" | "configs" => false,
        "cmdline" => {
            let hardware = hardware_params(m);
            !hardware.is_empty()
                && limine::read_config(m).map_or(true, |c| {
                    c.entries
                        .iter()
                        .any(|e| !missing_of(&e.cmdline, &hardware).is_empty())
                })
        }
        _ => true,
    }
}

/// The display fallback (ADR 0052, [`display::RECORD`]): every entry has
/// [`display::PARAM`] while the record wants it; after a retry, the entries
/// lose it again when Simurvan put it there. No record: nothing to hold.
fn display_status<E: Exec>(m: &Machine<E>) -> Status {
    let Some(rec) = display::read(m) else {
        return Status::Holds;
    };
    if let Some(s) = without_limine_config(m) {
        return s;
    }
    let config = match limine::read_config(m) {
        Ok(c) => c,
        Err(e) => return Status::Differs(format!("the Limine config cannot be read: {e}")),
    };
    let running = std::fs::read_to_string(m.path("/proc/cmdline")).unwrap_or_default();
    let with = config
        .entries
        .iter()
        .filter(|e| display::has_param(&e.cmdline))
        .count();
    match rec.want {
        display::Want::Fallback => {
            if with < config.entries.len() {
                Status::Differs(format!(
                    "{}: the GPU's driver is kept off the display ({}) from the next boot",
                    rec.cause.says(),
                    display::PARAM
                ))
            } else if !display::has_param(&running) {
                Status::Reboot(format!("{} after the next boot", display::PARAM))
            } else {
                Status::Holds
            }
        }
        display::Want::Driver if rec.added && with > 0 => Status::Differs(format!(
            "the GPU's driver is tried again from the next boot ({} taken out)",
            display::PARAM
        )),
        display::Want::Driver if display::has_param(&running) && rec.added => {
            Status::Reboot("the GPU's driver after the next boot".into())
        }
        display::Want::Driver => Status::Holds,
    }
}

/// Make the display fact true: [`display::PARAM`] on every entry (and the
/// record says Simurvan put it there when no entry had it), or, after a
/// retry, taken out of every entry and the record removed.
fn converge_display<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let Some(mut rec) = display::read(m) else {
        return Ok(());
    };
    let now = limine::read_config(m)?;
    let mut next = now.clone();
    match rec.want {
        display::Want::Fallback => {
            let none_had = !now.entries.iter().any(|e| display::has_param(&e.cmdline));
            for e in &mut next.entries {
                if !display::has_param(&e.cmdline) {
                    e.cmdline.push(' ');
                    e.cmdline.push_str(display::PARAM);
                }
            }
            if none_had && next != now {
                rec.added = true;
                display::write(m, &rec)?;
            }
        }
        display::Want::Driver => {
            if rec.added {
                for e in &mut next.entries {
                    e.cmdline = display::without_param(&e.cmdline);
                }
            }
        }
    }
    if next != now {
        keep_config_before(m)?;
        limine::write_config(m, &next)?;
    }
    Ok(())
}

/// The parameters of [`CMDLINE_PARAMS`] `cmdline` lacks, leaving out those
/// whose key it has with another value (the admin's).
#[cfg(test)]
fn missing<'a>(cmdline: &str) -> Vec<&'a str> {
    let words = current_words(cmdline);
    CMDLINE_PARAMS
        .iter()
        .copied()
        .filter(|p| {
            let key = p.split_once('=').map_or(*p, |(k, _)| k);
            !words
                .iter()
                .any(|w| *w == key || w.split_once('=').is_some_and(|(k, _)| k == key))
        })
        .collect()
}

/// The parameters of `wanted` that `cmdline` lacks, leaving out those whose
/// key it has with another value (the admin's). A retired value of
/// Simurvan's ([`RETIRED_PARAMS`]) does not count as having the key.
fn missing_of(cmdline: &str, wanted: &[String]) -> Vec<String> {
    let words = current_words(cmdline);
    wanted
        .iter()
        .filter(|p| {
            let key = p.split_once('=').map_or(p.as_str(), |(k, _)| k);
            !words
                .iter()
                .any(|w| *w == key || w.split_once('=').is_some_and(|(k, _)| k == key))
        })
        .cloned()
        .collect()
}

/// Parameters whose key an entry has with another value than ours.
fn overridden(cmdline: &str) -> Vec<String> {
    let words = current_words(cmdline);
    CMDLINE_PARAMS
        .iter()
        .filter_map(|p| {
            let (key, _) = p.split_once('=')?;
            words
                .iter()
                .find(|w| w.split_once('=').is_some_and(|(k, _)| k == key) && *w != p)
                .map(|w| (*w).to_owned())
        })
        .collect()
}

fn cmdline_status<E: Exec>(m: &Machine<E>) -> Status {
    if let Some(s) = without_limine_config(m) {
        return s;
    }
    let config = match limine::read_config(m) {
        Ok(c) => c,
        Err(e) => return Status::Differs(format!("the Limine config cannot be read: {e}")),
    };
    let want = wanted(m);
    let lacking: Vec<String> = config
        .entries
        .iter()
        .filter(|e| !missing_of(&e.cmdline, &want).is_empty())
        .map(|e| {
            format!(
                "{} lacks {}",
                config.title_of(e.own),
                missing_of(&e.cmdline, &want).join(" ")
            )
        })
        .collect();
    if !lacking.is_empty() {
        return Status::Differs(lacking.join("; "));
    }
    let kept: Vec<String> = config
        .entries
        .iter()
        .flat_map(|e| overridden(&e.cmdline))
        .collect::<std::collections::BTreeSet<_>>()
        .into_iter()
        .collect();
    let running = std::fs::read_to_string(m.path("/proc/cmdline")).unwrap_or_default();
    let not_running = missing_of(&running, &want);
    if !not_running.is_empty() {
        return Status::Reboot(format!("{} after the next boot", not_running.join(" ")));
    }
    if kept.is_empty() {
        Status::Holds
    } else {
        Status::Kept(format!("set by the admin: {}", kept.join(" ")))
    }
}

fn fstrim_status<E: Exec>(m: &Machine<E>) -> Status {
    if !m.path(FSTRIM_UNIT).is_file() {
        return Status::Kept(format!("{FSTRIM_TIMER} is not installed"));
    }
    // An admin's unit of the same name (masked: a link to /dev/null).
    if std::fs::symlink_metadata(m.path(FSTRIM_ADMIN)).is_ok() {
        return Status::Kept(format!("{FSTRIM_ADMIN} is the admin's"));
    }
    if std::fs::symlink_metadata(m.path(FSTRIM_WANTS)).is_ok() {
        Status::Holds
    } else {
        Status::Differs(format!("{FSTRIM_TIMER} is not enabled"))
    }
}

/// The hardware plan's module lines (ADR 0042 H2a), as the install
/// writes them: [`hardware_rows::MODPROBE`] holds the lines of every row in
/// effect, the rows the install applied and the rows left for later whose
/// packages are installed now (ADR 0045, ADR 0046), in the same text the
/// install writes. Without a readable record nothing is touched; a file
/// without Simurvan's first line is the admin's.
fn modprobe_status<E: Exec>(m: &Machine<E>) -> Status {
    let Some(rows) = hardware_rows::read(&m.root) else {
        return Status::Holds;
    };
    let installed = hardware_rows::installed_names(&m.root);
    let effect = hardware_rows::in_effect(&rows, &installed);
    let want = hardware_rows::modprobe_of(effect.iter().copied());
    let have = std::fs::read_to_string(m.path(hardware_rows::MODPROBE)).ok();
    match (want, have) {
        (want, Some(have)) if want.as_deref() == Some(have.as_str()) => Status::Holds,
        (_, Some(have)) if !hardware_rows::modprobe_is_ours(&have) => {
            Status::Kept(format!("{} is the admin's", hardware_rows::MODPROBE))
        }
        (Some(_), _) => {
            let from: Vec<&str> = effect
                .iter()
                .filter(|r| !r.modprobe.is_empty())
                .map(|r| r.row.as_str())
                .collect();
            Status::Differs(format!(
                "{} lacks the module lines of {}",
                hardware_rows::MODPROBE,
                from.join(", ")
            ))
        }
        (None, Some(_)) => Status::Differs(format!(
            "{} has module lines no hardware row in effect gives",
            hardware_rows::MODPROBE
        )),
        (None, None) => Status::Holds,
    }
}

/// [`hardware_rows::MODPROBE`] written (or removed) as the plan has it,
/// then the boot images built again so modconf carries it into early
/// boot, as the install builds them after writing it. Both images, not
/// only the fallback: the default one is the one the next boot reads. The
/// update copies `/boot` after the facts and its undo puts the images
/// back, so a refused update leaves the initramfs as it was.
fn converge_modprobe<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let Some(rows) = hardware_rows::read(&m.root) else {
        return Ok(());
    };
    let installed = hardware_rows::installed_names(&m.root);
    let path = m.path(hardware_rows::MODPROBE);
    match hardware_rows::modprobe_of(hardware_rows::in_effect(&rows, &installed)) {
        Some(text) => crate::write_atomic(&path, text.as_bytes())?,
        None => std::fs::remove_file(&path).map_err(io_err(&path))?,
    }
    m.exec.output("mkinitcpio", &["-P"])?;
    Ok(())
}

/// The services of the hardware plan's rows left for later whose packages
/// are installed now (ADR 0045, ADR 0046), enabled as the install enables
/// an applied row's: only units the system has. The install enabled its
/// applied rows' services itself; a unit masked by the admin is kept.
fn services_status<E: Exec>(m: &Machine<E>) -> Status {
    let (off, masked) = hardware_services(m);
    if !off.is_empty() {
        return Status::Differs(format!(
            "{} of the hardware plan not enabled",
            off.join(" ")
        ));
    }
    if masked.is_empty() {
        Status::Holds
    } else {
        Status::Kept(format!("masked by the admin: {}", masked.join(" ")))
    }
}

/// The hardware rows' services that are not enabled, and those masked.
fn hardware_services<E: Exec>(m: &Machine<E>) -> (Vec<String>, Vec<String>) {
    let Some(rows) = hardware_rows::read(&m.root) else {
        return (Vec::new(), Vec::new());
    };
    let installed = hardware_rows::installed_names(&m.root);
    let wanted = hardware_rows::services(hardware_rows::later_installed(&rows, &installed));
    let (have, _lack) = hardware_rows::units_present(&m.root, &wanted);
    let (masked, unmasked): (Vec<String>, Vec<String>) = have
        .into_iter()
        .partition(|u| hardware_rows::unit_masked(&m.root, u));
    let off = unmasked
        .into_iter()
        .filter(|u| !hardware_rows::unit_enabled(&m.root, u))
        .collect();
    (off, masked)
}

fn converge_services<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let (off, _) = hardware_services(m);
    if off.is_empty() {
        return Ok(());
    }
    let mut args = vec!["enable", "--quiet"];
    args.extend(off.iter().map(String::as_str));
    m.exec.output("systemctl", &args)?;
    Ok(())
}

/// Where [`PRESET`] stands: Simurvan's current text, mkinitcpio's own
/// (the template for `linux`, untouched), an older Simurvan text, or the
/// admin's.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Preset {
    Current,
    Stock,
    Older,
    Admins,
}

fn preset_of<E: Exec>(m: &Machine<E>, text: &str) -> Preset {
    if text == FALLBACK_PRESET {
        return Preset::Current;
    }
    if text.lines().next() == Some(PRESET_MARK) {
        return Preset::Older;
    }
    let stock = std::fs::read_to_string(m.path(PRESET_TEMPLATE))
        .map(|t| t.replace("%PKGBASE%", "linux"))
        .ok();
    if stock.as_deref() == Some(text) {
        Preset::Stock
    } else {
        Preset::Admins
    }
}

/// Whether the EFI partition has room to build a fallback image of up to
/// [`FALLBACK_BUDGET`], with the headroom an update keeps.
fn room_for_fallback<E: Exec>(m: &Machine<E>) -> Result<(), String> {
    match limine::esp_check(m, FALLBACK_BUDGET + limine::ARM_HEADROOM) {
        Ok(_) => Ok(()),
        Err(Error::NoSpace(_)) => Err(format!(
            "no room on the EFI partition to build the fallback image beside the one in use: it needs {} MiB free; free that much on the EFI partition (sudo simurvan doctor shows what is there, sudo du -sh /boot/* what takes it) and the next update builds it, nothing else waits for it",
            (FALLBACK_BUDGET + limine::ARM_HEADROOM) >> 20
        )),
        Err(e) => Err(e.to_string()),
    }
}

fn fallback_status<E: Exec>(m: &Machine<E>) -> Status {
    if let Some(s) = without_limine_config(m) {
        return s;
    }
    let Ok(text) = std::fs::read_to_string(m.path(PRESET)) else {
        return Status::Kept(format!("no mkinitcpio preset at {PRESET}"));
    };
    let image = m.path(limine::ESP).join(FALLBACK_IMAGE);
    let why = match preset_of(m, &text) {
        Preset::Admins => return Status::Kept(format!("{PRESET} is the admin's")),
        Preset::Stock => "mkinitcpio's preset builds no fallback image".to_owned(),
        Preset::Older => "the preset is an older Simurvan one".to_owned(),
        Preset::Current if !image.is_file() => "there is no fallback image".to_owned(),
        Preset::Current => match fallback_image_status(m, &image) {
            Ok(()) => return fallback_entry_status(m),
            Err(why) => why,
        },
    };
    // A build needs room for a whole image beside the one in use
    // ([`FALLBACK_STAGED`]) that the EFI partition may not have: then the
    // update leaves it rather than failing every time.
    if let Err(blocked) = room_for_fallback(m) {
        return Status::Blocked(blocked);
    }
    Status::Differs(why)
}

/// The built image, as the next boot of the fallback entry reads it: no
/// driver (and so no firmware) for a GPU this machine does not have.
fn fallback_image_status<E: Exec>(m: &Machine<E>, image: &std::path::Path) -> Result<(), String> {
    let listing = m
        .exec
        .output("lsinitcpio", &["-l", &image.to_string_lossy()])
        .map_err(|e| format!("the fallback image cannot be read: {e}"))?;
    if let Some(why) = kernel_mismatch(m, &listing) {
        return Err(why);
    }
    let foreign = gpu::foreign_drivers(&listing, &gpu::display_modules(&m.root));
    if foreign.is_empty() {
        Ok(())
    } else {
        Err(format!(
            "the fallback image carries drivers and firmware for GPUs this machine does not have: {}",
            foreign.join(", ")
        ))
    }
}

fn fallback_entry_status<E: Exec>(m: &Machine<E>) -> Status {
    match limine::read_config(m) {
        Ok(c)
            if c.entry(limine::Own::Fallback)
                .is_some_and(|e| e.modules.last().map(String::as_str) == Some(FALLBACK_IMAGE)) =>
        {
            Status::Holds
        }
        Ok(_) => Status::Differs("the Limine config has no fallback entry".into()),
        Err(e) => Status::Differs(format!("the Limine config cannot be read: {e}")),
    }
}

/// Make every fact that differs true: the critical ones first
/// ([`Report::critical`]), then the rest (ADR 0131).
///
/// A fact that is not critical and cannot be made true is left exactly as
/// it was (the files it would change are put back, [`Stash`]), written
/// down for the next try ([`crate::pending`]) and named in
/// [`Converged::skipped`]: a TRIM timer or a second boot image never holds
/// back an update, security updates included (audit SY-8). A fact that
/// holds again leaves that record.
///
/// # Errors
///
/// Fails when a critical fact cannot be made true or still differs after
/// it was applied; the caller undoes the whole update. Fails too when what
/// a skipped fact changed cannot be put back: it would be half applied.
pub fn converge<E: Exec>(m: &Machine<E>) -> Result<Converged, Error> {
    converge_in(m, Scope::Synced)
}

/// [`converge`] within `scope`: a fact it does not allow is left as it is.
///
/// A base package install that fails having changed nothing is skipped as
/// any fact that is not critical; one that fails after it changed pacman's
/// database cannot be put back here, so it fails the whole update, which
/// is then undone (ADR 0222).
///
/// # Errors
///
/// As [`converge`].
pub fn converge_in<E: Exec>(m: &Machine<E>, scope: Scope) -> Result<Converged, Error> {
    let mut out = Converged::default();
    let mut facts = check_in(m, scope);
    facts.sort_by_key(|r| !r.critical);
    for mut r in facts {
        // The units and files the base packages just installed bring
        // (ADR 0222): read again after the `packages` fact.
        if matches!(r.name, "units" | "configs") {
            r.status = status_of(m, r.name);
        }
        let why = match r.status {
            Status::Differs(why) => why,
            Status::Blocked(why) if !r.critical => {
                out.blocked.push(blocked(m, r.name, &why)?);
                continue;
            }
            _ => continue,
        };
        if r.critical {
            crate::fail_point(&format!("state:{}", r.name))?;
            apply(m, r.name)?;
            out.changed.push(format!("{}: {why}, now set", r.name));
            continue;
        }
        let stash = Stash::take(m, &touches(m, r.name))?;
        let had = (r.name == PACKAGES).then(|| baseline::installed(&m.root));
        let applied =
            crate::fail_point(&format!("state:{}", r.name)).and_then(|()| apply(m, r.name));
        match applied {
            Ok(()) => out.changed.push(format!("{}: {why}, now set", r.name)),
            Err(e)
                if had
                    .as_ref()
                    .is_some_and(|h| *h != baseline::installed(&m.root)) =>
            {
                return Err(Error::Invalid(format!(
                    "the base packages could not all be installed or removed ({e}), and pacman had already changed the system"
                )));
            }
            Err(e) => {
                stash.put_back().map_err(|back| {
                    Error::Invalid(format!(
                        "{} could not be brought ({e}), and what it had changed could not be put back ({back})",
                        r.name
                    ))
                })?;
                let mut said = e.to_string();
                if r.name == "fallback" {
                    match drop_unfit_fallback_entry(m) {
                        Ok(Some(dropped)) => {
                            said = format!(
                                "{said}; the fallback entry is off the menu until then, because {dropped}"
                            );
                        }
                        Ok(None) => {}
                        Err(e) => {
                            return Err(Error::Invalid(format!(
                                "the fallback image could not be built ({said}), and its entry, which no longer fits the kernel, could not be taken off the menu ({e})"
                            )));
                        }
                    }
                }
                out.skip(m, r.name, &said);
            }
        }
    }
    let after = check_in(m, scope);
    let left: Vec<String> = after
        .iter()
        .filter_map(|r| match &r.status {
            Status::Differs(why) if r.critical => Some(format!("{}: {why}", r.name)),
            _ => None,
        })
        .collect();
    if !left.is_empty() {
        return Err(Error::Invalid(format!(
            "the machine's state did not converge: {}",
            left.join("; ")
        )));
    }
    // Applied without an error and still not true: skipped all the same,
    // as it is now (what was applied passed its own checks).
    for r in &after {
        if let Status::Differs(why) = &r.status
            && !out
                .skipped
                .iter()
                .any(|s| s.starts_with(&format!("{}:", r.name)))
        {
            out.skip(
                m,
                r.name,
                &format!("still differs after it was applied: {why}"),
            );
        }
    }
    out.records(m, &after, scope);
    Ok(out)
}

/// Fact `name` cannot be made true for lack of room (`why`): left as it
/// is, in words for the admin. A fallback entry whose image no longer fits
/// the kernel goes off the menu meanwhile, as when its build fails (ADR
/// 0131: no entry pairs a kernel with an initramfs it cannot boot).
///
/// # Errors
///
/// Fails when that entry cannot be taken off the menu.
fn blocked<E: Exec>(m: &Machine<E>, name: &str, why: &str) -> Result<String, Error> {
    let mut said =
        format!("{name}: {why}; left as it is, and the first update that finds the room brings it");
    if name == "fallback" {
        match drop_unfit_fallback_entry(m) {
            Ok(Some(dropped)) => {
                said = format!(
                    "{said}; the fallback entry is off the menu until then, because {dropped}"
                );
            }
            Ok(None) => {}
            Err(e) => {
                return Err(Error::Invalid(format!(
                    "there is no room to build the fallback image ({why}), and its entry, which no longer fits the kernel, could not be taken off the menu ({e})"
                )));
            }
        }
    }
    Ok(said)
}

/// The facts that stay written down as skipped ([`crate::pending`]) once
/// `after` is where the facts of `scope` stand: those that still differ,
/// and every fact `scope` did not look at. A fact a pass never tried keeps
/// its record (its attempts and its last error) for the pass that does:
/// `--state-only` runs no pacman, so it never answers for the base
/// packages ([`PACKAGES`]).
fn still_open(after: &[Report], scope: Scope) -> Vec<&'static str> {
    let mut open: Vec<&'static str> = after
        .iter()
        .filter(|r| matches!(r.status, Status::Differs(_)))
        .map(|r| r.name)
        .collect();
    open.extend(FACTS.iter().copied().filter(|name| !scope.allows(name)));
    open
}

/// Take out of the record of skipped facts ([`crate::pending`]) every fact
/// of `scope` that holds now, keeping every fact `scope` leaves alone, as
/// [`converge_in`] does: for a pass that finds nothing in `scope` to
/// change and so converges nothing.
///
/// # Errors
///
/// Fails when the record cannot be written.
pub fn forget_settled<E: Exec>(m: &Machine<E>, scope: Scope) -> Result<(), Error> {
    crate::pending::keep_only(m, &still_open(&check_in(m, scope), scope))
}

impl Converged {
    /// After the facts: what the machine has of the base set (ADR 0222
    /// decision 3), and which facts stay written down as skipped: those
    /// that still differ, and one this `scope` left alone.
    fn records<E: Exec>(&mut self, m: &Machine<E>, after: &[Report], scope: Scope) {
        let open = still_open(after, scope);
        // The base set the packages were judged against is the machine's
        // own now, unless the packages fact still differs or was not run.
        let settled = scope.allows(PACKAGES)
            && !after
                .iter()
                .any(|r| r.name == PACKAGES && matches!(r.status, Status::Differs(_)));
        if let Err(e) = baseline::remember(m, settled) {
            self.skipped.push(format!(
                "the record of the base set this machine has could not be written: {e}"
            ));
        }
        if let Err(e) = crate::pending::keep_only(m, &open) {
            self.skipped.push(format!(
                "the record of skipped facts could not be written: {e}"
            ));
        }
    }

    /// Fact `name` is left as it was, for `why`: said, and written down
    /// for the next try.
    fn skip<E: Exec>(&mut self, m: &Machine<E>, name: &str, why: &str) {
        let noted = match crate::pending::failed(m, name, why, crate::now_unix()) {
            Ok(()) => "it is tried again at the next update and the next boot".to_owned(),
            Err(e) => format!("it is tried again at the next update (not written down: {e})"),
        };
        self.skipped
            .push(format!("{name}: {why}; left as it was, {noted}"));
    }
}

/// Make fact `name` true.
fn apply<E: Exec>(m: &Machine<E>, name: &str) -> Result<(), Error> {
    match name {
        "cmdline" => converge_cmdline(m),
        "fstrim" => m
            .exec
            .output("systemctl", &["enable", "--quiet", FSTRIM_TIMER])
            .map(drop),
        "modprobe" => converge_modprobe(m),
        "services" => converge_services(m),
        "fallback" => converge_fallback(m),
        "packages" => baseline::add_packages(m),
        "units" => baseline::apply_units(m),
        "configs" => baseline::apply_configs(m),
        _ => converge_display(m),
    }
}

/// The files a fact that is not critical may change, so a failure puts
/// them back ([`Stash`]): the Limine config with Simurvan's record of it
/// and the admin's adopted edit (a write keeps a hand edit first, ADR
/// 0131), the timer's link, the preset and the staged image.
fn touches<E: Exec>(m: &Machine<E>, name: &str) -> Vec<String> {
    let config = [
        format!("{}/{}", limine::ESP, limine::CONFIG),
        format!("{}/{}", limine::ESP, crate::boot_admin::RENDERED),
        format!(
            "{}/{}",
            crate::boot_admin::DROP_IN,
            crate::boot_admin::ADOPTED
        ),
    ];
    match name {
        "cmdline" => config.to_vec(),
        "fstrim" => vec![FSTRIM_WANTS.to_owned()],
        "units" => baseline::unit_paths(m),
        "configs" => baseline::config_paths(m),
        "fallback" => {
            let mut v = config.to_vec();
            v.push(PRESET.to_owned());
            v.push(format!("{}/{FALLBACK_STAGED}", limine::ESP));
            v
        }
        _ => Vec::new(),
    }
}

/// Files as they were before a fact was applied (ADR 0131, a skipped fact
/// is a no-op): each one's bytes, the target of a link, or that it was
/// not there.
struct Stash(Vec<(std::path::PathBuf, Was)>);

enum Was {
    Absent,
    File(Vec<u8>),
    Link(std::path::PathBuf),
}

impl Stash {
    fn take<E: Exec>(m: &Machine<E>, paths: &[String]) -> Result<Self, Error> {
        paths
            .iter()
            .map(|p| {
                let path = m.path(p);
                let was = match std::fs::symlink_metadata(&path) {
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => Was::Absent,
                    Err(e) => return Err(io_err(&path)(e)),
                    Ok(md) if md.file_type().is_symlink() => {
                        Was::Link(std::fs::read_link(&path).map_err(io_err(&path))?)
                    }
                    Ok(_) => Was::File(std::fs::read(&path).map_err(io_err(&path))?),
                };
                Ok((path, was))
            })
            .collect::<Result<_, _>>()
            .map(Self)
    }

    /// Every file as it was; one nothing changed is not written again.
    fn put_back(self) -> Result<(), Error> {
        for (path, was) in self.0 {
            match was {
                Was::Absent => match std::fs::symlink_metadata(&path) {
                    Ok(_) => std::fs::remove_file(&path).map_err(io_err(&path))?,
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
                    Err(e) => return Err(io_err(&path)(e)),
                },
                Was::File(bytes) => {
                    if std::fs::read(&path).ok().as_deref() != Some(bytes.as_slice()) {
                        crate::write_atomic(&path, &bytes)?;
                    }
                }
                Was::Link(target) => {
                    if std::fs::read_link(&path).ok().as_deref() != Some(target.as_path()) {
                        let _ = std::fs::remove_file(&path);
                        std::os::unix::fs::symlink(&target, &path).map_err(io_err(&path))?;
                    }
                }
            }
        }
        Ok(())
    }
}

fn converge_cmdline<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let now = limine::read_config(m)?;
    let mut next = now.clone();
    let want = wanted(m);
    for e in &mut next.entries {
        if e.cmdline
            .split_whitespace()
            .any(|w| RETIRED_PARAMS.contains(&w))
        {
            e.cmdline = current_words(&e.cmdline).join(" ");
        }
        for p in missing_of(&e.cmdline, &want) {
            e.cmdline.push(' ');
            e.cmdline.push_str(&p);
        }
    }
    if next == now {
        return Ok(());
    }
    keep_config_before(m)?;
    limine::write_config(m, &next)
}

/// The config from before this update's facts changed it, kept first: the
/// undo needs it. Kept once: a second fact changing the config in the same
/// update must not replace it with the first one's result. A copy from an
/// update that already ended was removed when this one started.
fn keep_config_before<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let before = m.path(CONFIG_BEFORE);
    if before.exists() {
        return Ok(());
    }
    if let Some(dir) = before.parent() {
        std::fs::create_dir_all(dir).map_err(io_err(dir))?;
    }
    let live = m.path(limine::ESP).join(limine::CONFIG);
    let text = std::fs::read(&live).map_err(io_err(&live))?;
    crate::write_atomic(&before, &text)
}

/// Simurvan's preset (later kernel upgrades build both images from it),
/// the fallback image built alone ([`FALLBACK_BUILD`]) beside the one in
/// use, checked as the next boot would read it and only then renamed over
/// it, then the fallback entry, made from the current entry with the
/// fallback image in place of its initramfs.
fn converge_fallback<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let preset = m.path(PRESET);
    if std::fs::read_to_string(&preset).ok().as_deref() != Some(FALLBACK_PRESET) {
        crate::write_atomic(&preset, FALLBACK_PRESET.as_bytes())?;
    }
    let esp = m.path(limine::ESP);
    let staged = esp.join(FALLBACK_STAGED);
    // One a build cut off by a crash left: never renamed over, rebuilt.
    let _ = std::fs::remove_file(&staged);
    let built = m.exec.output("mkinitcpio", &FALLBACK_BUILD).and_then(|_| {
        if !std::fs::metadata(&staged).is_ok_and(|md| md.is_file() && md.len() > 0) {
            return Err(Error::Invalid(format!(
                "mkinitcpio wrote no fallback image at {}",
                staged.display()
            )));
        }
        fallback_image_status(m, &staged).map_err(Error::Invalid)
    });
    if let Err(e) = built {
        let _ = std::fs::remove_file(&staged);
        return Err(e);
    }
    let image = esp.join(FALLBACK_IMAGE);
    std::fs::rename(&staged, &image).map_err(io_err(&image))?;
    crate::settle_rename(&image).map_err(io_err(&image))?;
    let now = limine::read_config(m)?;
    if now.entry(limine::Own::Fallback).is_some() {
        let mut next = now.clone();
        for e in &mut next.entries {
            if e.own == limine::Own::Fallback
                && let Some(last) = e.modules.last_mut()
            {
                FALLBACK_IMAGE.clone_into(last);
            }
        }
        if next == now {
            return Ok(());
        }
        keep_config_before(m)?;
        return limine::write_config(m, &next);
    }
    let current = now.entry(limine::Own::Current).ok_or_else(|| {
        Error::Invalid(format!(
            "{} has no `{}` entry",
            limine::CONFIG,
            limine::Own::Current
        ))
    })?;
    let mut modules = current.modules.clone();
    match modules.last_mut() {
        Some(last) => FALLBACK_IMAGE.clone_into(last),
        None => modules.push(FALLBACK_IMAGE.to_owned()),
    }
    let entry = limine::Entry {
        own: limine::Own::Fallback,
        kernel: current.kernel.clone(),
        modules,
        cmdline: current.cmdline.clone(),
        extra: Vec::new(),
    };
    let mut next = now.clone();
    next.entries.push(entry);
    keep_config_before(m)?;
    limine::write_config(m, &next)
}

/// After the fallback fact failed: its entry goes off the menu when the
/// image it boots no longer fits (ADR 0131: a skipped fact never leaves an
/// entry that pairs a kernel with an initramfs it cannot boot), that is
/// when the image is gone, cannot be read, or was built for another kernel
/// than the one the entry starts (a kernel upgrade whose own build of it
/// failed). Returns why it went, or `None` when it stays.
fn drop_unfit_fallback_entry<E: Exec>(m: &Machine<E>) -> Result<Option<String>, Error> {
    if !limine::configured(m) {
        return Ok(None);
    }
    let now = limine::read_config(m)?;
    if now.entry(limine::Own::Fallback).is_none() {
        return Ok(None);
    }
    let image = m.path(limine::ESP).join(FALLBACK_IMAGE);
    let unfit = if image.is_file() {
        match m
            .exec
            .output("lsinitcpio", &["-l", &image.to_string_lossy()])
        {
            Ok(listing) => kernel_mismatch(m, &listing),
            Err(e) => Some(format!("its image cannot be read ({e})")),
        }
    } else {
        Some("its image is gone".to_owned())
    };
    let Some(why) = unfit else {
        return Ok(None);
    };
    let mut next = now.clone();
    next.entries.retain(|e| e.own != limine::Own::Fallback);
    keep_config_before(m)?;
    limine::write_config(m, &next)?;
    Ok(Some(why))
}

/// The release whose modules an initramfs `listing` (`lsinitcpio -l`)
/// carries: `usr/lib/modules/<release>/...`.
fn image_release(listing: &str) -> Option<&str> {
    listing.lines().find_map(|l| {
        l.trim()
            .strip_prefix("usr/lib/modules/")?
            .split('/')
            .next()
            .filter(|r| !r.is_empty())
    })
}

/// Why an image with `listing` does not fit the kernel the fallback entry
/// starts, when both releases can be told and differ.
fn kernel_mismatch<E: Exec>(m: &Machine<E>, listing: &str) -> Option<String> {
    let kernel = crate::modules::kernel_release(m, &m.path("/boot/vmlinuz-linux"))?;
    let image = image_release(listing)?;
    (image != kernel).then(|| {
        format!("the fallback image carries the modules of kernel {image}, not of {kernel}, the kernel it boots with")
    })
}

/// The update is being undone: put back the Limine config [`converge`]
/// replaced. Nothing to do when it changed none.
///
/// # Errors
///
/// Fails when the kept config cannot be written back; it stays, so a later
/// recovery tries again.
pub fn restore_config<E: Exec>(m: &Machine<E>) -> Result<bool, Error> {
    let before = m.path(CONFIG_BEFORE);
    let Ok(text) = std::fs::read(&before) else {
        return Ok(false);
    };
    let live = m.path(limine::ESP).join(limine::CONFIG);
    crate::write_atomic(&live, &text)?;
    let back = std::fs::read(&live).map_err(io_err(&live))?;
    if back != text {
        return Err(Error::Invalid(format!(
            "{} reads back different from the config it was put back to",
            live.display()
        )));
    }
    // Simurvan's own write, so not taken for a hand edit (ADR 0131). Not
    // recorded, the config would only be read as edited once more, and the
    // admin's part it holds is the one the undone root's drop-ins have.
    if let Ok(text) = String::from_utf8(back) {
        let _ = crate::boot_admin::record_written(m, &text);
    }
    // The config is back, so the undo does not fail over its copy: one
    // that cannot be removed now is that same config (an undo run again
    // writes it once more, which changes nothing), and the next update
    // names it and refuses to start until it is gone (see [`forget`]).
    let _ = forget(m);
    Ok(true)
}

/// After a rollback made `restored` (the snapshot's copy, at a path on this
/// machine) the root of the next boot: the command line facts are made to
/// follow that root's records (audit SYS-04). The records live in `@`, so
/// a rollback brings back the snapshot's (ADR 0046); the Limine config is
/// on the EFI partition, which no snapshot sees, so without this a
/// `nomodeset` the display fallback added after the snapshot stayed on
/// every entry while the restored root had no record of it (and `simurvan
/// state` said the display holds), and a driver's argument stayed for a
/// driver the restored root does not have.
///
/// Only parameters a record names are touched, as [`converge`] would on
/// the restored root, plus taking out what the running root's records put
/// there and the restored root's do not: [`display::PARAM`] when either
/// record says Simurvan added it and the restored root does not want the
/// fallback, and the running root's [`hardware_params`] the restored root
/// does not have. [`CMDLINE_PARAMS`] and the admin's own are left as they
/// are. The admin's part is the restored root's drop-ins, written even
/// when no parameter changes (ADR 0131 d9; audit RX-SY-4). Returns whether
/// the config changed.
///
/// # Errors
///
/// Fails when the config cannot be read or written; the config is then
/// as it was.
pub fn after_rollback<E: Exec>(m: &Machine<E>, restored: &std::path::Path) -> Result<bool, Error> {
    after_rollback_from(m, &m.root, restored)
}

/// [`after_rollback`] when the root the rollback replaced is not the
/// running one: `previous` is where it is now (`@.broken-…` at the btrfs
/// top level), as when a rollback cut off is finished at the next boot,
/// from the restored root (ADR 0094). The EFI partition is `m`'s.
///
/// # Errors
///
/// As [`after_rollback`].
pub fn after_rollback_from<E: Exec>(
    m: &Machine<E>,
    previous: &std::path::Path,
    restored: &std::path::Path,
) -> Result<bool, Error> {
    if !limine::configured(m) {
        return Ok(false);
    }
    let next_root = Machine {
        root: restored.to_owned(),
        exec: &m.exec,
        arch: m.arch,
    };
    let prev_root = Machine {
        root: previous.to_owned(),
        exec: &m.exec,
        arch: m.arch,
    };
    let (was, will) = (display::read(&prev_root), display::read(&next_root));
    let fallback = will
        .as_ref()
        .is_some_and(|r| r.want == display::Want::Fallback);
    let simurvans = |r: &Option<display::Record>| r.as_ref().is_some_and(|r| r.added);
    let drop_display = !fallback && (simurvans(&was) || simurvans(&will));
    let wanted_hw = hardware_params(&next_root);
    let gone_hw: Vec<String> = hardware_params(&prev_root)
        .into_iter()
        .filter(|p| !wanted_hw.contains(p))
        .collect();

    let now = limine::read_config(m)?;
    let mut next = now.clone();
    for e in &mut next.entries {
        let mut words: Vec<String> = e
            .cmdline
            .split_whitespace()
            .filter(|w| !gone_hw.iter().any(|g| g == w))
            .filter(|w| !(drop_display && *w == display::PARAM))
            .map(str::to_owned)
            .collect();
        let kept = words.join(" ");
        words.extend(missing_of(&kept, &wanted_hw));
        if fallback && !display::has_param(&kept) {
            words.push(display::PARAM.to_owned());
        }
        // An entry nothing changed in keeps its text exactly.
        if words
            .iter()
            .map(String::as_str)
            .ne(e.cmdline.split_whitespace())
        {
            e.cmdline = words.join(" ");
        }
    }
    // The admin's part rolls back with its root (ADR 0131 d9): the restored
    // root's drop-ins, even when no argument changes. Drop-ins that cannot
    // be read are left to the write that needs them, which names the file.
    let admin_differs = crate::boot_admin::from_drop_ins(&next_root).is_ok_and(|a| a != now.admin);
    if next == now && !admin_differs {
        return Ok(false);
    }
    limine::write_config_for(m, &next, restored)?;
    Ok(true)
}

/// The update is kept, undone, or never changed the config: the copy from
/// before is not needed. [`keep_config_before`] never replaces a copy, so
/// one left behind would be what a later update's undo writes back: the
/// next update removes it before its snapshot and refuses to start while it
/// cannot (audit SYS-17).
///
/// # Errors
///
/// Fails when the copy is there and cannot be removed.
pub fn forget<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let before = m.path(CONFIG_BEFORE);
    match std::fs::remove_file(&before) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(Error::Invalid(format!(
            "{} is the Limine config from before an earlier update and cannot be removed ({e}); an undo would write that older config back over {}. Remove it by hand, then run the update again",
            before.display(),
            limine::CONFIG
        ))),
        _ => Ok(()),
    }
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::fake::Script;
    use std::path::Path;

    const CMD: &str = "root=UUID=r rw rootflags=subvol=@ quiet splash";

    fn machine(r: &Path, s: Script) -> Machine<Script> {
        Machine {
            root: r.to_owned(),
            exec: s,
            arch: crate::Arch::X86_64,
        }
    }

    /// An ESP with the standard config at `cmdline`, `/proc/cmdline` as
    /// `running`, and fstrim.timer installed, enabled or not.
    fn setup(cmdline: &str, running: &str, enabled: bool) -> Option<tempfile::TempDir> {
        let t = tempfile::tempdir().ok()?;
        crate::boot::tests::write_boot(t.path(), "k6.17");
        let files = crate::limine::KernelFiles::arch_linux(Some("amd-ucode.img"));
        let esp = t.path().join("boot");
        for slot in [crate::limine::SLOT_A, crate::limine::SLOT_B] {
            crate::limine::fill_slot(&esp, slot, &esp, &files).ok()?;
        }
        let m = machine(t.path(), Script::default());
        crate::limine::write_config(&m, &crate::limine::standard(&files, cmdline)).ok()?;
        std::fs::create_dir_all(t.path().join("proc")).ok()?;
        std::fs::write(t.path().join("proc/cmdline"), format!("{running}\n")).ok()?;
        let unit = t.path().join(FSTRIM_UNIT.trim_start_matches('/'));
        std::fs::create_dir_all(unit.parent()?).ok()?;
        std::fs::write(&unit, "[Timer]\n").ok()?;
        if enabled {
            enable(t.path());
        }
        Some(t)
    }

    fn enable(root: &Path) {
        let wants = root.join(FSTRIM_WANTS.trim_start_matches('/'));
        let _ = std::fs::create_dir_all(wants.parent().unwrap_or(root));
        let _ = std::os::unix::fs::symlink(FSTRIM_UNIT, wants);
    }

    fn status<E: Exec>(m: &Machine<E>, name: &str) -> Option<Status> {
        check(m)
            .into_iter()
            .find(|r| r.name == name)
            .map(|r| r.status)
    }

    fn all_entries_have(m: &Machine<Script>, p: &str) -> bool {
        crate::limine::read_config(m).is_ok_and(|c| {
            c.entries
                .iter()
                .all(|e| e.cmdline.split_whitespace().any(|w| w == p))
        })
    }

    #[test]
    fn a_machine_installed_with_everything_holds() {
        let full = format!("{CMD} {}", CMDLINE_PARAMS.join(" "));
        let t = setup(&full, &full, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        assert_eq!(status(&m, "cmdline"), Some(Status::Holds));
        assert_eq!(status(&m, "fstrim"), Some(Status::Holds));
        assert_eq!(converge(&m).map(|c| c.changed).ok(), Some(Vec::new()));
        assert!(!m.path(CONFIG_BEFORE).exists());
    }

    /// A machine installed before ADR 0070 has ADR 0040's night in every
    /// entry; those values are Simurvan's own, so the update moves them to
    /// Zafaran night instead of keeping them as the admin's.
    #[test]
    fn an_older_night_is_moved_to_zafaran_night() {
        let old =
            "fbcon=nodefer initramfs_async=0 vt.default_red=10 vt.default_grn=16 vt.default_blu=39";
        let full = format!("{CMD} {old}");
        let t = setup(&full, &full, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        assert!(
            matches!(status(&m, "cmdline"), Some(Status::Differs(ref w)) if w.contains("vt.default_red=26")),
            "{:?}",
            status(&m, "cmdline")
        );
        assert_eq!(
            converge(&m).map(|c| c.changed).map(|d| d.len()).ok(),
            Some(1)
        );
        for p in CMDLINE_PARAMS {
            assert!(all_entries_have(&m, p), "{p}");
        }
        for p in [
            "vt.default_red=10",
            "vt.default_grn=16",
            "vt.default_blu=39",
        ] {
            assert!(
                crate::limine::read_config(&m).is_ok_and(|c| c
                    .entries
                    .iter()
                    .all(|e| !e.cmdline.split_whitespace().any(|w| w == p))),
                "{p} is still there"
            );
        }
        // An admin's own night is still the admin's.
        assert_eq!(
            overridden("vt.default_red=1 vt.default_grn=16"),
            vec!["vt.default_red=1".to_owned()]
        );
    }

    /// A user's `simurvan state` (or doctor) cannot read the EFI partition
    /// (mounted `dmask=0077`): the Limine facts are unchecked, never
    /// "kept: not booted by Limine", and the update has nothing to do.
    #[test]
    fn a_limine_config_only_root_can_read_is_unchecked_not_kept() {
        use std::os::unix::fs::PermissionsExt;
        let full = format!("{CMD} {}", CMDLINE_PARAMS.join(" "));
        let t = setup(&full, &full, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        let esp = m.path(limine::ESP);
        assert!(std::fs::set_permissions(&esp, std::fs::Permissions::from_mode(0o000)).is_ok());
        let readable = std::fs::read_dir(&esp).is_ok();
        let got = status(&m, "cmdline");
        let fallback = status(&m, "fallback");
        assert!(std::fs::set_permissions(&esp, std::fs::Permissions::from_mode(0o755)).is_ok());
        if readable {
            return; // run as root: the mode stops nothing
        }
        assert!(
            matches!(got, Some(Status::Unchecked(ref w)) if w.contains("only root")),
            "{got:?}"
        );
        assert!(
            matches!(fallback, Some(Status::Unchecked(_))),
            "{fallback:?}"
        );
    }

    #[test]
    fn an_older_machine_gets_the_parameter_in_every_entry_and_the_timer() {
        let t = setup(CMD, CMD, false);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(
            t.path(),
            Script::default().effect(
                "systemctl enable --quiet fstrim.timer",
                {
                    let r = t.path().to_owned();
                    move || enable(&r)
                },
                crate::fake::Reply::Out(String::new()),
            ),
        );
        let before = std::fs::read_to_string(t.path().join("boot/limine/limine.conf")).ok();
        assert!(matches!(status(&m, "cmdline"), Some(Status::Differs(_))));
        assert!(matches!(status(&m, "fstrim"), Some(Status::Differs(_))));
        let done = converge(&m).map(|c| c.changed).ok();
        assert_eq!(done.as_ref().map(Vec::len), Some(2));
        for p in CMDLINE_PARAMS {
            assert!(all_entries_have(&m, p), "{p}");
        }
        // The trial entry keeps its own arguments, before ours.
        assert!(crate::limine::read_config(&m).is_ok_and(|c| {
            c.entry(crate::limine::Own::Trial)
                .is_some_and(|e| e.cmdline.contains(crate::limine::TRIAL_ARGS))
        }));
        assert_eq!(std::fs::read_to_string(m.path(CONFIG_BEFORE)).ok(), before);
        // On disk, not running yet.
        assert!(matches!(status(&m, "cmdline"), Some(Status::Reboot(_))));
        assert_eq!(status(&m, "fstrim"), Some(Status::Holds));
        assert!(m.exec.done());
    }

    /// The install's record with one row left for the first boot (ADR
    /// 0045), NVIDIA's, and one applied; `installed` in pacman's database.
    fn hardware_record(root: &Path, installed: &[&str]) {
        let rec = root.join(HARDWARE_RECORD.trim_start_matches('/'));
        let _ = std::fs::create_dir_all(rec.parent().unwrap_or(root));
        let _ = std::fs::write(
            &rec,
            r#"{"format":4,"rows":[
              {"row":"intel-gpu","status":"applied","later":false,"packages":["intel-media-driver"],"nonfree":[],"cmdline":["i915.x=1"]},
              {"row":"nvidia-turing-and-newer","status":"pending","later":true,"packages":["nvidia-open","nvidia-utils"],"nonfree":[],"cmdline":["nvidia_drm.fbdev=1","nvidia_drm.modeset=1"]},
              {"row":"own","status":"pending","later":false,"packages":["x"],"nonfree":[],"cmdline":["own.y=1"]}]}"#,
        );
        for n in installed {
            let d = root.join(format!("var/lib/pacman/local/{n}-1-1"));
            let _ = std::fs::create_dir_all(&d);
            let _ = std::fs::write(d.join("desc"), format!("%NAME%\n{n}\n\n%VERSION%\n1-1\n"));
        }
    }

    #[test]
    fn a_row_left_for_the_first_boot_gets_its_arguments_once_its_driver_is_installed() {
        let full = full_cmdline();
        let t = setup(&full, &full, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        // Waiting: its driver is not installed, so no argument for it.
        hardware_record(t.path(), &["nvidia-open"]);
        assert_eq!(hardware_params(&m), Vec::<String>::new());
        assert_eq!(status(&m, "cmdline"), Some(Status::Holds));
        assert_eq!(converge(&m).map(|c| c.changed).ok(), Some(Vec::new()));
        // simurvan-hardware-later installed it: the same update writes the
        // row's arguments, in every entry, and nothing of the other rows.
        hardware_record(t.path(), &["nvidia-open", "nvidia-utils"]);
        assert_eq!(
            hardware_params(&m),
            ["nvidia_drm.fbdev=1", "nvidia_drm.modeset=1"]
        );
        assert!(matches!(status(&m, "cmdline"), Some(Status::Differs(_))));
        // A row's driver argument missing can leave the screen black at the
        // next boot: critical, so its failure undoes the update (ADR 0131).
        let critical = |m: &Machine<Script>, name: &str| {
            check(m).iter().find(|r| r.name == name).map(|r| r.critical)
        };
        assert_eq!(critical(&m, "cmdline"), Some(true));
        assert_eq!(critical(&m, "fstrim"), Some(false));
        assert_eq!(critical(&m, "fallback"), Some(false));
        for name in ["modprobe", "services", "display"] {
            assert_eq!(critical(&m, name), Some(true), "{name}");
        }
        assert_eq!(
            converge(&m).map(|c| c.changed).ok().map(|d| d.len()),
            Some(1)
        );
        assert_eq!(
            critical(&m, "cmdline"),
            Some(false),
            "Simurvan's own are not"
        );
        for p in ["nvidia_drm.fbdev=1", "nvidia_drm.modeset=1"] {
            assert!(all_entries_have(&m, p), "{p}");
        }
        assert!(!all_entries_have(&m, "i915.x=1") && !all_entries_have(&m, "own.y=1"));
        assert!(matches!(status(&m, "cmdline"), Some(Status::Reboot(_))));
        assert_eq!(
            converge(&m).map(|c| c.changed).ok(),
            Some(Vec::new()),
            "once"
        );
        // No record, or one that is not JSON: nothing beyond Simurvan's own.
        let _ = std::fs::write(m.path(HARDWARE_RECORD), "not json");
        assert_eq!(hardware_params(&m), Vec::<String>::new());
    }

    /// The record with Intel's thermald row applied by the install and a
    /// row left for later (ADR 0045) or found at boot (ADR 0046) that gives
    /// a package, a service and a module line; `installed` in pacman's
    /// database, with the units of the installed packages.
    fn later_row_record(root: &Path, installed: &[&str]) {
        let rec = root.join(HARDWARE_RECORD.trim_start_matches('/'));
        let _ = std::fs::create_dir_all(rec.parent().unwrap_or(root));
        let _ = std::fs::write(
            &rec,
            r#"{"format":4,"rows":[
              {"row":"applied-one","reason":"r","status":"applied","later":false,"packages":["a"],"nonfree":[],"cmdline":[],"modprobe":["options a x=1"],"services":["a.service"]},
              {"row":"later-one","reason":"Later\n  one","status":"pending","later":true,"found":"boot","packages":["thermald"],"nonfree":[],"cmdline":[],"modprobe":["options thermal y=1"],"services":["thermald.service"]}]}"#,
        );
        for n in installed {
            let d = root.join(format!("var/lib/pacman/local/{n}-1-1"));
            let _ = std::fs::create_dir_all(&d);
            let _ = std::fs::write(d.join("desc"), format!("%NAME%\n{n}\n\n%VERSION%\n1-1\n"));
            let u = root.join(format!("usr/lib/systemd/system/{n}.service"));
            let _ = std::fs::create_dir_all(u.parent().unwrap_or(root));
            let _ = std::fs::write(
                &u,
                "[Service]\nExecStart=/x\n[Install]\nWantedBy=multi-user.target\n",
            );
        }
    }

    fn enable_unit(root: &Path, unit: &str) -> impl Fn() + 'static {
        let w = root.join("etc/systemd/system/multi-user.target.wants");
        let unit = unit.to_owned();
        move || {
            let _ = std::fs::create_dir_all(&w);
            let _ = std::os::unix::fs::symlink(
                format!("/usr/lib/systemd/system/{unit}"),
                w.join(&unit),
            );
        }
    }

    /// The install's file, for the applied row alone.
    const APPLIED_MODPROBE: &str = "# Generated by Simurvan from the hardware plan (ADR 0042).\n\
         # Not for editing: it is written again from the table. Why each line is\n\
         # here: /var/lib/simurvan/hardware-plan.json, and\n\
         # /usr/share/simurvan/config/hardware.toml for the rows.\n\
         \n# applied-one: r\noptions a x=1\n";

    #[test]
    fn a_later_row_gets_its_services_and_module_lines_once_its_packages_are_installed() {
        let full = full_cmdline();
        let t = setup(&full, &full, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let r = t.path();
        // As the install left it: the applied row's file and service.
        later_row_record(r, &["a"]);
        let conf = r.join(hardware_rows::MODPROBE.trim_start_matches('/'));
        let _ = std::fs::create_dir_all(conf.parent().unwrap_or(r));
        let _ = std::fs::write(&conf, APPLIED_MODPROBE);
        enable_unit(r, "a.service")();
        let m = machine(r, Script::default());
        assert_eq!(status(&m, "modprobe"), Some(Status::Holds));
        assert_eq!(status(&m, "services"), Some(Status::Holds));
        assert_eq!(converge(&m).map(|c| c.changed).ok(), Some(Vec::new()));
        // thermald installed (by simurvan-hardware-later's update): the same
        // update enables its service and writes its lines, then builds the
        // boot images again so the initramfs carries them.
        later_row_record(r, &["a", "thermald"]);
        let m = machine(
            r,
            Script::default().out("mkinitcpio -P", "").effect(
                "systemctl enable --quiet thermald.service",
                enable_unit(r, "thermald.service"),
                crate::fake::Reply::Out(String::new()),
            ),
        );
        assert!(
            matches!(status(&m, "modprobe"), Some(Status::Differs(w)) if w.contains("later-one"))
        );
        assert_eq!(
            status(&m, "services"),
            Some(Status::Differs(
                "thermald.service of the hardware plan not enabled".into()
            ))
        );
        let done = converge(&m).map(|c| c.changed);
        assert!(
            done.as_ref().is_ok_and(|d| d.len() == 2
                && d[0].starts_with("modprobe:")
                && d[1].starts_with("services:")),
            "{done:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(
            std::fs::read_to_string(&conf).ok().as_deref(),
            Some(
                format!("{APPLIED_MODPROBE}\n# later-one: Later one\noptions thermal y=1\n")
                    .as_str()
            )
        );
        assert!(hardware_rows::unit_enabled(r, "thermald.service"));
        // Once: the next update changes nothing and runs nothing.
        let m = machine(r, Script::default());
        assert_eq!(converge(&m).map(|c| c.changed).ok(), Some(Vec::new()));
    }

    #[test]
    fn the_admins_module_file_a_masked_service_and_a_missing_unit_are_left_alone() {
        let full = full_cmdline();
        let t = setup(&full, &full, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let r = t.path();
        later_row_record(r, &["a", "thermald"]);
        let conf = r.join(hardware_rows::MODPROBE.trim_start_matches('/'));
        let _ = std::fs::create_dir_all(conf.parent().unwrap_or(r));
        let _ = std::fs::write(&conf, "options thermal y=2\n");
        let unit = r.join("etc/systemd/system/thermald.service");
        let _ = std::fs::create_dir_all(unit.parent().unwrap_or(r));
        assert!(std::os::unix::fs::symlink("/dev/null", &unit).is_ok());
        let m = machine(r, Script::default());
        assert!(matches!(status(&m, "modprobe"), Some(Status::Kept(_))));
        assert_eq!(
            status(&m, "services"),
            Some(Status::Kept("masked by the admin: thermald.service".into()))
        );
        assert_eq!(converge(&m).map(|c| c.changed).ok(), Some(Vec::new()));
        assert_eq!(
            std::fs::read_to_string(&conf).ok().as_deref(),
            Some("options thermal y=2\n")
        );
        // No unit file at all: nothing to enable, as at install.
        let _ = std::fs::remove_file(&unit);
        let _ = std::fs::remove_file(r.join("usr/lib/systemd/system/thermald.service"));
        assert_eq!(status(&m, "services"), Some(Status::Holds));
        // No record, or a broken one: nothing of the hardware is touched.
        let _ = std::fs::write(m.path(HARDWARE_RECORD), "not json");
        assert_eq!(status(&m, "modprobe"), Some(Status::Holds));
        assert_eq!(status(&m, "services"), Some(Status::Holds));
        let _ = std::fs::remove_file(m.path(HARDWARE_RECORD));
        assert_eq!(converge(&m).map(|c| c.changed).ok(), Some(Vec::new()));
    }

    #[test]
    fn a_failed_initramfs_build_fails_the_convergence() {
        let full = full_cmdline();
        let t = setup(&full, &full, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        later_row_record(t.path(), &["thermald"]);
        let m = machine(
            t.path(),
            Script::default().fail("mkinitcpio -P", "==> ERROR: no space"),
        );
        assert!(
            converge(&m).map(|c| c.changed).is_err(),
            "the update is undone"
        );
        assert!(m.exec.done());
    }

    #[test]
    fn converging_twice_changes_nothing_the_second_time() {
        let t = setup(CMD, CMD, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        assert_eq!(
            converge(&m).map(|c| c.changed).ok().map(|d| d.len()),
            Some(1)
        );
        let once = std::fs::read_to_string(t.path().join("boot/limine/limine.conf")).ok();
        assert_eq!(converge(&m).map(|c| c.changed).ok(), Some(Vec::new()));
        let twice = std::fs::read_to_string(t.path().join("boot/limine/limine.conf")).ok();
        assert_eq!(once, twice);
    }

    #[test]
    fn the_admins_value_for_the_same_key_is_kept() {
        let ours = CMDLINE_PARAMS
            .join(" ")
            .replace("fbcon=nodefer", "fbcon=map:1");
        let mine = format!("{CMD} {ours}");
        let t = setup(&mine, &mine, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        assert_eq!(
            status(&m, "cmdline"),
            Some(Status::Kept("set by the admin: fbcon=map:1".into()))
        );
        assert_eq!(converge(&m).map(|c| c.changed).ok(), Some(Vec::new()));
        assert!(!all_entries_have(&m, "fbcon=nodefer"));
    }

    #[test]
    fn a_masked_timer_is_the_admins() {
        let full = format!("{CMD} {}", CMDLINE_PARAMS.join(" "));
        let t = setup(&full, &full, false);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let admin = t.path().join(FSTRIM_ADMIN.trim_start_matches('/'));
        assert!(std::fs::create_dir_all(admin.parent().unwrap_or(t.path())).is_ok());
        assert!(std::os::unix::fs::symlink("/dev/null", &admin).is_ok());
        let m = machine(t.path(), Script::default());
        assert!(matches!(status(&m, "fstrim"), Some(Status::Kept(_))));
        assert_eq!(converge(&m).map(|c| c.changed).ok(), Some(Vec::new()));
    }

    /// Audit SY-8: the weekly TRIM timer that cannot be enabled is left as
    /// it was and written down, and the convergence goes on (ADR 0131).
    #[test]
    fn a_failing_enable_of_the_timer_is_skipped_and_written_down() {
        let full = format!("{CMD} {}", CMDLINE_PARAMS.join(" "));
        let t = setup(&full, &full, false);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(
            t.path(),
            Script::default().fail("systemctl enable --quiet fstrim.timer", "no"),
        );
        let got = converge(&m);
        assert!(
            got.as_ref().is_ok_and(|c| c.changed.is_empty()
                && c.skipped.len() == 1
                && c.skipped[0].starts_with("fstrim: ")),
            "{got:?}"
        );
        assert_eq!(crate::pending::read(&m).len(), 1);
        // It holds once the admin enables it: the record forgets it.
        enable(t.path());
        let m = machine(t.path(), Script::default());
        assert_eq!(converge(&m).ok(), Some(Converged::default()));
        assert_eq!(crate::pending::read(&m), Vec::new());
    }

    #[test]
    fn the_undo_puts_the_config_back_and_forgets_it() {
        let t = setup(CMD, CMD, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        let conf = t.path().join("boot/limine/limine.conf");
        let before = std::fs::read_to_string(&conf).ok();
        assert!(converge(&m).map(|c| c.changed).is_ok());
        assert_ne!(std::fs::read_to_string(&conf).ok(), before);
        assert_eq!(restore_config(&m).ok(), Some(true));
        assert_eq!(std::fs::read_to_string(&conf).ok(), before);
        assert!(!m.path(CONFIG_BEFORE).exists());
        assert_eq!(restore_config(&m).ok(), Some(false));
    }

    #[test]
    fn a_machine_without_limine_is_left_to_its_loader() {
        let t = tempfile::tempdir().ok();
        assert!(t.is_some(), "temp dir");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        assert!(matches!(status(&m, "cmdline"), Some(Status::Kept(_))));
        assert!(matches!(status(&m, "fstrim"), Some(Status::Kept(_))));
        assert_eq!(converge(&m).map(|c| c.changed).ok(), Some(Vec::new()));
    }

    const FINDMNT: &str = "findmnt -n -o SOURCE,FSTYPE,OPTIONS --mountpoint /boot";
    const DF: &str = "df -B1 --output=avail /boot";
    /// mkinitcpio 42's template, as `linux` gets it.
    const TEMPLATE: &str = "# mkinitcpio preset file for the '%PKGBASE%' package\n\nALL_kver=\"/boot/vmlinuz-%PKGBASE%\"\n\nPRESETS=('default')\n\ndefault_image=\"/boot/initramfs-%PKGBASE%.img\"\n";
    const BOCHS: &str = "usr/lib/modules/7.3.6-arch1-1/kernel/drivers/gpu/drm/tiny/bochs.ko.zst\n";

    /// A machine installed before the fallback came back: every other fact
    /// holds, the Limine config has no fallback entry and the ESP no
    /// fallback image, the preset is `preset` (mkinitcpio's own when
    /// `None`), and its only GPU is QEMU's standard VGA (bochs).
    fn setup_fallback(cmdline: &str, preset: Option<&str>) -> Option<tempfile::TempDir> {
        let t = setup(cmdline, cmdline, true)?;
        let r = t.path();
        let mut files = crate::limine::KernelFiles::arch_linux(Some("amd-ucode.img"));
        files.fallback_initramfs = None;
        let m = machine(r, Script::default());
        crate::limine::write_config(&m, &crate::limine::standard(&files, cmdline)).ok()?;
        std::fs::remove_file(r.join("boot").join(FALLBACK_IMAGE)).ok()?;
        let template = r.join(PRESET_TEMPLATE.trim_start_matches('/'));
        std::fs::create_dir_all(template.parent()?).ok()?;
        std::fs::write(&template, TEMPLATE).ok()?;
        let stock = TEMPLATE.replace("%PKGBASE%", "linux");
        let at = r.join(PRESET.trim_start_matches('/'));
        std::fs::create_dir_all(at.parent()?).ok()?;
        std::fs::write(&at, preset.unwrap_or(&stock)).ok()?;
        let dev = r.join("sys/devices/pci0000:00/0000:00:01.0");
        std::fs::create_dir_all(&dev).ok()?;
        std::fs::write(dev.join("class"), "0x030000\n").ok()?;
        let drv = r.join("sys/bus/pci/drivers/bochs-drm");
        std::fs::create_dir_all(&drv).ok()?;
        std::fs::create_dir_all(r.join("sys/module/bochs")).ok()?;
        std::os::unix::fs::symlink(r.join("sys/module/bochs"), drv.join("module")).ok()?;
        std::os::unix::fs::symlink(&drv, dev.join("driver")).ok()?;
        std::fs::create_dir_all(r.join("sys/bus/pci/devices")).ok()?;
        std::os::unix::fs::symlink(&dev, r.join("sys/bus/pci/devices/0000:00:01.0")).ok()?;
        Some(t)
    }

    fn display_record(m: &Machine<Script>, want: display::Want, added: bool) {
        let rec = display::Record {
            want,
            cause: display::Cause::GlesBelow3,
            gpu: "i915 0x8086".into(),
            since: 1,
            added,
        };
        assert!(display::write(m, &rec).is_ok(), "record written");
    }

    #[test]
    fn the_display_fallback_is_put_on_every_entry_and_taken_out_again() {
        let full = full_cmdline();
        let t = setup(&full, &full, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        assert_eq!(status(&m, "display"), Some(Status::Holds), "no record");
        display_record(&m, display::Want::Fallback, false);
        assert!(
            matches!(status(&m, "display"), Some(Status::Differs(w)) if w.contains("OpenGL ES 3.0") && w.contains("nomodeset"))
        );
        assert!(converge(&m).map(|c| c.changed).is_ok());
        assert!(all_entries_have(&m, display::PARAM));
        assert!(m.path(CONFIG_BEFORE).is_file(), "kept for the undo");
        assert_eq!(display::read(&m).map(|r| r.added), Some(true));
        assert!(matches!(status(&m, "display"), Some(Status::Reboot(_))));
        let _ = std::fs::write(m.path("/proc/cmdline"), format!("{full} nomodeset\n"));
        assert_eq!(status(&m, "display"), Some(Status::Holds));
        assert_eq!(
            converge(&m).map(|c| c.changed).ok(),
            Some(Vec::new()),
            "twice changes nothing"
        );

        // display-retry: the driver again, the word taken out of every entry.
        display_record(&m, display::Want::Driver, true);
        assert!(matches!(status(&m, "display"), Some(Status::Differs(_))));
        let _ = std::fs::remove_file(m.path(CONFIG_BEFORE));
        assert!(converge(&m).map(|c| c.changed).is_ok());
        let none = crate::limine::read_config(&m)
            .is_ok_and(|c| c.entries.iter().all(|e| !display::has_param(&e.cmdline)));
        assert!(none, "nomodeset taken out");
        assert!(all_entries_have(&m, "fbcon=nodefer"), "the rest kept");
        assert!(matches!(status(&m, "display"), Some(Status::Reboot(_))));
        let _ = std::fs::write(m.path("/proc/cmdline"), format!("{full}\n"));
        assert_eq!(status(&m, "display"), Some(Status::Holds));
    }

    #[test]
    fn an_admins_nomodeset_is_never_taken_out() {
        let full = format!("{} nomodeset", full_cmdline());
        let t = setup(&full, &full, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        display_record(&m, display::Want::Fallback, false);
        assert_eq!(status(&m, "display"), Some(Status::Holds));
        assert_eq!(display::read(&m).map(|r| r.added), Some(false));
        display_record(&m, display::Want::Driver, false);
        assert_eq!(status(&m, "display"), Some(Status::Holds));
        assert!(converge(&m).map(|c| c.changed).is_ok());
        assert!(all_entries_have(&m, display::PARAM));
    }

    #[test]
    fn a_rollback_takes_out_a_drivers_arguments_the_restored_root_has_no_driver_for() {
        // The running root installed NVIDIA's driver after the snapshot, and
        // its update wrote the row's arguments (audit SYS-04).
        let full = format!("{} nvidia_drm.modeset=0", full_cmdline());
        let t = setup(&full, &full, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        hardware_record(t.path(), &["nvidia-open", "nvidia-utils"]);
        // The admin's own value of a key is kept, as converge keeps it.
        assert!(converge(&m).map(|c| c.changed).is_ok());
        assert!(all_entries_have(&m, "nvidia_drm.fbdev=1"));
        assert!(all_entries_have(&m, "nvidia_drm.modeset=0"));
        let restored = tempfile::tempdir().expect("temp dir");
        assert_eq!(after_rollback(&m, restored.path()).ok(), Some(true));
        assert!(!all_entries_have(&m, "nvidia_drm.fbdev=1"));
        assert!(all_entries_have(&m, "nvidia_drm.modeset=0"));
        for p in CMDLINE_PARAMS {
            assert!(all_entries_have(&m, p), "{p}");
        }
        // Once: nothing more to change.
        hardware_record(t.path(), &[]);
        assert_eq!(after_rollback(&m, restored.path()).ok(), Some(false));
        // The way back: the restored root has the driver, so its arguments
        // go on again, before the next update's converge.
        hardware_record(restored.path(), &["nvidia-open", "nvidia-utils"]);
        assert_eq!(after_rollback(&m, restored.path()).ok(), Some(true));
        assert!(all_entries_have(&m, "nvidia_drm.fbdev=1"));
        // The trial entry keeps its own arguments.
        assert!(crate::limine::read_config(&m).is_ok_and(|c| {
            c.entry(crate::limine::Own::Trial)
                .is_some_and(|e| e.cmdline.contains(crate::limine::TRIAL_ARGS))
        }));
    }

    /// The config on the EFI partition as it is now.
    fn esp_config<E: Exec>(m: &Machine<E>) -> String {
        std::fs::read_to_string(m.path(crate::limine::ESP).join(crate::limine::CONFIG))
            .unwrap_or_default()
    }

    /// A drop-in of the admin's in the root at `root`.
    fn drop_in(root: &Path, name: &str, text: &str) {
        let d = root.join(crate::boot_admin::DROP_IN.trim_start_matches('/'));
        let _ = std::fs::create_dir_all(&d);
        let _ = std::fs::write(d.join(name), text);
    }

    #[test]
    fn a_rollback_renders_the_restored_roots_drop_ins_not_the_replaced_ones() {
        // ADR 0131 d9: the admin's part rolls back with its root (audit
        // RX-SY-4). The running root is the one the rollback replaces.
        let full = format!("{} nvidia_drm.modeset=0", full_cmdline());
        let t = setup(&full, &full, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        hardware_record(t.path(), &["nvidia-open", "nvidia-utils"]);
        drop_in(t.path(), "10-mine.conf", "timeout: 9\n");
        assert!(converge(&m).is_ok_and(|c| !c.changed.is_empty()));
        assert!(esp_config(&m).contains("timeout: 9"), "{}", esp_config(&m));
        let restored = tempfile::tempdir().expect("temp dir");
        drop_in(restored.path(), "10-mine.conf", "timeout: 3\n");
        assert_eq!(after_rollback(&m, restored.path()).ok(), Some(true));
        let after = esp_config(&m);
        assert!(!after.contains("timeout: 9"), "{after}");
        assert!(after.contains("timeout: 3"), "{after}");
        assert!(all_entries_have(&m, "nvidia_drm.modeset=0"));
    }

    #[test]
    fn a_rollback_that_changes_no_argument_still_follows_the_restored_roots_drop_ins() {
        let t = setup(&full_cmdline(), &full_cmdline(), true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        drop_in(t.path(), "10-mine.conf", "timeout: 9\n");
        let now = crate::limine::read_config(&m);
        assert!(now.is_ok_and(|c| crate::limine::write_config(&m, &c).is_ok()));
        let restored = tempfile::tempdir().expect("temp dir");
        assert_eq!(after_rollback(&m, restored.path()).ok(), Some(true));
        assert!(!esp_config(&m).contains("timeout: 9"), "{}", esp_config(&m));
        // Once: the restored root's part is on the disk.
        assert_eq!(after_rollback(&m, restored.path()).ok(), Some(false));
    }

    #[test]
    fn a_rollback_keeps_a_nomodeset_simurvan_did_not_add() {
        let full = format!("{} nomodeset", full_cmdline());
        let t = setup(&full, &full, true);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        // The admin's: no record says Simurvan put it there.
        display_record(&m, display::Want::Fallback, false);
        let restored = tempfile::tempdir().expect("temp dir");
        assert_eq!(after_rollback(&m, restored.path()).ok(), Some(false));
        assert!(all_entries_have(&m, display::PARAM));
    }

    fn full_cmdline() -> String {
        format!("{CMD} {}", CMDLINE_PARAMS.join(" "))
    }

    fn lsinitcpio(root: &Path) -> String {
        format!(
            "lsinitcpio -l {}",
            root.join("boot").join(FALLBACK_IMAGE).display()
        )
    }

    /// The check of the image built beside the one in use.
    fn lsinitcpio_staged(root: &Path) -> String {
        format!(
            "lsinitcpio -l {}",
            root.join("boot").join(FALLBACK_STAGED).display()
        )
    }

    /// The fallback image built alone, as a side effect: it appears beside
    /// the one in use, and nothing else in `/boot` changes.
    fn builds(s: Script, root: &Path) -> Script {
        let image = root.join("boot").join(FALLBACK_STAGED);
        s.effect(
            &format!("mkinitcpio {}", FALLBACK_BUILD.join(" ")),
            move || {
                let _ = std::fs::write(&image, "fallback");
            },
            crate::fake::Reply::Out(String::new()),
        )
    }

    #[test]
    fn an_older_machine_gets_the_preset_the_image_and_the_entry() {
        let t = setup_fallback(&full_cmdline(), None);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let r = t.path();
        let before = std::fs::read_to_string(r.join("boot/limine/limine.conf")).ok();
        let script = builds(
            Script::default()
                .out(FINDMNT, "/dev/vda1 vfat rw,relatime")
                .out(DF, "Avail\n900000000\n"),
            r,
        )
        .out(&lsinitcpio_staged(r), BOCHS)
        .out(&lsinitcpio(r), BOCHS)
        .out(&lsinitcpio(r), BOCHS);
        let m = machine(r, script);
        let done = converge(&m).map(|c| c.changed);
        assert_eq!(done.as_ref().map(Vec::len).ok(), Some(1), "{done:?}");
        assert!(
            !r.join("boot").join(FALLBACK_STAGED).exists(),
            "renamed over"
        );
        assert_eq!(
            std::fs::read_to_string(m.path(PRESET)).ok().as_deref(),
            Some(FALLBACK_PRESET)
        );
        let config = crate::limine::read_config(&m).ok();
        let current = config
            .as_ref()
            .and_then(|c| c.entry(crate::limine::Own::Current).cloned());
        let fallback = config
            .as_ref()
            .and_then(|c| c.entry(crate::limine::Own::Fallback).cloned());
        assert_eq!(
            fallback.as_ref().map(|e| e.modules.clone()),
            Some(vec!["amd-ucode.img".to_owned(), FALLBACK_IMAGE.to_owned()])
        );
        assert_eq!(
            fallback.as_ref().map(|e| (&e.kernel, &e.cmdline)),
            current.as_ref().map(|e| (&e.kernel, &e.cmdline))
        );
        // The undo's copy is the config from before.
        assert_eq!(std::fs::read_to_string(m.path(CONFIG_BEFORE)).ok(), before);
        assert_eq!(status(&m, "fallback"), Some(Status::Holds));
        // The default image is the one the packages left.
        assert_eq!(
            std::fs::read_to_string(r.join("boot/initramfs-linux.img")).ok(),
            Some("k6.17".to_owned())
        );
        assert!(m.exec.done());
    }

    #[test]
    fn the_undo_leaves_no_fallback_image_the_update_built() {
        let t = setup_fallback(&full_cmdline(), None);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let r = t.path();
        // The kernel files as the pre snapshot keeps them: no fallback.
        let pre = r.join("pre-snapshot-boot");
        assert!(std::fs::create_dir_all(&pre).is_ok());
        for name in ["vmlinuz-linux", "initramfs-linux.img", "amd-ucode.img"] {
            assert!(
                std::fs::copy(r.join("boot").join(name), pre.join(name)).is_ok(),
                "{name}"
            );
        }
        let conf = r.join("boot/limine/limine.conf");
        let before = std::fs::read_to_string(&conf).ok();
        let script = builds(
            Script::default()
                .out(FINDMNT, "/dev/vda1 vfat rw,relatime")
                .out(DF, "Avail\n900000000\n"),
            r,
        )
        .out(&lsinitcpio_staged(r), BOCHS)
        .out(&lsinitcpio(r), BOCHS);
        let m = machine(r, script);
        assert_eq!(
            converge(&m).map(|c| c.changed).as_ref().map(Vec::len).ok(),
            Some(1)
        );
        assert!(r.join("boot").join(FALLBACK_IMAGE).is_file());
        // The undo's order (update::undo): the config first, then the
        // kernel files of the pre snapshot's time.
        assert_eq!(restore_config(&m).ok(), Some(true));
        let restored = crate::boot::restore_from(&m, &pre);
        assert!(restored.is_ok(), "{restored:?}");
        assert_eq!(std::fs::read_to_string(&conf).ok(), before);
        assert!(
            !r.join("boot").join(FALLBACK_IMAGE).exists(),
            "a fallback image no entry names was left on the EFI partition"
        );
        assert!(r.join("boot/initramfs-linux.img").is_file());
    }

    #[test]
    fn the_admins_preset_is_kept() {
        let t = setup_fallback(&full_cmdline(), Some("PRESETS=('default')\n# mine\n"));
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let m = machine(t.path(), Script::default());
        assert!(matches!(status(&m, "fallback"), Some(Status::Kept(w)) if w.contains("admin")));
        assert_eq!(converge(&m).map(|c| c.changed).ok(), Some(Vec::new()));
        assert!(!m.path("/boot").join(FALLBACK_IMAGE).exists());
    }

    #[test]
    fn no_room_blocks_the_fallback_without_failing_the_update() {
        let t = setup_fallback(&full_cmdline(), None);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let full = || {
            Script::default()
                .out(FINDMNT, "/dev/vda1 vfat rw,relatime")
                .out(DF, "Avail\n50000000\n")
        };
        let m = machine(
            t.path(),
            full()
                .out(FINDMNT, "/dev/vda1 vfat rw,relatime")
                .out(DF, "Avail\n50000000\n"),
        );
        assert_eq!(converge(&m).map(|c| c.changed).ok(), Some(Vec::new()));
        assert!(m.exec.done());
        let m = machine(t.path(), full());
        assert!(
            matches!(status(&m, "fallback"), Some(Status::Blocked(w)) if w.contains("no room")),
            "blocked"
        );
        assert!(std::fs::read_to_string(m.path(PRESET)).is_ok_and(|p| p != FALLBACK_PRESET));
    }

    #[test]
    fn an_image_with_other_gpus_drivers_is_built_again() {
        let t = setup_fallback(&full_cmdline(), Some(FALLBACK_PRESET));
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let r = t.path();
        assert!(std::fs::write(r.join("boot").join(FALLBACK_IMAGE), "unfiltered").is_ok());
        let every_gpu = format!(
            "{BOCHS}usr/lib/modules/7.3.6-arch1-1/kernel/drivers/gpu/drm/amd/amdgpu/amdgpu.ko.zst\n"
        );
        // Room for a whole image beside the one in use comes first.
        let m = machine(
            r,
            builds(
                Script::default()
                    .out(&lsinitcpio(r), &every_gpu)
                    .out(FINDMNT, "/dev/vda1 vfat rw,relatime")
                    .out(DF, "Avail\n900000000\n"),
                r,
            )
            .out(&lsinitcpio_staged(r), BOCHS)
            .out(&lsinitcpio(r), BOCHS),
        );
        let done = converge(&m).map(|c| c.changed);
        assert!(
            done.as_ref()
                .is_ok_and(|d| d.len() == 1 && d.iter().any(|l| l.contains("amdgpu"))),
            "{done:?}"
        );
        assert!(m.exec.done());
    }

    /// Room on the EFI partition for a new fallback image, as asked.
    fn room(s: Script) -> Script {
        s.out(FINDMNT, "/dev/vda1 vfat rw,relatime")
            .out(DF, "Avail\n900000000\n")
    }

    /// Audit SY-8: a fallback image that does not build undid every update
    /// for as long as it failed. Now it is skipped as a no-op (ADR 0131):
    /// the preset, the config and the image in use are as they were, the
    /// half-written image is gone, and the fact is written down.
    #[test]
    fn a_fallback_image_that_does_not_build_is_skipped_and_leaves_everything_as_it_was() {
        let t = setup_fallback(&full_cmdline(), None);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let r = t.path();
        let conf = r.join("boot/limine/limine.conf");
        let config_before = std::fs::read(&conf).ok();
        let preset_before = std::fs::read(r.join(PRESET.trim_start_matches('/'))).ok();
        let staged = r.join("boot").join(FALLBACK_STAGED);
        let half = staged.clone();
        let script = room(Script::default()).effect(
            &format!("mkinitcpio {}", FALLBACK_BUILD.join(" ")),
            move || {
                let _ = std::fs::write(&half, "half an im");
            },
            crate::fake::Reply::Fail("==> ERROR: No space left on device".into()),
        );
        let m = machine(r, room(script));
        let got = converge(&m);
        assert!(
            got.as_ref().is_ok_and(|c| c.changed.is_empty()
                && c.skipped.len() == 1
                && c.skipped[0].starts_with("fallback: ")
                && c.skipped[0].contains("No space left")),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(std::fs::read(&conf).ok(), config_before);
        assert_eq!(
            std::fs::read(r.join(PRESET.trim_start_matches('/'))).ok(),
            preset_before
        );
        assert!(!staged.exists(), "the half-built image is gone");
        assert!(!r.join("boot").join(FALLBACK_IMAGE).exists());
        let pending = crate::pending::read(&m);
        assert_eq!(
            pending.iter().map(|p| p.fact.as_str()).collect::<Vec<_>>(),
            ["fallback"]
        );
    }

    /// ADR 0131: a skipped fact never leaves an entry that pairs a kernel
    /// with an initramfs built for another one. The kernel was upgraded and
    /// its fallback image could not be built again: the fallback entry
    /// goes off the menu until it can, instead of offering a way in that
    /// cannot load a module.
    #[test]
    fn a_fallback_entry_whose_image_no_longer_fits_the_kernel_goes_off_the_menu() {
        let t = setup_fallback(&full_cmdline(), Some(FALLBACK_PRESET));
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let r = t.path();
        assert!(std::fs::write(r.join("boot").join(FALLBACK_IMAGE), "for 7.3.6").is_ok());
        let m = machine(r, Script::default());
        let files = crate::limine::KernelFiles::arch_linux(Some("amd-ucode.img"));
        assert!(
            crate::limine::write_config(&m, &crate::limine::standard(&files, &full_cmdline()))
                .is_ok()
        );
        // The upgraded kernel, whose release the image does not carry.
        assert!(
            std::fs::write(
                r.join("boot/vmlinuz-linux"),
                crate::modules::tests::image("7.3.7-arch1-1")
            )
            .is_ok()
        );
        let script = room(Script::default().out(&lsinitcpio(r), BOCHS))
            .fail(
                &format!("mkinitcpio {}", FALLBACK_BUILD.join(" ")),
                "==> ERROR: module not found",
            )
            .out(&lsinitcpio(r), BOCHS);
        let m = machine(r, room(script.out(&lsinitcpio(r), BOCHS)));
        let got = converge(&m);
        assert!(
            got.as_ref().is_ok_and(|c| c.skipped.len() == 1
                && c.skipped[0].contains("off the menu")
                && c.skipped[0].contains("kernel 7.3.6-arch1-1, not of 7.3.7-arch1-1")),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        let config = crate::limine::read_config(&m).expect("reads");
        assert!(config.entry(crate::limine::Own::Fallback).is_none());
        assert!(config.entry(crate::limine::Own::Current).is_some());
        // The undo still has the config from before, entry and all.
        assert!(
            std::fs::read_to_string(m.path(CONFIG_BEFORE))
                .is_ok_and(|c| c.contains(crate::limine::Own::Fallback.title()))
        );
    }

    /// ADR 0131: with no room to build the fallback image beside the one
    /// in use, the fact is blocked, said with what to do, and an entry
    /// whose image no longer fits the kernel goes off the menu all the
    /// same; nothing is built.
    #[test]
    fn no_room_for_the_fallback_says_what_to_do_and_takes_an_unfit_entry_off_the_menu() {
        let t = setup_fallback(&full_cmdline(), Some(FALLBACK_PRESET));
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let r = t.path();
        assert!(std::fs::write(r.join("boot").join(FALLBACK_IMAGE), "for 7.3.6").is_ok());
        let m = machine(r, Script::default());
        let files = crate::limine::KernelFiles::arch_linux(Some("amd-ucode.img"));
        assert!(
            crate::limine::write_config(&m, &crate::limine::standard(&files, &full_cmdline()))
                .is_ok()
        );
        assert!(
            std::fs::write(
                r.join("boot/vmlinuz-linux"),
                crate::modules::tests::image("7.3.7-arch1-1")
            )
            .is_ok()
        );
        let full = |s: Script| {
            s.out(FINDMNT, "/dev/vda1 vfat rw,relatime")
                .out(DF, "Avail\n50000000\n")
        };
        let script = full(Script::default().out(&lsinitcpio(r), BOCHS)).out(&lsinitcpio(r), BOCHS);
        let m = machine(r, full(script.out(&lsinitcpio(r), BOCHS)));
        let got = converge(&m);
        assert!(
            got.as_ref().is_ok_and(|c| c.skipped.is_empty()
                && c.blocked.len() == 1
                && c.blocked[0].starts_with("fallback: no room")
                && c.blocked[0].contains("the next update builds it")
                && c.blocked[0].contains("off the menu")
                && c.blocked[0].contains("kernel 7.3.6-arch1-1, not of 7.3.7-arch1-1")),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(
            !m.exec.seen().iter().any(|c| c.starts_with("mkinitcpio")),
            "{:?}",
            m.exec.seen()
        );
        let config = crate::limine::read_config(&m).expect("reads");
        assert!(config.entry(crate::limine::Own::Fallback).is_none());
        assert!(config.entry(crate::limine::Own::Current).is_some());
        assert!(
            std::fs::read_to_string(m.path(CONFIG_BEFORE))
                .is_ok_and(|c| c.contains(crate::limine::Own::Fallback.title()))
        );
    }

    #[test]
    fn two_facts_changing_the_config_keep_the_one_from_before_both() {
        let t = setup_fallback(CMD, None);
        assert!(t.is_some(), "test machine");
        let Some(t) = t else { return };
        let r = t.path();
        let conf = r.join("boot/limine/limine.conf");
        let before = std::fs::read_to_string(&conf).ok();
        let script = builds(
            Script::default()
                .out(FINDMNT, "/dev/vda1 vfat rw,relatime")
                .out(DF, "Avail\n900000000\n"),
            r,
        )
        .out(&lsinitcpio_staged(r), BOCHS)
        .out(&lsinitcpio(r), BOCHS);
        let m = machine(r, script);
        let done = converge(&m).map(|c| c.changed);
        assert_eq!(done.as_ref().map(Vec::len).ok(), Some(2), "{done:?}");
        assert_eq!(std::fs::read_to_string(m.path(CONFIG_BEFORE)).ok(), before);
        assert_eq!(restore_config(&m).ok(), Some(true));
        assert_eq!(std::fs::read_to_string(&conf).ok(), before);
    }

    #[test]
    fn missing_reads_keys_not_substrings() {
        let late = "initramfs_async=0 vt.default_red=26 vt.default_grn=29 vt.default_blu=36";
        assert_eq!(
            missing(&format!("quiet fbcon=nodefer {late}")),
            Vec::<&str>::new()
        );
        assert_eq!(
            missing(&format!("quiet xfbcon=nodefer {late}")),
            vec!["fbcon=nodefer"]
        );
        assert_eq!(
            missing(
                "fbcon=map:0 initramfs_async=1 vt.default_red=0 vt.default_grn=0 vt.default_blu=0"
            ),
            Vec::<&str>::new()
        );
        assert_eq!(
            missing(&format!("fbcon=nodefer {late}").replace("vt.default_grn=29 ", "")),
            vec!["vt.default_grn=29"]
        );
        assert_eq!(missing("quiet"), CMDLINE_PARAMS.to_vec());
        assert_eq!(
            overridden("fbcon=map:0 quiet"),
            vec!["fbcon=map:0".to_owned()]
        );
        assert_eq!(overridden("fbcon=nodefer"), Vec::<String>::new());
    }
}
