//! Commands the simurvan shell calls: status, Wi-Fi, brightness, power
//! profile and its automatic choice, do not disturb, night light, and the project list.
//!
//! Output for the shell is JSON (one object per line for `--watch`). Errors
//! go to stderr as one line, with the usual exit codes.

use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE};
use clap::Subcommand;
use serde::Serialize;
use simurvan_status::{Error, Host, System};
use std::io::{Read, Write};
use std::process::ExitCode;
use std::time::Duration;

#[derive(Debug, Subcommand)]
pub enum WifiCmd {
    /// Networks in range, as JSON.
    List {
        /// Ask the card for a fresh scan first (slower).
        #[arg(long)]
        rescan: bool,
    },
    /// Connect to a network. A password, when needed, is read from stdin
    /// with --password-stdin; it never goes on a command line. An
    /// enterprise (802.1X) network takes --identity (the user name), the
    /// method (--eap peap|ttls) and, to check the server, its --domain.
    Connect {
        ssid: String,
        #[arg(long)]
        password_stdin: bool,
        /// The user name of an enterprise (802.1X) network.
        #[arg(long)]
        identity: Option<String>,
        /// How an enterprise network checks the sign-in.
        #[arg(long, value_enum, default_value_t = EapArg::Peap, requires = "identity")]
        eap: EapArg,
        /// The enterprise network server's domain; its certificate must
        /// name it and be signed by an authority the system trusts.
        #[arg(long, requires = "identity")]
        domain: Option<String>,
    },
    /// Disconnect from the current network.
    Disconnect,
    /// Remove a saved network.
    Forget { ssid: String },
    /// Turn the Wi-Fi radio on.
    On,
    /// Turn the Wi-Fi radio off.
    Off,
}

#[derive(Debug, Subcommand)]
pub enum NetCmd {
    /// The Wi-Fi network in use (address, gateway, DNS, band, counters), as
    /// JSON; null when not connected.
    Link,
    /// Set the DNS of the network in use: auto, cloudflare, google, quad9,
    /// adguard, or addresses separated by commas.
    Dns { servers: String },
    /// The DNS presets, as JSON.
    Presets,
    /// Ping an address five times, as JSON.
    Ping { address: String },
    /// Download and upload speed through Cloudflare's speed service, as JSON.
    Speed,
    /// The network in use as a QR code a phone joins, as JSON rows.
    Qr,
    /// Where the network's sign-in page is (ADR 0331): `NetworkManager`'s
    /// check address, where a plain request to it lands, and the
    /// connection in use, as JSON.
    Portal,
    /// Keep the Wi-Fi network in use on one band, saved with it, and join
    /// it again: auto, 2.4 or 5 (ADR 0331). `--network` names a saved
    /// network instead, joined or not, so a pin can be undone out of reach.
    Band {
        band: String,
        #[arg(long)]
        network: Option<String>,
    },
}

/// `--eap`: PEAP (`MSCHAPv2` inside) or TTLS (PAP inside).
#[derive(Debug, Clone, Copy, PartialEq, Eq, clap::ValueEnum)]
pub enum EapArg {
    Peap,
    Ttls,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, clap::ValueEnum)]
pub enum OnOff {
    On,
    Off,
}

impl OnOff {
    fn on(self) -> bool {
        self == Self::On
    }
}

fn host() -> Result<Host<System>, ExitCode> {
    Host::system().map_err(|e| {
        eprintln!("error: {e}");
        ExitCode::from(EXIT_IO)
    })
}

fn fail(e: &Error) -> ExitCode {
    eprintln!("error: {e}");
    match e {
        Error::Invalid(_) | Error::Unsupported(_) => ExitCode::from(EXIT_USAGE),
        Error::Io { .. } | Error::Spawn { .. } => ExitCode::from(EXIT_IO),
        Error::Timeout { .. } | Error::Failed { .. } => ExitCode::from(EXIT_FAILED),
    }
}

fn done(r: Result<(), Error>) -> ExitCode {
    match r {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => fail(&e),
    }
}

fn print_json<T: Serialize>(v: &T) -> ExitCode {
    match serde_json::to_string(v) {
        Ok(s) => crate::emit(&format!("{s}\n")).map_or_else(|c| c, |()| ExitCode::SUCCESS),
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_FAILED)
        }
    }
}

/// `simurvan status [--watch]`.
///
/// With `--watch`, the file-backed parts (battery, brightness, night
/// light, do not disturb) are read every `interval` seconds; they cost a
/// few file reads and start no processes. The helper-backed parts (Wi-Fi,
/// the power profile) start processes, so they are read once at the start
/// and then only when `NetworkManager` or power-profiles-daemon says on the
/// system bus that something changed (ADR 0332): left alone, the watch
/// starts nothing. Only where there is no system bus are they read every
/// `helper_interval` seconds instead. The shell gets both live from D-Bus
/// anyway; here they are its fallback.
pub fn status(watch: bool, interval: u64, helper_interval: u64) -> ExitCode {
    let h = match host() {
        Ok(h) => h,
        Err(c) => return c,
    };
    if !watch {
        return print_json(&simurvan_status::read(&h));
    }
    let interval = Duration::from_secs(interval.clamp(1, 60));
    let helper_every = Duration::from_secs(helper_interval.clamp(5, 3600));
    // Listen first, then read: a change between the two is not missed.
    let mut wake = crate::status_wake::listen();
    let mut helpers = simurvan_status::Helpers::default();
    let mut helpers_at = std::time::Instant::now();
    let mut retry = crate::status_wake::Retry::default();
    let mut woken = true;
    let mut last = String::new();
    let stdout = std::io::stdout();
    // The shell that started us. A line is written only on a change, so
    // with nothing changing a write never fails to say the reader left;
    // being given to another parent does (the shell exited or restarted).
    let parent = std::os::unix::process::parent_id();
    loop {
        if std::os::unix::process::parent_id() != parent {
            return ExitCode::SUCCESS;
        }
        let now = std::time::Instant::now();
        if crate::status_wake::helpers_due(
            woken || retry.due(now),
            wake.is_none(),
            helpers_at.elapsed(),
            helper_every,
        ) {
            helpers = simurvan_status::read_helpers(&h);
            helpers_at = std::time::Instant::now();
            // A part left empty while its daemon is on the bus is tried
            // again; one whose daemon is not there waits for it to come.
            let failed = wake.as_ref().is_some_and(|w| {
                (helpers.wifi.is_none() && w.owned(crate::status_wake::NETWORK_MANAGER))
                    || (helpers.power_profile.is_none()
                        && crate::status_wake::POWER_PROFILES
                            .iter()
                            .any(|n| w.owned(n)))
            });
            retry.after_read(failed, helpers_at);
        }
        let Ok(line) = serde_json::to_string(&simurvan_status::read_with(&h, &helpers)) else {
            return ExitCode::from(EXIT_FAILED);
        };
        if line != last {
            let mut out = stdout.lock();
            // The reader went away (the shell restarted): stop quietly.
            if writeln!(out, "{line}").and_then(|()| out.flush()).is_err() {
                return ExitCode::SUCCESS;
            }
            last = line;
        }
        woken = match wake
            .as_ref()
            .map(|w| crate::status_wake::wait(&w.rx, interval))
        {
            Some(Some(w)) => w,
            // The bus connection ended: the clock, as with no bus at all.
            Some(None) => {
                wake = None;
                false
            }
            None => {
                std::thread::sleep(interval);
                false
            }
        };
    }
}

/// The longest password `wifi connect --password-stdin` takes (a WPA
/// passphrase is at most 63 characters; this leaves room for others).
const PASSWORD_MAX: usize = 256;
/// Room for the longest password, its `\r\n`, and one byte more to tell
/// "too long" from "exactly the limit".
const PASSWORD_READ_LIMIT: u64 = 256 + 3;

/// Why a password from stdin was not used.
#[derive(Debug)]
enum PasswordError {
    Read(std::io::Error),
    TooLong,
    NotUtf8,
}

impl std::fmt::Display for PasswordError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Read(e) => write!(f, "could not read the password: {e}"),
            Self::TooLong => write!(
                f,
                "the password is longer than {PASSWORD_MAX} bytes; nothing was sent"
            ),
            Self::NotUtf8 => write!(f, "the password is not UTF-8 text; nothing was sent"),
        }
    }
}

impl PasswordError {
    fn exit_code(&self) -> ExitCode {
        match self {
            Self::Read(_) => ExitCode::from(EXIT_IO),
            Self::TooLong | Self::NotUtf8 => ExitCode::from(EXIT_USAGE),
        }
    }
}

/// The password piped to `wifi connect --password-stdin`. One line ending
/// from `echo`, a pipe or a CRLF paste (`\n` or `\r\n`) is not part of
/// it. A longer password is refused, never cut: a cut one is a wrong one.
fn read_password(input: impl Read) -> Result<String, PasswordError> {
    let mut raw = Vec::new();
    input
        .take(PASSWORD_READ_LIMIT)
        .read_to_end(&mut raw)
        .map_err(PasswordError::Read)?;
    if raw.ends_with(b"\n") {
        raw.pop();
        if raw.ends_with(b"\r") {
            raw.pop();
        }
    }
    if raw.len() > PASSWORD_MAX {
        return Err(PasswordError::TooLong);
    }
    String::from_utf8(raw).map_err(|_| PasswordError::NotUtf8)
}

pub fn wifi(cmd: WifiCmd) -> ExitCode {
    use simurvan_status::wifi;
    let h = match host() {
        Ok(h) => h,
        Err(c) => return c,
    };
    match cmd {
        WifiCmd::List { rescan } => match wifi::list(&h, rescan) {
            Ok(nets) => print_json(&nets),
            Err(e) => fail(&e),
        },
        WifiCmd::Connect {
            ssid,
            password_stdin,
            identity,
            eap,
            domain,
        } => {
            let password = if password_stdin {
                match read_password(std::io::stdin()) {
                    Ok(p) => Some(p),
                    Err(e) => {
                        eprintln!("error: {e}");
                        return e.exit_code();
                    }
                }
            } else {
                None
            };
            match identity {
                Some(identity) => done(wifi::connect_enterprise(
                    &h,
                    &ssid,
                    wifi::Enterprise {
                        identity: &identity,
                        password: password.as_deref().unwrap_or(""),
                        eap: match eap {
                            EapArg::Peap => wifi::Eap::Peap,
                            EapArg::Ttls => wifi::Eap::Ttls,
                        },
                        domain: domain.as_deref(),
                    },
                )),
                None => done(wifi::connect(&h, &ssid, password.as_deref())),
            }
        }
        WifiCmd::Disconnect => done(wifi::disconnect(&h)),
        WifiCmd::Forget { ssid } => done(wifi::forget(&h, &ssid)),
        WifiCmd::On => done(wifi::set_radio(&h, true)),
        WifiCmd::Off => done(wifi::set_radio(&h, false)),
    }
}

pub fn net(cmd: NetCmd) -> ExitCode {
    use simurvan_status::net;
    let h = match host() {
        Ok(h) => h,
        Err(c) => return c,
    };
    match cmd {
        NetCmd::Link => match net::link(&h) {
            Ok(l) => print_json(&l),
            Err(e) => fail(&e),
        },
        NetCmd::Dns { servers } => match net::Dns::parse(&servers) {
            Ok(d) => done(net::set_dns(&h, &d)),
            Err(e) => {
                eprintln!("error: {e}");
                ExitCode::from(EXIT_USAGE)
            }
        },
        NetCmd::Presets => {
            let list: Vec<serde_json::Value> = net::PRESETS
                .iter()
                .map(|(id, name, servers)| serde_json::json!({ "id": id, "name": name, "servers": servers }))
                .collect();
            print_json(&list)
        }
        NetCmd::Ping { address } => match net::ping(&h, &address) {
            Ok(p) => print_json(&p),
            Err(e) => fail(&e),
        },
        NetCmd::Speed => match net::speed_test(&h) {
            Ok(s) => print_json(&s),
            Err(e) => fail(&e),
        },
        NetCmd::Qr => match net::qr(&h) {
            Ok(q) => print_json(&q),
            Err(e) => fail(&e),
        },
        NetCmd::Portal => match simurvan_status::portal::portal(&h) {
            Ok(p) => print_json(&p),
            Err(e) => fail(&e),
        },
        NetCmd::Band { band, network } => match net::band_setting(&band) {
            Ok(_) => done(match network {
                Some(ssid) => net::set_band_of(&h, &band, &ssid),
                None => net::set_band(&h, &band),
            }),
            Err(e) => {
                eprintln!("error: {e}");
                ExitCode::from(EXIT_USAGE)
            }
        },
    }
}

/// What `simurvan brightness` was asked to do.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum BrightnessOp {
    Set(u8),
    Step(i16),
}

fn parse_brightness(v: &str) -> Result<BrightnessOp, Error> {
    let v = v.trim().trim_end_matches('%');
    let bad = || Error::Invalid(format!("brightness must be 0..=100, +N or -N, got {v:?}"));
    if let Some(rest) = v.strip_prefix('+') {
        let n: u8 = rest.parse().map_err(|_| bad())?;
        return Ok(BrightnessOp::Step(i16::from(n.min(100))));
    }
    if let Some(rest) = v.strip_prefix('-') {
        let n: u8 = rest.parse().map_err(|_| bad())?;
        return Ok(BrightnessOp::Step(-i16::from(n.min(100))));
    }
    v.parse::<u8>().map(BrightnessOp::Set).map_err(|_| bad())
}

pub fn brightness(value: Option<&str>, dim: Option<u8>, restore: bool) -> ExitCode {
    use simurvan_status::backlight;
    // Validate before touching the machine, so usage errors are exit 2
    // even where there is no backlight.
    let op = match value.map(parse_brightness).transpose() {
        Ok(op) => op,
        Err(e) => return fail(&e),
    };
    if let Some(BrightnessOp::Set(p)) = op
        && p > 100
    {
        return fail(&Error::Invalid(format!(
            "brightness must be 0..=100, got {p}"
        )));
    }
    let h = match host() {
        Ok(h) => h,
        Err(c) => return c,
    };
    let r = match (op, dim, restore) {
        (Some(BrightnessOp::Set(p)), _, _) => backlight::set(&h, p).map(Some),
        (Some(BrightnessOp::Step(d)), _, _) => backlight::step(&h, d).map(Some),
        (None, Some(p), _) => backlight::dim(&h, p).map(Some),
        (None, None, true) => backlight::restore(&h),
        (None, None, false) => Err(Error::Invalid("nothing to do".into())),
    };
    match r {
        Ok(Some(p)) => crate::emit(&format!("{p}\n")).map_or_else(|c| c, |()| ExitCode::SUCCESS),
        Ok(None) => ExitCode::SUCCESS,
        Err(e) => fail(&e),
    }
}

/// `simurvan monitors brightness OUTPUT [VALUE]` (ADR 0314): an external
/// screen's own brightness over DDC/CI, as JSON: the level now, or after
/// `40`, `+5` or `-5`.
pub fn screen_brightness(output: &str, value: Option<&str>) -> ExitCode {
    use simurvan_status::ddc;
    let op = match value.map(parse_brightness).transpose() {
        Ok(op) => op,
        Err(e) => return fail(&e),
    };
    if let Some(BrightnessOp::Set(p)) = op
        && p > 100
    {
        return fail(&Error::Invalid(format!(
            "brightness must be 0..=100, got {p}"
        )));
    }
    let h = match host() {
        Ok(h) => h,
        Err(c) => return c,
    };
    let r = match op {
        None => ddc::read(&h, output),
        Some(BrightnessOp::Set(p)) => ddc::set(&h, output, p),
        Some(BrightnessOp::Step(d)) => ddc::step(&h, output, d),
    };
    match r {
        Ok(level) => {
            let v = serde_json::json!({
                "output": output,
                "percent": level.percent(),
                "current": level.current,
                "max": level.max,
            });
            crate::emit(&format!("{v}\n")).map_or_else(|c| c, |()| ExitCode::SUCCESS)
        }
        Err(e) => fail(&e),
    }
}

pub fn power_profile(profile: &str) -> ExitCode {
    match host() {
        Ok(h) => done(simurvan_status::prefs::set_power_profile(&h, profile)),
        Err(c) => c,
    }
}

/// `simurvan power-auto` (ADR 0261): the setting, or the service itself.
#[derive(Debug, Clone, Copy, PartialEq, Eq, clap::ValueEnum)]
pub enum PowerAuto {
    On,
    Off,
    Watch,
}

pub fn power_auto(action: PowerAuto) -> ExitCode {
    match action {
        PowerAuto::Watch => power_auto_watch(),
        PowerAuto::On | PowerAuto::Off if !simurvan_system::Machine::system().is_root() => {
            eprintln!(
                "error: this needs root: pkexec simurvan power-auto {}",
                if action == PowerAuto::On { "on" } else { "off" }
            );
            ExitCode::from(EXIT_USAGE)
        }
        PowerAuto::On | PowerAuto::Off => done(simurvan_status::power_auto::set(
            &Host::machine(),
            action == PowerAuto::On,
        )),
    }
}

/// What `simurvan-power-auto.service` runs: follow the power until
/// stopped; at once done when the setting is off or there is no battery.
fn power_auto_watch() -> ExitCode {
    use simurvan_status::power_auto::{Stopped, watch};
    let events = simurvan_status::uevent::Uevents::open()
        .inspect_err(|e| eprintln!("no device events ({e}): the battery is read every minute"))
        .ok();
    match watch(&Host::machine(), events.as_ref()) {
        Stopped::Off => eprintln!("automatic power profiles are off"),
        Stopped::NoBattery => eprintln!("no battery: the profile stays as it is"),
    }
    ExitCode::SUCCESS
}

pub fn dnd(v: OnOff) -> ExitCode {
    match host() {
        Ok(h) => done(simurvan_status::prefs::set_dnd(&h, v.on())),
        Err(c) => c,
    }
}

pub fn night_light(v: OnOff) -> ExitCode {
    match host() {
        Ok(h) => done(simurvan_status::prefs::set_night_light(&h, v.on())),
        Err(c) => c,
    }
}

#[derive(Debug, Serialize)]
struct ProjectOut {
    name: String,
    path: String,
    icon: Option<String>,
}

/// Projects from system.toml, as JSON. A missing config is an empty list,
/// not an error, so a fresh machine still gets a working rail.
pub fn project_list(path: Option<std::path::PathBuf>) -> ExitCode {
    let Some(path) = path.or_else(simurvan_config::default_path) else {
        return print_json(&Vec::<ProjectOut>::new());
    };
    if !path.exists() {
        return print_json(&Vec::<ProjectOut>::new());
    }
    match simurvan_config::load(&path) {
        Ok(l) => {
            let home = std::env::var_os("HOME").map(std::path::PathBuf::from);
            print_json(
                &l.config
                    .projects
                    .into_iter()
                    .map(|p| ProjectOut {
                        name: p.name,
                        // `~/` is expanded here: the shell hands this path to
                        // git and the terminal, and neither expands `~`.
                        path: simurvan_config::expand_home(&p.path, home.as_deref())
                            .to_string_lossy()
                            .into_owned(),
                        icon: p.icon,
                    })
                    .collect::<Vec<_>>(),
            )
        }
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_FAILED)
        }
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used)]
    use super::{BrightnessOp, parse_brightness, read_password};

    #[test]
    fn a_password_piped_with_crlf_loses_its_carriage_return() {
        assert_eq!(
            read_password(&b"password123\r\n"[..]).ok().as_deref(),
            Some("password123")
        );
        assert_eq!(
            read_password(&b"password123\n"[..]).ok().as_deref(),
            Some("password123")
        );
        assert_eq!(
            read_password(&b"password123"[..]).ok().as_deref(),
            Some("password123")
        );
        // Only the line ending goes; spaces are part of a password.
        assert_eq!(
            read_password(&b" pass \n"[..]).ok().as_deref(),
            Some(" pass ")
        );
    }

    #[test]
    fn a_password_longer_than_256_bytes_is_refused_not_cut() {
        let long = "p".repeat(257);
        let err = read_password(long.as_bytes())
            .expect_err("too long")
            .to_string();
        assert!(err.contains("256"), "{err}");
        // 256 bytes plus its newline is still fine.
        let max_crlf = format!("{}\r\n", "p".repeat(256));
        assert_eq!(
            read_password(max_crlf.as_bytes()).map(|p| p.len()).ok(),
            Some(256)
        );
        let max = format!("{}\n", "p".repeat(256));
        assert_eq!(
            read_password(max.as_bytes()).map(|p| p.len()).ok(),
            Some(256)
        );
        // A cut must never land inside a character and surface as a UTF-8 error.
        let multibyte = "\u{e9}".repeat(129); // 258 bytes
        let err = read_password(multibyte.as_bytes())
            .expect_err("too long")
            .to_string();
        assert!(err.contains("256"), "{err}");
    }

    #[test]
    fn brightness_values() {
        assert_eq!(parse_brightness("40").ok(), Some(BrightnessOp::Set(40)));
        assert_eq!(parse_brightness("40%").ok(), Some(BrightnessOp::Set(40)));
        assert_eq!(parse_brightness("+5").ok(), Some(BrightnessOp::Step(5)));
        assert_eq!(parse_brightness("-5%").ok(), Some(BrightnessOp::Step(-5)));
        assert_eq!(parse_brightness("+250").ok(), Some(BrightnessOp::Step(100)));
        assert!(parse_brightness("+300").is_err());
        assert!(parse_brightness("abc").is_err());
        assert!(parse_brightness("").is_err());
    }
}
