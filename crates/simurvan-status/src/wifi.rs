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

/// Saved Wi-Fi profile names, from `nmcli -t -f NAME,TYPE connection show`.
pub fn parse_known(text: &str) -> Vec<String> {
    text.lines()
        .filter_map(|l| {
            let f = split_terse(l);
            match f.as_slice() {
                [name, kind] if kind == "802-11-wireless" => Some(name.clone()),
                _ => None,
            }
        })
        .collect()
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

fn known<R: Runner>(host: &Host<R>) -> Result<Vec<String>, Error> {
    let out = host.run("nmcli", &["-t", "-f", "NAME,TYPE", "connection", "show"])?;
    Ok(parse_known(&out))
}

/// Networks in range. `rescan` asks the card for a fresh scan (slower).
///
/// # Errors
///
/// Fails when `nmcli` fails.
pub fn list<R: Runner>(host: &Host<R>, rescan: bool) -> Result<Vec<Network>, Error> {
    let known = known(host)?;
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
/// nothing behind.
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
    let nets = list(host, false)?;
    let net = nets.iter().find(|n| n.ssid == ssid);

    if net.is_some_and(|n| n.known) || (net.is_none() && known(host)?.iter().any(|k| k == ssid)) {
        if let Some(pw) = password {
            return up_with_secret(host, ssid, pw);
        }
        return host
            .runner
            .run(
                "nmcli",
                &["connection", "up", "id", ssid],
                None,
                SLOW_TIMEOUT,
            )
            .map(drop);
    }

    let security = net.map_or(Security::Psk, |n| n.security);
    match security {
        Security::Open => host
            .runner
            .run(
                "nmcli",
                &["device", "wifi", "connect", ssid],
                None,
                SLOW_TIMEOUT,
            )
            .map(drop),
        Security::Enterprise => Err(Error::Unsupported(format!(
            "{ssid} uses enterprise (802.1X) sign-in; set it up with `nmtui`"
        ))),
        Security::Wep => Err(Error::Unsupported(format!(
            "{ssid} uses WEP, which is broken and not supported"
        ))),
        Security::Psk | Security::Sae => {
            let pw = password
                .filter(|p| !p.is_empty())
                .ok_or_else(|| Error::Invalid(format!("{ssid} needs a password")))?;
            check_password(security, pw)?;
            let key_mgmt = if security == Security::Sae {
                "sae"
            } else {
                "wpa-psk"
            };
            host.run(
                "nmcli",
                &[
                    "connection",
                    "add",
                    "type",
                    "wifi",
                    "con-name",
                    ssid,
                    "ssid",
                    ssid,
                    "wifi-sec.key-mgmt",
                    key_mgmt,
                ],
            )?;
            match up_with_secret(host, ssid, pw) {
                Ok(()) => Ok(()),
                Err(e) => {
                    // Leave nothing half-made behind. If this fails too,
                    // report the original error, which is the useful one.
                    let _ = host.run("nmcli", &["connection", "delete", "id", ssid]);
                    Err(e)
                }
            }
        }
    }
}

fn up_with_secret<R: Runner>(host: &Host<R>, ssid: &str, password: &str) -> Result<(), Error> {
    if password.contains('\n') {
        return Err(Error::Invalid(
            "a Wi-Fi password cannot contain a newline".into(),
        ));
    }
    let file = SecretFile::create(
        host.runtime_dir()?,
        &format!("802-11-wireless-security.psk:{password}\n"),
    )?;
    let path = file.0.to_string_lossy().into_owned();
    host.runner
        .run(
            "nmcli",
            &["connection", "up", "id", ssid, "passwd-file", &path],
            None,
            SLOW_TIMEOUT,
        )
        .map(drop)
}

/// # Errors
///
/// Fails when `nmcli` fails.
pub fn disconnect<R: Runner>(host: &Host<R>) -> Result<(), Error> {
    match status(host)?.ssid {
        Some(ssid) => host
            .run("nmcli", &["connection", "down", "id", &ssid])
            .map(drop),
        None => Ok(()),
    }
}

/// Remove a saved network.
///
/// # Errors
///
/// Fails when the name is invalid or `nmcli` fails.
pub fn forget<R: Runner>(host: &Host<R>, ssid: &str) -> Result<(), Error> {
    check_ssid(ssid)?;
    host.run("nmcli", &["connection", "delete", "id", ssid])
        .map(drop)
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
    const KNOWN: &str = "nmcli -t -f NAME,TYPE connection show";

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
            "nmcli connection up id Saman-5G passwd-file {}",
            file.display()
        );
        let h = host(
            Script::default()
                .expect(KNOWN, "Wired:802-3-ethernet\n")
                .expect(LIST, " :Saman-5G:82:WPA2\n")
                .expect(
                    "nmcli connection add type wifi con-name Saman-5G ssid Saman-5G wifi-sec.key-mgmt wpa-psk",
                    "",
                )
                .expect(&up, ""),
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
        let up = format!("nmcli connection up id Net passwd-file {}", file.display());
        let h = host(
            Script::default()
                .expect(KNOWN, "")
                .expect(LIST, " :Net:50:WPA2\n")
                .expect("nmcli connection add type wifi con-name Net ssid Net wifi-sec.key-mgmt wpa-psk", "")
                .expect_fail(&up, "Secrets were required, but not provided")
                .expect("nmcli connection delete id Net", ""),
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
                .expect(KNOWN, "Home:802-11-wireless\n")
                .expect(LIST, " :Home:70:WPA2\n")
                .expect("nmcli connection up id Home", ""),
            t.path(),
        );
        assert!(connect(&h, "Home", None).is_ok());
        assert!(h.runner.done());
    }

    #[test]
    fn open_network_needs_no_password() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(
            Script::default()
                .expect(KNOWN, "")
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
                .expect(KNOWN, "")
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
                .expect(KNOWN, "")
                .expect(LIST, " :Corp:50:WPA2 802.1X\n"),
            t.path(),
        );
        assert!(matches!(
            connect(&h, "Corp", Some("whatever1")),
            Err(Error::Unsupported(_))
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
