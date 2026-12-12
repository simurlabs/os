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

/// Create a pre snapshot. Marked `important=yes`, so number cleanup keeps
/// it under `NUMBER_LIMIT_IMPORTANT`.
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
            "--cleanup-algorithm",
            "number",
            "--userdata",
            "important=yes",
            "--description",
            description,
        ],
    )?)
}

/// Create the post snapshot paired with `pre`.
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
            "--cleanup-algorithm",
            "number",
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

/// Undo, in the live root, every change made between two snapshots.
///
/// # Errors
///
/// Fails when snapper fails.
pub fn undochange<E: Exec>(exec: &E, a: u32, b: u32) -> Result<(), Error> {
    let range = format!("{a}..{b}");
    snapper(exec, &["undochange", &range]).map(drop)
}

/// Keep at most `keep` numbered snapshots (important ones included), then
/// delete the rest now. `None` leaves snapper's limit as it is and only
/// cleans up to it (ADR 0096).
///
/// # Errors
///
/// Fails when snapper fails.
pub fn prune<E: Exec>(exec: &E, keep: Option<u32>) -> Result<(), Error> {
    if let Some(keep) = keep {
        let limit = format!("NUMBER_LIMIT={keep}");
        let important = format!("NUMBER_LIMIT_IMPORTANT={keep}");
        snapper(exec, &["set-config", &limit, &important])?;
    }
    snapper(exec, &["cleanup", "number"]).map(drop)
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

    #[test]
    fn create_pair_and_parse_numbers() {
        let s = Script::default()
            .out("snapper --no-dbus -c root create --type pre --print-number --cleanup-algorithm number --userdata important=yes --description simurvan update", "41\n")
            .out("snapper --no-dbus -c root create --type post --pre-number 41 --print-number --cleanup-algorithm number --userdata important=yes --description simurvan update", "42\n")
            .out("snapper --no-dbus -c root create --type pre --print-number --cleanup-algorithm number --userdata important=yes --description x", "oops");
        assert_eq!(create_pre(&s, "simurvan update").ok(), Some(41));
        assert_eq!(create_post(&s, 41, "simurvan update").ok(), Some(42));
        assert!(create_pre(&s, "x").is_err());
        assert!(s.done());
    }

    /// ADR 0096: with no retention asked for, snapper's limit is left as
    /// it is (a root service must not set it to the default).
    #[test]
    fn prune_without_a_limit_only_cleans_up() {
        let s = Script::default().out("snapper --no-dbus -c root cleanup number", "");
        assert!(prune(&s, None).is_ok());
        assert!(s.done(), "{:?}", s.seen());
        let s = Script::default()
            .out(
                "snapper --no-dbus -c root set-config NUMBER_LIMIT=30 NUMBER_LIMIT_IMPORTANT=30",
                "",
            )
            .out("snapper --no-dbus -c root cleanup number", "");
        assert!(prune(&s, Some(30)).is_ok());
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
