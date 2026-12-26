//! Sign-in pages (ADR 0331): where the network in use sends a plain web
//! request when it asks for a sign-in first (a hotel's, an airport's, a
//! café's page).
//!
//! `NetworkManager` already asks one fixed address every few minutes
//! whether the internet answers (its connectivity check) and says
//! "portal" when someone else answers. The shell reads that word live;
//! this reads, once, what the shell needs to show and open the page:
//! `NetworkManager`'s own check address (its `ConnectivityCheckUri`, never
//! one of ours), where a plain request to it lands after the network's
//! redirects, and the connection in use, by which the shell says it once
//! per join. Through `busctl`, `curl` and `nmcli` with `LC_ALL=C`.

use crate::wifi::split_terse;
use crate::{Error, Host, Runner};
use serde::Serialize;
use std::time::Duration;

/// How long the request to the check address may take, redirects and all.
const LAND_TIMEOUT: Duration = Duration::from_secs(10);

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Portal {
    /// The connection in use (Wi-Fi first, else any), "" when none.
    pub uuid: String,
    /// `NetworkManager`'s check address: the sheet loads it and follows
    /// where the network sends it.
    pub check_uri: String,
    /// Where a plain request to it landed; the check address itself when
    /// the network answered there (a page served in its place) or the
    /// request failed.
    pub landed: String,
    /// Whether the landed page is https.
    pub secure: bool,
}

/// The string in `busctl get-property`'s answer (`s "http://…"`), unquoted.
#[must_use]
pub fn busctl_string(out: &str) -> Option<String> {
    let v = out.trim().strip_prefix("s ")?.trim();
    let v = v.strip_prefix('"')?.strip_suffix('"')?;
    (!v.is_empty()).then(|| v.replace("\\\"", "\"").replace("\\\\", "\\"))
}

/// Only an http or https address is a page to show.
fn web_address(s: &str) -> Option<&str> {
    let s = s.trim();
    (s.starts_with("http://") || s.starts_with("https://")).then_some(s)
}

/// `NetworkManager`'s check address, as it holds it now.
///
/// # Errors
///
/// Fails when `busctl` fails or the check has no address (it is then off).
pub fn check_uri<R: Runner>(host: &Host<R>) -> Result<String, Error> {
    let out = host.run(
        "busctl",
        &[
            "--system",
            "get-property",
            "org.freedesktop.NetworkManager",
            "/org/freedesktop/NetworkManager",
            "org.freedesktop.NetworkManager",
            "ConnectivityCheckUri",
        ],
    )?;
    busctl_string(&out)
        .filter(|u| web_address(u).is_some())
        .ok_or_else(|| Error::Invalid("NetworkManager's connectivity check has no address".into()))
}

/// The connection in use: the connected Wi-Fi device's, else the first
/// connected device's; "" when none.
fn active_uuid<R: Runner>(host: &Host<R>) -> Result<String, Error> {
    let out = host.run(
        "nmcli",
        &["-t", "-f", "DEVICE,TYPE,STATE", "device", "status"],
    )?;
    let devices: Vec<Vec<String>> = out
        .lines()
        .map(split_terse)
        .filter(|f| f.len() >= 3 && f[2] == "connected" && f[1] != "loopback")
        .collect();
    let Some(device) = devices
        .iter()
        .find(|f| f[1] == "wifi")
        .or_else(|| devices.first())
        .map(|f| f[0].clone())
    else {
        return Ok(String::new());
    };
    let show = host.run(
        "nmcli",
        &["-g", "GENERAL.CON-UUID", "device", "show", &device],
    )?;
    Ok(show.lines().next().unwrap_or("").trim().to_owned())
}

/// Where a plain request to `uri` lands, redirects followed (five at
/// most); `uri` itself when the request fails.
fn landed<R: Runner>(host: &Host<R>, uri: &str) -> String {
    let args = [
        "-sS",
        "-o",
        "/dev/null",
        "-L",
        "--max-redirs",
        "5",
        "--max-time",
        "8",
        "--proto",
        "=http,https",
        "-w",
        "%{url_effective}",
        uri,
    ];
    host.runner
        .run("curl", &args, None, LAND_TIMEOUT)
        .ok()
        .as_deref()
        .and_then(web_address)
        .map_or_else(|| uri.to_owned(), str::to_owned)
}

/// What the shell needs to show and open the network's sign-in page.
///
/// # Errors
///
/// Fails when the check has no address, or `busctl` or `nmcli` fails.
pub fn portal<R: Runner>(host: &Host<R>) -> Result<Portal, Error> {
    let check_uri = check_uri(host)?;
    let uuid = active_uuid(host)?;
    let landed = landed(host, &check_uri);
    Ok(Portal {
        uuid,
        secure: landed.starts_with("https://"),
        check_uri,
        landed,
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

    const BUSCTL: &str = "busctl --system get-property org.freedesktop.NetworkManager /org/freedesktop/NetworkManager org.freedesktop.NetworkManager ConnectivityCheckUri";
    const STATUS: &str = "nmcli -t -f DEVICE,TYPE,STATE device status";
    const CURL: &str = "curl -sS -o /dev/null -L --max-redirs 5 --max-time 8 --proto =http,https -w %{url_effective} http://check.example/nm.txt";

    #[test]
    fn busctl_strings_are_unquoted_and_empty_is_none() {
        assert_eq!(
            busctl_string("s \"http://check.example/nm.txt\"\n").as_deref(),
            Some("http://check.example/nm.txt")
        );
        assert_eq!(busctl_string("s \"\"\n"), None);
        assert_eq!(busctl_string("b true\n"), None);
    }

    #[test]
    fn the_page_is_where_the_check_address_lands_on_the_wifi_in_use() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .expect(BUSCTL, "s \"http://check.example/nm.txt\"\n")
            .expect(
                STATUS,
                "lo:loopback:connected (externally)\neth0:ethernet:connected\nwlan0:wifi:connected\n",
            )
            .expect("nmcli -g GENERAL.CON-UUID device show wlan0", "u1\n")
            .expect(CURL, "http://portal.hotel.example/login?r=1");
        let h = host(s, t.path());
        let p = portal(&h).expect("portal");
        assert!(h.runner.done());
        assert_eq!(p.uuid, "u1");
        assert_eq!(p.check_uri, "http://check.example/nm.txt");
        assert_eq!(p.landed, "http://portal.hotel.example/login?r=1");
        assert!(!p.secure);
    }

    #[test]
    fn a_failed_request_lands_on_the_check_address_and_https_is_said() {
        let t = tempfile::tempdir().expect("temp dir");
        let s = Script::default()
            .expect(BUSCTL, "s \"http://check.example/nm.txt\"\n")
            .expect(STATUS, "eth0:ethernet:connected\n")
            .expect("nmcli -g GENERAL.CON-UUID device show eth0", "w1\n")
            .expect_fail(CURL, "curl: (28) Operation timed out");
        let h = host(s, t.path());
        let p = portal(&h).expect("portal");
        assert_eq!(p.uuid, "w1");
        assert_eq!(p.landed, p.check_uri);

        let s = Script::default()
            .expect(BUSCTL, "s \"http://check.example/nm.txt\"\n")
            .expect(STATUS, "wlan0:wifi:disconnected\n")
            .expect(CURL, "https://login.cafe.example/");
        let h = host(s, t.path());
        let p = portal(&h).expect("portal");
        assert_eq!(p.uuid, "");
        assert!(p.secure);
    }

    #[test]
    fn no_check_address_is_an_error_not_a_guess() {
        let t = tempfile::tempdir().expect("temp dir");
        let h = host(Script::default().expect(BUSCTL, "s \"\"\n"), t.path());
        assert!(portal(&h).is_err());
        let h = host(
            Script::default().expect(BUSCTL, "s \"file:///etc/passwd\"\n"),
            t.path(),
        );
        assert!(portal(&h).is_err());
    }
}
