//! App and service data stays out of rollbacks and undone updates
//! (ADR 0260).
//!
//! A rollback replaces `@` with a copy of a snapshot, and the undo of a
//! failed update runs `snapper undochange`; both act on everything inside
//! `@`. Packages are system state and must go back with them; what apps and
//! services write at run time under the data roots (a database cluster,
//! container images and volumes, virtual machine disks, mail spools, model
//! files) is data and must not.
//!
//! **The rule.** Under the data roots ([`DATA_ROOTS`]: `/var/lib`,
//! `/var/opt`, `/var/spool`, `/srv`) every path pacman's local database
//! lists as a package's file or directory is system state, and so is a
//! fixed short list of records that only make sense with the package
//! versions beside them ([`SYSTEM_STATE`]: pacman's own database, simurvan's
//! records, DKMS's built modules). Everything else there is data. A *data
//! unit* is the topmost such path: an entry of a data root, or of a
//! package-owned directory below one, that no package lists and that holds
//! nothing a package lists (`/var/lib/docker`, `/var/lib/postgres/data`).
//! A directory that holds a path a package lists is system state like that
//! path, so package files are never inside a unit. The rule names no app, so
//! it covers apps that do not exist yet; pacman's database is the truth of
//! ownership, as it is for `pacman -Qo`. Paths mounted from elsewhere are
//! not in `@` and are left alone.
//!
//! **Where units live.** Each directory unit becomes its own btrfs
//! subvolume nested in `@` ([`settle`], at boot before any service starts).
//! A snapshot of `@` does not descend into nested subvolumes, so root
//! snapshots stay small and `snapper undochange` never sees the data; a
//! subvolume can be renamed into another subvolume in one step
//! (`btrfs_rename` allows a subvolume root to move across subvolumes), so
//! moving it to a restored root is O(1) whatever its size.
//!
//! **A unit a package takes over.** When a package later lists a path at
//! or inside a unit that is already a subvolume (its package was removed
//! and its data stayed, then it was installed again), that subvolume holds
//! package files that no root snapshot holds. [`settle`] turns it back
//! into a plain directory of `@` at the next boot, before its units are
//! made again, and until then [`refuse_update`] stops an update before its
//! pre snapshot, which would not hold those files.
//!
//! **Undo.** Before `snapper undochange`, [`write_filter`] lists every unit
//! of the live root and of the pre snapshot in the snapper filter
//! [`FILTER`] (snapper(8), FILTERS: `fnmatch` with `FNM_LEADING_DIR`), so
//! snapper leaves them, subvolume or not, as the update window left them.
//!
//! **Rollback.** `simurvan rollback` writes a carry record before its
//! swap, one per kept root ([`CARRY_DIR`]`/<id>`, in `@snapshots`, which no
//! rollback replaces): nothing replaces the record of another kept root
//! whose data still waits. The units
//! move from the kept root (`@.broken-<id>`) to the restored `@` while the
//! machine shuts down, after every service has stopped
//! (`simurvan-appdata.service` is ordered before `sysinit.target`, so it
//! stops after them; `simurvan rollback` starts it when the update that
//! brought it has not been booted yet), or, after a power cut, at the
//! restored root's first boot before any service (and at the boot after
//! one whose early carry was itself cut off). Any later moment would replace data the
//! restored system already wrote, so then nothing moves on its own: doctor
//! says so and `simurvan rollback --bring-back` moves them at the next boot,
//! keeping what the restored system wrote beside each one.

use crate::pkgfiles::{Db, read_db};
use crate::{Error, Exec, Machine, layout};
use std::collections::BTreeSet;
use std::fmt::Write as _;
use std::path::{Path, PathBuf};

/// Where runtime data of apps and services lives (FHS 3.0 §5.8, §5.12,
/// §5.14, §3.17).
pub const DATA_ROOTS: [&str; 4] = ["var/lib", "var/opt", "var/spool", "srv"];
/// System state under a data root that no package lists but that belongs
/// to the package versions beside it: rolled back with them.
pub const SYSTEM_STATE: [&str; 3] = ["var/lib/pacman", "var/lib/simurvan", "var/lib/dkms"];
/// The infix of every name this module makes beside a unit. One made for
/// its own work is never a unit ([`ours`]); one it kept for the person
/// ([`KEPT`]) is.
const OURS: &str = ".simurvan-";
/// What follows [`OURS`] in the name of what a carry kept for the person in
/// a unit's place (`.NAME.simurvan-kept-<id>`): their data, a unit like any
/// other, so a later rollback carries it too.
const KEPT: &str = "kept-";
/// The snapper filter that keeps every unit out of `undochange`.
pub const FILTER: &str = "/etc/snapper/filters/simurvan-data.txt";
/// The carry records, in `@snapshots`: one file per kept root whose data
/// still waits, named by its rollback's id.
pub const CARRY_DIR: &str = "/.snapshots/.simurvan-carry.d";
/// Where the first version of ADR 0260 kept its single record; [`pending`]
/// takes one found there into [`CARRY_DIR`].
const CARRY_V1: &str = "/.snapshots/.simurvan-carry";
/// What the last carry did, in the root it carried into.
pub const REPORT: &str = "/var/lib/simurvan/appdata/last-carry";
/// [`REPORT`]'s format.
const REPORT_VERSION: &str = "1";
/// The carry record's format. Version 1 (the first one, a single record)
/// kept its copy of a unit as `.NAME.simurvan-carry`; version 2 names it
/// per kept root.
const RECORD_VERSION: &str = "2";
const RECORD_V1: &str = "1";

/// Every path the packages in `dbs` list, without the trailing `/`.
#[must_use]
pub fn owned(dbs: &[&Db]) -> BTreeSet<String> {
    dbs.iter()
        .flat_map(|db| db.values())
        .flat_map(|(_, files)| files.iter())
        .map(|f| f.trim_end_matches('/').to_owned())
        .collect()
}

/// Mount points other than `/`, relative to it: what is mounted there is
/// not in `@`.
fn mount_points<E: Exec>(m: &Machine<E>) -> Vec<String> {
    let text = std::fs::read_to_string(m.path("/proc/self/mountinfo")).unwrap_or_default();
    layout::parse_mountinfo(&text)
        .into_iter()
        .map(|mt| mt.mount_point.trim_start_matches('/').to_owned())
        .filter(|p| !p.is_empty())
        .collect()
}

/// Whether `a` is `b` or below it.
fn within(a: &str, b: &str) -> bool {
    a == b || a.strip_prefix(b).is_some_and(|r| r.starts_with('/'))
}

/// The data units of the root at `root`, relative to it, sorted: see the
/// module. `owned` is what the packages list; `mounts` the mount points
/// (what is mounted on a path, or on a path above it, is not in `@`; a
/// directory with a mount further down is not one unit, its entries
/// beside the mount are).
#[must_use]
pub fn units(root: &Path, owned: &BTreeSet<String>, mounts: &[String]) -> Vec<String> {
    let mut out = Vec::new();
    for top in DATA_ROOTS {
        let is_dir = std::fs::symlink_metadata(root.join(top)).is_ok_and(|md| md.is_dir());
        if is_dir && !mounted_on(mounts, top) {
            walk(root, top, owned, mounts, &mut out);
        }
    }
    out.sort();
    out
}

/// Something is mounted on `rel` or on a directory above it.
fn mounted_on(mounts: &[String], rel: &str) -> bool {
    mounts.iter().any(|mp| within(rel, mp))
}

fn walk(
    root: &Path,
    dir: &str,
    owned: &BTreeSet<String>,
    mounts: &[String],
    out: &mut Vec<String>,
) {
    let Ok(entries) = std::fs::read_dir(root.join(dir)) else {
        return;
    };
    let mut names: Vec<String> = entries
        .filter_map(Result::ok)
        .filter_map(|e| e.file_name().into_string().ok())
        .filter(|n| !ours(n) && !n.contains('\n'))
        .collect();
    names.sort();
    for name in names {
        let rel = format!("{dir}/{name}");
        if SYSTEM_STATE.contains(&rel.as_str()) || mounted_on(mounts, &rel) {
            continue;
        }
        let is_dir = || std::fs::symlink_metadata(root.join(&rel)).is_ok_and(|md| md.is_dir());
        if holds_owned(owned, &rel) {
            if is_dir() {
                walk(root, &rel, owned, mounts, out);
            }
        } else if !mounts.iter().any(|mp| within(mp, &rel)) {
            out.push(rel);
        } else if is_dir() {
            // Something is mounted further down: what is beside it is
            // still in `@`, each entry its own unit.
            walk(root, &rel, owned, mounts, out);
        }
    }
}

/// Whether `name` is one this module makes beside a unit for its own work
/// (`.NAME.simurvan-new`, `-plain`, `-carry-<id>`): never a unit. What a
/// carry kept for the person ([`KEPT`]) is not.
fn ours(name: &str) -> bool {
    name.rsplit_once(OURS)
        .is_some_and(|(_, what)| !what.strip_prefix(KEPT).is_some_and(valid_id))
}

/// Whether a package lists `rel` or a path below it: then `rel` is system
/// state, not data.
fn holds_owned(owned: &BTreeSet<String>, rel: &str) -> bool {
    let below = format!("{rel}/");
    owned.contains(rel)
        || owned
            .range::<str, _>((
                std::ops::Bound::Included(below.as_str()),
                std::ops::Bound::Unbounded,
            ))
            .next()
            .is_some_and(|o| o.starts_with(&below))
}

/// The paths of the root at `root` that are system state and yet a
/// subvolume of their own (`is_vol`, by their path relative to `root`): a
/// unit that a package took over after it became one. Below a data root
/// only (one that is itself a subvolume is how the machine was laid out),
/// never [`SYSTEM_STATE`] and never at or below a mount point (not in
/// `@`); one with a mount further down is named too ([`mount_inside`]
/// says so). The deepest first, so one inside another is a plain
/// directory before the outer one is copied.
fn taken_over(
    root: &Path,
    owned: &BTreeSet<String>,
    mounts: &[String],
    is_vol: impl Fn(&str) -> bool,
) -> Vec<String> {
    let mut paths = BTreeSet::new();
    for o in owned {
        let Some(top) = DATA_ROOTS.iter().find(|t| within(o, t)) else {
            continue;
        };
        let mut p = o.as_str();
        while p.len() > top.len() {
            paths.insert(p.to_owned());
            p = p.rsplit_once('/').map_or(*top, |(d, _)| d);
        }
    }
    let mut out: Vec<String> = paths
        .into_iter()
        .filter(|p| {
            !SYSTEM_STATE.iter().any(|st| within(p, st))
                && !mounted_on(mounts, p)
                && std::fs::symlink_metadata(root.join(p)).is_ok_and(|md| md.is_dir())
                && is_vol(p)
        })
        .collect();
    out.sort_by_key(|p| std::cmp::Reverse(p.matches('/').count()));
    out
}

/// A mount point below `rel`, if there is one: a copy would not hold what
/// is mounted there, so such a subvolume cannot go back into the root.
fn mount_inside<'a>(mounts: &'a [String], rel: &str) -> Option<&'a String> {
    mounts
        .iter()
        .find(|mp| mp.as_str() != rel && within(mp, rel))
}

/// Why a subvolume [`taken_over`] names with a mount below it stays.
fn mounted_inside(mp: &str) -> String {
    format!(
        "a package lists files in it, but /{mp} is mounted inside it, so it cannot become part of the system and its package files are in no snapshot; mount that elsewhere, then restart"
    )
}

/// The objectid of a btrfs subvolume's root directory
/// (`BTRFS_FIRST_FREE_OBJECTID`): every subvolume's root has it, no other
/// directory of a subvolume does.
const SUBVOL_ROOT_INO: u64 = 256;

/// Whether `path` is the root of a btrfs subvolume, read from its own
/// metadata (no program runs): that inode number, on a device other than
/// its parent's (each subvolume has its own).
fn subvolume_root(path: &Path) -> bool {
    use std::os::unix::fs::MetadataExt;
    let (Ok(md), Some(parent)) = (std::fs::symlink_metadata(path), path.parent()) else {
        return false;
    };
    md.is_dir()
        && md.ino() == SUBVOL_ROOT_INO
        && std::fs::symlink_metadata(parent).is_ok_and(|pm| pm.dev() != md.dev())
}

/// Refuse an update while a subvolume of the running root holds what a
/// package lists ([`taken_over`]): its pre snapshot would not hold those
/// files, so an undo could not put them back. [`settle`] turns each into
/// a plain directory of `@` at the next boot, before any service starts;
/// it is not done here because services write there now.
///
/// # Errors
///
/// [`Error::Busy`] naming those places, with the restart that clears it.
pub fn refuse_update<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    // No database, no package files to keep: the update says so itself.
    let Ok(db) = read_db(&m.root) else {
        return Ok(());
    };
    let mounts = mount_points(m);
    let found = taken_over(&m.root, &owned(&[&db]), &mounts, |rel| {
        subvolume_root(&m.root.join(rel))
    });
    let said = std::fs::read_to_string(m.path(NOT_RETURNED)).unwrap_or_default();
    match refusal(&found, &mounts, &said) {
        Some(why) => Err(Error::Busy(why)),
        None => Ok(()),
    }
}

/// What [`refuse_update`] says for the subvolumes `found`: each that the
/// next boot cannot return with why (a mount inside it, or what the last
/// boot wrote in [`NOT_RETURNED`], `said`), the rest with the restart that
/// returns them.
fn refusal(found: &[String], mounts: &[String], said: &str) -> Option<String> {
    let said_for = |p: &str| {
        said.lines()
            .find_map(|l| l.strip_prefix(p)?.strip_prefix('\t').map(str::to_owned))
    };
    let stuck_why = |p: &str| {
        mount_inside(mounts, p)
            .map(|mp| mounted_inside(mp))
            .or_else(|| said_for(p))
    };
    let mut why: Vec<String> = Vec::new();
    let mut waiting: Vec<String> = Vec::new();
    for p in found {
        match stuck_why(p) {
            Some(w) => why.push(format!("/{p}: {w}")),
            None => waiting.push(format!("/{p}")),
        }
    }
    if !waiting.is_empty() {
        why.push(format!(
            "{}: they go back into the system at the next start; restart, then update",
            waiting.join(", ")
        ));
    }
    (!why.is_empty()).then(|| {
        format!(
            "package files are inside app data's own subvolume, which no snapshot holds (ADR 0260), so this update could not be undone. {}",
            why.join(". ")
        )
    })
}

/// `rel` as an `fnmatch` pattern that matches only itself.
fn pattern(rel: &str) -> String {
    let mut p = String::from("/");
    for c in rel.chars() {
        if matches!(c, '*' | '?' | '[' | ']' | '\\') {
            p.push('\\');
        }
        p.push(c);
    }
    p
}

/// The text of [`FILTER`] for these units: the file itself first, so an
/// undo never takes back the list it is reading.
#[must_use]
pub fn filter_text(units: &BTreeSet<String>) -> String {
    let mut s = format!(
        "# simurvan (ADR 0260): app and service data, kept out of `snapper undochange`.\n# Written before every undo; do not edit.\n{FILTER}\n"
    );
    for u in units {
        s.push_str(&pattern(u));
        s.push('\n');
    }
    s
}

/// Write [`FILTER`] for an undo back to the snapshot at `pre_root`: the
/// units of the live root and of the snapshot, by what either database
/// (the snapshot's and `post_db`, the one after the update) lists. Returns
/// how many units it keeps.
///
/// # Errors
///
/// Fails when the filter cannot be written: the undo must not then go on
/// and take the data back.
pub fn write_filter<E: Exec>(
    m: &Machine<E>,
    pre_root: &Path,
    post_db: &Db,
) -> Result<usize, Error> {
    let pre_db = read_db(pre_root).unwrap_or_default();
    let owned = owned(&[&pre_db, post_db]);
    let mounts = mount_points(m);
    let all: BTreeSet<String> = units(&m.root, &owned, &mounts)
        .into_iter()
        .chain(units(pre_root, &owned, &mounts))
        .collect();
    crate::fail_point("appdata:filter")?;
    crate::write_atomic(&m.path(FILTER), filter_text(&all).as_bytes())?;
    Ok(all.len())
}

/// The subvolumes of the filesystem holding `at`, by their path from the
/// top level (`@/var/lib/machines`), as `btrfs subvolume list` prints them.
fn subvolumes<E: Exec>(m: &Machine<E>, at: &Path) -> Result<BTreeSet<String>, Error> {
    let out = m
        .exec
        .output("btrfs", &["subvolume", "list", &at.to_string_lossy()])?;
    Ok(out
        .lines()
        .filter_map(|l| l.split_once(" path ").map(|(_, p)| p.to_owned()))
        .collect())
}

/// The inode number btrfs gives the empty directory a snapshot shows where
/// its subvolume held a nested one (`BTRFS_EMPTY_SUBVOL_DIR_OBJECTID`). It
/// stands for a subvolume that lives elsewhere: btrfs refuses to rename it
/// (`btrfs_rename`: `-ENOTEMPTY`), and an exchange with it aborts the
/// transaction (`btrfs_rename_exchange` takes it for an inode of its own),
/// which leaves the filesystem read-only. Only `rmdir` may touch it
/// (`btrfs_unlink_subvol`).
const PLACEHOLDER_INO: &str = "2";

/// Whether `path` is such a placeholder: an empty directory with that
/// inode number.
fn placeholder<E: Exec>(m: &Machine<E>, path: &Path) -> bool {
    std::fs::read_dir(path).is_ok_and(|mut d| d.next().is_none())
        && m.exec
            .output("stat", &["-c", "%i", "--", &s(path)])
            .is_ok_and(|o| o.trim() == PLACEHOLDER_INO)
}

/// `rel`'s sibling named for this module's `what` (`.name.simurvan-new`).
fn beside(rel: &str, what: &str) -> String {
    let (dir, name) = rel.rsplit_once('/').unwrap_or(("", rel));
    format!("{dir}/.{name}{OURS}{what}")
}

/// Whether `path` carries btrfs's `No_COW` attribute (`lsattr -d`): a copy
/// must have it too, or the reflink of a `No_COW` file fails.
fn nocow<E: Exec>(m: &Machine<E>, path: &Path) -> bool {
    m.exec
        .output("lsattr", &["-d", &path.to_string_lossy()])
        .is_ok_and(|o| o.split_whitespace().next().is_some_and(|f| f.contains('C')))
}

fn s(p: &Path) -> String {
    p.to_string_lossy().into_owned()
}

/// A new subvolume at `dst` holding a reflinked copy of directory `src`
/// (owner, mode, times, ACLs, xattrs), on disk when this returns.
fn copy_into_subvolume<E: Exec>(m: &Machine<E>, src: &Path, dst: &Path) -> Result<(), Error> {
    m.exec.output("btrfs", &["subvolume", "create", &s(dst)])?;
    if nocow(m, src) {
        m.exec.output("chattr", &["+C", &s(dst)])?;
    }
    crate::fail_point("appdata:copy")?;
    m.exec
        .output("cp", &["-aT", "--reflink=auto", &s(src), &s(dst)])?;
    m.exec.output("sync", &[]).map(drop)
}

/// Remove `path`: a subvolume (`subvol`) or a tree that holds none.
fn remove<E: Exec>(m: &Machine<E>, path: &Path, subvol: bool) -> Result<(), Error> {
    if subvol {
        m.exec
            .output("btrfs", &["subvolume", "delete", &s(path)])
            .map(drop)
    } else {
        m.exec
            .output("rm", &["-rf", "--one-file-system", "--", &s(path)])
            .map(drop)
    }
}

/// What [`settle`] did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Settled {
    /// Units that became subvolumes now.
    pub converted: Vec<String>,
    /// Units that hold btrfs subvolumes of their own (a container store on
    /// btrfs's own driver), left as they are: a copy would make them plain
    /// directories.
    pub nested: Vec<String>,
    /// Subvolumes a package lists files or directories in, now plain
    /// directories of the root again ([`taken_over`]): their data entries
    /// are units of their own.
    pub returned: Vec<String>,
    /// Units that could not become subvolumes, and subvolumes that could
    /// not go back into the root, with why.
    pub left: Vec<(String, String)>,
    /// A snapshot's empty stand-ins for a subvolume no kept root still has
    /// data for, removed: the app makes its data there again.
    pub cleared: Vec<String>,
}

/// The name of the plain copy a subvolume a package took over becomes
/// (`.NAME.simurvan-plain`), and of that subvolume after the exchange.
const PLAIN: &str = "plain";

/// The topmost subvolumes in `vols` below `at` (a path from the top level),
/// relative to it.
fn nested_in(vols: &BTreeSet<String>, at: &str) -> Vec<String> {
    let inner = format!("{at}/");
    let mut out: Vec<String> = Vec::new();
    for v in vols.iter().filter_map(|v| v.strip_prefix(&inner)) {
        if !out.iter().any(|o| within(v, o)) {
            out.push(v.to_owned());
        }
    }
    out
}

/// Turn the subvolume at `u`, which a package took over, back into a plain
/// directory of the root: a plain directory beside it
/// (`.NAME.simurvan-plain`) gets a reflinked copy (`cp -x`, so it never
/// reaches past this subvolume), synced, then one
/// `renameat2(RENAME_EXCHANGE)` makes the copy the unit and the old
/// subvolume is deleted. The unit is whole at every moment: the subvolume
/// as it was until the exchange, the copy from it on. One that holds
/// subvolumes of its own stays as it is: they would have to move one by
/// one, and a failure between two moves would leave it with part of its
/// data.
///
/// A cut-off is finished from what is on disk: a leftover that is not a
/// subvolume is an unfinished copy, and is made again; one that is a
/// subvolume is the old unit after the exchange, and is deleted
/// ([`settle`]).
fn return_to_root<E: Exec>(m: &Machine<E>, u: &str, vols: &BTreeSet<String>) -> Result<(), Error> {
    let at = |rel: &str| format!("{}/{rel}", layout::ROOT_SUBVOL);
    let tmp_rel = beside(u, PLAIN);
    let (unit, tmp) = (m.root.join(u), m.root.join(&tmp_rel));
    let nested = nested_in(vols, &at(u));
    if !nested.is_empty() {
        return Err(Error::Invalid(format!(
            "a package lists files in it, but it holds btrfs subvolumes of its own ({}), so it cannot become part of the system and its package files are in no snapshot; move those out of it, then restart",
            nested
                .iter()
                .map(|n| format!("/{u}/{n}"))
                .collect::<Vec<_>>()
                .join(", ")
        )));
    }
    if std::fs::symlink_metadata(&tmp).is_ok() {
        if vols.contains(&at(&tmp_rel)) {
            return Err(Error::Invalid(format!(
                "both it and /{tmp_rel} are subvolumes; keep the one with your data and delete the other"
            )));
        }
        crate::fail_point("appdata:return-leftover")?;
        remove(m, &tmp, false)?;
    }
    crate::fail_point("appdata:return-create")?;
    std::fs::create_dir(&tmp).map_err(crate::io_err(&tmp))?;
    if nocow(m, &unit) {
        m.exec.output("chattr", &["+C", &s(&tmp)])?;
    }
    m.exec
        .output("cp", &["-aTx", "--reflink=auto", &s(&unit), &s(&tmp)])?;
    m.exec.output("sync", &[])?;
    crate::fail_point("appdata:return-exchange")?;
    m.exec.output(
        "mv",
        &["--exchange", "--no-target-directory", &s(&unit), &s(&tmp)],
    )?;
    crate::fail_point("appdata:return-remove")?;
    remove(m, &tmp, true)
}

/// Where [`settle`] says which subvolumes a package took over stay as they
/// are, and why: one `PATH<TAB>WHY` line each, for [`refuse_update`].
/// Rewritten at every boot; gone when there are none.
pub const NOT_RETURNED: &str = "/var/lib/simurvan/appdata/not-returned";

fn save_not_returned<E: Exec>(m: &Machine<E>, left: &[(String, String)]) -> Result<(), Error> {
    let p = m.path(NOT_RETURNED);
    if left.is_empty() {
        return match std::fs::remove_file(&p) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(crate::io_err(&p)(e)),
            _ => Ok(()),
        };
    }
    let text = left.iter().fold(String::new(), |mut t, (u, why)| {
        let _ = writeln!(t, "{u}\t{}", why.replace(['\t', '\n'], " "));
        t
    });
    if let Some(dir) = p.parent() {
        std::fs::create_dir_all(dir).map_err(crate::io_err(dir))?;
    }
    crate::write_atomic(&p, text.as_bytes())
}

/// [`settle`]'s first part: every subvolume a package took over goes back
/// into the root ([`return_to_root`]), and one cut off after its exchange
/// is finished. Returns those that stay subvolumes, said in `done.left`
/// and in [`NOT_RETURNED`].
fn return_taken_over<E: Exec>(
    m: &Machine<E>,
    owned: &BTreeSet<String>,
    mounts: &[String],
    done: &mut Settled,
) -> Result<Vec<String>, Error> {
    let mut vols = subvolumes(m, &m.root)?;
    let at = |rel: &str| format!("{}/{rel}", layout::ROOT_SUBVOL);
    // A return cut off after its exchange: the old subvolume beside.
    let suffix = format!("{OURS}{PLAIN}");
    let olds: Vec<String> = vols
        .iter()
        .filter_map(|v| v.strip_prefix(&at("")))
        .filter_map(|rel| {
            let (dir, name) = rel.rsplit_once('/')?;
            let unit = name.strip_prefix('.')?.strip_suffix(&suffix)?;
            Some(format!("{dir}/{unit}"))
        })
        .filter(|u| DATA_ROOTS.iter().any(|t| within(u, t)))
        .collect();
    for u in olds {
        // It holds only what was copied (one holding subvolumes is never
        // copied; btrfs refuses to delete one that does).
        let step = crate::fail_point("appdata:return-remove")
            .and_then(|()| remove(m, &m.root.join(beside(&u, PLAIN)), true));
        match step {
            Ok(()) => done.returned.push(u),
            Err(e) => done.left.push((u, e.to_string())),
        }
        vols = subvolumes(m, &m.root)?;
    }
    let mut kept_vol = Vec::new();
    let mut not_returned = Vec::new();
    for u in taken_over(&m.root, owned, mounts, |rel| vols.contains(&at(rel))) {
        let step = match mount_inside(mounts, &u) {
            Some(mp) => Err(Error::Invalid(mounted_inside(mp))),
            None => return_to_root(m, &u, &vols),
        };
        match step {
            Ok(()) => done.returned.push(u),
            Err(e) => {
                not_returned.push((u.clone(), e.to_string()));
                kept_vol.push(u);
            }
        }
        vols = subvolumes(m, &m.root)?;
    }
    if let Err(e) = save_not_returned(m, &not_returned) {
        done.left.push((
            NOT_RETURNED.trim_start_matches('/').to_owned(),
            e.to_string(),
        ));
    }
    done.left.extend(not_returned);
    Ok(kept_vol)
}

/// What [`settle`] did with one unit.
enum Step {
    Converted,
    Nested,
    Cleared,
}

/// Remove a snapshot's empty stand-in for a subvolume at `path`: it holds
/// nothing, and only `rmdir` may remove it (renaming or exchanging one
/// aborts the filesystem's transaction).
fn drop_stand_in(path: &Path) -> Result<(), Error> {
    crate::fail_point("appdata:placeholder")?;
    std::fs::remove_dir(path).map_err(crate::io_err(path))
}

/// Make every directory unit of the running root its own subvolume. Run at
/// boot before any service starts (`simurvan-appdata.service`), so nothing
/// writes the unit while it is copied. Each unit: a subvolume beside it
/// (`.name.simurvan-new`), a reflinked copy (metadata only on btrfs), then
/// one `renameat2(RENAME_EXCHANGE)` makes the subvolume the unit, and the
/// old tree goes. A cut-off anywhere is finished by the next run from what
/// is on disk alone: a leftover that is a subvolume is an unfinished copy
/// (the unit is still the old tree), one that is not is the old tree after
/// the exchange. A unit that holds subvolumes of its own (a container
/// store on btrfs's own driver) is left as it is: a copy would make them
/// plain directories.
///
/// First, a subvolume a package took over ([`taken_over`]) goes back into
/// the root ([`return_to_root`]), so the package's files are in root
/// snapshots again; its data entries then become units of their own like
/// any other.
///
/// # Errors
///
/// Fails when the root is not simurvan's btrfs layout or its subvolumes
/// cannot be listed; one unit that fails is reported in `left`.
pub fn settle<E: Exec>(m: &Machine<E>) -> Result<Settled, Error> {
    if !m.is_root() {
        return Err(Error::NotRoot);
    }
    layout::check_to_finish(m)?;
    let db = read_db(&m.root)?;
    let owned = owned(&[&db]);
    let mounts = mount_points(m);
    let at = |rel: &str| format!("{}/{rel}", layout::ROOT_SUBVOL);
    let mut done = Settled::default();
    let kept_vol = return_taken_over(m, &owned, &mounts, &mut done)?;
    let waiting = pending(m).map_or(true, |w| !w.records.is_empty() || !w.unreadable.is_empty());
    let mut vols = subvolumes(m, &m.root)?;
    for u in units(&m.root, &owned, &mounts) {
        // Inside a subvolume that could not go back: it would nest there.
        if kept_vol.iter().any(|k| within(&u, k)) {
            continue;
        }
        let tmp_rel = beside(&u, "new");
        let (unit, tmp) = (m.root.join(&u), m.root.join(&tmp_rel));
        let step = (|| {
            if std::fs::symlink_metadata(&tmp).is_ok() {
                crate::fail_point("appdata:leftover")?;
                remove(m, &tmp, vols.remove(&at(&tmp_rel)))?;
            }
            // A return's unfinished copy, left when no package lists
            // anything here any more (the subvolume stayed the unit).
            let plain = m.root.join(beside(&u, PLAIN));
            if std::fs::symlink_metadata(&plain).is_ok() && !vols.contains(&at(&beside(&u, PLAIN)))
            {
                crate::fail_point("appdata:leftover")?;
                remove(m, &plain, false)?;
            }
            if vols.contains(&at(&u))
                || !std::fs::symlink_metadata(&unit).is_ok_and(|md| md.is_dir())
            {
                return Ok(None);
            }
            let inner = format!("{}/", at(&u));
            if vols.iter().any(|v| v.starts_with(&inner)) {
                return Ok(Some(Step::Nested));
            }
            if placeholder(m, &unit) {
                if waiting {
                    return Err(Error::Invalid(
                        "its data is in a kept root, not here (`simurvan doctor`)".into(),
                    ));
                }
                drop_stand_in(&unit)?;
                return Ok(Some(Step::Cleared));
            }
            crate::fail_point("appdata:create")?;
            copy_into_subvolume(m, &unit, &tmp)?;
            crate::fail_point("appdata:exchange")?;
            m.exec.output(
                "mv",
                &["--exchange", "--no-target-directory", &s(&unit), &s(&tmp)],
            )?;
            crate::fail_point("appdata:remove-old")?;
            remove(m, &tmp, false)?;
            Ok::<_, Error>(Some(Step::Converted))
        })();
        match step {
            Ok(Some(Step::Converted)) => {
                vols.insert(at(&u));
                done.converted.push(u);
            }
            Ok(Some(Step::Nested)) => done.nested.push(u),
            Ok(Some(Step::Cleared)) => done.cleared.push(u),
            Ok(None) => {}
            Err(e) => done.left.push((u, e.to_string())),
        }
    }
    Ok(done)
}

/// The carry record of one rollback.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Carry {
    /// The rollback's id: its kept root is `@.broken-<id>`.
    pub id: String,
    pub number: u32,
    /// `boot_id` of the boot the rollback ran in.
    pub boot: String,
    /// The person asked for it (`simurvan rollback --bring-back`): what
    /// the restored root wrote since is kept beside each unit.
    pub asked: bool,
    /// Units whose copy is in place; only the old one is left to remove.
    pub done: Vec<String>,
    /// Units whose place in the restored root was set aside, and where.
    pub aside: Vec<(String, String)>,
    /// The boot whose early carry began and did not end: cut off before
    /// any service started, so the next boot may finish it.
    pub begun: String,
    /// Written by the first version: its copies are `.NAME.simurvan-carry`.
    pub v1: bool,
}

/// A rollback id: a UTC stamp, letters and digits only.
fn valid_id(id: &str) -> bool {
    !id.is_empty() && id.bytes().all(|b| b.is_ascii_alphanumeric())
}

impl Carry {
    fn new(id: &str, number: u32, boot: String) -> Self {
        Self {
            id: id.to_owned(),
            number,
            boot,
            asked: false,
            done: Vec::new(),
            aside: Vec::new(),
            begun: String::new(),
            v1: false,
        }
    }
    /// The name its copy of a unit has beside the unit's place: its own
    /// per kept root, so another kept root carried in the same run never
    /// takes it for its own (the first version had one record, one name).
    fn copy_name(&self) -> String {
        if self.v1 {
            "carry".to_owned()
        } else {
            format!("carry-{}", self.id)
        }
    }
    /// The kept root it carries from (`@.broken-<id>`).
    #[must_use]
    pub fn kept(&self) -> String {
        format!("{}.broken-{}", layout::ROOT_SUBVOL, self.id)
    }
    fn copy(&self) -> String {
        format!("{}.rollback-{}", layout::ROOT_SUBVOL, self.id)
    }
    fn render(&self) -> String {
        let mut s = format!(
            "version={}\nid={}\nnumber={}\nboot={}\nasked={}\nbegun={}\n",
            if self.v1 { RECORD_V1 } else { RECORD_VERSION },
            self.id,
            self.number,
            self.boot,
            u8::from(self.asked),
            self.begun
        );
        for d in &self.done {
            let _ = writeln!(s, "done={d}");
        }
        for (u, a) in &self.aside {
            let _ = writeln!(s, "aside={u} {a}");
        }
        s
    }
    fn parse(text: &str) -> Option<Self> {
        let all = |key: &str| {
            text.lines()
                .filter_map(|l| l.strip_prefix(key).and_then(|r| r.strip_prefix('=')))
                .map(str::to_owned)
                .collect::<Vec<_>>()
        };
        let one = |key: &str| all(key).into_iter().next();
        let v1 = match one("version").as_deref() {
            Some(RECORD_V1) => true,
            Some(RECORD_VERSION) => false,
            _ => return None,
        };
        let id = one("id").filter(|i| valid_id(i))?;
        Some(Self {
            id,
            number: one("number")?.parse().ok()?,
            boot: one("boot").unwrap_or_default(),
            asked: one("asked").as_deref() == Some("1"),
            begun: one("begun").unwrap_or_default(),
            v1,
            done: all("done"),
            aside: all("aside")
                .into_iter()
                .filter_map(|l| l.split_once(' ').map(|(u, a)| (u.to_owned(), a.to_owned())))
                .collect(),
        })
    }
}

/// The carry records waiting, oldest rollback first (ids are UTC stamps),
/// and the paths of any that cannot be read.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Waiting {
    pub records: Vec<Carry>,
    pub unreadable: Vec<String>,
}

/// Every carry record waiting.
///
/// # Errors
///
/// Fails when [`CARRY_DIR`] is there but cannot be read; one record that
/// cannot be read is named in [`Waiting::unreadable`] and the rest are read.
pub fn pending<E: Exec>(m: &Machine<E>) -> Result<Waiting, Error> {
    adopt_v1(m)?;
    let dir = m.path(CARRY_DIR);
    let entries = match std::fs::read_dir(&dir) {
        Ok(entries) => entries,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Waiting::default()),
        Err(e) => return Err(crate::io_err(&dir)(e)),
    };
    // A name starting with `.` is a write in progress (`write_atomic`).
    let mut names: Vec<String> = entries
        .filter_map(Result::ok)
        .filter_map(|e| e.file_name().into_string().ok())
        .filter(|n| !n.starts_with('.'))
        .collect();
    names.sort();
    let mut out = Waiting::default();
    for name in names {
        match record(m, &name) {
            Ok(Some(c)) => out.records.push(c),
            Ok(None) => {}
            Err(_) => out.unreadable.push(format!("{CARRY_DIR}/{name}")),
        }
    }
    Ok(out)
}

/// The record of rollback `id`, if it waits.
fn record<E: Exec>(m: &Machine<E>, id: &str) -> Result<Option<Carry>, Error> {
    let p = record_path(m, id);
    match std::fs::read_to_string(&p) {
        Ok(t) => Carry::parse(&t)
            .filter(|c| c.id == id)
            .map(Some)
            .ok_or_else(|| {
                Error::Invalid(format!(
                    "{CARRY_DIR}/{id} cannot be read; check `simurvan doctor`, then remove it"
                ))
            }),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(crate::io_err(&p)(e)),
    }
}

fn record_path<E: Exec>(m: &Machine<E>, id: &str) -> PathBuf {
    m.path(&format!("{CARRY_DIR}/{id}"))
}

/// A record the first version kept at [`CARRY_V1`] moves to its place in
/// [`CARRY_DIR`] (one rename: cut off, it is either place). One that
/// cannot be parsed moves too, named `v1`, so it is said as unreadable.
fn adopt_v1<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let old = m.path(CARRY_V1);
    if !m.is_root() || std::fs::symlink_metadata(&old).is_err() {
        return Ok(());
    }
    // Read as bytes: one that is not text is kept and said like any other
    // that cannot be parsed, never a stop for the rest.
    let bytes = std::fs::read(&old).map_err(crate::io_err(&old))?;
    let name = std::str::from_utf8(&bytes)
        .ok()
        .and_then(Carry::parse)
        .map_or_else(|| "v1".to_owned(), |c| c.id);
    let dir = m.path(CARRY_DIR);
    std::fs::create_dir_all(&dir).map_err(crate::io_err(&dir))?;
    std::fs::rename(&old, dir.join(name)).map_err(crate::io_err(&old))
}

fn save<E: Exec>(m: &Machine<E>, c: &Carry) -> Result<(), Error> {
    crate::write_atomic(&record_path(m, &c.id), c.render().as_bytes())
}

/// Remove the record of rollback `id`: nothing of its kept root waits.
fn close<E: Exec>(m: &Machine<E>, id: &str) -> Result<(), Error> {
    let p = record_path(m, id);
    match std::fs::remove_file(&p) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(crate::io_err(&p)(e)),
        _ => Ok(()),
    }
}

/// This boot's `boot_id`.
#[must_use]
pub fn this_boot<E: Exec>(m: &Machine<E>) -> String {
    std::fs::read_to_string(m.path("/proc/sys/kernel/random/boot_id"))
        .map(|s| s.trim().to_owned())
        .unwrap_or_default()
}

/// Record, before its swap, that rollback `id` to `number` has data to
/// carry. Called by `simurvan rollback`. The records of earlier kept roots
/// stay; a bring-back asked for one of them waits again, said on stderr:
/// at the next boot it would put their older data in place of what this
/// rollback carries.
///
/// # Errors
///
/// Fails when a record cannot be read or written; the rollback then stops.
pub fn begin<E: Exec>(m: &Machine<E>, id: &str, number: u32) -> Result<(), Error> {
    for mut c in pending(m)?.records.into_iter().filter(|c| c.asked) {
        c.asked = false;
        save(m, &c)?;
        crate::warn(&format!(
            "simurvan: the data in {k} you asked to bring back stays there for now; after the restart, `sudo simurvan rollback --bring-back {k}` brings it in",
            k = c.kept()
        ));
    }
    save(m, &Carry::new(id, number, this_boot(m)))
}

/// Drop the record of rollback `id`, which was taken back.
pub fn forget<E: Exec>(m: &Machine<E>, id: &str) {
    let _ = close(m, id);
}

/// `simurvan rollback --bring-back [KEPT]`: move the units of the kept root
/// (the newest one whose data waits, or `kept`, an `@.broken-<id>`) at the
/// next boot, before any service, keeping what the restored root wrote in
/// their places beside them. Returns the kept root's name. Other records
/// are left as they are.
///
/// # Errors
///
/// Fails without root, while an update or rollback runs, while a rollback
/// waits for its restart (its data
/// moves as the machine shuts down; asked for now, older data would land
/// on top of it at the next boot), or when nothing names a kept root.
pub fn ask<E: Exec>(m: &Machine<E>, kept: Option<&str>) -> Result<String, Error> {
    if !m.is_root() {
        return Err(Error::NotRoot);
    }
    // A rollback holds it from before its record to its restart mark, so
    // a bring-back is either before it (put on hold by `begin`) or refused
    // below.
    let _lock = crate::update::lock(m)?;
    if crate::rollback::reboot_pending(m).is_some() {
        return Err(Error::Busy(
            "a rollback waits for this computer's restart, and its app and service data moves in as it shuts down: restart first, then bring back".into(),
        ));
    }
    let records = pending(m)?.records;
    let id = match kept {
        Some(k) => kept_id(k)?,
        None => records.last().map(|c| c.id.clone()).ok_or_else(|| {
            Error::Invalid(
                "no rollback has data waiting; name a kept root: `sudo simurvan rollback --bring-back @.broken-<id>`".into(),
            )
        })?,
    };
    let mut c = records
        .into_iter()
        .find(|c| c.id == id)
        .unwrap_or_else(|| Carry::new(&id, 0, String::new()));
    c.asked = true;
    save(m, &c)?;
    Ok(c.kept())
}

/// The rollback id of kept root `kept` (`@.broken-<id>`).
fn kept_id(kept: &str) -> Result<String, Error> {
    let prefix = format!("{}.broken-", layout::ROOT_SUBVOL);
    kept.strip_prefix(&prefix)
        .filter(|i| valid_id(i))
        .map(str::to_owned)
        .ok_or_else(|| {
            Error::Invalid(format!(
                "{kept} is not a kept root (they are named {prefix}<id>)"
            ))
        })
}

/// Whether this is early boot, before `sysinit.target` is reached: no
/// ordinary service has started. Started at any other time (by
/// [`arm_shutdown`]), `simurvan-appdata.service` does nothing at start.
#[must_use]
pub fn at_early_boot<E: Exec>(m: &Machine<E>) -> bool {
    m.exec
        .output("systemctl", &["is-active", "--quiet", "sysinit.target"])
        .is_err()
}

/// Make sure `simurvan-appdata.service` is active in this boot, so its stop
/// carries a rollback's data at shutdown: on the boot the update that
/// brought it was installed in, it was enabled but not started.
///
/// # Errors
///
/// Fails when systemd cannot start it.
pub fn arm_shutdown<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    m.exec
        .output("systemctl", &["start", "simurvan-appdata.service"])
        .map(drop)
}

/// When [`carry`] runs.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum When {
    /// Early boot, before any service.
    Boot,
    /// Shutdown, after every service stopped.
    Shutdown,
}

/// A unit whose data was last written by a newer version of the package
/// it belongs to than the restored root has.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Newer {
    pub unit: String,
    pub package: String,
    pub wrote: String,
    /// The restored root's version; `None` when it does not have it.
    pub restored: Option<String>,
}

/// What [`carry`] did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Carried {
    pub kept_as: String,
    pub moved: Vec<String>,
    /// Units whose place the restored root had filled, and where that is.
    pub aside: Vec<(String, String)>,
    /// Units left in the kept root, with why.
    pub left: Vec<(String, String)>,
    pub newer: Vec<Newer>,
}

/// The device of the btrfs mounted at `/`.
fn root_device<E: Exec>(m: &Machine<E>) -> Result<String, Error> {
    let text = std::fs::read_to_string(m.path("/proc/self/mountinfo")).unwrap_or_default();
    let mounts = layout::parse_mountinfo(&text);
    layout::mounted_at(&mounts, "/")
        .filter(|mt| mt.fs_type == "btrfs")
        .map(|mt| mt.source.clone())
        .ok_or_else(|| Error::Layout("/ is not btrfs".into()))
}

/// The boot before this one in the journal (`journalctl --list-boots`),
/// as `boot_id` writes it; empty when the journal does not say.
fn previous_boot<E: Exec>(m: &Machine<E>) -> String {
    m.exec
        .output("journalctl", &["--list-boots", "--no-pager", "-q"])
        .ok()
        .and_then(|o| {
            o.lines().find_map(|l| {
                let mut f = l.split_whitespace();
                (f.next() == Some("-1")).then(|| f.next().map(str::to_owned))?
            })
        })
        .unwrap_or_default()
}

/// Two `boot_id`s are the same boot (journalctl writes them without `-`).
fn same_boot(a: &str, b: &str) -> bool {
    let n = |s: &str| s.replace('-', "").to_ascii_lowercase();
    !a.is_empty() && n(a) == n(b)
}

/// Move the data units of every kept root whose time it is into `@` (see
/// the module): the rollback's own at the shutdown after it or at the
/// restored root's first boot, and those asked for at boot. Oldest rollback
/// first, so the newest data ends in place. One result per kept root that
/// moved or failed; none when nothing waits, or nothing may move now.
///
/// A result fails when the top level cannot be mounted or read, or the
/// record cannot be updated; one unit that fails is reported in `left`
/// and stays in the kept root, never deleted. One kept root failing does
/// not stop the next.
pub fn carry<E: Exec>(m: &Machine<E>, when: When) -> Vec<Result<Carried, Error>> {
    let records = match pending(m) {
        Ok(w) => w.records,
        Err(e) => return vec![Err(e)],
    };
    let now = this_boot(m);
    let before = match when {
        When::Boot if !records.is_empty() => previous_boot(m),
        _ => String::new(),
    };
    records
        .into_iter()
        .filter_map(|c| carry_record(m, c, when, (&now, &before)).transpose())
        .collect()
}

/// [`carry`] for record `c`; `None` when its time has not come. `boots`:
/// this boot and the one before it.
fn carry_record<E: Exec>(
    m: &Machine<E>,
    mut c: Carry,
    when: When,
    (now, before): (&str, &str),
) -> Result<Option<Carried>, Error> {
    let replace = match when {
        When::Shutdown => !c.asked && same_boot(&c.boot, now),
        // The restored root's first boot, or the boot after one whose
        // early carry was cut off: no service has run on it yet.
        When::Boot => {
            !c.asked
                && !same_boot(&c.boot, now)
                && (same_boot(&c.boot, before) || same_boot(&c.begun, before))
        }
    };
    let asked_now = c.asked && when == When::Boot;
    if !replace && !asked_now {
        return Ok(None);
    }
    if when == When::Boot {
        // Cut off from here, the next boot finishes it; ended (done or
        // not, by any error), services start, and nothing moves on its own
        // after.
        now.clone_into(&mut c.begun);
        save(m, &c)?;
    }
    let result = carry_on_top(m, &mut c, replace);
    if when == When::Boot && !matches!(&result, Ok(Some(done)) if done.left.is_empty()) {
        return end_early_carry(m, &c.id, result);
    }
    result
}

/// Mount the top level and carry there; unmounted again however it ends.
fn carry_on_top<E: Exec>(
    m: &Machine<E>,
    c: &mut Carry,
    replace: bool,
) -> Result<Option<Carried>, Error> {
    let device = root_device(m)?;
    let top_dir = m.path(crate::rollback::TOP);
    std::fs::create_dir_all(&top_dir).map_err(crate::io_err(&top_dir))?;
    m.exec.output(
        "mount",
        &[
            "-t",
            "btrfs",
            "-o",
            "subvolid=5",
            &device,
            crate::rollback::TOP,
        ],
    )?;
    let result = carry_mounted(m, c, &top_dir, replace);
    let _ = m.exec.output("sync", &[]);
    let _ = m.exec.output("umount", &[crate::rollback::TOP]);
    result
}

/// An early carry of rollback `id` ended with data still in its kept root
/// (`result`): services start now, so the next boot may not replace what
/// they write. The carry's own error is never hidden by one closing its
/// record.
fn end_early_carry<E: Exec>(
    m: &Machine<E>,
    id: &str,
    result: Result<Option<Carried>, Error>,
) -> Result<Option<Carried>, Error> {
    let closed = match record(m, id) {
        Ok(Some(mut left)) if !left.begun.is_empty() => {
            left.begun.clear();
            save(m, &left)
        }
        Ok(_) => Ok(()),
        Err(e) => Err(e),
    };
    match (result, closed) {
        (result, Ok(())) => result,
        (Ok(_), Err(e)) => Err(e),
        (Err(first), Err(e)) => Err(Error::Invalid(format!(
            "{first}; and the record of this boot's carry could not be closed: {e}"
        ))),
    }
}

fn carry_mounted<E: Exec>(
    m: &Machine<E>,
    c: &mut Carry,
    top: &Path,
    replace: bool,
) -> Result<Option<Carried>, Error> {
    let root_name = layout::ROOT_SUBVOL;
    // The rollback got past its swap: `@` is its copy (still marked), or
    // its old root has the kept name.
    let committed = crate::rollback::committed_id(top, &c.id);
    if !committed {
        if !crate::rollback::pending(m) {
            // Taken back: there is nothing to carry.
            let _ = close(m, &c.id);
        }
        return Ok(None);
    }
    let from_name = [c.kept(), c.copy()]
        .into_iter()
        .find(|n| top.join(n).is_dir() && !crate::rollback::marked_id(&top.join(n), &c.id))
        .ok_or_else(|| Error::Invalid(format!("{} is gone", c.kept())))?;
    let (from, to) = (top.join(&from_name), top.join(root_name));
    let (from_db, to_db) = (read_db(&from).unwrap_or_default(), read_db(&to)?);
    let owned = owned(&[&from_db, &to_db]);
    let vols = subvolumes(m, top)?;
    let mut out = Carried {
        kept_as: c.kept(),
        ..Carried::default()
    };
    let mounts = mount_points(m);
    let from_units = units(&from, &owned, &mounts);
    for u in &from_units {
        match carry_one(m, c, (&from, &from_name), &to, u, &vols) {
            Ok(true) => out.moved.push(u.clone()),
            Ok(false) => {}
            Err(e) => out.left.push((u.clone(), e.to_string())),
        }
    }
    if replace {
        // The snapshot's stand-ins for subvolumes the kept root no longer
        // has: no data comes for them.
        for u in units(&to, &owned, &mounts) {
            let p = to.join(&u);
            // Both lists are sorted ([`units`]).
            if from_units.binary_search(&u).is_err()
                && placeholder(m, &p)
                && let Err(e) = drop_stand_in(&p)
            {
                out.left.push((u, e.to_string()));
            }
        }
    }
    // What the restored root held in a unit's place: a copy of the
    // snapshot (in the snapshot still) when nothing has run on it yet,
    // else the restored root's own data, kept for the person.
    for (u, aside) in std::mem::take(&mut c.aside) {
        let p = to.join(&aside);
        if replace && std::fs::symlink_metadata(&p).is_ok() {
            crate::fail_point("appdata:drop-aside")?;
            remove(m, &p, vols.contains(&format!("{root_name}/{aside}")))?;
        } else if !replace {
            out.aside.push((u, format!("/{aside}")));
        }
    }
    out.newer = newer(&out.moved, &from_db, &to_db);
    // A run that found the work done (an earlier one was cut off after
    // its report) leaves that report as it is.
    if !(out.moved.is_empty() && out.aside.is_empty() && out.left.is_empty()) {
        report(&to, &this_boot(m), c.number, &out)?;
    }
    if out.left.is_empty() {
        crate::fail_point("appdata:close")?;
        close(m, &c.id)?;
    } else {
        save(m, c)?;
    }
    Ok(Some(out))
}

/// Move unit `u` from the kept root into `to`. `Ok(false)`: it was moved
/// before.
fn carry_one<E: Exec>(
    m: &Machine<E>,
    c: &mut Carry,
    (from, from_name): (&Path, &str),
    to: &Path,
    u: &str,
    vols: &BTreeSet<String>,
) -> Result<bool, Error> {
    let (src, dst) = (from.join(u), to.join(u));
    let Ok(meta) = std::fs::symlink_metadata(&src) else {
        return Ok(false);
    };
    let tmp = to.join(beside(u, &c.copy_name()));
    if c.done.iter().any(|d| d == u) {
        // The copy is whole: into place, if it is not yet (what took the
        // place since is set aside); then the old one goes.
        if std::fs::symlink_metadata(&tmp).is_ok() {
            clear_place(m, c, to, u)?;
            std::fs::rename(&tmp, &dst).map_err(crate::io_err(&tmp))?;
        } else if std::fs::symlink_metadata(&dst).is_err() {
            return Err(Error::Invalid(format!(
                "its copy is gone from the restored system; it stays in {from_name}"
            )));
        }
        crate::fail_point("appdata:remove-carried")?;
        remove(m, &src, false)?;
        return Ok(true);
    }
    let src_vol = vols.contains(&format!("{from_name}/{u}"));
    let inner = format!("{from_name}/{u}/");
    if !src_vol && vols.iter().any(|v| v.starts_with(&inner)) {
        return Err(Error::Invalid(
            "it holds btrfs subvolumes of its own, which a copy would make plain directories"
                .into(),
        ));
    }
    clear_place(m, c, to, u)?;
    parents(from, to, u)?;
    if src_vol {
        // One rename, whatever its size: a subvolume may move across
        // subvolumes (fs/btrfs/inode.c, btrfs_rename).
        crate::fail_point("appdata:move")?;
        std::fs::rename(&src, &dst).map_err(crate::io_err(&src))?;
        return Ok(true);
    }
    if std::fs::symlink_metadata(&tmp).is_ok() {
        remove(m, &tmp, meta.is_dir())?;
    }
    crate::fail_point("appdata:carry-copy")?;
    if meta.is_dir() {
        copy_into_subvolume(m, &src, &tmp)?;
    } else {
        m.exec
            .output("cp", &["-a", "--reflink=auto", &s(&src), &s(&tmp)])?;
        m.exec.output("sync", &[])?;
    }
    // Whole and on disk: recorded before it goes into place, so a cut-off
    // from here is finished from the record (above).
    c.done.push(u.to_owned());
    save(m, c)?;
    crate::fail_point("appdata:place")?;
    std::fs::rename(&tmp, &dst).map_err(crate::io_err(&tmp))?;
    crate::fail_point("appdata:remove-carried")?;
    remove(m, &src, false)?;
    Ok(true)
}

/// Empty unit `u`'s place in `to` for the kept root's copy: a snapshot's
/// stand-in goes, anything else is set aside (recorded first) as
/// `.NAME.simurvan-kept-<id>`.
fn clear_place<E: Exec>(m: &Machine<E>, c: &mut Carry, to: &Path, u: &str) -> Result<(), Error> {
    let dst = to.join(u);
    if std::fs::symlink_metadata(&dst).is_ok() && placeholder(m, &dst) {
        // The snapshot's stand-in for the subvolume being moved.
        drop_stand_in(&dst)?;
    }
    if std::fs::symlink_metadata(&dst).is_err() {
        return Ok(());
    }
    let aside = beside(u, &format!("{KEPT}{}", c.id));
    if std::fs::symlink_metadata(to.join(&aside)).is_ok() {
        return Err(Error::Invalid(format!(
            "the restored system has both /{u} and /{aside}"
        )));
    }
    let entry = (u.to_owned(), aside.clone());
    if !c.aside.contains(&entry) {
        c.aside.push(entry);
        save(m, c)?;
    }
    crate::fail_point("appdata:aside")?;
    std::fs::rename(&dst, to.join(&aside)).map_err(crate::io_err(&dst))
}

/// Make the directories above `u` that `to` lacks, each with the owner and
/// mode it has in `from`.
fn parents(from: &Path, to: &Path, u: &str) -> Result<(), Error> {
    use std::os::unix::fs::{MetadataExt, PermissionsExt};
    let mut rel = PathBuf::new();
    let parts: Vec<&str> = u.split('/').collect();
    for part in &parts[..parts.len().saturating_sub(1)] {
        rel.push(part);
        let d = to.join(&rel);
        if std::fs::symlink_metadata(&d).is_ok() {
            continue;
        }
        let md = std::fs::metadata(from.join(&rel)).map_err(crate::io_err(&d))?;
        std::fs::create_dir(&d).map_err(crate::io_err(&d))?;
        std::fs::set_permissions(&d, std::fs::Permissions::from_mode(md.mode() & 0o7777))
            .map_err(crate::io_err(&d))?;
        if crate::effective_uid() == Some(0) {
            std::os::unix::fs::chown(&d, Some(md.uid()), Some(md.gid()))
                .map_err(crate::io_err(&d))?;
        }
    }
    Ok(())
}

/// The package unit `u` belongs to in `db`: the one that lists the
/// nearest directory above it below its data root, else one named as its
/// first part (`var/lib/docker`: docker).
fn owner_of(u: &str, db: &Db) -> Option<String> {
    let root = DATA_ROOTS.iter().find(|r| within(u, r))?;
    let lists = |p: &str| {
        db.iter()
            .find(|(_, (_, files))| files.iter().any(|f| f.trim_end_matches('/') == p))
            .map(|(n, _)| n.clone())
    };
    let mut p = u;
    while let Some((up, _)) = p.rsplit_once('/') {
        if up.len() <= root.len() {
            break;
        }
        if let Some(n) = lists(up) {
            return Some(n);
        }
        p = up;
    }
    let first = u[root.len() + 1..].split('/').next()?;
    db.contains_key(first).then(|| first.to_owned())
}

/// The units in `moved` whose package `from_db` has newer than `to_db`.
#[must_use]
pub fn newer(moved: &[String], from_db: &Db, to_db: &Db) -> Vec<Newer> {
    moved
        .iter()
        .filter_map(|u| {
            let package = owner_of(u, from_db)?;
            let wrote = from_db.get(&package)?.0.clone();
            let restored = to_db.get(&package).map(|p| p.0.clone());
            let older = restored
                .as_deref()
                .is_none_or(|r| vercmp(&wrote, r) == std::cmp::Ordering::Greater);
            older.then(|| Newer {
                unit: u.clone(),
                package,
                wrote,
                restored,
            })
        })
        .collect()
}

/// What a rollback to snapshot `number` will carry, said before it runs:
/// how many units, and which were written by a newer version than the
/// snapshot has.
#[must_use]
pub fn preview<E: Exec>(m: &Machine<E>, number: u32) -> (usize, Vec<Newer>) {
    let live = read_db(&m.root).unwrap_or_default();
    let snap = read_db(&m.path(&format!("/.snapshots/{number}/snapshot"))).unwrap_or_default();
    let all = units(&m.root, &owned(&[&live, &snap]), &mount_points(m));
    let n = newer(&all, &live, &snap);
    (all.len(), n)
}

/// Write [`REPORT`] into the root at `to`: one part per kept root, each
/// starting with its `rollback=` and `from=` lines; the parts of the kept
/// roots carried in this boot (`boot`) stay, an earlier boot's go.
fn report(to: &Path, boot: &str, number: u32, c: &Carried) -> Result<(), Error> {
    let path = to.join(REPORT.trim_start_matches('/'));
    let this_boot = format!("boot={boot}");
    let mut s = std::fs::read_to_string(&path)
        .ok()
        .filter(|t| !boot.is_empty() && t.lines().any(|l| l == this_boot))
        .unwrap_or_else(|| format!("version={REPORT_VERSION}\n{this_boot}\n"));
    let _ = write!(s, "rollback={number}\nfrom={}\n", c.kept_as);
    for u in &c.moved {
        let _ = writeln!(s, "moved=/{u}");
    }
    for (u, a) in &c.aside {
        let _ = writeln!(s, "aside=/{u} {a}");
    }
    for (u, why) in &c.left {
        let _ = writeln!(s, "left=/{u} {}", why.replace('\n', " "));
    }
    for n in &c.newer {
        let _ = writeln!(
            s,
            "newer=/{} {} {} {}",
            n.unit,
            n.package,
            n.wrote,
            n.restored.as_deref().unwrap_or("-")
        );
    }
    crate::write_atomic(&path, s.as_bytes())
}

/// The last carry's report, as `(key, value)` lines.
#[must_use]
pub fn read_report<E: Exec>(m: &Machine<E>) -> Vec<(String, String)> {
    std::fs::read_to_string(m.path(REPORT))
        .unwrap_or_default()
        .lines()
        .filter_map(|l| l.split_once('=').map(|(k, v)| (k.to_owned(), v.to_owned())))
        .collect()
}

/// pacman's version order (libalpm's `alpm_pkg_vercmp`): `epoch:version-rel`.
#[must_use]
pub fn vercmp(left: &str, right: &str) -> std::cmp::Ordering {
    use std::cmp::Ordering;
    fn split(v: &str) -> (&str, &str, Option<&str>) {
        let (epoch, rest) = match v.split_once(':') {
            Some((e, r)) if e.bytes().all(|c| c.is_ascii_digit()) => (e, r),
            _ => ("0", v),
        };
        match rest.rsplit_once('-') {
            Some((ver, rel)) => (epoch, ver, Some(rel)),
            None => (epoch, rest, None),
        }
    }
    let (epoch_l, ver_l, rel_l) = split(left);
    let (epoch_r, ver_r, rel_r) = split(right);
    rpmvercmp(epoch_l, epoch_r)
        .then_with(|| rpmvercmp(ver_l, ver_r))
        .then_with(|| match (rel_l, rel_r) {
            (Some(l), Some(r)) => rpmvercmp(l, r),
            _ => Ordering::Equal,
        })
}

/// libalpm's `rpmvercmp`: runs of digits or of letters compared run by
/// run (numbers as numbers), a number newer than letters, a longer
/// separator newer; at the end, what has a letter run left is older.
fn rpmvercmp(left: &str, right: &str) -> std::cmp::Ordering {
    use std::cmp::Ordering;
    /// The end of the run of `digits` (or of letters) starting at `from`.
    fn run_end(s: &[u8], from: usize, digits: bool) -> usize {
        s[from..]
            .iter()
            .position(|c| {
                if digits {
                    !c.is_ascii_digit()
                } else {
                    !c.is_ascii_alphabetic()
                }
            })
            .map_or(s.len(), |n| from + n)
    }
    fn skip_separators(s: &[u8], from: usize) -> usize {
        s[from..]
            .iter()
            .position(u8::is_ascii_alphanumeric)
            .map_or(s.len(), |n| from + n)
    }
    fn trim_zeros(s: &[u8]) -> &[u8] {
        let n = s.iter().take_while(|&&c| c == b'0').count();
        &s[n.min(s.len().saturating_sub(1))..]
    }
    if left == right {
        return Ordering::Equal;
    }
    let (one, two) = (left.as_bytes(), right.as_bytes());
    let (mut at_one, mut at_two) = (0, 0);
    loop {
        let (sep_one, sep_two) = (skip_separators(one, at_one), skip_separators(two, at_two));
        if sep_one >= one.len() || sep_two >= two.len() {
            at_one = sep_one;
            at_two = sep_two;
            break;
        }
        if sep_one - at_one != sep_two - at_two {
            return (sep_one - at_one).cmp(&(sep_two - at_two));
        }
        let digits = one[sep_one].is_ascii_digit();
        let (end_one, end_two) = (run_end(one, sep_one, digits), run_end(two, sep_two, digits));
        if end_two == sep_two {
            // Different kinds: a number is newer than letters.
            return if digits {
                Ordering::Greater
            } else {
                Ordering::Less
            };
        }
        let (run_one, run_two) = (&one[sep_one..end_one], &two[sep_two..end_two]);
        let ord = if digits {
            let (n_one, n_two) = (trim_zeros(run_one), trim_zeros(run_two));
            n_one.len().cmp(&n_two.len()).then(n_one.cmp(n_two))
        } else {
            run_one.cmp(run_two)
        };
        if ord != Ordering::Equal {
            return ord;
        }
        at_one = end_one;
        at_two = end_two;
    }
    match (one.get(at_one), two.get(at_two)) {
        (None, None) => Ordering::Equal,
        (None, Some(c)) => {
            if c.is_ascii_alphabetic() {
                Ordering::Greater
            } else {
                Ordering::Less
            }
        }
        (Some(c), _) => {
            if c.is_ascii_alphabetic() {
                Ordering::Less
            } else {
                Ordering::Greater
            }
        }
    }
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::failpoint;
    use crate::pkgfiles::tests::add_pkg;
    use std::cell::RefCell;

    /// In the stand-in btrfs a subvolume is a directory holding this file.
    const SUBVOL: &str = ".stand-in-subvolume";
    const B0: &str = "11111111-2222-3333-4444-555555555555";
    const B1: &str = "99999999-8888-7777-6666-555555555555";
    const ID: &str = "20261222T000000Z";

    fn put(p: &Path, s: &str) {
        assert!(std::fs::create_dir_all(p.parent().unwrap_or(p)).is_ok());
        assert!(std::fs::write(p, s).is_ok());
    }

    fn read(p: &Path) -> String {
        std::fs::read_to_string(p).unwrap_or_else(|_| "<none>".into())
    }

    fn is_vol(p: &Path) -> bool {
        std::fs::symlink_metadata(p).is_ok_and(|m| m.is_dir()) && p.join(SUBVOL).is_file()
    }

    /// Copy `from` into `to` as `cp -a` would: subvolumes below become
    /// plain directories (`plain`), or empty ones as a snapshot leaves them.
    /// The mode that marks a placeholder in the stand-in btrfs (btrfs marks
    /// it by its inode number, which a test's files cannot have); it moves
    /// with the directory, as the real one does.
    const PLACEHOLDER_MODE: u32 = 0o1555;

    /// A placeholder btrfs would show: a snapshot's empty stand-in for a
    /// nested subvolume.
    fn is_placeholder(p: &Path) -> bool {
        use std::os::unix::fs::PermissionsExt;
        std::fs::symlink_metadata(p)
            .is_ok_and(|m| m.is_dir() && m.permissions().mode() & 0o7777 == PLACEHOLDER_MODE)
            && std::fs::read_dir(p).is_ok_and(|mut d| d.next().is_none())
    }

    fn copy(from: &Path, to: &Path, snapshot: bool) -> std::io::Result<()> {
        copy_as(from, to, if snapshot { Cp::Snapshot } else { Cp::Plain })
    }

    /// How a copy treats the subvolumes below its source.
    #[derive(Clone, Copy, PartialEq)]
    enum Cp {
        /// `cp -a`: as plain directories, with their contents.
        Plain,
        /// A snapshot: each as btrfs's stand-in.
        Snapshot,
        /// `cp -ax`: each as an empty plain directory (another device).
        OneFs,
    }

    fn copy_as(from: &Path, to: &Path, how: Cp) -> std::io::Result<()> {
        let snapshot = how == Cp::Snapshot;
        let md = std::fs::symlink_metadata(from)?;
        if md.file_type().is_symlink() {
            return std::os::unix::fs::symlink(std::fs::read_link(from)?, to);
        }
        if !md.is_dir() {
            return std::fs::copy(from, to).map(drop);
        }
        std::fs::create_dir_all(to)?;
        for e in std::fs::read_dir(from)? {
            let e = e?;
            if e.file_name() == SUBVOL {
                continue;
            }
            let (src, dst) = (e.path(), to.join(e.file_name()));
            if snapshot && (is_vol(&src) || is_placeholder(&src)) {
                use std::os::unix::fs::PermissionsExt;
                std::fs::create_dir(&dst)?;
                std::fs::set_permissions(&dst, std::fs::Permissions::from_mode(PLACEHOLDER_MODE))?;
            } else if how == Cp::OneFs && is_vol(&src) {
                std::fs::create_dir(&dst)?;
            } else {
                copy_as(&src, &dst, how)?;
            }
        }
        Ok(())
    }

    fn vols_under(p: &Path, top: &Path, out: &mut Vec<String>) {
        let Ok(d) = std::fs::read_dir(p) else { return };
        for e in d.filter_map(Result::ok) {
            let q = e.path();
            if std::fs::symlink_metadata(&q).is_ok_and(|m| m.is_dir()) {
                if is_vol(&q) {
                    let rel = q.strip_prefix(top).unwrap_or(&q);
                    out.push(rel.to_string_lossy().into_owned());
                }
                vols_under(&q, top, out);
            }
        }
    }

    /// The machine's programs, on the stand-in btrfs whose top level is
    /// `top`.
    struct Fs {
        top: PathBuf,
        boots: RefCell<String>,
    }

    impl std::fmt::Debug for Fs {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.write_str("Fs")
        }
    }

    impl Fs {
        fn run(&self, program: &str, args: &[&str]) -> Result<String, Error> {
            let io = |e: std::io::Error| Error::Invalid(format!("{program}: {e}"));
            let nested = |p: &Path| {
                let mut v = Vec::new();
                vols_under(p, &self.top, &mut v);
                !v.is_empty()
            };
            match (program, args) {
                ("mount" | "umount" | "sync" | "chattr", _) => Ok(String::new()),
                ("lsattr", [_, p]) => Ok(format!("---------------------- {p}\n")),
                ("journalctl", _) => Ok(self.boots.borrow().clone()),
                ("btrfs", ["subvolume", "list", _]) => {
                    let mut v = Vec::new();
                    vols_under(&self.top, &self.top, &mut v);
                    Ok(v.iter().fold(String::new(), |mut o, p| {
                        let _ = writeln!(o, "ID 300 gen 9 top level 5 path {p}");
                        o
                    }))
                }
                ("btrfs", ["subvolume", "create", p]) => {
                    std::fs::create_dir(p).map_err(io)?;
                    std::fs::write(Path::new(p).join(SUBVOL), "").map_err(io)?;
                    Ok(String::new())
                }
                ("btrfs", ["subvolume", "snapshot", src, dst]) => {
                    copy(Path::new(src), Path::new(dst), true).map_err(io)?;
                    std::fs::write(Path::new(dst).join(SUBVOL), "").map_err(io)?;
                    Ok(String::new())
                }
                ("stat", ["-c", "%i", "--", p]) => Ok(if is_placeholder(Path::new(p)) {
                    "2\n".into()
                } else {
                    "1000\n".into()
                }),
                ("btrfs", ["subvolume", "delete", p]) => {
                    let p = Path::new(p);
                    if !is_vol(p) || nested(p) {
                        return Err(Error::Invalid(format!(
                            "btrfs: cannot delete {}",
                            p.display()
                        )));
                    }
                    std::fs::remove_dir_all(p)
                        .map_err(io)
                        .map(|()| String::new())
                }
                ("mv", ["--exchange", "--no-target-directory", a, b]) => {
                    assert!(
                        !is_placeholder(Path::new(a)) && !is_placeholder(Path::new(b)),
                        "an exchange with a snapshot's placeholder aborts btrfs's transaction: the filesystem goes read-only"
                    );
                    let t = PathBuf::from(format!("{a}.x"));
                    std::fs::rename(a, &t).map_err(io)?;
                    std::fs::rename(b, a).map_err(io)?;
                    std::fs::rename(&t, b).map_err(io).map(|()| String::new())
                }
                ("cp", ["-aT", "--reflink=auto", src, dst]) => {
                    copy(Path::new(src), Path::new(dst), false)
                        .map_err(io)
                        .map(|()| String::new())
                }
                ("cp", ["-aTx", "--reflink=auto", src, dst]) => {
                    copy_as(Path::new(src), Path::new(dst), Cp::OneFs)
                        .map_err(io)
                        .map(|()| String::new())
                }
                ("cp", ["-a", "--reflink=auto", src, dst]) => {
                    copy(Path::new(src), Path::new(dst), false)
                        .map_err(io)
                        .map(|()| String::new())
                }
                ("rm", ["-rf", "--one-file-system", "--", p]) => {
                    let p = Path::new(p);
                    if is_vol(p) || nested(p) {
                        return Err(Error::Invalid(format!("rm: skipping {}", p.display())));
                    }
                    match std::fs::symlink_metadata(p) {
                        Ok(m) if m.is_dir() => std::fs::remove_dir_all(p).map_err(io)?,
                        Ok(_) => std::fs::remove_file(p).map_err(io)?,
                        Err(_) => {}
                    }
                    Ok(String::new())
                }
                _ => Err(Error::Invalid(format!(
                    "the stand-in machine has no `{program} {}`",
                    args.join(" ")
                ))),
            }
        }
    }

    impl Exec for Fs {
        fn output(&self, program: &str, args: &[&str]) -> Result<String, Error> {
            let cmd = format!("{program} {}", args.join(" "));
            failpoint::step(&format!("run: {cmd}"));
            let out = self.run(program, args);
            failpoint::step(&format!("ran: {cmd}"));
            out
        }
        fn live(&self, program: &str, args: &[&str]) -> Result<i32, Error> {
            self.output(program, args).map(|_| 0)
        }
    }

    /// A machine: btrfs top level with `@` and `@snapshots`.
    struct World {
        _t: tempfile::TempDir,
        top: PathBuf,
    }

    impl World {
        fn root(&self, name: &str) -> PathBuf {
            self.top.join(name)
        }
        /// The machine as it runs root `name`, in boot `boot`.
        fn at(&self, name: &str, boot: &str) -> Machine<Fs> {
            let r = self.root(name);
            put(
                &r.join("proc/sys/kernel/random/boot_id"),
                &format!("{boot}\n"),
            );
            Machine {
                root: r,
                exec: Fs {
                    top: self.top.clone(),
                    boots: RefCell::new(format!(
                        "-1 {} Mon\n 0 {} Tue\n",
                        B0.replace('-', ""),
                        boot.replace('-', "")
                    )),
                },
                arch: crate::Arch::X86_64,
            }
        }
        fn snapshot(&self, n: u32) {
            let fs = Fs {
                top: self.top.clone(),
                boots: RefCell::default(),
            };
            let dst = self.root(&format!("@snapshots/{n}"));
            assert!(std::fs::create_dir_all(&dst).is_ok());
            assert!(
                fs.run(
                    "btrfs",
                    &[
                        "subvolume",
                        "snapshot",
                        &s(&self.root("@")),
                        &s(&dst.join("snapshot"))
                    ]
                )
                .is_ok()
            );
        }
        /// What `simurvan rollback N` does to the subvolumes (rollback.rs
        /// is tested on its own): the record, the copy, the swap, the
        /// kept name.
        fn rollback(&self, n: u32) {
            self.rollback_as(ID, B0, n);
        }
        /// [`World::rollback`] as rollback `id`, run in boot `boot`.
        fn rollback_as(&self, id: &str, boot: &str, n: u32) {
            let m = self.at("@", boot);
            assert!(begin(&m, id, n).is_ok());
            let fs = Fs {
                top: self.top.clone(),
                boots: RefCell::default(),
            };
            let copy = self.root(&format!("@.rollback-{id}"));
            assert!(
                fs.run(
                    "btrfs",
                    &[
                        "subvolume",
                        "snapshot",
                        &s(&self.root(&format!("@snapshots/{n}/snapshot"))),
                        &s(&copy)
                    ]
                )
                .is_ok()
            );
            put(&copy.join("var/lib/simurvan/rollback-of"), id);
            assert!(
                fs.run(
                    "mv",
                    &[
                        "--exchange",
                        "--no-target-directory",
                        &s(&copy),
                        &s(&self.root("@"))
                    ]
                )
                .is_ok()
            );
            let kept = self.root(&format!("@.broken-{id}"));
            assert!(std::fs::rename(&copy, &kept).is_ok());
            assert!(std::fs::remove_file(self.root("@/var/lib/simurvan/rollback-of")).is_ok());
            // What the old root runs on until its restart (ADR 0100).
            put(
                &kept.join(crate::rollback::REBOOT_PENDING.trim_start_matches('/')),
                "restart",
            );
        }
    }

    fn link(target: &Path, at: &Path) {
        assert!(std::fs::create_dir_all(at.parent().unwrap_or(at)).is_ok());
        assert!(std::os::unix::fs::symlink(target, at).is_ok());
    }

    /// Every root sees the shared parts of the machine.
    fn wire(top: &Path, r: &Path) {
        let _ = std::fs::remove_file(r.join(".snapshots"));
        let _ = std::fs::remove_dir(r.join(".snapshots"));
        link(&top.join("@snapshots"), &r.join(".snapshots"));
        let _ = std::fs::remove_file(r.join("run/simurvan/btrfs-top"));
        link(top, &r.join("run/simurvan/btrfs-top"));
        put(&r.join("proc/self/status"), "Uid:\t0\t0\t0\t0\n");
        put(&r.join("etc/snapper/configs/root"), "SUBVOLUME=\"/\"\n");
        put(
            &r.join("proc/self/mountinfo"),
            "36 1 0:30 /@ / rw shared:1 - btrfs /dev/vda2 rw,subvol=/@\n38 36 0:30 /@snapshots /.snapshots rw shared:3 - btrfs /dev/vda2 rw,subvol=/@snapshots\n40 36 0:30 /@log /var/log rw - btrfs /dev/vda2 rw,subvol=/@log\n",
        );
    }

    /// A root with a database server, a package that ships a file under
    /// /var/lib, and their data.
    fn world() -> World {
        let t = tempfile::tempdir().expect("temp dir");
        let top = std::fs::canonicalize(t.path()).expect("canonical");
        let fs = Fs {
            top: top.clone(),
            boots: RefCell::default(),
        };
        for v in ["@", "@snapshots"] {
            assert!(
                fs.run("btrfs", &["subvolume", "create", &s(&top.join(v))])
                    .is_ok()
            );
        }
        let r = top.join("@");
        wire(&top, &r);
        add_pkg(
            &r,
            "filesystem",
            "2025-1",
            &[
                "srv/",
                "var/",
                "var/lib/",
                "var/log/",
                "var/opt/",
                "var/spool/",
            ],
        );
        add_pkg(
            &r,
            "postgresql",
            "16.1-1",
            &[
                "usr/",
                "usr/bin/",
                "usr/bin/postgres",
                "var/",
                "var/lib/",
                "var/lib/postgres/",
            ],
        );
        add_pkg(
            &r,
            "shipped",
            "1-1",
            &[
                "var/",
                "var/lib/",
                "var/lib/shipped/",
                "var/lib/shipped/defaults.conf",
            ],
        );
        put(&r.join("usr/bin/postgres"), "postgres 16");
        put(&r.join("etc/marker"), "before");
        put(&r.join("var/lib/shipped/defaults.conf"), "v1");
        put(&r.join("var/lib/postgres/data/PG_VERSION"), "16");
        put(&r.join("var/lib/postgres/data/base/1"), "rows 1");
        put(&r.join("var/lib/simurvan/update/journal"), "x");
        put(&r.join("var/lib/pacman/sync/core.db"), "db");
        assert!(std::fs::create_dir_all(r.join("var/log/journal")).is_ok());
        World { _t: t, top }
    }

    fn rel_units(r: &Path) -> Vec<String> {
        let db = read_db(r).unwrap_or_default();
        units(r, &owned(&[&db]), &["var/log".into(), ".snapshots".into()])
    }

    #[test]
    fn units_are_what_no_package_lists_under_the_data_roots() {
        let w = world();
        let r = w.root("@");
        put(&r.join("srv/www/index.html"), "hi");
        put(&r.join("var/lib/docker/overlay2/x"), "layer");
        put(&r.join("var/spool/mail/saman"), "mail");
        put(&r.join("var/lib/.data.simurvan-new/x"), "ours");
        assert!(std::fs::create_dir_all(r.join("var/lib/dkms/x")).is_ok());
        assert_eq!(
            rel_units(&r),
            [
                "srv/www",
                "var/lib/docker",
                "var/lib/postgres/data",
                "var/spool/mail"
            ]
        );
        // What is mounted from elsewhere is not in `@`.
        let db = read_db(&r).unwrap_or_default();
        let got = units(&r, &owned(&[&db]), &["var/lib/docker".into(), "srv".into()]);
        assert_eq!(got, ["var/lib/postgres/data", "var/spool/mail"]);
        // A mount further down an app's directory: what is beside it is
        // still data in `@`.
        let got = units(&r, &owned(&[&db]), &["var/lib/docker/overlay2".into()]);
        assert_eq!(got, ["srv/www", "var/lib/postgres/data", "var/spool/mail"]);
        put(&r.join("var/lib/docker/volumes/v/x"), "volume");
        let got = units(&r, &owned(&[&db]), &["var/lib/docker/overlay2".into()]);
        assert!(
            got.contains(&"var/lib/docker/volumes".to_owned()),
            "{got:?}"
        );
        assert!(
            !got.iter()
                .any(|u| u == "var/lib/docker" || u.starts_with("var/lib/docker/overlay2")),
            "{got:?}"
        );
    }

    #[test]
    fn the_filter_matches_each_unit_and_only_it() {
        let set: BTreeSet<String> = ["var/lib/a[1]*".to_owned(), "srv/b".to_owned()].into();
        let t = filter_text(&set);
        assert!(t.contains(&format!("\n{FILTER}\n")), "{t}");
        assert!(t.ends_with("\n/srv/b\n/var/lib/a\\[1\\]\\*\n"), "{t}");
    }

    /// Every path under `base/rel`, a nested subvolume as an empty directory.
    fn tree(base: &Path, rel: &str, out: &mut BTreeSet<String>) {
        let Ok(d) = std::fs::read_dir(base.join(rel)) else {
            return;
        };
        for e in d.filter_map(Result::ok) {
            let name = e.file_name().to_string_lossy().into_owned();
            if name == SUBVOL || name == "proc" && rel.is_empty() {
                continue;
            }
            let r = if rel.is_empty() {
                name
            } else {
                format!("{rel}/{name}")
            };
            if std::fs::symlink_metadata(e.path())
                .is_ok_and(|m| m.is_dir() && !m.file_type().is_symlink())
            {
                if is_vol(&e.path()) {
                    // A nested subvolume: an empty directory in a snapshot.
                    out.insert(r);
                    continue;
                }
                tree(base, &r, out);
            }
            out.insert(r);
        }
    }

    /// What `snapper undochange pre..live` does with the filters in
    /// /etc/snapper/filters (snapper(8), FILTERS; snapper's File.cc: a
    /// path is skipped when `fnmatch(pattern, path, FNM_LEADING_DIR)`
    /// matches): every other difference goes back to `pre`.
    fn undochange(pre: &Path, live: &Path) {
        let mut pats = Vec::new();
        for f in std::fs::read_dir(live.join("etc/snapper/filters"))
            .into_iter()
            .flatten()
            .flatten()
        {
            for l in read(&f.path()).lines().filter(|l| l.starts_with('/')) {
                pats.push(l.replace('\\', ""));
            }
        }
        let skip = |rel: &str| {
            let abs = format!("/{rel}");
            pats.iter().any(|p| within(&abs, p))
        };
        let (mut a, mut b) = (BTreeSet::new(), BTreeSet::new());
        tree(pre, "", &mut a);
        tree(live, "", &mut b);
        for rel in b.difference(&a).filter(|r| !skip(r)) {
            let p = live.join(rel);
            let _ = std::fs::remove_dir_all(&p);
            let _ = std::fs::remove_file(&p);
        }
        for rel in a.iter().filter(|r| !skip(r)) {
            let (src, dst) = (pre.join(rel), live.join(rel));
            if src.is_file() && read(&src) != read(&dst) {
                put(&dst, &read(&src));
            }
        }
    }

    #[test]
    fn a_services_data_written_during_a_failed_update_survives_the_undo() {
        let w = world();
        w.snapshot(5);
        let r = w.root("@");
        // The update window: a package file changes, the database and an
        // app nobody knew of write.
        add_pkg(
            &r,
            "shipped",
            "2-1",
            &[
                "var/",
                "var/lib/",
                "var/lib/shipped/",
                "var/lib/shipped/defaults.conf",
            ],
        );
        let _ = std::fs::remove_dir_all(r.join("var/lib/pacman/local/shipped-1-1"));
        put(&r.join("var/lib/shipped/defaults.conf"), "v2");
        put(&r.join("etc/marker"), "after");
        put(&r.join("var/lib/postgres/data/base/1"), "rows 2");
        put(&r.join("var/lib/newapp/state"), "new");
        let post_db = read_db(&r).unwrap_or_default();
        let m = w.at("@", B0);
        let pre = w.root("@snapshots/5/snapshot");
        assert_eq!(write_filter(&m, &pre, &post_db).ok(), Some(2));
        undochange(&pre, &r);
        assert_eq!(read(&r.join("var/lib/postgres/data/base/1")), "rows 2");
        assert_eq!(read(&r.join("var/lib/newapp/state")), "new");
        assert_eq!(read(&r.join("var/lib/shipped/defaults.conf")), "v1");
        assert_eq!(read(&r.join("etc/marker")), "before");
        assert!(r.join("var/lib/pacman/local/shipped-1-1").is_dir());
    }

    #[test]
    fn without_the_filter_the_undo_takes_the_data_back() {
        // The fault ADR 0260 fixes, shown on the same stand-in undo.
        let w = world();
        w.snapshot(5);
        let r = w.root("@");
        put(&r.join("var/lib/postgres/data/base/1"), "rows 2");
        undochange(&w.root("@snapshots/5/snapshot"), &r);
        assert_eq!(read(&r.join("var/lib/postgres/data/base/1")), "rows 1");
    }

    /// After the snapshot, the database writes, an unknown app appears, a
    /// package file and /etc change; then the rollback to it.
    fn written_after(w: &World) {
        let r = w.root("@");
        put(&r.join("var/lib/postgres/data/base/1"), "rows 2");
        put(&r.join("var/lib/newapp/state"), "new");
        put(&r.join("var/lib/shipped/defaults.conf"), "v2");
        put(&r.join("etc/marker"), "after");
    }

    fn restored_as_expected(w: &World) {
        let r = w.root("@");
        assert_eq!(read(&r.join("var/lib/postgres/data/base/1")), "rows 2");
        assert_eq!(read(&r.join("var/lib/postgres/data/PG_VERSION")), "16");
        assert_eq!(read(&r.join("var/lib/newapp/state")), "new");
        assert_eq!(read(&r.join("var/lib/shipped/defaults.conf")), "v1");
        assert_eq!(read(&r.join("etc/marker")), "before");
        let kept = w.root(&format!("@.broken-{ID}"));
        assert!(!kept.join("var/lib/postgres/data").exists());
        assert!(!kept.join("var/lib/newapp").exists());
        let mut left = Vec::new();
        vols_under(&w.top, &w.top, &mut left);
        let names: Vec<String> = std::fs::read_dir(r.join("var/lib"))
            .map(|d| {
                d.filter_map(Result::ok)
                    .map(|e| e.file_name().to_string_lossy().into_owned())
                    .collect()
            })
            .unwrap_or_default();
        assert!(!names.iter().any(|n| n.contains(OURS)), "{names:?}");
        assert!(no_record(&r));
    }

    fn rollback_case(settled_first: bool) {
        let w = world();
        if settled_first {
            let got = settle(&w.at("@", B0));
            assert_eq!(
                got.ok().map(|s| s.converted),
                Some(vec!["var/lib/postgres/data".to_owned()])
            );
            assert!(is_vol(&w.root("@/var/lib/postgres/data")));
        }
        w.snapshot(5);
        written_after(&w);
        w.rollback(5);
        // The old root shuts down, after every service stopped.
        let got = one(carry(&w.at(&format!("@.broken-{ID}"), B0), When::Shutdown));
        let got = got.ok().flatten().expect("carried");
        assert_eq!(got.moved, ["var/lib/newapp", "var/lib/postgres/data"]);
        assert!(
            got.left.is_empty() && got.aside.is_empty() && got.newer.is_empty(),
            "{got:?}"
        );
        restored_as_expected(&w);
        assert!(is_vol(&w.root("@/var/lib/postgres/data")));
    }

    #[test]
    fn a_database_written_after_the_snapshot_survives_a_rollback() {
        rollback_case(true);
    }

    #[test]
    fn data_not_yet_its_own_subvolume_survives_a_rollback_too() {
        rollback_case(false);
    }

    #[test]
    fn after_a_power_cut_the_first_boot_carries_and_a_later_boot_does_not() {
        let w = world();
        w.snapshot(5);
        written_after(&w);
        w.rollback(5);
        // Not the restored root's first boot: it may have written there.
        let m = w.at("@", B1);
        *m.exec.boots.borrow_mut() = format!("-2 {B0}\n-1 {B1}\n 0 x\n");
        assert_eq!(one(carry(&m, When::Boot)).ok().flatten(), None);
        assert!(waiting(&w.at("@", B1)).is_some());
        // Its first boot, before any service: carried.
        let first = one(carry(&w.at("@", B1), When::Boot)).ok().flatten();
        assert!(first.is_some_and(|c| c.moved.len() == 2));
        restored_as_expected(&w);
    }

    #[test]
    fn bring_back_keeps_what_the_restored_system_wrote_beside_it() {
        let w = world();
        w.snapshot(5);
        written_after(&w);
        w.rollback(5);
        // The restored system ran and wrote (its copy of the snapshot).
        put(&w.root("@/var/lib/postgres/data/base/1"), "rows since");
        let m = w.at("@", B1);
        *m.exec.boots.borrow_mut() = String::new();
        assert_eq!(one(carry(&m, When::Boot)).ok().flatten(), None);
        assert_eq!(
            ask(&m, None).map_err(|e| e.to_string()),
            Ok(format!("@.broken-{ID}"))
        );
        assert_eq!(one(carry(&m, When::Shutdown)).ok().flatten(), None);
        let got = one(carry(&m, When::Boot)).ok().flatten().expect("carried");
        let aside = format!("var/lib/postgres/.data.simurvan-kept-{ID}");
        assert_eq!(
            got.aside,
            [("var/lib/postgres/data".to_owned(), format!("/{aside}"))]
        );
        let r = w.root("@");
        assert_eq!(read(&r.join("var/lib/postgres/data/base/1")), "rows 2");
        assert_eq!(read(&r.join(&aside).join("base/1")), "rows since");
        assert!(
            read(&r.join(REPORT.trim_start_matches('/')))
                .contains(&format!("aside=/var/lib/postgres/data /{aside}\n"))
        );
    }

    #[test]
    fn data_a_newer_version_wrote_is_named() {
        let w = world();
        w.snapshot(5);
        let r = w.root("@");
        let _ = std::fs::remove_dir_all(r.join("var/lib/pacman/local/postgresql-16.1-1"));
        add_pkg(
            &r,
            "postgresql",
            "17.0-1",
            &["usr/", "var/", "var/lib/", "var/lib/postgres/"],
        );
        let snap = w.root("@snapshots/5/snapshot");
        let _ = std::fs::remove_dir_all(snap.join("var/lib/pacman/local/postgresql-16.1-1"));
        add_pkg(
            &snap,
            "postgresql",
            "16.1-1",
            &["usr/", "var/", "var/lib/", "var/lib/postgres/"],
        );
        let (n, newer) = preview(&w.at("@", B0), 5);
        assert_eq!(n, 1);
        assert_eq!(
            newer,
            [Newer {
                unit: "var/lib/postgres/data".into(),
                package: "postgresql".into(),
                wrote: "17.0-1".into(),
                restored: Some("16.1-1".into()),
            }]
        );
    }

    /// Run `f`, killed at boundary `at`; whether it was.
    fn killed_at<T>(at: usize, f: impl FnOnce() -> T) -> bool {
        failpoint::count(Some(at));
        let r = std::panic::catch_unwind(std::panic::AssertUnwindSafe(f));
        let _ = failpoint::counted();
        r.is_err()
    }

    fn quiet() {
        static ONCE: std::sync::Once = std::sync::Once::new();
        ONCE.call_once(|| {
            let before = std::panic::take_hook();
            std::panic::set_hook(Box::new(move |info| {
                if info.payload().downcast_ref::<failpoint::Crash>().is_none() {
                    before(info);
                }
            }));
        });
    }

    #[test]
    fn the_move_to_subvolumes_is_cut_off_safe_and_idempotent() {
        quiet();
        let mut at = 1;
        loop {
            let w = world();
            put(&w.root("@/var/lib/docker/overlay2/l/x"), "layer");
            if !killed_at(at, || settle(&w.at("@", B0))) {
                break;
            }
            // The next boot finishes it.
            let again = settle(&w.at("@", B0));
            assert!(again.is_ok_and(|s| s.left.is_empty()), "cut at {at}");
            let r = w.root("@");
            for (u, f, want) in [
                ("var/lib/postgres/data", "base/1", "rows 1"),
                ("var/lib/docker", "overlay2/l/x", "layer"),
            ] {
                assert!(is_vol(&r.join(u)), "cut at {at}: {u}");
                assert_eq!(read(&r.join(u).join(f)), want, "cut at {at}");
            }
            assert_eq!(rel_units(&r).len(), 2, "cut at {at}");
            assert_eq!(
                settle(&w.at("@", B0)).ok(),
                Some(Settled::default()),
                "cut at {at}"
            );
            at += 1;
        }
        assert!(at > 10, "{at}");
    }

    #[test]
    fn a_unit_holding_subvolumes_stays_as_it_is() {
        let w = world();
        let fs = Fs {
            top: w.top.clone(),
            boots: RefCell::default(),
        };
        let r = w.root("@");
        assert!(
            std::fs::create_dir_all(r.join("var/lib/containers/storage/btrfs/subvolumes")).is_ok()
        );
        assert!(
            fs.run(
                "btrfs",
                &[
                    "subvolume",
                    "create",
                    &s(&r.join("var/lib/containers/storage/btrfs/subvolumes/a"))
                ]
            )
            .is_ok()
        );
        let got = settle(&w.at("@", B0)).expect("settled");
        assert_eq!(got.nested, ["var/lib/containers"]);
        assert_eq!(got.left, []);
        assert!(!is_vol(&r.join("var/lib/containers")));
    }

    #[test]
    fn a_carry_is_cut_off_safe() {
        quiet();
        for settled in [false, true] {
            let mut at = 1;
            loop {
                let w = world();
                if settled {
                    assert!(settle(&w.at("@", B0)).is_ok());
                }
                w.snapshot(5);
                written_after(&w);
                w.rollback(5);
                let old = format!("@.broken-{ID}");
                if !killed_at(at, || one(carry(&w.at(&old, B0), When::Shutdown))) {
                    break;
                }
                // The power went: the restored root's first boot finishes
                // (nothing left to do when the cut came after the record
                // closed).
                let got = one(carry(&w.at("@", B1), When::Boot));
                assert!(
                    got.as_ref()
                        .is_ok_and(|c| c.as_ref().is_none_or(|c| c.left.is_empty())),
                    "settled {settled}, cut at {at}: {got:?}"
                );
                restored_as_expected(&w);
                at += 1;
            }
            assert!(at > 5, "{at}");
        }
    }

    #[test]
    fn a_snapshot_s_placeholders_are_never_exchanged_or_set_aside() {
        // A snapshot taken after the data became subvolumes holds an empty
        // stand-in for each; a rollback to it must remove each stand-in,
        // never rename or exchange it (btrfs refuses the one, and the
        // other aborts its transaction: the filesystem goes read-only).
        let w = world();
        assert!(settle(&w.at("@", B0)).is_ok());
        w.snapshot(5);
        written_after(&w);
        w.rollback(5);
        let r = w.root("@");
        let data = r.join("var/lib/postgres/data");
        assert!(is_placeholder(&data));
        // A boot of the restored root before the data came: left alone.
        let m = w.at("@", B1);
        *m.exec.boots.borrow_mut() = String::new();
        let got = settle(&m).expect("settled");
        assert_eq!(got.converted, Vec::<String>::new());
        assert_eq!(got.left.len(), 1, "{got:?}");
        // --bring-back: the stand-in holds nothing to keep beside.
        assert!(ask(&m, None).is_ok());
        let got = one(carry(&m, When::Boot)).ok().flatten().expect("carried");
        assert!(got.aside.is_empty() && got.left.is_empty(), "{got:?}");
        assert!(is_vol(&data));
        assert_eq!(read(&data.join("base/1")), "rows 2");
        assert_eq!(settle(&m).ok(), Some(Settled::default()));
    }

    #[test]
    fn a_first_boot_carry_cut_off_is_finished_at_the_boot_after() {
        quiet();
        let mut at = 1;
        loop {
            let w = world();
            w.snapshot(5);
            written_after(&w);
            w.rollback(5);
            // No shutdown carry (the power went); the first boot's is cut.
            if !killed_at(at, || one(carry(&w.at("@", B1), When::Boot))) {
                break;
            }
            let m = w.at("@", "33333333-3333-3333-3333-333333333333");
            *m.exec.boots.borrow_mut() = format!("-2 {B0}\n-1 {B1}\n 0 x\n");
            let noted = waiting(&m).is_none_or(|c| same_boot(&c.begun, B1));
            if !noted {
                // Cut before the first boot noted its carry (only the
                // journal was read): nothing tells that no service ran,
                // so nothing moves on its own, nothing is lost, and
                // `--bring-back` brings it in.
                assert_eq!(
                    one(carry(&m, When::Boot)).ok().flatten(),
                    None,
                    "cut at {at}"
                );
                let kept = w.root(&format!("@.broken-{ID}"));
                assert_eq!(read(&kept.join("var/lib/postgres/data/base/1")), "rows 2");
                assert!(ask(&m, None).is_ok());
            }
            let got = one(carry(&m, When::Boot));
            assert!(
                got.as_ref()
                    .is_ok_and(|c| c.as_ref().is_none_or(|c| c.left.is_empty())),
                "cut at {at}: {got:?}"
            );
            let r = w.root("@");
            assert_eq!(
                read(&r.join("var/lib/postgres/data/base/1")),
                "rows 2",
                "cut at {at}"
            );
            assert_eq!(read(&r.join("var/lib/newapp/state")), "new", "cut at {at}");
            assert!(no_record(&r), "cut at {at}");
            if noted {
                restored_as_expected(&w);
            }
            at += 1;
        }
        assert!(at > 5, "{at}");
    }

    #[test]
    fn a_first_boot_carry_that_failed_is_not_retried_once_services_ran() {
        let w = world();
        w.snapshot(5);
        written_after(&w);
        w.rollback(5);
        failpoint::arm("appdata:carry-copy");
        let got = one(carry(&w.at("@", B1), When::Boot))
            .ok()
            .flatten()
            .expect("ran");
        failpoint::disarm_all();
        assert_eq!(got.left.len(), 1, "{got:?}");
        let c = waiting(&w.at("@", B1)).expect("record kept");
        assert_eq!(c.begun, "");
        let m = w.at("@", "33333333-3333-3333-3333-333333333333");
        *m.exec.boots.borrow_mut() = format!("-1 {B1}\n 0 x\n");
        assert_eq!(one(carry(&m, When::Boot)).ok().flatten(), None);
    }

    #[test]
    fn a_first_boot_carry_that_could_not_reach_the_top_level_is_not_retried() {
        // It noted its boot, then could not mount the top level: services
        // start, so the next boot keeps what they write beside the data.
        let w = world();
        w.snapshot(5);
        written_after(&w);
        w.rollback(5);
        let m = w.at("@", B1);
        let info = m.path("/proc/self/mountinfo");
        let kept = std::fs::read_to_string(&info).expect("mountinfo");
        put(&info, "");
        assert!(one(carry(&m, When::Boot)).is_err());
        put(&info, &kept);
        let c = waiting(&m).expect("record kept");
        assert_eq!(c.begun, "");
        let m = w.at("@", "33333333-3333-3333-3333-333333333333");
        *m.exec.boots.borrow_mut() = format!("-1 {B1}\n 0 x\n");
        assert_eq!(one(carry(&m, When::Boot)).ok().flatten(), None);
    }

    #[test]
    fn a_carry_s_error_is_said_with_one_closing_its_record() {
        let w = world();
        let m = w.at("@", B1);
        put(&record_path(&m, ID), "version=9\n");
        let first = Err(Error::Invalid("the copy failed".into()));
        let got = end_early_carry(&m, ID, first).expect_err("both failed");
        let said = got.to_string();
        assert!(said.contains("the copy failed"), "{said}");
        assert!(said.contains("could not be closed"), "{said}");
    }

    #[test]
    fn a_bring_back_cut_off_anywhere_is_finished_at_the_next_boot() {
        quiet();
        let mut at = 1;
        loop {
            let w = world();
            w.snapshot(5);
            written_after(&w);
            w.rollback(5);
            put(&w.root("@/var/lib/postgres/data/base/1"), "rows since");
            let m = w.at("@", B1);
            assert!(ask(&m, None).is_ok());
            if !killed_at(at, || one(carry(&m, When::Boot))) {
                break;
            }
            let got = one(carry(&w.at("@", B1), When::Boot));
            assert!(
                got.as_ref()
                    .is_ok_and(|c| c.as_ref().is_none_or(|c| c.left.is_empty())),
                "cut at {at}: {got:?}"
            );
            let r = w.root("@");
            assert_eq!(
                read(&r.join("var/lib/postgres/data/base/1")),
                "rows 2",
                "cut at {at}"
            );
            let aside = format!("var/lib/postgres/.data.simurvan-kept-{ID}/base/1");
            assert_eq!(read(&r.join(aside)), "rows since", "cut at {at}");
            assert_eq!(read(&r.join("var/lib/newapp/state")), "new", "cut at {at}");
            assert!(no_record(&r), "cut at {at}");
            at += 1;
        }
        assert!(at > 5, "{at}");
    }

    #[test]
    fn started_after_boot_the_service_only_arms_its_stop() {
        use crate::fake::Script;
        let t = tempfile::tempdir().expect("temp dir");
        let at = |s: Script| Machine {
            root: t.path().to_owned(),
            exec: s,
            arch: crate::Arch::X86_64,
        };
        let m = at(Script::default().out("systemctl is-active --quiet sysinit.target", ""));
        assert!(!at_early_boot(&m));
        let m = at(Script::default().fail("systemctl is-active --quiet sysinit.target", ""));
        assert!(at_early_boot(&m));
        let m = at(Script::default().out("systemctl start simurvan-appdata.service", ""));
        assert!(arm_shutdown(&m).is_ok() && m.exec.done());
    }

    #[test]
    fn a_rollback_taken_back_leaves_nothing_to_carry() {
        let w = world();
        w.snapshot(5);
        let m = w.at("@", B0);
        assert!(begin(&m, ID, 5).is_ok());
        let got = one(carry(&m, When::Shutdown));
        assert_eq!(got.ok().flatten(), None);
        assert!(no_record(&w.root("@")));
    }

    #[test]
    fn versions_compare_as_pacman_does() {
        use std::cmp::Ordering::{Equal, Greater, Less};
        for (a, b, want) in [
            ("16.1-1", "15.4-2", Greater),
            ("1.0-1", "1.0-2", Less),
            ("1:1.0-1", "2.0-1", Greater),
            ("1.0a", "1.0", Less),
            ("1.0", "1.0.1", Less),
            ("1.10", "1.9", Greater),
            ("1.0.0", "1.0", Greater),
            ("2.0-1", "2.0", Equal),
            ("1.0rc1", "1.0", Less),
            ("1.0", "1..0", Less),
        ] {
            assert_eq!(vercmp(a, b), want, "{a} vs {b}");
        }
    }

    /// The one kept root a [`carry`] moved, if any.
    fn one(got: Vec<Result<Carried, Error>>) -> Result<Option<Carried>, Error> {
        assert!(got.len() < 2, "{got:?}");
        got.into_iter().next().transpose()
    }

    /// The one carry record waiting, if any.
    fn waiting<E: Exec>(m: &Machine<E>) -> Option<Carry> {
        let mut w = pending(m).expect("records").records;
        assert!(w.len() < 2, "{w:?}");
        w.pop()
    }

    /// No carry record waits on the machine whose root is `r`.
    fn no_record(r: &Path) -> bool {
        std::fs::read_dir(r.join(CARRY_DIR.trim_start_matches('/')))
            .map_or(true, |mut d| d.next().is_none())
    }

    const ID2: &str = "20261223T000000Z";
    const B2: &str = "abababab-2222-3333-4444-555555555555";

    /// Rollback `ID` to snapshot 5 whose data was not carried (its first
    /// boot was not seen): it waits in `@.broken-ID`, "rows 2". The
    /// restored root has since written "rows 3".
    fn first_rollback_waiting() -> World {
        let w = world();
        w.snapshot(5);
        written_after(&w);
        w.rollback(5);
        let m = w.at("@", B1);
        *m.exec.boots.borrow_mut() = String::new();
        assert_eq!(one(carry(&m, When::Boot)).ok().flatten(), None);
        put(&w.root("@/var/lib/postgres/data/base/1"), "rows 3");
        w
    }

    /// The machine's boot after `boot`.
    fn next_boot(w: &World, boot: &str) -> Machine<Fs> {
        let next = w.at("@", B2);
        *next.exec.boots.borrow_mut() =
            format!("-1 {}\n 0 {}\n", boot.replace('-', ""), B2.replace('-', ""));
        next
    }

    fn postgres(w: &World, root: &str) -> String {
        read(&w.root(&format!("{root}/var/lib/postgres/data/base/1")))
    }

    // Audit A3: `--bring-back @.broken-<older>` run after a rollback and
    // before its restart replaced that rollback's carry record, so the
    // newest data stayed in the kept root with nothing recording it.
    #[test]
    fn a_bring_back_before_a_rollback_s_restart_is_refused_and_drops_nothing() {
        let w = world();
        w.snapshot(5);
        written_after(&w);
        w.rollback(5);
        assert!(one(carry(&w.at(&format!("@.broken-{ID}"), B0), When::Shutdown)).is_ok());
        put(&w.root("@/var/lib/postgres/data/base/1"), "rows 3");
        w.rollback_as(ID2, B1, 5);
        let running = w.at(&format!("@.broken-{ID2}"), B1);
        let asked = ask(&running, Some(&format!("@.broken-{ID}")));
        assert!(
            matches!(&asked, Err(Error::Busy(why)) if why.contains("restart first")),
            "{asked:?}"
        );
        assert!(one(carry(&running, When::Shutdown)).is_ok_and(|c| c.is_some()));
        assert_eq!(
            one(carry(&next_boot(&w, B1), When::Boot)).ok().flatten(),
            None
        );
        assert_eq!(postgres(&w, "@"), "rows 3");
    }

    // Audit A3, the same slot from the other side: a bring-back asked for
    // one kept root replaced the record of another that still waits.
    #[test]
    fn a_bring_back_keeps_the_record_of_every_other_kept_root() {
        let w = first_rollback_waiting();
        // Rollback 2, whose data is not carried either (a power cut, its
        // first boot not seen).
        w.rollback_as(ID2, B1, 5);
        let m = next_boot(&w, "00000000-0000-0000-0000-000000000000");
        assert_eq!(one(carry(&m, When::Boot)).ok().flatten(), None);
        assert!(ask(&m, Some(&format!("@.broken-{ID}"))).is_ok());
        let got = one(carry(&m, When::Boot)).ok().flatten().expect("carried");
        assert_eq!(got.kept_as, format!("@.broken-{ID}"));
        // Rollback 2's data still waits, said, and comes when asked for.
        assert_eq!(
            ask(&m, None).map_err(|e| e.to_string()),
            Ok(format!("@.broken-{ID2}"))
        );
        let got = one(carry(&m, When::Boot)).ok().flatten().expect("carried");
        assert_eq!(got.kept_as, format!("@.broken-{ID2}"));
        assert_eq!(postgres(&w, "@"), "rows 3");
    }

    // Audit A3: a rollback replaced the record of an earlier rollback whose
    // data still waited in its kept root (`begin`).
    #[test]
    fn a_rollback_keeps_the_record_of_an_earlier_one_still_waiting() {
        let w = first_rollback_waiting();
        w.rollback_as(ID2, B1, 5);
        let old = w.at(&format!("@.broken-{ID2}"), B1);
        assert!(one(carry(&old, When::Shutdown)).is_ok_and(|c| c.is_some()));
        assert_eq!(postgres(&w, "@"), "rows 3");
        // Rollback 1's data is still on record and comes when asked for,
        // the newer data kept beside it.
        let m = next_boot(&w, B1);
        assert_eq!(
            ask(&m, None).map_err(|e| e.to_string()),
            Ok(format!("@.broken-{ID}"))
        );
        let got = one(carry(&m, When::Boot)).ok().flatten().expect("carried");
        assert_eq!(got.kept_as, format!("@.broken-{ID}"));
        assert_eq!(postgres(&w, "@"), "rows 2");
        let aside = format!("@/var/lib/postgres/.data.simurvan-kept-{ID}/base/1");
        assert_eq!(read(&w.root(&aside)), "rows 3");
    }

    // A bring-back asked for, then a rollback before the restart: the
    // rollback's data lands, and the older kept root waits again instead
    // of replacing it at the next boot.
    #[test]
    fn a_rollback_puts_a_waiting_bring_back_back_on_hold() {
        let w = first_rollback_waiting();
        assert!(ask(&w.at("@", B1), None).is_ok());
        w.rollback_as(ID2, B1, 5);
        let old = w.at(&format!("@.broken-{ID2}"), B1);
        assert!(one(carry(&old, When::Shutdown)).is_ok_and(|c| c.is_some()));
        assert_eq!(
            one(carry(&next_boot(&w, B1), When::Boot)).ok().flatten(),
            None
        );
        assert_eq!(postgres(&w, "@"), "rows 3");
        assert_eq!(postgres(&w, &format!("@.broken-{ID}")), "rows 2");
        assert_eq!(
            ask(&next_boot(&w, B1), None).map_err(|e| e.to_string()),
            Ok(format!("@.broken-{ID}"))
        );
    }

    /// A record the first version of ADR 0260 kept in its single place is
    /// taken into the records, never lost; an unreadable one is said.
    #[test]
    fn a_record_in_the_first_version_s_place_is_taken_in() {
        let w = first_rollback_waiting();
        let m = w.at("@", B1);
        let first = record_path(&m, ID);
        let old = m.path(CARRY_V1);
        assert!(std::fs::rename(&first, &old).is_ok());
        let got = pending(&m).expect("records");
        assert_eq!(
            got.records
                .iter()
                .map(|c| c.id.as_str())
                .collect::<Vec<_>>(),
            [ID]
        );
        assert!(!old.exists() && first.exists());
        put(&old, "version=9\n");
        let got = pending(&m).expect("records");
        assert_eq!(got.unreadable, [format!("{CARRY_DIR}/v1")]);
        assert_eq!(got.records.len(), 1);
        // Not even text: kept and said the same way, the rest still read.
        assert!(std::fs::remove_file(record_path(&m, "v1")).is_ok());
        assert!(std::fs::write(&old, [0xff, 0xfe, b'\n']).is_ok());
        let got = pending(&m).expect("records");
        assert_eq!(got.unreadable, [format!("{CARRY_DIR}/v1")]);
        assert_eq!(got.records.len(), 1);
    }

    /// A bring-back while a rollback runs waits for neither: refused at
    /// once, so it can never slip in between the rollback's record and its
    /// restart mark.
    #[test]
    fn a_bring_back_while_a_rollback_runs_is_refused() {
        let w = first_rollback_waiting();
        let m = w.at("@", B1);
        let held = crate::update::lock(&m).expect("lock");
        assert!(matches!(ask(&m, None), Err(Error::Busy(_))));
        drop(held);
        assert!(ask(&m, None).is_ok());
    }

    /// Rollbacks `ID` ("rows 2") and `ID2` ("rows 3", newest), neither
    /// carried; the machine at a later boot, running snapshot 5's copy.
    fn two_waiting() -> (World, Machine<Fs>) {
        let w = first_rollback_waiting();
        w.rollback_as(ID2, B1, 5);
        let m = next_boot(&w, "00000000-0000-0000-0000-000000000000");
        assert_eq!(one(carry(&m, When::Boot)).ok().flatten(), None);
        (w, m)
    }

    /// Two kept roots asked for together move in one boot, oldest first:
    /// the newest data ends in place, the older beside it.
    #[test]
    fn kept_roots_asked_for_together_end_with_the_newest_in_place() {
        let (w, m) = two_waiting();
        assert!(ask(&m, Some(&format!("@.broken-{ID}"))).is_ok());
        assert!(ask(&m, Some(&format!("@.broken-{ID2}"))).is_ok());
        let got: Vec<String> = carry(&m, When::Boot)
            .into_iter()
            .map(|c| c.map_or_else(|e| e.to_string(), |c| c.kept_as))
            .collect();
        assert_eq!(got, [format!("@.broken-{ID}"), format!("@.broken-{ID2}")]);
        assert_eq!(postgres(&w, "@"), "rows 3");
        let aside = |id: &str| format!("@/var/lib/postgres/.data.simurvan-kept-{id}/base/1");
        assert_eq!(read(&w.root(&aside(ID2))), "rows 2");
        assert_eq!(read(&w.root(&aside(ID))), "rows 1");
        assert!(no_record(&w.root("@")));
        let report = read(&w.root(&format!("@{REPORT}")));
        assert!(
            report.contains(&format!("from=@.broken-{ID}\n")),
            "{report}"
        );
        assert!(
            report.contains(&format!("from=@.broken-{ID2}\n")),
            "{report}"
        );
    }

    /// One kept root failing does not stop the next, and the next never
    /// takes its copy for its own: the failed one's data is never lost.
    #[test]
    fn a_kept_root_failing_neither_stops_the_next_nor_loses_its_copy() {
        let (w, m) = two_waiting();
        assert!(ask(&m, Some(&format!("@.broken-{ID}"))).is_ok());
        assert!(ask(&m, Some(&format!("@.broken-{ID2}"))).is_ok());
        // `ID`'s second unit (postgres) is copied, then cannot be placed.
        failpoint::arm_nth("appdata:place", 2);
        let got = carry(&m, When::Boot);
        failpoint::disarm_all();
        assert_eq!(got.len(), 2, "{got:?}");
        assert!(got.iter().all(Result::is_ok), "{got:?}");
        assert_eq!(postgres(&w, "@"), "rows 3");
        // At the boots after, `ID`'s copy never replaces what is in place
        // without keeping it, and its data stays until it is placed.
        for boot in ["44444444-4444-4444-4444-444444444444", B2] {
            let next = w.at("@", boot);
            let _ = carry(&next, When::Boot);
        }
        assert!(holds(&w.top, "rows 2"));
        assert!(holds(&w.top, "rows 3"));
    }

    /// Some file below `dir` (links not followed) reads `text`.
    fn holds(dir: &Path, text: &str) -> bool {
        std::fs::read_dir(dir).is_ok_and(|d| {
            d.filter_map(Result::ok).any(|e| match e.file_type() {
                Ok(t) if t.is_dir() => holds(&e.path(), text),
                Ok(t) if t.is_file() => read(&e.path()) == text,
                _ => false,
            })
        })
    }

    /// The report says every kept root carried in one boot, and only the
    /// last boot's.
    #[test]
    fn the_report_keeps_each_kept_root_carried_in_one_boot() {
        let t = tempfile::tempdir().expect("temp dir");
        let part = |from: &str| Carried {
            kept_as: from.to_owned(),
            moved: vec!["srv/www".to_owned()],
            ..Carried::default()
        };
        let froms = |t: &Path| {
            std::fs::read_to_string(t.join(REPORT.trim_start_matches('/')))
                .unwrap_or_default()
                .lines()
                .filter(|l| l.starts_with("from="))
                .map(str::to_owned)
                .collect::<Vec<_>>()
        };
        assert!(report(t.path(), B0, 5, &part("@.broken-a")).is_ok());
        assert!(report(t.path(), B1, 5, &part("@.broken-b")).is_ok());
        assert!(report(t.path(), B1, 0, &part("@.broken-c")).is_ok());
        assert_eq!(froms(t.path()), ["from=@.broken-b", "from=@.broken-c"]);
    }

    /// A carry the first version began and could not finish (its copy
    /// `.NAME.simurvan-carry` whole and recorded, not yet in place) is
    /// finished from that copy after the update, even where an app made
    /// the place again meanwhile: the source never goes without it.
    #[test]
    fn a_first_version_carry_cut_after_its_copy_is_finished_from_that_copy() {
        let w = first_rollback_waiting();
        let m = w.at("@", B1);
        let r = w.root("@");
        let kept = w.root(&format!("@.broken-{ID}"));
        let unit = "var/lib/postgres/data";
        assert!(copy(&kept.join(unit), &r.join(beside(unit, "carry")), false).is_ok());
        assert!(std::fs::remove_file(record_path(&m, ID)).is_ok());
        put(
            &m.path(CARRY_V1),
            &format!("version=1\nid={ID}\nnumber=5\nboot=\nasked=1\nbegun=\ndone={unit}\n"),
        );
        assert_eq!(read(&r.join(unit).join("base/1")), "rows 3");
        let got = one(carry(&m, When::Boot)).ok().flatten().expect("carried");
        assert!(got.left.is_empty(), "{got:?}");
        assert_eq!(postgres(&w, "@"), "rows 2");
        let aside = format!("var/lib/postgres/.data.simurvan-kept-{ID}/base/1");
        assert_eq!(read(&r.join(aside)), "rows 3");
        assert!(!r.join(beside(unit, "carry")).exists());
    }

    /// `pacman -R shipped` while /var/lib/shipped holds data, then a boot:
    /// the directory is a unit and becomes a subvolume.
    fn removed_with_data_left(w: &World) {
        let r = w.root("@");
        put(&r.join("var/lib/shipped/state"), "data");
        put(&r.join("var/lib/shipped/cache/x"), "cached");
        let _ = std::fs::remove_dir_all(r.join("var/lib/pacman/local/shipped-1-1"));
        let _ = std::fs::remove_file(r.join("var/lib/shipped/defaults.conf"));
        assert!(settle(&w.at("@", B0)).is_ok());
        assert!(is_vol(&r.join("var/lib/shipped")));
    }

    /// `pacman -S shipped` again: its file lands inside that subvolume.
    fn installed_again(w: &World, ver: &str, text: &str) {
        let r = w.root("@");
        let _ = std::fs::remove_dir_all(r.join("var/lib/pacman/local/shipped-1-1"));
        add_pkg(
            &r,
            "shipped",
            ver,
            &[
                "var/",
                "var/lib/",
                "var/lib/shipped/",
                "var/lib/shipped/defaults.conf",
            ],
        );
        put(&r.join("var/lib/shipped/defaults.conf"), text);
    }

    /// The undo of a failed update back to snapshot 5 (`write_filter`,
    /// snapper's `undochange`, then pkgfiles' plan copied back); what the
    /// files the snapshot cannot give back are.
    fn undo_to_5(w: &World) -> Vec<String> {
        let r = w.root("@");
        let post_db = read_db(&r).unwrap_or_default();
        let m = w.at("@", B0);
        let pre = w.root("@snapshots/5/snapshot");
        assert!(write_filter(&m, &pre, &post_db).is_ok());
        undochange(&pre, &r);
        let pre_db = read_db(&pre).unwrap_or_default();
        let names = crate::pkgfiles::changed(&pre_db, &post_db);
        let (copy_back, _) = crate::pkgfiles::plan(&pre, &pre_db, &post_db, &names);
        for rel in &copy_back {
            put(&r.join(rel), &read(&pre.join(rel)));
        }
        crate::pkgfiles::out_of_snapshot(&pre, &pre_db, &names, is_placeholder)
    }

    // AUDIT A4: a package-owned directory that was data while its package
    // was removed (pacman -R leaves a directory that still holds data)
    // becomes a subvolume at the next boot; once the package is installed
    // again its files live inside that subvolume, which no root snapshot
    // holds. A failed update of it is then not undone: the package
    // database goes back, its file does not.
    #[test]
    fn audit_a4_package_files_inside_a_settled_unit_go_back_with_an_undo() {
        let w = world();
        let r = w.root("@");
        removed_with_data_left(&w);
        installed_again(&w, "1-1", "v1");
        assert!(settle(&w.at("@", B0)).is_ok());
        // An update of it, which fails and is undone.
        w.snapshot(5);
        installed_again(&w, "2-1", "v2");
        let lost = undo_to_5(&w);
        assert!(
            r.join("var/lib/pacman/local/shipped-1-1").is_dir(),
            "the database went back"
        );
        assert_eq!(
            read(&r.join("var/lib/shipped/defaults.conf")),
            "v1",
            "shipped 1-1 is installed again by the database, but its file is still 2-1's"
        );
        assert_eq!(lost, Vec::<String>::new());
        // What the service wrote stays as the update window left it.
        assert_eq!(read(&r.join("var/lib/shipped/state")), "data");
        assert_eq!(read(&r.join("var/lib/shipped/cache/x")), "cached");
    }

    #[test]
    fn a_directory_holding_a_path_a_package_lists_is_not_a_unit() {
        let w = world();
        let r = w.root("@");
        add_pkg(&r, "deep", "1-1", &["var/lib/tool/share/rules.conf"]);
        put(&r.join("var/lib/tool/share/rules.conf"), "rules");
        put(&r.join("var/lib/tool/runs/1"), "run");
        put(&r.join("var/lib/tool/share/local"), "mine");
        let u = rel_units(&r);
        assert!(!u.contains(&"var/lib/tool".to_owned()), "{u:?}");
        assert!(u.contains(&"var/lib/tool/runs".to_owned()), "{u:?}");
        assert!(u.contains(&"var/lib/tool/share/local".to_owned()), "{u:?}");
        assert!(settle(&w.at("@", B0)).is_ok());
        assert!(!is_vol(&r.join("var/lib/tool")));
        assert!(is_vol(&r.join("var/lib/tool/runs")));
        w.snapshot(5);
        assert_eq!(
            read(&w.root("@snapshots/5/snapshot/var/lib/tool/share/rules.conf")),
            "rules"
        );
    }

    #[test]
    fn package_files_a_snapshot_lacks_are_named_not_skipped() {
        let w = world();
        removed_with_data_left(&w);
        installed_again(&w, "1-1", "v1");
        // No boot between the install and the update's snapshot.
        w.snapshot(5);
        installed_again(&w, "2-1", "v2");
        assert_eq!(undo_to_5(&w), ["var/lib/shipped/defaults.conf"]);
    }

    #[test]
    fn an_update_waits_while_package_files_are_in_a_subvolume() {
        let w = world();
        let r = w.root("@");
        removed_with_data_left(&w);
        installed_again(&w, "1-1", "v1");
        let found = |r: &Path| {
            let db = read_db(r).unwrap_or_default();
            let vols: Vec<String> = {
                let mut v = Vec::new();
                vols_under(r, r, &mut v);
                v
            };
            taken_over(
                r,
                &owned(&[&db]),
                &["var/log".into(), ".snapshots".into()],
                |rel| vols.iter().any(|v| v == rel),
            )
        };
        assert_eq!(found(&r), ["var/lib/shipped"]);
        // The stand-in's subvolumes are plain directories to the kernel.
        assert!(refuse_update(&w.at("@", B0)).is_ok());
        assert!(!subvolume_root(&r.join("var/lib/shipped")));
        assert!(settle(&w.at("@", B0)).is_ok());
        assert_eq!(found(&r), Vec::<String>::new());
    }

    /// A unit made inside the taken-over subvolume (by an earlier version
    /// of settle), holding a file whose inode shows whether it moved or
    /// was copied.
    fn with_a_nested_unit(w: &World) -> u64 {
        use std::os::unix::fs::MetadataExt;
        let r = w.root("@");
        let fs = Fs {
            top: w.top.clone(),
            boots: RefCell::default(),
        };
        let v = r.join("var/lib/shipped/vm");
        assert!(fs.run("btrfs", &["subvolume", "create", &s(&v)]).is_ok());
        put(&v.join("disk.img"), "disk");
        std::fs::metadata(v.join("disk.img")).map_or(0, |m| m.ino())
    }

    fn returned_as_expected(w: &World, at: usize) {
        let r = w.root("@");
        let shipped = r.join("var/lib/shipped");
        assert!(!is_vol(&shipped), "cut at {at}: back in the root");
        assert_eq!(read(&shipped.join("defaults.conf")), "v1", "cut at {at}");
        assert_eq!(read(&shipped.join("state")), "data", "cut at {at}");
        assert!(is_vol(&shipped.join("cache")), "cut at {at}: its own unit");
        assert_eq!(read(&shipped.join("cache/x")), "cached", "cut at {at}");
        let leftovers: Vec<String> = std::fs::read_dir(r.join("var/lib"))
            .map(|d| {
                d.filter_map(Result::ok)
                    .map(|e| e.file_name().to_string_lossy().into_owned())
                    .filter(|n| n.contains(OURS))
                    .collect()
            })
            .unwrap_or_default();
        assert_eq!(leftovers, Vec::<String>::new(), "cut at {at}");
        assert!(!r.join(NOT_RETURNED.trim_start_matches('/')).exists());
        w.snapshot(9);
        assert_eq!(
            read(&w.root("@snapshots/9/snapshot/var/lib/shipped/defaults.conf")),
            "v1",
            "cut at {at}: the package's file is in root snapshots again"
        );
        assert!(std::fs::remove_dir_all(w.root("@snapshots/9")).is_ok());
    }

    #[test]
    fn a_subvolume_a_package_took_over_goes_back_into_the_root() {
        let w = world();
        removed_with_data_left(&w);
        installed_again(&w, "1-1", "v1");
        let got = settle(&w.at("@", B0));
        assert!(
            got.as_ref()
                .is_ok_and(|s| s.returned == ["var/lib/shipped"] && s.left.is_empty()),
            "{got:?}"
        );
        returned_as_expected(&w, 0);
        assert_eq!(settle(&w.at("@", B0)).ok(), Some(Settled::default()));
    }

    #[test]
    fn the_return_to_the_root_is_cut_off_safe_and_idempotent() {
        quiet();
        let mut at = 1;
        loop {
            let w = world();
            removed_with_data_left(&w);
            installed_again(&w, "1-1", "v1");
            if !killed_at(at, || settle(&w.at("@", B0))) {
                break;
            }
            // The next boot finishes it.
            let again = settle(&w.at("@", B0));
            assert!(
                again.as_ref().is_ok_and(|s| s.left.is_empty()),
                "cut at {at}: {again:?}"
            );
            returned_as_expected(&w, at);
            assert_eq!(
                settle(&w.at("@", B0)).ok(),
                Some(Settled::default()),
                "cut at {at}"
            );
            at += 1;
        }
        assert!(at > 10, "{at}");
    }

    #[test]
    fn a_return_that_fails_before_its_exchange_leaves_the_unit_whole() {
        let w = world();
        let r = w.root("@");
        removed_with_data_left(&w);
        installed_again(&w, "1-1", "v1");
        failpoint::arm("appdata:return-exchange");
        let got = settle(&w.at("@", B0));
        failpoint::disarm_all();
        assert!(
            got.as_ref().is_ok_and(|s| s.returned.is_empty()
                && s.left.len() == 1
                && s.left[0].0 == "var/lib/shipped"),
            "{got:?}"
        );
        let shipped = r.join("var/lib/shipped");
        assert!(is_vol(&shipped), "the unit as it was");
        assert_eq!(read(&shipped.join("cache/x")), "cached");
        assert_eq!(read(&shipped.join("defaults.conf")), "v1");
        assert!(
            !is_vol(&shipped.join("cache")),
            "no unit made inside a subvolume that stayed"
        );
        // The next boot finishes it.
        assert!(settle(&w.at("@", B0)).is_ok_and(|s| s.left.is_empty()));
        returned_as_expected(&w, 0);
    }

    #[test]
    fn a_taken_over_subvolume_holding_subvolumes_stays_and_says_so() {
        use std::os::unix::fs::MetadataExt;
        let w = world();
        let r = w.root("@");
        removed_with_data_left(&w);
        let ino = with_a_nested_unit(&w);
        installed_again(&w, "1-1", "v1");
        let got = settle(&w.at("@", B0));
        let why = "it holds btrfs subvolumes of its own (/var/lib/shipped/vm)";
        assert!(
            got.as_ref().is_ok_and(|s| s.returned.is_empty()
                && s.left
                    .iter()
                    .any(|(u, w)| u == "var/lib/shipped" && w.contains(why))),
            "{got:?}"
        );
        let shipped = r.join("var/lib/shipped");
        assert!(is_vol(&shipped) && is_vol(&shipped.join("vm")));
        assert_eq!(
            std::fs::metadata(shipped.join("vm/disk.img")).map_or(0, |m| m.ino()),
            ino,
            "untouched"
        );
        assert!(!is_vol(&shipped.join("cache")), "no unit made inside it");
        // The update names it, with what to do, not "restart".
        let said = read(&r.join(NOT_RETURNED.trim_start_matches('/')));
        assert!(
            said.starts_with("var/lib/shipped\t") && said.contains(why),
            "{said}"
        );
        // Moved out, the next boot returns it.
        assert!(std::fs::rename(shipped.join("vm"), r.join("var/lib/vm")).is_ok());
        assert!(settle(&w.at("@", B0)).is_ok_and(|s| s.left.is_empty()));
        returned_as_expected(&w, 0);
    }

    #[test]
    fn a_taken_over_subvolume_with_a_mount_inside_stays_and_says_so() {
        let w = world();
        let r = w.root("@");
        removed_with_data_left(&w);
        installed_again(&w, "1-1", "v1");
        assert!(std::fs::create_dir_all(r.join("var/lib/shipped/media")).is_ok());
        put(
            &r.join("proc/self/mountinfo"),
            "36 1 0:30 /@ / rw shared:1 - btrfs /dev/vda2 rw,subvol=/@\n38 36 0:30 /@snapshots /.snapshots rw shared:3 - btrfs /dev/vda2 rw,subvol=/@snapshots\n40 36 0:30 /@log /var/log rw - btrfs /dev/vda2 rw,subvol=/@log\n41 36 0:40 / /var/lib/shipped/media rw - ext4 /dev/vdb1 rw\n",
        );
        let got = settle(&w.at("@", B0));
        assert!(
            got.as_ref()
                .is_ok_and(|s| s.left.iter().any(|(u, why)| u == "var/lib/shipped"
                    && why.contains("/var/lib/shipped/media is mounted inside it"))),
            "{got:?}"
        );
        assert!(is_vol(&r.join("var/lib/shipped")));
        assert!(!is_vol(&r.join("var/lib/shipped/cache")));
    }

    #[test]
    fn the_update_says_what_clears_each_place_it_waits_for() {
        let found = [
            "var/lib/a".to_owned(),
            "var/lib/b".to_owned(),
            "var/lib/c".to_owned(),
        ];
        let said = "var/lib/b\tit holds btrfs subvolumes of its own (/var/lib/b/vm); move those out of it, then restart\nvar/lib/bb\tother\n";
        let mounts = ["var/lib/c/media".to_owned()];
        let got = refusal(&found, &mounts, said).unwrap_or_default();
        assert!(
            got.contains("/var/lib/b: it holds btrfs subvolumes of its own (/var/lib/b/vm)"),
            "{got}"
        );
        assert!(
            got.contains(
                "/var/lib/c: a package lists files in it, but /var/lib/c/media is mounted inside it"
            ),
            "{got}"
        );
        assert!(
            got.contains(
                "/var/lib/a: they go back into the system at the next start; restart, then update"
            ),
            "{got}"
        );
        assert!(!got.contains("other"), "{got}");
        assert_eq!(refusal(&[], &mounts, said), None);
    }

    /// A unit that is a subvolume in the snapshot but no longer exists in
    /// the root being replaced (its app removed it, or the person dropped
    /// it to make it again) leaves no read-only stand-in in the restored
    /// root: nothing could write there, and no data comes for it.
    #[test]
    fn a_stand_in_with_no_data_to_come_is_not_left_behind() {
        let w = world();
        assert!(settle(&w.at("@", B0)).is_ok());
        assert!(is_vol(&w.root("@/var/lib/postgres/data")));
        w.snapshot(5);
        // The cluster is dropped after the snapshot (`rm -rf` removes an
        // emptied subvolume as root).
        assert!(std::fs::remove_dir_all(w.root("@/var/lib/postgres/data")).is_ok());
        w.rollback(5);
        let got = one(carry(&w.at(&format!("@.broken-{ID}"), B0), When::Shutdown));
        assert!(got.is_ok(), "{got:?}");
        // The restored root's first boot.
        let m = w.at("@", B1);
        *m.exec.boots.borrow_mut() = format!("-1 {B0}\n 0 {B1}\n");
        let _ = one(carry(&m, When::Boot));
        let settled = settle(&m).expect("settled");
        let data = w.root("@/var/lib/postgres/data");
        assert!(
            !is_placeholder(&data),
            "the restored root keeps a read-only stand-in at /var/lib/postgres/data with no data coming: postgres cannot create its cluster there; settle says {:?}; record waiting: {}; report: {:?}",
            settled.left,
            !no_record(&w.root("@")),
            read(&w.root("@").join(REPORT.trim_start_matches('/')))
        );
    }

    /// What `--bring-back` kept beside a unit for the person
    /// (`.NAME.simurvan-kept-<id>`) is their data, a unit like any other:
    /// the next rollback carries it into the restored root too.
    #[test]
    fn what_bring_back_kept_beside_a_unit_survives_the_next_rollback() {
        let w = world();
        w.snapshot(5);
        written_after(&w);
        w.rollback(5);
        put(&w.root("@/var/lib/postgres/data/base/1"), "rows since");
        let m = w.at("@", B1);
        *m.exec.boots.borrow_mut() = String::new();
        assert!(ask(&m, None).is_ok());
        let got = one(carry(&m, When::Boot)).ok().flatten().expect("carried");
        let aside = format!("var/lib/postgres/.data.simurvan-kept-{ID}");
        assert_eq!(got.aside.len(), 1, "{got:?}");
        assert_eq!(read(&w.root("@").join(&aside).join("base/1")), "rows since");
        // Later the person rolls back again, to snapshot 5 (rollback.rs's
        // steps, with a new id), and the machine shuts down.
        let r2 = w.at("@", B1);
        assert!(begin(&r2, ID2, 5).is_ok());
        let fs = Fs {
            top: w.top.clone(),
            boots: RefCell::default(),
        };
        let copy = w.root(&format!("@.rollback-{ID2}"));
        assert!(
            fs.run(
                "btrfs",
                &[
                    "subvolume",
                    "snapshot",
                    &s(&w.root("@snapshots/5/snapshot")),
                    &s(&copy)
                ]
            )
            .is_ok()
        );
        put(&copy.join("var/lib/simurvan/rollback-of"), ID2);
        assert!(
            fs.run(
                "mv",
                &[
                    "--exchange",
                    "--no-target-directory",
                    &s(&copy),
                    &s(&w.root("@"))
                ]
            )
            .is_ok()
        );
        assert!(std::fs::rename(&copy, w.root(&format!("@.broken-{ID2}"))).is_ok());
        assert!(std::fs::remove_file(w.root("@/var/lib/simurvan/rollback-of")).is_ok());
        let got = one(carry(&w.at(&format!("@.broken-{ID2}"), B1), When::Shutdown));
        let got = got.ok().flatten().expect("carried");
        assert_eq!(
            read(&w.root("@").join(&aside).join("base/1")),
            "rows since",
            "the kept-beside data is only in @.broken-{ID2} now; carry moved {:?}, left {:?}",
            got.moved,
            got.left
        );
    }

    /// A snapshot's stand-in no waiting record has data for (its record
    /// was closed, or the root is from before carries) is removed by
    /// settle and said; while a record waits, it stays: its data comes.
    #[test]
    fn settle_removes_a_stand_in_only_when_no_record_waits() {
        let w = world();
        assert!(settle(&w.at("@", B0)).is_ok());
        w.snapshot(5);
        w.rollback(5);
        let m = w.at("@", B1);
        let data = w.root("@/var/lib/postgres/data");
        assert!(is_placeholder(&data));
        let settled = settle(&m).expect("settled");
        assert!(settled.cleared.is_empty(), "{settled:?}");
        assert_eq!(settled.left.len(), 1, "{settled:?}");
        assert!(is_placeholder(&data), "its data comes with the carry");
        forget(&m, ID);
        let settled = settle(&m).expect("settled");
        assert_eq!(settled.cleared, ["var/lib/postgres/data"], "{settled:?}");
        assert!(settled.left.is_empty(), "{settled:?}");
        assert!(std::fs::symlink_metadata(&data).is_err());
    }

    /// Only what this module makes for its own work is skipped; what a
    /// carry kept for the person is a unit.
    #[test]
    fn only_working_names_are_ours() {
        for name in [
            ".data.simurvan-new",
            ".data.simurvan-plain",
            ".data.simurvan-carry",
            ".data.simurvan-carry-20261222T000000Z",
            ".data.simurvan-kept-20261222T000000Z.simurvan-new",
            ".data.simurvan-kept-",
        ] {
            assert!(ours(name), "{name}");
        }
        for name in [
            "data",
            ".data.simurvan-kept-20261222T000000Z",
            ".x.simurvan-kept-1.simurvan-kept-2",
        ] {
            assert!(!ours(name), "{name}");
        }
    }
}
