//! `layers`: the three layers every desktop section is read from
//! (ADR 0028 decision 2), each with its state:
//!
//! - system  `/usr/share/simurvan`: the package's, sealed (`system-files`
//!   verifies every file);
//! - machine `/etc/simurvan`: written by the installer and
//!   `simurvan machine detect`, or the admin's own;
//! - user    `~/.config/simurvan`: one file per section, the user's.
//!
//! It warns when the machine layer was never written on a system whose
//! package writes it at every boot, and when something outside the package
//! still names the old home of Simurvan's programs (`/usr/lib/simurvan`).

use crate::{CheckResult, Host, pass, warn};
use std::path::Path;

const ID: &str = "layers";
/// The sections of the desktop, in load order, then the shell's.
pub(crate) const SECTIONS: [&str; 8] = [
    "monitors",
    "env",
    "input",
    "look",
    "apps",
    "autostart",
    "rules",
    "keys",
];
const SHELL_SECTIONS: [&str; 2] = ["bar", "panels"];
/// The first line of a file `simurvan machine detect` wrote (a JSON
/// file's is its `//` comment key, ADR 0028, as `bar.json`'s, ADR 0138).
const MARKERS: [&str; 3] = [
    "-- Written by `simurvan machine detect`",
    "# Written by `simurvan machine detect`",
    "{\"//\": \"Written by `simurvan machine detect`",
];
/// Written at every boot by the package's service: missing means it never ran.
const DETECTED: [&str; 3] = ["monitors.lua", "env.lua", "machine.txt"];
/// Every file `simurvan machine detect` writes. `bar.json` (ADR 0138) is
/// not in [`DETECTED`]: one from before it is written at the next boot.
const DETECTED_ALL: [&str; 5] = [
    "monitors.lua",
    "env.lua",
    "client.env",
    "machine.txt",
    "bar.json",
];
const DETECT_HINT: &str = "write it now: sudo simurvan machine detect";
const MACHINE_SERVICE: &str = "/usr/lib/systemd/system/simurvan-machine.service";
/// Places outside the package that could still start an old path.
const OLD_PATH_PLACES: [&str; 3] = ["/etc/systemd/system", "/etc/greetd", "/etc/pacman.d/hooks"];

fn names(dir: &Path) -> Vec<String> {
    let mut v: Vec<String> = std::fs::read_dir(dir)
        .map(|r| {
            r.filter_map(Result::ok)
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    v.sort();
    v
}

/// What a symbolic link under `/etc` stands for, as a path under the
/// host's `root`, when it is a file outside the package's own trees: an
/// admin's unit linked in (`systemctl link`). `None` for a link into
/// `/usr` or `/lib` (a package's unit, enabled through a `*.wants/` link:
/// the package's, not something outside it), into `/etc` (read where it
/// is), or one that cannot be resolved under `root`.
fn link_target(root: &Path, link: &Path) -> Option<std::path::PathBuf> {
    let to = std::fs::read_link(link).ok()?;
    let to = if to.is_absolute() {
        if ["/usr", "/lib", "/etc"].iter().any(|p| to.starts_with(p)) {
            return None;
        }
        root.join(to.strip_prefix("/").ok()?)
    } else {
        link.parent()?.join(to)
    };
    // Where it really is, links included: never a file of the machine
    // running the check when `root` is another tree.
    let real = to.canonicalize().ok()?;
    (real.starts_with(root.canonicalize().ok()?) && real.is_file()).then_some(real)
}

/// Files under `dir` (two levels: drop-in directories) that name
/// `/usr/lib/simurvan/`, each read where it is under `root`: a symbolic
/// link is read only through [`link_target`].
fn old_path_users(root: &Path, dir: &Path, out: &mut Vec<String>, depth: u8) {
    for n in names(dir) {
        let p = dir.join(&n);
        let Ok(meta) = std::fs::symlink_metadata(&p) else {
            continue;
        };
        let text = if meta.is_dir() {
            if depth > 0 {
                old_path_users(root, &p, out, depth - 1);
            }
            continue;
        } else if meta.is_symlink() {
            link_target(root, &p).and_then(|t| std::fs::read_to_string(t).ok())
        } else {
            std::fs::read_to_string(&p).ok()
        };
        if text.is_some_and(|t| t.contains("/usr/lib/simurvan/")) {
            out.push(p.display().to_string());
        }
    }
}

/// The machine layer's files and who wrote each, with what is wrong with
/// it added to `warnings` and `hints`.
fn machine_layer(host: &Host, warnings: &mut Vec<String>, hints: &mut Vec<String>) -> String {
    let etc = host.path("/etc/simurvan");
    let mut machine: Vec<String> = Vec::new();
    let mut empty: Vec<String> = Vec::new();
    for n in names(&etc) {
        let Some(stem) = n
            .strip_suffix(".lua")
            .or_else(|| n.strip_suffix(".json"))
            .or_else(|| {
                (n == "machine.txt" || n == "repo.conf" || n == "client.env").then_some(n.as_str())
            })
        else {
            continue;
        };
        let who = match std::fs::read_to_string(etc.join(&n)) {
            Err(_) => "unreadable",
            Ok(text) if MARKERS.iter().any(|m| text.starts_with(m)) => "detected",
            // What a power cut can leave of a file just written; the next
            // `machine detect` writes it again (it is not the admin's).
            Ok(text) if text.trim().is_empty() && DETECTED_ALL.contains(&n.as_str()) => {
                empty.push(n.clone());
                "empty"
            }
            Ok(_) if n == "keyboard.lua" => "installer",
            Ok(_) => "admin",
        };
        machine.push(format!("{stem} ({who})"));
    }
    if !empty.is_empty() {
        warnings.push(format!("machine layer has empty {}", empty.join(", ")));
        if !hints.iter().any(|h| h == DETECT_HINT) {
            hints.push(DETECT_HINT.into());
        }
    }
    let missing: Vec<&str> = DETECTED
        .iter()
        .copied()
        .filter(|f| !etc.join(f).is_file())
        .collect();
    if !missing.is_empty() && host.path(MACHINE_SERVICE).is_file() {
        warnings.push(format!("machine layer lacks {}", missing.join(", ")));
        if !hints.iter().any(|h| h == DETECT_HINT) {
            hints.push(DETECT_HINT.into());
        }
    }
    if machine.is_empty() {
        "machine empty".to_owned()
    } else {
        format!("machine: {}", machine.join(", "))
    }
}

pub(crate) fn check(host: &Host) -> CheckResult {
    let mut warnings: Vec<String> = Vec::new();
    let mut hints: Vec<String> = Vec::new();

    // System.
    let system = if host.path("/usr/share/simurvan/MANIFEST.sha256").is_file() {
        "system sealed".to_owned()
    } else if host.path("/usr/share/simurvan").is_dir() {
        "system not sealed".to_owned()
    } else {
        "system missing".to_owned()
    };

    // Machine.
    let machine = machine_layer(host, &mut warnings, &mut hints);

    // User.
    let user = match host.config_path.as_deref().and_then(Path::parent) {
        Some(dir) => {
            let have: Vec<&str> = SECTIONS
                .iter()
                .map(|s| (*s, "lua"))
                .chain(SHELL_SECTIONS.iter().map(|s| (*s, "json")))
                .filter(|(s, ext)| dir.join(format!("{s}.{ext}")).is_file())
                .map(|(s, _)| s)
                .collect();
            if have.is_empty() {
                "user: no section files (defaults)".to_owned()
            } else {
                format!(
                    "user: {} of {} sections",
                    have.len(),
                    SECTIONS.len() + SHELL_SECTIONS.len()
                )
            }
        }
        None => "user: no home".to_owned(),
    };

    // The old home of Simurvan's programs, still named outside the package.
    let mut old = Vec::new();
    for place in OLD_PATH_PLACES {
        old_path_users(&host.root, &host.path(place), &mut old, 1);
    }
    if !old.is_empty() {
        let root = host.root.display().to_string();
        let shown: Vec<String> = old
            .iter()
            .map(|p| {
                let p = p.strip_prefix(root.trim_end_matches('/')).unwrap_or(p);
                if p.starts_with('/') {
                    p.to_owned()
                } else {
                    format!("/{p}")
                }
            })
            .collect();
        warnings.push(format!(
            "{} still names /usr/lib/simurvan",
            shown.join(", ")
        ));
        hints
            .push("use /usr/share/simurvan/bin/ there; the old links go in a later release".into());
    }

    let summary = format!("{system} · {machine} · {user}");
    if warnings.is_empty() {
        pass(ID, summary)
    } else {
        warn(
            ID,
            format!("{summary}; {}", warnings.join("; ")),
            hints.join("; "),
        )
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used)]
    use super::*;
    use crate::Status;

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
    fn every_layer_is_reported() {
        let t = tempfile::tempdir().expect("tmp");
        let r = t.path();
        write(r, "usr/share/simurvan/MANIFEST.sha256", "");
        write(r, "usr/lib/systemd/system/simurvan-machine.service", "");
        write(r, "etc/simurvan/keyboard.lua", "hl.config({})\n");
        write(
            r,
            "etc/simurvan/monitors.lua",
            "-- Written by `simurvan machine detect` x\n",
        );
        write(r, "etc/simurvan/env.lua", "-- mine\n");
        write(
            r,
            "etc/simurvan/machine.txt",
            "# Written by `simurvan machine detect` x\n",
        );
        // ADR 0138: the bar's date, written from the time zone.
        write(
            r,
            "etc/simurvan/bar.json",
            "{\"//\": \"Written by `simurvan machine detect` at every boot\",\n \"date\": \"gregorian\"}\n",
        );
        write(r, "home/u/.config/simurvan/keys.lua", "");
        write(r, "home/u/.config/simurvan/bar.json", "{}");
        let c = check(&host(r));
        assert_eq!(c.status, Status::Pass, "{c}");
        assert!(c.summary.contains("system sealed"), "{c}");
        assert!(
            c.summary.contains(
                "bar (detected), env (admin), keyboard (installer), machine.txt (detected), monitors (detected)"
            ),
            "{c}"
        );
        assert!(c.summary.contains("user: 2 of 10 sections"), "{c}");
    }

    #[test]
    fn a_machine_layer_never_written_is_a_warning() {
        let t = tempfile::tempdir().expect("tmp");
        let r = t.path();
        write(r, "usr/share/simurvan/MANIFEST.sha256", "");
        write(r, "usr/lib/systemd/system/simurvan-machine.service", "");
        let c = check(&host(r));
        assert_eq!(c.status, Status::Warn, "{c}");
        assert!(
            c.summary
                .contains("machine layer lacks monitors.lua, env.lua, machine.txt"),
            "{c}"
        );
        assert!(c.hint.contains("sudo simurvan machine detect"));
        // Before the package that writes it, nothing to say.
        std::fs::remove_file(r.join("usr/lib/systemd/system/simurvan-machine.service"))
            .expect("rm");
        assert_eq!(check(&host(r)).status, Status::Pass);
    }

    /// An empty file `simurvan machine detect` writes (a power cut right
    /// after it wrote) used to be reported as the admin's, with no
    /// warning. It is said as empty, with the way to write it again.
    #[test]
    fn an_empty_machine_file_is_a_warning_not_the_admins() {
        let t = tempfile::tempdir().expect("tmp");
        let r = t.path();
        write(r, "usr/share/simurvan/MANIFEST.sha256", "");
        write(r, "usr/lib/systemd/system/simurvan-machine.service", "");
        write(r, "etc/simurvan/monitors.lua", "");
        write(r, "etc/simurvan/env.lua", "-- mine\n");
        write(
            r,
            "etc/simurvan/machine.txt",
            "# Written by `simurvan machine detect` x\n",
        );
        let c = check(&host(r));
        assert_eq!(c.status, Status::Warn, "{c}");
        assert!(c.summary.contains("monitors (empty)"), "{c}");
        assert!(c.summary.contains("env (admin)"), "{c}");
        assert!(
            c.summary.contains("machine layer has empty monitors.lua"),
            "{c}"
        );
        assert!(c.hint.contains("sudo simurvan machine detect"), "{c}");
    }

    #[test]
    fn the_old_home_named_outside_the_package_is_a_warning() {
        let t = tempfile::tempdir().expect("tmp");
        let r = t.path();
        write(
            r,
            "etc/systemd/system/greetd.service.d/override.conf",
            "[Service]\nExecStart=/usr/lib/simurvan/greeter\n",
        );
        let c = check(&host(r));
        assert_eq!(c.status, Status::Warn, "{c}");
        assert!(
            c.summary.contains(
                "/etc/systemd/system/greetd.service.d/override.conf still names /usr/lib/simurvan"
            ),
            "{c}"
        );
    }

    /// `*.wants/` links lead to the packages' own units in
    /// `/usr/lib/systemd/system`: a package's unit that still names the
    /// old home is the package's, not something outside it. Under a test
    /// root, an absolute link used to be read on the machine running the
    /// check. Only a link to an admin's file under the root is read.
    #[test]
    fn links_into_the_package_or_out_of_the_root_are_not_read() {
        use std::os::unix::fs::symlink;
        let t = tempfile::tempdir().expect("tmp");
        let r = t.path();
        let old = "[Service]\nExecStart=/usr/lib/simurvan/greeter\n";
        // A package's unit naming the old home, enabled the usual way.
        write(r, "usr/lib/systemd/system/simurvan-old.service", old);
        let wants = r.join("etc/systemd/system/multi-user.target.wants");
        std::fs::create_dir_all(&wants).expect("mkdir");
        symlink(
            "/usr/lib/systemd/system/simurvan-old.service",
            wants.join("simurvan-old.service"),
        )
        .expect("link");
        // The same unit on the machine running the test, by an absolute
        // link out of the root (a file this test makes, outside `r`).
        let host_side = tempfile::tempdir().expect("tmp");
        let outside = host_side.path().join("outside.service");
        std::fs::write(&outside, old).expect("write");
        symlink(&outside, wants.join("outside.service")).expect("link");
        // A relative link that climbs out of the root.
        let climb = std::iter::repeat_n("..", 12).collect::<Vec<_>>().join("/");
        symlink(
            format!("{climb}{}", outside.display()),
            wants.join("climb.service"),
        )
        .expect("link");
        let c = check(&host(r));
        assert_eq!(c.status, Status::Pass, "{c}");

        // An admin's unit outside the package trees, linked in under the
        // root (`systemctl link`): it is outside the package, so said.
        write(r, "opt/site/site.service", old);
        symlink("/opt/site/site.service", wants.join("site.service")).expect("link");
        let c = check(&host(r));
        assert_eq!(c.status, Status::Warn, "{c}");
        assert!(
            c.summary.contains(
                "/etc/systemd/system/multi-user.target.wants/site.service still names /usr/lib/simurvan"
            ),
            "{c}"
        );
        assert!(!c.summary.contains("simurvan-old.service"), "{c}");
        assert!(!c.summary.contains("outside.service"), "{c}");
        assert!(!c.summary.contains("climb.service"), "{c}");
    }
}
