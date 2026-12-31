//! The Update and System groups of the Simurvan menu, the About panel and
//! the Date and time panel (ADR 0218): `simurvan system ...`.
//!
//! `about` and `time` only read the machine and print JSON for the shell.
//! The rest each do one thing and say on stdout, in one line, what they
//! did; on failure the line on stderr says what to do instead. What needs
//! root goes through the system service that owns it (timedated, logind),
//! which asks polkit, so the system's own password window appears; nothing
//! here runs as root or builds a shell command from a person's words.

use crate::{EXIT_FAILED, EXIT_USAGE};
use serde::Serialize;
use simurvan_system::Exec;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Stdio};
use std::time::Duration;

/// How long a read-only helper (`df`, `lspci`, `busctl`, `timedatectl`)
/// gets before it is stopped.
const READ_LIMIT: Duration = Duration::from_secs(5);
/// How long each `bluetoothctl` gets. With the Bluetooth daemon not on the
/// bus it waits for it for ever, even with its own `--timeout`, so it is
/// stopped from outside (coreutils `timeout`).
const BT_LIMIT: Duration = Duration::from_secs(10);
/// coreutils `timeout`, by its full path as `simurvan_system::Bounded` runs it.
const TIMEOUT: &str = "/usr/bin/timeout";
/// Where the kernel lists Bluetooth adapters (`hci0`, ...).
const BT_CLASS: &str = "/sys/class/bluetooth";
/// The running Hyprland's binary was replaced by an update (ADR 0351):
/// the post-transaction hook left `simurvan-desktop-stale` in this
/// Hyprland's own instance dir (`$XDG_RUNTIME_DIR/hypr/<signature>`), so
/// a later Hyprland in the same login never inherits the mark.
#[must_use]
pub fn desktop_replaced(
    runtime_dir: Option<&std::ffi::OsStr>,
    signature: Option<&std::ffi::OsStr>,
) -> bool {
    desktop_marked(runtime_dir, signature, "simurvan-desktop-stale")
}

/// Whether this Hyprland's instance dir holds the mark `name` the update
/// hooks leave (`simurvan-desktop-stale`, `simurvan-paused`; ADR 0338,
/// 0351). A signature that is not one plain name is never marked.
#[must_use]
pub fn desktop_marked(
    runtime_dir: Option<&std::ffi::OsStr>,
    signature: Option<&std::ffi::OsStr>,
    name: &str,
) -> bool {
    let (Some(d), Some(sig)) = (runtime_dir, signature) else {
        return false;
    };
    let sig = std::path::Path::new(sig);
    let mut parts = sig.components();
    let one_name = matches!(
        (parts.next(), parts.next()),
        (Some(std::path::Component::Normal(_)), None)
    );
    one_name
        && std::path::Path::new(d)
            .join("hypr")
            .join(sig)
            .join(name)
            .exists()
}

/// The shell, as the session starts it (`/usr/share/simurvan/bin/session`).
pub const SHELL_DIR: &str = "/usr/share/simurvan/shell";
const CLIENT_ENV: &str = "/usr/share/simurvan/bin/client-env";
/// The terminal chosen in Default apps (ADR 0259), with a title and a
/// command: `simurvan defaults open terminal --title T -- COMMAND`.
const TERMINAL: &str = "simurvan";
const IN_TERMINAL: [&str; 3] = ["defaults", "open", "terminal"];

/// What the About panel shows.
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct About {
    /// "Simurvan 0.1.0-alpha.2", from os-release.
    pub system: String,
    pub version: String,
    pub build: String,
    pub kernel: String,
    pub hostname: String,
    /// The maker and model, when the firmware names them truly.
    pub model: String,
    pub cpu: String,
    pub cores: u32,
    pub memory_bytes: u64,
    pub gpus: Vec<String>,
    pub disk_bytes: u64,
    pub disk_free_bytes: u64,
    pub uptime_seconds: u64,
    /// "UEFI" or "BIOS".
    pub boot: String,
    pub firmware_version: String,
    pub architecture: String,
    /// logind says this machine can hibernate (swap big enough, resume set).
    pub can_hibernate: bool,
    /// logind can restart into the firmware's setup screen.
    pub can_firmware_setup: bool,
    // ADR 0257, the About room.
    /// The channel updates come from: `stable`, `testing` or `nightly`.
    pub channel: String,
    /// The build of the simurvan package (`r1234.gabcdef12`).
    pub revision: String,
    /// When that package was built (unix time).
    pub built_at: u64,
    /// The desktop shell's runtime and the compositor, as pacman has them.
    pub quickshell_version: String,
    pub hyprland_version: String,
    /// Memory free to use now (`MemAvailable`).
    pub memory_available_bytes: u64,
    /// How many packages are installed.
    pub packages: u32,
    /// When the installer finished this system (unix time).
    pub installed_at: u64,
    /// When the last update that changed the system started (unix time).
    pub updated_at: u64,
    /// The screens that are on (only inside the desktop session).
    pub displays: Vec<crate::about_panel::AboutScreen>,
    /// The project's page, as os-release names it (`HOME_URL`).
    pub home_url: String,
    // ADR 0257: the hardware as it is, every item of it.
    /// Every graphics card, the one showing the screens marked.
    pub graphics: Vec<crate::about_panel::AboutGpu>,
    /// Processor sockets and physical cores (0 when /proc/cpuinfo does not
    /// say); `cores` above is the threads.
    pub cpu_sockets: u32,
    pub cpu_cores: u32,
    /// The computer's own batteries; none on a desktop.
    pub batteries: Vec<crate::about_panel::AboutBattery>,
    /// `laptop`, `desktop`, `tablet`, `all-in-one`, `server` or empty.
    pub chassis: String,
    /// The hypervisor's id (`kvm`) in a virtual machine, else empty.
    pub virtualization: String,
    /// Other internal drives that are mounted, besides `/`.
    pub drives: Vec<crate::about_panel::AboutDrive>,
}

/// What the Date and time panel shows.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct Time {
    pub timezone: String,
    /// The clock follows the network (systemd-timesyncd).
    pub ntp: bool,
    /// The clock has been set from the network.
    pub synced: bool,
    pub zones: Vec<String>,
}

/// One action of the Update and System groups.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Action {
    TimeSync,
    Timezone(String),
    WifiRestart,
    BluetoothRestart,
    SoundRestart,
    ShellRestart,
    Password,
    Doctor,
    FirmwareSetup,
}

/// A program started on its own, its output not waited for (a terminal, the
/// shell): it outlives this command.
pub trait Detach {
    /// # Errors
    /// When the program cannot be started.
    fn detach(&self, program: &str, args: &[&str]) -> std::io::Result<()>;
}

/// Starts a program in a session of its own with nothing attached.
#[derive(Debug, Clone, Copy)]
pub struct RealDetach;

impl Detach for RealDetach {
    fn detach(&self, program: &str, args: &[&str]) -> std::io::Result<()> {
        let status = Command::new("setsid")
            .arg("-f")
            .arg(program)
            .args(args)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()?;
        if status.success() {
            Ok(())
        } else {
            Err(std::io::Error::other(format!(
                "setsid {program} exited {status}"
            )))
        }
    }
}

/// Where `/proc`, `/sys` and `/etc` are: `/` on a machine, a folder in tests.
#[derive(Debug, Clone)]
pub struct Root(pub PathBuf);

impl Root {
    fn read(&self, path: &str) -> String {
        std::fs::read_to_string(self.0.join(path.trim_start_matches('/'))).unwrap_or_default()
    }
    fn exists(&self, path: &str) -> bool {
        self.0.join(path.trim_start_matches('/')).exists()
    }
    /// A name in the folder `dir` starts with `prefix`.
    fn lists(&self, dir: &str, prefix: &str) -> bool {
        std::fs::read_dir(self.0.join(dir.trim_start_matches('/'))).is_ok_and(|d| {
            d.flatten()
                .any(|e| e.file_name().to_string_lossy().starts_with(prefix))
        })
    }
}

/// `program` run by `exec` under coreutils `timeout`: stopped, with what it
/// started, once it has run for `limit`, then killed two seconds later.
fn limited(
    exec: &dyn Exec,
    limit: Duration,
    program: &str,
    args: &[&str],
) -> Result<String, simurvan_system::Error> {
    let secs = limit.as_secs().max(1).to_string();
    let mut with = vec!["--kill-after=2", "--", secs.as_str(), program];
    with.extend_from_slice(args);
    exec.output(TIMEOUT, &with)
}

// ---- Reading the machine

/// `KEY="value"` lines (os-release): the value of `key`, unquoted.
pub fn os_release_value(text: &str, key: &str) -> String {
    text.lines()
        .find_map(|l| l.strip_prefix(key).and_then(|r| r.strip_prefix('=')))
        .map(|v| v.trim().trim_matches('"').trim_matches('\'').to_owned())
        .unwrap_or_default()
}

/// Firmware fields that name nothing ("To Be Filled By O.E.M.", "System
/// Product Name", "Default string") are left out.
pub fn real_dmi(v: &str) -> Option<String> {
    let v = v.trim();
    let lower = v.to_ascii_lowercase();
    let junk = [
        "to be filled by o.e.m.",
        "system product name",
        "system manufacturer",
        "default string",
        "not applicable",
        "not specified",
        "none",
        "o.e.m.",
        "oem",
        "unknown",
        "123456789",
    ];
    (!v.is_empty() && !junk.contains(&lower.as_str())).then(|| v.to_owned())
}

/// `LENOVO` + `21CB` + `ThinkPad X1 Carbon Gen 10` → the model as a person
/// knows it: the vendor and the version when the product is only a code.
pub fn model(vendor: &str, product: &str, version: &str) -> String {
    let vendor = real_dmi(vendor);
    let product = real_dmi(product);
    let version = real_dmi(version);
    // Lenovo puts the name in product_version and a code in product_name.
    let lenovo = vendor
        .as_deref()
        .is_some_and(|x| x.eq_ignore_ascii_case("lenovo"));
    let name = match version {
        Some(v) if lenovo && v.contains(' ') && v.chars().any(char::is_alphabetic) => Some(v),
        _ => product,
    };
    match (vendor, name) {
        (Some(v), Some(n)) if n.to_ascii_lowercase().starts_with(&v.to_ascii_lowercase()) => n,
        (Some(v), Some(n)) => format!("{} {n}", title_vendor(&v)),
        (Some(v), None) => title_vendor(&v),
        (None, Some(n)) => n,
        (None, None) => String::new(),
    }
}

/// `LENOVO` → Lenovo, `ASUSTeK COMPUTER INC.` → ASUS; others kept.
fn title_vendor(v: &str) -> String {
    let l = v.to_ascii_lowercase();
    if l.starts_with("asustek") {
        return "ASUS".into();
    }
    if l.starts_with("hewlett-packard") || l == "hp" {
        return "HP".into();
    }
    if l.starts_with("micro-star") {
        return "MSI".into();
    }
    if l.starts_with("dell") {
        return "Dell".into();
    }
    if l == "lenovo" {
        return "Lenovo".into();
    }
    if l.starts_with("qemu") {
        return "QEMU".into();
    }
    v.trim_end_matches(" Inc.")
        .trim_end_matches(" Corporation")
        .to_owned()
}

/// The processor's name and how many threads, from /proc/cpuinfo. Arm
/// machines name no model there; the device tree's model is used then.
pub fn cpu(cpuinfo: &str, fallback: &str) -> (String, u32) {
    let count = cpuinfo
        .lines()
        .filter(|l| l.starts_with("processor"))
        .count();
    let name = cpuinfo
        .lines()
        .find_map(|l| {
            let (k, v) = l.split_once(':')?;
            matches!(k.trim(), "model name" | "Model" | "cpu model").then(|| v.trim().to_owned())
        })
        .filter(|n| !n.is_empty())
        .unwrap_or_else(|| fallback.trim().trim_end_matches('\0').to_owned());
    // "Intel(R) Core(TM) i7-1165G7 CPU @ 2.80GHz" → "Intel Core i7-1165G7".
    let name = name
        .replace("(R)", "")
        .replace("(TM)", "")
        .replace("(tm)", "")
        .split(" CPU @")
        .next()
        .unwrap_or_default()
        .split(" @ ")
        .next()
        .unwrap_or_default()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ");
    let name = name
        .strip_suffix(" Processor")
        .map_or(name.clone(), str::to_owned);
    (name, u32::try_from(count).unwrap_or(0))
}

/// `MemTotal` from /proc/meminfo, in bytes.
pub fn memory(meminfo: &str) -> u64 {
    meminfo
        .lines()
        .find_map(|l| l.strip_prefix("MemTotal:"))
        .and_then(|r| r.split_whitespace().next()?.parse::<u64>().ok())
        .map_or(0, |kib| kib * 1024)
}

/// Seconds since boot from /proc/uptime.
pub fn uptime(text: &str) -> u64 {
    text.split_whitespace()
        .next()
        .and_then(|s| s.split('.').next()?.parse().ok())
        .unwrap_or(0)
}

/// `df -B1 --output=size,avail /`: total and free bytes.
pub fn disk(df: &str) -> (u64, u64) {
    df.lines()
        .nth(1)
        .and_then(|l| {
            let mut it = l.split_whitespace().map(str::parse::<u64>);
            Some((it.next()?.ok()?, it.next()?.ok()?))
        })
        .unwrap_or((0, 0))
}

/// `lspci -mm`: the graphics devices, as "vendor device".
pub fn gpus(lspci: &str) -> Vec<String> {
    crate::about_panel::lspci_gpus(lspci)
        .into_iter()
        .map(|(_, name)| name)
        .collect()
}

/// `busctl call ... CanHibernate` answers `s "yes"`.
pub fn logind_yes(answer: &str) -> bool {
    answer.trim() == "s \"yes\""
}

/// `busctl get-property ... Connectivity` answers `u 4` when
/// `NetworkManager` reaches the internet (`NM_CONNECTIVITY_FULL`).
pub fn connectivity_full(answer: &str) -> bool {
    answer.trim() == "u 4"
}

/// The internet is reached, as `NetworkManager` says. No `NetworkManager`,
/// or no answer: not online.
pub fn online(exec: &dyn Exec) -> bool {
    exec.output(
        "busctl",
        &[
            "get-property",
            "org.freedesktop.NetworkManager",
            "/org/freedesktop/NetworkManager",
            "org.freedesktop.NetworkManager",
            "Connectivity",
        ],
    )
    .is_ok_and(|a| connectivity_full(&a))
}

/// `timedatectl show`: `Timezone`, `NTP` and `NTPSynchronized`.
pub fn time_show(text: &str) -> (String, bool, bool) {
    let get = |k: &str| os_release_value(text, k);
    (
        get("Timezone"),
        get("NTP") == "yes",
        get("NTPSynchronized") == "yes",
    )
}

fn logind(exec: &dyn Exec, method: &str) -> bool {
    exec.output(
        "busctl",
        &[
            "call",
            "org.freedesktop.login1",
            "/org/freedesktop/login1",
            "org.freedesktop.login1.Manager",
            method,
        ],
    )
    .is_ok_and(|a| logind_yes(&a))
}

/// Everything the About panel shows, read now. `session`: inside the
/// desktop session, where the compositor can be asked about the screens.
pub fn read_about(root: &Root, exec: &dyn Exec, session: bool) -> About {
    use crate::about_panel as more;
    let os = root.read("/etc/os-release");
    let name = os_release_value(&os, "NAME");
    let version = os_release_value(&os, "VERSION");
    let version = if version.is_empty() {
        os_release_value(&os, "VERSION_ID")
    } else {
        version
    };
    let (packages, found) = more::packages(
        &root.0.join(more::LOCAL_DB.trim_start_matches('/')),
        &["simurvan", "quickshell", "hyprland"],
    );
    let (release, revision) = more::simurvan_version(&found[0]);
    // os-release names no version (system/usr/share/simurvan/bin/identity):
    // the simurvan package's is the system's.
    let version = if version.is_empty() { release } else { version };
    let built_at = if found[0].is_empty() {
        0
    } else {
        more::build_date(&root.read(&format!("{}/simurvan-{}/desc", more::LOCAL_DB, found[0])))
    };
    let meminfo = root.read("/proc/meminfo");
    let (cpu, cores) = cpu(
        &root.read("/proc/cpuinfo"),
        &root.read("/proc/device-tree/model"),
    );
    let (disk_bytes, disk_free_bytes) = exec
        .output("df", &["-B1", "--output=size,avail", "/"])
        .map_or((0, 0), |o| disk(&o));
    let uefi = root.exists("/sys/firmware/efi");
    let lspci = exec.output("lspci", &["-mm"]).unwrap_or_default();
    let (cpu_sockets, cpu_cores) = more::cpu_layout(&root.read("/proc/cpuinfo"));
    let sys = root.0.join("sys");
    let graphics = more::graphics(&sys, &more::lspci_gpus(&lspci), &|| {
        root.read(more::PCI_IDS)
    });
    About {
        system: if name.is_empty() {
            "Simurvan".into()
        } else {
            name
        },
        version,
        build: os_release_value(&os, "BUILD_ID"),
        kernel: root.read("/proc/sys/kernel/osrelease").trim().to_owned(),
        hostname: root.read("/proc/sys/kernel/hostname").trim().to_owned(),
        model: model(
            &root.read("/sys/class/dmi/id/sys_vendor"),
            &root.read("/sys/class/dmi/id/product_name"),
            &root.read("/sys/class/dmi/id/product_version"),
        ),
        cpu,
        cores,
        memory_bytes: memory(&meminfo),
        gpus: gpus(&lspci),
        disk_bytes,
        disk_free_bytes,
        uptime_seconds: uptime(&root.read("/proc/uptime")),
        boot: if uefi { "UEFI" } else { "BIOS" }.into(),
        firmware_version: real_dmi(&root.read("/sys/class/dmi/id/bios_version"))
            .unwrap_or_default(),
        architecture: std::env::consts::ARCH.into(),
        can_hibernate: logind(exec, "CanHibernate"),
        can_firmware_setup: uefi && logind(exec, "CanRebootToFirmwareSetup"),
        home_url: os_release_value(&os, "HOME_URL"),
        channel: more::channel(&root.read("/etc/pacman.conf")),
        revision,
        built_at,
        quickshell_version: more::plain_version(&found[1]),
        hyprland_version: more::plain_version(&found[2]),
        memory_available_bytes: more::memory_available(&meminfo),
        packages,
        installed_at: more::written_at(&root.0.join(more::INSTALLED_MARK.trim_start_matches('/'))),
        updated_at: more::last_update(
            &root.read(simurvan_system::journal::LAST_UPDATED),
            &root.read(simurvan_system::journal::PATH),
        ),
        displays: if session {
            exec.output("hyprctl", &["-j", "monitors"])
                .map(|o| more::screens(&o))
                .unwrap_or_default()
        } else {
            Vec::new()
        },
        graphics,
        cpu_sockets,
        cpu_cores,
        batteries: more::batteries(&sys),
        chassis: more::chassis(&root.read("/sys/class/dmi/id/chassis_type")),
        virtualization: exec
            .output("systemd-detect-virt", &["--vm"])
            .map(|o| more::hypervisor(&o))
            .unwrap_or_default(),
        drives: other_drives(root, exec),
    }
}

/// The other internal drives that are mounted, each with its size and what
/// is free (one `df` call, none when there are none).
fn other_drives(root: &Root, exec: &dyn Exec) -> Vec<crate::about_panel::AboutDrive> {
    use crate::about_panel as more;
    let mounts = more::drive_mounts(&root.read("/proc/self/mounts"), &root.0.join("sys"));
    if mounts.is_empty() {
        return Vec::new();
    }
    let mut args = vec!["-B1", "--output=target,size,avail", "--"];
    args.extend(mounts.iter().map(String::as_str));
    exec.output("df", &args)
        .map(|o| more::drives(&o))
        .unwrap_or_default()
}

/// The time zone, network time and the zones to choose from.
///
/// # Errors
/// When timedated does not answer.
pub fn read_time(exec: &dyn Exec) -> Result<Time, String> {
    let show = exec
        .output("timedatectl", &["show"])
        .map_err(|e| format!("timedatectl show: {e}"))?;
    let (timezone, ntp, synced) = time_show(&show);
    let zones = exec
        .output("timedatectl", &["list-timezones"])
        .map(|o| {
            o.lines()
                .map(str::trim)
                .filter(|l| !l.is_empty())
                .map(str::to_owned)
                .collect()
        })
        .unwrap_or_default();
    Ok(Time {
        timezone,
        ntp,
        synced,
        zones,
    })
}

// ---- Acting

/// What happened, in a line for the notification.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Done {
    pub title: String,
    pub body: String,
}

/// Why it did not happen, with what to do instead.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Failed {
    pub title: String,
    pub body: String,
    /// A mistake in what was asked (exit 2), not in the machine (exit 1).
    pub usage: bool,
}

fn failed(title: &str, body: &str) -> Failed {
    Failed {
        title: title.into(),
        body: body.into(),
        usage: false,
    }
}
fn done(title: &str, body: &str) -> Done {
    Done {
        title: title.into(),
        body: body.into(),
    }
}

/// Run one action. `pause` is the wait between off and on.
///
/// # Errors
/// What went wrong, worded for the person.
#[allow(
    clippy::too_many_lines,
    reason = "one arm per action, each short and read top to bottom"
)]
pub fn run(
    action: &Action,
    root: &Root,
    exec: &dyn Exec,
    detach: &dyn Detach,
    pause: Duration,
) -> Result<Done, Failed> {
    match action {
        Action::TimeSync => {
            // Turning network time off and on starts systemd-timesyncd anew,
            // which asks its servers at once. timedated asks polkit.
            exec.output("timedatectl", &["set-ntp", "false"])
                .and_then(|_| exec.output("timedatectl", &["set-ntp", "true"]))
                .map_err(|_| failed("The time was not set", "Setting the time from the network was not allowed, or systemd-timesyncd did not start."))?;
            Ok(done(
                "Time set from the network",
                "The clock follows the network time again.",
            ))
        }
        Action::Timezone(zone) => {
            let known = exec
                .output("timedatectl", &["list-timezones"])
                .map_err(|_| {
                    failed("The time zone was not changed", "timedated did not answer.")
                })?;
            // Only a zone the system lists: never a path or an option.
            if zone.is_empty() || !known.lines().any(|l| l.trim() == zone) {
                return Err(Failed {
                    title: "Unknown time zone".into(),
                    body: format!("“{zone}” is not a time zone this system knows."),
                    usage: true,
                });
            }
            exec.output("timedatectl", &["set-timezone", zone])
                .map_err(|_| {
                    failed(
                        "The time zone was not changed",
                        &format!("Changing it to {zone} was not allowed."),
                    )
                })?;
            Ok(Done {
                title: format!("Time zone: {zone}"),
                body: format!("The clock shows {zone} time now."),
            })
        }
        Action::WifiRestart => {
            exec.output("nmcli", &["radio", "wifi", "off"])
                .map_err(|_| {
                    failed(
                        "Wi-Fi was not restarted",
                        "NetworkManager did not turn Wi-Fi off.",
                    )
                })?;
            std::thread::sleep(pause);
            exec.output("nmcli", &["radio", "wifi", "on"])
                .map_err(|_| {
                    failed(
                        "Wi-Fi is off",
                        "NetworkManager did not turn Wi-Fi on again. The Wi-Fi panel turns it on.",
                    )
                })?;
            Ok(done(
                "Wi-Fi restarted",
                "It joins your network again on its own.",
            ))
        }
        Action::BluetoothRestart => {
            // No adapter: the kernel lists none and bluetooth.service does
            // not start (its ConditionPathIsDirectory), so there is no BlueZ
            // for bluetoothctl to wait for. Said at once, as the panel says it.
            if !root.lists(BT_CLASS, "hci") {
                return Err(failed(
                    "Bluetooth was not restarted",
                    "No Bluetooth adapter found.",
                ));
            }
            // Bounded: with BlueZ stopped it would wait for it for ever.
            let bt = |args: &[&str]| limited(exec, BT_LIMIT, "bluetoothctl", args);
            // bluetoothctl exits 0 even when the adapter refused; its words say.
            let said = |o: &str| o.contains("succeeded");
            let off = bt(&["power", "off"])
                .map_err(|_| failed("Bluetooth was not restarted", "BlueZ is not running."))?;
            if !said(&off) {
                return Err(failed(
                    "Bluetooth was not restarted",
                    "There is no Bluetooth adapter, or it is blocked.",
                ));
            }
            std::thread::sleep(pause);
            let on = bt(&["power", "on"]).unwrap_or_default();
            if !said(&on) {
                return Err(failed(
                    "Bluetooth is off",
                    "The adapter did not turn on again. The Bluetooth panel turns it on.",
                ));
            }
            Ok(done(
                "Bluetooth restarted",
                "Paired devices connect again on their own.",
            ))
        }
        Action::SoundRestart => {
            exec.output(
                "systemctl",
                &[
                    "--user",
                    "restart",
                    "pipewire.service",
                    "pipewire-pulse.service",
                    "wireplumber.service",
                ],
            )
            .map_err(|_| {
                failed(
                    "Sound was not restarted",
                    "PipeWire or WirePlumber did not start again.",
                )
            })?;
            Ok(done(
                "Sound restarted",
                "An app that was playing may need to start its sound again.",
            ))
        }
        Action::ShellRestart => {
            // Hyprland's config read again first (ADR 0338): an error it
            // kept from a reload half way through an update goes with it.
            // Bounded (review on #397): a Hyprland that stops answering
            // never holds the restart.
            // Not a Hyprland whose binary an update replaced (ADR 0351):
            // it predates the config installed with it, and reading it
            // would show errors for what it does not know.
            if !desktop_replaced(
                std::env::var_os("XDG_RUNTIME_DIR").as_deref(),
                std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").as_deref(),
            ) {
                let _ = limited(exec, READ_LIMIT, "hyprctl", &["reload"]);
            }
            // Stopped, then started in a session of its own; the shell's
            // watch leaves a start by someone else alone (ADR 0161).
            let pattern = format!("qs -p {SHELL_DIR}");
            let uid = exec
                .output("id", &["-u"])
                .map(|u| u.trim().to_owned())
                .unwrap_or_default();
            let _ = exec.output("pkill", &["-u", &uid, "-x", "-f", &pattern]);
            for _ in 0..20 {
                if exec
                    .output("pgrep", &["-u", &uid, "-x", "-f", &pattern])
                    .is_err()
                {
                    break;
                }
                std::thread::sleep(Duration::from_millis(100));
            }
            let _ = exec.output("pkill", &["-KILL", "-u", &uid, "-x", "-f", &pattern]);
            detach
                .detach(CLIENT_ENV, &["--shell", "qs", "-p", SHELL_DIR])
                .map_err(|_| {
                    failed(
                        "The desktop shell did not start",
                        &format!("Press Super+Return for a terminal and run: qs -p {SHELL_DIR}"),
                    )
                })?;
            Ok(done("Desktop shell restarted", ""))
        }
        Action::Password => {
            detach
                .detach(
                    TERMINAL,
                    &[
                        IN_TERMINAL[0],
                        IN_TERMINAL[1],
                        IN_TERMINAL[2],
                        "--title",
                        "Change password",
                        "--",
                        "passwd",
                    ],
                )
                .map_err(|_| {
                    failed(
                        "Cannot change the password here",
                        "The terminal did not open. Run passwd in a terminal.",
                    )
                })?;
            Ok(done(
                "Change password",
                "Type the password you use now, then the new one twice.",
            ))
        }
        Action::Doctor => {
            // The window stays until Enter, so the result can be read.
            detach
                .detach(
                    TERMINAL,
                    &[
                        IN_TERMINAL[0],
                        IN_TERMINAL[1],
                        IN_TERMINAL[2],
                        "--title",
                        "Health check",
                        "--",
                        "sh",
                        "-c",
                        "simurvan doctor; printf '\\nPress Enter to close. '; read -r _",
                    ],
                )
                .map_err(|_| {
                    failed(
                        "Cannot show the health check",
                        "The terminal did not open. Run simurvan doctor in a terminal.",
                    )
                })?;
            Ok(done("Health check", ""))
        }
        Action::FirmwareSetup => {
            if !root.exists("/sys/firmware/efi") {
                return Err(failed(
                    "No firmware setup to restart into",
                    "This computer did not start through UEFI. Press its setup key while it starts.",
                ));
            }
            if !logind(exec, "CanRebootToFirmwareSetup") {
                return Err(failed(
                    "Cannot restart into the firmware setup",
                    "This computer's firmware does not let the system open its setup. Press its setup key (often F2, F10, F12 or Del) while it starts.",
                ));
            }
            exec.output("systemctl", &["reboot", "--firmware-setup"])
                .map_err(|_| failed("Did not restart", "Restarting was not allowed."))?;
            Ok(done("Restarting into the firmware setup", ""))
        }
    }
}

// ---- The commands

fn bounded() -> simurvan_system::Bounded {
    simurvan_system::Bounded(READ_LIMIT)
}

fn print_json<T: Serialize>(v: &T) -> ExitCode {
    match serde_json::to_string(v) {
        Ok(j) => crate::emit(&(j + "\n")).err().unwrap_or(ExitCode::SUCCESS),
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_FAILED)
        }
    }
}

/// `simurvan system about`.
pub fn about() -> ExitCode {
    // Inside the desktop session the compositor names its screens.
    let session = std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").is_some_and(|v| !v.is_empty());
    print_json(&read_about(&Root("/".into()), &bounded(), session))
}

/// `simurvan system online`: exit 0 when the internet is reached, 1 when
/// not (the shell's update check on its own runs only then).
pub fn online_cmd() -> ExitCode {
    if online(&bounded()) {
        ExitCode::SUCCESS
    } else {
        ExitCode::from(EXIT_FAILED)
    }
}

/// `simurvan system time`.
pub fn time() -> ExitCode {
    match read_time(&bounded()) {
        Ok(t) => print_json(&t),
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_FAILED)
        }
    }
}

/// `simurvan system <action>`: stdout "title\tbody" when done; stderr
/// "error: title: body" when not.
pub fn act(action: &Action) -> ExitCode {
    // Actions that wait for a person (polkit) take no time limit.
    let r = run(
        action,
        &Root(Path::new("/").into()),
        &simurvan_system::System,
        &RealDetach,
        Duration::from_secs(1),
    );
    match r {
        Ok(d) => crate::emit(&format!("{}\t{}\n", d.title, d.body))
            .err()
            .unwrap_or(ExitCode::SUCCESS),
        Err(f) => {
            eprintln!("error: {}: {}", f.title, f.body);
            ExitCode::from(if f.usage { EXIT_USAGE } else { EXIT_FAILED })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use simurvan_system::Error;
    use std::cell::RefCell;

    /// Every call expected in order: (command line, Ok(out) | Err(())).
    #[derive(Debug, Default)]
    struct Calls {
        want: RefCell<Vec<(String, Result<String, ()>)>>,
        seen: RefCell<Vec<String>>,
    }
    impl Calls {
        fn new(want: &[(&str, Result<&str, ()>)]) -> Self {
            Self {
                want: RefCell::new(
                    want.iter()
                        .map(|(c, r)| ((*c).to_owned(), r.map(str::to_owned)))
                        .collect(),
                ),
                seen: RefCell::default(),
            }
        }
        fn all_made(&self) -> bool {
            self.want.borrow().is_empty()
        }
    }
    impl Exec for Calls {
        fn output(&self, program: &str, args: &[&str]) -> Result<String, Error> {
            let cmd = std::iter::once(program)
                .chain(args.iter().copied())
                .collect::<Vec<_>>()
                .join(" ");
            self.seen.borrow_mut().push(cmd.clone());
            let mut w = self.want.borrow_mut();
            if w.is_empty() {
                return Err(Error::Invalid(format!("unexpected: {cmd}")));
            }
            let (want, r) = w.remove(0);
            if want != cmd {
                return Err(Error::Invalid(format!("expected `{want}`, got `{cmd}`")));
            }
            r.map_err(|()| Error::Failed {
                program: program.into(),
                code: Some(1),
                stderr: String::new(),
            })
        }
        fn live(&self, program: &str, args: &[&str]) -> Result<i32, Error> {
            self.output(program, args).map(|_| 0)
        }
    }
    #[derive(Debug, Default)]
    struct Spawned(RefCell<Vec<String>>, bool);
    impl Detach for Spawned {
        fn detach(&self, program: &str, args: &[&str]) -> std::io::Result<()> {
            self.0.borrow_mut().push(
                std::iter::once(program)
                    .chain(args.iter().copied())
                    .collect::<Vec<_>>()
                    .join(" "),
            );
            if self.1 {
                Err(std::io::Error::other("no"))
            } else {
                Ok(())
            }
        }
    }
    fn no_root() -> Root {
        Root("/nonexistent-simurvan-test-root".into())
    }
    fn go(a: &Action, calls: &Calls) -> Result<Done, Failed> {
        run(a, &no_root(), calls, &Spawned::default(), Duration::ZERO)
    }
    const LOGIND: &str =
        "busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager";

    #[test]
    fn os_release_values_unquoted() {
        let t = "NAME=\"Simurvan\"\nVERSION=\"0.1.0-alpha.2\"\nVERSION_ID=0.1.0\nBUILD_ID='2026-12-16'\n";
        assert_eq!(os_release_value(t, "NAME"), "Simurvan");
        assert_eq!(os_release_value(t, "VERSION"), "0.1.0-alpha.2");
        assert_eq!(os_release_value(t, "VERSION_ID"), "0.1.0");
        assert_eq!(os_release_value(t, "BUILD_ID"), "2026-12-16");
        assert_eq!(os_release_value(t, "ID"), "");
    }

    #[test]
    fn the_model_as_a_person_knows_it() {
        assert_eq!(
            model("LENOVO\n", "21CB\n", "ThinkPad X1 Carbon Gen 10\n"),
            "Lenovo ThinkPad X1 Carbon Gen 10"
        );
        assert_eq!(model("Dell Inc.", "XPS 13 9310", "1.0"), "Dell XPS 13 9310");
        assert_eq!(
            model("ASUSTeK COMPUTER INC.", "Zenbook UX425EA", ""),
            "ASUS Zenbook UX425EA"
        );
        assert_eq!(
            model(
                "Framework",
                "Framework Laptop 13 (AMD Ryzen 7040Series)",
                "A6"
            ),
            "Framework Laptop 13 (AMD Ryzen 7040Series)"
        );
        assert_eq!(
            model(
                "To Be Filled By O.E.M.",
                "System Product Name",
                "Default string"
            ),
            ""
        );
        assert_eq!(
            model("QEMU", "Standard PC (Q35 + ICH9, 2009)", "pc-q35-9.0"),
            "QEMU Standard PC (Q35 + ICH9, 2009)"
        );
    }

    #[test]
    fn the_processor_named_plainly() {
        let intel = "processor\t: 0\nmodel name\t: 11th Gen Intel(R) Core(TM) i7-1165G7 @ 2.80GHz\nprocessor\t: 1\nmodel name\t: x\n";
        assert_eq!(cpu(intel, ""), ("11th Gen Intel Core i7-1165G7".into(), 2));
        let amd = "processor\t: 0\nmodel name\t: AMD Ryzen 7 7840U w/ Radeon 780M Graphics\n";
        assert_eq!(
            cpu(amd, ""),
            ("AMD Ryzen 7 7840U w/ Radeon 780M Graphics".into(), 1)
        );
        let old = "processor : 0\nmodel name : Intel(R) Core(TM) i5-4300U CPU @ 1.90GHz\n";
        assert_eq!(cpu(old, "").0, "Intel Core i5-4300U");
        let arm = "processor\t: 0\nBogoMIPS\t: 48.00\nprocessor\t: 1\n";
        assert_eq!(
            cpu(arm, "Apple MacBook Air (M1, 2020)\0"),
            ("Apple MacBook Air (M1, 2020)".into(), 2)
        );
    }

    #[test]
    fn memory_disk_uptime_gpus() {
        assert_eq!(
            memory("MemTotal:       16127772 kB\nMemFree: 1 kB\n"),
            16_127_772 * 1024
        );
        assert_eq!(memory(""), 0);
        assert_eq!(
            disk("1B-blocks  Avail\n512000000000 300000000000\n"),
            (512_000_000_000, 300_000_000_000)
        );
        assert_eq!(disk("garbage"), (0, 0));
        assert_eq!(uptime("12345.67 9999.00\n"), 12345);
        let l = "00:02.0 \"VGA compatible controller\" \"Intel Corporation\" \"TigerLake-LP GT2 [Iris Xe Graphics]\" -r01 \"Lenovo\" \"x\"\n\
                 01:00.0 \"3D controller\" \"NVIDIA Corporation\" \"TU117M [GeForce GTX 1650 Mobile / Max-Q]\" -ra1 \"\" \"\"\n\
                 00:1f.3 \"Audio device\" \"Intel Corporation\" \"Tiger Lake-LP Smart Sound\" \"\" \"\"\n";
        assert_eq!(
            gpus(l),
            vec![
                "Intel Iris Xe Graphics",
                "NVIDIA GeForce GTX 1650 Mobile / Max-Q"
            ]
        );
    }

    #[test]
    fn logind_and_timedated_answers() {
        assert!(logind_yes("s \"yes\"\n"));
        assert!(!logind_yes("s \"na\"\n"));
        assert!(!logind_yes("s \"no\""));
        assert_eq!(
            time_show(
                "Timezone=Asia/Tehran\nLocalRTC=no\nCanNTP=yes\nNTP=yes\nNTPSynchronized=no\n"
            ),
            ("Asia/Tehran".into(), true, false)
        );
    }

    #[test]
    fn online_only_when_network_manager_says_full() {
        const NM: &str = "busctl get-property org.freedesktop.NetworkManager /org/freedesktop/NetworkManager org.freedesktop.NetworkManager Connectivity";
        assert!(online(&Calls::new(&[(NM, Ok("u 4\n"))])));
        for limited in ["u 1\n", "u 2\n", "u 3\n", "u 0\n", ""] {
            assert!(!online(&Calls::new(&[(NM, Ok(limited))])), "{limited:?}");
        }
        assert!(
            !online(&Calls::new(&[(NM, Err(()))])),
            "no NetworkManager: not online"
        );
    }

    #[test]
    #[allow(
        clippy::too_many_lines,
        reason = "one stand-in machine, written and then read back value by value"
    )]
    fn about_reads_a_machine() {
        let dir = tempfile::tempdir().unwrap_or_else(|e| unreachable!("{e}"));
        let w = |p: &str, t: &str| {
            let f = dir.path().join(p);
            std::fs::create_dir_all(f.parent().unwrap_or(dir.path()))
                .unwrap_or_else(|e| unreachable!("{e}"));
            std::fs::write(f, t).unwrap_or_else(|e| unreachable!("{e}"));
        };
        w(
            "etc/os-release",
            "NAME=\"Simurvan\"\nVERSION=\"0.1.0-alpha.2\"\nHOME_URL=\"https://github.com/simurlabs/os\"\n",
        );
        w("proc/sys/kernel/osrelease", "6.12.4-arch1-1\n");
        w("proc/sys/kernel/hostname", "simurgh\n");
        w("proc/meminfo", "MemTotal: 8000000 kB\n");
        w("proc/uptime", "3600.5 1\n");
        w(
            "proc/cpuinfo",
            "processor : 0\nmodel name : AMD Ryzen 5 5600U with Radeon Graphics\n",
        );
        w("sys/class/dmi/id/sys_vendor", "Dell Inc.\n");
        w("sys/class/dmi/id/product_name", "Latitude 5420\n");
        w("sys/class/dmi/id/bios_version", "1.23.0\n");
        w("sys/firmware/efi/.keep", "");
        w("sys/class/dmi/id/chassis_type", "1\n");
        w(
            "proc/self/mounts",
            "/dev/vda2 / btrfs rw 0 0\n/dev/vdb1 /data ext4 rw 0 0\n",
        );
        // ADR 0257: the rest of what the About room shows.
        w(
            "etc/pacman.conf",
            "[simurvan]\nServer = https://github.com/simurlabs/pkgs/releases/download/testing\n",
        );
        w(
            "var/lib/pacman/local/simurvan-0.1.0alpha2.r1500.g0123abcd-1/desc",
            "%NAME%\nsimurvan\n\n%BUILDDATE%\n1766000000\n",
        );
        w("var/lib/pacman/local/quickshell-0.3.2-1/desc", "");
        w("var/lib/pacman/local/hyprland-0.52.1-2/desc", "");
        w("var/lib/pacman/local/ALPM_DB_VERSION", "9\n");
        w(
            "var/lib/simurvan/installed",
            "verified by simurvan-installer\n",
        );
        w(
            "var/lib/simurvan/update/journal",
            "version=1\nstarted=1766100000\nphase=finished\nresult=updated, snapshots 4..5\n",
        );
        w(
            "proc/meminfo",
            "MemTotal: 8000000 kB\nMemAvailable: 6000000 kB\n",
        );
        let calls = Calls::new(&[
            ("df -B1 --output=size,avail /", Ok("x y\n100 40\n")),
            ("lspci -mm", Err(())),
            (&format!("{LOGIND} CanHibernate"), Ok("s \"no\"\n")),
            (
                &format!("{LOGIND} CanRebootToFirmwareSetup"),
                Ok("s \"yes\"\n"),
            ),
            (
                "hyprctl -j monitors",
                Ok(
                    r#"[{"name":"eDP-1","make":"BOE","model":"NE135","width":2880,"height":1920,"refreshRate":120.0,"scale":2.0}]"#,
                ),
            ),
            ("systemd-detect-virt --vm", Ok("kvm\n")),
            (
                "df -B1 --output=target,size,avail -- /data",
                Ok("Mounted on 1B-blocks Avail\n/data 2000 500\n"),
            ),
        ]);
        let a = read_about(&Root(dir.path().into()), &calls, true);
        assert!(calls.all_made(), "{:?}", calls.seen.borrow());
        assert_eq!(a.system, "Simurvan");
        assert_eq!(a.version, "0.1.0-alpha.2");
        assert_eq!(a.kernel, "6.12.4-arch1-1");
        assert_eq!(a.hostname, "simurgh");
        assert_eq!(a.model, "Dell Latitude 5420");
        assert_eq!(a.cpu, "AMD Ryzen 5 5600U with Radeon Graphics");
        assert_eq!((a.disk_bytes, a.disk_free_bytes), (100, 40));
        assert!(
            a.gpus.is_empty(),
            "no lspci: no graphics line, nothing made up"
        );
        assert_eq!(a.boot, "UEFI");
        assert_eq!(a.firmware_version, "1.23.0");
        assert!(!a.can_hibernate);
        assert!(a.can_firmware_setup);
        assert_eq!(a.version, "0.1.0-alpha.2", "os-release names it here");
        assert_eq!(a.channel, "testing");
        assert_eq!(a.home_url, "https://github.com/simurlabs/os");
        assert_eq!(a.revision, "r1500.g0123abcd");
        assert_eq!(a.built_at, 1_766_000_000);
        assert_eq!(a.quickshell_version, "0.3.2");
        assert_eq!(a.hyprland_version, "0.52.1");
        assert_eq!(a.packages, 3);
        assert_eq!(a.memory_available_bytes, 6_000_000 * 1024);
        assert!(a.installed_at > 0, "the installer's mark is there");
        assert_eq!(a.updated_at, 1_766_100_000);
        assert_eq!(a.displays.len(), 1);
        assert_eq!(a.displays[0].title, "BOE NE135");
        assert!((a.displays[0].scale - 2.0).abs() < f64::EPSILON);
        assert_eq!(
            a.virtualization, "kvm",
            "a virtual machine says its hypervisor"
        );
        assert_eq!(a.chassis, "", "chassis Other says nothing");
        assert!(a.batteries.is_empty() && a.graphics.is_empty());
        assert_eq!(a.drives.len(), 1);
        assert_eq!(
            (a.drives[0].mount.as_str(), a.drives[0].total_bytes),
            ("/data", 2000)
        );
        assert_eq!((a.cpu_sockets, a.cpu_cores), (0, 0));
    }

    #[test]
    fn without_a_version_in_os_release_the_packages_is_the_systems() {
        let dir = tempfile::tempdir().unwrap_or_else(|e| unreachable!("{e}"));
        let w = |p: &str, t: &str| {
            let f = dir.path().join(p);
            std::fs::create_dir_all(f.parent().unwrap_or(dir.path()))
                .unwrap_or_else(|e| unreachable!("{e}"));
            std::fs::write(f, t).unwrap_or_else(|e| unreachable!("{e}"));
        };
        // As system/usr/share/simurvan/bin/identity writes it.
        w("etc/os-release", "NAME=\"Simurvan\"\nBUILD_ID=rolling\n");
        w(
            "var/lib/pacman/local/simurvan-0.1.0alpha1.r1400.gfedcba98-1/desc",
            "",
        );
        let calls = Calls::new(&[
            ("df -B1 --output=size,avail /", Err(())),
            ("lspci -mm", Err(())),
            (&format!("{LOGIND} CanHibernate"), Err(())),
        ]);
        let a = read_about(&Root(dir.path().into()), &calls, false);
        assert!(
            calls.all_made(),
            "outside the session the compositor is not asked: {:?}",
            calls.seen.borrow()
        );
        assert_eq!(a.version, "0.1.0-alpha.1");
        assert_eq!(a.revision, "r1400.gfedcba98");
        assert_eq!(a.built_at, 0, "no build date in its desc: none shown");
        assert_eq!((a.installed_at, a.updated_at), (0, 0));
        assert!(a.channel.is_empty() && a.displays.is_empty());
        assert_eq!(a.packages, 1);
    }

    #[test]
    fn bios_machines_never_offer_the_firmware_setup() {
        let calls = Calls::new(&[
            ("df -B1 --output=size,avail /", Err(())),
            ("lspci -mm", Ok("")),
            (&format!("{LOGIND} CanHibernate"), Ok("s \"yes\"\n")),
        ]);
        let a = read_about(&no_root(), &calls, false);
        assert!(
            calls.all_made(),
            "logind is not even asked about firmware setup without UEFI"
        );
        assert_eq!(a.boot, "BIOS");
        assert!(!a.can_firmware_setup);
        assert!(a.can_hibernate);
    }

    #[test]
    fn time_reads_zone_ntp_and_list() {
        let calls = Calls::new(&[
            (
                "timedatectl show",
                Ok("Timezone=Europe/Berlin\nNTP=no\nNTPSynchronized=no\n"),
            ),
            (
                "timedatectl list-timezones",
                Ok("Asia/Tehran\nEurope/Berlin\n"),
            ),
        ]);
        let t = read_time(&calls).unwrap_or_else(|e| unreachable!("{e}"));
        assert_eq!(
            t,
            Time {
                timezone: "Europe/Berlin".into(),
                ntp: false,
                synced: false,
                zones: vec!["Asia/Tehran".into(), "Europe/Berlin".into()]
            }
        );
        assert!(read_time(&Calls::new(&[("timedatectl show", Err(()))])).is_err());
    }

    #[test]
    fn time_sync_turns_network_time_off_and_on() {
        let c = Calls::new(&[
            ("timedatectl set-ntp false", Ok("")),
            ("timedatectl set-ntp true", Ok("")),
        ]);
        assert_eq!(
            go(&Action::TimeSync, &c).map(|d| d.title),
            Ok("Time set from the network".into())
        );
        assert!(c.all_made());
        let refused = Calls::new(&[("timedatectl set-ntp false", Err(()))]);
        assert!(
            go(&Action::TimeSync, &refused).is_err_and(|f| !f.usage),
            "a refusal is said, nothing more runs"
        );
    }

    #[test]
    fn only_a_known_time_zone_is_set() {
        let list = "Asia/Tehran\nEurope/Berlin\n";
        let c = Calls::new(&[
            ("timedatectl list-timezones", Ok(list)),
            ("timedatectl set-timezone Asia/Tehran", Ok("")),
        ]);
        assert_eq!(
            go(&Action::Timezone("Asia/Tehran".into()), &c).map(|d| d.title),
            Ok("Time zone: Asia/Tehran".into())
        );
        assert!(c.all_made());
        for bad in [
            "",
            "../../etc/passwd",
            "--help",
            "Asia/Tehran\nEurope/Berlin",
            "Mars/Olympus",
        ] {
            let c = Calls::new(&[("timedatectl list-timezones", Ok(list))]);
            let r = go(&Action::Timezone(bad.into()), &c);
            assert!(
                r.is_err_and(|f| f.usage),
                "{bad:?} is refused before anything changes"
            );
            assert!(c.all_made());
        }
    }

    #[test]
    fn wifi_restart_off_then_on_and_says_when_on_fails() {
        let c = Calls::new(&[
            ("nmcli radio wifi off", Ok("")),
            ("nmcli radio wifi on", Ok("")),
        ]);
        assert!(go(&Action::WifiRestart, &c).is_ok());
        assert!(c.all_made());
        let c = Calls::new(&[
            ("nmcli radio wifi off", Ok("")),
            ("nmcli radio wifi on", Err(())),
        ]);
        assert_eq!(
            go(&Action::WifiRestart, &c).map_err(|f| f.title),
            Err("Wi-Fi is off".into())
        );
    }

    /// A root whose kernel lists one Bluetooth adapter, hci0.
    fn with_adapter() -> (tempfile::TempDir, Root) {
        let dir = tempfile::tempdir().unwrap_or_else(|e| unreachable!("{e}"));
        std::fs::create_dir_all(dir.path().join("sys/class/bluetooth/hci0"))
            .unwrap_or_else(|e| unreachable!("{e}"));
        let root = Root(dir.path().into());
        (dir, root)
    }
    const BT_OFF: &str = "/usr/bin/timeout --kill-after=2 -- 10 bluetoothctl power off";
    const BT_ON: &str = "/usr/bin/timeout --kill-after=2 -- 10 bluetoothctl power on";
    fn bt(root: &Root, c: &Calls) -> Result<Done, Failed> {
        run(
            &Action::BluetoothRestart,
            root,
            c,
            &Spawned::default(),
            Duration::ZERO,
        )
    }

    #[test]
    fn bluetooth_restart_reads_what_bluetoothctl_says() {
        let (_dir, root) = with_adapter();
        let ok = "Changing power off succeeded\n";
        let c = Calls::new(&[
            (BT_OFF, Ok(ok)),
            (BT_ON, Ok("Changing power on succeeded\n")),
        ]);
        assert!(bt(&root, &c).is_ok());
        assert!(c.all_made());
        // Exit 0 and "No default controller available": not restarted.
        let c = Calls::new(&[(BT_OFF, Ok("No default controller available\n"))]);
        assert_eq!(
            bt(&root, &c).map_err(|f| f.body),
            Err("There is no Bluetooth adapter, or it is blocked.".into())
        );
        let c = Calls::new(&[
            (BT_OFF, Ok(ok)),
            (
                BT_ON,
                Ok("Failed to set power on: org.bluez.Error.Blocked\n"),
            ),
        ]);
        assert_eq!(
            bt(&root, &c).map_err(|f| f.title),
            Err("Bluetooth is off".into())
        );
    }

    #[test]
    fn bluetooth_restart_with_no_adapter_says_so_at_once_and_runs_nothing() {
        // No /sys/class/bluetooth: bluetooth.service never started, and a
        // bluetoothctl would wait for BlueZ for ever.
        let empty = tempfile::tempdir().unwrap_or_else(|e| unreachable!("{e}"));
        std::fs::create_dir_all(empty.path().join("sys/class/bluetooth"))
            .unwrap_or_else(|e| unreachable!("{e}"));
        // The folder there but empty: no adapter either.
        for root in [no_root(), Root(empty.path().into())] {
            let c = Calls::default();
            let t = std::time::Instant::now();
            let r = bt(&root, &c);
            assert!(t.elapsed() < Duration::from_secs(1));
            let f = r
                .err()
                .unwrap_or_else(|| unreachable!("restarted with no adapter"));
            assert_eq!(f.title, "Bluetooth was not restarted");
            assert_eq!(f.body, "No Bluetooth adapter found.");
            assert!(!f.usage);
            assert!(c.seen.borrow().is_empty(), "ran {:?}", c.seen.borrow());
        }
    }

    #[test]
    fn bluetooth_restart_never_runs_a_command_without_a_limit() {
        let (_dir, root) = with_adapter();
        let ok = "Changing power off succeeded\n";
        let c = Calls::new(&[
            (BT_OFF, Ok(ok)),
            (BT_ON, Ok("Changing power on succeeded\n")),
        ]);
        assert!(bt(&root, &c).is_ok());
        assert!(!c.seen.borrow().is_empty());
        for cmd in c.seen.borrow().iter() {
            assert!(
                cmd.starts_with("/usr/bin/timeout --kill-after=2 -- "),
                "unbounded: {cmd}"
            );
        }
        // A bluetoothctl stopped at its limit (an adapter, BlueZ not
        // answering) ends in words, and nothing more is run.
        let c = Calls::new(&[(BT_OFF, Err(()))]);
        assert_eq!(
            bt(&root, &c).map_err(|f| f.body),
            Err("BlueZ is not running.".into())
        );
        assert!(c.all_made());
    }

    #[test]
    fn sound_restart_restarts_pipewire_and_wireplumber_as_the_user() {
        let c = Calls::new(&[(
            "systemctl --user restart pipewire.service pipewire-pulse.service wireplumber.service",
            Ok(""),
        )]);
        assert!(go(&Action::SoundRestart, &c).is_ok());
        assert!(c.all_made());
    }

    #[test]
    fn shell_restart_stops_this_persons_shell_then_starts_it_on_its_own() {
        let pat = format!("qs -p {SHELL_DIR}");
        let c = Calls::new(&[
            // ADR 0338: Hyprland's config read again first, bounded
            // (review on #397): a Hyprland that stops answering never
            // holds the restart.
            (
                "/usr/bin/timeout --kill-after=2 -- 5 hyprctl reload",
                Ok("ok\n"),
            ),
            ("id -u", Ok("1000\n")),
            (&format!("pkill -u 1000 -x -f {pat}"), Ok("")),
            (&format!("pgrep -u 1000 -x -f {pat}"), Err(())),
            (&format!("pkill -KILL -u 1000 -x -f {pat}"), Err(())),
        ]);
        let s = Spawned::default();
        assert!(run(&Action::ShellRestart, &no_root(), &c, &s, Duration::ZERO).is_ok());
        assert!(c.all_made());
        assert_eq!(
            c.seen.borrow()[0],
            "/usr/bin/timeout --kill-after=2 -- 5 hyprctl reload"
        );
        assert_eq!(
            *s.0.borrow(),
            vec![format!("{CLIENT_ENV} --shell qs -p {SHELL_DIR}")]
        );
    }

    #[test]
    fn a_replaced_desktop_is_known_by_its_own_mark() -> std::io::Result<()> {
        use std::ffi::OsStr;
        let d = std::env::temp_dir().join(format!("simurvan-0351-{}", std::process::id()));
        let old = d.join("hypr").join("sigOld");
        std::fs::create_dir_all(&old)?;
        std::fs::create_dir_all(d.join("hypr").join("sigNew"))?;
        let run = Some(d.as_os_str());
        assert!(!desktop_replaced(run, Some(OsStr::new("sigOld"))));
        assert!(!desktop_replaced(None, Some(OsStr::new("sigOld"))));
        assert!(!desktop_replaced(run, None));
        std::fs::write(old.join("simurvan-desktop-stale"), "")?;
        assert!(desktop_replaced(run, Some(OsStr::new("sigOld"))));
        // A new Hyprland in the same login (the runtime dir kept) is not
        // the one that was replaced (review on #411).
        assert!(!desktop_replaced(run, Some(OsStr::new("sigNew"))));
        // A per-user mark, as an earlier hook left it, means nothing.
        std::fs::write(d.join("simurvan-desktop-stale"), "")?;
        assert!(!desktop_replaced(run, Some(OsStr::new("sigNew"))));
        assert!(!desktop_replaced(run, Some(OsStr::new("../sigOld"))));
        std::fs::remove_dir_all(&d)
    }

    #[test]
    fn password_and_doctor_open_a_terminal_and_say_when_they_cannot() {
        let s = Spawned::default();
        assert!(
            run(
                &Action::Password,
                &no_root(),
                &Calls::default(),
                &s,
                Duration::ZERO
            )
            .is_ok()
        );
        assert!(
            run(
                &Action::Doctor,
                &no_root(),
                &Calls::default(),
                &s,
                Duration::ZERO
            )
            .is_ok()
        );
        let seen = s.0.borrow();
        assert_eq!(
            seen[0],
            "simurvan defaults open terminal --title Change password -- passwd"
        );
        assert!(
            seen[1].starts_with(
                "simurvan defaults open terminal --title Health check -- sh -c simurvan doctor;"
            ),
            "{}",
            seen[1]
        );
        let broken = Spawned(RefCell::default(), true);
        assert!(
            run(
                &Action::Password,
                &no_root(),
                &Calls::default(),
                &broken,
                Duration::ZERO
            )
            .is_err()
        );
    }

    #[test]
    fn firmware_setup_only_where_the_firmware_allows_it() {
        // Not UEFI: refused, nothing asked, nothing restarted.
        let c = Calls::default();
        assert!(go(&Action::FirmwareSetup, &c).is_err());
        assert!(c.seen.borrow().is_empty());
        let dir = tempfile::tempdir().unwrap_or_else(|e| unreachable!("{e}"));
        std::fs::create_dir_all(dir.path().join("sys/firmware/efi"))
            .unwrap_or_else(|e| unreachable!("{e}"));
        let uefi = Root(dir.path().into());
        let c = Calls::new(&[(
            &format!("{LOGIND} CanRebootToFirmwareSetup"),
            Ok("s \"na\"\n"),
        )]);
        assert!(
            run(
                &Action::FirmwareSetup,
                &uefi,
                &c,
                &Spawned::default(),
                Duration::ZERO
            )
            .is_err()
        );
        assert!(
            c.all_made(),
            "a firmware that cannot is never restarted into"
        );
        let c = Calls::new(&[
            (
                &format!("{LOGIND} CanRebootToFirmwareSetup"),
                Ok("s \"yes\"\n"),
            ),
            ("systemctl reboot --firmware-setup", Ok("")),
        ]);
        assert!(
            run(
                &Action::FirmwareSetup,
                &uefi,
                &c,
                &Spawned::default(),
                Duration::ZERO
            )
            .is_ok()
        );
        assert!(c.all_made());
    }
}
