//! The machine's state facts (ADR 0029): a fact that is not true yet is a
//! warning with the command that makes it true; nothing here changes it.

use crate::{CheckResult, Host, pass, warn};
use simurvan_system::state::{self, Status};

pub fn check(host: &Host) -> CheckResult {
    let m = simurvan_system::Machine {
        root: host.root.clone(),
        exec: simurvan_system::System,
    };
    report(&state::check(&m))
}

fn report(facts: &[state::Report]) -> CheckResult {
    let line = |f: &state::Report, why: &str| format!("{} ({why})", f.name);
    let differs: Vec<String> = facts
        .iter()
        .filter_map(|f| match &f.status {
            Status::Differs(why) => Some(line(f, why)),
            _ => None,
        })
        .collect();
    let reboot: Vec<String> = facts
        .iter()
        .filter_map(|f| match &f.status {
            Status::Reboot(why) => Some(line(f, why)),
            _ => None,
        })
        .collect();
    let blocked: Vec<String> = facts
        .iter()
        .filter_map(|f| match &f.status {
            Status::Blocked(why) => Some(line(f, why)),
            _ => None,
        })
        .collect();
    let unchecked: Vec<&str> = facts
        .iter()
        .filter(|f| matches!(f.status, Status::Unchecked(_)))
        .map(|f| f.name)
        .collect();
    let kept = facts
        .iter()
        .filter(|f| matches!(f.status, Status::Kept(_)))
        .count();
    if !differs.is_empty() {
        return warn(
            "state",
            format!("not up to date: {}", differs.join("; ")),
            "sudo simurvan update (it brings them, with a snapshot and undo)",
        );
    }
    if !blocked.is_empty() {
        return warn(
            "state",
            format!("cannot be brought now: {}", blocked.join("; ")),
            "free the room it names; the next sudo simurvan update then brings it",
        );
    }
    if !reboot.is_empty() {
        return warn(
            "state",
            format!("waiting for a reboot: {}", reboot.join("; ")),
            "reboot when convenient",
        );
    }
    let all = facts.len();
    if !unchecked.is_empty() {
        return warn(
            "state",
            format!(
                "not checked: {} (only root can read the EFI partition)",
                unchecked.join(", ")
            ),
            "sudo simurvan doctor checks them",
        );
    }
    if kept == 0 {
        pass("state", format!("all {all} facts hold"))
    } else {
        pass(
            "state",
            format!(
                "{} of {all} facts hold, {kept} kept as the admin set them",
                all - kept
            ),
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Status as Check;

    fn fact(name: &'static str, status: Status) -> state::Report {
        state::Report { name, status }
    }

    #[test]
    fn every_fact_holding_passes() {
        let r = report(&[
            fact("cmdline", Status::Holds),
            fact("fstrim", Status::Holds),
        ]);
        assert_eq!(r.status, Check::Pass);
        assert_eq!(r.summary, "all 2 facts hold");
    }

    #[test]
    fn a_fact_only_root_can_check_is_a_warning_not_a_pass() {
        let r = report(&[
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

    #[test]
    fn a_differing_fact_warns_by_name_with_the_command() {
        let r = report(&[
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
        let r = report(&[fact(
            "cmdline",
            Status::Reboot("fbcon=nodefer after the next boot".into()),
        )]);
        assert_eq!(r.status, Check::Warn);
        assert!(r.summary.starts_with("waiting for a reboot"));
    }

    #[test]
    fn a_blocked_fact_warns_with_what_stops_it() {
        let r = report(&[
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
        let r = report(&[
            fact("cmdline", Status::Holds),
            fact("fstrim", Status::Kept("masked".into())),
        ]);
        assert_eq!(r.status, Check::Pass);
        assert!(r.summary.contains("1 kept"), "{}", r.summary);
    }
}
