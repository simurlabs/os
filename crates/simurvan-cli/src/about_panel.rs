//! What the About room reads beyond ADR 0218's rows (ADR 0257): the
//! channel, the build, when the system was installed and last updated,
//! how many packages it holds, the versions of the desktop's own parts,
//! memory in use and the screens. Each is read from the machine once, when
//! asked (`simurvan system about`); a value the machine does not give is
//! left empty or zero, and the room leaves its row out. Nothing is guessed.

use serde::Serialize;
use std::path::Path;

/// pacman's database of what is installed, one folder per package.
pub const LOCAL_DB: &str = "/var/lib/pacman/local";
/// Written once by the installer when an install is whole (ADR 0039).
pub const INSTALLED_MARK: &str = "/var/lib/simurvan/installed";

/// One screen as the About room shows it.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct AboutScreen {
    /// The connector (`eDP-1`).
    pub name: String,
    /// Make and model, when the screen names them.
    pub title: String,
    pub width: u32,
    pub height: u32,
    /// Hz, to two places (143.97).
    pub refresh: f64,
    /// The scale (1.5).
    pub scale: f64,
}

/// The channel the `[simurvan]` repository of pacman.conf follows: the last
/// part of its first `Server` (`.../download/testing` or
/// `.../download/testing-aarch64`), when it is one Simurvan publishes.
pub fn channel(pacman_conf: &str) -> String {
    let mut inside = false;
    for l in pacman_conf.lines() {
        let l = l.trim();
        if l.starts_with('[') {
            inside = l == "[simurvan]";
            continue;
        }
        if !inside {
            continue;
        }
        let Some(url) = l
            .strip_prefix("Server")
            .map(str::trim_start)
            .and_then(|r| r.strip_prefix('='))
        else {
            continue;
        };
        let last = url.trim().trim_end_matches('/').rsplit('/').next();
        let name = last.and_then(|s| s.split('-').next()).unwrap_or_default();
        return if matches!(name, "stable" | "testing" | "nightly") {
            name.to_owned()
        } else {
            String::new()
        };
    }
    String::new()
}

/// A package folder's name (`hyprland-0.52.1-1`, `vim-2:9.1-1`) as the
/// package's name and version (`pkgver-pkgrel`).
pub fn package_of(folder: &str) -> Option<(&str, &str)> {
    let (rest, rel) = folder.rsplit_once('-')?;
    let (name, ver) = rest.rsplit_once('-')?;
    if name.is_empty() || ver.is_empty() || rel.is_empty() {
        return None;
    }
    let version = &folder[name.len() + 1..];
    Some((name, version))
}

/// What pacman's database says: how many packages are installed and the
/// version (`pkgver-pkgrel`) of each of `wanted`, empty when not there.
pub fn packages(db: &Path, wanted: &[&str]) -> (u32, Vec<String>) {
    let mut count = 0u32;
    let mut found = vec![String::new(); wanted.len()];
    let Ok(dir) = std::fs::read_dir(db) else {
        return (0, found);
    };
    for e in dir.flatten() {
        if !e.file_type().is_ok_and(|t| t.is_dir()) {
            continue;
        }
        let folder = e.file_name().to_string_lossy().into_owned();
        let Some((name, version)) = package_of(&folder) else {
            continue;
        };
        count += 1;
        if let Some(i) = wanted.iter().position(|w| *w == name) {
            version.clone_into(&mut found[i]);
        }
    }
    (count, found)
}

/// A package version without its epoch and release, as people read it:
/// `1:0.52.1-2` → `0.52.1`.
pub fn plain_version(v: &str) -> String {
    let v = v.split_once(':').map_or(v, |(_, r)| r);
    v.rsplit_once('-').map_or(v, |(l, _)| l).to_owned()
}

/// The simurvan package's version (`0.1.0alpha1.r1234.gabcdef12-1`) as
/// the release (`0.1.0-alpha.1`) and the build (`r1234.gabcdef12`); the
/// inverse of the PKGBUILD's mapping. Empty parts when it is not that form.
pub fn simurvan_version(version: &str) -> (String, String) {
    let v = plain_version(version);
    let (release, build) = match v.split_once(".r") {
        Some((r, b))
            if b.split_once(".g").is_some_and(|(n, h)| {
                !n.is_empty()
                    && n.bytes().all(|c| c.is_ascii_digit())
                    && !h.is_empty()
                    && h.bytes().all(|c| c.is_ascii_hexdigit())
            }) =>
        {
            (r.to_owned(), format!("r{b}"))
        }
        _ => (v.clone(), String::new()),
    };
    // 0.1.0alpha1 → 0.1.0-alpha.1
    let mut parts = release.splitn(3, '.');
    let (Some(major), Some(minor), Some(rest)) = (parts.next(), parts.next(), parts.next()) else {
        return (String::new(), String::new());
    };
    let digits = rest.bytes().take_while(u8::is_ascii_digit).count();
    let (patch, pre) = rest.split_at(digits);
    let word = pre.trim_end_matches(|x: char| x.is_ascii_digit());
    let number = &pre[word.len()..];
    let ok = [major, minor, patch]
        .iter()
        .all(|x| !x.is_empty() && x.bytes().all(|d| d.is_ascii_digit()))
        && word.bytes().all(|d| d.is_ascii_lowercase())
        && (word.is_empty() == number.is_empty());
    if !ok {
        return (String::new(), String::new());
    }
    let release = if word.is_empty() {
        format!("{major}.{minor}.{patch}")
    } else {
        format!("{major}.{minor}.{patch}-{word}.{number}")
    };
    (release, build)
}

/// `%BUILDDATE%` of a package's `desc` in pacman's database.
pub fn build_date(desc: &str) -> u64 {
    let mut lines = desc.lines();
    while let Some(l) = lines.next() {
        if l.trim() == "%BUILDDATE%" {
            return lines
                .next()
                .and_then(|v| v.trim().parse().ok())
                .unwrap_or(0);
        }
    }
    0
}

/// `MemAvailable` from /proc/meminfo, in bytes.
pub fn memory_available(meminfo: &str) -> u64 {
    meminfo
        .lines()
        .find_map(|l| l.strip_prefix("MemAvailable:"))
        .and_then(|r| r.split_whitespace().next()?.parse::<u64>().ok())
        .map_or(0, |kib| kib * 1024)
}

/// When the last update that changed the system started (unix time): the
/// mark the last kept update left, or, on a system updated before that
/// mark was kept, the update journal (only an update that finished as
/// "updated", never one that was stopped or undone). The later wins.
pub fn last_update(mark: &str, journal: &str) -> u64 {
    let marked = mark.trim().parse::<u64>().unwrap_or(0);
    marked.max(journal_update(journal))
}

fn journal_update(journal: &str) -> u64 {
    match simurvan_system::journal::Entry::parse(journal) {
        Ok(e) => match &e.phase {
            simurvan_system::journal::Phase::Finished { result }
                if result.starts_with("updated") =>
            {
                e.started
            }
            _ => 0,
        },
        Err(_) => 0,
    }
}

/// The screens that are on, from `hyprctl -j monitors`.
pub fn screens(monitors_json: &str) -> Vec<AboutScreen> {
    let Ok(all) = serde_json::from_str::<Vec<crate::machine::HyprMonitor>>(monitors_json) else {
        return Vec::new();
    };
    all.into_iter()
        .filter(|m| !m.disabled && m.width > 0 && m.height > 0)
        .map(|m| {
            let title = format!("{} {}", m.make.trim(), m.model.trim())
                .trim()
                .to_owned();
            AboutScreen {
                name: m.name,
                title,
                width: m.width,
                height: m.height,
                refresh: (m.refresh_rate * 100.0).round() / 100.0,
                scale: (m.scale * 100.0).round() / 100.0,
            }
        })
        .collect()
}

/// When a file was last written (unix time), 0 when it is not there.
pub fn written_at(p: &Path) -> u64 {
    std::fs::metadata(p)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map_or(0, |d| d.as_secs())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_channel_is_the_simurvan_repositorys() {
        let t = "[options]\nServer = https://x/download/stable\n\n[simurvan]\nSigLevel = Required\nServer = https://github.com/simurlabs/pkgs/releases/download/testing\nServer = https://codeberg.org/simurlabs/pkgs/releases/download/stable\n";
        assert_eq!(channel(t), "testing", "the first Server of [simurvan] only");
        let arm = "[simurvan]\nServer=https://github.com/simurlabs/pkgs/releases/download/stable-aarch64/\n";
        assert_eq!(channel(arm), "stable");
        assert_eq!(channel("[simurvan]\nServer = https://example/mine\n"), "");
        assert_eq!(channel("[core]\nServer = https://x/download/testing\n"), "");
        assert_eq!(channel(""), "");
    }

    #[test]
    fn package_folders_split_into_name_and_version() {
        assert_eq!(
            package_of("hyprland-0.52.1-1"),
            Some(("hyprland", "0.52.1-1"))
        );
        assert_eq!(
            package_of("xdg-desktop-portal-1.20.3-2"),
            Some(("xdg-desktop-portal", "1.20.3-2"))
        );
        assert_eq!(package_of("vim-2:9.1.0-1"), Some(("vim", "2:9.1.0-1")));
        assert_eq!(package_of("ALPM_DB_VERSION"), None);
        assert_eq!(package_of("a-1"), None);
        assert_eq!(plain_version("1:0.52.1-2"), "0.52.1");
        assert_eq!(plain_version("0.3.2-1"), "0.3.2");
    }

    #[test]
    fn the_simurvan_packages_version_reads_back_as_the_release_and_build() {
        assert_eq!(
            simurvan_version("0.1.0alpha1.r1234.gabcdef12-1"),
            ("0.1.0-alpha.1".into(), "r1234.gabcdef12".into())
        );
        assert_eq!(simurvan_version("1.2.0-3"), ("1.2.0".into(), String::new()));
        assert_eq!(
            simurvan_version("0.2.0rc10.r9.g0123abcd-1"),
            ("0.2.0-rc.10".into(), "r9.g0123abcd".into())
        );
        assert_eq!(simurvan_version("garbage"), (String::new(), String::new()));
        assert_eq!(
            simurvan_version("0.1.0alpha-1"),
            (String::new(), String::new())
        );
    }

    #[test]
    fn the_database_counts_packages_and_finds_versions() {
        let dir = tempfile::tempdir().unwrap_or_else(|e| unreachable!("{e}"));
        for f in [
            "hyprland-0.52.1-1",
            "quickshell-0.3.2-1",
            "simurvan-0.1.0alpha1.r5.g0123abcd-1",
            "linux-6.12.4.arch1-1",
        ] {
            std::fs::create_dir(dir.path().join(f)).unwrap_or_else(|e| unreachable!("{e}"));
        }
        std::fs::write(dir.path().join("ALPM_DB_VERSION"), "9\n")
            .unwrap_or_else(|e| unreachable!("{e}"));
        let (n, v) = packages(dir.path(), &["quickshell", "hyprland", "absent"]);
        assert_eq!(n, 4, "folders only; the version file is not a package");
        assert_eq!(v, vec!["0.3.2-1", "0.52.1-1", ""]);
        assert_eq!(
            packages(&dir.path().join("none"), &["x"]),
            (0, vec![String::new()])
        );
    }

    #[test]
    fn build_date_memory_and_the_last_update() {
        assert_eq!(
            build_date("%NAME%\nsimurvan\n\n%BUILDDATE%\n1765600000\n\n%INSTALLDATE%\n1\n"),
            1_765_600_000
        );
        assert_eq!(build_date("%NAME%\nx\n"), 0);
        assert_eq!(
            memory_available("MemTotal: 16 kB\nMemAvailable:   8 kB\n"),
            8 * 1024
        );
        assert_eq!(memory_available("MemTotal: 16 kB\n"), 0);
        let j = |phase: &str, result: &str| {
            format!("version=1\nstarted=1765000000\nphase={phase}\nresult={result}\n")
        };
        // The mark the last kept update left wins: an update after it that
        // changed nothing replaced the journal, not the date.
        assert_eq!(
            last_update("1764000000\n", &j("finished", "nothing changed")),
            1_764_000_000
        );
        assert_eq!(
            last_update("1764000000\n", &j("finished", "updated, snapshots 6..7")),
            1_765_000_000
        );
        // No mark (a system updated before the mark was kept): the journal.
        assert_eq!(
            last_update("", &j("finished", "updated, snapshots 4..5")),
            1_765_000_000
        );
        assert_eq!(last_update("", &j("finished", "nothing changed")), 0);
        assert_eq!(last_update("", &j("finished", "undone: x")), 0);
        assert_eq!(last_update("not a number", ""), 0);
        assert_eq!(last_update("", ""), 0);
    }

    #[test]
    fn only_screens_that_are_on() {
        let j = r#"[{"name":"eDP-1","make":"BOE","model":"0x0BCA","width":2256,"height":1504,"refreshRate":59.99900,"scale":1.5,"disabled":false},
                   {"name":"HDMI-A-1","make":"","model":"","width":0,"height":0,"refreshRate":0,"scale":1,"disabled":true}]"#;
        assert_eq!(
            screens(j),
            vec![AboutScreen {
                name: "eDP-1".into(),
                title: "BOE 0x0BCA".into(),
                width: 2256,
                height: 1504,
                refresh: 60.0,
                scale: 1.5
            }]
        );
        assert_eq!(screens("not json"), Vec::<AboutScreen>::new());
    }
}
