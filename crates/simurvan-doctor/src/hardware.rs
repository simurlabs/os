//! `hardware`: the hardware plan the install chose, row by row (ADR 0042
//! H2a, ADR 0045, ADR 0068 decision 2).
//!
//! The install keeps its decision in `/var/lib/simurvan/hardware-plan.json`.
//! A row it left for the first boot with a network (`later`, `pending`) is
//! installed by `simurvan-hardware-later`, which keeps its state in
//! `/var/lib/simurvan/hardware-later.state`. This check reads both, and
//! pacman's database for what is installed now (the outcome, not a note of
//! it). It names each row in effect with the evidence that made it fire
//! (its `because` lines), and for a row that failed or waits, what
//! happened and the one thing that clears it.
//!
//! A row that builds a kernel module with DKMS (`dkms`, ADR 0068 decision
//! 3: Broadcom's `wl`) is named with the evidence that made it fire and how
//! its module stands for every installed kernel, read from the module trees
//! ([`simurvan_system::dkms`]), not from a note: built, missing for a
//! kernel (with why and the one thing that clears it), or a kernel update
//! held back because the module did not build for it (the record's `held`,
//! written by the update that was undone).

use crate::{CheckResult, Host, pass, warn};
use simurvan_install_core::hardware_install::Gives;
use simurvan_install_core::hardware_plan::Table;
use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;

const ID: &str = "hardware";
pub(crate) const RECORD: &str = "/var/lib/simurvan/hardware-plan.json";
pub(crate) const STATE: &str = "/var/lib/simurvan/hardware-later.state";
const TIMER_LINK: &str = "/etc/systemd/system/timers.target.wants/simurvan-hardware-later.timer";

/// The names in pacman's local database under the host's root.
///
/// One `doctor` run asks several times (the graphics and Wi-Fi checks and
/// this one), and each read is one `desc` per package, about a thousand
/// files. The names are kept from the last read and given again while the
/// database directory is unchanged: pacman adds and removes a
/// `<name>-<version>` directory for every install, upgrade and removal,
/// which changes the directory's modification time. A read made within
/// [`SETTLED`] of that time is not kept (the time is too coarse to see a
/// change made right after it), as git does for its index.
pub(crate) fn installed(host: &Host) -> BTreeSet<String> {
    let dir = host.root.join("var/lib/pacman/local");
    let Ok(changed) = std::fs::metadata(&dir).and_then(|m| m.modified()) else {
        return BTreeSet::new();
    };
    let mut cache = INSTALLED
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    if let Some((at, names)) = cache.get(&dir)
        && *at == changed
    {
        return names.clone();
    }
    let names = read_installed(&dir);
    let settled = std::time::SystemTime::now()
        .duration_since(changed)
        .is_ok_and(|age| age >= SETTLED);
    if settled {
        cache.insert(dir, (changed, names.clone()));
    } else {
        cache.remove(&dir);
    }
    names
}

/// How long after the database's last change its names are kept.
const SETTLED: std::time::Duration = std::time::Duration::from_secs(2);

/// The names [`installed`] read, by database directory (one on a real
/// machine), with the directory's modification time they were read at.
type Installed = BTreeMap<std::path::PathBuf, (std::time::SystemTime, BTreeSet<String>)>;
static INSTALLED: std::sync::Mutex<Installed> = std::sync::Mutex::new(BTreeMap::new());

#[cfg(test)]
thread_local! {
    /// How many times this thread read pacman's database, for the tests.
    static READS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

/// Every `%NAME%` of the `desc` files under pacman's local database `dir`.
fn read_installed(dir: &std::path::Path) -> BTreeSet<String> {
    #[cfg(test)]
    READS.with(|r| r.set(r.get() + 1));
    let Ok(dirs) = std::fs::read_dir(dir) else {
        return BTreeSet::new();
    };
    dirs.flatten()
        .filter_map(|e| std::fs::read_to_string(e.path().join("desc")).ok())
        .filter_map(|d| {
            let mut l = d.lines();
            while let Some(x) = l.next() {
                if x == "%NAME%" {
                    return l.next().map(|n| n.trim().to_owned());
                }
            }
            None
        })
        .collect()
}

fn strs(v: &serde_json::Value) -> Vec<String> {
    v.as_array()
        .map(|a| {
            a.iter()
                .filter_map(|s| s.as_str().map(str::to_owned))
                .collect()
        })
        .unwrap_or_default()
}

/// NVIDIA's driver to a person: its packages, and its VA-API driver
/// (libva-nvidia-driver, on both NVIDIA rows, ADR 0047).
fn nvidia(p: &str) -> bool {
    p.starts_with("nvidia-") || p == "libva-nvidia-driver"
}

/// The packages of the `broadcom-wl` row (ADR 0068): to a person, the
/// driver of this computer's Broadcom Wi-Fi card.
pub(crate) const BROADCOM_WL: [&str; 3] = ["broadcom-wl-dkms", "dkms", "linux-headers"];

/// A package that is part of a Wi-Fi driver: without it the machine may
/// have no Wi-Fi to fetch it with.
pub(crate) fn wifi_package(p: &str) -> bool {
    p == "linux-firmware-marvell" || BROADCOM_WL.contains(&p)
}

/// The rows of the record `v` that build modules with DKMS (ADR 0068
/// decision 3), as they stand under the host's root.
pub(crate) fn dkms_rows(
    host: &Host,
    v: &serde_json::Value,
    have: &BTreeSet<String>,
) -> Vec<simurvan_system::hardware_rows::DkmsRow> {
    simurvan_system::hardware_rows::dkms_rows(&host.root, v, have)
}

/// Meanwhile, for a machine whose Wi-Fi may be the module that waits.
const MEANWHILE: &str =
    "meanwhile a network cable or a phone's internet shared over USB connects this computer";

/// Where a row that builds modules with DKMS stands (ADR 0068 decision 3,
/// ADR 0073), from the module trees and the record's `held`, not from the
/// record's status: [`Standing::Built`] when every installed kernel has its
/// modules and nothing is held, [`Standing::Modules`] when a module is
/// missing for a kernel or a kernel update is held back; `None` while its
/// packages are not installed (its standing in the record says that).
fn dkms_standing(d: &simurvan_system::hardware_rows::DkmsRow) -> Option<Standing> {
    if !d.installed {
        return None;
    }
    if let Some(g) = d.gaps.first() {
        let all: Vec<String> = d
            .gaps
            .iter()
            .map(simurvan_system::dkms::Gap::text)
            .collect();
        return Some(Standing::Modules {
            what: all.join("; "),
            clear: format!("{}; {MEANWHILE}", g.action()),
        });
    }
    if let Some(h) = d.held.first() {
        let all: Vec<String> = d
            .held
            .iter()
            .map(|h| format!("{} {} is held back ({})", h.kernel, h.release, h.why))
            .collect();
        return Some(Standing::Modules {
            what: format!(
                "{}; everything else is updated, and this computer keeps the {} it has, whose {} works",
                all.join("; "),
                h.kernel,
                h.module
            ),
            clear: format!("{}; {MEANWHILE}", h.todo),
        });
    }
    let built: Vec<String> = d
        .kernels
        .iter()
        .map(|k| format!("{} {}", k.pkgbase, k.release))
        .collect();
    Some(Standing::Built(format!(
        "{} built for {}",
        d.modules.join(", "),
        built.join(", ")
    )))
}

/// What a person calls the packages that wait.
fn words(pkgs: &[String]) -> String {
    let mut out = Vec::new();
    if pkgs.iter().any(|p| nvidia(p)) {
        out.push("the NVIDIA graphics driver".to_owned());
    }
    if pkgs.iter().any(|p| p == "linux-firmware-marvell") {
        out.push("the Marvell Wi-Fi firmware".to_owned());
    }
    if pkgs.iter().any(|p| BROADCOM_WL.contains(&p.as_str())) {
        out.push("the Wi-Fi driver for this computer's Broadcom card".to_owned());
    }
    let rest: Vec<&str> = pkgs
        .iter()
        .filter(|p| !nvidia(p) && !wifi_package(p))
        .map(String::as_str)
        .collect();
    if !rest.is_empty() {
        out.push(rest.join(", "));
    }
    format!("{} ({})", out.join(" and "), pkgs.join(" "))
}

/// One row of the record, as this check reads it.
#[derive(Debug, Clone, Default)]
struct Row {
    id: String,
    because: Vec<String>,
    status: String,
    why: Option<String>,
    later: bool,
    packages: Vec<String>,
    simurvan: Vec<String>,
    nonfree: Vec<String>,
    cmdline: Vec<String>,
    modprobe: Vec<String>,
    services: Vec<String>,
}

impl Row {
    fn of(v: &serde_json::Value) -> Self {
        Self {
            id: v["row"].as_str().unwrap_or("?").to_owned(),
            because: strs(&v["because"]),
            status: v["status"].as_str().unwrap_or_default().to_owned(),
            why: v["why"].as_str().map(str::to_owned),
            later: v["later"] == true,
            packages: strs(&v["packages"]),
            simurvan: strs(&v["simurvan"]),
            nonfree: strs(&v["nonfree"]),
            cmdline: strs(&v["cmdline"]),
            modprobe: strs(&v["modprobe"]),
            services: strs(&v["services"]),
        }
    }

    /// Its id and the evidence that made it fire:
    /// `broadcom-wl (pci 0000:03:00.0 [14e4:43a0])`.
    fn named(&self) -> String {
        if self.because.is_empty() {
            self.id.clone()
        } else {
            format!("{} ({})", self.id, self.because.join(", "))
        }
    }

    fn gives(&self) -> Gives<'_> {
        Gives {
            packages: &self.packages,
            simurvan: &self.simurvan,
            nonfree: &self.nonfree,
            cmdline: &self.cmdline,
            modprobe: &self.modprobe,
            services: &self.services,
        }
    }

    /// The packages pacman installs for it: Arch's, then
    /// `[simurvan-nonfree]`'s (`simurvan` ones are counted apart: no
    /// later path installs them).
    fn installable(&self) -> impl Iterator<Item = &String> {
        self.packages.iter().chain(&self.nonfree)
    }

    /// Where it stands on this machine now.
    fn standing(&self, have: &BTreeSet<String>) -> Standing {
        let missing: Vec<String> = self
            .installable()
            .chain(&self.simurvan)
            .filter(|p| !have.contains(*p))
            .cloned()
            .collect();
        match (self.status.as_str(), self.later) {
            ("pending", true) if missing.is_empty() => Standing::AppliedLater,
            ("pending", true) => Standing::Waiting(missing),
            ("pending", false) => Standing::NotApplied(missing),
            _ if self.gives().words().is_empty() => Standing::Noted,
            _ if missing.is_empty() => Standing::Applied,
            _ => Standing::Gone(missing),
        }
    }
}

/// Where a row of the record stands now.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Standing {
    /// Applied by the install, all of it on the machine.
    Applied,
    /// A row that only says something: nothing to install.
    Noted,
    /// Left for the first boot with a network, and installed since.
    AppliedLater,
    /// Left for the first boot with a network; these still wait.
    Waiting(Vec<String>),
    /// Pending, and no later path installs it (`[simurvan]` packages, or
    /// refused by pacman at install); these are not installed.
    NotApplied(Vec<String>),
    /// Applied by the install, and these are not installed any more.
    Gone(Vec<String>),
    /// A DKMS row whose packages are installed and whose modules are
    /// built for every installed kernel: what was built, for which.
    Built(String),
    /// A DKMS row whose packages are installed and whose module is missing
    /// for a kernel, or a kernel update held back: what, and what clears it.
    Modules { what: String, clear: String },
}

/// The damaged records the boot kept when it made [`RECORD`] again (ADR
/// 0067), by file name, sorted.
fn kept_damaged(host: &Host) -> Vec<String> {
    let path = host.path(RECORD);
    let (Some(dir), Some(name)) = (path.parent(), path.file_name()) else {
        return Vec::new();
    };
    let mut prefix = name.to_os_string();
    prefix.push(simurvan_install_core::hardware_install::DAMAGED_SUFFIX);
    let prefix = prefix.to_string_lossy().into_owned();
    let mut kept: Vec<String> = std::fs::read_dir(dir)
        .into_iter()
        .flatten()
        .filter_map(Result::ok)
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| n.starts_with(&prefix))
        .collect();
    kept.sort();
    kept
}

/// The one thing that installs what a row needs by hand, through the
/// update (its snapshot pair, health check and undo).
fn add_by_hand(pkgs: &[String]) -> String {
    format!("sudo simurvan update --add {}", pkgs.join(" "))
}

/// What became of the rows left for the first boot with a network, from
/// `simurvan-hardware-later`'s state and its timer: the check's summary,
/// and the one thing that clears it (its hint, and each waiting row's).
struct Later {
    summary: String,
    action: String,
}

fn later_state(host: &Host, waiting: &[String]) -> Later {
    let st: BTreeMap<String, String> = host
        .read(STATE)
        .unwrap_or_default()
        .lines()
        .filter_map(|l| l.split_once('='))
        .map(|(k, v)| (k.to_owned(), v.to_owned()))
        .collect();
    let get = |k: &str| st.get(k).map(String::as_str).unwrap_or_default();
    let what = words(waiting);
    let timer = host.root.join(TIMER_LINK.trim_start_matches('/')).exists();
    if !timer {
        return Later {
            summary: format!("waiting: {what}, and simurvan-hardware-later.timer is not enabled"),
            action: "sudo systemctl enable --now simurvan-hardware-later.timer".into(),
        };
    }
    match get("status") {
        "failed" => Later {
            summary: format!(
                "not installed yet: {what}; try {} failed: {}",
                get("attempts"),
                get("error")
            ),
            action: "it tries again on its own, and at once on another network; journalctl -u simurvan-hardware-later says more".into(),
        },
        "installing" => Later {
            summary: format!("installing now: {what}"),
            action: "nothing to do: it is used from the next restart".into(),
        },
        "error" => Later {
            summary: format!("cannot be installed: {}", get("error")),
            action: "simurvan hardware plan shows what this machine needs".into(),
        },
        _ => Later {
            summary: format!("waiting for a network: {what}"),
            action: if waiting.iter().any(|p| wifi_package(p)) {
                "connect a network cable, or share a phone's internet over USB: it installs on its own"
            } else {
                "connect to a network: it installs on its own"
            }
            .into(),
        },
    }
}

/// What the table this simurvan carries says of a row that the record
/// does not keep: its note, and what works instead when the note says
/// part of the machine does not work (ADR 0068).
#[derive(Debug, Clone, Default)]
struct Note {
    note: Option<String>,
    warn: Option<String>,
}

/// A row's line: its id, the evidence that made it fire, and where it
/// stands; for a row that failed or waits, what clears it.
fn line(row: &Row, standing: &Standing, note: &Note, later: Option<&Later>) -> String {
    let mut s = row.named();
    let why = || row.why.as_deref().unwrap_or("not applied");
    match standing {
        Standing::Applied => {
            let _ = write!(s, ": applied: {}", row.gives().words());
        }
        Standing::Noted => {
            s.push_str(": nothing to install");
            if let Some(n) = &note.note {
                let _ = write!(s, "; {n}");
            }
            if let Some(w) = &note.warn {
                let _ = write!(s, "; what works instead: {w}");
            }
        }
        Standing::AppliedLater => {
            let _ = write!(s, ": applied after the install: {}", row.gives().words());
        }
        Standing::Waiting(missing) => {
            let _ = write!(
                s,
                ": waiting: {} left for the first boot with a network, {}",
                missing.join(" "),
                why()
            );
            if let Some(l) = later {
                let _ = write!(s, "; to clear it: {}", l.action);
            }
        }
        Standing::NotApplied(missing) => {
            let _ = write!(s, ": not applied: {}", why());
            if missing.is_empty() {
                s.push_str("; to clear it: nothing installs it on its own, simurvan hardware plan says what it needs");
            } else {
                let _ = write!(s, "; to clear it: {}", add_by_hand(missing));
            }
        }
        Standing::Gone(missing) => {
            let _ = write!(
                s,
                ": applied by the install, but {} not installed now; to clear it: {}",
                missing.join(" "),
                add_by_hand(missing)
            );
        }
        Standing::Built(what) => {
            let _ = write!(s, ": {what}");
        }
        Standing::Modules { what, clear } => {
            let _ = write!(s, ": {what}; to clear it: {clear}");
        }
    }
    s
}

pub(crate) fn check(host: &Host) -> CheckResult {
    let Some(text) = host.read(RECORD) else {
        return pass(
            ID,
            "no hardware plan was recorded (installed before ADR 0042, or not by Simurvan's installer)",
        );
    };
    let v = match serde_json::from_str::<serde_json::Value>(&text) {
        Ok(v) => v,
        Err(e) => {
            return warn(
                ID,
                format!(
                    "{RECORD} is damaged ({}): the hardware this machine needs is neither recorded nor installed while it is",
                    simurvan_install_core::hardware_install::damage(&text, &e)
                ),
                "sudo simurvan hardware check --apply makes it again from this machine's hardware, as the next boot does",
            );
        }
    };
    let have = installed(host);
    let rows: Vec<Row> = v["rows"]
        .as_array()
        .into_iter()
        .flatten()
        .map(Row::of)
        .collect();
    // A DKMS row with its packages in stands by its module trees.
    let mut dkms: BTreeMap<String, Standing> = dkms_rows(host, &v, &have)
        .iter()
        .filter_map(|d| dkms_standing(d).map(|s| (d.row.clone(), s)))
        .collect();
    let standings: Vec<Standing> = rows
        .iter()
        .map(|r| dkms.remove(&r.id).unwrap_or_else(|| r.standing(&have)))
        .collect();
    // The packages the later rows still wait for, sorted, once each.
    let waiting: Vec<String> = standings
        .iter()
        .filter_map(|s| match s {
            Standing::Waiting(m) => Some(m.iter().cloned()),
            _ => None,
        })
        .flatten()
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect();
    let later = (!waiting.is_empty()).then(|| later_state(host, &waiting));
    // A row's note, from the table this simurvan carries (the one that
    // made the plan, ADR 0042 decision 2).
    let table = Table::embedded().ok();
    let notes: Vec<Note> = rows
        .iter()
        .map(|r| {
            table
                .as_ref()
                .and_then(|t| t.rows.iter().find(|t| t.id == r.id))
                .map(|t| Note {
                    note: t.note.clone(),
                    warn: t.warn.clone(),
                })
                .unwrap_or_default()
        })
        .collect();
    let mut details: Vec<String> = rows
        .iter()
        .zip(&standings)
        .zip(&notes)
        .map(|((r, s), n)| line(r, s, n, later.as_ref()))
        .collect();
    details.extend(
        strs(&v["fallback"])
            .iter()
            .map(|f| format!("the install fell back to the base set: {f}")),
    );
    let kept = kept_damaged(host);
    let mut tail = String::new();
    if !kept.is_empty() {
        let _ = write!(
            tail,
            "; {RECORD} was damaged and made again at boot (the damaged one kept as {})",
            kept.join(", ")
        );
    }
    // A module missing for a kernel, or a kernel held back for it, comes
    // first: it may be this machine's Wi-Fi (ADR 0073).
    if let Some((r, what, clear)) = rows.iter().zip(&standings).find_map(|(r, s)| match s {
        Standing::Modules { what, clear } => Some((r, what, clear)),
        _ => None,
    }) {
        let also = if waiting.is_empty() {
            String::new()
        } else {
            format!("; also waiting: {}", words(&waiting))
        };
        return warn(
            ID,
            format!("{}: {what}{also}{tail}", r.named()),
            clear.clone(),
        )
        .with_details(details);
    }
    if let Some(l) = later {
        return warn(ID, format!("{}{tail}", l.summary), l.action).with_details(details);
    }
    settled(&rows, &standings, &notes, &tail, !kept.is_empty()).with_details(details)
}

/// The check when nothing waits for the later path: a row that failed and
/// no later path brings (each row's line says what clears it; the hint
/// says it when it is one thing), else the plan is whole, and a warning
/// when a row's note says part of the machine does not work (the hint
/// says what works instead). `tail` and `kept`: the record was made again
/// at boot (ADR 0067).
fn settled(
    rows: &[Row],
    standings: &[Standing],
    notes: &[Note],
    tail: &str,
    kept: bool,
) -> CheckResult {
    let failed: Vec<(&Row, &[String])> = rows
        .iter()
        .zip(standings)
        .filter_map(|(r, s)| match s {
            Standing::NotApplied(m) | Standing::Gone(m) => Some((r, m.as_slice())),
            _ => None,
        })
        .collect();
    if let [(r, m)] = failed.as_slice() {
        let what = if m.is_empty() {
            format!("{} is not applied", r.id)
        } else {
            format!("{} is not applied: {} not installed", r.id, m.join(" "))
        };
        let hint = if m.is_empty() {
            "nothing installs it on its own: simurvan hardware plan says what it needs".to_owned()
        } else {
            add_by_hand(m)
        };
        return warn(ID, format!("{what}{tail}"), hint);
    }
    if !failed.is_empty() {
        let ids: Vec<&str> = failed.iter().map(|(r, _)| r.id.as_str()).collect();
        return warn(
            ID,
            format!("not applied: {}{tail}", ids.join(", ")),
            "each row's line above says the one thing that clears it",
        );
    }
    let whole = match rows.len() {
        0 => "the hardware plan is on this machine: no row of the table fired, the base set is all it needs".to_owned(),
        1 => "the hardware plan is on this machine: 1 row in effect".to_owned(),
        n => format!("the hardware plan is on this machine: {n} rows in effect"),
    };
    let broken: Vec<(&Row, &str)> = rows
        .iter()
        .zip(standings)
        .zip(notes)
        .filter_map(|((r, s), n)| match (s, &n.warn) {
            (Standing::Noted, Some(w)) => Some((r, w.as_str())),
            _ => None,
        })
        .collect();
    if !broken.is_empty() {
        let ids: Vec<&str> = broken.iter().map(|(r, _)| r.id.as_str()).collect();
        let hint = match broken.as_slice() {
            [(_, w)] => format!("what works instead: {w}"),
            _ => "each row's line above says what works instead".to_owned(),
        };
        return warn(
            ID,
            format!(
                "{whole}; part of this machine does not work: {}{tail}",
                ids.join(", ")
            ),
            hint,
        );
    }
    if kept {
        return warn(
            ID,
            format!("{whole}{tail}"),
            format!(
                "nothing is lost: what the old record had that is not installed installs at the first boot with a network; once read, sudo rm {RECORD}{}*",
                simurvan_install_core::hardware_install::DAMAGED_SUFFIX
            ),
        );
    }
    pass(ID, whole)
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::Status;

    fn host(
        record: Option<&str>,
        state: Option<&str>,
        installed: &[&str],
        timer: bool,
    ) -> (tempfile::TempDir, Host) {
        let t = tempfile::tempdir().expect("temp dir");
        let put = |p: &str, s: &str| {
            let f = t.path().join(p.trim_start_matches('/'));
            let _ = std::fs::create_dir_all(f.parent().unwrap_or(t.path()));
            let _ = std::fs::write(f, s);
        };
        if let Some(r) = record {
            put(RECORD, r);
        }
        if let Some(s) = state {
            put(STATE, s);
        }
        for n in installed {
            put(
                &format!("var/lib/pacman/local/{n}-1-1/desc"),
                &format!("%NAME%\n{n}\n"),
            );
        }
        if timer {
            put(TIMER_LINK, "");
        }
        let h = Host {
            root: t.path().to_owned(),
            path_dirs: Vec::new(),
            config_path: None,
            config_owner: None,
            arch: simurvan_system::Arch::X86_64,
        };
        (t, h)
    }

    /// Sets the modification time of pacman's database directory under
    /// `t` to `ago` before now, as a database last changed then.
    fn db_changed(t: &tempfile::TempDir, ago: std::time::Duration) -> std::time::SystemTime {
        let when = std::time::SystemTime::now() - ago;
        std::fs::File::open(t.path().join("var/lib/pacman/local"))
            .and_then(|d| d.set_modified(when))
            .expect("set the database's time");
        when
    }

    fn reads() -> usize {
        READS.with(std::cell::Cell::get)
    }

    /// One `doctor` run used to read every package's `desc` again for each
    /// check that asks what is installed (graphics, each Wi-Fi card, this
    /// check). It reads them once while the database is unchanged, again
    /// once a package is added or removed, and does not keep a read made
    /// right after a change.
    #[test]
    fn pacman_s_database_is_read_once_while_it_is_unchanged() {
        let (t, h) = host(
            Some(r#"{"rows":[]}"#),
            None,
            &["mesa", "nvidia-utils"],
            false,
        );
        let hour = std::time::Duration::from_secs(3600);
        db_changed(&t, hour);
        let before = reads();
        let first = installed(&h);
        assert_eq!(installed(&h), first);
        assert_eq!(installed(&h), first);
        let _ = check(&h);
        assert_eq!(reads() - before, 1, "one read for one run");
        assert!(first.contains("nvidia-utils"), "{first:?}");

        // A package installed since: the directory changed, read again.
        let add = t.path().join("var/lib/pacman/local/dkms-1-1");
        std::fs::create_dir_all(&add).expect("mkdir");
        std::fs::write(add.join("desc"), "%NAME%\ndkms\n").expect("write");
        db_changed(&t, hour / 2);
        let before = reads();
        assert!(installed(&h).contains("dkms"));
        assert!(installed(&h).contains("dkms"));
        assert_eq!(reads() - before, 1);

        // Changed just now: too recent to keep.
        db_changed(&t, std::time::Duration::ZERO);
        let before = reads();
        let _ = installed(&h);
        let _ = installed(&h);
        assert_eq!(reads() - before, 2);
    }

    /// The check as `simurvan doctor` prints it, one line each.
    fn printed(r: &CheckResult) -> Vec<String> {
        format!("{r}").lines().map(str::to_owned).collect()
    }

    const REC: &str = r#"{"format":4,"rows":[
      {"row":"intel-gpu","because":["pci 0000:00:02.0 [8086:9a49]"],"status":"applied","later":false,"packages":["intel-media-driver"],"nonfree":[]},
      {"row":"nvidia-turing-and-newer","because":["pci 0000:01:00.0 [10de:1f91]"],"status":"pending","why":"nvidia-open, nvidia-utils not in this medium's driver cache (it lacks nvidia-open, nvidia-utils)","later":true,"packages":["nvidia-open","nvidia-utils"],"nonfree":[]},
      {"row":"marvell-wifi","because":["pci 0000:02:00.0 [11ab:2b38]"],"status":"pending","why":"linux-firmware-marvell not in this medium's driver cache (it lacks linux-firmware-marvell)","later":true,"packages":["linux-firmware-marvell"],"nonfree":[]}]}"#;

    #[test]
    fn nothing_waits_on_a_machine_whose_plan_is_whole() {
        let (_t, h) = host(
            Some(
                r#"{"format":4,"rows":[{"row":"a","because":["dmi sys_vendor=A"],"status":"applied","later":false,"packages":["x"],"nonfree":[]}]}"#,
            ),
            None,
            &["x"],
            false,
        );
        let r = check(&h);
        assert_eq!(r.status, Status::Pass, "{r:?}");
        assert_eq!(
            r.summary,
            "the hardware plan is on this machine: 1 row in effect"
        );
        // As the ISO E2E reads it (tests/e2e/iso-guest.sh, grep -E
        // '^\[ ok \] hardware +the hardware plan is on this machine').
        assert!(
            format!("{r}")
                .starts_with("[ ok ] hardware       the hardware plan is on this machine")
        );
        let (_t, none) = host(None, None, &[], false);
        assert_eq!(check(&none).status, Status::Pass);
    }

    /// ADR 0068 decision 2: doctor names each row in effect and the
    /// evidence that made it fire, and what it gave; a row that only
    /// says something says it (its note from the table).
    #[test]
    fn each_row_in_effect_is_named_with_its_evidence_and_what_it_gives() {
        let rec = r#"{"format":4,"rows":[
          {"row":"intel-microcode","because":["cpu GenuineIntel"],"status":"applied","later":false,"packages":["intel-ucode"],"nonfree":[]},
          {"row":"intel-thermald","because":["battery","cpu GenuineIntel family 6 model 170"],"status":"applied","later":false,"packages":["thermald"],"nonfree":[],"services":["thermald.service"]},
          {"row":"intel-npu","because":["pci 0000:00:0b.0 [8086:7d1d]"],"status":"applied","later":false,"packages":[],"nonfree":[]}]}"#;
        let (_t, h) = host(Some(rec), None, &["intel-ucode", "thermald"], false);
        let r = check(&h);
        assert_eq!(r.status, Status::Pass, "{r:?}");
        assert_eq!(
            printed(&r),
            [
                "[ ok ] hardware       the hardware plan is on this machine: 3 rows in effect",
                "                      intel-microcode (cpu GenuineIntel): applied: intel-ucode",
                "                      intel-thermald (battery, cpu GenuineIntel family 6 model 170): applied: thermald; service thermald.service",
                "                      intel-npu (pci 0000:00:0b.0 [8086:7d1d]): nothing to install; the NPU works with the kernel's driver; programs reach it through Intel's Level Zero NPU driver, which is not installed by default (it brings OpenCV, about 130 MB): `sudo pacman -S intel-npu-driver` (and openvino-intel-npu-plugin for OpenVINO)",
            ]
        );
    }

    /// ADR 0068 (decided 2026-12-07): a row whose note says part of the
    /// machine does not work is not a pass. Doctor warns, with the note
    /// on the row's line and what works instead (the table's `warn`) as
    /// the line's end and the check's hint.
    #[test]
    fn a_note_that_says_hardware_does_not_work_is_a_warning_with_what_works_instead() {
        let rec = r#"{"format":4,"rows":[
          {"row":"intel-microcode","because":["cpu GenuineIntel"],"status":"applied","later":false,"packages":["intel-ucode"],"nonfree":[]},
          {"row":"apple-t2","because":["pci 0000:00:05.0 [106b:1801]","pci 0000:00:05.1 [106b:1802]"],"status":"applied","later":false,"packages":[],"nonfree":[]}]}"#;
        let (_t, h) = host(Some(rec), None, &["intel-ucode"], false);
        let r = check(&h);
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert_eq!(
            printed(&r),
            [
                "[warn] hardware       the hardware plan is on this machine: 2 rows in effect; part of this machine does not work: apple-t2",
                "                      intel-microcode (cpu GenuineIntel): applied: intel-ucode",
                "                      apple-t2 (pci 0000:00:05.0 [106b:1801], pci 0000:00:05.1 [106b:1802]): nothing to install; this Mac's T2 chip needs a kernel Simurvan does not ship: the internal keyboard, trackpad and sound will not work, and its Wi-Fi and Bluetooth have no firmware Simurvan can install (ADR 0042 H4); what works instead: a USB keyboard and mouse, a USB headset or speaker, and a USB Ethernet adapter or a phone's internet over USB",
                "                      -> what works instead: a USB keyboard and mouse, a USB headset or speaker, and a USB Ethernet adapter or a phone's internet over USB",
            ]
        );
        // Two such rows: each line says its own; the hint points there.
        let rec = r#"{"format":4,"rows":[
          {"row":"microsoft-surface","because":["dmi sys_vendor=Microsoft Corporation","dmi product_name=Surface Pro 6"],"status":"applied","later":false,"packages":[],"nonfree":[]},
          {"row":"apple-t2","because":["pci 0000:00:05.0 [106b:1801]"],"status":"applied","later":false,"packages":[],"nonfree":[]}]}"#;
        let (_t, h) = host(Some(rec), None, &[], false);
        let r = check(&h);
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert_eq!(
            r.summary,
            "the hardware plan is on this machine: 2 rows in effect; part of this machine does not work: microsoft-surface, apple-t2"
        );
        assert_eq!(r.hint, "each row's line above says what works instead");
        assert!(
            r.details[0].ends_with(
                "; what works instead: the Type Cover's keyboard and touchpad, or a USB mouse"
            ),
            "{r:?}"
        );
        // A row that fails says that first; the note's line still says
        // what works instead.
        let rec = r#"{"format":4,"rows":[
          {"row":"intel-microcode","because":["cpu GenuineIntel"],"status":"applied","later":false,"packages":["intel-ucode"],"nonfree":[]},
          {"row":"apple-t2","because":["pci 0000:00:05.0 [106b:1801]"],"status":"applied","later":false,"packages":[],"nonfree":[]}]}"#;
        let (_t, h) = host(Some(rec), None, &[], false);
        let r = check(&h);
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert!(
            r.summary.starts_with("intel-microcode is not applied"),
            "{r:?}"
        );
        assert!(
            r.details[1].contains("; what works instead: a USB keyboard"),
            "{r:?}"
        );
    }

    /// A machine the table has nothing for says so, not only that "the
    /// plan" is there.
    #[test]
    fn a_machine_with_no_row_says_the_base_set_is_all_it_needs() {
        let (_t, h) = host(Some(r#"{"format":4,"rows":[]}"#), None, &[], false);
        let r = check(&h);
        assert_eq!(r.status, Status::Pass, "{r:?}");
        assert_eq!(
            printed(&r),
            [
                "[ ok ] hardware       the hardware plan is on this machine: no row of the table fired, the base set is all it needs"
            ]
        );
    }

    #[test]
    fn waiting_for_a_network_says_what_and_how_to_connect() {
        let (_t, h) = host(
            Some(REC),
            Some("status=waiting-network\n"),
            &["intel-media-driver"],
            true,
        );
        let r = check(&h);
        assert_eq!(r.status, Status::Warn);
        assert_eq!(
            r.summary,
            "waiting for a network: the NVIDIA graphics driver and the Marvell Wi-Fi firmware (linux-firmware-marvell nvidia-open nvidia-utils)"
        );
        assert!(r.hint.contains("over USB"), "{r:?}");
    }

    /// ADR 0068 decision 2: each row that waits says what happened to it
    /// (why the install left it) and the one thing that clears it.
    #[test]
    fn a_waiting_row_says_what_happened_and_what_clears_it() {
        let (_t, h) = host(Some(REC), None, &["intel-media-driver"], true);
        let r = check(&h);
        assert_eq!(r.status, Status::Warn);
        let connect =
            "connect a network cable, or share a phone's internet over USB: it installs on its own";
        assert_eq!(
            printed(&r),
            [
                "[warn] hardware       waiting for a network: the NVIDIA graphics driver and the Marvell Wi-Fi firmware (linux-firmware-marvell nvidia-open nvidia-utils)",
                "                      intel-gpu (pci 0000:00:02.0 [8086:9a49]): applied: intel-media-driver",
                &format!(
                    "                      nvidia-turing-and-newer (pci 0000:01:00.0 [10de:1f91]): waiting: nvidia-open nvidia-utils left for the first boot with a network, nvidia-open, nvidia-utils not in this medium's driver cache (it lacks nvidia-open, nvidia-utils); to clear it: {connect}"
                ),
                &format!(
                    "                      marvell-wifi (pci 0000:02:00.0 [11ab:2b38]): waiting: linux-firmware-marvell left for the first boot with a network, linux-firmware-marvell not in this medium's driver cache (it lacks linux-firmware-marvell); to clear it: {connect}"
                ),
                &format!("                      -> {connect}"),
            ]
        );
    }

    #[test]
    fn a_failed_try_says_why_and_that_it_tries_again() {
        let (_t, h) = host(
            Some(REC),
            Some("status=failed\nattempts=2\nerror=could not resolve host\n"),
            &["linux-firmware-marvell"],
            true,
        );
        let r = check(&h);
        assert_eq!(r.status, Status::Warn);
        assert_eq!(
            r.summary,
            "not installed yet: the NVIDIA graphics driver (nvidia-open nvidia-utils); try 2 failed: could not resolve host"
        );
        assert!(r.hint.starts_with("it tries again on its own"));
        // The row installed since is named as such, beside the one that
        // still waits (it was a tail of the summary before ADR 0068).
        let lines = printed(&r);
        assert!(
            lines.iter().any(|l| l.trim_start()
                == "marvell-wifi (pci 0000:02:00.0 [11ab:2b38]): applied after the install: linux-firmware-marvell"),
            "{lines:#?}"
        );
        assert!(
            lines.iter().any(|l| l.contains("nvidia-turing-and-newer")
                && l.ends_with("to clear it: it tries again on its own, and at once on another network; journalctl -u simurvan-hardware-later says more")),
            "{lines:#?}"
        );
    }

    #[test]
    fn nvidia_s_va_api_driver_is_part_of_the_nvidia_driver_in_words() {
        // Both NVIDIA rows give libva-nvidia-driver (ADR 0047): a person
        // reads one driver, not a package name beside it.
        let pkgs = |v: &[&str]| v.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>();
        assert_eq!(
            words(&pkgs(&[
                "libva-nvidia-driver",
                "nvidia-open",
                "nvidia-utils"
            ])),
            "the NVIDIA graphics driver (libva-nvidia-driver nvidia-open nvidia-utils)"
        );
        assert_eq!(
            words(&pkgs(&[
                "libva-nvidia-driver",
                "nvidia-580xx-utils",
                "linux-firmware-marvell"
            ])),
            "the NVIDIA graphics driver and the Marvell Wi-Fi firmware (libva-nvidia-driver nvidia-580xx-utils linux-firmware-marvell)"
        );
        // Another VA-API driver is not NVIDIA's.
        assert_eq!(
            words(&pkgs(&["libva-intel-driver"])),
            "libva-intel-driver (libva-intel-driver)"
        );
    }

    #[test]
    fn installed_later_counts_from_pacman_s_database_not_the_state() {
        let (_t, h) = host(
            Some(REC),
            Some("status=failed\n"),
            &[
                "intel-media-driver",
                "nvidia-open",
                "nvidia-utils",
                "linux-firmware-marvell",
            ],
            false,
        );
        let r = check(&h);
        assert_eq!(r.status, Status::Pass, "{r:?}");
        assert_eq!(
            r.summary,
            "the hardware plan is on this machine: 3 rows in effect"
        );
        let lines = printed(&r);
        for row in ["nvidia-turing-and-newer", "marvell-wifi"] {
            assert!(
                lines.iter().any(|l| l.contains(&format!("{row} ("))
                    && l.contains("): applied after the install: ")),
                "{row}: {lines:#?}"
            );
        }
    }

    #[test]
    fn a_disabled_timer_with_rows_waiting_is_said_with_the_fix() {
        let (_t, h) = host(Some(REC), None, &[], false);
        let r = check(&h);
        assert_eq!(r.status, Status::Warn);
        assert_eq!(
            r.hint,
            "sudo systemctl enable --now simurvan-hardware-later.timer"
        );
    }

    /// ADR 0068 decision 1 and 2: a row the install could not apply and
    /// no later path installs (`[simurvan]` packages, a row pacman
    /// refused) was a passing check with a tail "not applied (see
    /// simurvan hardware plan)": never silent, it is a warning with why
    /// and the one command that clears it.
    #[test]
    fn a_row_the_install_could_not_apply_is_a_warning_with_why_and_the_command() {
        let rec = r#"{"format":4,"rows":[
          {"row":"intel-gpu","because":["pci 0000:00:02.0 [8086:9a49]"],"status":"pending","why":"refused by pacman: intel-media-driver: conflicting files","later":false,"packages":["intel-media-driver"],"nonfree":[]}]}"#;
        let (_t, h) = host(Some(rec), None, &[], false);
        let r = check(&h);
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert_eq!(
            r.summary,
            "intel-gpu is not applied: intel-media-driver not installed"
        );
        assert_eq!(r.hint, "sudo simurvan update --add intel-media-driver");
        assert_eq!(
            printed(&r)[1].trim_start(),
            "intel-gpu (pci 0000:00:02.0 [8086:9a49]): not applied: refused by pacman: intel-media-driver: conflicting files; to clear it: sudo simurvan update --add intel-media-driver"
        );
        // Two of them: each line says its own command.
        let two = r#"{"format":4,"rows":[
          {"row":"a","because":["dmi sys_vendor=A"],"status":"pending","why":"needs a-tool from [simurvan], which the install does not read yet (ADR 0042 H2b)","later":false,"packages":[],"simurvan":["a-tool"],"nonfree":[]},
          {"row":"b","because":["dmi sys_vendor=B"],"status":"pending","why":"refused by pacman: x","later":false,"packages":["b-pkg"],"nonfree":[]}]}"#;
        let (_t, h) = host(Some(two), None, &[], false);
        let r = check(&h);
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert_eq!(r.summary, "not applied: a, b");
        let lines = printed(&r);
        assert!(
            lines[1].ends_with("to clear it: sudo simurvan update --add a-tool"),
            "{lines:#?}"
        );
        assert!(
            lines[2].ends_with("to clear it: sudo simurvan update --add b-pkg"),
            "{lines:#?}"
        );
    }

    /// A row the install applied whose package is not on the machine any
    /// more (removed by hand) was "on this machine": it says so now, with
    /// the command that puts it back.
    #[test]
    fn a_package_gone_since_the_install_is_said_with_the_command_that_brings_it_back() {
        let rec = r#"{"format":4,"rows":[
          {"row":"intel-thermald","because":["battery","cpu GenuineIntel family 6 model 142"],"status":"applied","later":false,"packages":["thermald"],"nonfree":[],"services":["thermald.service"]}]}"#;
        let (_t, h) = host(Some(rec), None, &[], false);
        let r = check(&h);
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert_eq!(
            r.summary,
            "intel-thermald is not applied: thermald not installed"
        );
        assert_eq!(r.hint, "sudo simurvan update --add thermald");
        assert_eq!(
            printed(&r)[1].trim_start(),
            "intel-thermald (battery, cpu GenuineIntel family 6 model 142): applied by the install, but thermald not installed now; to clear it: sudo simurvan update --add thermald"
        );
    }

    /// The install's own fallbacks (a plan it could not make, a timer it
    /// could not enable) are said, not only kept in the record.
    #[test]
    fn the_install_s_fallbacks_are_said() {
        let rec = r#"{"format":4,"rows":[],"fallback":["no hardware plan: the table could not be read"]}"#;
        let (_t, h) = host(Some(rec), None, &[], false);
        let r = check(&h);
        assert_eq!(
            printed(&r)[1].trim_start(),
            "the install fell back to the base set: no hardware plan: the table could not be read"
        );
    }

    #[test]
    fn an_unreadable_record_is_a_warning() {
        let (_t, h) = host(Some("{"), None, &[], false);
        assert_eq!(check(&h).status, Status::Warn);
    }

    /// Audit CR-06 (ADR 0067): a record the boot made again says so, with
    /// the damaged one it kept, even when nothing waits.
    #[test]
    fn a_record_made_again_at_boot_is_said_with_the_damaged_one_kept() {
        let rec = r#"{"format":4,"source":"rebuilt","rows":[
          {"row":"intel-gpu","status":"applied","later":false,"packages":["intel-media-driver"],"nonfree":[]}]}"#;
        let (t, h) = host(Some(rec), None, &["intel-media-driver"], false);
        assert_eq!(check(&h).status, Status::Pass);
        let kept = t
            .path()
            .join(format!("{}.damaged", RECORD.trim_start_matches('/')));
        assert!(std::fs::write(&kept, "{").is_ok());
        let r = check(&h);
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert!(
            r.summary.contains("was damaged and made again at boot")
                && r.summary.contains("hardware-plan.json.damaged"),
            "{r:?}"
        );
        assert!(r.hint.contains("sudo rm"), "{r:?}");
    }

    /// A record a power cut left empty or cut short used to be "cannot be
    /// read" with a hint to look at the plan: nothing said that the
    /// hardware it holds is neither recorded nor installed from then on.
    #[test]
    fn a_damaged_record_says_it_is_damaged_and_what_that_costs() {
        for (text, why) in [("", "empty"), ("{\"format\":4,\"ro", "cut short")] {
            let (_t, h) = host(Some(text), None, &[], false);
            let r = check(&h);
            assert_eq!(r.status, Status::Warn, "{r:?}");
            assert!(
                r.summary
                    .starts_with(&format!("{RECORD} is damaged ({why}")),
                "{r:?}"
            );
            assert!(
                r.summary
                    .contains("hardware this machine needs is neither recorded nor installed"),
                "{r:?}"
            );
        }
    }

    // ---- Broadcom's wl, built by DKMS (ADR 0068 decision 3, ADR 0073)

    const WL_PKGS: [&str; 3] = ["broadcom-wl-dkms", "dkms", "linux-headers"];

    fn wl_rec(status: &str, later: bool, held: &str) -> String {
        format!(
            r#"{{"format":4,"rows":[{{"row":"broadcom-wl","status":"{status}","later":{later},"because":["pci 0000:02:00.0 [14e4:43a0]"],"packages":["broadcom-wl-dkms","dkms","linux-headers"],"nonfree":[],"dkms":["wl"]{held}}}]}}"#
        )
    }

    /// Kernel 7.3.6 with its headers, and wl built for it when `wl`.
    fn wl_kernel(h: &Host, wl: bool) {
        let put = |p: &str| {
            let f = h.root.join(p);
            let _ = std::fs::create_dir_all(f.parent().unwrap_or(&h.root));
            let _ = std::fs::write(f, "linux\n");
        };
        put("usr/lib/modules/7.3.6-arch1-1/pkgbase");
        put("usr/lib/modules/7.3.6-arch1-1/build/include/linux/version.h");
        if wl {
            put("usr/lib/modules/7.3.6-arch1-1/updates/dkms/wl.ko.zst");
        }
    }

    #[test]
    fn a_built_wl_is_named_with_what_made_it_fire_and_its_kernels() {
        let (_t, h) = host(Some(&wl_rec("applied", false, "")), None, &WL_PKGS, false);
        wl_kernel(&h, true);
        let r = check(&h);
        assert_eq!(r.status, Status::Pass, "{r:?}");
        assert_eq!(
            printed(&r),
            [
                "[ ok ] hardware       the hardware plan is on this machine: 1 row in effect",
                "                      broadcom-wl (pci 0000:02:00.0 [14e4:43a0]): wl built for linux 7.3.6-arch1-1",
            ]
        );
    }

    #[test]
    fn a_wl_missing_for_a_kernel_says_why_and_the_one_thing_that_clears_it() {
        // The install recorded it pending (its module did not build).
        let (_t, h) = host(Some(&wl_rec("pending", false, "")), None, &WL_PKGS, false);
        // No headers at all: DKMS never tried.
        let put = |p: &str| {
            let f = h.root.join(p);
            let _ = std::fs::create_dir_all(f.parent().unwrap_or(&h.root));
            let _ = std::fs::write(f, "linux\n");
        };
        put("usr/lib/modules/7.3.6-arch1-1/pkgbase");
        let r = check(&h);
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert_eq!(
            r.summary,
            "broadcom-wl (pci 0000:02:00.0 [14e4:43a0]): the wl module is not built for linux 7.3.6-arch1-1: its headers (linux-headers) are not installed"
        );
        assert_eq!(
            r.hint,
            "sudo simurvan update --add linux-headers: DKMS builds wl for it in that update; meanwhile a network cable or a phone's internet shared over USB connects this computer"
        );
        // Headers there, the build failed.
        wl_kernel(&h, false);
        let r = check(&h);
        assert_eq!(
            r.summary,
            "broadcom-wl (pci 0000:02:00.0 [14e4:43a0]): the wl module did not build for linux 7.3.6-arch1-1 (DKMS)"
        );
        assert!(
            r.hint
                .starts_with("nothing to type: every Simurvan update builds wl again"),
            "{r:?}"
        );
        // Built since: well, and the record's pending is not repeated.
        wl_kernel(&h, true);
        let r = check(&h);
        assert_eq!(r.status, Status::Pass, "{r:?}");
        assert!(!r.summary.contains("not applied"), "{r:?}");
    }

    #[test]
    fn a_held_kernel_says_the_reason_the_update_recorded_not_a_guess() {
        let held = r#","held":[{"module":"wl","kernel":"linux","release":"7.4.1-arch1-1","why":"the wl module is not built for linux 7.4.1-arch1-1: its headers (linux-headers) are not installed","todo":"sudo simurvan update --add linux-headers: DKMS builds wl for it in that update"}]"#;
        let (_t, h) = host(Some(&wl_rec("applied", false, held)), None, &WL_PKGS, false);
        wl_kernel(&h, true);
        let r = check(&h);
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert_eq!(
            r.summary,
            "broadcom-wl (pci 0000:02:00.0 [14e4:43a0]): linux 7.4.1-arch1-1 is held back (the wl module is not built for linux 7.4.1-arch1-1: its headers (linux-headers) are not installed); everything else is updated, and this computer keeps the linux it has, whose wl works"
        );
        assert_eq!(
            r.hint,
            "sudo simurvan update --add linux-headers: DKMS builds wl for it in that update; meanwhile a network cable or a phone's internet shared over USB connects this computer"
        );
    }

    #[test]
    fn wl_waiting_for_a_network_is_the_broadcom_wifi_driver_and_asks_for_a_cable_or_a_phone() {
        let (_t, h) = host(
            Some(&wl_rec("pending", true, "")),
            Some("status=waiting-network\n"),
            &[],
            true,
        );
        let r = check(&h);
        assert_eq!(r.status, Status::Warn, "{r:?}");
        assert_eq!(
            r.summary,
            "waiting for a network: the Wi-Fi driver for this computer's Broadcom card (broadcom-wl-dkms dkms linux-headers)"
        );
        assert_eq!(
            r.hint,
            "connect a network cable, or share a phone's internet over USB: it installs on its own"
        );
    }
}
