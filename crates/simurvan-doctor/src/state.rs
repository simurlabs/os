//! The machine's state facts (ADR 0029): a fact that is not true yet is a
//! warning with the command that makes it true; nothing here changes it.
//! A fact an update skipped is named with its last error, and one that
//! failed [`pending::ESCALATE_AFTER`] times fails the check: it will not
//! come by itself (ADR 0131).

use crate::{CheckResult, Host, fail, pass, warn};
use simurvan_system::pending::{self, Pending};
use simurvan_system::state::{self, Status};

pub fn check(host: &Host) -> CheckResult {
    let m = host.machine();
    report(&state::check(&m), &pending::read(&m))
}

/// Each kind of open fact, in the order it matters: what it is called and
/// what to do about it.
const KINDS: [(&str, &str); 4] = [
    (
        "not up to date",
        "sudo simurvan update (it brings them, with a snapshot and undo)",
    ),
    (
        "cannot be brought now",
        "free the room it names; the next sudo simurvan update then brings it",
    ),
    ("waiting for a reboot", "reboot when convenient"),
    ("not checked", "sudo simurvan doctor checks them"),
];

/// A fact's kind in [`KINDS`] and the reason it gives; `None` when it
/// holds or the admin keeps it.
fn open(status: &Status) -> Option<(usize, &str)> {
    match status {
        Status::Differs(why) => Some((0, why)),
        Status::Blocked(why) => Some((1, why)),
        Status::Reboot(why) => Some((2, why)),
        Status::Unchecked(why) => Some((3, why)),
        Status::Holds | Status::Kept(_) => None,
    }
}

fn report(facts: &[state::Report], skipped: &[Pending]) -> CheckResult {
    // Every kind present is said, each fact with its own reason: one kind
    // never hides another.
    let mut said = Vec::new();
    let mut hints = Vec::new();
    for (k, (what, hint)) in KINDS.iter().enumerate() {
        let lines: Vec<String> = facts
            .iter()
            .filter_map(|f| match open(&f.status) {
                Some((kind, why)) if kind == k => Some(format!("{} ({why})", f.name)),
                _ => None,
            })
            .collect();
        if !lines.is_empty() {
            said.push(format!("{what}: {}", lines.join("; ")));
            hints.push(*hint);
        }
    }
    // Only what still does not hold: a record left from before says
    // nothing about a fact that holds now.
    let skipped: Vec<&Pending> = skipped
        .iter()
        .filter(|p| {
            facts.iter().any(|f| {
                f.name == p.fact && matches!(f.status, Status::Differs(_) | Status::Blocked(_))
            })
        })
        .collect();
    if !skipped.is_empty() {
        said.push(format!(
            "skipped by an update: {}",
            skipped
                .iter()
                .map(|p| p.text())
                .collect::<Vec<_>>()
                .join("; ")
        ));
        hints.push(
            "the last error says what stops it; once that is fixed, sudo simurvan update --state-only brings it now",
        );
    }
    if skipped.iter().any(|p| p.escalated()) {
        return fail("state", said.join("; also "), hints.join("; "));
    }
    if !said.is_empty() {
        return warn("state", said.join("; also "), hints.join("; "));
    }
    let all = facts.len();
    let kept = facts
        .iter()
        .filter(|f| matches!(f.status, Status::Kept(_)))
        .count();
    if kept == 0 {
        return pass("state", format!("all {all} facts hold"));
    }
    // What this machine has otherwise than a fresh install, by its name
    // (ADR 0222): a base package removed, a unit disabled, a file edited
    // on purpose is kept, never silent.
    let differs: Vec<String> = facts
        .iter()
        .filter_map(|f| match &f.status {
            Status::Kept(why) if BASELINE.contains(&f.name) => Some(format!("{} ({why})", f.name)),
            _ => None,
        })
        .collect();
    let mut said = format!(
        "{} of {all} facts hold, {kept} kept as the admin set them",
        all - kept
    );
    if !differs.is_empty() {
        said = format!("{said}; {}", differs.join("; "));
    }
    pass("state", said)
}

/// The facts that hold a machine to a fresh install (ADR 0222): kept ones
/// are named with what differs.
const BASELINE: [&str; 3] = ["packages", "units", "configs"];

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Status as Check;

    fn report_now(facts: &[state::Report]) -> CheckResult {
        report(facts, &[])
    }

    fn fact(name: &'static str, status: Status) -> state::Report {
        state::Report {
            name,
            status,
            critical: false,
        }
    }

    fn skipped(fact: &str, attempts: u32) -> Pending {
        Pending {
            fact: fact.into(),
            attempts,
            first: 1,
            last: 2,
            why: "mkinitcpio failed".into(),
        }
    }

    /// ADR 0131: a fact an update skipped is named with its last error,
    /// and after repeated failures the check fails instead of warning.
    #[test]
    fn a_skipped_fact_is_named_and_fails_the_check_once_it_keeps_failing() {
        let open = [fact("fallback", Status::Differs("no image".into()))];
        let r = report(&open, &[skipped("fallback", 1)]);
        assert_eq!(r.status, Check::Warn);
        assert!(
            r.summary
                .contains("skipped by an update: fallback could not be brought 1 time(s)")
                && r.summary.contains("mkinitcpio failed"),
            "{}",
            r.summary
        );
        let r = report(&open, &[skipped("fallback", pending::ESCALATE_AFTER)]);
        assert_eq!(r.status, Check::Fail);
        // A record for a fact that holds now says nothing.
        let r = report(
            &[fact("fallback", Status::Holds)],
            &[skipped("fallback", 9)],
        );
        assert_eq!(r.status, Check::Pass);
    }

    /// ADR 0222: what differs from a fresh install on purpose (a base
    /// package removed) passes, and is named.
    #[test]
    fn a_difference_from_a_fresh_install_is_named() {
        let r = report_now(&[
            fact("fstrim", Status::Holds),
            fact(
                "packages",
                Status::Kept(
                    "differs from a fresh install: removed on this machine, not put back: fzf"
                        .into(),
                ),
            ),
        ]);
        assert_eq!(r.status, Check::Pass);
        assert!(
            r.summary.contains("packages (differs from a fresh install: removed on this machine, not put back: fzf)"),
            "{}",
            r.summary
        );
    }

    #[test]
    fn every_fact_holding_passes() {
        let r = report_now(&[
            fact("cmdline", Status::Holds),
            fact("fstrim", Status::Holds),
        ]);
        assert_eq!(r.status, Check::Pass);
        assert_eq!(r.summary, "all 2 facts hold");
    }

    #[test]
    fn a_fact_only_root_can_check_is_a_warning_not_a_pass() {
        let r = report_now(&[
            fact(
                "cmdline",
                Status::Unchecked("only root can read /boot".into()),
            ),
            fact("fstrim", Status::Holds),
        ]);
        assert_eq!(r.status, Check::Warn);
        assert!(r.summary.contains("not checked: cmdline"), "{}", r.summary);
        assert!(r.hint.contains("sudo simurvan doctor"), "{}", r.hint);
    }

    /// RC-6: the reason the fact itself gives is said, not a fixed one.
    #[test]
    fn an_unchecked_fact_says_its_own_reason() {
        let r = report_now(&[fact(
            "cmdline",
            Status::Unchecked("only root can read /boot".into()),
        )]);
        assert_eq!(r.status, Check::Warn);
        assert!(
            r.summary
                .contains("not checked: cmdline (only root can read /boot)"),
            "{}",
            r.summary
        );
        assert!(!r.summary.contains("EFI partition"), "{}", r.summary);
    }

    /// RC-6: every kind of open fact is said, each with what to do; one
    /// kind does not hide another.
    #[test]
    fn every_kind_of_open_fact_is_said_together() {
        let r = report_now(&[
            fact("cmdline", Status::Differs("lacks fbcon=nodefer".into())),
            fact(
                "fallback",
                Status::Blocked("no room on the EFI partition".into()),
            ),
            fact("modules", Status::Reboot("after the next boot".into())),
            fact(
                "limine",
                Status::Unchecked("only root can read /boot".into()),
            ),
            fact("fstrim", Status::Holds),
        ]);
        assert_eq!(r.status, Check::Warn);
        for want in [
            "not up to date: cmdline (lacks fbcon=nodefer)",
            "cannot be brought now: fallback (no room on the EFI partition)",
            "waiting for a reboot: modules (after the next boot)",
            "not checked: limine (only root can read /boot)",
        ] {
            assert!(r.summary.contains(want), "{want}: {}", r.summary);
        }
        for want in [
            "sudo simurvan update",
            "free the room it names",
            "reboot when convenient",
            "sudo simurvan doctor checks them",
        ] {
            assert!(r.hint.contains(want), "{want}: {}", r.hint);
        }
    }

    #[test]
    fn a_differing_fact_warns_by_name_with_the_command() {
        let r = report_now(&[
            fact(
                "cmdline",
                Status::Differs("simurvan lacks fbcon=nodefer".into()),
            ),
            fact("fstrim", Status::Holds),
        ]);
        assert_eq!(r.status, Check::Warn);
        assert!(
            r.summary.contains("cmdline (simurvan lacks fbcon=nodefer)"),
            "{}",
            r.summary
        );
        assert!(r.hint.contains("simurvan update"));
    }

    #[test]
    fn waiting_for_a_reboot_says_so() {
        let r = report_now(&[fact(
            "cmdline",
            Status::Reboot("fbcon=nodefer after the next boot".into()),
        )]);
        assert_eq!(r.status, Check::Warn);
        assert!(r.summary.starts_with("waiting for a reboot"));
    }

    #[test]
    fn a_blocked_fact_warns_with_what_stops_it() {
        let r = report_now(&[
            fact("cmdline", Status::Holds),
            fact(
                "fallback",
                Status::Blocked("no room on the EFI partition".into()),
            ),
        ]);
        assert_eq!(r.status, Check::Warn);
        assert!(
            r.summary
                .contains("cannot be brought now: fallback (no room on the EFI partition)"),
            "{}",
            r.summary
        );
    }

    #[test]
    fn the_admins_choice_passes_and_is_counted() {
        let r = report_now(&[
            fact("cmdline", Status::Holds),
            fact("fstrim", Status::Kept("masked".into())),
        ]);
        assert_eq!(r.status, Check::Pass);
        assert!(r.summary.contains("1 kept"), "{}", r.summary);
    }
}
