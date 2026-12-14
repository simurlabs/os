//! `graphics`: how the desktop draws on this machine (ADR 0036).
//!
//! - the machine layer's client environment (`/etc/simurvan/client.env`):
//!   apps drawing in software on a GPU that needs it (`VMware`'s vmwgfx);
//! - the login screen's watchdog (`/var/lib/simurvan/greeter`): a start
//!   that drew nothing, and software rendering kept for a GPU;
//! - the shell's watchdog (`$XDG_STATE_HOME/simurvan/shell-drew-nothing`,
//!   `~/.local/state` without it, as bin/session and bin/shell-watch write
//!   it): a session whose rail and island did not show;
//! - how the desktop draws (`render` lines of `/etc/simurvan/machine.txt`,
//!   ADR 0050): with the GPU, or in software where Mesa has no 3D driver
//!   for the card (QEMU's displays, the firmware's framebuffer);
//! - the login at this boot (ADR 0050, 0055): a text login that took the
//!   place of the graphical one, and why: the text login service's record
//!   (`/run/simurvan/login-root/state`, root's), else the greeter's own
//!   (`/run/simurvan/login/state`);
//! - the display fallback (`/var/lib/simurvan/display-fallback`, ADR 0052):
//!   the GPU's driver kept off the display after the login screen failed,
//!   the firmware's framebuffer drawn by the CPU instead.
//!
//! What a watchdog found is a warning: the machine works, but not the way
//! it should with its GPU.

use crate::{CheckResult, Host, pass, warn};
use std::path::PathBuf;

const ID: &str = "graphics";
const CLIENT_ENV: &str = "/etc/simurvan/client.env";
const GREETER_LIB: &str = "/var/lib/simurvan/greeter";
const MACHINE_TXT: &str = "/etc/simurvan/machine.txt";
/// This boot's login, written by /usr/share/simurvan/bin/login-fallback:
/// the text login service's record (root's, ADR 0055), then the greeter's.
/// The first that exists is the login: root's is only written when the
/// text login took tty1 from the greeter, whatever the greeter recorded.
const LOGIN_STATES: [&str; 2] = [
    "/run/simurvan/login-root/state",
    "/run/simurvan/login/state",
];
/// Where a fallback is reported; the text login names it too.
const REPORT_URL: &str = "https://github.com/simurlabs/os/issues";

/// The cards machine.txt says draw in software, by driver; `None` when
/// a card draws with its GPU or machine.txt says nothing (older files).
fn software_only(machine_txt: &str) -> Option<Vec<String>> {
    let mut drivers = Vec::new();
    let mut any = false;
    for l in machine_txt.lines() {
        let mut f = l.split('\t');
        if f.next() != Some("render") {
            continue;
        }
        any = true;
        match (f.next(), f.next(), f.next()) {
            (Some(_), Some("software"), Some(why)) => {
                let d = why.split(" has no 3D").next().unwrap_or(why).to_owned();
                if !drivers.contains(&d) {
                    drivers.push(d);
                }
            }
            _ => return None,
        }
    }
    any.then_some(drivers)
}

/// Who runs doctor, for the shell watchdog file in their state directory.
struct Caller {
    /// `SUDO_USER`: under sudo, the person who ran it.
    sudo_user: Option<String>,
    /// `XDG_STATE_HOME` as doctor sees it.
    state_home: Option<PathBuf>,
    /// `HOME` as doctor sees it.
    home: Option<PathBuf>,
}

impl Caller {
    fn current() -> Self {
        Self {
            sudo_user: std::env::var("SUDO_USER").ok(),
            state_home: std::env::var_os("XDG_STATE_HOME").map(PathBuf::from),
            home: std::env::var_os("HOME").map(PathBuf::from),
        }
    }
}

/// The person's shell watchdog file, where their session writes it
/// (bin/session, bin/shell-watch): `$XDG_STATE_HOME/simurvan/...`, else
/// `~/.local/state/simurvan/...`. Under sudo the environment is root's, so
/// it is the invoking person's home from `passwd`, as
/// [`simurvan_config::caller_path`] finds their config; a `$XDG_STATE_HOME`
/// of theirs is not passed on by sudo and cannot be known. Relative values
/// are ignored, as the XDG spec says.
fn shell_state(caller: &Caller, passwd: &str) -> Option<PathBuf> {
    let absolute = |p: &Option<PathBuf>| p.clone().filter(|p| p.is_absolute());
    let base = caller
        .sudo_user
        .as_deref()
        .filter(|u| *u != "root")
        .and_then(|u| simurvan_config::home_of(passwd, u))
        .map(|h| h.join(".local/state"))
        .or_else(|| absolute(&caller.state_home))
        .or_else(|| absolute(&caller.home).map(|h| h.join(".local/state")))?;
    Some(base.join("simurvan/shell-drew-nothing"))
}

/// A `key\tvalue` line of the shell watchdog's file.
fn field<'a>(text: &'a str, key: &str) -> &'a str {
    text.lines()
        .find_map(|l| l.strip_prefix(key).and_then(|r| r.strip_prefix('\t')))
        .unwrap_or("?")
}

/// ADR 0052: the GPU's driver kept off the display after the login screen
/// failed. A working machine, but not the way it should be with its GPU.
fn display_fallback(host: &Host, found: &mut Vec<String>, hints: &mut Vec<String>) {
    if let Some(rec) = host
        .read(simurvan_system::display::RECORD)
        .as_deref()
        .and_then(simurvan_system::display::Record::parse)
        && rec.want == simurvan_system::display::Want::Fallback
    {
        found.push(format!(
            "the GPU's driver is kept off the display ({}): {} when the login screen failed (GPU: {}); the firmware's framebuffer shows the desktop, drawn by the CPU",
            simurvan_system::display::PARAM,
            rec.cause.says(),
            rec.gpu
        ));
        hints.push(format!(
            "sudo simurvan machine display-retry tries the driver again at the next start (should it fail again, the fallback comes back by itself); please report it at {REPORT_URL} with this output"
        ));
    }
}

pub(crate) fn check(host: &Host) -> CheckResult {
    check_for(host, &Caller::current())
}

fn check_for(host: &Host, caller: &Caller) -> CheckResult {
    let mut found: Vec<String> = Vec::new();
    let mut hints: Vec<String> = Vec::new();
    let mut notes: Vec<String> = Vec::new();

    let client = host.read(CLIENT_ENV).unwrap_or_default();
    if client
        .lines()
        .any(|l| l.trim() == "LIBGL_ALWAYS_SOFTWARE=1")
    {
        notes.push(format!("apps draw in software ({CLIENT_ENV})"));
    }

    let greeter = |f: &str| {
        host.read(&format!("{GREETER_LIB}/{f}"))
            .map(|t| t.trim().to_owned())
            .filter(|t| !t.is_empty())
    };
    if let Some(gpu) = greeter("drew-nothing") {
        found.push(format!(
            "the login screen drew nothing at its last start (GPU: {gpu})"
        ));
        hints.push(
            "its next start tries software rendering; journalctl -b -1 -t simurvan-greeter says more"
                .into(),
        );
    }
    if let Some(gpu) = greeter("software") {
        found.push(format!(
            "the login screen draws in software: with the GPU it drew nothing (GPU: {gpu})"
        ));
        hints.push(format!(
            "kept until the GPU changes or the next package transaction; sudo rm {GREETER_LIB}/software tries the GPU again"
        ));
    }

    if let Some(state) = LOGIN_STATES.iter().find_map(|p| host.read(p))
        && field(&state, "login") == "text"
    {
        found.push(format!(
            "the login screen fell back to the text login at this boot: {} (GPU: {})",
            field(&state, "reason"),
            field(&state, "gpu")
        ));
        hints.push(format!(
            "journalctl -b -t simurvan-greeter -t simurvan-login says why; please report it at {REPORT_URL} with this output"
        ));
    }

    display_fallback(host, &mut found, &mut hints);

    let passwd = simurvan_config::with_account(
        host.read("/etc/passwd").unwrap_or_default(),
        caller.sudo_user.as_deref(),
        simurvan_config::name_service_entry,
    );
    if let Some(path) = shell_state(caller, &passwd)
        && let Ok(text) = std::fs::read_to_string(host.path(&path.to_string_lossy()))
    {
        let (gpu, when) = (field(&text, "gpu"), field(&text, "when"));
        match field(&text, "result") {
            "software" => {
                found.push(format!(
                    "the desktop shell draws in software: with the GPU it drew nothing (GPU: {gpu}; {when})"
                ));
                hints.push(format!(
                    "rm {} tries the GPU again at the next login",
                    path.display()
                ));
            }
            "nothing" => {
                found.push(format!(
                    "the desktop shell drew nothing, in software too (GPU: {gpu}; {when})"
                ));
                hints.push(
                    "journalctl -t simurvan-shell-watch -t simurvan-session says more".into(),
                );
            }
            _ => {
                found.push(format!(
                    "the desktop shell drew nothing and was started again in software (GPU: {gpu}; {when})"
                ));
                hints.push("journalctl -t simurvan-shell-watch says how it went".into());
            }
        }
    }

    if found.is_empty() {
        let drawn = match host.read(MACHINE_TXT).as_deref().and_then(software_only) {
            Some(d) => format!(
                "drawn in software by the CPU: {} has no 3D (Mesa's llvmpipe)",
                d.join(", ")
            ),
            None => "drawn with the GPU".to_owned(),
        };
        // How the desktop draws, then what the client environment adds:
        // on vmwgfx both hold.
        let mut said = vec![drawn];
        said.extend(notes);
        return pass(ID, said.join("; "));
    }
    found.extend(notes);
    warn(ID, found.join("; "), hints.join("; "))
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used)]
    use super::*;
    use crate::Status;
    use std::path::Path;

    fn write(root: &Path, rel: &str, text: &str) {
        let p = root.join(rel);
        std::fs::create_dir_all(p.parent().expect("parent")).expect("mkdir");
        std::fs::write(p, text).expect("write");
    }

    fn host(root: &Path) -> Host {
        Host {
            root: root.to_owned(),
            path_dirs: vec![],
            config_path: Some(root.join("home/u/.config/simurvan/system.toml")),
            config_owner: None,
            arch: simurvan_system::Arch::X86_64,
        }
    }

    #[test]
    fn the_display_fallback_warns_and_says_how_to_retry() {
        let t = tempfile::tempdir().expect("tmp");
        write(
            t.path(),
            "var/lib/simurvan/display-fallback",
            "# Written\nwant\tfallback\ncause\tgles-below-3\ngpu\ti915 0x8086\nsince\t1\nadded\tyes\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{r}");
        assert!(
            r.summary.contains("the GPU's driver is kept off the display (nomodeset): the GPU has no OpenGL ES 3.0, which the desktop needs when the login screen failed (GPU: i915 0x8086)"),
            "{r}"
        );
        assert!(
            r.hint.contains("sudo simurvan machine display-retry"),
            "{r}"
        );
        assert!(r.hint.contains(REPORT_URL), "{r}");
        // After a retry the record asks for the driver: nothing to warn.
        write(
            t.path(),
            "var/lib/simurvan/display-fallback",
            "want\tdriver\ncause\tno-display\n",
        );
        assert_eq!(check(&host(t.path())).status, Status::Pass);
    }

    /// The person at `/home/u`, running doctor themselves.
    fn person() -> Caller {
        Caller {
            sudo_user: None,
            state_home: None,
            home: Some(PathBuf::from("/home/u")),
        }
    }

    #[test]
    fn a_gpu_that_draws() {
        let t = tempfile::tempdir().expect("tmp");
        write(
            t.path(),
            "etc/simurvan/client.env",
            "# Written by `simurvan machine detect`\n# Nothing needed.\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Pass, "{r}");
        assert_eq!(r.summary, "drawn with the GPU");
    }

    #[test]
    fn vmware_apps_in_software_is_no_warning() {
        let t = tempfile::tempdir().expect("tmp");
        write(
            t.path(),
            "etc/simurvan/client.env",
            "# Written\nLIBGL_ALWAYS_SOFTWARE=1\nQT_QUICK_BACKEND=software\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Pass, "{r}");
        assert!(r.summary.contains("apps draw in software"), "{r}");
    }

    #[test]
    fn the_login_screens_watchdog_is_reported() {
        let t = tempfile::tempdir().expect("tmp");
        write(
            t.path(),
            "var/lib/simurvan/greeter/drew-nothing",
            "virtio-pci 0x1af4:0x1050\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{r}");
        assert!(
            r.summary.contains(
                "login screen drew nothing at its last start (GPU: virtio-pci 0x1af4:0x1050)"
            ),
            "{r}"
        );
        std::fs::remove_file(t.path().join("var/lib/simurvan/greeter/drew-nothing")).expect("rm");
        write(
            t.path(),
            "var/lib/simurvan/greeter/software",
            "virtio-pci 0x1af4:0x1050\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{r}");
        assert!(r.summary.contains("login screen draws in software"), "{r}");
        assert!(r.hint.contains("until the GPU changes"), "{r}");
    }

    #[test]
    fn the_shells_watchdog_is_reported() {
        let t = tempfile::tempdir().expect("tmp");
        let f = "home/u/.local/state/simurvan/shell-drew-nothing";
        for (result, want) in [
            ("software", "desktop shell draws in software"),
            ("nothing", "drew nothing, in software too"),
            ("restarted", "started again in software"),
        ] {
            write(
                t.path(),
                f,
                &format!(
                    "gpu\tvmwgfx 0x15ad:0x0405\nwhen\t2026-12-03T10:00:00+00:00\nresult\t{result}\n"
                ),
            );
            let r = check_for(&host(t.path()), &person());
            assert_eq!(r.status, Status::Warn, "{r}");
            assert!(r.summary.contains(want), "{result}: {r}");
            assert!(r.summary.contains("GPU: vmwgfx 0x15ad:0x0405"), "{r}");
        }
    }

    #[test]
    fn software_drawing_is_said_from_machine_txt() {
        let t = tempfile::tempdir().expect("tmp");
        let m = "etc/simurvan/machine.txt";
        write(
            t.path(),
            m,
            "# Written\ngpu\tcard0\tbochs-drm\t0x1234\nrender\tcard0\tsoftware\tbochs-drm has no 3D driver: Mesa draws with llvmpipe (the CPU)\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Pass, "{r}");
        assert_eq!(
            r.summary,
            "drawn in software by the CPU: bochs-drm has no 3D (Mesa's llvmpipe)"
        );
        // One card with its GPU: drawn with the GPU.
        write(
            t.path(),
            m,
            "render\tcard0\tsoftware\tsimple-framebuffer has no 3D driver: x\nrender\tcard1\tgpu\tamdgpu\n",
        );
        assert_eq!(check(&host(t.path())).summary, "drawn with the GPU");
        // A machine.txt from before ADR 0050 says nothing about it.
        write(t.path(), m, "gpu\tcard0\ti915\t0x8086\n");
        assert_eq!(check(&host(t.path())).summary, "drawn with the GPU");
    }

    /// RC-7: on vmwgfx both are true: apps draw in software, and the
    /// desktop is drawn by the CPU. Neither replaces the other.
    #[test]
    fn apps_in_software_do_not_hide_how_the_desktop_draws() {
        let t = tempfile::tempdir().expect("tmp");
        write(
            t.path(),
            "etc/simurvan/client.env",
            "# Written\nLIBGL_ALWAYS_SOFTWARE=1\n",
        );
        write(
            t.path(),
            "etc/simurvan/machine.txt",
            "render\tcard0\tsoftware\tvmwgfx has no 3D driver: Mesa draws with llvmpipe (the CPU)\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Pass, "{r}");
        assert_eq!(
            r.summary,
            "drawn in software by the CPU: vmwgfx has no 3D (Mesa's llvmpipe); apps draw in software (/etc/simurvan/client.env)"
        );
    }

    /// RC-7: a session with `XDG_STATE_HOME` (or `XDG_CONFIG_HOME`)
    /// moved writes its watchdog file there; doctor reads it there.
    #[test]
    fn a_relocated_state_directory_is_read() {
        let t = tempfile::tempdir().expect("tmp");
        write(
            t.path(),
            "data/u/state/simurvan/shell-drew-nothing",
            "gpu\tvmwgfx 0x15ad:0x0405\nwhen\t2026-12-03T10:00:00+00:00\nresult\tnothing\n",
        );
        let mut h = host(t.path());
        h.config_path = Some(t.path().join("data/u/conf/simurvan/system.toml"));
        let caller = Caller {
            state_home: Some(PathBuf::from("/data/u/state")),
            ..person()
        };
        let r = check_for(&h, &caller);
        assert_eq!(r.status, Status::Warn, "{r}");
        assert!(r.summary.contains("the desktop shell drew nothing"), "{r}");
    }

    #[test]
    fn a_text_login_at_this_boot_is_a_warning_with_where_to_report() {
        let t = tempfile::tempdir().expect("tmp");
        write(
            t.path(),
            "run/simurvan/login/state",
            "login\ttext\nreason\tthe login screen did not start within 90 s\ngpu\tnone\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{r}");
        assert!(
            r.summary.contains(
                "fell back to the text login at this boot: the login screen did not start within 90 s (GPU: none)"
            ),
            "{r}"
        );
        assert!(r.hint.contains(REPORT_URL), "{r}");
        write(
            t.path(),
            "run/simurvan/login/state",
            "login\tgraphical\ngpu\tnone\n",
        );
        assert_eq!(check(&host(t.path())).status, Status::Pass);
    }

    #[test]
    fn the_text_login_services_record_is_read_before_the_greeters() {
        let t = tempfile::tempdir().expect("tmp");
        // The greeter came up and recorded its login; the text login took
        // tty1 from it later (a greeter that hung after it), in root's record.
        write(
            t.path(),
            "run/simurvan/login/state",
            "login\tgraphical\ngpu\tnone\n",
        );
        write(
            t.path(),
            "run/simurvan/login-root/state",
            "login\ttext\nreason\tthe login screen did not come up within 90 s\ngpu\tnone\n",
        );
        let r = check(&host(t.path()));
        assert_eq!(r.status, Status::Warn, "{r}");
        assert!(
            r.summary.contains(
                "fell back to the text login at this boot: the login screen did not come up within 90 s (GPU: none)"
            ),
            "{r}"
        );
    }

    #[test]
    fn the_state_file_is_where_the_session_writes_it() {
        let file = |p: &str| Some(PathBuf::from(p).join("simurvan/shell-drew-nothing"));
        assert_eq!(shell_state(&person(), ""), file("/home/u/.local/state"));
        let moved = Caller {
            state_home: Some(PathBuf::from("/data/u/state")),
            ..person()
        };
        assert_eq!(shell_state(&moved, ""), file("/data/u/state"));
        // The XDG spec: a relative value is ignored.
        let relative = Caller {
            state_home: Some(PathBuf::from("state")),
            ..person()
        };
        assert_eq!(shell_state(&relative, ""), file("/home/u/.local/state"));
        // Under sudo: the invoking person's home, not root's environment.
        let passwd = "root:x:0:0::/root:/bin/bash\nsaman:x:1000:1000::/home/saman:/bin/bash\n";
        let sudo = Caller {
            sudo_user: Some("saman".into()),
            state_home: Some(PathBuf::from("/root/.state")),
            home: Some(PathBuf::from("/root")),
        };
        assert_eq!(shell_state(&sudo, passwd), file("/home/saman/.local/state"));
        // `sudo -i` and a plain root shell are root's own.
        let root = Caller {
            sudo_user: Some("root".into()),
            state_home: None,
            home: Some(PathBuf::from("/root")),
        };
        assert_eq!(shell_state(&root, passwd), file("/root/.local/state"));
        let nobody = Caller {
            sudo_user: None,
            state_home: None,
            home: None,
        };
        assert_eq!(shell_state(&nobody, ""), None);
    }
}
