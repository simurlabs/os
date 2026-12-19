//! Firmware updates on every machine (ADR 0221, ADR 0068 decision 5).
//!
//! fwupd reads the firmware versions of the machine's devices without the
//! network, from the first boot. Nothing asks the LVFS (the vendors'
//! firmware service) until the person says yes: the LVFS remote is off,
//! `fwupd-refresh.timer` is masked, passim (fwupd's peer cache) is masked
//! and no report can be sent (the remote has no `ReportURI`). Consent turns
//! the remote and the daily check on, and can turn them off again.
//!
//! Every way an update cannot happen is said in plain words: no fwupd, its
//! daemon not answering, a computer started in legacy BIOS mode, no EFI
//! system partition mounted, on battery, Secure Boot on, an Arm computer
//! without UEFI, and each reason fwupd gives for a device. Nothing here
//! panics on what fwupd prints.

use crate::{Error, Exec, Machine, snapper};
use serde_json::{Value, json};
use std::path::Path;

/// Where the person's answer is kept: `yes` or `no` on its first line that
/// is not a comment. No file: not asked yet, which is off.
pub const CONSENT_FILE: &str = "/etc/simurvan/firmware-consent";
/// fwupd's settings, copied there at install from [`SHIPPED_FWUPD_CONF`].
pub const FWUPD_CONF: &str = "/etc/fwupd/fwupd.conf";
/// The LVFS remote, copied there at install from [`SHIPPED_LVFS_CONF`];
/// its `Enabled` is the consent.
pub const LVFS_CONF: &str = "/etc/fwupd/remotes.d/lvfs.conf";
pub const SHIPPED_FWUPD_CONF: &str = "/usr/share/simurvan/fwupd/fwupd.conf";
pub const SHIPPED_LVFS_CONF: &str = "/usr/share/simurvan/fwupd/lvfs.conf";
/// fwupd's own timer that asks the LVFS for new metadata: masked until
/// consent, enabled with it.
pub const REFRESH_TIMER: &str = "fwupd-refresh.timer";
/// fwupd's peer cache over the local network: masked, always.
pub const PASSIM: &str = "passim.service";
const FWUPDMGR: &str = "/usr/bin/fwupdmgr";
/// fwupdmgr's exit when there is nothing to do (no updates, metadata
/// already fresh).
const NOTHING_TO_DO: i32 = 2;

/// What the person is told before saying yes, word for word in the panel
/// and in `simurvan firmware consent`.
pub const CONSENT_WORDS: &str = "To find firmware updates, this computer asks the LVFS (Linux Vendor Firmware Service, run by the Linux Foundation for the device makers) for its list of firmware, about once a day. The LVFS sees this computer's internet address when it downloads the list, and the name of each update it downloads, which says what kind of device this is. Nothing else is sent: no report, no serial number, and nothing is shared with other computers on your network. What comes back is the list of firmware the makers publish, signed; an update is installed only when you choose it. You can turn this off again at any time here, or with: pkexec simurvan firmware consent off";

/// What would be lost if it went wrong, said before an update is applied.
pub const CANNOT_UNDO: &str = "Firmware written to a device cannot be undone by Simurvan: a snapshot and Earlier systems keep the system's files, not the firmware inside the device. Going back to the older version is possible only where its maker allows it (fwupdmgr downgrade). Keep the computer plugged in and do not turn it off while the update is written.";

/// The person's answer.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Consent {
    NotAsked,
    Yes,
    No,
}

impl Consent {
    pub const fn word(self) -> &'static str {
        match self {
            Self::NotAsked => "not-asked",
            Self::Yes => "yes",
            Self::No => "no",
        }
    }
}

/// The consent kept in [`CONSENT_FILE`] under `root`. A file that cannot
/// be read or says anything else is not a yes.
pub fn read_consent(root: &Path) -> Consent {
    let Ok(text) = std::fs::read_to_string(root.join(CONSENT_FILE.trim_start_matches('/'))) else {
        return Consent::NotAsked;
    };
    match text
        .lines()
        .map(str::trim)
        .find(|l| !l.is_empty() && !l.starts_with('#'))
    {
        Some("yes") => Consent::Yes,
        Some("no") => Consent::No,
        _ => Consent::NotAsked,
    }
}

/// The text of [`CONSENT_FILE`] for an answer.
pub fn consent_file_text(yes: bool) -> String {
    format!(
        "# Firmware updates from the LVFS (ADR 0221): the person's answer.\n# Changed only by `simurvan firmware consent on|off`.\n{}\n",
        if yes { "yes" } else { "no" }
    )
}

/// `Enabled=` of the remote's own section.
pub fn remote_enabled(text: &str) -> bool {
    let mut in_remote = false;
    let mut on = false;
    for l in text.lines().map(str::trim) {
        if l.starts_with('[') {
            in_remote = l == "[fwupd Remote]";
        } else if in_remote
            && let Some(v) = l.strip_prefix("Enabled")
            && let Some(v) = v.trim_start().strip_prefix('=')
        {
            on = v.trim().eq_ignore_ascii_case("true");
        }
    }
    on
}

/// The remote's text with `Enabled=` set; added to its section when it has
/// none. Everything else is kept as it is.
pub fn set_remote_enabled(text: &str, on: bool) -> String {
    let line = format!("Enabled={on}");
    let mut out = Vec::new();
    let mut in_remote = false;
    let mut set = false;
    for l in text.lines() {
        let t = l.trim();
        if t.starts_with('[') {
            in_remote = t == "[fwupd Remote]";
            out.push(l.to_owned());
            if in_remote && !set {
                out.push(line.clone());
                set = true;
            }
            continue;
        }
        let is_enabled = t
            .strip_prefix("Enabled")
            .is_some_and(|r| r.trim_start().starts_with('='));
        if in_remote && is_enabled {
            continue;
        }
        out.push(l.to_owned());
    }
    if !set {
        out.push("[fwupd Remote]".into());
        out.push(line);
    }
    out.join("\n") + "\n"
}

// ---- What fwupd says

/// One release fwupd offers for a device.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Release {
    pub version: String,
    pub summary: String,
    pub size: u64,
    pub urgency: String,
}

/// One device as `fwupdmgr get-devices --json` lists it.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Device {
    pub id: String,
    pub name: String,
    pub vendor: String,
    pub version: String,
    pub plugin: String,
    pub flags: Vec<String>,
    /// fwupd's own words for why it cannot be updated.
    pub update_error: String,
    /// fwupd's problems right now (`require-ac-power`, `lid-is-closed`).
    pub problems: Vec<String>,
    /// The newer versions fwupd found in the metadata it has.
    pub releases: Vec<Release>,
}

impl Device {
    fn flag(&self, f: &str) -> bool {
        self.flags.iter().any(|x| x == f)
    }
    pub fn updatable(&self) -> bool {
        self.flag("updatable")
    }
    pub fn needs_reboot(&self) -> bool {
        self.flag("needs-reboot")
    }
    /// The computer's own firmware (BIOS or UEFI), updated as a capsule
    /// when the computer starts again.
    pub fn is_system_firmware(&self) -> bool {
        self.plugin == "uefi_capsule"
    }
    pub fn update(&self) -> Option<&Release> {
        self.releases.first()
    }
}

fn s(v: &Value, k: &str) -> String {
    v.get(k)
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_owned()
}
fn strings(v: &Value, k: &str) -> Vec<String> {
    v.get(k)
        .and_then(Value::as_array)
        .map(|a| {
            a.iter()
                .filter_map(Value::as_str)
                .map(str::to_owned)
                .collect()
        })
        .unwrap_or_default()
}

fn release(r: &Value) -> Release {
    Release {
        version: s(r, "Version"),
        summary: s(r, "Summary"),
        size: r.get("Size").and_then(Value::as_u64).unwrap_or(0),
        urgency: s(r, "Urgency"),
    }
}

/// The devices of `fwupdmgr get-devices --json` or `get-updates --json`.
/// Empty output and `{}` are no devices.
///
/// # Errors
/// When the output is not fwupd's JSON.
pub fn parse_devices(text: &str) -> Result<Vec<Device>, Error> {
    if text.trim().is_empty() {
        return Ok(Vec::new());
    }
    let v: Value = serde_json::from_str(text)
        .map_err(|e| Error::Invalid(format!("fwupdmgr printed what is not JSON: {e}")))?;
    let Some(list) = v.get("Devices") else {
        return if v.as_object().is_some_and(serde_json::Map::is_empty) {
            Ok(Vec::new())
        } else {
            Err(Error::Invalid(
                "fwupdmgr's JSON has no list of devices".into(),
            ))
        };
    };
    let list = list
        .as_array()
        .ok_or_else(|| Error::Invalid("fwupdmgr's Devices is not a list".into()))?;
    Ok(list
        .iter()
        .filter(|d| !s(d, "DeviceId").is_empty())
        .map(|d| Device {
            id: s(d, "DeviceId"),
            name: s(d, "Name"),
            vendor: s(d, "Vendor"),
            version: s(d, "Version"),
            plugin: s(d, "Plugin"),
            flags: strings(d, "Flags"),
            update_error: s(d, "UpdateError"),
            problems: strings(d, "Problems"),
            releases: d
                .get("Releases")
                .and_then(Value::as_array)
                .map(|a| a.iter().map(release).collect())
                .unwrap_or_default(),
        })
        .collect())
}

/// The releases of `get-updates` put on the devices of `get-devices`.
pub fn merge_updates(devices: &mut [Device], updates: &[Device]) {
    for d in devices.iter_mut() {
        if let Some(u) = updates.iter().find(|u| u.id == d.id) {
            d.releases.clone_from(&u.releases);
        }
    }
}

/// fwupd's reason a device cannot be updated, in plain words, with
/// fwupd's own words after it so nothing is hidden.
pub fn explain_update_error(e: &str) -> String {
    let l = e.to_ascii_lowercase();
    let plain = if l.contains("esp") && (l.contains("not detected") || l.contains("not mounted")) {
        "The EFI system partition is not mounted, so the update has nowhere the computer finds it when it starts."
    } else if l.contains("capsule updates not") || l.contains("not enabled in firmware setup") {
        "This computer's firmware does not take updates from the running system: UEFI capsule updates are off or missing in its setup screen. Turn them on there if it offers it."
    } else if l.contains("secure boot") || l.contains("secureboot") || l.contains("shim") {
        "Secure Boot is on, and fwupd's start-up helper is not signed for this computer, so the update cannot run at start-up."
    } else if l.contains("legacy") || l.contains("not booted in uefi") || l.contains("uefi mode") {
        "This computer started in legacy BIOS mode, not UEFI, so its own firmware cannot be updated from here."
    } else if l.contains("battery") || l.contains("ac power") || l.contains("power too low") {
        "Not enough power: plug in the charger and let the battery charge first."
    } else if l.contains("locked") {
        "The firmware is locked in the computer's setup screen."
    } else {
        "fwupd cannot update this device."
    };
    format!("{plain} (fwupd: “{}”)", e.trim())
}

/// One of fwupd's device problems, in plain words.
pub fn explain_problem(p: &str) -> String {
    match p {
        "system-power-too-low" => "The battery is too low: charge it first.".into(),
        "require-ac-power" => {
            "Plug in the charger: this firmware is written only on mains power.".into()
        }
        "power-too-low" => "The device's own battery is too low: charge it first.".into(),
        "unreachable" => "The device does not answer now: wake it or plug it in.".into(),
        "lid-is-closed" => "Open the lid: the update needs the built-in screen.".into(),
        "update-pending" => "An update for it already waits for the next restart.".into(),
        "update-in-progress" => "An update for it is being written now.".into(),
        "in-use" => "The device is in use now: close what uses it first.".into(),
        "display-required" => "A screen must be connected for this update.".into(),
        "is-emulated" => "This is an emulated device, not real hardware.".into(),
        "missing-license" => "The device lacks the license its maker requires for updates.".into(),
        "system-inhibit" => "Something on the system is holding updates back now.".into(),
        "lower-priority" => "Another device updates this one's firmware.".into(),
        "firmware-locked" => "The firmware is locked in the computer's setup screen.".into(),
        "insecure-platform" => "fwupd judges this computer not safe to update now.".into(),
        other => format!("fwupd: {other}"),
    }
}

// ---- What the machine says

/// What the machine says about itself that decides whether its own
/// firmware can be updated.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Facts {
    /// Started through UEFI (`/sys/firmware/efi`).
    pub uefi: bool,
    /// Where the EFI system partition is mounted, if it is.
    pub esp: Option<String>,
    /// Secure Boot, from its EFI variable; `None` when it cannot be read.
    pub secure_boot: Option<bool>,
    /// A battery and no charger in.
    pub on_battery: bool,
    /// The battery's charge, in percent, when there is one.
    pub battery: Option<u8>,
    pub arch: &'static str,
}

const SECURE_BOOT_VAR: &str =
    "/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c";

/// Read the facts under the machine's root.
pub fn read_facts<E: Exec>(m: &Machine<E>) -> Facts {
    let mounts = std::fs::read_to_string(m.path("/proc/self/mounts")).unwrap_or_default();
    let esp = mounts.lines().find_map(|l| {
        let mut f = l.split_whitespace();
        let (_, at, fs) = (f.next()?, f.next()?, f.next()?);
        (fs == "vfat" && matches!(at, "/boot" | "/efi" | "/boot/efi")).then(|| at.to_owned())
    });
    // Four bytes of attributes, then the value.
    let secure_boot = std::fs::read(m.path(SECURE_BOOT_VAR))
        .ok()
        .and_then(|b| b.get(4).copied())
        .map(|v| v == 1);
    let (mut battery, mut charger, mut has_battery) = (None, false, false);
    if let Ok(rd) = std::fs::read_dir(m.path("/sys/class/power_supply")) {
        for e in rd.flatten() {
            let p = e.path();
            let read = |k: &str| {
                std::fs::read_to_string(p.join(k))
                    .unwrap_or_default()
                    .trim()
                    .to_owned()
            };
            // A mouse's or a headset's battery is not the computer's.
            if read("scope") == "Device" {
                continue;
            }
            match read("type").as_str() {
                "Battery" => {
                    has_battery = true;
                    if battery.is_none() {
                        battery = read("capacity").parse::<u8>().ok();
                    }
                }
                "Mains" | "USB" | "USB_C" | "USB_PD" => charger |= read("online") == "1",
                _ => {}
            }
        }
    }
    Facts {
        uefi: m.path("/sys/firmware/efi").is_dir(),
        esp,
        secure_boot,
        on_battery: has_battery && !charger,
        battery,
        arch: m.arch.name(),
    }
}

/// Notes for the whole machine: why its own firmware cannot be updated, and
/// what holds an update back now.
pub fn machine_notes(f: &Facts) -> Vec<String> {
    let mut n = Vec::new();
    if f.uefi {
        if f.esp.is_none() {
            n.push("The EFI system partition is not mounted at /boot, /efi or /boot/efi: this computer's own firmware cannot be updated until it is.".into());
        }
        if f.secure_boot == Some(true) {
            n.push("Secure Boot is on: fwupd may refuse this computer's own firmware update, and says so on the device when it does.".into());
        }
    } else {
        n.push(if f.arch == "aarch64" {
            "This Arm computer did not start through UEFI: its own firmware is updated with its maker's tools, not from here. Devices with firmware of their own can still be updated.".to_owned()
        } else {
            "This computer started in legacy BIOS mode, not UEFI: its own firmware (the BIOS) cannot be updated from the running system. Devices with firmware of their own (drives, docks, receivers) can still be.".to_owned()
        });
    }
    if f.on_battery {
        n.push(match f.battery {
            Some(p) => format!("On battery ({p}%): firmware is written only with the charger in. Plug it in before updating."),
            None => "On battery: firmware is written only with the charger in. Plug it in before updating.".into(),
        });
    }
    n
}

// ---- Everything together

/// What a device shows: `update`, `current`, `unchecked`, `off` or
/// `cannot`, and why in words.
pub fn device_state(
    d: &Device,
    f: &Facts,
    consent: Consent,
    checked: bool,
) -> (&'static str, String) {
    if !d.updatable() {
        if !d.update_error.is_empty() {
            return ("cannot", explain_update_error(&d.update_error));
        }
        if d.is_system_firmware() && !f.uefi {
            return ("cannot", "This computer started in legacy BIOS mode, so its own firmware cannot be updated from here.".into());
        }
        return (
            "cannot",
            "Its maker does not offer updates for it through fwupd; only its version is read."
                .into(),
        );
    }
    if let Some(r) = d.update() {
        let mut why = format!("Version {} from its maker", r.version);
        if !d.problems.is_empty() {
            let p: Vec<String> = d.problems.iter().map(|p| explain_problem(p)).collect();
            why = format!("{why}; not now: {}", p.join(" "));
        } else if d.is_system_firmware() && f.on_battery {
            why.push_str("; plug in the charger first");
        }
        return ("update", why);
    }
    match (consent, checked) {
        (Consent::Yes, true) => (
            "current",
            "No newer version from its maker on the LVFS.".into(),
        ),
        (Consent::Yes, false) => (
            "unchecked",
            "Not checked yet: Check for updates asks the LVFS.".into(),
        ),
        _ => (
            "off",
            "Firmware updates are off, so no newer version is looked for.".into(),
        ),
    }
}

/// What `simurvan firmware status` says.
#[derive(Debug, Clone, PartialEq, Eq)]
#[allow(
    clippy::struct_excessive_bools,
    reason = "each is one fact the panel shows on its own"
)]
pub struct Status {
    /// fwupd is installed (`fwupdmgr` is there).
    pub installed: bool,
    /// fwupd's daemon answered.
    pub daemon: bool,
    /// Why it did not, in plain words.
    pub problem: String,
    pub consent: Consent,
    pub lvfs_enabled: bool,
    /// The metadata fwupd has was read for updates.
    pub checked: bool,
    pub devices: Vec<Device>,
    pub facts: Facts,
    pub notes: Vec<String>,
}

fn first_line(e: &Error) -> String {
    let text = match e {
        Error::Failed { stderr, .. } if !stderr.trim().is_empty() => stderr.clone(),
        other => other.to_string(),
    };
    text.lines()
        .map(str::trim)
        .find(|l| !l.is_empty())
        .unwrap_or_default()
        .to_owned()
}

fn code(e: &Error) -> Option<i32> {
    match e {
        Error::Failed { code, .. } => *code,
        _ => None,
    }
}

/// Read everything without the network: the devices and their versions
/// always; the updates in the metadata fwupd already has, only with
/// consent (`--no-metadata-check`: never a download from here).
pub fn read_status<E: Exec>(m: &Machine<E>) -> Status {
    let facts = read_facts(m);
    let consent = read_consent(&m.root);
    let lvfs_enabled = std::fs::read_to_string(m.path(LVFS_CONF)).is_ok_and(|t| remote_enabled(&t));
    let mut st = Status {
        installed: m.path(FWUPDMGR).exists(),
        daemon: false,
        problem: String::new(),
        consent,
        lvfs_enabled,
        checked: false,
        devices: Vec::new(),
        notes: machine_notes(&facts),
        facts,
    };
    if !st.installed {
        st.problem = "fwupd is not installed, so no firmware can be read or updated. Install it with: sudo pacman -S fwupd".into();
        return st;
    }
    match m.exec.output(
        "fwupdmgr",
        &["get-devices", "--json", "--no-unreported-check"],
    ) {
        Ok(out) => match parse_devices(&out) {
            Ok(d) => {
                st.daemon = true;
                st.devices = d;
            }
            Err(e) => st.problem = format!("fwupd answered in a way Simurvan does not read: {e}"),
        },
        // fwupd says "No devices" with its nothing-to-do exit.
        Err(e) if code(&e) == Some(NOTHING_TO_DO) => st.daemon = true,
        Err(e) => {
            st.problem = format!(
                "The firmware service (fwupd) did not answer, so no versions can be read: {}. `systemctl status fwupd` says why.",
                first_line(&e)
            );
            return st;
        }
    }
    if consent == Consent::Yes && lvfs_enabled && st.daemon {
        match m.exec.output(
            "fwupdmgr",
            &[
                "get-updates",
                "--json",
                "--no-metadata-check",
                "--no-remote-check",
                "--no-unreported-check",
            ],
        ) {
            Ok(out) => {
                if let Ok(u) = parse_devices(&out) {
                    merge_updates(&mut st.devices, &u);
                    st.checked = true;
                }
            }
            Err(e) if code(&e) == Some(NOTHING_TO_DO) => st.checked = true,
            // No metadata yet: not checked.
            Err(_) => {}
        }
    }
    if st.daemon && !st.devices.iter().any(Device::updatable) {
        st.notes.push("No device here has firmware fwupd can update; their versions are listed as fwupd reads them.".into());
    }
    st
}

/// The status as the shell reads it.
pub fn status_json(st: &Status) -> Value {
    let devices: Vec<Value> = st
        .devices
        .iter()
        .map(|d| {
            let (state, why) = device_state(d, &st.facts, st.consent, st.checked);
            json!({
                "id": d.id,
                "name": d.name,
                "vendor": d.vendor,
                "version": d.version,
                "system": d.is_system_firmware(),
                "updatable": d.updatable(),
                "needs_reboot": d.needs_reboot(),
                "state": state,
                "why": why,
                "update": d.update().map(|r| json!({
                    "version": r.version,
                    "summary": r.summary,
                    "size": r.size,
                    "urgency": r.urgency,
                })),
                "problems": d.problems.iter().map(|p| explain_problem(p)).collect::<Vec<_>>(),
            })
        })
        .collect();
    json!({
        "installed": st.installed,
        "daemon": st.daemon,
        "problem": st.problem,
        "consent": st.consent.word(),
        "consent_words": CONSENT_WORDS,
        "cannot_undo": CANNOT_UNDO,
        "lvfs_enabled": st.lvfs_enabled,
        "checked": st.checked,
        "uefi": st.facts.uefi,
        "esp": st.facts.esp,
        "secure_boot": st.facts.secure_boot,
        "on_battery": st.facts.on_battery,
        "battery": st.facts.battery,
        "arch": st.facts.arch,
        "notes": st.notes,
        "updates": st.devices.iter().filter(|d| d.update().is_some()).count(),
        "devices": devices,
    })
}

// ---- Changing things (root)

/// The lock a consent change holds from its first write to fwupd's
/// restart, in the update lock's private directory: two changes never
/// interleave, so the answer, the remote and the timer always end as the
/// last one left them (an on whose timer was enabled after an off had
/// finished left daily checks running with the answer no).
pub const CONSENT_LOCK: &str = "firmware-consent";
/// How long a change waits for another to finish (a timer and fwupd's
/// restart, a second or two) before it is refused.
const CONSENT_LOCK_WAIT: std::time::Duration = std::time::Duration::from_secs(5);

/// Turn consent on or off: the answer, the LVFS remote, fwupd's timer, all
/// under [`CONSENT_LOCK`]. Returns what was done, in a line.
///
/// # Errors
/// Not root; another change still holds the lock after a short wait
/// ([`Error::Busy`], nothing changed); the answer or the remote's file
/// cannot be written. A timer that cannot be changed is an error too,
/// after the remote: the line says what is left.
pub fn set_consent<E: Exec>(m: &Machine<E>, yes: bool) -> Result<String, Error> {
    if !m.is_root() {
        return Err(Error::NotRoot);
    }
    let Some(_held) = crate::update::lock_named(&m.root, CONSENT_LOCK, CONSENT_LOCK_WAIT)? else {
        return Err(Error::Busy(
            "firmware updates are being turned on or off already; nothing changed, try again in a moment"
                .into(),
        ));
    };
    let lvfs = m.path(LVFS_CONF);
    let text = std::fs::read_to_string(&lvfs)
        .or_else(|_| std::fs::read_to_string(m.path(SHIPPED_LVFS_CONF)))
        .map_err(crate::io_err(&lvfs))?;
    // Off first in the remote, then the answer; on: the answer, then the
    // remote. A crash between them leaves the remote off.
    if yes {
        crate::write_atomic(&m.path(CONSENT_FILE), consent_file_text(true).as_bytes())?;
        crate::write_atomic(&lvfs, set_remote_enabled(&text, true).as_bytes())?;
    } else {
        crate::write_atomic(&lvfs, set_remote_enabled(&text, false).as_bytes())?;
        crate::write_atomic(&m.path(CONSENT_FILE), consent_file_text(false).as_bytes())?;
    }
    let timer = if yes {
        m.exec
            .output("systemctl", &["unmask", REFRESH_TIMER])
            .and_then(|_| {
                m.exec
                    .output("systemctl", &["enable", "--now", REFRESH_TIMER])
            })
    } else {
        m.exec
            .output("systemctl", &["disable", "--now", REFRESH_TIMER])
            .and_then(|_| m.exec.output("systemctl", &["mask", REFRESH_TIMER]))
    };
    // fwupd reads its remotes again.
    let _ = m
        .exec
        .output("systemctl", &["try-restart", "fwupd.service"]);
    timer.map_err(|e| Error::Failed {
        program: "systemctl".into(),
        code: code(&e),
        stderr: format!(
            "the LVFS remote is {} but {REFRESH_TIMER} was not changed ({}); `sudo systemctl {} {REFRESH_TIMER}` finishes it",
            if yes { "on" } else { "off" },
            first_line(&e),
            if yes { "enable --now" } else { "mask --now" }
        ),
    })?;
    Ok(if yes {
        "Firmware updates are on: the LVFS is asked about once a day; Check for updates asks now."
            .into()
    } else {
        "Firmware updates are off: nothing is asked of the LVFS any more.".into()
    })
}

/// Ask the LVFS for its list now, with consent only.
///
/// # Errors
/// No consent, or the download failed.
pub fn refresh<E: Exec>(m: &Machine<E>) -> Result<String, Error> {
    let consent = read_consent(&m.root);
    let on = std::fs::read_to_string(m.path(LVFS_CONF)).is_ok_and(|t| remote_enabled(&t));
    if consent != Consent::Yes || !on {
        return Err(Error::Invalid(
            "firmware updates are off, so the LVFS was not asked; turn them on first: pkexec simurvan firmware consent on".into(),
        ));
    }
    if !m.path(FWUPDMGR).exists() {
        return Err(Error::Invalid(
            "fwupd is not installed: sudo pacman -S fwupd".into(),
        ));
    }
    match m
        .exec
        .output("fwupdmgr", &["refresh", "--no-unreported-check"])
    {
        Ok(_) => Ok("The firmware list is fresh from the LVFS.".into()),
        Err(e) if code(&e) == Some(NOTHING_TO_DO) => {
            Ok("The firmware list from the LVFS was fresh already.".into())
        }
        Err(e) => Err(Error::Failed {
            program: "fwupdmgr refresh".into(),
            code: code(&e),
            stderr: format!(
                "the LVFS could not be reached or its list was refused: {}",
                first_line(&e)
            ),
        }),
    }
}

/// A device id as fwupd makes them: 40 hex digits. Nothing else reaches
/// fwupdmgr's arguments.
pub fn valid_id(id: &str) -> bool {
    id.len() == 40 && id.bytes().all(|b| b.is_ascii_hexdigit())
}

/// The device, its update, and why it cannot be applied now, if it cannot.
///
/// # Errors
/// An id that is not fwupd's, consent not given, fwupd not answering, no
/// such device, no update for it, or a reason it cannot be applied now.
pub fn plan<'a>(st: &'a Status, id: &str) -> Result<(&'a Device, &'a Release), Error> {
    if !valid_id(id) {
        return Err(Error::Invalid(format!(
            "“{id}” is not a device id: `simurvan firmware devices` lists them"
        )));
    }
    if !st.problem.is_empty() {
        return Err(Error::Invalid(st.problem.clone()));
    }
    if st.consent != Consent::Yes || !st.lvfs_enabled {
        return Err(Error::Invalid(
            "firmware updates are off: turn them on first (pkexec simurvan firmware consent on)"
                .into(),
        ));
    }
    let d = st.devices.iter().find(|d| d.id == id).ok_or_else(|| {
        Error::Invalid(format!(
            "no device {id}: `simurvan firmware devices` lists them"
        ))
    })?;
    let (state, why) = device_state(d, &st.facts, st.consent, st.checked);
    let r = d
        .update()
        .filter(|_| state == "update")
        .ok_or_else(|| Error::Invalid(format!("{}: no update to apply. {why}", d.name)))?;
    if !d.problems.is_empty() {
        let p: Vec<String> = d.problems.iter().map(|p| explain_problem(p)).collect();
        return Err(Error::Invalid(format!(
            "{}: not now. {}",
            d.name,
            p.join(" ")
        )));
    }
    if d.is_system_firmware()
        && let Some(n) = machine_notes(&st.facts)
            .into_iter()
            .find(|n| !n.starts_with("Secure Boot"))
    {
        return Err(Error::Invalid(format!("{}: not now. {n}", d.name)));
    }
    Ok((d, r))
}

/// Apply the update of device `id`: a snapshot pair around it like every
/// system change. Returns what was done and what is left (a restart).
///
/// # Errors
/// As [`plan`]; not root; the snapshot cannot be taken (nothing is
/// written then); fwupd fails.
pub fn apply<E: Exec>(m: &Machine<E>, id: &str) -> Result<String, Error> {
    if !m.is_root() {
        return Err(Error::NotRoot);
    }
    let st = read_status(m);
    let (d, r) = plan(&st, id)?;
    let what = format!(
        "simurvan firmware: {} {} to {}",
        d.name, d.version, r.version
    );
    let pre = snapper::create_pre(&m.exec, &what)?;
    // --json: fwupdmgr asks nothing (no upload, no restart now).
    let ran = m.exec.live(
        "fwupdmgr",
        &[
            "update",
            id,
            "--json",
            "--no-reboot-check",
            "--no-unreported-check",
            "--no-metadata-check",
            "--no-remote-check",
        ],
    );
    if let Err(e) = snapper::create_post(&m.exec, pre, &what) {
        crate::warn(&format!(
            "simurvan: no snapshot after the firmware update ({e}); snapshot {pre} is the system before it"
        ));
    }
    match ran? {
        0 => Ok(if d.needs_reboot() {
            format!(
                "{} {} is ready: restart to finish. It is written while the computer starts; keep it plugged in and do not turn it off.",
                d.name, r.version
            )
        } else {
            format!("{} is at {} now.", d.name, r.version)
        }),
        c => Err(Error::Failed {
            program: "fwupdmgr update".into(),
            code: Some(c),
            stderr: format!(
                "the firmware of {} was not updated (fwupd says why above); snapshot {pre} is the system before it",
                d.name
            ),
        }),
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
    use crate::{Arch, Machine};

    const LAPTOP: &str = include_str!("../fixtures/fwupd/laptop-devices.json");
    const LAPTOP_UPDATES: &str = include_str!("../fixtures/fwupd/laptop-updates.json");
    const DESKTOP: &str = include_str!("../fixtures/fwupd/desktop-devices.json");
    const BIOS: &str = include_str!("../fixtures/fwupd/bios-devices.json");
    const VM: &str = include_str!("../fixtures/fwupd/vm-devices.json");
    const NO_ESP: &str = include_str!("../fixtures/fwupd/no-esp-devices.json");

    const GET: &str = "fwupdmgr get-devices --json --no-unreported-check";
    const UPDATES: &str =
        "fwupdmgr get-updates --json --no-metadata-check --no-remote-check --no-unreported-check";
    const CAPSULE_ID: &str = "a45df35ac0e948ee180fe216a5f703f32dda163f";

    struct Root(tempfile::TempDir);
    impl Root {
        fn new() -> Self {
            Self(tempfile::tempdir().expect("temp dir"))
        }
        fn put(&self, p: &str, text: &str) -> &Self {
            let f = self.0.path().join(p.trim_start_matches('/'));
            if let Some(d) = f.parent() {
                let _ = std::fs::create_dir_all(d);
            }
            let _ = std::fs::write(f, text);
            self
        }
        fn put_bytes(&self, p: &str, b: &[u8]) -> &Self {
            let f = self.0.path().join(p.trim_start_matches('/'));
            if let Some(d) = f.parent() {
                let _ = std::fs::create_dir_all(d);
            }
            let _ = std::fs::write(f, b);
            self
        }
        fn dir(&self, p: &str) -> &Self {
            let _ = std::fs::create_dir_all(self.0.path().join(p.trim_start_matches('/')));
            self
        }
        /// A laptop started through UEFI, its ESP at /boot, on its charger.
        fn uefi_laptop(&self) -> &Self {
            self.dir("/sys/firmware/efi")
                .put("/usr/bin/fwupdmgr", "")
                .put(
                    "/proc/self/mounts",
                    "/dev/nvme0n1p2 / btrfs rw 0 0\n/dev/nvme0n1p1 /boot vfat rw 0 0\n",
                )
                .put("/sys/class/power_supply/BAT0/type", "Battery\n")
                .put("/sys/class/power_supply/BAT0/capacity", "81\n")
                .put("/sys/class/power_supply/AC/type", "Mains\n")
                .put("/sys/class/power_supply/AC/online", "1\n")
        }
        fn consent(&self, yes: bool) -> &Self {
            self.put(CONSENT_FILE, &consent_file_text(yes))
                .put(LVFS_CONF, &set_remote_enabled(SHIPPED_LVFS, yes))
        }
        fn machine(&self, s: Script) -> Machine<Script> {
            Machine {
                root: self.0.path().to_owned(),
                exec: s,
                arch: Arch::X86_64,
            }
        }
        fn root_user(&self) -> &Self {
            self.put("/proc/self/status", "Name:\tx\nUid:\t0\t0\t0\t0\n")
        }
    }

    const SHIPPED_LVFS: &str = include_str!("../../../system/usr/share/simurvan/fwupd/lvfs.conf");
    const SHIPPED_FWUPD: &str = include_str!("../../../system/usr/share/simurvan/fwupd/fwupd.conf");

    #[test]
    fn the_shipped_settings_share_nothing_and_send_nothing() {
        assert!(SHIPPED_FWUPD.lines().any(|l| l == "P2pPolicy=nothing"));
        assert!(SHIPPED_FWUPD.lines().any(|l| l == "OnlyTrusted=true"));
        assert!(
            !remote_enabled(SHIPPED_LVFS),
            "the LVFS is off until consent"
        );
        assert!(SHIPPED_LVFS.lines().any(|l| l == "AutomaticReports=false"));
        assert!(
            SHIPPED_LVFS
                .lines()
                .any(|l| l == "AutomaticSecurityReports=false")
        );
        assert!(
            !SHIPPED_LVFS.contains("ReportURI="),
            "nowhere to send a report"
        );
    }

    #[test]
    fn the_remote_is_turned_on_and_off_and_nothing_else_changes() {
        let on = set_remote_enabled(SHIPPED_LVFS, true);
        assert!(remote_enabled(&on));
        assert_eq!(on.matches("Enabled=").count(), 1);
        let off = set_remote_enabled(&on, false);
        assert!(!remote_enabled(&off));
        assert_eq!(off.trim_end(), SHIPPED_LVFS.trim_end());
        // A remote with no Enabled line gets one in its section.
        let bare = "[fwupd Remote]\nTitle=x\n";
        assert!(remote_enabled(&set_remote_enabled(bare, true)));
        // Another section's Enabled is not the remote's.
        assert!(!remote_enabled(
            "[other]\nEnabled=true\n[fwupd Remote]\nTitle=x\n"
        ));
    }

    #[test]
    fn consent_is_yes_only_when_the_file_says_yes() {
        let r = Root::new();
        assert_eq!(read_consent(r.0.path()), Consent::NotAsked);
        r.put(CONSENT_FILE, &consent_file_text(true));
        assert_eq!(read_consent(r.0.path()), Consent::Yes);
        r.put(CONSENT_FILE, &consent_file_text(false));
        assert_eq!(read_consent(r.0.path()), Consent::No);
        r.put(CONSENT_FILE, "# nothing\nmaybe\n");
        assert_eq!(read_consent(r.0.path()), Consent::NotAsked);
    }

    #[test]
    fn a_laptop_with_a_capsule_update_offers_it_after_consent() {
        let r = Root::new();
        r.uefi_laptop().consent(true);
        let m = r.machine(
            Script::default()
                .out(GET, LAPTOP)
                .out(UPDATES, LAPTOP_UPDATES),
        );
        let st = read_status(&m);
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(st.daemon && st.checked && st.problem.is_empty(), "{st:?}");
        assert!(st.notes.is_empty(), "{:?}", st.notes);
        let j = status_json(&st);
        assert_eq!(j["updates"], 1);
        let sys = j["devices"]
            .as_array()
            .and_then(|a| a.iter().find(|d| d["id"] == CAPSULE_ID).cloned())
            .unwrap_or_default();
        assert_eq!(sys["state"], "update", "{sys}");
        assert_eq!(sys["version"], "0.1.58");
        assert_eq!(sys["update"]["version"], "0.1.60");
        assert_eq!(sys["needs_reboot"], true);
        // The TPM is read, never offered.
        let tpm = j["devices"]
            .as_array()
            .and_then(|a| a.iter().find(|d| d["name"] == "TPM").cloned())
            .unwrap_or_default();
        assert_eq!(tpm["state"], "cannot");
        assert_eq!(tpm["version"], "7.2.2.0");
        let (d, rel) = plan(&st, CAPSULE_ID).expect("an update to apply");
        assert_eq!(
            (d.version.as_str(), rel.version.as_str()),
            ("0.1.58", "0.1.60")
        );
    }

    #[test]
    fn without_consent_versions_are_read_and_the_lvfs_is_never_asked() {
        let r = Root::new();
        r.uefi_laptop().put(LVFS_CONF, SHIPPED_LVFS);
        // Only get-devices: a second call would fail the script.
        let m = r.machine(Script::default().out(GET, LAPTOP));
        let st = read_status(&m);
        assert!(m.exec.done());
        assert_eq!(st.consent, Consent::NotAsked);
        assert!(!st.checked);
        let j = status_json(&st);
        assert_eq!(j["consent"], "not-asked");
        assert!(j["devices"].as_array().is_some_and(|a| a.len() == 4));
        assert!(j["devices"].as_array().is_some_and(|a| {
            a.iter()
                .filter(|d| d["updatable"] == true)
                .all(|d| d["state"] == "off")
        }));
        assert!(
            j["consent_words"]
                .as_str()
                .is_some_and(|w| w.contains("LVFS") && w.contains("turn this off"))
        );
        assert!(plan(&st, CAPSULE_ID).is_err_and(|e| e.to_string().contains("off")));
    }

    #[test]
    fn a_desktop_with_no_updates_says_it_is_current() {
        let r = Root::new();
        r.dir("/sys/firmware/efi")
            .put("/usr/bin/fwupdmgr", "")
            .put("/proc/self/mounts", "/dev/sda1 /efi vfat rw 0 0\n")
            .consent(true);
        let m = r.machine(Script::default().out(GET, DESKTOP).code(UPDATES, 2));
        let st = read_status(&m);
        assert!(st.checked && st.notes.is_empty(), "{st:?}");
        let j = status_json(&st);
        assert_eq!(j["updates"], 0);
        assert_eq!(j["esp"], "/efi");
        assert!(j["devices"].as_array().is_some_and(|a| {
            a.iter()
                .filter(|d| d["updatable"] == true)
                .all(|d| d["state"] == "current")
        }));
    }

    #[test]
    fn a_legacy_bios_machine_says_why_its_own_firmware_cannot_be_updated() {
        let r = Root::new();
        r.put("/usr/bin/fwupdmgr", "")
            .put("/proc/self/mounts", "/dev/sda2 / btrfs rw 0 0\n");
        let m = r.machine(Script::default().out(GET, BIOS));
        let st = read_status(&m);
        assert!(!st.facts.uefi);
        assert!(
            st.notes.iter().any(|n| n.contains("legacy BIOS")),
            "{:?}",
            st.notes
        );
        // A drive's own firmware still can be.
        assert!(
            st.devices
                .iter()
                .any(|d| d.updatable() && d.plugin == "nvme")
        );
    }

    #[test]
    fn an_arm_machine_without_uefi_says_so_in_its_words() {
        let notes = machine_notes(&Facts {
            arch: "aarch64",
            ..Facts::default()
        });
        assert!(
            notes.iter().any(|n| n.contains("Arm computer")),
            "{notes:?}"
        );
    }

    #[test]
    fn a_vm_with_nothing_to_update_says_so() {
        let r = Root::new();
        r.dir("/sys/firmware/efi")
            .put("/usr/bin/fwupdmgr", "")
            .put("/proc/self/mounts", "/dev/vda1 /boot vfat rw 0 0\n");
        let m = r.machine(Script::default().out(GET, VM));
        let st = read_status(&m);
        assert!(st.daemon && st.devices.is_empty());
        assert!(
            st.notes.iter().any(|n| n.contains("No device here")),
            "{:?}",
            st.notes
        );
        // fwupd's own "No devices" exit is the same.
        let m = r.machine(Script::default().code(GET, 2));
        let st = read_status(&m);
        assert!(st.daemon && st.problem.is_empty(), "{st:?}");
    }

    #[test]
    fn no_daemon_and_no_fwupd_are_said_never_a_crash() {
        let r = Root::new();
        r.dir("/sys/firmware/efi");
        let st = read_status(&r.machine(Script::default()));
        assert!(
            !st.installed && st.problem.contains("not installed"),
            "{st:?}"
        );
        r.put("/usr/bin/fwupdmgr", "");
        let m = r.machine(Script::default().fail(
            GET,
            "Failed to connect to daemon: Unit fwupd.service not found.\n",
        ));
        let st = read_status(&m);
        assert!(!st.daemon);
        assert!(
            st.problem.contains("did not answer")
                && st.problem.contains("Unit fwupd.service not found"),
            "{}",
            st.problem
        );
        let j = status_json(&st);
        assert_eq!(j["daemon"], false);
        // Garbage is said too.
        let m = r.machine(Script::default().out(GET, "<html>"));
        assert!(read_status(&m).problem.contains("does not read"));
        assert!(parse_devices("{\"Other\": 1}").is_err());
        assert!(parse_devices("{\"Devices\": 3}").is_err());
        assert!(parse_devices("{}").is_ok_and(|d| d.is_empty()));
    }

    #[test]
    fn no_esp_secure_boot_and_battery_are_said() {
        let r = Root::new();
        let mut sb = vec![6u8, 0, 0, 0, 1];
        r.dir("/sys/firmware/efi")
            .put("/usr/bin/fwupdmgr", "")
            .put("/proc/self/mounts", "/dev/nvme0n1p2 / btrfs rw 0 0\n")
            .put_bytes(SECURE_BOOT_VAR, &sb)
            .put("/sys/class/power_supply/BAT0/type", "Battery\n")
            .put("/sys/class/power_supply/BAT0/capacity", "18\n")
            .put("/sys/class/power_supply/AC/type", "Mains\n")
            .put("/sys/class/power_supply/AC/online", "0\n")
            // A mouse's battery is not the computer's.
            .put("/sys/class/power_supply/hid-mouse/type", "Battery\n")
            .put("/sys/class/power_supply/hid-mouse/scope", "Device\n")
            .consent(true);
        let m = r.machine(Script::default().out(GET, NO_ESP).code(UPDATES, 2));
        let st = read_status(&m);
        assert_eq!(st.facts.secure_boot, Some(true));
        assert_eq!(st.facts.battery, Some(18));
        assert!(st.facts.on_battery);
        let all = st.notes.join(" ");
        assert!(all.contains("EFI system partition is not mounted"), "{all}");
        assert!(all.contains("Secure Boot is on"), "{all}");
        assert!(all.contains("On battery (18%)"), "{all}");
        let j = status_json(&st);
        let sys = &j["devices"][0];
        assert_eq!(sys["state"], "cannot");
        assert!(
            sys["why"]
                .as_str()
                .is_some_and(|w| w.contains("EFI system partition")
                    && w.contains("fwupd: “UEFI ESP partition not detected or configured”")),
            "{sys}"
        );
        sb[4] = 0;
        r.put_bytes(SECURE_BOOT_VAR, &sb);
        assert_eq!(
            read_facts(&r.machine(Script::default())).secure_boot,
            Some(false)
        );
    }

    #[test]
    fn an_update_waits_for_the_charger_and_names_fwupds_problems() {
        let r = Root::new();
        r.uefi_laptop()
            .put("/sys/class/power_supply/AC/online", "0\n")
            .consent(true);
        let updates = LAPTOP_UPDATES.replace(
            "\"Problems\" : [ ]",
            "\"Problems\" : [ \"require-ac-power\", \"lid-is-closed\" ]",
        );
        let m = r.machine(Script::default().out(GET, LAPTOP).out(UPDATES, &updates));
        let mut st = read_status(&m);
        // The problems are on get-devices' copy in real output.
        for d in &mut st.devices {
            if d.id == CAPSULE_ID {
                d.problems = vec!["require-ac-power".into(), "lid-is-closed".into()];
            }
        }
        let e = plan(&st, CAPSULE_ID)
            .err()
            .map(|e| e.to_string())
            .unwrap_or_default();
        assert!(
            e.contains("Plug in the charger") && e.contains("Open the lid"),
            "{e}"
        );
        let j = status_json(&st);
        assert!(
            j["devices"][0]["why"]
                .as_str()
                .is_some_and(|w| w.contains("not now"))
        );
    }

    #[test]
    fn only_a_device_id_reaches_fwupdmgr() {
        assert!(valid_id(CAPSULE_ID));
        assert!(!valid_id("--force"));
        assert!(!valid_id(&"g".repeat(40)));
        let st = Status {
            installed: true,
            daemon: true,
            problem: String::new(),
            consent: Consent::Yes,
            lvfs_enabled: true,
            checked: true,
            devices: Vec::new(),
            facts: Facts::default(),
            notes: Vec::new(),
        };
        assert!(plan(&st, "; rm -rf /").is_err_and(|e| e.to_string().contains("not a device id")));
    }

    #[test]
    fn consent_on_turns_on_the_remote_and_the_timer_and_off_masks_it() {
        let r = Root::new();
        r.root_user().put(LVFS_CONF, SHIPPED_LVFS);
        let m = r.machine(
            Script::default()
                .code("systemctl unmask fwupd-refresh.timer", 0)
                .code("systemctl enable --now fwupd-refresh.timer", 0)
                .code("systemctl try-restart fwupd.service", 0),
        );
        assert!(set_consent(&m, true).is_ok_and(|s| s.contains("on")));
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(read_consent(r.0.path()), Consent::Yes);
        assert!(
            std::fs::read_to_string(r.0.path().join(LVFS_CONF.trim_start_matches('/')))
                .is_ok_and(|t| remote_enabled(&t))
        );
        let m = r.machine(
            Script::default()
                .code("systemctl disable --now fwupd-refresh.timer", 0)
                .code("systemctl mask fwupd-refresh.timer", 0)
                .code("systemctl try-restart fwupd.service", 0),
        );
        assert!(set_consent(&m, false).is_ok_and(|s| s.contains("off")));
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(read_consent(r.0.path()), Consent::No);
        assert!(
            std::fs::read_to_string(r.0.path().join(LVFS_CONF.trim_start_matches('/')))
                .is_ok_and(|t| !remote_enabled(&t))
        );
    }

    /// Audit (root boundaries): two consent changes interleaved (an on
    /// wrote yes, an off finished, then the on enabled the remote and the
    /// timer), leaving daily checks on with the answer no. A change now
    /// holds [`CONSENT_LOCK`] throughout: while another holds it, nothing
    /// is written and no timer is touched.
    #[test]
    fn a_consent_change_never_runs_beside_another() {
        let r = Root::new();
        r.root_user().consent(false);
        let dir = r.0.path().join("run/simurvan/lock");
        std::fs::create_dir_all(&dir).expect("lock dir");
        let other = std::fs::OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .open(dir.join("firmware-consent"))
            .expect("lock file");
        other.try_lock().expect("the lock is free");
        let m = r.machine(Script::default());
        let e = set_consent(&m, true).expect_err("refused");
        assert!(matches!(e, Error::Busy(_)), "{e}");
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        assert_eq!(read_consent(r.0.path()), Consent::No);
        assert!(
            std::fs::read_to_string(r.0.path().join(LVFS_CONF.trim_start_matches('/')))
                .is_ok_and(|t| !remote_enabled(&t))
        );
        drop(other);
        let m = r.machine(
            Script::default()
                .code("systemctl unmask fwupd-refresh.timer", 0)
                .code("systemctl enable --now fwupd-refresh.timer", 0)
                .code("systemctl try-restart fwupd.service", 0),
        );
        assert!(set_consent(&m, true).is_ok());
        assert_eq!(read_consent(r.0.path()), Consent::Yes);
    }

    #[test]
    fn consent_needs_root_and_refresh_needs_consent() {
        let r = Root::new();
        r.put("/proc/self/status", "Uid:\t1000\t1000\t1000\t1000\n");
        assert!(matches!(
            set_consent(&r.machine(Script::default()), true),
            Err(Error::NotRoot)
        ));
        // No call at all without consent.
        r.put("/usr/bin/fwupdmgr", "").put(LVFS_CONF, SHIPPED_LVFS);
        let m = r.machine(Script::default());
        assert!(refresh(&m).is_err_and(|e| e.to_string().contains("not asked")));
        assert_eq!(m.exec.seen().len(), 0);
        r.consent(true);
        let m = r.machine(Script::default().code("fwupdmgr refresh --no-unreported-check", 2));
        assert!(refresh(&m).is_ok_and(|s| s.contains("fresh already")));
        let m = r.machine(Script::default().fail(
            "fwupdmgr refresh --no-unreported-check",
            "Failed to download: Could not resolve host\n",
        ));
        assert!(refresh(&m).is_err_and(|e| e.to_string().contains("Could not resolve host")));
    }

    #[test]
    fn an_update_takes_a_snapshot_first_and_says_to_restart() {
        let r = Root::new();
        r.uefi_laptop().root_user().consent(true);
        let what = "simurvan firmware: System Firmware 0.1.58 to 0.1.60";
        let m = r.machine(
            Script::default()
                .out(GET, LAPTOP)
                .out(UPDATES, LAPTOP_UPDATES)
                .out(&format!("snapper --no-dbus -c root create --type pre --print-number --userdata important=yes --description {what}"), "41\n")
                .code(&format!("fwupdmgr update {CAPSULE_ID} --json --no-reboot-check --no-unreported-check --no-metadata-check --no-remote-check"), 0)
                .out(&format!("snapper --no-dbus -c root create --type post --pre-number 41 --print-number --userdata important=yes --description {what}"), "42\n"),
        );
        let said = apply(&m, CAPSULE_ID);
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(said.is_ok_and(|s| s.contains("restart to finish")));
    }

    #[test]
    fn no_snapshot_no_firmware_written() {
        let r = Root::new();
        r.uefi_laptop().root_user().consent(true);
        let m = r.machine(
            Script::default()
                .out(GET, LAPTOP)
                .out(UPDATES, LAPTOP_UPDATES)
                .any_fail("snapper --no-dbus -c root create --type pre", "no btrfs\n"),
        );
        assert!(apply(&m, CAPSULE_ID).is_err());
        assert!(m.exec.done());
        assert!(
            !m.exec
                .seen()
                .iter()
                .any(|c| c.starts_with("fwupdmgr update"))
        );
    }

    #[test]
    fn a_failed_update_names_the_snapshot_from_before() {
        let r = Root::new();
        r.uefi_laptop().root_user().consent(true);
        let m = r.machine(
            Script::default()
                .out(GET, LAPTOP)
                .out(UPDATES, LAPTOP_UPDATES)
                .any_out("snapper --no-dbus -c root create --type pre", "41\n")
                .code(&format!("fwupdmgr update {CAPSULE_ID} --json --no-reboot-check --no-unreported-check --no-metadata-check --no-remote-check"), 1)
                .any_out("snapper --no-dbus -c root create --type post", "42\n"),
        );
        assert!(apply(&m, CAPSULE_ID).is_err_and(|e| e.to_string().contains("snapshot 41")));
    }

    #[test]
    fn fwupds_reasons_are_said_in_plain_words_with_its_own() {
        for (e, want) in [
            (
                "UEFI ESP partition not detected or configured",
                "EFI system partition",
            ),
            (
                "Not updatable as UEFI capsule updates not enabled in firmware setup",
                "capsule updates are off",
            ),
            (
                "Secure Boot is enabled and shim is not installed",
                "Secure Boot is on",
            ),
            ("System not booted in UEFI mode", "legacy BIOS"),
            ("something new", "fwupd cannot update"),
        ] {
            let w = explain_update_error(e);
            assert!(w.contains(want) && w.contains(e), "{e}: {w}");
        }
        assert!(explain_problem("require-ac-power").contains("charger"));
        assert_eq!(explain_problem("new-thing"), "fwupd: new-thing");
    }
}
