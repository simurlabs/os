//! Joining a Wi-Fi network from the installer (installer comparison, gap
//! 10), through the live system's iwd over D-Bus (`busctl --json`): no
//! screen scraping of `iwctl`, and the passphrase never on a command line.
//! It goes into iwd's own profile (`/var/lib/iwd/<name>.psk`, 0600), which
//! the install then hands to the new system's `NetworkManager`
//! (`steps::wifi_profiles`).

use simurvan_system::{Exec, Machine};

const IWD: &str = "net.connman.iwd";
/// Where iwd keeps the networks it knows.
pub const IWD_DIR: &str = "/var/lib/iwd";

/// A network the Wi-Fi device sees.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Net {
    /// iwd's D-Bus object for it.
    pub path: String,
    pub name: String,
    /// `psk`, `open`, `8021x` or `wep`.
    pub kind: String,
    /// Signal in dBm.
    pub dbm: i32,
    pub connected: bool,
    /// iwd has a profile for it already.
    pub known: bool,
}

impl Net {
    /// Bars out of four, as people read Wi-Fi.
    pub fn bars(&self) -> usize {
        match self.dbm {
            d if d >= -55 => 4,
            d if d >= -67 => 3,
            d if d >= -78 => 2,
            _ => 1,
        }
    }
}

fn call<E: Exec>(
    m: &Machine<E>,
    path: &str,
    iface: &str,
    method: &str,
) -> Result<serde_json::Value, String> {
    let out = m
        .exec
        .output(
            "busctl",
            &[
                "--system",
                "--json=short",
                "--timeout=40",
                "call",
                IWD,
                path,
                iface,
                method,
            ],
        )
        .map_err(|e| e.to_string())?;
    if out.trim().is_empty() {
        return Ok(serde_json::Value::Null);
    }
    serde_json::from_str(&out).map_err(|e| format!("busctl: {e}"))
}

fn objects<E: Exec>(m: &Machine<E>) -> Option<serde_json::Map<String, serde_json::Value>> {
    let v = call(
        m,
        "/",
        "org.freedesktop.DBus.ObjectManager",
        "GetManagedObjects",
    )
    .ok()?;
    v.get("data")?.get(0)?.as_object().cloned()
}

fn prop<'a>(o: &'a serde_json::Value, iface: &str, name: &str) -> Option<&'a serde_json::Value> {
    o.get(iface)?.get(name)?.get("data")
}

/// The Wi-Fi device in station mode iwd manages, if there is one.
pub fn station<E: Exec>(m: &Machine<E>) -> Option<String> {
    let objs = objects(m)?;
    let mut paths: Vec<&String> = objs
        .iter()
        .filter(|(_, o)| o.get(format!("{IWD}.Station")).is_some())
        .map(|(p, _)| p)
        .collect();
    paths.sort();
    paths.first().map(|p| (*p).clone())
}

/// Ask the device for a fresh scan; a scan already running is fine.
pub fn scan<E: Exec>(m: &Machine<E>, station: &str) {
    let _ = call(m, station, &format!("{IWD}.Station"), "Scan");
}

/// What `station` sees, strongest first.
pub fn networks<E: Exec>(m: &Machine<E>, station: &str) -> Vec<Net> {
    let Some(objs) = objects(m) else {
        return Vec::new();
    };
    let Ok(ordered) = call(m, station, &format!("{IWD}.Station"), "GetOrderedNetworks") else {
        return Vec::new();
    };
    let Some(list) = ordered
        .get("data")
        .and_then(|d| d.get(0))
        .and_then(|l| l.as_array())
    else {
        return Vec::new();
    };
    let net = format!("{IWD}.Network");
    list.iter()
        .filter_map(|e| {
            let path = e.get(0)?.as_str()?.to_owned();
            let signal = e.get(1)?.as_i64()?;
            let o = objs.get(&path)?;
            Some(Net {
                name: prop(o, &net, "Name")?.as_str()?.to_owned(),
                kind: prop(o, &net, "Type")?.as_str()?.to_owned(),
                connected: prop(o, &net, "Connected").and_then(serde_json::Value::as_bool)
                    == Some(true),
                known: prop(o, &net, "KnownNetwork").is_some(),
                dbm: i32::try_from(signal / 100).unwrap_or(-100),
                path,
            })
        })
        .collect()
}

/// The file name iwd keeps a network's profile under: the name itself when
/// it is plain, else `=` and its bytes in hex.
pub fn profile_name(name: &str, kind: &str) -> String {
    let plain = !name.is_empty()
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, ' ' | '_' | '-'));
    if plain {
        format!("{name}.{kind}")
    } else {
        let hex = name.bytes().fold(String::new(), |mut h, b| {
            use std::fmt::Write as _;
            let _ = write!(h, "{b:02x}");
            h
        });
        format!("={hex}.{kind}")
    }
}

/// Join `n`, with `passphrase` for a `psk` network (unused for open ones).
/// A new profile is removed again when joining fails.
///
/// # Errors
///
/// Says why it could not join.
pub fn connect<E: Exec>(m: &Machine<E>, n: &Net, passphrase: &str) -> Result<(), String> {
    let mut written = None;
    match n.kind.as_str() {
        "open" => {}
        "psk" if n.known && passphrase.is_empty() => {}
        "psk" => {
            let len = passphrase.chars().count();
            if !(8..=63).contains(&len) || passphrase.contains(['\n', '\r']) {
                return Err("a Wi-Fi passphrase is 8 to 63 characters".into());
            }
            let p = m.path(&format!("{IWD_DIR}/{}", profile_name(&n.name, "psk")));
            write_secret(
                &p,
                &format!("[Security]\nPassphrase={}\n", escape_value(passphrase)),
            )?;
            written = Some(p);
        }
        k => {
            return Err(format!(
                "{k} networks are not joined here (enterprise or WEP)"
            ));
        }
    }
    let r = call(m, &n.path, &format!("{IWD}.Network"), "Connect").map(drop);
    if r.is_err()
        && let Some(p) = written
    {
        let _ = std::fs::remove_file(p);
    }
    r.map_err(|e| {
        if e.contains("Failed") || e.contains("Aborted") || e.contains("InvalidKey") {
            "it did not accept that passphrase".to_owned()
        } else {
            e
        }
    })
}

/// A value as iwd's profiles (ell's settings) and `GKeyFile`, which
/// `NetworkManager`'s keyfiles are, both read it back unchanged (audit
/// IM-06, IL-05): a backslash, a line break and a tab escaped, and a
/// blank at either end written `\s`. Both readers unescape `\s`, `\n`, `\t`,
/// `\r` and `\\` anywhere; iwd refuses any other `\` sequence and both
/// drop blanks after the `=`, so a passphrase written raw could be read
/// back as another one, or not at all.
pub(crate) fn escape_value(v: &str) -> String {
    let first = v.find(|c| c != ' ').unwrap_or(v.len());
    let last = v.rfind(|c| c != ' ').map_or(0, |i| i + 1);
    let mut out = String::with_capacity(v.len());
    for (i, c) in v.char_indices() {
        match c {
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            ' ' if i < first || i >= last => out.push_str("\\s"),
            c => out.push(c),
        }
    }
    out
}

/// A value of iwd's profiles as iwd reads it: [`escape_value`] undone;
/// `None` for a `\` sequence iwd refuses.
pub(crate) fn unescape_value(v: &str) -> Option<String> {
    let mut out = String::with_capacity(v.len());
    let mut chars = v.chars();
    while let Some(c) = chars.next() {
        if c != '\\' {
            out.push(c);
            continue;
        }
        out.push(match chars.next()? {
            's' => ' ',
            'n' => '\n',
            't' => '\t',
            'r' => '\r',
            '\\' => '\\',
            _ => return None,
        });
    }
    Some(out)
}

fn write_secret(p: &std::path::Path, s: &str) -> Result<(), String> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    if let Some(d) = p.parent() {
        std::fs::create_dir_all(d).map_err(|e| e.to_string())?;
    }
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(p)
        .map_err(|e| e.to_string())?;
    f.write_all(s.as_bytes()).map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::fake::Script;

    const OBJECTS: &str = r#"{"type":"a{oa{sa{sv}}}","data":[{
      "/net/connman/iwd/0/4":{"net.connman.iwd.Station":{"State":{"type":"s","data":"disconnected"}},"net.connman.iwd.Device":{"Name":{"type":"s","data":"wlan0"}}},
      "/net/connman/iwd/0/4/486f6d65_psk":{"net.connman.iwd.Network":{"Name":{"type":"s","data":"Home"},"Type":{"type":"s","data":"psk"},"Connected":{"type":"b","data":false}}},
      "/net/connman/iwd/0/4/43616665_open":{"net.connman.iwd.Network":{"Name":{"type":"s","data":"Cafe"},"Type":{"type":"s","data":"open"},"Connected":{"type":"b","data":false},"KnownNetwork":{"type":"o","data":"/net/connman/iwd/43616665_open"}}}
    }]}"#;
    const ORDERED: &str = r#"{"type":"a(on)","data":[[["/net/connman/iwd/0/4/486f6d65_psk",-5200],["/net/connman/iwd/0/4/43616665_open",-8100]]]}"#;

    fn machine(t: &std::path::Path, s: Script) -> Machine<Script> {
        Machine {
            root: t.to_owned(),
            exec: s,
        }
    }

    #[test]
    fn finds_the_station_and_its_networks_strongest_first() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = machine(
            t.path(),
            Script::default()
                .ok("busctl --system --json=short --timeout=40 call net.connman.iwd / org.freedesktop.DBus.ObjectManager GetManagedObjects", OBJECTS)
                .ok("busctl --system --json=short --timeout=40 call net.connman.iwd / org.freedesktop.DBus.ObjectManager GetManagedObjects", OBJECTS)
                .ok("busctl --system --json=short --timeout=40 call net.connman.iwd /net/connman/iwd/0/4 net.connman.iwd.Station GetOrderedNetworks", ORDERED),
        );
        assert_eq!(station(&m).as_deref(), Some("/net/connman/iwd/0/4"));
        let n = networks(&m, "/net/connman/iwd/0/4");
        assert_eq!(n.len(), 2);
        assert_eq!(
            (
                n[0].name.as_str(),
                n[0].kind.as_str(),
                n[0].dbm,
                n[0].bars()
            ),
            ("Home", "psk", -52, 4)
        );
        assert!(n[1].known && !n[0].known);
        assert_eq!(n[1].bars(), 1);
    }

    #[test]
    fn a_passphrase_goes_into_iwds_profile_never_a_command_line() {
        let t = tempfile::tempdir().expect("temp dir");
        let net = Net {
            path: "/net/connman/iwd/0/4/486f6d65_psk".into(),
            name: "Home".into(),
            kind: "psk".into(),
            dbm: -50,
            connected: false,
            known: false,
        };
        let m = machine(t.path(), Script::default().ok("busctl", ""));
        assert!(connect(&m, &net, "correct horse").is_ok());
        let prof = t.path().join("var/lib/iwd/Home.psk");
        assert_eq!(
            std::fs::read_to_string(&prof).unwrap_or_default(),
            "[Security]\nPassphrase=correct horse\n"
        );
        assert!(!m.exec.seen().iter().any(|c| c.contains("correct horse")));
        // Refused: the new profile goes again.
        let m = machine(
            t.path(),
            Script::default().fail("busctl", "Call failed: net.connman.iwd.Failed"),
        );
        let _ = std::fs::remove_file(&prof);
        assert!(connect(&m, &net, "wrong pass").is_err_and(|e| e.contains("did not accept")));
        assert!(!prof.exists());
        assert!(connect(&m, &net, "short").is_err_and(|e| e.contains("8 to 63")));
    }

    /// Audit IM-06: iwd reads `Passphrase=` unescaping `\\` and `\s`
    /// and refusing any other backslash sequence, and drops leading blanks
    /// (ell's `l_settings_get_string`); the profile says the passphrase as
    /// typed, in iwd's own escaping.
    #[test]
    fn a_passphrase_is_written_in_iwds_escaping() {
        let t = tempfile::tempdir().expect("temp dir");
        let net = |name: &str| Net {
            path: "/net/connman/iwd/0/4/486f6d65_psk".into(),
            name: name.into(),
            kind: "psk".into(),
            dbm: -50,
            connected: false,
            known: false,
        };
        let m = machine(
            t.path(),
            Script::default().ok("busctl", "").ok("busctl", ""),
        );
        assert!(connect(&m, &net("Home"), "ab\\cdefgh").is_ok());
        assert_eq!(
            std::fs::read_to_string(t.path().join("var/lib/iwd/Home.psk")).unwrap_or_default(),
            "[Security]\nPassphrase=ab\\\\cdefgh\n"
        );
        assert!(connect(&m, &net("Cafe"), " lead mid end ").is_ok());
        assert_eq!(
            std::fs::read_to_string(t.path().join("var/lib/iwd/Cafe.psk")).unwrap_or_default(),
            "[Security]\nPassphrase=\\slead mid end\\s\n"
        );
    }

    #[test]
    fn escaped_values_read_back_as_written() {
        for v in [
            "plain",
            "ab\\cdefgh",
            " lead",
            "trail ",
            "  both  ",
            "mid dle",
            "tab\there",
            "\\s",
            "",
            "   ",
        ] {
            let e = escape_value(v);
            assert_eq!(unescape_value(&e).as_deref(), Some(v), "{v:?} as {e:?}");
            assert!(!e.starts_with(' ') && !e.ends_with(' '), "{e:?}");
        }
        assert_eq!(unescape_value("bad\\q"), None);
        assert_eq!(unescape_value("end\\"), None);
    }

    #[test]
    fn profile_names_like_iwds() {
        assert_eq!(profile_name("Home Net", "psk"), "Home Net.psk");
        assert_eq!(profile_name("Café", "psk"), "=436166c3a9.psk");
        assert_eq!(profile_name("a/b", "open"), "=612f62.open");
    }
}
