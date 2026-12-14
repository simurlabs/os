//! `arch-snapshot`: Arch's repositories come from the dated snapshot.
//!
//! ADR 0012: on a Simurvan machine [core], [extra] and [multilib] read the
//! Arch Linux Archive as it was on the channel's day, through
//! `/etc/pacman.d/simurvan-archive` (owned by the simurvan-snapshot
//! package). Fails when pacman.conf points at that file and it is missing
//! or empty (pacman cannot sync at all); warns when Arch is read from live
//! mirrors instead (a partial upgrade against the tested set; a `Server`
//! line of an Arch section's own counts, beside the include or not), when
//! the snapshot is so old that updates have evidently stopped, or when it
//! is dated after today (the clock is behind).
//!
//! On aarch64 (ADR 0018) the base is Simurvan's pinned copy instead:
//! `[simurvan-core]` and `[simurvan-extra]` include
//! `/etc/pacman.d/simurvan-aarch64-core` and `-extra` (same package), whose
//! servers name the copy's release for the day (`aarch64-core-2026.11.28`),
//! and Arch's own sections are switched off. The same checks apply: a list
//! pacman.conf reads must name a server, an Arch section left on next to
//! the copy is a partial upgrade, and the day must not be too old.

use crate::{CheckResult, Host, fail, pass, warn};

const ID: &str = "arch-snapshot";
const ARCHIVE: &str = "/etc/pacman.d/simurvan-archive";
const OLD_DAYS: i64 = 45;
const A64_LISTS: [&str; 2] = [
    "/etc/pacman.d/simurvan-aarch64-core",
    "/etc/pacman.d/simurvan-aarch64-extra",
];

/// Where the sections `want` accepts read their packages from: each
/// `Include` value as written, and `Server` for a server named in the
/// section itself. pacman takes both (pacman.conf(5)), so a server beside
/// an include is read too.
fn sources_of(conf: &str, want: impl Fn(&str) -> bool) -> Vec<String> {
    sources_by_section(conf, want)
        .into_iter()
        .map(|(_, source)| source)
        .collect()
}

/// [`sources_of`], each with its section.
fn sources_by_section(conf: &str, want: impl Fn(&str) -> bool) -> Vec<(String, String)> {
    let mut sec = String::new();
    let mut out = Vec::new();
    for line in conf.lines() {
        let l = line.trim();
        if l.starts_with('[') && l.ends_with(']') {
            l[1..l.len() - 1].clone_into(&mut sec);
            continue;
        }
        if !want(&sec) {
            continue;
        }
        match l.split_once('=').map(|(k, v)| (k.trim(), v.trim())) {
            Some(("Include", v)) => out.push((sec.clone(), v.to_owned())),
            Some(("Server", _)) => out.push((sec.clone(), SERVER.to_owned())),
            _ => {}
        }
    }
    out
}

/// What [`sources_of`] says for a `Server` line of the section's own.
const SERVER: &str = "Server";

fn official(section: &str) -> bool {
    matches!(section, "core" | "extra" | "multilib")
}

/// Where the official repository sections read from.
fn official_sources(conf: &str) -> Vec<String> {
    sources_of(conf, official)
}

/// The official repository sections that name a server of their own.
fn official_with_servers(conf: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for (sec, source) in sources_by_section(conf, official) {
        if source == SERVER && !out.contains(&sec) {
            out.push(sec);
        }
    }
    out
}

/// Whether a server list names at least one server.
fn has_server(list: Option<&str>) -> bool {
    list.is_some_and(|l| l.lines().any(|x| x.trim_start().starts_with("Server")))
}

/// Days since 1970-01-01 for a YYYY/MM/DD date.
fn days(date: &str) -> Option<i64> {
    let mut it = date.split('/');
    let y: i64 = it.next()?.parse().ok()?;
    let m: i64 = it.next()?.parse().ok()?;
    let d: i64 = it.next()?.parse().ok()?;
    if it.next().is_some() || !(1..=12).contains(&m) || !(1..=31).contains(&d) {
        return None;
    }
    // Howard Hinnant's days_from_civil.
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    Some(era * 146_097 + doe - 719_468)
}

/// The snapshot date named by the archive list's first server.
fn snapshot_date(list: &str) -> Option<String> {
    list.lines().find_map(|l| {
        let url = l
            .trim()
            .strip_prefix("Server")?
            .trim_start()
            .strip_prefix('=')?
            .trim();
        let parts: Vec<&str> = url.split('/').collect();
        parts.windows(3).find_map(|w| {
            let d = format!("{}/{}/{}", w[0], w[1], w[2]);
            days(&d).map(|_| d)
        })
    })
}

/// The day of the aarch64 copy named by a list's first server: its last
/// path element is `aarch64-<repo>-YYYY.MM.DD`.
fn copy_date(list: &str) -> Option<String> {
    list.lines().find_map(|l| {
        let url = l
            .trim()
            .strip_prefix("Server")?
            .trim_start()
            .strip_prefix('=')?
            .trim();
        let tag = url.trim_end_matches('/').rsplit('/').next()?;
        let d = tag.rsplit('-').next()?.replace('.', "/");
        (tag.starts_with("aarch64-") && days(&d).is_some()).then_some(d)
    })
}

fn age_result(what: &str, date: &str, now_days: i64) -> CheckResult {
    let age = days(date).map_or(0, |d| now_days - d);
    if age < 0 {
        return warn(
            ID,
            format!(
                "{what} is from the snapshot of {date}, which is after today: this machine's clock is behind"
            ),
            "check the clock with timedatectl; sudo timedatectl set-ntp true keeps it right",
        );
    }
    if age > OLD_DAYS {
        return warn(
            ID,
            format!("{what} is from {date}, {age} days ago: updates have not moved for a while"),
            "update: sudo simurvan update (if it brings nothing new, the channel is stuck: report it)",
        );
    }
    pass(
        ID,
        format!("{what} from the snapshot of {date} ({age} days old)"),
    )
}

/// aarch64: the base from Simurvan's pinned copy only.
fn check_aarch64(host: &Host, conf: &str, now_days: i64) -> CheckResult {
    let reads = sources_of(conf, |s| matches!(s, "simurvan-core" | "simurvan-extra"));
    for list in A64_LISTS {
        if reads.iter().any(|i| i == list) && !has_server(host.read(list).as_deref()) {
            return fail(
                ID,
                format!(
                    "pacman.conf reads the aarch64 base from {list}, which is missing or names no server: pacman cannot sync"
                ),
                "reinstall it: sudo pacman -U the simurvan-snapshot package from https://github.com/simurlabs/pkgs/releases",
            );
        }
    }
    if reads.len() != A64_LISTS.len() || !A64_LISTS.iter().all(|l| reads.iter().any(|i| i == l)) {
        return warn(
            ID,
            "the aarch64 base is not read from the pinned copy's lists",
            "let simurvan set them again: sudo bash /usr/share/simurvan/bin/pacman-repo /etc/pacman.conf",
        );
    }
    if !official_sources(conf).is_empty() {
        return warn(
            ID,
            "an Arch repository is on next to the pinned aarch64 copy: a partial upgrade",
            "let simurvan set them again: sudo bash /usr/share/simurvan/bin/pacman-repo /etc/pacman.conf",
        );
    }
    let Some(date) = host.read(A64_LISTS[0]).as_deref().and_then(copy_date) else {
        return warn(
            ID,
            format!("{} names no snapshot date", A64_LISTS[0]),
            "sudo simurvan update",
        );
    };
    age_result("the aarch64 base", &date, now_days)
}

pub(crate) fn check(host: &Host, now_days: i64) -> CheckResult {
    let Some(conf) = host.read("/etc/pacman.conf") else {
        return pass(ID, "no pacman.conf; nothing to check");
    };
    if !conf.lines().any(|l| l.trim() == "[simurvan]") {
        return pass(
            ID,
            "the Simurvan repository is not in pacman.conf; nothing to check",
        );
    }
    if conf.lines().any(|l| l.trim() == "[simurvan-core]") {
        return check_aarch64(host, &conf, now_days);
    }
    let sources = official_sources(&conf);
    let on_archive = !sources.is_empty() && sources.iter().all(|i| i == ARCHIVE);
    let list = host.read(ARCHIVE);
    let servers = has_server(list.as_deref());
    if sources.iter().any(|i| i == ARCHIVE) && !servers {
        return fail(
            ID,
            format!(
                "pacman.conf reads Arch from {ARCHIVE}, which is missing or names no server: pacman cannot sync"
            ),
            "reinstall it: sudo pacman -U the simurvan-snapshot package from https://github.com/simurlabs/pkgs/releases",
        );
    }
    let own = official_with_servers(&conf);
    if !own.is_empty() {
        // pacman-repo sets each section's Include and leaves its other
        // lines as the admin wrote them: the Server lines are theirs to
        // remove.
        let secs = format!("[{}]", own.join("], ["));
        return warn(
            ID,
            format!(
                "Arch's repositories are read from live mirrors, not the tested snapshot: {secs} in /etc/pacman.conf names its own Server"
            ),
            format!(
                "delete the Server lines of {secs} in /etc/pacman.conf (Arch's servers come from {ARCHIVE}), then sudo bash /usr/share/simurvan/bin/pacman-repo /etc/pacman.conf"
            ),
        );
    }
    if !on_archive {
        return warn(
            ID,
            "Arch's repositories are read from live mirrors, not the tested snapshot",
            "let simurvan set them again: sudo bash /usr/share/simurvan/bin/pacman-repo /etc/pacman.conf",
        );
    }
    let Some(date) = list.as_deref().and_then(snapshot_date) else {
        return warn(
            ID,
            format!("{ARCHIVE} names no snapshot date"),
            "sudo simurvan update",
        );
    };
    age_result("Arch", &date, now_days)
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::Status;

    const CONF: &str = "[options]\n# BEGIN simurvan repository\n[simurvan]\nServer = x\n# END simurvan repository\n\n[core]\nInclude = /etc/pacman.d/simurvan-archive\n\n[extra]\nInclude = /etc/pacman.d/simurvan-archive\n";
    const LIST: &str = "# Written by simurvan-snapshot\nServer = https://archive.archlinux.org/repos/2026/11/28/$repo/os/$arch\n";

    fn host(conf: &str, list: Option<&str>) -> Option<(tempfile::TempDir, Host)> {
        let t = tempfile::tempdir().ok()?;
        std::fs::create_dir_all(t.path().join("etc/pacman.d")).ok()?;
        std::fs::write(t.path().join("etc/pacman.conf"), conf).ok()?;
        if let Some(l) = list {
            std::fs::write(t.path().join("etc/pacman.d/simurvan-archive"), l).ok()?;
        }
        let h = Host {
            root: t.path().to_owned(),
            path_dirs: vec![],
            config_path: None,
            config_owner: None,
            arch: simurvan_system::Arch::X86_64,
        };
        Some((t, h))
    }

    fn today() -> i64 {
        days("2026/11/29").unwrap_or(0)
    }

    #[test]
    fn dates() {
        assert_eq!(days("1970/01/01"), Some(0));
        assert_eq!(days("2000/03/01"), Some(11_017));
        assert_eq!(days("2026/13/01"), None);
        assert_eq!(snapshot_date(LIST).as_deref(), Some("2026/11/28"));
    }

    #[test]
    fn on_the_snapshot_passes() {
        let (_t, h) = host(CONF, Some(LIST)).expect("test fixture");
        let r = check(&h, today());
        assert_eq!(r.status, Status::Pass, "{r}");
        assert!(r.summary.contains("2026/11/28"), "{r}");
    }

    #[test]
    fn a_missing_list_fails() {
        let (_t, h) = host(CONF, None).expect("test fixture");
        assert_eq!(check(&h, today()).status, Status::Fail);
        let (_t, h) = host(CONF, Some("# empty\n")).expect("test fixture");
        assert_eq!(check(&h, today()).status, Status::Fail);
    }

    #[test]
    fn live_mirrors_warn() {
        let conf = CONF.replace("/etc/pacman.d/simurvan-archive", "/etc/pacman.d/mirrorlist");
        let (_t, h) = host(&conf, Some(LIST)).expect("test fixture");
        assert_eq!(check(&h, today()).status, Status::Warn);
    }

    /// RC-10: a `Server` line in an Arch section reads live mirrors, whatever
    /// else the section includes.
    #[test]
    fn a_server_beside_the_archive_is_live_mirrors() {
        let conf = CONF.replace(
            "[core]\nInclude = /etc/pacman.d/simurvan-archive\n",
            "[core]\nServer = https://mirror.example/$repo/os/$arch\nInclude = /etc/pacman.d/simurvan-archive\n",
        );
        let (_t, h) = host(&conf, Some(LIST)).expect("test fixture");
        let r = check(&h, today());
        assert_eq!(r.status, Status::Warn, "{r}");
        assert!(r.summary.contains("live mirrors"), "{r}");
        assert!(r.summary.contains("[core]"), "{r}");
        assert!(r.hint.contains("delete the Server lines of [core]"), "{r}");
    }

    /// RC-10: a snapshot dated after today means the clock is behind; no
    /// negative age.
    #[test]
    fn a_snapshot_from_the_future_warns_about_the_clock() {
        let (_t, h) = host(CONF, Some(LIST)).expect("test fixture");
        let r = check(&h, today() - 4);
        assert_eq!(r.status, Status::Warn, "{r}");
        assert!(r.summary.contains("after today"), "{r}");
        assert!(!r.summary.contains('-'), "{r}");
        assert!(r.hint.contains("timedatectl"), "{r}");
        // The snapshot's own day is no warning.
        assert_eq!(check(&h, today() - 1).status, Status::Pass);
    }

    #[test]
    fn an_old_snapshot_warns() {
        let (_t, h) = host(CONF, Some(LIST)).expect("test fixture");
        assert_eq!(check(&h, today() + 60).status, Status::Warn);
    }

    const A64_CONF: &str = "[options]\nArchitecture = aarch64\n# BEGIN simurvan repository\n[simurvan]\nServer = x/testing-aarch64\n\n[simurvan-core]\nInclude = /etc/pacman.d/simurvan-aarch64-core\n\n[simurvan-extra]\nInclude = /etc/pacman.d/simurvan-aarch64-extra\n# END simurvan repository\n\n#aarch64-off: [core]\n#aarch64-off: Include = /etc/pacman.d/mirrorlist\n";

    fn a64_host(conf: &str, core: Option<&str>) -> Option<(tempfile::TempDir, Host)> {
        let (t, h) = host(conf, None)?;
        if let Some(c) = core {
            std::fs::write(t.path().join("etc/pacman.d/simurvan-aarch64-core"), c).ok()?;
        }
        std::fs::write(
            t.path().join("etc/pacman.d/simurvan-aarch64-extra"),
            "Server = https://github.com/simurlabs/pkgs/releases/download/aarch64-extra-2026.11.28\n",
        )
        .ok()?;
        Some((t, h))
    }
    const A64_CORE: &str = "# Written by simurvan-snapshot\nServer = https://github.com/simurlabs/pkgs/releases/download/aarch64-core-2026.11.28\n";

    #[test]
    fn aarch64_dates() {
        assert_eq!(copy_date(A64_CORE).as_deref(), Some("2026/11/28"));
        assert_eq!(copy_date("Server = https://x/testing\n"), None);
    }

    #[test]
    fn aarch64_on_the_copy_passes() {
        let (_t, h) = a64_host(A64_CONF, Some(A64_CORE)).expect("test fixture");
        let r = check(&h, today());
        assert_eq!(r.status, Status::Pass, "{r}");
        assert!(
            r.summary.contains("aarch64") && r.summary.contains("2026/11/28"),
            "{r}"
        );
        assert_eq!(check(&h, today() + 60).status, Status::Warn);
    }

    #[test]
    fn aarch64_a_missing_list_fails() {
        let (_t, h) = a64_host(A64_CONF, None).expect("test fixture");
        assert_eq!(check(&h, today()).status, Status::Fail);
        let (_t, h) = a64_host(A64_CONF, Some("# empty\n")).expect("test fixture");
        assert_eq!(check(&h, today()).status, Status::Fail);
    }

    #[test]
    fn aarch64_an_arch_section_left_on_warns() {
        let conf = format!("{A64_CONF}\n[extra]\nInclude = /etc/pacman.d/mirrorlist\n");
        let (_t, h) = a64_host(&conf, Some(A64_CORE)).expect("test fixture");
        let r = check(&h, today());
        assert_eq!(r.status, Status::Warn, "{r}");
        assert!(r.summary.contains("partial upgrade"), "{r}");
    }

    /// RC-10: an Arch section with its own `Server` is on, too.
    #[test]
    fn aarch64_an_arch_server_left_on_warns() {
        let conf = format!("{A64_CONF}\n[extra]\nServer = https://mirror.example/$repo/os/$arch\n");
        let (_t, h) = a64_host(&conf, Some(A64_CORE)).expect("test fixture");
        let r = check(&h, today());
        assert_eq!(r.status, Status::Warn, "{r}");
        assert!(r.summary.contains("partial upgrade"), "{r}");
    }

    #[test]
    fn aarch64_a_list_not_read_warns() {
        let conf = A64_CONF.replace(
            "Include = /etc/pacman.d/simurvan-aarch64-extra",
            "Server = file:///x",
        );
        let (_t, h) = a64_host(&conf, Some(A64_CORE)).expect("test fixture");
        assert_eq!(check(&h, today()).status, Status::Warn);
    }

    #[test]
    fn machines_without_the_repository_are_not_checked() {
        let (_t, h) =
            host("[core]\nInclude = /etc/pacman.d/mirrorlist\n", None).expect("test fixture");
        assert_eq!(check(&h, today()).status, Status::Pass);
    }
}
