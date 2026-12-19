//! The hardware plan read again at every boot (ADR 0046, ADR 0042 H3).
//!
//! The install keeps its decision in [`crate::hardware_install::RECORD`].
//! A GPU, a Wi-Fi card or a camera added (or swapped) after the install is
//! seen here: the plan is made again from `/sys` and `/proc` by the same
//! matcher and table ([`crate::hardware_plan`]), and every row that fires
//! now but is not in the record is new hardware. This module only decides;
//! `simurvan hardware check --apply` (`simurvan-hardware-check.service`,
//! at every boot) writes what it decided.
//!
//! A new row is added to the record the way the install records a row it
//! could not apply from the medium (ADR 0045): `pending` and `later`, so
//! the one path that installs drivers after the install,
//! `simurvan-hardware-later` (through `simurvan update --add`: its snapshot
//! pair, health check and undo), installs its packages at the first boot
//! with a network, and the desktop's `hardware-notice` and doctor's
//! `hardware` check say what waits, in words. Nothing here installs
//! anything, and nothing here is a second way to.
//!
//! * A row that only says something (a note) gives nothing to record: its
//!   note is shown, the record is left alone.
//! * A row with packages of Simurvan's own repository (`simurvan`) cannot
//!   be installed by the later path either: it is recorded `pending`, not
//!   `later`, with why, exactly as the install records it.
//! * A row of the record that no longer fires (hardware taken out) is only
//!   named: its packages stay, a driver that is not used costs nothing.
//! * A new row of an exclusive group (one NVIDIA driver) whose recorded row
//!   of the same group still has packages installed (a GPU swapped) is not
//!   recorded: `update --add` cannot remove the old driver, and the two
//!   conflict (audit IM-07). Its note names what to remove; once that is
//!   gone, the next boot records it like any new row.
//!   A recorded row the current table does not know (renamed or dropped
//!   by a later table) has no group to weigh: it does not hold the new row
//!   back, and the new row's note names it and its installed packages.
//! * The same machine gives the same answer: a row recorded once is never
//!   recorded again, so a check at every boot changes the record once.

use crate::hardware_install::{
    Checks, Decision, RowOutcome, Source, outcome, simurvan_pending, stays_on_nouveau,
};
use crate::hardware_plan::{Plan, Table};
use std::collections::BTreeSet;
use std::fmt::Write as _;
use std::path::Path;

/// What the boot found against the install's record.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Found {
    /// Rows that fire now and are not in the record, each as the record
    /// keeps a row, in the table's order.
    pub added: Vec<RowOutcome>,
    /// Rows of the record that do not fire now (hardware taken out).
    pub gone: Vec<String>,
    /// `(row, note)` of new rows that only say something.
    pub notes: Vec<(String, String)>,
}

impl Found {
    /// Whether the record changes.
    pub fn changes(&self) -> bool {
        !self.added.is_empty()
    }

    /// The packages of the new `later` rows that are not installed: what
    /// `simurvan-hardware-later` will install. Sorted, once each.
    pub fn waiting(&self, installed: &BTreeSet<String>) -> Vec<String> {
        self.added
            .iter()
            .filter(|o| o.later)
            .flat_map(|o| o.packages.iter().chain(&o.nonfree))
            .filter(|p| !installed.contains(*p))
            .cloned()
            .collect::<BTreeSet<_>>()
            .into_iter()
            .collect()
    }

    /// The new `later` rows with every package installed (or none to
    /// install) that still give kernel arguments, module lines or
    /// services: `simurvan-hardware-later` applies those in an update of
    /// their own (`simurvan update --state-only`), with no network. In the
    /// table's order.
    pub fn settings_only(&self, installed: &BTreeSet<String>) -> Vec<String> {
        self.added
            .iter()
            .filter(|o| {
                o.later
                    && o.packages
                        .iter()
                        .chain(&o.nonfree)
                        .all(|p| installed.contains(p))
                    && !(o.cmdline.is_empty() && o.modprobe.is_empty() && o.services.is_empty())
            })
            .map(|o| o.row.clone())
            .collect()
    }

    /// What was found, for a person and the boot's journal.
    pub fn render(&self, installed: &BTreeSet<String>) -> String {
        let mut s = String::new();
        for o in &self.added {
            let pkgs: Vec<&str> = o
                .packages
                .iter()
                .chain(&o.nonfree)
                .chain(&o.simurvan)
                .map(String::as_str)
                .collect();
            let what = if pkgs.is_empty() {
                "nothing to install".to_owned()
            } else {
                pkgs.join(", ")
            };
            let then = if o.later {
                let missing: Vec<&str> = o
                    .packages
                    .iter()
                    .chain(&o.nonfree)
                    .filter(|p| !installed.contains(*p))
                    .map(String::as_str)
                    .collect();
                if missing.is_empty() && pkgs.is_empty() {
                    "its settings apply on their own, no network needed".to_owned()
                } else if missing.is_empty() {
                    "already installed".to_owned()
                } else {
                    "installs on its own at the first boot with a network".to_owned()
                }
            } else {
                o.why.clone().unwrap_or_else(|| "not installed".to_owned())
            };
            let _ = writeln!(
                s,
                "new hardware: {} ({}): {what}; {then}",
                o.reason,
                o.because.join(", ")
            );
        }
        for (row, note) in &self.notes {
            let _ = writeln!(s, "new hardware, row {row}: {note}");
        }
        for row in &self.gone {
            let _ = writeln!(
                s,
                "no longer found: row {row} (what it installed stays installed)"
            );
        }
        if s.is_empty() {
            s.push_str("no new hardware since the install\n");
        }
        s
    }
}

/// The row ids of a record.
fn known(record: &serde_json::Value) -> Result<BTreeSet<String>, String> {
    let rows = record["rows"]
        .as_array()
        .ok_or_else(|| "the record has no rows".to_owned())?;
    Ok(rows
        .iter()
        .filter_map(|r| r["row"].as_str().map(str::to_owned))
        .collect())
}

/// The packages a record row installed: its `packages`, `nonfree` and
/// `simurvan`.
fn recorded_packages(row: &serde_json::Value) -> Vec<String> {
    ["packages", "nonfree", "simurvan"]
        .iter()
        .flat_map(|key| row[*key].as_array().into_iter().flatten())
        .filter_map(|p| p.as_str().map(str::to_owned))
        .collect()
}

/// A note for the new row `r` of an exclusive group when the record holds
/// rows the current table does not know (a row renamed or dropped by a
/// later table): their group cannot be read, so [`displaced_by`] cannot
/// weigh them and they do not hold `r` back. Said, never skipped silently
/// (audit IM-07): which rows, and which of their packages are installed.
fn unknown_beside(
    table: &Table,
    r: &crate::hardware_plan::Row,
    record: &serde_json::Value,
    installed: &BTreeSet<String>,
) -> Option<String> {
    let group = r.group.as_deref()?;
    if !table.exclusive.iter().any(|g| g == group) {
        return None;
    }
    let unknown: Vec<String> = record["rows"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|old| {
            let id = old["row"].as_str()?;
            if table.rows.iter().any(|t| t.id == id) {
                return None;
            }
            let pkgs = recorded_packages(old);
            let still: Vec<&str> = pkgs
                .iter()
                .filter(|p| installed.contains(*p))
                .map(String::as_str)
                .collect();
            Some(if pkgs.is_empty() {
                format!("{id} (no packages)")
            } else if installed.is_empty() {
                format!(
                    "{id} ({}; pacman's local database lists no package, so whether they are installed cannot be told)",
                    pkgs.join(", ")
                )
            } else if still.is_empty() {
                format!("{id} ({}; none installed)", pkgs.join(", "))
            } else {
                format!(
                    "{id} ({}; still installed: {})",
                    pkgs.join(", "),
                    still.join(", ")
                )
            })
        })
        .collect();
    if unknown.is_empty() {
        return None;
    }
    Some(format!(
        "{}: the record holds rows the current hardware table does not know: {}. Whether one was another row of {group} cannot be told, so it does not hold this row back; if one is another driver of {group}, remove its packages (sudo pacman -Rs) before the first boot with a network",
        r.reason,
        unknown.join("; ")
    ))
}

/// Why the new row `r` cannot be queued beside what is installed: a row
/// of the record in the same exclusive group (only one NVIDIA driver per
/// machine) whose own packages are still installed, `installed` being
/// pacman's local database. An empty `installed` is no running system's
/// (pacman itself is in it): the database could not be read, so whether
/// the old row's packages are installed cannot be told and nothing is
/// queued either. `None` when nothing stands in its way.
fn displaced_by(
    table: &Table,
    r: &crate::hardware_plan::Row,
    record: &serde_json::Value,
    installed: &BTreeSet<String>,
) -> Option<String> {
    let group = r.group.as_deref()?;
    if !table.exclusive.iter().any(|g| g == group) {
        return None;
    }
    let ours: BTreeSet<&String> = r
        .packages
        .iter()
        .chain(&r.nonfree)
        .chain(&r.simurvan)
        .collect();
    for old in record["rows"].as_array().into_iter().flatten() {
        let Some(id) = old["row"].as_str() else {
            continue;
        };
        if id == r.id
            || !table
                .rows
                .iter()
                .any(|t| t.id == id && t.group.as_deref() == Some(group))
        {
            continue;
        }
        let theirs: Vec<String> = recorded_packages(old)
            .into_iter()
            .filter(|p| !ours.contains(p))
            .collect();
        if installed.is_empty() && !theirs.is_empty() {
            return Some(format!(
                "{}: it would replace row {id}, and pacman's local database lists no package, so whether {id}'s packages ({}) are still installed cannot be told; nothing is queued",
                r.reason,
                theirs.join(", ")
            ));
        }
        let stays: Vec<String> = theirs
            .into_iter()
            .filter(|p| installed.contains(p))
            .collect();
        if !stays.is_empty() {
            return Some(format!(
                "{}: it would replace row {id}, whose packages are still installed ({}), and only one row of {group} can be; nothing is queued. Remove them (sudo pacman -Rs {}) and restart: the next boot queues this row for the first boot with a network",
                r.reason,
                stays.join(", "),
                stays.join(" ")
            ));
        }
    }
    None
}

/// `plan` (made now, by `table`) against the install's `record`, with
/// `installed` the names in pacman's local database now.
///
/// # Errors
///
/// When the record is not one the install wrote (no `rows`).
pub fn compare(
    table: &Table,
    plan: &Plan,
    record: &serde_json::Value,
    installed: &BTreeSet<String>,
) -> Result<Found, String> {
    let known = known(record)?;
    let mut found = Found::default();
    let fired: BTreeSet<&str> = plan.fired.iter().map(|f| f.row.as_str()).collect();
    for f in &plan.fired {
        if known.contains(&f.row) {
            continue;
        }
        let Some(r) = table.rows.iter().find(|r| r.id == f.row) else {
            continue; // never: the plan came from this table
        };
        let mut o = outcome(r, &f.because);
        if !o.gives() {
            if let Some(n) = &r.note {
                found.notes.push((r.id.clone(), n.clone()));
            }
            continue;
        }
        if let Some(why) = displaced_by(table, r, record, installed) {
            found.notes.push((r.id.clone(), why));
            continue;
        }
        if let Some(why) = unknown_beside(table, r, record, installed) {
            found.notes.push((r.id.clone(), why));
        }
        if r.simurvan.is_empty() {
            o.pend_later(stays_on_nouveau(
                r,
                "found at boot, after the install; installed at the first boot with a network"
                    .to_owned(),
            ));
        } else {
            o.pend(format!(
                "found at boot, after the install; {}",
                simurvan_pending(r)
            ));
        }
        found.added.push(o);
    }
    found.gone = known
        .iter()
        .filter(|id| !fired.contains(id.as_str()))
        .cloned()
        .collect();
    Ok(found)
}

/// The record with `found`'s rows added (each marked `"found": "boot"`
/// and the time, `found_at`, in seconds since 1970), and the decision's
/// `later` list with their packages. Every other field is kept.
///
/// # Errors
///
/// When the record has no `rows`, or a row cannot be written as JSON.
pub fn merge(record: &mut serde_json::Value, found: &Found, now: u64) -> Result<(), String> {
    let mut later: BTreeSet<String> = record["later"]
        .as_array()
        .map(|a| {
            a.iter()
                .filter_map(|s| s.as_str().map(str::to_owned))
                .collect()
        })
        .unwrap_or_default();
    let mut add = Vec::new();
    for o in &found.added {
        let mut v = serde_json::to_value(o).map_err(|e| e.to_string())?;
        if let Some(m) = v.as_object_mut() {
            m.insert("found".into(), "boot".into());
            m.insert("found_at".into(), now.into());
        }
        if o.later {
            later.extend(o.packages.iter().chain(&o.nonfree).cloned());
        }
        add.push(v);
    }
    let rows = record
        .get_mut("rows")
        .and_then(serde_json::Value::as_array_mut)
        .ok_or_else(|| "the record has no rows".to_owned())?;
    rows.extend(add);
    if let Some(m) = record.as_object_mut() {
        m.insert(
            "later".into(),
            later.into_iter().map(serde_json::Value::from).collect(),
        );
    }
    Ok(())
}

/// Why a row of a rebuilt record waits: its packages were not installed
/// when the record was made again.
pub const NOT_INSTALLED_AT_REBUILD: &str = "not installed when the damaged record was made again at boot; installed at the first boot with a network";

/// The record made again when the one on disk is damaged (ADR 0067): the
/// install's decision for `plan` (made now, by `table`), with `installed`
/// (pacman's local database now) as what is there. A row whose packages
/// are all installed is applied; one with a package missing waits for the
/// first boot with a network, as a row found at boot does; a row of
/// Simurvan's own repository is pending, as at the install. `why` (what
/// was damaged and where it is kept) is the decision's one fallback, so
/// every reader of the record sees it was made again.
pub fn rebuild(
    table: &Table,
    plan: Plan,
    arch: &str,
    installed: &BTreeSet<String>,
    why: &str,
) -> Decision {
    let base: Vec<String> = installed.iter().cloned().collect();
    let mut arch_check = |_: &[String]| Err(NOT_INSTALLED_AT_REBUILD.to_owned());
    let mut nonfree_check = |missing: &[String], nonfree: &[String]| {
        if missing.is_empty() && nonfree.iter().all(|p| installed.contains(p)) {
            Ok(())
        } else {
            Err(NOT_INSTALLED_AT_REBUILD.to_owned())
        }
    };
    let mut d = Decision::decide(
        table,
        plan,
        arch,
        Source::Rebuilt,
        &base,
        &mut Checks {
            arch: &mut arch_check,
            nonfree: &mut nonfree_check,
        },
    );
    d.verify(installed, &base);
    d.fallback.push(why.to_owned());
    d
}

/// The names in pacman's local database under `root` (`%NAME%` of each
/// `desc`).
pub fn installed(root: &Path) -> BTreeSet<String> {
    simurvan_system::hardware_rows::installed_names(root)
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::hardware_install::{Checks, Decision, Source};
    use crate::hardware_plan::{plan, plan_for};

    fn table() -> Table {
        let t = Table::embedded();
        assert!(t.is_ok(), "{t:?}");
        t.unwrap_or(Table {
            version: 0,
            exclusive: Vec::new(),
            rows: Vec::new(),
        })
    }

    /// The plan of a recorded machine.
    fn plan_of(fixture: &str) -> Plan {
        let t = tempfile::tempdir().expect("temp dir");
        let built = crate::fake::machine(t.path(), &crate::fake::fixture(fixture));
        assert!(built.is_ok(), "{built:?}");
        let p = plan(t.path(), "x86_64");
        assert!(p.is_ok(), "{p:?}");
        p.unwrap_or_default()
    }

    /// The record an install from the system image writes for `plan`,
    /// every row's packages in the image (nothing waits).
    fn record_of(plan: Plan) -> serde_json::Value {
        let mut arch = |_: &[String]| Ok(());
        let mut nonfree = |_: &[String], _: &[String]| Ok(());
        let d = Decision::decide(
            &table(),
            plan,
            "x86_64",
            Source::Image,
            &[],
            &mut Checks {
                arch: &mut arch,
                nonfree: &mut nonfree,
            },
        );
        serde_json::from_str(&d.to_json()).unwrap_or_default()
    }

    fn set(names: &[&str]) -> BTreeSet<String> {
        names.iter().map(|s| (*s).to_owned()).collect()
    }

    /// Audit CR-06 (ADR 0067): a damaged record is made again from the
    /// hardware found and what is installed. Each row with all its
    /// packages installed is applied, every other waits for the first boot
    /// with a network, the record says it was made again, and the next boot
    /// finds nothing new in it.
    #[test]
    fn a_rebuilt_record_holds_what_is_installed_and_queues_the_rest() {
        let p = plan_of("laptop-intel-nvidia-turing.txt");
        let t = table();
        let rows: Vec<&crate::hardware_plan::Row> = p
            .fired
            .iter()
            .filter_map(|f| t.rows.iter().find(|r| r.id == f.row))
            .filter(|r| r.simurvan.is_empty() && !(r.packages.is_empty() && r.nonfree.is_empty()))
            .collect();
        assert!(rows.len() >= 2, "{p:?}");
        let (there, missing) = (rows[0], rows[rows.len() - 1]);
        let installed: BTreeSet<String> = there
            .packages
            .iter()
            .chain(&there.nonfree)
            .cloned()
            .chain(["base".to_owned()])
            .collect();
        let why = "hardware-plan.json was damaged (cut short); kept as hardware-plan.json.damaged";
        let d = rebuild(&t, p.clone(), "x86_64", &installed, why);
        let v: serde_json::Value = serde_json::from_str(&d.to_json()).expect("json");
        assert_eq!(v["source"], "rebuilt", "{v}");
        assert_eq!(v["fallback"], serde_json::json!([why]), "{v}");
        assert_eq!(v["added"], serde_json::json!([]), "{v}");
        let row = |id: &str| {
            v["rows"]
                .as_array()
                .and_then(|a| a.iter().find(|r| r["row"] == id))
                .cloned()
                .unwrap_or_default()
        };
        assert_eq!(row(&there.id)["status"], "applied", "{v}");
        assert_eq!(row(&missing.id)["status"], "pending", "{v}");
        assert_eq!(row(&missing.id)["later"], true, "{v}");
        assert!(
            row(&missing.id)["why"]
                .as_str()
                .is_some_and(|w| w.contains(NOT_INSTALLED_AT_REBUILD)),
            "{v}"
        );
        for pkg in missing.packages.iter().chain(&missing.nonfree) {
            if !installed.contains(pkg) {
                assert!(
                    v["later"]
                        .as_array()
                        .is_some_and(|l| l.iter().any(|x| x == pkg.as_str())),
                    "{pkg}: {v}"
                );
            }
        }
        // The next boot reads it like any record: nothing new in it.
        assert_eq!(compare(&t, &p, &v, &installed), Ok(Found::default()));
    }

    #[test]
    fn the_same_machine_finds_nothing_new() {
        for f in [
            "qemu-virtio-gpu.txt",
            "qemu-q35-ovmf.txt",
            "laptop-intel-gen12.txt",
            "laptop-intel-nvidia-turing.txt",
            "desktop-nvidia-pascal.txt",
            "surface-laptop-3.txt",
        ] {
            let p = plan_of(f);
            let rec = record_of(p.clone());
            let found = compare(&table(), &p, &rec, &BTreeSet::new());
            assert_eq!(found, Ok(Found::default()), "{f}");
            let found = found.unwrap_or_default();
            assert!(!found.changes(), "{f}");
            assert_eq!(
                found.render(&BTreeSet::new()),
                "no new hardware since the install\n",
                "{f}"
            );
        }
    }

    #[test]
    fn a_virtual_machine_never_gets_a_row_whatever_its_gpu() {
        // The ISO E2E boots one install on every GPU QEMU and VMware have
        // (tests/e2e/gpu-x86_64.sh): none may change the record, or a
        // notice would be drawn over the screens it judges.
        let installed = record_of(plan_of("qemu-virtio-gpu.txt"));
        for gpu in [
            "1af4:1050", // virtio-vga / virtio-gpu-pci
            "1234:1111", // std VGA, bochs-display
            "1b36:0100", // qxl-vga
            "15ad:0405", // VMware SVGA
            "80ee:beef", // VirtualBox
        ] {
            let fixture = crate::fake::fixture("qemu-virtio-gpu.txt")
                .replace("0300 1af4:1050 virtio-pci", &format!("0300 {gpu} -"));
            assert!(fixture.contains(&format!("0300 {gpu} -")), "{gpu}");
            let t = tempfile::tempdir().expect("temp dir");
            assert!(crate::fake::machine(t.path(), &fixture).is_ok());
            let p = plan(t.path(), "x86_64").unwrap_or_default();
            assert_eq!(
                compare(&table(), &p, &installed, &BTreeSet::new()),
                Ok(Found::default()),
                "{gpu}"
            );
        }
    }

    /// Audit IM-07: a Pascal card swapped for a Turing one. Only one
    /// NVIDIA driver can be installed (`nvidia-driver` is exclusive, and
    /// nvidia-utils conflicts with nvidia-580xx-utils); `update --add`
    /// cannot remove the old one, so the new row is never queued for the
    /// first boot with a network beside it: it waits, saying which
    /// packages must go first.
    #[test]
    fn a_swapped_nvidia_gpu_never_queues_a_second_driver_beside_the_first() {
        let rec = record_of(plan_of("desktop-nvidia-pascal.txt"));
        let swapped = crate::fake::fixture("desktop-nvidia-pascal.txt").replace(
            "pci 0000:01:00.0 0300 10de:1b80 nouveau",
            "pci 0000:01:00.0 0300 10de:2504 nouveau",
        );
        assert!(swapped.contains("10de:2504"));
        let t = tempfile::tempdir().expect("temp dir");
        assert!(crate::fake::machine(t.path(), &swapped).is_ok());
        let now = plan(t.path(), "x86_64").unwrap_or_default();
        let have = set(&["nvidia-580xx", "nvidia-580xx-utils", "libva-nvidia-driver"]);
        let found = compare(&table(), &now, &rec, &have).unwrap_or_default();
        assert!(
            found
                .gone
                .iter()
                .any(|g| g == "nvidia-maxwell-pascal-volta"),
            "{found:?}"
        );
        assert!(
            !found
                .added
                .iter()
                .any(|o| o.row == "nvidia-turing-and-newer" && o.later),
            "queued beside the 580 driver: {found:?}"
        );
        assert!(
            !found.waiting(&have).iter().any(|p| p == "nvidia-utils"),
            "{found:?}"
        );
        let text = found.render(&have);
        assert!(
            text.contains("nvidia-turing-and-newer")
                && text.contains("nvidia-580xx, nvidia-580xx-utils"),
            "{text}"
        );
    }

    /// Audit IM-07: pacman's database that cannot be read (an empty list
    /// of installed names) is no proof the old driver is gone: nothing is
    /// queued, and the note says why. Once the 580 packages are really
    /// gone, the Turing row is queued like any new hardware.
    #[test]
    fn a_swapped_nvidia_gpu_waits_when_the_installed_packages_cannot_be_read() {
        let rec = record_of(plan_of("desktop-nvidia-pascal.txt"));
        let swapped = crate::fake::fixture("desktop-nvidia-pascal.txt").replace(
            "pci 0000:01:00.0 0300 10de:1b80 nouveau",
            "pci 0000:01:00.0 0300 10de:2504 nouveau",
        );
        let t = tempfile::tempdir().expect("temp dir");
        assert!(crate::fake::machine(t.path(), &swapped).is_ok());
        let now = plan(t.path(), "x86_64").unwrap_or_default();
        let found = compare(&table(), &now, &rec, &BTreeSet::new()).unwrap_or_default();
        assert!(
            !found
                .added
                .iter()
                .any(|o| o.row == "nvidia-turing-and-newer"),
            "queued without knowing what is installed: {found:?}"
        );
        assert!(
            found
                .notes
                .iter()
                .any(|(r, why)| r == "nvidia-turing-and-newer"
                    && why.contains("cannot be told")
                    && why.contains("nvidia-580xx")),
            "{found:?}"
        );
        // The old driver removed: queued for the first boot with a network.
        let have = set(&["linux", "pacman"]);
        let found = compare(&table(), &now, &rec, &have).unwrap_or_default();
        assert!(
            found
                .added
                .iter()
                .any(|o| o.row == "nvidia-turing-and-newer" && o.later),
            "{found:?}"
        );
    }

    /// Audit IM-07: a record row the current table does not know (a row
    /// renamed by a later table) has no group to compare, so it does not
    /// hold a new NVIDIA row back, as before; but the check says so,
    /// naming the row and its packages still installed, never silently.
    #[test]
    fn a_record_row_the_table_does_not_know_is_named_beside_a_new_exclusive_row() {
        let mut rec = record_of(plan_of("desktop-nvidia-pascal.txt"));
        let mut renamed = false;
        for row in rec["rows"].as_array_mut().into_iter().flatten() {
            if row["row"] == "nvidia-maxwell-pascal-volta" {
                row["row"] = serde_json::Value::from("nvidia-pascal-old-name");
                renamed = true;
            }
        }
        assert!(renamed, "{rec}");
        let swapped = crate::fake::fixture("desktop-nvidia-pascal.txt").replace(
            "pci 0000:01:00.0 0300 10de:1b80 nouveau",
            "pci 0000:01:00.0 0300 10de:2504 nouveau",
        );
        let t = tempfile::tempdir().expect("temp dir");
        assert!(crate::fake::machine(t.path(), &swapped).is_ok());
        let now = plan(t.path(), "x86_64").unwrap_or_default();
        let have = set(&["nvidia-580xx", "nvidia-580xx-utils", "libva-nvidia-driver"]);
        let found = compare(&table(), &now, &rec, &have).unwrap_or_default();
        // The policy stays: the unknown row does not hold the new one back.
        assert!(
            found
                .added
                .iter()
                .any(|o| o.row == "nvidia-turing-and-newer"),
            "{found:?}"
        );
        let note = found
            .notes
            .iter()
            .find(|(r, n)| r == "nvidia-turing-and-newer" && n.contains("nvidia-pascal-old-name"));
        assert!(
            note.is_some_and(|(_, n)| n.contains("does not know")
                && n.contains("nvidia-580xx-utils")
                && n.contains("nvidia-driver")),
            "{found:?}"
        );
        assert!(
            found
                .render(&have)
                .contains("row nvidia-turing-and-newer: "),
            "{}",
            found.render(&have)
        );
    }

    #[test]
    fn an_nvidia_gpu_added_after_the_install_waits_for_a_network() {
        // Installed with Intel graphics only; an RTX card added later.
        let before = plan_of("laptop-intel-gen12.txt");
        let mut rec = record_of(before);
        let fixture = crate::fake::fixture("laptop-intel-gen12.txt")
            + "\npci 0000:03:00.0 0300 10de:2684 nouveau\n";
        let t = tempfile::tempdir().expect("temp dir");
        assert!(crate::fake::machine(t.path(), &fixture).is_ok());
        let now = plan(t.path(), "x86_64").unwrap_or_default();
        let found = compare(&table(), &now, &rec, &BTreeSet::new()).unwrap_or_default();
        let ids: Vec<&str> = found.added.iter().map(|o| o.row.as_str()).collect();
        assert_eq!(ids, ["nvidia-turing-and-newer", "nvidia-hybrid"]);
        let nv = &found.added[0];
        assert_eq!(nv.status, "pending");
        assert!(nv.later);
        assert_eq!(
            nv.packages,
            ["libva-nvidia-driver", "nvidia-open", "nvidia-utils"]
        );
        assert_eq!(nv.cmdline, ["nvidia_drm.fbdev=1", "nvidia_drm.modeset=1"]);
        assert!(
            nv.why
                .as_deref()
                .is_some_and(|w| w.starts_with("found at boot") && w.ends_with("nouveau driver")),
            "{nv:?}"
        );
        assert!(
            nv.because.iter().any(|b| b.contains("[10de:2684]")),
            "{nv:?}"
        );
        let have = set(&["intel-media-driver", "vulkan-intel", "vpl-gpu-rt"]);
        assert_eq!(
            found.waiting(&have),
            [
                "libva-nvidia-driver",
                "nvidia-open",
                "nvidia-prime",
                "nvidia-utils"
            ]
        );
        let text = found.render(&have);
        assert!(
            text.lines().next().is_some_and(|l| l.starts_with("new hardware: ")
                && l.ends_with("libva-nvidia-driver, nvidia-open, nvidia-utils; installs on its own at the first boot with a network")),
            "{text}"
        );

        assert_eq!(merge(&mut rec, &found, 1_765_000_000), Ok(()));
        let rows = rec["rows"].as_array().cloned().unwrap_or_default();
        let last = rows.iter().find(|r| r["row"] == "nvidia-turing-and-newer");
        assert!(last.is_some_and(|r| r["found"] == "boot"
            && r["found_at"] == 1_765_000_000
            && r["later"] == true
            && r["status"] == "pending"));
        assert_eq!(
            rec["later"],
            serde_json::json!([
                "libva-nvidia-driver",
                "nvidia-open",
                "nvidia-prime",
                "nvidia-utils"
            ])
        );
        // As hardware-later, the notice and doctor read it.
        let later: Vec<&str> = rows
            .iter()
            .filter(|r| r["later"] == true && r["status"] == "pending")
            .filter_map(|r| r["row"].as_str())
            .collect();
        assert_eq!(later, ["nvidia-turing-and-newer", "nvidia-hybrid"]);

        // The next boot: recorded once, never again.
        assert_eq!(
            compare(&table(), &now, &rec, &BTreeSet::new()),
            Ok(Found::default())
        );
    }

    #[test]
    fn a_row_with_nothing_to_install_is_applied_without_a_network() {
        // A later row that gives only settings (module lines, a service):
        // nothing waits for a network, and hardware-later applies it with
        // `simurvan update --state-only`; rows with packages wait as
        // before, and a row whose packages are already installed but that
        // still gives settings is applied the same way.
        let row = |id: &str, packages: &[&str], modprobe: &[&str]| RowOutcome {
            row: id.to_owned(),
            reason: "r".to_owned(),
            because: vec![],
            status: "pending",
            why: Some("found at boot".to_owned()),
            later: true,
            packages: packages.iter().map(|p| (*p).to_owned()).collect(),
            simurvan: vec![],
            nonfree: vec![],
            cmdline: vec![],
            modprobe: modprobe.iter().map(|p| (*p).to_owned()).collect(),
            services: vec![],
            dkms: vec![],
        };
        let mut found = Found {
            added: vec![
                row("settings", &[], &["options dummy numdummies=1"]),
                row("driver", &["thermald"], &["options x y=1"]),
                row("plain", &["bolt"], &[]),
            ],
            ..Found::default()
        };
        assert_eq!(found.waiting(&BTreeSet::new()), ["bolt", "thermald"]);
        assert_eq!(found.settings_only(&BTreeSet::new()), ["settings"]);
        assert_eq!(
            found.settings_only(&set(&["thermald", "bolt"])),
            ["settings", "driver"]
        );
        let text = found.render(&BTreeSet::new());
        assert!(
            text.lines().next().is_some_and(|l| l.ends_with(
                "nothing to install; its settings apply on their own, no network needed"
            )),
            "{text}"
        );
        // A row of [simurvan]'s own builds is not for the later path.
        found.added[0].later = false;
        assert_eq!(found.settings_only(&BTreeSet::new()), Vec::<String>::new());
    }

    #[test]
    fn a_pascal_gpu_added_waits_for_simurvan_nonfree_and_own_builds_do_not_wait() {
        // An AMD desktop installed with no NVIDIA GPU; a GTX 1080 added.
        let p = plan_of("desktop-nvidia-pascal.txt");
        let mut rec = record_of(p.clone());
        if let Some(rows) = rec["rows"].as_array_mut() {
            rows.retain(|r| r["row"] != "nvidia-maxwell-pascal-volta");
        }
        let found = compare(&table(), &p, &rec, &BTreeSet::new()).unwrap_or_default();
        assert_eq!(found.added.len(), 1, "{found:?}");
        let o = &found.added[0];
        assert_eq!(o.row, "nvidia-maxwell-pascal-volta");
        assert!(o.later && o.status == "pending", "{o:?}");
        assert_eq!(o.nonfree, ["nvidia-580xx", "nvidia-580xx-utils"]);
        assert_eq!(o.packages, ["libva-nvidia-driver"]);
        assert_eq!(
            found.waiting(&BTreeSet::new()),
            ["libva-nvidia-driver", "nvidia-580xx", "nvidia-580xx-utils"]
        );

        // The same row, were its driver one of [simurvan]'s own builds:
        // recorded, but not for the later path (it cannot install it).
        let mut t = table();
        for r in &mut t.rows {
            if r.id == "nvidia-maxwell-pascal-volta" {
                r.simurvan = std::mem::take(&mut r.nonfree);
            }
        }
        let found = compare(&t, &p, &rec, &BTreeSet::new()).unwrap_or_default();
        assert_eq!(found.added.len(), 1, "{found:?}");
        let o = &found.added[0];
        assert!(!o.later && o.status == "pending", "{o:?}");
        assert!(
            o.why
                .as_deref()
                .is_some_and(|w| w.starts_with("found at boot") && w.contains("from [simurvan]")),
            "{o:?}"
        );
        assert_eq!(found.waiting(&BTreeSet::new()), Vec::<String>::new());
        let mut r2 = rec.clone();
        assert_eq!(merge(&mut r2, &found, 1), Ok(()));
        assert_eq!(r2["later"], serde_json::json!([]));
    }

    #[test]
    fn a_note_row_changes_nothing_and_gone_hardware_is_only_named() {
        // Installed on the Tiger Lake laptop; the disk moved to a Surface.
        let rec = record_of(plan_of("laptop-intel-gen12.txt"));
        let p = plan_of("surface-laptop-3.txt");
        let found = compare(&table(), &p, &rec, &BTreeSet::new()).unwrap_or_default();
        assert!(
            found.notes.iter().any(|(r, _)| r == "microsoft-surface"),
            "{found:?}"
        );
        assert!(found.added.iter().all(|o| o.row != "microsoft-surface"));
        let text = found.render(&BTreeSet::new());
        assert!(
            text.contains("new hardware, row microsoft-surface: "),
            "{text}"
        );

        // Hardware taken out: the Turing laptop's NVIDIA GPU removed.
        let rec = record_of(plan_of("laptop-intel-nvidia-turing.txt"));
        let p = plan_of("laptop-intel-gen12.txt");
        let found = compare(&table(), &p, &rec, &BTreeSet::new()).unwrap_or_default();
        assert!(
            found.gone.iter().any(|r| r == "nvidia-turing-and-newer"),
            "{found:?}"
        );
        assert!(found.render(&BTreeSet::new()).contains(
            "no longer found: row nvidia-turing-and-newer (what it installed stays installed)"
        ));
    }

    #[test]
    fn a_record_without_rows_is_refused_and_installed_reads_pacman() {
        let p = plan_for(&table(), &crate::hardware_plan::Facts::default());
        assert!(
            compare(
                &table(),
                &p,
                &serde_json::json!({"format": 4}),
                &BTreeSet::new()
            )
            .is_err()
        );
        let mut v = serde_json::json!("x");
        assert!(merge(&mut v, &Found::default(), 0).is_err());

        let t = tempfile::tempdir().expect("temp dir");
        for (dir, name) in [("nvidia-open-1-1", "nvidia-open"), ("mesa-2-1", "mesa")] {
            let d = t.path().join("var/lib/pacman/local").join(dir);
            assert!(std::fs::create_dir_all(&d).is_ok());
            assert!(
                std::fs::write(d.join("desc"), format!("%NAME%\n{name}\n\n%VERSION%\n1\n")).is_ok()
            );
        }
        assert_eq!(installed(t.path()), set(&["mesa", "nvidia-open"]));
        assert_eq!(installed(&t.path().join("nowhere")), BTreeSet::new());
    }
}
