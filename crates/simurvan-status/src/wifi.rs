//! Wi-Fi through `NetworkManager`'s `nmcli`.
//!
//! Only terse output (`-t`) is parsed, with `LC_ALL=C`, so the format does
//! not depend on the user's language.

use crate::{Error, Host, Runner, SLOW_TIMEOUT};
use serde::Serialize;
use std::io::Write;
use std::path::PathBuf;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct WifiStatus {
    /// The Wi-Fi radio is on.
    pub enabled: bool,
    /// The network in use, if connected.
    pub ssid: Option<String>,
    /// Its signal, 0..=100.
    pub signal: Option<u8>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum Security {
    /// No password: open, or OWE (Enhanced Open), which encrypts without one.
    Open,
    /// WPA/WPA2 personal (a password).
    Psk,
    /// WPA3 personal only.
    Sae,
    /// 802.1X (enterprise). Connect from the network settings app.
    Enterprise,
    /// WEP: broken encryption, refused.
    Wep,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Network {
    pub ssid: String,
    pub signal: u8,
    pub security: Security,
    pub active: bool,
    /// `NetworkManager` already has a saved profile for it.
    pub known: bool,
}

/// Split one line of `nmcli -t` output. Fields are separated by `:`;
/// a literal `:` is written `\:` and a literal `\` is `\\`.
pub fn split_terse(line: &str) -> Vec<String> {
    let mut out = vec![String::new()];
    let mut chars = line.chars();
    while let Some(c) = chars.next() {
        match c {
            '\\' => {
                if let (Some(next), Some(last)) = (chars.next(), out.last_mut()) {
                    last.push(next);
                }
            }
            ':' => out.push(String::new()),
            c => {
                if let Some(last) = out.last_mut() {
                    last.push(c);
                }
            }
        }
    }
    out
}

/// Classify nmcli's SECURITY field. nmcli writes space-separated words:
/// `WEP`, `WPA1`, `WPA2`, `WPA3`, `OWE`, `OWE-TM`, `802.1X`,
/// `WPA-EAP-SUITE-B-192`, or nothing for an open network
/// (`NetworkManager`, `src/nmcli/devices.c`).
fn security_of(field: &str) -> Security {
    let words: Vec<&str> = field.split_whitespace().collect();
    let has = |w: &str| words.contains(&w);
    if words.is_empty() || words == ["--"] {
        Security::Open
    } else if has("WEP") {
        Security::Wep
    } else if has("802.1X") || has("WPA-EAP-SUITE-B-192") {
        Security::Enterprise
    } else if has("WPA1") || has("WPA2") {
        // WPA2/WPA3 transition networks take a WPA2 password too.
        Security::Psk
    } else if has("WPA3") {
        Security::Sae
    } else if has("OWE") || has("OWE-TM") {
        Security::Open
    } else {
        Security::Psk
    }
}

/// Check a password against what the network's key management accepts:
/// WPA-PSK takes 8..=63 characters or a raw key of 64 hex digits; WPA3
/// (SAE) has no 63-character limit, so it takes 8..=128.
fn check_password(security: Security, pw: &str) -> Result<(), Error> {
    let ok = match security {
        Security::Sae => (8..=128).contains(&pw.len()),
        _ => {
            (8..=63).contains(&pw.len())
                || (pw.len() == 64 && pw.bytes().all(|b| b.is_ascii_hexdigit()))
        }
    };
    if ok {
        Ok(())
    } else if security == Security::Sae {
        Err(Error::Invalid(
            "a WPA3 password is 8 to 128 characters".into(),
        ))
    } else {
        Err(Error::Invalid(
            "a Wi-Fi password is 8 to 63 characters, or 64 hex digits".into(),
        ))
    }
}

/// Parse `nmcli -t -f IN-USE,SSID,SIGNAL,SECURITY device wifi list`.
/// Hidden networks (empty SSID) are dropped, and each SSID appears once,
/// keeping the active access point or else the strongest.
pub fn parse_list(text: &str, known: &[String]) -> Vec<Network> {
    let mut nets: Vec<Network> = Vec::new();
    for line in text.lines().filter(|l| !l.trim().is_empty()) {
        let f = split_terse(line);
        let [in_use, ssid, signal, security] = f.as_slice() else {
            continue;
        };
        if ssid.is_empty() {
            continue;
        }
        let net = Network {
            ssid: ssid.clone(),
            signal: signal.trim().parse::<u8>().unwrap_or(0).min(100),
            security: security_of(security),
            active: in_use.trim() == "*",
            known: known.iter().any(|k| k == ssid),
        };
        match nets.iter_mut().find(|n| n.ssid == net.ssid) {
            Some(old) => {
                let better = (net.active && !old.active)
                    || (net.active == old.active && net.signal > old.signal);
                if better {
                    *old = net;
                }
            }
            None => nets.push(net),
        }
    }
    nets.sort_by(|a, b| {
        b.active
            .cmp(&a.active)
            .then(b.known.cmp(&a.known))
            .then(b.signal.cmp(&a.signal))
            .then(a.ssid.cmp(&b.ssid))
    });
    nets
}

/// A saved Wi-Fi profile: `NetworkManager`'s UUID for it, the SSID it
/// joins and when it was last used (seconds since 1970, 0 for never).
/// Its name is not the SSID: `NetworkManager` names a second profile for a
/// network "<SSID> 1", and people rename profiles; only the UUID names one
/// profile and only the SSID says which network it joins.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Saved {
    pub uuid: String,
    pub ssid: String,
    pub used: u64,
}

/// The Wi-Fi profiles' UUIDs and last use, from
/// `nmcli -t -f UUID,TYPE,TIMESTAMP connection show`.
pub fn parse_saved(text: &str) -> Vec<(String, u64)> {
    text.lines()
        .filter_map(|l| {
            let f = split_terse(l);
            match f.as_slice() {
                [uuid, kind, used] if kind == "802-11-wireless" && !uuid.is_empty() => {
                    Some((uuid.clone(), used.trim().parse().unwrap_or(0)))
                }
                _ => None,
            }
        })
        .collect()
}

/// The saved profile that joins `ssid`, the one used last when there are
/// several (then the lowest UUID, so the choice is always the same).
pub fn saved_for<'a>(saved: &'a [Saved], ssid: &str) -> Option<&'a Saved> {
    saved
        .iter()
        .filter(|s| s.ssid == ssid)
        .max_by(|a, b| a.used.cmp(&b.used).then_with(|| b.uuid.cmp(&a.uuid)))
}

/// Bring a saved network up by its profile. A network kept on one band
/// (ADR 0331) that cannot be joined on it here (the 5 GHz radio out of
/// reach, only 2.4 GHz heard) is joined on any band instead: the person
/// asked for this network, and a pin must never leave it unjoinable with no
/// way back but forgetting it. The pin is cleared only when the join then
/// succeeds; otherwise it is put back and the first error is said.
fn up_saved<R: Runner>(host: &Host<R>, uuid: &str) -> Result<(), Error> {
    let up = || {
        host.runner
            .run(
                "nmcli",
                &["connection", "up", "uuid", uuid],
                None,
                SLOW_TIMEOUT,
            )
            .map(drop)
    };
    let Err(first) = up() else {
        return Ok(());
    };
    let pin = host
        .run(
            "nmcli",
            &[
                "-g",
                "802-11-wireless.band",
                "connection",
                "show",
                "uuid",
                uuid,
            ],
        )
        .map(|o| o.trim().to_owned())
        .unwrap_or_default();
    if pin.is_empty() {
        return Err(first);
    }
    let band = |value: &str| {
        host.run(
            "nmcli",
            &[
                "connection",
                "modify",
                "uuid",
                uuid,
                "802-11-wireless.band",
                value,
            ],
        )
    };
    band("")?;
    if up().is_ok() {
        return Ok(());
    }
    band(&pin)?;
    Err(first)
}

/// # Errors
///
/// Fails when `nmcli` fails.
pub fn radio_enabled<R: Runner>(host: &Host<R>) -> Result<bool, Error> {
    let out = host.run("nmcli", &["-t", "radio", "wifi"])?;
    Ok(out.trim() == "enabled")
}

/// # Errors
///
/// Fails when `nmcli` fails.
pub fn set_radio<R: Runner>(host: &Host<R>, on: bool) -> Result<(), Error> {
    host.run("nmcli", &["radio", "wifi", if on { "on" } else { "off" }])
        .map(drop)
}

/// The Wi-Fi profiles' UUIDs and last use.
fn saved_uuids<R: Runner>(host: &Host<R>) -> Result<Vec<(String, u64)>, Error> {
    let out = host.run(
        "nmcli",
        &["-t", "-f", "UUID,TYPE,TIMESTAMP", "connection", "show"],
    )?;
    Ok(parse_saved(&out))
}

/// The SSID the profile `uuid` joins (`-e no`: printed as it is, one line).
fn ssid_of<R: Runner>(host: &Host<R>, uuid: &str) -> Result<String, Error> {
    let out = host.run(
        "nmcli",
        &[
            "-e",
            "no",
            "-g",
            "802-11-wireless.ssid",
            "connection",
            "show",
            "uuid",
            uuid,
        ],
    )?;
    Ok(out.strip_suffix('\n').unwrap_or(&out).to_owned())
}

/// Every saved Wi-Fi profile with the SSID it joins.
///
/// # Errors
///
/// Fails when `nmcli` fails.
pub fn saved<R: Runner>(host: &Host<R>) -> Result<Vec<Saved>, Error> {
    saved_uuids(host)?
        .into_iter()
        .map(|(uuid, used)| {
            Ok(Saved {
                ssid: ssid_of(host, &uuid)?,
                uuid,
                used,
            })
        })
        .collect()
}

/// Networks in range. `rescan` asks the card for a fresh scan (slower).
///
/// # Errors
///
/// Fails when `nmcli` fails.
pub fn list<R: Runner>(host: &Host<R>, rescan: bool) -> Result<Vec<Network>, Error> {
    let saved = saved(host)?;
    scan(host, &saved, rescan)
}

/// Networks in range, `known` when one of `saved` joins it.
fn scan<R: Runner>(host: &Host<R>, saved: &[Saved], rescan: bool) -> Result<Vec<Network>, Error> {
    let known: Vec<String> = saved.iter().map(|s| s.ssid.clone()).collect();
    let args = [
        "-t",
        "-f",
        "IN-USE,SSID,SIGNAL,SECURITY",
        "device",
        "wifi",
        "list",
        "--rescan",
        if rescan { "yes" } else { "no" },
    ];
    let out = host.runner.run("nmcli", &args, None, SLOW_TIMEOUT)?;
    Ok(parse_list(&out, &known))
}

/// Radio state and the network in use, without scanning.
///
/// # Errors
///
/// Fails when `nmcli` fails.
pub fn status<R: Runner>(host: &Host<R>) -> Result<WifiStatus, Error> {
    let enabled = radio_enabled(host)?;
    if !enabled {
        return Ok(WifiStatus {
            enabled,
            ssid: None,
            signal: None,
        });
    }
    let out = host.run(
        "nmcli",
        &[
            "-t",
            "-f",
            "IN-USE,SSID,SIGNAL,SECURITY",
            "device",
            "wifi",
            "list",
            "--rescan",
            "no",
        ],
    )?;
    let active = parse_list(&out, &[]).into_iter().find(|n| n.active);
    Ok(WifiStatus {
        enabled,
        ssid: active.as_ref().map(|n| n.ssid.clone()),
        signal: active.map(|n| n.signal),
    })
}

/// A file holding a secret, readable only by the user, removed on drop.
struct SecretFile(PathBuf);

impl SecretFile {
    fn create(dir: &std::path::Path, contents: &str) -> Result<Self, Error> {
        use std::os::unix::fs::OpenOptionsExt;
        let io = |p: &PathBuf| {
            let p = p.clone();
            move |source| Error::Io { path: p, source }
        };
        for n in 0..100u32 {
            let path = dir.join(format!("simurvan-wifi-{}-{n}", std::process::id()));
            match std::fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(&path)
            {
                Ok(mut f) => {
                    let guard = Self(path.clone());
                    f.write_all(contents.as_bytes()).map_err(io(&path))?;
                    f.sync_all().map_err(io(&path))?;
                    return Ok(guard);
                }
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
                Err(e) => return Err(io(&path)(e)),
            }
        }
        Err(Error::Invalid("no free name for a secret file".into()))
    }
}

impl Drop for SecretFile {
    fn drop(&mut self) {
        // Best effort: a drop has nobody to report to, and the file is
        // unlinked either way.
        let _ = overwrite_in_place(&self.0);
        let _ = std::fs::remove_file(&self.0);
    }
}

/// Write zeros over the password's own bytes. Opened without truncating:
/// `std::fs::write` truncates first, which frees the pages that hold the
/// password (on tmpfs, its memory) and writes the zeros to new ones, leaving
/// the password where it was.
fn overwrite_in_place(path: &std::path::Path) -> std::io::Result<()> {
    let mut f = std::fs::OpenOptions::new().write(true).open(path)?;
    let len = usize::try_from(f.metadata()?.len())
        .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidData, e))?;
    f.write_all(&vec![0u8; len])?;
    f.sync_all()
}

fn check_ssid(ssid: &str) -> Result<(), Error> {
    // 802.11 allows 1..=32 bytes. Control characters would end up in
    // profile names and logs, so refuse them.
    if ssid.is_empty() || ssid.len() > 32 || ssid.chars().any(char::is_control) {
        return Err(Error::Invalid(format!(
            "not a valid network name: {ssid:?}"
        )));
    }
    Ok(())
}

/// Connect to `ssid`. A saved network is brought up as saved. A new secured
/// network needs `password`; it is saved to a new profile, and the profile is
/// removed again if the first connection fails, so a wrong password leaves
/// nothing behind. A network not in the scan is joined as a hidden one:
/// WPA-PSK with a password, open without one (an empty password is none).
///
/// # Errors
///
/// Fails when the name or password is invalid, the network needs enterprise sign-in, or `nmcli` fails.
pub fn connect<R: Runner>(host: &Host<R>, ssid: &str, password: Option<&str>) -> Result<(), Error> {
    check_ssid(ssid)?;
    if password.is_some() {
        // The password goes through a file there: say it is missing before
        // a profile is added that would only be removed again.
        host.runtime_dir()?;
    }
    let saved = saved(host)?;
    let nets = scan(host, &saved, false)?;
    let net = nets.iter().find(|n| n.ssid == ssid);

    // A saved network (in range or hidden) is brought up by its profile's
    // UUID, whatever the profile is called.
    if let Some(profile) = saved_for(&saved, ssid) {
        if let Some(pw) = password {
            return up_with_secret(host, &profile.uuid, pw);
        }
        return up_saved(host, &profile.uuid);
    }

    // A network not in the scan is a hidden one (or out of range): nothing
    // says how it is secured, so a password means WPA-PSK and none means
    // open, and its profile says it is hidden so `NetworkManager` probes
    // for it.
    let Some(net) = net else {
        return match password.filter(|p| !p.is_empty()) {
            Some(pw) => {
                check_password(Security::Psk, pw)?;
                add_and_up(
                    host,
                    &saved,
                    ssid,
                    &["wifi-sec.key-mgmt", "wpa-psk"],
                    true,
                    Some(pw),
                )
            }
            None => add_and_up(host, &saved, ssid, &[], true, None),
        };
    };
    match net.security {
        Security::Open => host
            .runner
            .run(
                "nmcli",
                &["device", "wifi", "connect", ssid],
                None,
                SLOW_TIMEOUT,
            )
            .map(drop),
        Security::Enterprise => Err(Error::Invalid(format!(
            "{ssid} uses enterprise (802.1X) sign-in: it needs a user name and a password"
        ))),
        Security::Wep => Err(Error::Unsupported(format!(
            "{ssid} uses WEP, which is broken and not supported"
        ))),
        security @ (Security::Psk | Security::Sae) => {
            let pw = password
                .filter(|p| !p.is_empty())
                .ok_or_else(|| Error::Invalid(format!("{ssid} needs a password")))?;
            check_password(security, pw)?;
            let key_mgmt = if security == Security::Sae {
                "sae"
            } else {
                "wpa-psk"
            };
            add_and_up(
                host,
                &saved,
                ssid,
                &["wifi-sec.key-mgmt", key_mgmt],
                false,
                Some(pw),
            )
        }
    }
}

/// Saves a new profile joining `ssid` with `settings` (and
/// `802-11-wireless.hidden yes` when `hidden`), brings it up (with
/// `password`, through a private file) and only then lets it join by
/// itself: saved joining by itself before it has its password,
/// `NetworkManager` can start its own attempt and ask the session for the
/// password while this one runs. A first connection that fails removes the
/// profile again, so a wrong password or a network not found leaves nothing
/// behind. `saved` are the profiles there were before.
fn add_and_up<R: Runner>(
    host: &Host<R>,
    saved: &[Saved],
    ssid: &str,
    settings: &[&str],
    hidden: bool,
    password: Option<&str>,
) -> Result<(), Error> {
    add_and_up_with(
        host,
        saved,
        ssid,
        settings,
        hidden,
        password,
        "802-11-wireless-security.psk",
    )
}

/// [`add_and_up`] with the password given as the secret `key`.
fn add_and_up_with<R: Runner>(
    host: &Host<R>,
    saved: &[Saved],
    ssid: &str,
    settings: &[&str],
    hidden: bool,
    password: Option<&str>,
    key: &str,
) -> Result<(), Error> {
    let mut args = vec![
        "connection",
        "add",
        "type",
        "wifi",
        "con-name",
        ssid,
        "ssid",
        ssid,
    ];
    args.extend_from_slice(settings);
    args.extend_from_slice(&["connection.autoconnect", "no"]);
    if hidden {
        args.extend_from_slice(&["802-11-wireless.hidden", "yes"]);
    }
    let added = host.run("nmcli", &args)?;
    // The new profile is the one nmcli names in its answer (audit
    // RX-CL-10: a lookup can miss it, and then it was left behind). With
    // no UUID there, it is the one that was not there before and joins
    // `ssid`: its name can be taken by another profile.
    let mut made = added_uuid(&added);
    if made.is_none() {
        for (uuid, _) in saved_uuids(host)? {
            if !saved.iter().any(|s| s.uuid == uuid) && ssid_of(host, &uuid)? == ssid {
                made = Some(uuid);
                break;
            }
        }
    }
    let uuid = made.ok_or_else(|| {
        Error::Invalid(format!(
            "NetworkManager did not save the new profile for {ssid}"
        ))
    })?;
    let up = match password {
        Some(pw) => up_with_key(host, &uuid, key, pw),
        None => host
            .runner
            .run(
                "nmcli",
                &["connection", "up", "uuid", &uuid],
                None,
                SLOW_TIMEOUT,
            )
            .map(drop),
    };
    if let Err(e) = up {
        // Leave nothing half-made behind. If this fails too, report the
        // original error, which is the useful one.
        let _ = host.run("nmcli", &["connection", "delete", "uuid", &uuid]);
        return Err(e);
    }
    host.run(
        "nmcli",
        &[
            "connection",
            "modify",
            "uuid",
            &uuid,
            "connection.autoconnect",
            "yes",
        ],
    )
    .map(drop)
}

/// The UUID in `nmcli connection add`'s answer, run with `LC_ALL=C`:
/// `Connection 'NAME' (UUID) successfully added.` The name can hold
/// brackets, so the UUID is the last bracketed part before the end.
fn added_uuid(answer: &str) -> Option<String> {
    let line = answer
        .lines()
        .map(str::trim)
        .find(|l| l.starts_with("Connection '") && l.ends_with(") successfully added."))?;
    let inner = line.strip_suffix(") successfully added.")?;
    let uuid = &inner[inner.rfind(" (")? + 2..];
    let is_uuid = uuid.len() == 36
        && uuid.char_indices().all(|(i, c)| {
            if matches!(i, 8 | 13 | 18 | 23) {
                c == '-'
            } else {
                c.is_ascii_hexdigit()
            }
        });
    is_uuid.then(|| uuid.to_owned())
}

/// Brings the profile `uuid` up with `password`, through a private file.
fn up_with_secret<R: Runner>(host: &Host<R>, uuid: &str, password: &str) -> Result<(), Error> {
    up_with_key(host, uuid, "802-11-wireless-security.psk", password)
}

/// Brings up `uuid` with `password` as the secret `key` (the PSK, or
/// `802-1x.password` for an enterprise network), through a private file.
fn up_with_key<R: Runner>(
    host: &Host<R>,
    uuid: &str,
    key: &str,
    password: &str,
) -> Result<(), Error> {
    if password.contains('\n') {
        return Err(Error::Invalid(
            "a Wi-Fi password cannot contain a newline".into(),
        ));
    }
    let file = SecretFile::create(host.runtime_dir()?, &format!("{key}:{password}\n"))?;
    let path = file.0.to_string_lossy().into_owned();
    host.runner
        .run(
            "nmcli",
            &["connection", "up", "uuid", uuid, "passwd-file", &path],
            None,
            SLOW_TIMEOUT,
        )
        .map(drop)
}

/// How an enterprise (802.1X) network checks the user name and password.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Eap {
    /// PEAP with `MSCHAPv2` inside: what most offices and universities use.
    Peap,
    /// TTLS with PAP inside.
    Ttls,
}

/// A sign-in for an enterprise (802.1X) network.
#[derive(Debug, Clone, Copy)]
pub struct Enterprise<'a> {
    /// The user name.
    pub identity: &'a str,
    /// The password; it goes to `NetworkManager` through a private file only.
    pub password: &'a str,
    /// PEAP or TTLS.
    pub eap: Eap,
    /// The server's domain. When given, its certificate must be signed by a
    /// certificate authority the system trusts and name that domain; when
    /// not, the server's certificate is not checked (said in the panel).
    pub domain: Option<&'a str>,
}

const ENTERPRISE_SERVER_POLICY: &str = "802-1x.eap,802-1x.system-ca-certs,802-1x.domain-suffix-match,802-1x.ca-cert,802-1x.ca-path,802-1x.phase1-auth-flags";

/// Reuse a profile only when we can confirm the requested outer TLS policy.
fn check_saved_server_policy<R: Runner>(
    host: &Host<R>,
    profile: &Saved,
    domain: &str,
) -> Result<(), Error> {
    let policy = host.run(
        "nmcli",
        &[
            "-g",
            ENTERPRISE_SERVER_POLICY,
            "connection",
            "show",
            "uuid",
            &profile.uuid,
        ],
    )?;
    let fields: Vec<_> = policy.split_terminator('\n').collect();
    // Require a single tunneled method and suffix. A custom CA can add
    // trust alongside the system store, and phase 1 flags can disable
    // certificate time checks. Leave existing profile settings intact.
    if matches!(fields.as_slice(), ["peap" | "ttls", "yes", suffix, "", "", "none"]
        if suffix.eq_ignore_ascii_case(domain))
    {
        return Ok(());
    }
    Err(Error::Invalid(format!(
        "Cannot verify the saved Wi-Fi profile for {} uses system certificates and server domain {domain}; update the profile or forget it and reconnect with the domain",
        profile.ssid
    )))
}

/// Joins the enterprise (802.1X) network `ssid` with `sign_in`: a new
/// profile (WPA-EAP, the method chosen, the user name), brought up with the
/// password through a private file, removed again when the first
/// connection fails, as [`connect`] does for a password. A network saved
/// before is brought up by its profile with the new password, provided
/// its server verification settings satisfy the requested domain policy.
///
/// # Errors
///
/// Fails when the name, user name, password or domain is not valid, the
/// network is in range and not an enterprise one, the saved profile's
/// requested server policy cannot be verified, or `nmcli` fails.
pub fn connect_enterprise<R: Runner>(
    host: &Host<R>,
    ssid: &str,
    sign_in: Enterprise<'_>,
) -> Result<(), Error> {
    check_ssid(ssid)?;
    let identity = sign_in.identity.trim();
    if identity.is_empty() || identity.contains('\n') || identity.len() > 256 {
        return Err(Error::Invalid("give the user name for this network".into()));
    }
    if sign_in.password.is_empty() {
        return Err(Error::Invalid(format!("{ssid} needs a password")));
    }
    let domain = sign_in.domain.map(str::trim).filter(|d| !d.is_empty());
    if let Some(d) = domain
        && !(d.len() <= 253
            && d.split('.')
                .all(|l| !l.is_empty() && l.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')))
    {
        return Err(Error::Invalid(format!("{d} is not a domain name")));
    }
    host.runtime_dir()?;
    let saved = saved(host)?;
    if let Some(profile) = saved_for(&saved, ssid) {
        if let Some(domain) = domain {
            check_saved_server_policy(host, profile, domain)?;
        }
        return up_with_key(host, &profile.uuid, "802-1x.password", sign_in.password);
    }
    let nets = scan(host, &saved, false)?;
    let hidden = match nets.iter().find(|n| n.ssid == ssid) {
        Some(n) if n.security != Security::Enterprise => {
            return Err(Error::Invalid(format!(
                "{ssid} does not use enterprise sign-in"
            )));
        }
        Some(_) => false,
        None => true,
    };
    let (eap, phase2) = match sign_in.eap {
        Eap::Peap => ("peap", "mschapv2"),
        Eap::Ttls => ("ttls", "pap"),
    };
    let mut settings = vec![
        "wifi-sec.key-mgmt",
        "wpa-eap",
        "802-1x.eap",
        eap,
        "802-1x.phase2-auth",
        phase2,
        "802-1x.identity",
        identity,
    ];
    match domain {
        Some(d) => settings.extend_from_slice(&[
            "802-1x.system-ca-certs",
            "yes",
            "802-1x.domain-suffix-match",
            d,
        ]),
        None => settings.extend_from_slice(&["802-1x.system-ca-certs", "no"]),
    }
    add_and_up_with(
        host,
        &saved,
        ssid,
        &settings,
        hidden,
        Some(sign_in.password),
        "802-1x.password",
    )
}

/// Takes down the Wi-Fi connection in use, by its profile's UUID (its name
/// is not the SSID). Nothing to do when none is in use.
///
/// # Errors
///
/// Fails when `nmcli` fails.
pub fn disconnect<R: Runner>(host: &Host<R>) -> Result<(), Error> {
    let out = host.run(
        "nmcli",
        &["-t", "-f", "UUID,TYPE", "connection", "show", "--active"],
    )?;
    for line in out.lines() {
        if let [uuid, kind] = split_terse(line).as_slice()
            && kind == "802-11-wireless"
            && !uuid.is_empty()
        {
            host.run("nmcli", &["connection", "down", "uuid", uuid])?;
        }
    }
    Ok(())
}

/// Remove a saved network: every profile that joins `ssid`.
///
/// # Errors
///
/// Fails when the name is invalid, no saved profile joins it, or `nmcli` fails.
pub fn forget<R: Runner>(host: &Host<R>, ssid: &str) -> Result<(), Error> {
    check_ssid(ssid)?;
    let profiles: Vec<Saved> = saved(host)?
        .into_iter()
        .filter(|s| s.ssid == ssid)
        .collect();
    if profiles.is_empty() {
        return Err(Error::Invalid(format!("{ssid} is not a saved network")));
    }
    for p in profiles {
        host.run("nmcli", &["connection", "delete", "uuid", &p.uuid])?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]

    #[test]
    fn the_secret_file_is_zeroed_in_place_and_removed() {
        let t = tempfile::tempdir().expect("temp dir");
        let file = super::SecretFile::create(t.path(), "hunter2").expect("secret file");
        let path = file.0.clone();
        // A second name for the same inode sees what the drop leaves in it.
        let other = t.path().join("other");
        std::fs::hard_link(&path, &other).expect("link");
        drop(file);
        assert!(!path.exists());
        assert_eq!(std::fs::read(&other).expect("read"), vec![0u8; 7]);
    }
    use super::*;
    use crate::exec::fake::Script;

    const LIST: &str = "nmcli -t -f IN-USE,SSID,SIGNAL,SECURITY device wifi list --rescan no";
    const SAVED: &str = "nmcli -t -f UUID,TYPE,TIMESTAMP connection show";
    const ACTIVE: &str = "nmcli -t -f UUID,TYPE connection show --active";
    /// The new profile joins by itself only once its first connection worked.
    const AUTOCONNECT_NEW: &str = "nmcli connection modify uuid u-new connection.autoconnect yes";

    /// The command that reads which SSID the profile `uuid` joins.
    fn ssid_of(uuid: &str) -> String {
        format!("nmcli -e no -g 802-11-wireless.ssid connection show uuid {uuid}")
    }

    fn host(script: Script, run: &std::path::Path) -> Host<Script> {
        Host {
            root: run.to_owned(),
            runner: script,
            state_dir: run.join("state"),
            runtime_dir: Some(run.to_owned()),
        }
    }

    #[test]
    fn terse_escapes() {
        assert_eq!(
            split_terse(r"*:Cafe\:2\\B:70:WPA2"),
            ["*", r"Cafe:2\B", "70", "WPA2"]
        );
        assert_eq!(split_terse(":::"), ["", "", "", ""]);
    }

    #[test]
    fn list_dedups_sorts_and_classifies() {
        let text = "\
 :Saman-2.4G:60:WPA2
*:Saman-5G:82:WPA2
 :Saman-5G:40:WPA2
 ::90:WPA2
 :Firuze Cafe:55:
 :Office:30:WPA2 802.1X
 :Home6:70:WPA3
";
        let nets = parse_list(text, &["Saman-2.4G".into()]);
        let names: Vec<_> = nets.iter().map(|n| n.ssid.as_str()).collect();
        assert_eq!(
            names,
            ["Saman-5G", "Saman-2.4G", "Home6", "Firuze Cafe", "Office"]
        );
        assert!(nets[0].active && nets[0].signal == 82);
        assert!(nets[1].known);
        assert_eq!(nets[2].security, Security::Sae);
        assert_eq!(nets[3].security, Security::Open);
        assert_eq!(nets[4].security, Security::Enterprise);
    }

    #[test]
    fn status_when_radio_off_does_not_scan() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            Script::default().expect("nmcli -t radio wifi", "disabled\n"),
            t.path(),
        );
        let s = status(&h).ok();
        assert_eq!(
            s,
            Some(WifiStatus {
                enabled: false,
                ssid: None,
                signal: None
            })
        );
        assert!(h.runner.done());
    }

    #[test]
    fn status_reports_active_network() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            Script::default()
                .expect("nmcli -t radio wifi", "enabled\n")
                .expect(LIST, "*:Saman-5G:82:WPA2\n :Other:20:WPA2\n"),
            t.path(),
        );
        let s = status(&h).ok();
        assert_eq!(s.and_then(|s| s.ssid), Some("Saman-5G".to_string()));
    }

    #[test]
    fn new_secured_network_password_goes_through_a_private_file() {
        let t = tempfile::tempdir().expect("temp dir");
        let file = t
            .path()
            .join(format!("simurvan-wifi-{}-0", std::process::id()));
        let up = format!(
            "nmcli connection up uuid u-new passwd-file {}",
            file.display()
        );
        let h = host(
            Script::default()
                .expect(SAVED, "u-wired:802-3-ethernet:0\n")
                .expect(LIST, " :Saman-5G:82:WPA2\n")
                .expect(
                    "nmcli connection add type wifi con-name Saman-5G ssid Saman-5G wifi-sec.key-mgmt wpa-psk connection.autoconnect no",
                    "",
                )
                .expect(SAVED, "u-wired:802-3-ethernet:0\nu-new:802-11-wireless:0\n")
                .expect(&ssid_of("u-new"), "Saman-5G\n")
                .expect(&up, "")
                .expect(AUTOCONNECT_NEW, ""),
            t.path(),
        );
        assert!(connect(&h, "Saman-5G", Some("correct horse")).is_ok());
        assert!(h.runner.done());
        // The password never appears in any command line, and the file is gone.
        for (cmd, _) in h.runner.seen.borrow().iter() {
            assert!(!cmd.contains("correct horse"), "{cmd}");
        }
        assert!(!file.exists());
    }

    #[test]
    fn a_password_without_a_runtime_dir_is_refused_before_anything_runs() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut h = host(Script::default(), t.path());
        h.runtime_dir = None;
        let err = connect(&h, "Saman-5G", Some("correct horse"))
            .err()
            .map(|e| e.to_string());
        assert!(
            err.as_deref()
                .is_some_and(|e| e.contains("XDG_RUNTIME_DIR")),
            "{err:?}"
        );
        assert!(h.runner.seen.borrow().is_empty());
    }

    #[test]
    fn failed_first_connection_removes_the_new_profile() {
        let t = tempfile::tempdir().expect("temp dir");
        let file = t
            .path()
            .join(format!("simurvan-wifi-{}-0", std::process::id()));
        let up = format!(
            "nmcli connection up uuid u-net passwd-file {}",
            file.display()
        );
        let h = host(
            Script::default()
                .expect(SAVED, "")
                .expect(LIST, " :Net:50:WPA2\n")
                .expect("nmcli connection add type wifi con-name Net ssid Net wifi-sec.key-mgmt wpa-psk connection.autoconnect no", "")
                .expect(SAVED, "u-net:802-11-wireless:0\n")
                .expect(&ssid_of("u-net"), "Net\n")
                .expect_fail(&up, "Secrets were required, but not provided")
                .expect("nmcli connection delete uuid u-net", ""),
            t.path(),
        );
        assert!(connect(&h, "Net", Some("wrongpass")).is_err());
        assert!(h.runner.done());
        assert!(!file.exists());
    }

    #[test]
    fn known_network_is_brought_up_as_saved() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            Script::default()
                .expect(SAVED, "u-home:802-11-wireless:1700000000\n")
                .expect(&ssid_of("u-home"), "Home\n")
                .expect(LIST, " :Home:70:WPA2\n")
                .expect("nmcli connection up uuid u-home", ""),
            t.path(),
        );
        assert!(connect(&h, "Home", None).is_ok());
        assert!(h.runner.done());
    }

    /// A profile's name is not its SSID (`NetworkManager` names a second one
    /// "<SSID> 1", people rename them). A saved network whose profile is
    /// called "Home" but joins `TP-Link_1234` was listed as unknown, asked
    /// for its password again (and got a duplicate profile), and could not
    /// be disconnected or forgotten.
    #[test]
    fn a_saved_network_is_matched_by_its_ssid_and_used_by_its_uuid() {
        let t = tempfile::tempdir().expect("temp dir");
        let saved = "u-home:802-11-wireless:1700000000\nu-wired:802-3-ethernet:0\n";
        let h = host(
            Script::default()
                .expect(SAVED, saved)
                .expect(&ssid_of("u-home"), "TP-Link_1234\n")
                .expect(LIST, " :TP-Link_1234:70:WPA2\n"),
            t.path(),
        );
        let nets = list(&h, false).expect("list");
        assert!(nets[0].known, "{nets:?}");
        assert!(h.runner.done());

        let h = host(
            Script::default()
                .expect(SAVED, saved)
                .expect(&ssid_of("u-home"), "TP-Link_1234\n")
                .expect(LIST, " :TP-Link_1234:70:WPA2\n")
                .expect("nmcli connection up uuid u-home", ""),
            t.path(),
        );
        assert!(connect(&h, "TP-Link_1234", None).is_ok());
        assert!(h.runner.done());

        let h = host(
            Script::default()
                .expect(ACTIVE, "u-home:802-11-wireless\nu-wired:802-3-ethernet\n")
                .expect("nmcli connection down uuid u-home", ""),
            t.path(),
        );
        assert!(disconnect(&h).is_ok());
        assert!(h.runner.done());

        let h = host(
            Script::default()
                .expect(SAVED, saved)
                .expect(&ssid_of("u-home"), "TP-Link_1234\n")
                .expect("nmcli connection delete uuid u-home", ""),
            t.path(),
        );
        assert!(forget(&h, "TP-Link_1234").is_ok());
        assert!(h.runner.done());
    }

    /// A network kept on 5 GHz where only its 2.4 GHz radio is heard: the
    /// join the person asked for clears the pin and joins (ADR 0331). A
    /// network with no pin, or one that fails on any band, keeps its pin and
    /// says the first error.
    #[test]
    fn a_pinned_network_out_of_its_band_is_joined_on_any_band() {
        let t = tempfile::tempdir().expect("temp dir");
        let saved = "u-home:802-11-wireless:1700000000\n";
        let base = || {
            Script::default()
                .expect(SAVED, saved)
                .expect(&ssid_of("u-home"), "Home\n")
                .expect(LIST, " :Home:40:WPA2\n")
                .expect_fail(
                    "nmcli connection up uuid u-home",
                    "No suitable device found",
                )
        };
        let band = "nmcli -g 802-11-wireless.band connection show uuid u-home";
        let clear = "nmcli connection modify uuid u-home 802-11-wireless.band ";
        let h = host(
            base()
                .expect(band, "a\n")
                .expect(clear, "")
                .expect("nmcli connection up uuid u-home", ""),
            t.path(),
        );
        assert!(connect(&h, "Home", None).is_ok());
        assert!(h.runner.done());

        let h = host(
            base()
                .expect(band, "a\n")
                .expect(clear, "")
                .expect_fail("nmcli connection up uuid u-home", "Secrets were required")
                .expect(
                    "nmcli connection modify uuid u-home 802-11-wireless.band a",
                    "",
                ),
            t.path(),
        );
        let e = connect(&h, "Home", None).expect_err("still fails");
        assert!(e.to_string().contains("No suitable device"), "{e}");
        assert!(h.runner.done());

        let h = host(base().expect(band, "\n"), t.path());
        assert!(connect(&h, "Home", None).is_err());
        assert!(h.runner.done());
    }

    /// Two profiles for one network (the second named "Cafe 1"): the one
    /// used last is brought up, and forgetting the network removes both.
    #[test]
    fn of_two_profiles_for_one_network_the_last_used_is_brought_up() {
        let t = tempfile::tempdir().expect("temp dir");
        let saved = "u-old:802-11-wireless:1600000000\nu-new:802-11-wireless:1700000000\n";
        let h = host(
            Script::default()
                .expect(SAVED, saved)
                .expect(&ssid_of("u-old"), "Cafe\n")
                .expect(&ssid_of("u-new"), "Cafe\n")
                .expect(LIST, " :Cafe:70:WPA2\n")
                .expect("nmcli connection up uuid u-new", ""),
            t.path(),
        );
        assert!(connect(&h, "Cafe", None).is_ok());
        assert!(h.runner.done());
        let h = host(
            Script::default()
                .expect(SAVED, saved)
                .expect(&ssid_of("u-old"), "Cafe\n")
                .expect(&ssid_of("u-new"), "Cafe\n")
                .expect("nmcli connection delete uuid u-old", "")
                .expect("nmcli connection delete uuid u-new", ""),
            t.path(),
        );
        assert!(forget(&h, "Cafe").is_ok());
        assert!(h.runner.done());
    }

    #[test]
    fn disconnect_with_no_wifi_in_use_does_nothing() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            Script::default().expect(ACTIVE, "u-wired:802-3-ethernet\n"),
            t.path(),
        );
        assert!(disconnect(&h).is_ok());
        assert!(h.runner.done());
    }

    /// A network that is not in the scan (a hidden one) was taken for
    /// WPA-PSK and saved without `802-11-wireless.hidden`, so it never
    /// associated: `NetworkManager` only probes for hidden SSIDs. The new
    /// profile was also saved joining by itself before it had its password,
    /// so `NetworkManager` could start its own attempt and ask the session
    /// for the password while this one ran. Audit RC-13.
    #[test]
    fn a_hidden_network_with_a_password_is_saved_hidden_and_joins_by_itself_after() {
        let t = tempfile::tempdir().expect("temp dir");
        let file = t
            .path()
            .join(format!("simurvan-wifi-{}-0", std::process::id()));
        let up = format!(
            "nmcli connection up uuid u-new passwd-file {}",
            file.display()
        );
        let h = host(
            Script::default()
                .expect(SAVED, "")
                .expect(LIST, " :Cafe:70:WPA2\n")
                .expect(
                    "nmcli connection add type wifi con-name Attic ssid Attic wifi-sec.key-mgmt wpa-psk connection.autoconnect no 802-11-wireless.hidden yes",
                    "",
                )
                .expect(SAVED, "u-new:802-11-wireless:0\n")
                .expect(&ssid_of("u-new"), "Attic\n")
                .expect(&up, "")
                .expect(AUTOCONNECT_NEW, ""),
            t.path(),
        );
        let got = connect(&h, "Attic", Some("correct horse"));
        assert!(got.is_ok(), "{got:?}");
        assert!(h.runner.done());
        assert!(!file.exists());
    }

    /// With no password, a hidden network was still taken for WPA-PSK and
    /// refused ("needs a password"): an open hidden network could not be
    /// joined at all. It is now saved hidden and open, and brought up.
    /// An empty password (the panel's empty field) is no password.
    /// Audits RC-13, UI-11.
    #[test]
    fn a_hidden_network_without_a_password_is_joined_as_open() {
        for password in [None, Some("")] {
            let t = tempfile::tempdir().expect("temp dir");
            let h = host(
                Script::default()
                    .expect(SAVED, "")
                    .expect(LIST, "")
                    .expect(
                        "nmcli connection add type wifi con-name Attic ssid Attic connection.autoconnect no 802-11-wireless.hidden yes",
                        "",
                    )
                    .expect(SAVED, "u-new:802-11-wireless:0\n")
                    .expect(&ssid_of("u-new"), "Attic\n")
                    .expect("nmcli connection up uuid u-new", "")
                    .expect(AUTOCONNECT_NEW, ""),
                t.path(),
            );
            let got = connect(&h, "Attic", password);
            assert!(got.is_ok(), "{password:?}: {got:?}");
            assert!(h.runner.done(), "{password:?}");
        }
    }

    /// A hidden network that cannot be joined leaves no profile behind,
    /// as a wrong password on a visible one does.
    #[test]
    fn a_hidden_network_that_cannot_be_joined_leaves_nothing() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            Script::default()
                .expect(SAVED, "")
                .expect(LIST, "")
                .expect(
                    "nmcli connection add type wifi con-name Attic ssid Attic connection.autoconnect no 802-11-wireless.hidden yes",
                    "",
                )
                .expect(SAVED, "u-new:802-11-wireless:0\n")
                .expect(&ssid_of("u-new"), "Attic\n")
                .expect_fail("nmcli connection up uuid u-new", "No network with SSID 'Attic' found")
                .expect("nmcli connection delete uuid u-new", ""),
            t.path(),
        );
        assert!(connect(&h, "Attic", None).is_err());
        assert!(h.runner.done());
    }

    /// Audit RX-CL-10: when the lookup after `connection add` missed the
    /// new profile, the call failed and left it saved. nmcli names it in
    /// its answer, so a failed first connection still removes it.
    #[test]
    fn a_profile_the_lookup_misses_is_still_removed() {
        let t = tempfile::tempdir().expect("temp dir");
        let id = "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0";
        let h = host(
            Script::default()
                .expect(SAVED, "")
                .expect(LIST, "")
                .expect(
                    "nmcli connection add type wifi con-name Attic ssid Attic connection.autoconnect no 802-11-wireless.hidden yes",
                    &format!("Connection 'Attic (2)' ({id}) successfully added.\n"),
                )
                .expect_fail(
                    &format!("nmcli connection up uuid {id}"),
                    "No network with SSID 'Attic' found",
                )
                .expect(&format!("nmcli connection delete uuid {id}"), ""),
            t.path(),
        );
        assert!(connect(&h, "Attic", None).is_err());
        assert!(h.runner.done(), "the new profile was left behind");
    }

    #[test]
    fn nmclis_answer_names_the_new_profile() {
        let id = "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0";
        assert_eq!(
            added_uuid(&format!("Connection 'a (b)' ({id}) successfully added.\n")).as_deref(),
            Some(id)
        );
        assert_eq!(added_uuid(""), None);
        assert_eq!(
            added_uuid("Connection 'x' (not-a-uuid) successfully added."),
            None
        );
    }

    #[test]
    fn open_network_needs_no_password() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            Script::default()
                .expect(SAVED, "")
                .expect(LIST, " :Cafe:70:--\n")
                .expect("nmcli device wifi connect Cafe", ""),
            t.path(),
        );
        assert!(connect(&h, "Cafe", None).is_ok());
    }

    #[test]
    fn bad_input_is_refused_before_running_anything() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(Script::default(), t.path());
        assert!(connect(&h, "", None).is_err());
        assert!(connect(&h, "bad\nname", None).is_err());
        assert!(connect(&h, &"x".repeat(33), None).is_err());
        assert!(h.runner.seen.borrow().is_empty());
    }

    #[test]
    fn short_password_is_refused() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            Script::default()
                .expect(SAVED, "")
                .expect(LIST, " :Net:50:WPA2\n"),
            t.path(),
        );
        assert!(matches!(
            connect(&h, "Net", Some("short")),
            Err(Error::Invalid(_))
        ));
    }

    #[test]
    fn enterprise_is_unsupported_not_attempted() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            Script::default()
                .expect(SAVED, "")
                .expect(LIST, " :Corp:50:WPA2 802.1X\n"),
            t.path(),
        );
        // Without a user name: said, and nothing is tried (ADR 0187: the
        // panel asks for one; it no longer sends anyone to another tool).
        let e = connect(&h, "Corp", Some("whatever1"));
        assert!(
            matches!(&e, Err(Error::Invalid(m)) if m.contains("user name") && !m.contains("nmtui")),
            "{e:?}"
        );
        assert!(h.runner.done());
    }

    const ENTERPRISE_ADD: &str = "nmcli connection add type wifi con-name Corp ssid Corp wifi-sec.key-mgmt wpa-eap 802-1x.eap peap 802-1x.phase2-auth mschapv2 802-1x.identity saman";

    /// An enterprise network is joined from the panel: a WPA-EAP profile
    /// with the method and the user name, the password through a private
    /// file as `802-1x.password`, never on a command line.
    #[test]
    fn enterprise_is_joined_with_a_user_name_and_a_private_password() {
        for (domain, tail) in [
            (None, " 802-1x.system-ca-certs no connection.autoconnect no"),
            (
                Some("corp.example"),
                " 802-1x.system-ca-certs yes 802-1x.domain-suffix-match corp.example connection.autoconnect no",
            ),
        ] {
            let t = tempfile::tempdir().expect("temp dir");
            let file = t
                .path()
                .join(format!("simurvan-wifi-{}-0", std::process::id()));
            let up = format!(
                "nmcli connection up uuid u-new passwd-file {}",
                file.display()
            );
            let h = host(
                Script::default()
                    .expect(SAVED, "")
                    .expect(LIST, " :Corp:50:WPA2 802.1X\n")
                    .expect(&format!("{ENTERPRISE_ADD}{tail}"), "")
                    .expect(SAVED, "u-new:802-11-wireless:0\n")
                    .expect(&ssid_of("u-new"), "Corp\n")
                    .expect(&up, "")
                    .expect(AUTOCONNECT_NEW, ""),
                t.path(),
            );
            let sign_in = Enterprise {
                identity: "saman",
                password: "s3cret pass",
                eap: Eap::Peap,
                domain,
            };
            assert!(connect_enterprise(&h, "Corp", sign_in).is_ok());
            assert!(h.runner.done());
            for (cmd, _) in h.runner.seen.borrow().iter() {
                assert!(!cmd.contains("s3cret"), "{cmd}");
            }
            assert!(!file.exists());
        }
    }

    #[test]
    fn saved_enterprise_profile_with_unverified_policy_never_receives_password() {
        for policy in [
            "ttls\nno\n\n\n\nnone\n",
            "ttls\nno\ncorp.example\n\n\nnone\n",
            "ttls\nyes\nexample\n\n\nnone\n",
            "ttls\nyes\ncorp.example;other.example\n\n\nnone\n",
            "ttls\nyes\ncorp.example\n/etc/custom.pem\n\nnone\n",
            "ttls\nyes\ncorp.example\n\n/etc/custom-ca\nnone\n",
            "ttls\nyes\ncorp.example\n\n\ntls-disable-time-checks\n",
            "ttls, pwd\nyes\ncorp.example\n\n\nnone\n",
            "",
        ] {
            let t = tempfile::tempdir().expect("temp dir");
            let h = host(
                Script::default()
                    .expect(SAVED, "u-corp:802-11-wireless:0\n")
                    .expect(&ssid_of("u-corp"), "Corp\n")
                    .expect(
                        &format!("nmcli -g {ENTERPRISE_SERVER_POLICY} connection show uuid u-corp"),
                        policy,
                    ),
                t.path(),
            );
            let sign_in = Enterprise {
                identity: "saman",
                password: "s3cret",
                eap: Eap::Ttls,
                domain: Some("corp.example"),
            };
            assert!(
                matches!(
                    connect_enterprise(&h, "Corp", sign_in),
                    Err(Error::Invalid(_))
                ),
                "{policy:?}"
            );
            assert!(h.runner.done());
            assert_eq!(h.runner.seen.borrow().len(), 3);
        }
    }

    #[test]
    fn saved_enterprise_profile_can_reconnect_without_changing_its_settings() {
        for domain in [Some(" Corp.Example "), None] {
            let t = tempfile::tempdir().expect("temp dir");
            let file = t
                .path()
                .join(format!("simurvan-wifi-{}-0", std::process::id()));
            let mut script = Script::default()
                .expect(SAVED, "u-corp:802-11-wireless:0\n")
                .expect(&ssid_of("u-corp"), "Corp\n");
            if domain.is_some() {
                script = script.expect(
                    &format!("nmcli -g {ENTERPRISE_SERVER_POLICY} connection show uuid u-corp"),
                    "peap\nyes\ncorp.example\n\n\nnone\n",
                );
            }
            let h = host(
                script.expect(
                    &format!(
                        "nmcli connection up uuid u-corp passwd-file {}",
                        file.display()
                    ),
                    "",
                ),
                t.path(),
            );
            let sign_in = Enterprise {
                identity: "saman",
                password: "s3cret",
                eap: Eap::Peap,
                domain,
            };
            let result = connect_enterprise(&h, "Corp", sign_in);
            assert!(result.is_ok(), "{result:?}");
            assert!(h.runner.done());
            assert!(!file.exists());
        }
    }

    #[test]
    fn enterprise_sign_in_is_checked_before_anything_runs() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(Script::default(), t.path());
        let base = Enterprise {
            identity: "saman",
            password: "pw",
            eap: Eap::Ttls,
            domain: None,
        };
        for bad in [
            Enterprise {
                identity: " ",
                ..base
            },
            Enterprise {
                password: "",
                ..base
            },
            Enterprise {
                domain: Some("corp example"),
                ..base
            },
            Enterprise {
                domain: Some("a..b"),
                ..base
            },
        ] {
            assert!(matches!(
                connect_enterprise(&h, "Corp", bad),
                Err(Error::Invalid(_))
            ));
        }
        assert!(h.runner.done());
    }

    #[test]
    fn a_password_network_is_not_joined_as_enterprise() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            Script::default()
                .expect(SAVED, "")
                .expect(LIST, " :Home:50:WPA2\n"),
            t.path(),
        );
        let sign_in = Enterprise {
            identity: "saman",
            password: "pw",
            eap: Eap::Peap,
            domain: None,
        };
        assert!(matches!(
            connect_enterprise(&h, "Home", sign_in),
            Err(Error::Invalid(_))
        ));
        assert!(h.runner.done());
    }

    #[test]
    fn security_words_from_nmcli() {
        assert_eq!(security_of(""), Security::Open);
        assert_eq!(security_of("--"), Security::Open);
        assert_eq!(security_of("OWE"), Security::Open);
        assert_eq!(security_of("OWE-TM"), Security::Open);
        assert_eq!(security_of("WEP"), Security::Wep);
        assert_eq!(security_of("WPA1 WPA2"), Security::Psk);
        assert_eq!(security_of("WPA2 WPA3"), Security::Psk);
        assert_eq!(security_of("WPA3"), Security::Sae);
        assert_eq!(security_of("WPA2 802.1X"), Security::Enterprise);
        assert_eq!(security_of("WPA-EAP-SUITE-B-192"), Security::Enterprise);
    }

    #[test]
    fn password_rules() {
        assert!(check_password(Security::Psk, "1234567").is_err());
        assert!(check_password(Security::Psk, "12345678").is_ok());
        assert!(check_password(Security::Psk, &"a".repeat(63)).is_ok());
        assert!(check_password(Security::Psk, &"g".repeat(64)).is_err());
        assert!(check_password(Security::Psk, &"aF09".repeat(16)).is_ok());
        assert!(check_password(Security::Sae, &"x".repeat(100)).is_ok());
        assert!(check_password(Security::Sae, "short").is_err());
    }
}
