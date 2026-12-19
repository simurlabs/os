//! `repo-key`: the key that signs the simurvan repository is still valid.
//!
//! pacman refuses a repository whose key has expired (`SigLevel = Required
//! DatabaseRequired`), and then no update reaches the machine, Arch's
//! included: `pacman -Syu` stops at the database. The simurvan-keyring
//! package records when its key expires (`simurvan.expires`: seconds since
//! 1970, or `never`); this check warns 90 days ahead and fails once it has
//! passed. An empty record is what an interrupted write leaves, not a key
//! that never expires: it is said as unreadable. A machine that does not
//! use the simurvan repository is not checked.

use crate::{CheckResult, Host, fail, pass, warn};

const ID: &str = "repo-key";
const EXPIRES: &str = "/usr/share/pacman/keyrings/simurvan.expires";
const WARN_DAYS: u64 = 90;
/// What the keyring package writes for a key with no expiry date.
const NEVER: &str = "never";

/// Whether pacman.conf has the `[simurvan]` repository.
fn uses_repo(host: &Host) -> bool {
    host.read("/etc/pacman.conf")
        .is_some_and(|c| c.lines().any(|l| l.trim() == "[simurvan]"))
}

/// `YYYY-MM-DD` (UTC) for seconds since 1970.
fn date(secs: u64) -> String {
    // Howard Hinnant's civil_from_days.
    let z = i64::try_from(secs / 86_400).unwrap_or(0) + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = yoe + era * 400 + i64::from(m <= 2);
    format!("{y:04}-{m:02}-{d:02}")
}

pub(crate) fn check(host: &Host, now: u64) -> CheckResult {
    if !uses_repo(host) {
        return pass(
            ID,
            "the simurvan repository is not in pacman.conf; nothing to check",
        );
    }
    let Some(text) = host.read(EXPIRES) else {
        return warn(
            ID,
            "cannot tell when the repository key expires (no simurvan.expires)",
            "update the keyring: sudo pacman -Sy simurvan-keyring",
        );
    };
    let text = text.trim();
    if text == NEVER {
        return pass(ID, "the repository key does not expire");
    }
    if text.is_empty() {
        return warn(
            ID,
            format!("cannot tell when the repository key expires ({EXPIRES} is empty)"),
            "reinstall the keyring: sudo pacman -S simurvan-keyring",
        );
    }
    let Ok(expires) = text.parse::<u64>() else {
        return warn(
            ID,
            format!("{EXPIRES} is not a time: {text}"),
            "reinstall the keyring: sudo pacman -S simurvan-keyring",
        );
    };
    let when = date(expires);
    if expires <= now {
        return fail(
            ID,
            format!(
                "the repository key expired on {when}: pacman refuses the simurvan repository, so no update can install"
            ),
            "install a newer simurvan-keyring from https://github.com/simurlabs/pkgs/releases (pacman -U), then update",
        );
    }
    let days = (expires - now) / 86_400;
    if days < WARN_DAYS {
        return warn(
            ID,
            format!("the repository key expires on {when}, in {days} days"),
            "update now so the renewed keyring arrives in time: sudo simurvan update",
        );
    }
    pass(
        ID,
        format!("the repository key is valid until {when} ({days} days)"),
    )
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::Status;

    const DAY: u64 = 86_400;
    // 2028-11-27, when the real key expires.
    const EXP: u64 = 1_858_921_609;

    fn host(conf: Option<&str>, expires: Option<&str>) -> Option<(tempfile::TempDir, Host)> {
        let t = tempfile::tempdir().ok()?;
        if let Some(c) = conf {
            std::fs::create_dir_all(t.path().join("etc")).ok()?;
            std::fs::write(t.path().join("etc/pacman.conf"), c).ok()?;
        }
        if let Some(e) = expires {
            let d = t.path().join("usr/share/pacman/keyrings");
            std::fs::create_dir_all(&d).ok()?;
            std::fs::write(d.join("simurvan.expires"), e).ok()?;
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

    const CONF: &str = "[options]\n\n# BEGIN simurvan repository\n[simurvan]\nServer = x\n# END simurvan repository\n\n[core]\n";

    #[test]
    fn formats_dates() {
        assert_eq!(date(0), "1970-01-01");
        assert_eq!(date(EXP), "2028-11-27");
        assert_eq!(date(951_782_400), "2000-02-29");
    }

    #[test]
    fn valid_key_passes_with_its_date() {
        let (_t, h) = host(Some(CONF), Some("1858921609\n")).expect("test fixture");
        let r = check(&h, EXP - 400 * DAY);
        assert_eq!(r.status, Status::Pass, "{r}");
        assert!(r.summary.contains("2028-11-27"), "{r}");
    }

    #[test]
    fn warns_within_ninety_days() {
        let (_t, h) = host(Some(CONF), Some("1858921609")).expect("test fixture");
        let r = check(&h, EXP - 30 * DAY);
        assert_eq!(r.status, Status::Warn, "{r}");
        assert!(r.summary.contains("in 30 days"), "{r}");
    }

    #[test]
    fn fails_once_expired() {
        let (_t, h) = host(Some(CONF), Some("1858921609")).expect("test fixture");
        assert_eq!(check(&h, EXP).status, Status::Fail);
        assert_eq!(check(&h, EXP + DAY).status, Status::Fail);
    }

    #[test]
    fn a_key_without_expiry_passes() {
        let (_t, h) = host(Some(CONF), Some("never\n")).expect("test fixture");
        let r = check(&h, EXP);
        assert_eq!(r.status, Status::Pass, "{r}");
        assert!(r.summary.contains("does not expire"), "{r}");
    }

    /// An empty record is what a write cut off leaves (a power cut during
    /// a keyring upgrade); it used to pass as "does not expire" even with
    /// the key about to expire. It is unreadable: a warning, with the way
    /// to write it again.
    #[test]
    fn an_empty_record_warns_not_never_expires() {
        for empty in ["", "\n", "  \n"] {
            let (_t, h) = host(Some(CONF), Some(empty)).expect("test fixture");
            let r = check(&h, EXP - DAY);
            assert_eq!(r.status, Status::Warn, "{empty:?}: {r}");
            assert!(r.summary.contains("is empty"), "{r}");
            assert!(r.hint.contains("pacman -S simurvan-keyring"), "{r}");
        }
    }

    #[test]
    fn missing_or_garbled_record_warns() {
        let (_t, h) = host(Some(CONF), None).expect("test fixture");
        assert_eq!(check(&h, 0).status, Status::Warn);
        let (_t, h) = host(Some(CONF), Some("soon")).expect("test fixture");
        assert_eq!(check(&h, 0).status, Status::Warn);
    }

    #[test]
    fn machines_without_the_repository_are_not_checked() {
        let (_t, h) = host(Some("[options]\n[core]\n"), None).expect("test fixture");
        assert_eq!(check(&h, EXP + DAY).status, Status::Pass);
        let (_t, h) = host(None, None).expect("test fixture");
        assert_eq!(check(&h, EXP + DAY).status, Status::Pass);
    }
}
