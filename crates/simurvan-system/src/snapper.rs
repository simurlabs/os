//! snapper, for the `root` config.
//!
//! Always `--no-dbus`: simurvan runs these as root, in a known order, and
//! must not depend on snapperd being up during an upgrade that may be
//! replacing it.

use crate::{Error, Exec};

const BASE: [&str; 3] = ["--no-dbus", "-c", "root"];

fn snapper<E: Exec>(exec: &E, args: &[&str]) -> Result<String, Error> {
    let all: Vec<&str> = BASE.iter().copied().chain(args.iter().copied()).collect();
    exec.output("snapper", &all)
}

fn number(out: &str) -> Result<u32, Error> {
    out.trim()
        .parse()
        .map_err(|_| Error::Invalid(format!("snapper printed {out:?}, not a snapshot number")))
}

/// The description of the pair `simurvan update` takes around its pacman
/// run. [`prune`] counts updates by these pre snapshots.
pub const UPDATE: &str = "simurvan update";

/// The start every description of simurvan's own pairs shares: an update
/// (`simurvan update`, `simurvan update (interrupted)`), the Arch snapshot
/// package's pair (`simurvan update: newer Arch snapshot`) and the boot
/// loader move's (`simurvan boot migrate: install limine`). [`prune`]
/// deletes only snapshots whose description starts with it.
const OWN: &str = "simurvan ";

/// Create a pre snapshot, marked `important=yes`.
///
/// It has no cleanup algorithm: snapper's number cleanup (its timer, or
/// `cleanup number`) applies the limits in `/etc/snapper/configs/root`,
/// which are the admin's, and would delete update snapshots before
/// `update.keep_snapshots` says so. [`prune`] deletes them instead
/// (audit SY-14, ADR 0103).
///
/// # Errors
///
/// Fails when snapper fails.
pub fn create_pre<E: Exec>(exec: &E, description: &str) -> Result<u32, Error> {
    number(&snapper(
        exec,
        &[
            "create",
            "--type",
            "pre",
            "--print-number",
            "--userdata",
            "important=yes",
            "--description",
            description,
        ],
    )?)
}

/// Create the post snapshot paired with `pre`, marked `important=yes` and,
/// like [`create_pre`], with no cleanup algorithm.
///
/// # Errors
///
/// Fails when snapper fails.
pub fn create_post<E: Exec>(exec: &E, pre: u32, description: &str) -> Result<u32, Error> {
    let pre = pre.to_string();
    number(&snapper(
        exec,
        &[
            "create",
            "--type",
            "post",
            "--pre-number",
            &pre,
            "--print-number",
            "--userdata",
            "important=yes",
            "--description",
            description,
        ],
    )?)
}

/// Whether anything changed between two snapshots.
///
/// # Errors
///
/// Fails when snapper fails.
pub fn changed<E: Exec>(exec: &E, a: u32, b: u32) -> Result<bool, Error> {
    let range = format!("{a}..{b}");
    Ok(!snapper(exec, &["status", &range])?.trim().is_empty())
}

/// The paths `snapper status a..b` lists as changed between two snapshots
/// (`b` = 0: the live system). Each line is the status flags, a space, then
/// the path.
///
/// # Errors
///
/// Fails when snapper fails.
pub fn changed_paths<E: Exec>(exec: &E, a: u32, b: u32) -> Result<Vec<String>, Error> {
    let range = format!("{a}..{b}");
    Ok(snapper(exec, &["status", &range])?
        .lines()
        .filter_map(|l| l.split_once(' ').map(|(_, path)| path.to_owned()))
        .collect())
}

/// Undo, in the live root, every change made between two snapshots.
///
/// # Errors
///
/// Fails when snapper fails.
pub fn undochange<E: Exec>(exec: &E, a: u32, b: u32) -> Result<(), Error> {
    let range = format!("{a}..{b}");
    snapper(exec, &["undochange", &range]).map(drop)
}

/// Delete simurvan's own snapshots older than the newest `keep` updates,
/// then run snapper's number cleanup to the limits in its own config.
///
/// `keep` counts updates, not snapshots (`update.keep_snapshots`): an
/// update is its pre and post snapshot, together with the pairs simurvan
/// took since the update before it (the Arch snapshot package's, the boot
/// loader move's). At least the newest update is kept, whatever `keep`
/// says, so the update that just finished always has its way back. `None`
/// deletes none of them (ADR 0096: a root service with no usable machine
/// system.toml asks for no retention).
///
/// snapper's config is never written: `NUMBER_LIMIT` and
/// `NUMBER_LIMIT_IMPORTANT` stay what the admin set, and apply to the
/// snapshots others take (snap-pac, by hand) as they did before
/// (audit SY-14, ADR 0103).
///
/// # Errors
///
/// Fails when snapper fails or `snapper list` prints something unexpected.
pub fn prune<E: Exec>(exec: &E, keep: Option<u32>) -> Result<(), Error> {
    if let Some(keep) = keep {
        delete(exec, &older_than_the_kept_updates(&list(exec)?, keep))?;
    }
    snapper(exec, &["cleanup", "number"]).map(drop)
}

/// Delete the snapshots `numbers`, in one `snapper delete`; none, nothing.
///
/// # Errors
///
/// Fails when snapper fails.
pub fn delete<E: Exec>(exec: &E, numbers: &[u32]) -> Result<(), Error> {
    if numbers.is_empty() {
        return Ok(());
    }
    let numbers: Vec<String> = numbers.iter().map(u32::to_string).collect();
    let args: Vec<&str> = std::iter::once("delete")
        .chain(numbers.iter().map(String::as_str))
        .collect();
    snapper(exec, &args).map(drop)
}

/// The numbers of simurvan's own snapshots that belong to updates older
/// than the newest `keep` (at least one), oldest first.
///
/// An update is a pre snapshot with its post: a pre alone is an update
/// that stopped before pacman, and counting it would push real rollback
/// points out (audit RX-SY-8). snapper numbers snapshots in the order it
/// takes them, so the pre snapshot of the oldest update to delete is the
/// boundary: each of simurvan's pre snapshots at or below it goes, a lone
/// one too, with every post whose pre does. The pairs taken just before a
/// kept update (above the boundary) stay with it. Snapshots others took,
/// and the snapshot of the system as installed, are never in the list.
fn older_than_the_kept_updates(snaps: &[Snapshot], keep: u32) -> Vec<u32> {
    let has_post = |pre: u32| {
        snaps
            .iter()
            .any(|s| s.kind == "post" && s.pre_number == Some(pre))
    };
    let mut updates: Vec<u32> = snaps
        .iter()
        .filter(|s| s.kind == "pre" && s.description == UPDATE && has_post(s.number))
        .map(|s| s.number)
        .collect();
    updates.sort_unstable_by(|a, b| b.cmp(a));
    let kept = usize::try_from(keep.max(1)).unwrap_or(usize::MAX);
    let Some(&boundary) = updates.get(kept) else {
        return Vec::new();
    };
    let mut older: Vec<u32> = snaps
        .iter()
        .filter(|s| s.description.starts_with(OWN))
        .filter(|s| match s.kind.as_str() {
            "pre" => s.number <= boundary,
            "post" => s.pre_number.is_some_and(|pre| pre <= boundary),
            _ => false,
        })
        .map(|s| s.number)
        .collect();
    older.sort_unstable();
    older
}

/// One snapshot as `snapper list` describes it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Snapshot {
    pub number: u32,
    /// `single`, `pre` or `post`.
    pub kind: String,
    pub pre_number: Option<u32>,
    pub date: String,
    pub description: String,
    pub important: bool,
}

/// Parse `snapper --jsonout -c root list`. Snapshot 0 (the live system) is
/// left out. Unknown or missing fields are tolerated.
///
/// # Errors
///
/// Fails when the text is not snapper's JSON.
pub fn parse_list(json: &str) -> Result<Vec<Snapshot>, Error> {
    let v: serde_json::Value = serde_json::from_str(json)
        .map_err(|e| Error::Invalid(format!("snapper list is not JSON: {e}")))?;
    let arr = v
        .get("root")
        .and_then(serde_json::Value::as_array)
        .ok_or_else(|| Error::Invalid("snapper list has no `root` config".into()))?;
    let num = |x: Option<&serde_json::Value>| {
        x.and_then(serde_json::Value::as_u64)
            .and_then(|n| u32::try_from(n).ok())
    };
    let text = |x: Option<&serde_json::Value>| {
        x.and_then(serde_json::Value::as_str)
            .unwrap_or("")
            .to_owned()
    };
    Ok(arr
        .iter()
        .filter_map(|s| {
            let number = num(s.get("number"))?;
            (number != 0).then(|| Snapshot {
                number,
                kind: text(s.get("type")),
                pre_number: num(s.get("pre-number")),
                date: text(s.get("date")),
                description: text(s.get("description")),
                important: s
                    .get("userdata")
                    .and_then(|u| u.get("important"))
                    .and_then(serde_json::Value::as_str)
                    == Some("yes"),
            })
        })
        .collect())
}

/// The description of the snapshot the installer takes of `/` once the new
/// system is verified: the system as installed, never cleaned up
/// (no cleanup algorithm), what `simurvan rollback --factory` goes back to.
pub const FACTORY: &str = "Simurvan as installed";

/// The newest snapshot of the system as installed.
pub fn factory(snaps: &[Snapshot]) -> Option<u32> {
    snaps
        .iter()
        .filter(|s| s.description == FACTORY)
        .map(|s| s.number)
        .max()
}

/// Every snapshot of `/`, oldest first.
///
/// # Errors
///
/// Fails when snapper fails or prints something unexpected.
pub fn list<E: Exec>(exec: &E) -> Result<Vec<Snapshot>, Error> {
    let out = exec.output("snapper", &["--no-dbus", "--jsonout", "-c", "root", "list"])?;
    parse_list(&out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fake::Script;

    fn snap(number: u32, kind: &str, pre_number: Option<u32>) -> Snapshot {
        Snapshot {
            number,
            kind: kind.into(),
            pre_number,
            date: String::new(),
            description: UPDATE.into(),
            important: false,
        }
    }

    #[test]
    fn a_pre_snapshot_without_its_post_is_not_counted_as_an_update() {
        // Two updates (2/3, 4/5) between pre snapshots of updates that
        // stopped before pacman (1, 6, 7): keeping two updates keeps both
        // pairs (audit RX-SY-8).
        let snaps = [
            snap(1, "pre", None),
            snap(2, "pre", None),
            snap(3, "post", Some(2)),
            snap(4, "pre", None),
            snap(5, "post", Some(4)),
            snap(6, "pre", None),
            snap(7, "pre", None),
        ];
        assert_eq!(older_than_the_kept_updates(&snaps, 2), Vec::<u32>::new());
        // One kept: the older pair goes, and the lone pre before it.
        assert_eq!(older_than_the_kept_updates(&snaps, 1), [1, 2, 3]);
    }

    #[test]
    fn create_pair_and_parse_numbers() {
        let s = Script::default()
            .out("snapper --no-dbus -c root create --type pre --print-number --userdata important=yes --description simurvan update", "41\n")
            .out("snapper --no-dbus -c root create --type post --pre-number 41 --print-number --userdata important=yes --description simurvan update", "42\n")
            .out("snapper --no-dbus -c root create --type pre --print-number --userdata important=yes --description x", "oops");
        assert_eq!(create_pre(&s, "simurvan update").ok(), Some(41));
        assert_eq!(create_post(&s, 41, "simurvan update").ok(), Some(42));
        assert!(create_pre(&s, "x").is_err());
        assert!(s.done());
    }

    /// ADR 0096: with no retention asked for, none of simurvan's snapshots
    /// is deleted and snapper's config is left as it is (a root service
    /// must not apply the default); snapper cleans up to its own limits.
    #[test]
    fn prune_without_a_limit_only_cleans_up() {
        let s = Script::default().out("snapper --no-dbus -c root cleanup number", "");
        assert!(prune(&s, None).is_ok());
        assert!(s.done(), "{:?}", s.seen());
    }

    const LIST: &str = "snapper --no-dbus --jsonout -c root list";

    /// Three updates, the oldest two with the Arch snapshot package's pair
    /// before them, one with an interrupted post, a boot loader move, and
    /// snapshots simurvan did not take: snap-pac's, a timeline one, the
    /// system as installed.
    const THREE_UPDATES: &str = r#"{"root":[
        {"number":0,"type":"single","description":"current"},
        {"number":1,"type":"single","description":"Simurvan as installed"},
        {"number":2,"type":"pre","description":"pacman -S htop","userdata":{"important":"no"}},
        {"number":3,"type":"post","pre-number":2,"description":"htop"},
        {"number":4,"type":"pre","description":"simurvan update: newer Arch snapshot","userdata":{"important":"yes"}},
        {"number":5,"type":"post","pre-number":4,"description":"simurvan update: newer Arch snapshot","userdata":{"important":"yes"}},
        {"number":6,"type":"pre","description":"simurvan update","userdata":{"important":"yes"}},
        {"number":7,"type":"post","pre-number":6,"description":"simurvan update (interrupted)","userdata":{"important":"yes"}},
        {"number":8,"type":"single","description":"timeline"},
        {"number":9,"type":"pre","description":"simurvan boot migrate: install limine","userdata":{"important":"yes"}},
        {"number":10,"type":"post","pre-number":9,"description":"simurvan boot migrate: install limine","userdata":{"important":"yes"}},
        {"number":11,"type":"pre","description":"simurvan update: newer Arch snapshot","userdata":{"important":"yes"}},
        {"number":12,"type":"post","pre-number":11,"description":"simurvan update: newer Arch snapshot","userdata":{"important":"yes"}},
        {"number":13,"type":"pre","description":"simurvan update","userdata":{"important":"yes"}},
        {"number":14,"type":"post","pre-number":13,"description":"simurvan update","userdata":{"important":"yes"}},
        {"number":15,"type":"pre","description":"simurvan update","userdata":{"important":"yes"}},
        {"number":16,"type":"post","pre-number":15,"description":"simurvan update","userdata":{"important":"yes"}}
    ]}"#;

    /// Audit SY-14: `keep_snapshots = 2` keeps two updates (with the pairs
    /// taken just before each), not two snapshots, deletes simurvan's older
    /// ones by number, and never rewrites the admin's `NUMBER_LIMIT`s.
    #[test]
    fn prune_keeps_the_newest_updates_and_leaves_snappers_limits_alone() {
        let s = Script::default()
            .out(LIST, THREE_UPDATES)
            .out("snapper --no-dbus -c root delete 4 5 6 7", "")
            .out("snapper --no-dbus -c root cleanup number", "");
        assert!(prune(&s, Some(2)).is_ok());
        assert!(s.done(), "{:?}", s.seen());
        assert!(
            !s.seen().iter().any(|c| c.contains("set-config")),
            "{:?}",
            s.seen()
        );
    }

    #[test]
    fn prune_deletes_nothing_while_there_are_no_more_updates_than_kept() {
        let s = Script::default()
            .out(LIST, THREE_UPDATES)
            .out("snapper --no-dbus -c root cleanup number", "");
        assert!(prune(&s, Some(3)).is_ok());
        assert!(s.done(), "{:?}", s.seen());
    }

    /// A retention of 0 (only reachable through the library) still keeps
    /// the update that just finished, so it always has its way back.
    #[test]
    fn prune_always_keeps_the_newest_update() {
        let s = Script::default()
            .out(LIST, THREE_UPDATES)
            .out(
                "snapper --no-dbus -c root delete 4 5 6 7 9 10 11 12 13 14",
                "",
            )
            .out("snapper --no-dbus -c root cleanup number", "");
        assert!(prune(&s, Some(0)).is_ok());
        assert!(s.done(), "{:?}", s.seen());
    }

    #[test]
    fn prune_stops_when_snapper_cannot_delete() {
        let s = Script::default()
            .out(LIST, THREE_UPDATES)
            .fail("snapper --no-dbus -c root delete 4 5 6 7", "busy");
        assert!(prune(&s, Some(2)).is_err());
        assert!(s.done(), "{:?}", s.seen());
    }

    #[test]
    fn status_empty_means_unchanged() {
        let s = Script::default()
            .out("snapper --no-dbus -c root status 1..2", "\n")
            .out(
                "snapper --no-dbus -c root status 1..2",
                "c..... /usr/bin/ls\n",
            );
        assert_eq!(changed(&s, 1, 2).ok(), Some(false));
        assert_eq!(changed(&s, 1, 2).ok(), Some(true));
    }

    #[test]
    fn status_lines_are_read_as_their_paths() {
        let s = Script::default().out(
            "snapper --no-dbus -c root status 60..0",
            "c..... /usr/lib/modules\n+..... /var/lib/pacman/local/linux-6.18-1\n-..... /opt/a b\n",
        );
        assert_eq!(
            changed_paths(&s, 60, 0).ok(),
            Some(vec![
                "/usr/lib/modules".to_owned(),
                "/var/lib/pacman/local/linux-6.18-1".to_owned(),
                "/opt/a b".to_owned(),
            ])
        );
    }

    #[test]
    fn parses_list_json() {
        let json = r#"{"root":[
            {"subvolume":"/","number":0,"default":false,"active":true,"type":"single","pre-number":null,"date":"","user":"root","cleanup":"","description":"current","userdata":null},
            {"number":7,"type":"pre","pre-number":null,"date":"2026-11-27 10:00:00","cleanup":"number","description":"simurvan update","userdata":{"important":"yes"}},
            {"number":8,"type":"post","pre-number":7,"date":"2026-11-27 10:03:12","description":"simurvan update","userdata":{"important":"yes"}},
            {"number":9,"type":"single","date":"2026-11-27 11:00:00","description":"timeline","userdata":null}
        ]}"#;
        let l = parse_list(json).unwrap_or_default();
        assert_eq!(l.len(), 3);
        assert_eq!(l[0].number, 7);
        assert!(l[0].important);
        assert_eq!(l[1].pre_number, Some(7));
        assert!(!l[2].important);
        assert!(parse_list("not json").is_err());
        assert!(parse_list("{}").is_err());
    }

    #[test]
    fn the_factory_snapshot_is_found_by_its_description() {
        let snaps = parse_list(
            r#"{"root":[
            {"number":0,"type":"single","description":"current"},
            {"number":1,"type":"single","description":"Simurvan as installed","cleanup":""},
            {"number":2,"type":"pre","description":"simurvan update","cleanup":"number"}
        ]}"#,
        )
        .unwrap_or_default();
        assert_eq!(factory(&snaps), Some(1));
        assert_eq!(factory(&snaps[1..]), None);
    }
}
