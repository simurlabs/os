//! The network in use, for the Wi-Fi panel (ADR 0197): its address,
//! gateway, DNS, band and counters; DNS presets; a ping; a speed test; and
//! the network as a QR code to join from a phone.
//!
//! Everything goes through `nmcli`, `ping`, `curl` and `qrencode` with
//! `LC_ALL=C`. The Wi-Fi password for the QR code is read from
//! `NetworkManager` on stdout and handed to `qrencode` on stdin: it never
//! appears on a command line.

use crate::wifi::split_terse;
use crate::{Error, Host, Runner, SLOW_TIMEOUT, TIMEOUT};
use serde::Serialize;
use std::net::IpAddr;
use std::time::Duration;

/// A DNS preset: its id, its name, and its servers (IPv4 then IPv6).
pub const PRESETS: &[(&str, &str, &[&str])] = &[
    (
        "cloudflare",
        "Cloudflare",
        &[
            "1.1.1.1",
            "1.0.0.1",
            "2606:4700:4700::1111",
            "2606:4700:4700::1001",
        ],
    ),
    (
        "google",
        "Google",
        &[
            "8.8.8.8",
            "8.8.4.4",
            "2001:4860:4860::8888",
            "2001:4860:4860::8844",
        ],
    ),
    (
        "quad9",
        "Quad9",
        &["9.9.9.9", "149.112.112.112", "2620:fe::fe", "2620:fe::9"],
    ),
    (
        "adguard",
        "AdGuard",
        &[
            "94.140.14.14",
            "94.140.15.15",
            "2a10:50c0::ad1:ff",
            "2a10:50c0::ad2:ff",
        ],
    ),
];

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Link {
    /// The network interface (wlan0).
    pub device: String,
    /// The `NetworkManager` profile in use.
    pub uuid: String,
    pub ip: Option<String>,
    pub gateway: Option<String>,
    /// The servers in use now.
    pub dns: Vec<String>,
    /// "auto" (from the network), a preset id, or "custom".
    pub dns_mode: String,
    /// "2.4 GHz", "5 GHz" or "6 GHz".
    pub band: Option<String>,
    pub channel: Option<u16>,
    /// The link rate the card reports, in Mbit/s.
    pub rate_mbps: Option<u32>,
    /// Bytes received and sent since the interface came up; the panel
    /// turns two readings into a speed.
    pub rx_bytes: Option<u64>,
    pub tx_bytes: Option<u64>,
    /// ADR 0331: the bands the Wi-Fi card can use ("2.4", "5"), as
    /// `NetworkManager` reports them; it says nothing of 6 GHz.
    pub card_bands: Vec<String>,
    /// The bands this network is seen on: every access point under its
    /// name ("2.4", "5", "6").
    pub network_bands: Vec<String>,
    /// The band this network is kept on: "auto", "2.4" or "5" (its
    /// `802-11-wireless.band`, saved with the network).
    pub band_pin: String,
}

/// The connected Wi-Fi interface, if any.
fn wifi_device<R: Runner>(host: &Host<R>) -> Result<Option<String>, Error> {
    let out = host.run(
        "nmcli",
        &["-t", "-f", "DEVICE,TYPE,STATE", "device", "status"],
    )?;
    Ok(out.lines().map(split_terse).find_map(|f| {
        (f.len() >= 3 && f[1] == "wifi" && f[2] == "connected").then(|| f[0].clone())
    }))
}

/// `KEY[n]:value` lines of `nmcli -t device show`, the values for `key`.
fn values<'a>(lines: &'a [Vec<String>], key: &'a str) -> impl Iterator<Item = &'a str> + 'a {
    lines.iter().filter_map(move |f| {
        let k = f.first()?;
        let base = k.split('[').next().unwrap_or(k);
        (base == key && f.len() >= 2)
            .then(|| f[1].as_str())
            .filter(|v| !v.is_empty() && *v != "--")
    })
}

/// What the profile's own DNS setting is: auto, a preset, or custom.
pub fn dns_mode(ignore_auto: bool, servers: &[String]) -> String {
    if !ignore_auto || servers.is_empty() {
        return "auto".into();
    }
    for (id, _, list) in PRESETS {
        let v4: Vec<&str> = list.iter().copied().filter(|s| !s.contains(':')).collect();
        let mine: Vec<&str> = servers
            .iter()
            .map(String::as_str)
            .filter(|s| !s.contains(':'))
            .collect();
        if mine == v4 {
            return (*id).into();
        }
    }
    "custom".into()
}

/// The band of a frequency in MHz.
pub fn band_of(mhz: u32) -> Option<&'static str> {
    match mhz {
        2400..=2500 => Some("2.4 GHz"),
        4900..=5900 => Some("5 GHz"),
        5925..=7125 => Some("6 GHz"),
        _ => None,
    }
}

fn first_number(s: &str) -> Option<u32> {
    s.split_whitespace().next()?.parse().ok()
}

fn counter<R: Runner>(host: &Host<R>, device: &str, which: &str) -> Option<u64> {
    let path = host.sys(&format!("/sys/class/net/{device}/statistics/{which}"));
    std::fs::read_to_string(path).ok()?.trim().parse().ok()
}

/// The Wi-Fi network in use, or `None` when not connected.
///
/// # Errors
///
/// Fails when `nmcli` fails.
pub fn link<R: Runner>(host: &Host<R>) -> Result<Option<Link>, Error> {
    let Some(device) = wifi_device(host)? else {
        return Ok(None);
    };
    let show = host.run(
        "nmcli",
        &[
            "-t",
            "-f",
            "GENERAL.CON-UUID,IP4.ADDRESS,IP4.GATEWAY,IP4.DNS,WIFI-PROPERTIES.2GHZ,WIFI-PROPERTIES.5GHZ",
            "device",
            "show",
            &device,
        ],
    )?;
    let lines: Vec<Vec<String>> = show.lines().map(split_terse).collect();
    let uuid = values(&lines, "GENERAL.CON-UUID")
        .next()
        .unwrap_or("")
        .to_owned();
    let ip = values(&lines, "IP4.ADDRESS")
        .next()
        .map(|a| a.split('/').next().unwrap_or(a).to_owned());
    let gateway = values(&lines, "IP4.GATEWAY").next().map(str::to_owned);
    let dns: Vec<String> = values(&lines, "IP4.DNS").map(str::to_owned).collect();

    let card_bands = [
        ("WIFI-PROPERTIES.2GHZ", "2.4"),
        ("WIFI-PROPERTIES.5GHZ", "5"),
    ]
    .iter()
    .filter(|(key, _)| values(&lines, key).next() == Some("yes"))
    .map(|(_, band)| (*band).to_owned())
    .collect();
    let profile = Profile::read(host, &uuid)?;
    let radio = Radio::read(host, &device)?;

    Ok(Some(Link {
        rx_bytes: counter(host, &device, "rx_bytes"),
        tx_bytes: counter(host, &device, "tx_bytes"),
        dns_mode: dns_mode(profile.ignore_auto, &profile.dns),
        device,
        uuid,
        ip,
        gateway,
        dns,
        band: radio.band,
        channel: radio.channel,
        rate_mbps: radio.rate_mbps,
        card_bands,
        network_bands: radio.network_bands,
        band_pin: pin_of(&profile.band).to_owned(),
    }))
}

/// What the network's saved profile says: its own DNS and its band pin.
#[derive(Default)]
struct Profile {
    ignore_auto: bool,
    dns: Vec<String>,
    /// `802-11-wireless.band`: "a", "bg" or "".
    band: String,
}

impl Profile {
    fn read<R: Runner>(host: &Host<R>, uuid: &str) -> Result<Self, Error> {
        if uuid.is_empty() {
            return Ok(Self::default());
        }
        let prof = host.run(
            "nmcli",
            &[
                "-g",
                "ipv4.ignore-auto-dns,ipv4.dns,802-11-wireless.band",
                "connection",
                "show",
                "uuid",
                uuid,
            ],
        )?;
        let mut it = prof.lines();
        Ok(Self {
            ignore_auto: it.next().is_some_and(|l| l.trim() == "yes"),
            dns: it
                .next()
                .unwrap_or("")
                .split(',')
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_owned)
                .collect(),
            band: it.next().unwrap_or("").trim().to_owned(),
        })
    }
}

/// What the card hears: the access point in use (band, channel, rate) and
/// every band its network is seen on.
#[derive(Default)]
struct Radio {
    band: Option<String>,
    channel: Option<u16>,
    rate_mbps: Option<u32>,
    network_bands: Vec<String>,
}

impl Radio {
    fn read<R: Runner>(host: &Host<R>, device: &str) -> Result<Self, Error> {
        let list = host.run(
            "nmcli",
            &[
                "-t",
                "-f",
                "IN-USE,SSID,FREQ,CHAN,RATE",
                "device",
                "wifi",
                "list",
                "ifname",
                device,
                "--rescan",
                "no",
            ],
        )?;
        let rows: Vec<Vec<String>> = list.lines().map(split_terse).collect();
        let Some(used) = rows.iter().find(|f| f.first().is_some_and(|c| c == "*")) else {
            return Ok(Self::default());
        };
        let band_at = |f: &Vec<String>| f.get(2).and_then(|s| first_number(s)).and_then(band_of);
        let ssid = used.get(1).cloned().unwrap_or_default();
        let mut network_bands = Vec::new();
        for (name, id) in [("2.4 GHz", "2.4"), ("5 GHz", "5"), ("6 GHz", "6")] {
            let seen = rows
                .iter()
                .any(|f| f.get(1) == Some(&ssid) && band_at(f) == Some(name));
            if seen && !ssid.is_empty() {
                network_bands.push(id.to_owned());
            }
        }
        Ok(Self {
            band: band_at(used).map(str::to_owned),
            channel: used.get(3).and_then(|s| s.trim().parse().ok()),
            rate_mbps: used.get(4).and_then(|s| first_number(s)),
            network_bands,
        })
    }
}

/// The band pin as the shell names it, from `802-11-wireless.band`.
#[must_use]
pub fn pin_of(setting: &str) -> &'static str {
    match setting.trim() {
        "a" => "5",
        "bg" => "2.4",
        _ => "auto",
    }
}

/// The `802-11-wireless.band` value for a choice: "" (Auto), "bg" or "a".
///
/// # Errors
///
/// Fails for anything else; `NetworkManager` cannot keep a network on
/// 6 GHz, so "6" is refused rather than written as something it is not.
pub fn band_setting(choice: &str) -> Result<&'static str, Error> {
    match choice {
        "auto" => Ok(""),
        "2.4" => Ok("bg"),
        "5" => Ok("a"),
        "6" => Err(Error::Invalid(
            "NetworkManager cannot keep a network on 6 GHz".into(),
        )),
        other => Err(Error::Invalid(format!(
            "band must be auto, 2.4 or 5, got {other:?}"
        ))),
    }
}

/// Keep the network in use on one band (or let it choose again, "auto"),
/// saved with the network, and join it again so it applies now.
///
/// # Errors
///
/// Fails for an unknown band, when not connected, or when `nmcli` fails.
pub fn set_band<R: Runner>(host: &Host<R>, choice: &str) -> Result<(), Error> {
    let setting = band_setting(choice)?;
    let uuid = wifi_uuid(host)?;
    host.run(
        "nmcli",
        &[
            "connection",
            "modify",
            "uuid",
            &uuid,
            "802-11-wireless.band",
            setting,
        ],
    )?;
    host.runner.run(
        "nmcli",
        &["connection", "up", "uuid", &uuid],
        None,
        SLOW_TIMEOUT,
    )?;
    Ok(())
}

/// Keep a saved network on one band (or let it choose again, "auto") by
/// its name, joined or not: a pin can be undone out of the network's reach
/// (ADR 0331). Joined again only when it is the network in use.
///
/// # Errors
///
/// Fails for an unknown band, a network not saved, or when `nmcli` fails.
pub fn set_band_of<R: Runner>(host: &Host<R>, choice: &str, ssid: &str) -> Result<(), Error> {
    let setting = band_setting(choice)?;
    let saved = crate::wifi::saved(host)?;
    let uuid = crate::wifi::saved_for(&saved, ssid)
        .map(|p| p.uuid.clone())
        .ok_or_else(|| Error::Invalid(format!("{ssid} is not a saved network")))?;
    host.run(
        "nmcli",
        &[
            "connection",
            "modify",
            "uuid",
            &uuid,
            "802-11-wireless.band",
            setting,
        ],
    )?;
    if wifi_uuid(host).ok().as_deref() == Some(uuid.as_str()) {
        host.runner.run(
            "nmcli",
            &["connection", "up", "uuid", &uuid],
            None,
            SLOW_TIMEOUT,
        )?;
    }
    Ok(())
}

/// The profile of the Wi-Fi network in use, and its device.
fn wifi_profile<R: Runner>(host: &Host<R>) -> Result<(String, String), Error> {
    let Some(device) = wifi_device(host)? else {
        return Err(Error::Invalid("not connected to a Wi-Fi network".into()));
    };
    let show = host.run(
        "nmcli",
        &["-t", "-f", "GENERAL.CON-UUID", "device", "show", &device],
    )?;
    let lines: Vec<Vec<String>> = show.lines().map(split_terse).collect();
    let uuid = values(&lines, "GENERAL.CON-UUID")
        .next()
        .ok_or_else(|| Error::Invalid("the network in use has no profile".into()))?
        .to_owned();
    Ok((device, uuid))
}

fn wifi_uuid<R: Runner>(host: &Host<R>) -> Result<String, Error> {
    wifi_profile(host).map(|(_, uuid)| uuid)
}

/// What to set the DNS of the network in use to.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Dns {
    /// The servers the network gives.
    Auto,
    /// These servers, and none from the network.
    Servers(Vec<IpAddr>),
}

impl Dns {
    /// `auto`, a preset id, or a comma separated list of addresses.
    ///
    /// # Errors
    ///
    /// Names what is not an address, or says the list is empty.
    pub fn parse(s: &str) -> Result<Self, Error> {
        let s = s.trim();
        if s == "auto" {
            return Ok(Self::Auto);
        }
        if let Some((_, _, list)) = PRESETS.iter().find(|(id, _, _)| *id == s) {
            return Ok(Self::Servers(
                list.iter().filter_map(|a| a.parse().ok()).collect(),
            ));
        }
        let mut out = Vec::new();
        for part in s.split([',', ' ']).map(str::trim).filter(|p| !p.is_empty()) {
            out.push(
                part.parse()
                    .map_err(|_| Error::Invalid(format!("not an IP address: {part}")))?,
            );
        }
        if out.is_empty() {
            return Err(Error::Invalid("no DNS server given".into()));
        }
        Ok(Self::Servers(out))
    }
}

/// Set the DNS of the network in use, and apply it at once.
///
/// # Errors
///
/// Fails when not connected or `nmcli` fails.
pub fn set_dns<R: Runner>(host: &Host<R>, dns: &Dns) -> Result<(), Error> {
    let (device, uuid) = wifi_profile(host)?;
    let (v4, v6, ignore) = match dns {
        Dns::Auto => (String::new(), String::new(), "no"),
        Dns::Servers(list) => {
            let pick = |six: bool| {
                list.iter()
                    .filter(|a| a.is_ipv6() == six)
                    .map(ToString::to_string)
                    .collect::<Vec<_>>()
                    .join(",")
            };
            (pick(false), pick(true), "yes")
        }
    };
    host.run(
        "nmcli",
        &[
            "connection",
            "modify",
            "uuid",
            &uuid,
            "ipv4.dns",
            &v4,
            "ipv4.ignore-auto-dns",
            ignore,
            "ipv6.dns",
            &v6,
            "ipv6.ignore-auto-dns",
            ignore,
        ],
    )?;
    host.run("nmcli", &["device", "reapply", &device])?;
    Ok(())
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Ping {
    pub target: String,
    pub sent: u32,
    pub received: u32,
    /// Lost packets, in percent.
    pub loss: f64,
    /// Round trip, in milliseconds; `None` when nothing came back.
    pub avg_ms: Option<f64>,
    /// How much the round trip varies (mdev), in milliseconds.
    pub jitter_ms: Option<f64>,
}

/// Read `ping -q` output.
pub fn parse_ping(target: &str, out: &str) -> Ping {
    let mut p = Ping {
        target: target.to_owned(),
        sent: 0,
        received: 0,
        loss: 100.0,
        avg_ms: None,
        jitter_ms: None,
    };
    for line in out.lines() {
        if line.contains("packets transmitted") {
            let nums: Vec<&str> = line.split(',').map(str::trim).collect();
            p.sent = nums.first().and_then(|s| first_number(s)).unwrap_or(0);
            p.received = nums.get(1).and_then(|s| first_number(s)).unwrap_or(0);
            if let Some(l) = nums.iter().find(|s| s.ends_with("packet loss")) {
                p.loss = l
                    .split('%')
                    .next()
                    .and_then(|n| n.trim().parse().ok())
                    .unwrap_or(100.0);
            }
        } else if let Some(rest) = line
            .split(" = ")
            .nth(1)
            .filter(|_| line.starts_with("rtt") || line.starts_with("round-trip"))
        {
            let n: Vec<f64> = rest
                .trim_end_matches(" ms")
                .split('/')
                .filter_map(|v| v.trim().parse().ok())
                .collect();
            if n.len() == 4 {
                p.avg_ms = Some(n[1]);
                p.jitter_ms = Some(n[3]);
            }
        }
    }
    p
}

/// Ping `target` five times, 0.2 s apart. All lost is a result, not an error.
///
/// # Errors
///
/// Fails when `target` is not an address or `ping` cannot run.
pub fn ping<R: Runner>(host: &Host<R>, target: &str) -> Result<Ping, Error> {
    let addr: IpAddr = target
        .parse()
        .map_err(|_| Error::Invalid(format!("not an IP address: {target}")))?;
    let t = addr.to_string();
    match host.runner.run(
        "ping",
        &["-n", "-q", "-c", "5", "-i", "0.2", "-W", "1", &t],
        None,
        TIMEOUT,
    ) {
        Ok(out) => Ok(parse_ping(&t, &out)),
        Err(Error::Failed { .. }) => Ok(parse_ping(
            &t,
            "5 packets transmitted, 0 received, 100% packet loss",
        )),
        Err(e) => Err(e),
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Speed {
    pub down_mbps: f64,
    pub up_mbps: f64,
}

const DOWN_URL: &str = "https://speed.cloudflare.com/__down?bytes=";
const UP_URL: &str = "https://speed.cloudflare.com/__up";
const SPEED_TIMEOUT: Duration = Duration::from_secs(20);

/// What `curl -w` writes for one transfer: the bytes moved, when the
/// transfer itself began and when it ended (seconds from the start).
const DOWN_FORMAT: &str = "%{size_download} %{time_starttransfer} %{time_total}";
const UP_FORMAT: &str = "%{size_upload} %{time_pretransfer} %{time_total}";

/// ADR 0294: bytes a second of one transfer, counting only the time the
/// bytes were moving: the name lookup, the connection, TLS and the wait
/// for the first byte are left out, so a small or far server does not make
/// a fast line look slow.
///
/// # Errors
///
/// Fails when `curl` wrote something else, or nothing moved.
pub fn transfer_rate(curl_out: &str) -> Result<f64, Error> {
    let bad = || Error::Invalid(format!("curl said {curl_out:?}, not a transfer"));
    let n: Vec<f64> = curl_out
        .split_whitespace()
        .map(|v| v.parse::<f64>().map_err(|_| bad()))
        .collect::<Result<_, _>>()?;
    let [bytes, start, end] = n[..] else {
        return Err(bad());
    };
    let moving = end - start;
    if bytes <= 0.0 || !moving.is_finite() || moving <= 0.0 {
        return Err(bad());
    }
    Ok(bytes / moving)
}

/// Megabits a second, to one decimal.
fn to_mbps(bytes_per_s: f64) -> f64 {
    (bytes_per_s * 8.0 / 1_000_000.0 * 10.0).round() / 10.0
}

/// ADR 0294: how many bytes the measured transfer moves: enough for about
/// `secs` seconds at the rate the short first transfer saw, kept between
/// `min` and `max`. A slow line is then measured in full, never cut off by
/// the time limit, and a fast one long enough to leave its slow start.
#[must_use]
pub fn sized_for(bytes_per_s: f64, secs: f64, min: u64, max: u64) -> u64 {
    let want = (bytes_per_s * secs).round();
    if !want.is_finite() || want <= 0.0 {
        return min;
    }
    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
    let want = want as u64;
    want.clamp(min, max)
}

/// One transfer's rate and how long its bytes moved.
fn timed(curl_out: &str) -> Result<(f64, f64), Error> {
    let rate = transfer_rate(curl_out)?;
    let bytes: f64 = curl_out
        .split_whitespace()
        .next()
        .and_then(|b| b.parse().ok())
        .unwrap_or(0.0);
    Ok((rate, bytes / rate))
}

/// #348 review: how fast the line is, roughly, without ever running out
/// of time on a slow one: a small transfer first (`start` bytes), ten
/// times larger while the last moved in under half a second, up to
/// `top`. At 0.1 Mbit/s the first 100 kB takes 8 s, inside the limit; a
/// fast line reaches a transfer long enough to leave its slow start.
fn estimate(
    mut once: impl FnMut(u64) -> Result<(f64, f64), Error>,
    start: u64,
    top: u64,
) -> Result<f64, Error> {
    let mut size = start;
    loop {
        let (rate, secs) = once(size)?;
        if secs >= 0.5 || size >= top {
            return Ok(rate);
        }
        size = (size * 10).min(top);
    }
}

fn download<R: Runner>(host: &Host<R>, bytes: u64) -> Result<(f64, f64), Error> {
    let url = format!("{DOWN_URL}{bytes}");
    let args = [
        "-s",
        "-o",
        "/dev/null",
        "--max-time",
        "15",
        "-w",
        DOWN_FORMAT,
        url.as_str(),
    ];
    timed(&host.runner.run("curl", &args, None, SPEED_TIMEOUT)?)
}

fn upload<R: Runner>(host: &Host<R>, bytes: u64) -> Result<(f64, f64), Error> {
    let payload = vec![0u8; usize::try_from(bytes).unwrap_or(usize::MAX)];
    let args = [
        "-s",
        "-o",
        "/dev/null",
        "--max-time",
        "15",
        "-w",
        UP_FORMAT,
        "--data-binary",
        "@-",
        UP_URL,
    ];
    timed(
        &host
            .runner
            .run("curl", &args, Some(&payload), SPEED_TIMEOUT)?,
    )
}

/// ADR 0294: the line's real speed through Cloudflare's speed service,
/// each way in two steps: an estimate (`estimate`: 100 kB down, 50 kB up,
/// growing tenfold while a transfer moves in under half a second, to
/// 10 MB and 5 MB), then one transfer sized for about six seconds down and
/// five up (100 kB to 100 MB down, 50 kB to 25 MB up), whose rate, counted
/// only while bytes move, is the answer. A slow line is measured whole and
/// never cut off; a fast one long enough to leave its slow start.
///
/// # Errors
///
/// Fails when `curl` fails or there is no internet.
pub fn speed_test<R: Runner>(host: &Host<R>) -> Result<Speed, Error> {
    let first = estimate(|n| download(host, n), 100_000, 10_000_000)?;
    let (down, _) = download(host, sized_for(first, 6.0, 100_000, 100_000_000))?;
    let first_up = estimate(|n| upload(host, n), 50_000, 5_000_000)?;
    let (up, _) = upload(host, sized_for(first_up, 5.0, 50_000, 25_000_000))?;
    Ok(Speed {
        down_mbps: to_mbps(down),
        up_mbps: to_mbps(up),
    })
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Qr {
    pub ssid: String,
    /// One string per row, `1` for a dark module.
    pub rows: Vec<String>,
}

/// Escape `\ ; , : "` for a `WIFI:` code.
fn qr_escape(s: &str) -> String {
    let mut out = String::new();
    for c in s.chars() {
        if matches!(c, '\\' | ';' | ',' | ':' | '"') {
            out.push('\\');
        }
        out.push(c);
    }
    out
}

/// The text a phone's camera joins a network from.
pub fn qr_text(ssid: &str, security: &str, password: Option<&str>) -> String {
    match password {
        Some(p) if !p.is_empty() => format!(
            "WIFI:T:{security};S:{};P:{};;",
            qr_escape(ssid),
            qr_escape(p)
        ),
        _ => format!("WIFI:T:nopass;S:{};;", qr_escape(ssid)),
    }
}

/// `qrencode -t ASCII` output as rows of 0 and 1 (two characters a module).
pub fn parse_qr_ascii(out: &str) -> Vec<String> {
    out.lines()
        .map(|l| {
            l.as_bytes()
                .chunks(2)
                .map(|c| if c[0] == b'#' { '1' } else { '0' })
                .collect::<String>()
        })
        .filter(|r: &String| !r.is_empty())
        .collect()
}

/// The network in use as a QR code a phone's camera joins.
///
/// # Errors
///
/// Fails when not connected, or `nmcli` or `qrencode` fails.
pub fn qr<R: Runner>(host: &Host<R>) -> Result<Qr, Error> {
    let l = link(host)?.ok_or_else(|| Error::Invalid("not connected to a Wi-Fi network".into()))?;
    let prof = host.run(
        "nmcli",
        &[
            "-s",
            "-g",
            "802-11-wireless.ssid,802-11-wireless-security.key-mgmt,802-11-wireless-security.psk",
            "connection",
            "show",
            "uuid",
            &l.uuid,
        ],
    )?;
    let mut it = prof.lines();
    let ssid = it.next().unwrap_or("").to_owned();
    let mgmt = it.next().unwrap_or("").trim().to_owned();
    let psk = it.next().map(str::to_owned);
    if mgmt.starts_with("wpa-eap") {
        return Err(Error::Unsupported(
            "a work or school network cannot be shared as a code".into(),
        ));
    }
    let security = if mgmt == "sae" { "SAE" } else { "WPA" };
    let text = qr_text(&ssid, security, psk.as_deref());
    let out = host.runner.run(
        "qrencode",
        &["-t", "ASCII", "-m", "1"],
        Some(text.as_bytes()),
        SLOW_TIMEOUT,
    )?;
    Ok(Qr {
        ssid,
        rows: parse_qr_ascii(&out),
    })
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::exec::fake::Script;

    fn host(script: Script, root: &std::path::Path) -> Host<Script> {
        Host {
            root: root.to_owned(),
            runner: script,
            state_dir: root.join("state"),
            runtime_dir: None,
        }
    }

    const STATUS: &str = "nmcli -t -f DEVICE,TYPE,STATE device status";

    #[test]
    fn the_link_reads_address_gateway_dns_band_and_counters() {
        let t = tempfile::tempdir().expect("temp dir");
        let stats = t.path().join("sys/class/net/wlan0/statistics");
        std::fs::create_dir_all(&stats).expect("stats");
        std::fs::write(stats.join("rx_bytes"), "1200\n").expect("rx");
        std::fs::write(stats.join("tx_bytes"), "340\n").expect("tx");
        let s = Script::default()
            .expect(STATUS, "lo:loopback:connected (externally)\nwlan0:wifi:connected\n")
            .expect(
                SHOW,
                "GENERAL.CON-UUID:u1\nIP4.ADDRESS[1]:192.168.1.20/24\nIP4.GATEWAY:192.168.1.1\nIP4.DNS[1]:1.1.1.1\nIP4.DNS[2]:1.0.0.1\nWIFI-PROPERTIES.2GHZ:yes\nWIFI-PROPERTIES.5GHZ:yes\n",
            )
            .expect(PROFILE, "yes\n1.1.1.1,1.0.0.1\na\n")
            .expect(
                LIST,
                " :Home\\:2:2412 MHz:1:130 Mbit/s\n*:Home\\:2:5180 MHz:36:540 Mbit/s\n :Home\\:2:5955 MHz:1:860 Mbit/s\n :Cafe:2437 MHz:6:65 Mbit/s\n :Home\\:2:2462 MHz:11:130 Mbit/s\n",
            );
        let h = host(s, t.path());
        let l = link(&h).expect("link").expect("connected");
        assert!(h.runner.done());
        assert_eq!(l.ip.as_deref(), Some("192.168.1.20"));
        assert_eq!(l.gateway.as_deref(), Some("192.168.1.1"));
        assert_eq!(l.dns, vec!["1.1.1.1", "1.0.0.1"]);
        assert_eq!(l.dns_mode, "cloudflare");
        assert_eq!(l.band.as_deref(), Some("5 GHz"));
        assert_eq!(l.channel, Some(36));
        assert_eq!(l.rate_mbps, Some(540));
        assert_eq!((l.rx_bytes, l.tx_bytes), (Some(1200), Some(340)));
        // ADR 0331: the bands the card has, the bands this network (every
        // access point under its name) is seen on, and the pin it keeps.
        assert_eq!(l.card_bands, vec!["2.4", "5"]);
        assert_eq!(l.network_bands, vec!["2.4", "5", "6"]);
        assert_eq!(l.band_pin, "5");
    }

    const SHOW: &str = "nmcli -t -f GENERAL.CON-UUID,IP4.ADDRESS,IP4.GATEWAY,IP4.DNS,WIFI-PROPERTIES.2GHZ,WIFI-PROPERTIES.5GHZ device show wlan0";
    const PROFILE: &str =
        "nmcli -g ipv4.ignore-auto-dns,ipv4.dns,802-11-wireless.band connection show uuid u1";
    const LIST: &str =
        "nmcli -t -f IN-USE,SSID,FREQ,CHAN,RATE device wifi list ifname wlan0 --rescan no";

    #[test]
    fn a_card_without_5_ghz_and_no_pin_read_as_such() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .expect(STATUS, "wlan0:wifi:connected\n")
            .expect(
                SHOW,
                "GENERAL.CON-UUID:u1\nWIFI-PROPERTIES.2GHZ:yes\nWIFI-PROPERTIES.5GHZ:no\n",
            )
            .expect(PROFILE, "no\n\n\n")
            .expect(LIST, "*:Cafe:2437 MHz:6:65 Mbit/s\n");
        let h = host(s, t.path());
        let l = link(&h).expect("link").expect("connected");
        assert_eq!(l.card_bands, vec!["2.4"]);
        assert_eq!(l.network_bands, vec!["2.4"]);
        assert_eq!(l.band_pin, "auto");
    }

    #[test]
    fn the_pin_read_and_written_as_networkmanager_keeps_it() {
        assert_eq!(pin_of("a"), "5");
        assert_eq!(pin_of("bg"), "2.4");
        assert_eq!(pin_of(""), "auto");
        assert_eq!(pin_of("--"), "auto");
        assert_eq!(band_setting("auto").expect("auto"), "");
        assert_eq!(band_setting("2.4").expect("2.4"), "bg");
        assert_eq!(band_setting("5").expect("5"), "a");
        // NetworkManager has no 6 GHz pin: refused, never written wrong.
        assert!(band_setting("6").is_err());
        assert!(band_setting("a").is_err());
    }

    #[test]
    fn a_band_pin_is_saved_with_the_network_and_rejoined() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .expect(STATUS, "wlan0:wifi:connected\n")
            .expect(
                "nmcli -t -f GENERAL.CON-UUID device show wlan0",
                "GENERAL.CON-UUID:u1\n",
            )
            .expect("nmcli connection modify uuid u1 802-11-wireless.band a", "")
            .expect("nmcli connection up uuid u1", "");
        let h = host(s, t.path());
        set_band(&h, "5").expect("set");
        assert!(h.runner.done());

        let s = Script::default()
            .expect(STATUS, "wlan0:wifi:connected\n")
            .expect(
                "nmcli -t -f GENERAL.CON-UUID device show wlan0",
                "GENERAL.CON-UUID:u1\n",
            )
            .expect("nmcli connection modify uuid u1 802-11-wireless.band ", "")
            .expect("nmcli connection up uuid u1", "");
        let h = host(s, t.path());
        set_band(&h, "auto").expect("auto");
        assert!(h.runner.done());
        // Refused before anything runs.
        let h = host(Script::default(), t.path());
        assert!(set_band(&h, "6").is_err());
    }

    #[test]
    fn a_saved_network_out_of_reach_has_its_pin_undone_by_name() {
        let t = tempfile::tempdir().expect("temp dir");
        let saved = |s: Script| {
            s.expect(
                "nmcli -t -f UUID,TYPE,TIMESTAMP connection show",
                "u-home:802-11-wireless:1700000000\n",
            )
            .expect(
                "nmcli -e no -g 802-11-wireless.ssid connection show uuid u-home",
                "Home\n",
            )
        };
        // Not joined: written, not brought up.
        let s = saved(Script::default())
            .expect(
                "nmcli connection modify uuid u-home 802-11-wireless.band ",
                "",
            )
            .expect(STATUS, "wlan0:wifi:disconnected\n");
        let h = host(s, t.path());
        set_band_of(&h, "auto", "Home").expect("auto");
        assert!(h.runner.done());
        // The network in use: joined again so it applies now.
        let s = saved(Script::default())
            .expect(
                "nmcli connection modify uuid u-home 802-11-wireless.band a",
                "",
            )
            .expect(STATUS, "wlan0:wifi:connected\n")
            .expect(
                "nmcli -t -f GENERAL.CON-UUID device show wlan0",
                "GENERAL.CON-UUID:u-home\n",
            )
            .expect("nmcli connection up uuid u-home", "");
        let h = host(s, t.path());
        set_band_of(&h, "5", "Home").expect("5");
        assert!(h.runner.done());
        // Not saved: said, nothing written.
        let h = host(saved(Script::default()), t.path());
        assert!(set_band_of(&h, "auto", "Cafe").is_err());
    }

    #[test]
    fn no_wifi_connected_is_no_link() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            Script::default().expect(STATUS, "eth0:ethernet:connected\nwlan0:wifi:disconnected\n"),
            t.path(),
        );
        assert_eq!(link(&h).expect("link"), None);
    }

    #[test]
    fn dns_modes_are_auto_a_preset_or_custom() {
        assert_eq!(dns_mode(false, &["1.1.1.1".into()]), "auto");
        assert_eq!(dns_mode(true, &[]), "auto");
        assert_eq!(
            dns_mode(true, &["9.9.9.9".into(), "149.112.112.112".into()]),
            "quad9"
        );
        assert_eq!(dns_mode(true, &["10.0.0.53".into()]), "custom");
    }

    #[test]
    fn a_preset_sets_both_families_and_applies_at_once() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .expect(STATUS, "wlan0:wifi:connected\n")
            .expect("nmcli -t -f GENERAL.CON-UUID device show wlan0", "GENERAL.CON-UUID:u1\n")
            .expect(
                "nmcli connection modify uuid u1 ipv4.dns 1.1.1.1,1.0.0.1 ipv4.ignore-auto-dns yes ipv6.dns 2606:4700:4700::1111,2606:4700:4700::1001 ipv6.ignore-auto-dns yes",
                "",
            )
            .expect("nmcli device reapply wlan0", "");
        let h = host(s, t.path());
        set_dns(&h, &Dns::parse("cloudflare").expect("preset")).expect("set");
        assert!(h.runner.done());
    }

    #[test]
    fn auto_gives_dns_back_to_the_network() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .expect(STATUS, "wlan0:wifi:connected\n")
            .expect("nmcli -t -f GENERAL.CON-UUID device show wlan0", "GENERAL.CON-UUID:u1\n")
            .expect("nmcli connection modify uuid u1 ipv4.dns  ipv4.ignore-auto-dns no ipv6.dns  ipv6.ignore-auto-dns no", "")
            .expect("nmcli device reapply wlan0", "");
        let h = host(s, t.path());
        set_dns(&h, &Dns::Auto).expect("set");
        assert!(h.runner.done());
    }

    #[test]
    fn custom_dns_must_be_addresses() {
        assert!(Dns::parse("10.0.0.53, 2001:db8::1").is_ok());
        assert!(Dns::parse("dns.example.org").is_err());
        assert!(Dns::parse("  ").is_err());
    }

    #[test]
    fn ping_output_is_read_and_all_lost_is_a_result() {
        let out = "PING 1.1.1.1 (1.1.1.1) 56(84) bytes of data.\n\n--- 1.1.1.1 ping statistics ---\n5 packets transmitted, 4 received, 20% packet loss, time 812ms\nrtt min/avg/max/mdev = 11.204/13.880/18.442/2.611 ms\n";
        let p = parse_ping("1.1.1.1", out);
        assert_eq!((p.sent, p.received), (5, 4));
        assert!((p.loss - 20.0).abs() < f64::EPSILON);
        assert_eq!(p.avg_ms, Some(13.88));
        assert_eq!(p.jitter_ms, Some(2.611));
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            Script::default().expect_fail("ping -n -q -c 5 -i 0.2 -W 1 10.9.9.9", ""),
            t.path(),
        );
        let lost = ping(&h, "10.9.9.9").expect("ping");
        assert!((lost.loss - 100.0).abs() < f64::EPSILON);
        assert_eq!(lost.avg_ms, None);
        assert!(ping(&h, "1.1.1.1; reboot").is_err());
    }

    #[test]
    fn the_qr_text_escapes_and_open_networks_take_no_password() {
        assert_eq!(
            qr_text("Cafe;1", "WPA", Some("p:w")),
            "WIFI:T:WPA;S:Cafe\\;1;P:p\\:w;;"
        );
        assert_eq!(qr_text("Guest", "WPA", None), "WIFI:T:nopass;S:Guest;;");
        assert_eq!(parse_qr_ascii("##  ##\n  ##  \n"), vec!["101", "010"]);
    }

    #[test]
    fn a_transfer_counts_only_while_bytes_move() {
        // 12.5 MB moved between 0.5 s (first byte) and 1.5 s: 100 Mbit/s,
        // though the whole call took 1.5 s.
        let r = transfer_rate("12500000 0.500000 1.500000").expect("rate");
        assert!((to_mbps(r) - 100.0).abs() < f64::EPSILON);
        assert!(transfer_rate("oops").is_err());
        assert!(transfer_rate("100 1.0").is_err());
        assert!(transfer_rate("0 0.1 0.2").is_err());
        assert!(transfer_rate("100 0.3 0.3").is_err());
    }

    #[test]
    fn the_measured_transfer_is_sized_to_the_line() {
        // 1 MB/s for 6 s is 6 MB; a 50 kB/s line still moves the 1 MB
        // floor; a gigabit line stops at 100 MB.
        assert_eq!(
            sized_for(1_000_000.0, 6.0, 1_000_000, 100_000_000),
            6_000_000
        );
        assert_eq!(sized_for(50_000.0, 6.0, 1_000_000, 100_000_000), 1_000_000);
        assert_eq!(
            sized_for(125_000_000.0, 6.0, 1_000_000, 100_000_000),
            100_000_000
        );
        assert_eq!(sized_for(f64::NAN, 6.0, 1_000_000, 100_000_000), 1_000_000);
    }

    fn speed_script(steps: &[(&str, u64, &str)]) -> Script {
        let s = Script::default();
        {
            let mut c = s.calls.borrow_mut();
            let down = "curl -s -o /dev/null --max-time 15 -w %{size_download} %{time_starttransfer} %{time_total} https://speed.cloudflare.com/__down?bytes=";
            let up = "curl -s -o /dev/null --max-time 15 -w %{size_upload} %{time_pretransfer} %{time_total} --data-binary @- https://speed.cloudflare.com/__up";
            for (way, n, out) in steps {
                let (cmdline, stdin) = if *way == "down" {
                    (format!("{down}{n}"), None)
                } else {
                    let len = usize::try_from(*n).expect("size");
                    (
                        up.to_owned(),
                        Some(String::from_utf8_lossy(&vec![0u8; len]).into_owned()),
                    )
                };
                c.push(crate::exec::fake::Call {
                    cmdline,
                    stdin,
                    result: Ok((*out).to_owned()),
                });
            }
        }
        s
    }

    #[test]
    fn speed_grows_the_estimate_then_measures_each_way() {
        // Down: 100 kB in 0.1 s and 1 MB in 0.2 s are too short to judge;
        // 10 MB in 1 s (10 MB/s) is the estimate; then 60 MB in 6 s: 80 Mbit/s.
        // Up: 50 kB in 0.1 s, then 500 kB in 0.5 s (1 MB/s); then 5 MB in 2 s: 20 Mbit/s.
        let s = speed_script(&[
            ("down", 100_000, "100000 0.2 0.3"),
            ("down", 1_000_000, "1000000 0.2 0.4"),
            ("down", 10_000_000, "10000000 0.2 1.2"),
            ("down", 60_000_000, "60000000 0.3 6.3"),
            ("up", 50_000, "50000 0.2 0.3"),
            ("up", 500_000, "500000 0.25 0.75"),
            ("up", 5_000_000, "5000000 0.4 2.4"),
        ]);
        let h = host(s, std::path::Path::new("/tmp"));
        let sp = speed_test(&h).expect("speed");
        assert!((sp.down_mbps - 80.0).abs() < f64::EPSILON, "{sp:?}");
        assert!((sp.up_mbps - 20.0).abs() < f64::EPSILON, "{sp:?}");
        assert!(h.runner.done());
    }

    #[test]
    fn a_slow_line_is_measured_not_failed() {
        // #348 review: 0.1 Mbit/s down (12.5 kB/s) and 0.05 Mbit/s up: the
        // first transfers take 8 s, inside the 15 s limit, and are the
        // estimate; the measured ones keep to the floor.
        let s = speed_script(&[
            ("down", 100_000, "100000 0.5 8.5"),
            ("down", 100_000, "100000 0.5 8.5"),
            ("up", 50_000, "50000 0.5 8.5"),
            ("up", 50_000, "50000 0.5 8.5"),
        ]);
        let h = host(s, std::path::Path::new("/tmp"));
        let sp = speed_test(&h).expect("speed");
        assert!((sp.down_mbps - 0.1).abs() < 1e-9, "{sp:?}");
        assert!((sp.up_mbps - 0.1).abs() < 1e-9, "{sp:?}");
        assert!(h.runner.done());
    }
}
