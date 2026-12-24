//! The machine's disks, and which of them may be erased.

use crate::Error;
use serde::Deserialize;
use simurvan_system::{Exec, Machine};
use std::collections::{HashMap, HashSet};

/// The smallest disk Simurvan installs to.
pub const MIN_SIZE: u64 = 20 << 30;

/// A partition, as the interface shows it before erasing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Part {
    pub path: String,
    pub size: u64,
    pub fstype: Option<String>,
    pub label: Option<String>,
    pub mountpoints: Vec<String>,
}

/// Unpartitioned space on a GPT disk, in sectors, aligned to 1 MiB
/// (ADR 0023 decision 1). `end` is the last sector, inclusive.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Gap {
    pub start: u64,
    pub end: u64,
    pub sector: u64,
}

impl Gap {
    pub fn bytes(&self) -> u64 {
        (self.end + 1 - self.start) * self.sector
    }
}

/// A disk's partition table, as `sfdisk --json` reads it.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Table {
    /// `gpt` or `dos`.
    pub label: String,
    pub sector: u64,
    /// Free gaps, largest first, counting [`Table::reclaim`] as free.
    pub gaps: Vec<Gap>,
    /// Partition numbers in use (a new partition takes one that is not).
    pub numbers: Vec<u32>,
    /// Partitions an earlier install of Simurvan made and never finished
    /// (named [`ESP_NAME_UNFINISHED`] or [`ROOT_NAME_UNFINISHED`]): reused,
    /// never others. A finished install's partitions ([`ESP_NAME`],
    /// [`ROOT_NAME`]) are in use like any other (ADR 0054).
    pub reclaim: Vec<u32>,
    /// Each of [`Table::reclaim`] with its first and last sector, so a
    /// re-run of a failed install finds the partitions it made in its own
    /// gap (audit IH-01).
    pub reclaim_at: Vec<(u32, u64, u64)>,
}

/// GPT names of the two partitions of a finished Simurvan install.
pub const ESP_NAME: &str = "Simurvan EFI";
pub const ROOT_NAME: &str = "Simurvan";
/// GPT names the two partitions carry from the moment the installer makes
/// them until its very last step: only a partition with one of these names
/// is ever reclaimed (ADR 0054). The finished names replace them once the
/// install is verified, marked and its factory snapshot is on the disk.
pub const ESP_NAME_UNFINISHED: &str = "Simurvan EFI (unfinished)";
pub const ROOT_NAME_UNFINISHED: &str = "Simurvan (unfinished)";

/// A whole disk.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Disk {
    pub path: String,
    pub size: u64,
    pub model: Option<String>,
    pub serial: Option<String>,
    /// The World Wide Name the disk reports, when it has one.
    pub wwn: Option<String>,
    /// Its shortest link in `/dev/disk/by-id/` (udev's `ID-LINK`), made
    /// from what the disk says it is, not from the order it was found in.
    pub id_link: Option<String>,
    pub transport: Option<String>,
    pub removable: bool,
    pub read_only: bool,
    pub parts: Vec<Part>,
    /// Why it may not be installed to; `None` when it may.
    pub refused: Option<String>,
    /// Its partition table, when it has one.
    pub table: Option<Table>,
    /// Old LVM volumes, RAID arrays, unlocked LUKS containers and other
    /// device-mapper devices on this disk alone, active but not mounted:
    /// they keep its partitions open.
    /// An erase stops them first (outermost last); a free-space install
    /// cannot use the disk while they run.
    pub held: Vec<Holder>,
}

/// Whether lsblk's `TYPE` for a device under a disk is one built on it
/// that keeps its partitions open: everything but the disk itself and its
/// partitions. That is RAID (see [`is_md`]) and every device-mapper kind:
/// LVM, LUKS, multipath, and `dm` for the rest, such as dm-integrity or a
/// `dmsetup create` (audit IL-08: only `lvm`, `crypt` and `raid*` were
/// known, and the erase then failed at partprobe, "Device or resource
/// busy"). A kind lsblk adds later counts too: stopping it is tried, and a
/// failure stops the erase naming it, never a busy disk found later.
pub(crate) fn is_holder(kind: &str) -> bool {
    kind != "part" && kind != "disk"
}

/// Whether a holder of lsblk's `TYPE` is an md array, stopped with `mdadm`
/// rather than device-mapper: lsblk names an array by its level (`raid1`,
/// `linear`, `container`...), or `md` when it has none.
pub(crate) fn is_md(kind: &str) -> bool {
    kind.starts_with("raid")
        || matches!(kind, "linear" | "multipath" | "faulty" | "container" | "md")
}

/// A device-mapper or RAID device built on a disk's partitions.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Holder {
    /// `/dev/mapper/vg-root`, `/dev/md127`.
    pub path: String,
    /// lsblk's type: `lvm`, `crypt`, `raid1`, `linear`, `mpath`, `dm`...
    pub kind: String,
}

impl Holder {
    /// What it is, in words.
    pub fn what(&self) -> &'static str {
        match self.kind.as_str() {
            "lvm" => "an old LVM volume",
            "crypt" => "an unlocked encrypted volume",
            "mpath" => "a multipath device",
            k if is_md(k) => "an old RAID array",
            _ => "a device-mapper volume",
        }
    }
}

impl Disk {
    pub fn installable(&self) -> bool {
        self.refused.is_none()
    }
    /// A partition encrypted with `BitLocker`: installing next to it
    /// changes the boot order, and the system that encrypted it may then ask
    /// for its recovery key.
    pub fn bitlocker(&self) -> Option<&Part> {
        self.parts
            .iter()
            .find(|p| p.fstype.as_deref() == Some("BitLocker"))
    }
    /// The gap a free-space install would use, or why there is none.
    ///
    /// # Errors
    ///
    /// Names why this disk cannot take a free-space install.
    pub fn free_space(&self) -> Result<Gap, String> {
        if let Some(r) = &self.refused {
            return Err(r.clone());
        }
        if let Some(h) = self.held.first() {
            return Err(format!(
                "{} ({}) is active on it; only erasing the whole disk can use it",
                h.what(),
                h.path
            ));
        }
        let Some(t) = &self.table else {
            return Err(if self.parts.is_empty() {
                "the disk is empty, so all of it is used".into()
            } else {
                "its partition table could not be read".into()
            });
        };
        if t.label != "gpt" {
            return Err(format!(
                "its partition table is {} (MBR); installing next to another system needs GPT",
                t.label
            ));
        }
        match t.gaps.first() {
            Some(g) if g.bytes() >= MIN_SIZE => Ok(*g),
            Some(g) => Err(format!(
                "the largest free space is {} ({} needed): make room with the other system's own tools first",
                human(g.bytes()),
                human(MIN_SIZE)
            )),
            None => Err(format!(
                "no free space ({} needed): make room with the other system's own tools first",
                human(MIN_SIZE)
            )),
        }
    }
    /// What tells this disk from another the kernel may later give the
    /// same name (audit IC-1).
    pub fn identity(&self) -> Identity {
        Identity {
            size: self.size,
            model: self.model.clone(),
            serial: self.serial.clone(),
            wwn: self.wwn.clone(),
            id_link: self.id_link.clone(),
        }
    }
    /// `path  size  model`, one line.
    pub fn summary(&self) -> String {
        format!(
            "{}  {}  {}",
            self.path,
            human(self.size),
            self.model.as_deref().unwrap_or("(no model name)")
        )
    }
}

/// What a disk says it is, apart from the name the kernel gave it.
///
/// A USB, Thunderbolt or SD disk is named (`/dev/sdb`) in the order it was
/// found: unplug one and plug in another, and the other can take the same
/// name. Its size, model, serial number, World Wide Name and udev's
/// `/dev/disk/by-id/` link do not move with the name (audit IC-1). Two
/// disks of one model and size that report no serial and no WWN cannot be
/// told apart by any of these.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Identity {
    pub size: u64,
    pub model: Option<String>,
    pub serial: Option<String>,
    pub wwn: Option<String>,
    pub id_link: Option<String>,
}

impl Identity {
    /// `size  model  serial S`, as the summary named the disk.
    fn words(&self) -> String {
        format!(
            "{}  {}{}",
            human(self.size),
            self.model.as_deref().unwrap_or("(no model name)"),
            self.serial
                .as_deref()
                .map(|s| format!("  serial {s}"))
                .unwrap_or_default()
        )
    }
}

/// The lsblk call [`still_there`] makes, the disk's path after it.
pub const IDENTITY: [&str; 5] = [
    "-J",
    "-b",
    "-d",
    "-o",
    "PATH,TYPE,SIZE,MODEL,SERIAL,WWN,ID-LINK",
];

/// Why `now` (what is at `want`'s path now; `None` when nothing is) is not
/// the disk `want` was when it was confirmed, in words; `None` when it is.
pub fn not_the_same(want: &Disk, now: Option<&Identity>) -> Option<String> {
    let was = want.identity();
    match now {
        None => Some(format!(
            "The disk {}  {} is no longer on this machine.",
            want.path,
            was.words()
        )),
        Some(n) if *n == was => None,
        Some(n) => Some(format!(
            "{} is now another disk: {} (the one confirmed was {}).",
            want.path,
            n.words(),
            was.words()
        )),
    }
}

/// Whether the disk confirmed as `want` is still the disk at its path,
/// read again now (audit IC-1, ADR 0069 decision 4): its `/dev/disk/by-id/`
/// link, when it had one, still leads to that path, and what lsblk reads
/// at the path (size, model, serial, WWN, by-id link) is what it was.
/// Nothing is written.
///
/// # Errors
///
/// Why not, in words: gone, moved to another name, another disk under its
/// name, or lsblk could not read it.
pub fn still_there<E: Exec>(m: &Machine<E>, want: &Disk) -> Result<(), String> {
    if let Some(link) = &want.id_link {
        let at = std::path::Path::new("/dev/disk/by-id").join(link);
        match std::fs::read_link(m.path(&at.to_string_lossy())) {
            Err(_) => return Err(not_the_same(want, None).unwrap_or_default()),
            Ok(to) => {
                let to = lexical(&at.parent().unwrap_or(&at).join(to));
                if to != std::path::Path::new(&want.path) {
                    return Err(format!(
                        "The disk {}  {} is now {}, not {}.",
                        want.path,
                        want.identity().words(),
                        to.display(),
                        want.path
                    ));
                }
            }
        }
    }
    let mut args = IDENTITY.to_vec();
    args.push(&want.path);
    let out = m
        .exec
        .output("lsblk", &args)
        .map_err(|e| format!("{} cannot be read again ({e}).", want.path))?;
    let now = parse_identity(&out, &want.path)
        .map_err(|why| format!("{} cannot be read again ({why}).", want.path))?;
    not_the_same(want, now.as_ref()).map_or(Ok(()), Err)
}

/// The identity in lsblk's [`IDENTITY`] answer for `path`; `None` when it
/// names no whole disk there.
fn parse_identity(json: &str, path: &str) -> Result<Option<Identity>, String> {
    let l: Lsblk = serde_json::from_str(json).map_err(|e| format!("lsblk's output: {e}"))?;
    Ok(l.blockdevices
        .into_iter()
        .find(|d| d.path == path && d.kind == "disk")
        .map(|d| Identity {
            size: d.size.unwrap_or(0),
            model: clean(d.model),
            serial: clean(d.serial),
            wwn: clean(d.wwn),
            id_link: clean(d.id_link),
        }))
}

/// `p` with `.` and `..` taken out by name (a by-id link is relative:
/// `../../sdb`), without asking the file system.
fn lexical(p: &std::path::Path) -> std::path::PathBuf {
    use std::path::Component;
    let mut out = std::path::PathBuf::new();
    for c in p.components() {
        match c {
            Component::ParentDir => {
                out.pop();
            }
            Component::CurDir => {}
            c => out.push(c),
        }
    }
    out
}

/// Bytes as the interface shows them: GiB with one decimal, or MiB.
pub fn human(bytes: u64) -> String {
    #[allow(clippy::cast_precision_loss, reason = "a size shown to one decimal")]
    let gib = bytes as f64 / f64::from(1u32 << 30);
    if gib >= 1.0 {
        format!("{gib:.1} GiB")
    } else {
        format!("{} MiB", bytes >> 20)
    }
}

#[derive(Deserialize)]
struct Lsblk {
    blockdevices: Vec<Dev>,
}

#[derive(Deserialize, Clone)]
struct Dev {
    #[serde(default)]
    name: Option<String>,
    #[serde(default)]
    pkname: Option<String>,
    path: String,
    #[serde(rename = "type")]
    kind: String,
    size: Option<u64>,
    model: Option<String>,
    serial: Option<String>,
    #[serde(default)]
    wwn: Option<String>,
    #[serde(default, rename = "id-link")]
    id_link: Option<String>,
    tran: Option<String>,
    #[serde(default)]
    rm: bool,
    #[serde(default)]
    ro: bool,
    fstype: Option<String>,
    label: Option<String>,
    #[serde(default)]
    mountpoints: Vec<Option<String>>,
    #[serde(default)]
    children: Vec<Dev>,
}

/// The lsblk call [`discover`] makes.
///
/// NAME is asked for although nothing reads it: without it lsblk prints a
/// flat list instead of a tree, and the partitions under a disk (with their
/// mount points) were lost (ISO E2E run 46329737216 showed a partitioned
/// disk as "no partitions"). PKNAME lets [`parse`] attach partitions even
/// from a flat list.
pub const LSBLK: [&str; 4] = [
    "-J",
    "-b",
    "-o",
    "NAME,PKNAME,PATH,TYPE,SIZE,MODEL,SERIAL,WWN,ID-LINK,TRAN,RM,RO,FSTYPE,LABEL,MOUNTPOINTS",
];

fn clean(s: Option<String>) -> Option<String> {
    s.map(|v| v.trim().to_owned()).filter(|v| !v.is_empty())
}

/// Where archiso keeps its state: there while the live ISO runs.
const ARCHISO: &str = "/run/archiso";

/// Why a removable disk is not offered when the ISO's own disk is unknown
/// (ADR 0099, audit IC-8).
pub const BOOT_DISK_UNKNOWN: &str = "the disk the Simurvan ISO started from could not be found, and it may be this one: no removable disk is offered. Start the ISO again (without copying it to memory), or install to a disk that is not removable";

/// Every whole disk, each with the reason it may not be erased, if any.
/// `boot_disk` is the disk the live ISO runs from (see [`boot_disk`]);
/// when the ISO runs and it is unknown, every removable disk is refused.
///
/// # Errors
///
/// Fails when lsblk cannot run or its output cannot be read.
pub fn discover<E: Exec>(m: &Machine<E>, boot_disk: Option<&str>) -> Result<Vec<Disk>, Error> {
    let out = m.exec.output("lsblk", &LSBLK)?;
    let mut disks = parse(&out, boot_disk)?;
    // ADR 0099 (audit IC-8): the ISO runs, and the disk it started from
    // could not be found (`copytoram` unmounted it, a helper failed): any
    // removable disk may be it, so none is offered, and each says why.
    if boot_disk.is_none() && m.path(ARCHISO).exists() {
        for d in disks
            .iter_mut()
            .filter(|d| d.removable && d.refused.is_none())
        {
            d.refused = Some(BOOT_DISK_UNKNOWN.to_owned());
        }
    }
    for d in disks.iter_mut().filter(|d| d.installable()) {
        // An empty disk has no table: sfdisk says so and fails.
        if let Ok(json) = m.exec.output("sfdisk", &["--json", &d.path]) {
            d.table = parse_table(&json, &d.path).ok();
        }
    }
    Ok(disks)
}

/// lsblk's flat list (no tree) as a tree: every child under its parent by
/// PKNAME, however deep the stack (audit IC-7).
///
/// The children are first grouped by their parent's name, then attached
/// from each top-level device down, so neither the order lsblk prints them
/// in nor the depth of a stack (partition, LUKS, LVM, ...) can leave one
/// out. A device that names a parent no line has stays top-level, as lsblk
/// shows it. A holder listed once per member (a RAID array, a volume group
/// on two partitions) is attached under each, so each disk sees what is
/// mounted on it.
fn tree(devs: Vec<Dev>) -> Vec<Dev> {
    let names: HashSet<String> = devs.iter().filter_map(|d| d.name.clone()).collect();
    let mut tops = Vec::new();
    let mut children: HashMap<String, Vec<Dev>> = HashMap::new();
    for d in devs {
        match d.pkname.as_deref().filter(|p| !p.is_empty()) {
            Some(p) if names.contains(p) => children.entry(p.to_owned()).or_default().push(d),
            _ => tops.push(d),
        }
    }
    let mut path = Vec::new();
    for t in &mut tops {
        attach(t, &children, &mut path);
    }
    tops
}

/// [`tree`]'s step: `d`'s children, each with its own below it. `path` is
/// the chain of names above `d`; a name already on it (a loop, which only
/// a malformed list can make) is not followed again.
fn attach(d: &mut Dev, children: &HashMap<String, Vec<Dev>>, path: &mut Vec<String>) {
    let Some(name) = d.name.clone() else { return };
    let Some(kids) = children.get(&name) else {
        return;
    };
    if path.contains(&name) {
        return;
    }
    path.push(name);
    for k in kids {
        let mut k = k.clone();
        attach(&mut k, children, path);
        d.children.push(k);
    }
    path.pop();
}

/// [`discover`] from lsblk's JSON.
///
/// # Errors
///
/// Fails when the JSON is not lsblk's.
pub fn parse(json: &str, boot_disk: Option<&str>) -> Result<Vec<Disk>, Error> {
    let l: Lsblk = serde_json::from_str(json)
        .map_err(|e| Error::Disk(format!("cannot read lsblk's output: {e}")))?;
    let mut disks = Vec::new();
    let tops = tree(l.blockdevices);
    for d in tops.into_iter().filter(|d| d.kind == "disk") {
        let mut parts = Vec::new();
        let mut busy = None;
        let mut held: Vec<Holder> = Vec::new();
        let mut flat = Vec::new();
        collect(&d.children, &mut flat);
        for c in &flat {
            let mps: Vec<String> = c
                .mountpoints
                .iter()
                .flatten()
                .filter(|p| !p.is_empty())
                .cloned()
                .collect();
            if is_holder(&c.kind) {
                // lsblk repeats a holder under each of its members.
                if !held.iter().any(|h| h.path == c.path) {
                    held.push(Holder {
                        path: c.path.clone(),
                        kind: c.kind.clone(),
                    });
                }
            }
            if busy.is_none() {
                if c.fstype.as_deref() == Some("swap") && !mps.is_empty() {
                    busy = Some(format!("{} is active swap", c.path));
                } else if !mps.is_empty() {
                    busy = Some(format!("{} is mounted at {}", c.path, mps.join(", ")));
                }
            }
            if c.kind == "part" {
                parts.push(Part {
                    path: c.path.clone(),
                    size: c.size.unwrap_or(0),
                    fstype: clean(c.fstype.clone()),
                    label: clean(c.label.clone()),
                    mountpoints: mps,
                });
            }
        }
        let size = d.size.unwrap_or(0);
        let refused = if boot_disk == Some(d.path.as_str()) {
            Some("the Simurvan ISO runs from this disk".to_owned())
        } else if d.ro {
            Some("read-only".to_owned())
        } else if d.path.starts_with("/dev/zram")
            || d.path.starts_with("/dev/loop")
            || d.path.starts_with("/dev/sr")
        {
            Some("not a real disk".to_owned())
        } else if let Some(b) = busy {
            Some(b)
        } else if size < MIN_SIZE {
            Some(format!(
                "{} is too small ({} needed)",
                human(size),
                human(MIN_SIZE)
            ))
        } else {
            None
        };
        disks.push(Disk {
            path: d.path,
            size,
            model: clean(d.model),
            serial: clean(d.serial),
            wwn: clean(d.wwn),
            id_link: clean(d.id_link),
            transport: clean(d.tran),
            removable: d.rm,
            read_only: d.ro,
            parts,
            refused,
            table: None,
            held,
        });
    }
    refuse_shared(&mut disks);
    Ok(disks)
}

/// A holder that also sits on another disk (a volume group or array over
/// two disks) cannot be stopped for one of them: both are refused, each
/// naming the other disk.
fn refuse_shared(disks: &mut [Disk]) {
    let owners: Vec<(String, String)> = disks
        .iter()
        .flat_map(|d| d.held.iter().map(|h| (h.path.clone(), d.path.clone())))
        .collect();
    for d in disks.iter_mut() {
        if d.refused.is_some() {
            continue;
        }
        if let Some((h, other)) = d.held.iter().find_map(|h| {
            owners
                .iter()
                .find(|(p, o)| *p == h.path && *o != d.path)
                .map(|(_, o)| (h.path.clone(), o.clone()))
        }) {
            d.refused = Some(format!(
                "{h} also uses {other}; stop it on purpose (vgchange -an, mdadm --stop) to install here"
            ));
        }
    }
}

/// A disk's table from `sfdisk --json DISK`: its free gaps (1 MiB aligned,
/// largest first) between the first and last usable sectors, the partition
/// numbers in use, and the partitions of an earlier Simurvan install that
/// never finished, which count as free. A finished install is kept: its
/// partitions are as used as any other system's (ADR 0054).
///
/// # Errors
///
/// Fails when the JSON is not sfdisk's.
pub fn parse_table(json: &str, disk: &str) -> Result<Table, Error> {
    let bad = |why: &str| Error::Disk(format!("cannot read sfdisk's output for {disk}: {why}"));
    let v: serde_json::Value = serde_json::from_str(json).map_err(|e| bad(&e.to_string()))?;
    let t = v
        .get("partitiontable")
        .ok_or_else(|| bad("no partitiontable"))?;
    let num = |o: &serde_json::Value, k: &str| o.get(k).and_then(serde_json::Value::as_u64);
    let label = t
        .get("label")
        .and_then(serde_json::Value::as_str)
        .unwrap_or_default()
        .to_owned();
    let sector = num(t, "sectorsize").unwrap_or(512).max(512);
    let first = num(t, "firstlba").unwrap_or(2048);
    let last = num(t, "lastlba").unwrap_or(0);
    let mut used: Vec<(u64, u64)> = Vec::new();
    let mut numbers = Vec::new();
    let mut reclaim = Vec::new();
    let mut reclaim_at = Vec::new();
    for p in t
        .get("partitions")
        .and_then(serde_json::Value::as_array)
        .into_iter()
        .flatten()
    {
        let (Some(start), Some(size)) = (num(p, "start"), num(p, "size")) else {
            return Err(bad("a partition without start or size"));
        };
        let node = p
            .get("node")
            .and_then(serde_json::Value::as_str)
            .unwrap_or_default();
        let n: u32 = node
            .strip_prefix(disk)
            .map(|r| r.trim_start_matches('p'))
            .and_then(|r| r.parse().ok())
            .ok_or_else(|| bad(&format!("cannot tell the number of {node}")))?;
        numbers.push(n);
        let name = p
            .get("name")
            .and_then(serde_json::Value::as_str)
            .unwrap_or_default();
        if label == "gpt" && (name == ESP_NAME_UNFINISHED || name == ROOT_NAME_UNFINISHED) {
            reclaim.push(n);
            reclaim_at.push((n, start, start + size.saturating_sub(1)));
        } else {
            used.push((start, start + size.saturating_sub(1)));
        }
    }
    used.sort_unstable();
    let align = (1u64 << 20) / sector;
    let up = |x: u64| x.div_ceil(align) * align;
    let mut gaps = Vec::new();
    let mut cursor = first;
    let mut push = |from: u64, to: u64| {
        let s = up(from);
        // The last sector of the last whole MiB before `to`.
        let e = ((to + 1) / align * align).saturating_sub(1);
        if e > s && e - s + 1 >= align {
            gaps.push(Gap {
                start: s,
                end: e,
                sector,
            });
        }
    };
    for (s, e) in &used {
        if *s > cursor {
            push(cursor, s - 1);
        }
        cursor = cursor.max(e + 1);
    }
    if last >= cursor {
        push(cursor, last);
    }
    gaps.sort_by_key(|g| std::cmp::Reverse(g.bytes()));
    numbers.sort_unstable();
    reclaim.sort_unstable();
    reclaim_at.sort_unstable();
    Ok(Table {
        label,
        sector,
        gaps,
        numbers,
        reclaim,
        reclaim_at,
    })
}

fn collect<'a>(devs: &'a [Dev], out: &mut Vec<&'a Dev>) {
    for d in devs {
        out.push(d);
        collect(&d.children, out);
    }
}

/// The whole disk the live ISO was started from: the parent of the device
/// mounted at archiso's boot mount, or, once archiso copied the ISO to RAM
/// and unmounted it, the device its kernel command line names.
pub fn boot_disk<E: Exec>(m: &Machine<E>) -> Option<String> {
    let mounted = m
        .exec
        .output("findmnt", &["-n", "-o", "SOURCE", "/run/archiso/bootmnt"])
        .unwrap_or_default();
    // After `copytoram` archiso unmounts the medium: it is still the disk
    // the ISO runs from, found the way archiso found it (ADR 0025).
    let src = match mounted.trim() {
        "" => crate::medium::device(m)?.to_string_lossy().into_owned(),
        s => s.to_owned(),
    };
    // The ISO kept as a file on a stick (Ventoy and other multiboot sticks,
    // the live initramfs's simurvan-medium hook): the medium is a loop
    // device, and the disk it runs from is the one holding that file.
    let src = if src.starts_with("/dev/loop") {
        let back = m
            .exec
            .output("losetup", &["-n", "-O", "BACK-FILE", &src])
            .ok()?;
        let back = back.lines().next().unwrap_or("").trim().to_owned();
        if back.is_empty() {
            return None;
        }
        let host = m
            .exec
            .output("findmnt", &["-n", "-o", "SOURCE", "-T", &back])
            .ok()?;
        host.lines().next().unwrap_or("").trim().to_owned()
    } else {
        src
    };
    if src.is_empty() {
        return None;
    }
    whole_disk(m, &src)
}

/// How many layers [`whole_disk`] walks down before it gives up: a
/// partition, a few device-mapper or RAID layers, never a loop.
const MAX_LAYERS: usize = 8;

/// The one whole disk under block device `dev` (ADR 0310), read from
/// sysfs: a partition's parent, and under a device-mapper or RAID device
/// (`/dev/mapper/ventoy`, a LUKS or LVM volume, an md array) the whole
/// disk under each of its `slaves`, which must all be the same one. `None`
/// when the device is not in sysfs, the stack is deeper than
/// [`MAX_LAYERS`], or it rests on more than one disk: nothing is guessed,
/// and the installer refuses every removable disk instead (ADR 0099).
///
/// `lsblk -d -o PKNAME` is not used: it names no parent for a
/// device-mapper device, which made a Ventoy stick's `/dev/mapper/ventoy`
/// the "boot disk" itself, and the stick under it went unrefused.
pub fn whole_disk<E: Exec>(m: &Machine<E>, dev: &str) -> Option<String> {
    // /dev/mapper/NAME is a link to ../dm-N; sysfs knows the kernel name.
    let name = std::fs::canonicalize(m.path(dev))
        .ok()
        .and_then(|p| p.file_name().map(|n| n.to_string_lossy().into_owned()))
        .or_else(|| dev.rsplit('/').next().map(str::to_owned))?;
    disk_of(m, &name, 0).map(|d| format!("/dev/{d}"))
}

fn disk_of<E: Exec>(m: &Machine<E>, name: &str, depth: usize) -> Option<String> {
    if depth > MAX_LAYERS || name.is_empty() || name.contains('/') || name.starts_with('.') {
        return None;
    }
    let sys = m.path(&format!("/sys/class/block/{name}"));
    if !sys.exists() {
        return None;
    }
    if sys.join("partition").exists() {
        // class/block/sdb1 links to …/block/sdb/sdb1: the parent is the disk.
        let real = std::fs::canonicalize(&sys).ok()?;
        let parent = real.parent()?.file_name()?.to_string_lossy().into_owned();
        return disk_of(m, &parent, depth + 1);
    }
    let mut under: Vec<String> = std::fs::read_dir(sys.join("slaves"))
        .map(|d| {
            d.flatten()
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    if under.is_empty() {
        return Some(name.to_owned()); // a whole disk: nothing under it
    }
    under.sort_unstable();
    let mut disks = under.iter().map(|s| disk_of(m, s, depth + 1));
    let first = disks.next()??;
    disks
        .all(|d| d.as_deref() == Some(first.as_str()))
        .then_some(first)
}

#[cfg(test)]
pub(crate) mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;

    /// sysfs as the kernel lays it out for whole disk `disk` with
    /// partitions `parts` under `r`: `sys/devices/…/block/<disk>/<part>`
    /// with its `partition` file, and `sys/class/block/<name>` linking to
    /// each.
    pub(crate) fn sys_disk(r: &std::path::Path, disk: &str, parts: &[&str]) {
        let dir = r.join("sys/devices/pci0000:00/block").join(disk);
        assert!(std::fs::create_dir_all(&dir).is_ok());
        assert!(std::fs::create_dir_all(r.join("sys/class/block")).is_ok());
        let _ = std::os::unix::fs::symlink(&dir, r.join("sys/class/block").join(disk));
        for p in parts {
            let pd = dir.join(p);
            assert!(std::fs::create_dir_all(&pd).is_ok());
            assert!(std::fs::write(pd.join("partition"), "1\n").is_ok());
            let _ = std::os::unix::fs::symlink(&pd, r.join("sys/class/block").join(p));
        }
    }

    /// A device-mapper device `dm` over `slaves`, named `/dev/mapper/<mapper>`.
    pub(crate) fn sys_dm(r: &std::path::Path, dm: &str, mapper: &str, slaves: &[&str]) {
        let dir = r.join("sys/devices/virtual/block").join(dm);
        assert!(std::fs::create_dir_all(dir.join("slaves")).is_ok());
        assert!(std::fs::create_dir_all(r.join("sys/class/block")).is_ok());
        let _ = std::os::unix::fs::symlink(&dir, r.join("sys/class/block").join(dm));
        for sl in slaves {
            let _ = std::os::unix::fs::symlink(
                r.join("sys/class/block").join(sl),
                dir.join("slaves").join(sl),
            );
        }
        assert!(std::fs::create_dir_all(r.join("dev/mapper")).is_ok());
        let _ = std::fs::write(r.join("dev").join(dm), "");
        let _ = std::os::unix::fs::symlink(format!("../{dm}"), r.join("dev/mapper").join(mapper));
    }

    /// ADR 0310: the whole disk under a device, walked in sysfs through
    /// partitions and device-mapper layers; anything ambiguous is none.
    #[test]
    fn the_whole_disk_is_walked_through_partitions_and_device_mapper() {
        use crate::fake::Script;
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        sys_disk(r, "sdb", &["sdb1", "sdb2"]);
        sys_disk(r, "nvme0n1", &["nvme0n1p1"]);
        sys_disk(r, "sdc", &["sdc1"]);
        sys_disk(r, "sr0", &[]);
        // Ventoy's normal mode: the ISO file mapped from the stick itself.
        sys_dm(r, "dm-0", "ventoy", &["sdb"]);
        // Ventoy 1.1.18's VentoyPart, and a LUKS volume: over a partition.
        sys_dm(r, "dm-1", "VentoyPart", &["sdb1"]);
        sys_dm(r, "dm-2", "root", &["nvme0n1p1"]);
        // LVM over that LUKS volume: two layers down to the disk.
        sys_dm(r, "dm-3", "vg-lv", &["dm-2"]);
        // A volume over two disks: no one boot disk.
        sys_dm(r, "dm-4", "span", &["nvme0n1p1", "sdc1"]);
        let m = Machine {
            root: r.to_path_buf(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        let w = |d: &str| whole_disk(&m, d);
        assert_eq!(w("/dev/mapper/ventoy").as_deref(), Some("/dev/sdb"));
        assert_eq!(w("/dev/mapper/VentoyPart").as_deref(), Some("/dev/sdb"));
        assert_eq!(w("/dev/sdb1").as_deref(), Some("/dev/sdb"));
        assert_eq!(w("/dev/sdb").as_deref(), Some("/dev/sdb"));
        assert_eq!(w("/dev/sr0").as_deref(), Some("/dev/sr0"));
        assert_eq!(w("/dev/mapper/root").as_deref(), Some("/dev/nvme0n1"));
        assert_eq!(w("/dev/mapper/vg-lv").as_deref(), Some("/dev/nvme0n1"));
        assert_eq!(w("/dev/mapper/span"), None, "two disks: none guessed");
        assert_eq!(w("/dev/sdz"), None, "not in sysfs: none guessed");
        // A loop of layers ends at the limit, never in a stack overflow.
        sys_dm(r, "dm-8", "a", &["dm-9"]);
        sys_dm(r, "dm-9", "b", &["dm-8"]);
        assert_eq!(w("/dev/mapper/a"), None);
    }

    /// ADR 0310: booted from a Ventoy stick, the medium is Ventoy's
    /// device-mapper device; the boot disk is the stick under it, refused
    /// as a target, never the mapper itself (which let the stick be offered).
    #[test]
    fn a_ventoy_stick_is_the_boot_disk_through_its_mapper() {
        use crate::fake::Script;
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        sys_disk(r, "sdb", &["sdb1", "sdb2"]);
        sys_dm(r, "dm-0", "ventoy", &["sdb"]);
        let m = Machine {
            root: r.to_path_buf(),
            exec: Script::default().ok(
                "findmnt -n -o SOURCE /run/archiso/bootmnt",
                "/dev/mapper/ventoy\n",
            ),
            arch: simurvan_system::Arch::X86_64,
        };
        assert_eq!(boot_disk(&m).as_deref(), Some("/dev/sdb"));
    }

    const JSON: &str = r#"{"blockdevices":[
      {"path":"/dev/sda","type":"disk","size":16106127360,"model":"SanDisk Ultra  ","serial":"4C53","tran":"usb","rm":true,"ro":false,"fstype":"iso9660","label":"SIMURVAN","mountpoints":[null],
       "children":[{"path":"/dev/sda1","type":"part","size":1000000000,"fstype":"iso9660","label":"SIMURVAN","mountpoints":["/run/archiso/bootmnt"]}]},
      {"path":"/dev/nvme0n1","type":"disk","size":512110190592,"model":"Samsung SSD 980","serial":"S64","tran":"nvme","rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
       "children":[{"path":"/dev/nvme0n1p1","type":"part","size":104857600,"fstype":"vfat","label":"SYSTEM","mountpoints":[null]},
                   {"path":"/dev/nvme0n1p2","type":"part","size":511000000000,"fstype":"ntfs","label":"OtherOS","mountpoints":[null]}]},
      {"path":"/dev/vda","type":"disk","size":10737418240,"model":null,"serial":null,"tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null]},
      {"path":"/dev/sdb","type":"disk","size":64424509440,"model":"Data","serial":"X","tran":"sata","rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
       "children":[{"path":"/dev/sdb1","type":"part","size":64424509440,"fstype":"swap","label":null,"mountpoints":["[SWAP]"]}]},
      {"path":"/dev/sdc","type":"disk","size":64424509440,"model":"Crypt","serial":"Y","tran":"sata","rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
       "children":[{"path":"/dev/sdc1","type":"part","size":64424509440,"fstype":"crypto_LUKS","label":null,"mountpoints":[null],
         "children":[{"path":"/dev/mapper/x","type":"crypt","size":64424509440,"fstype":"ext4","label":null,"mountpoints":[null]}]}]},
      {"path":"/dev/zram0","type":"disk","size":4294967296,"model":null,"serial":null,"tran":null,"rm":false,"ro":false,"fstype":"swap","label":null,"mountpoints":["[SWAP]"]},
      {"path":"/dev/loop0","type":"loop","size":800000000,"model":null,"serial":null,"tran":null,"rm":false,"ro":true,"fstype":"squashfs","label":null,"mountpoints":["/run/archiso/airootfs"]}
    ]}"#;

    #[test]
    fn only_safe_disks_are_installable_and_each_refusal_says_why() {
        let d = parse(JSON, Some("/dev/sda")).unwrap_or_default();
        let get = |p: &str| d.iter().find(|x| x.path == p).cloned();
        assert!(
            get("/dev/sda").is_some_and(
                |x| x.refused.as_deref() == Some("the Simurvan ISO runs from this disk")
            )
        );
        let nvme = get("/dev/nvme0n1");
        assert!(nvme.as_ref().is_some_and(|x| x.refused.is_none()));
        assert_eq!(nvme.as_ref().map(|x| x.parts.len()), Some(2));
        assert_eq!(
            nvme.as_ref()
                .and_then(|x| x.parts[1].label.clone())
                .as_deref(),
            Some("OtherOS")
        );
        assert_eq!(
            nvme.as_ref().and_then(|x| x.model.clone()).as_deref(),
            Some("Samsung SSD 980")
        );
        assert!(get("/dev/vda").is_some_and(|x| {
            x.refused
                .as_deref()
                .is_some_and(|r| r.contains("too small"))
        }));
        assert!(get("/dev/sdb").is_some_and(|x| {
            x.refused
                .as_deref()
                .is_some_and(|r| r.contains("active swap"))
        }));
        // An unlocked LUKS container, not mounted: erasing may stop it;
        // free space may not be used next to it.
        let sdc = get("/dev/sdc");
        assert!(sdc.as_ref().is_some_and(|x| x.refused.is_none()));
        assert_eq!(
            sdc.as_ref().map(|x| x.held.clone()).unwrap_or_default(),
            vec![Holder {
                path: "/dev/mapper/x".into(),
                kind: "crypt".into()
            }]
        );
        assert!(
            sdc.as_ref()
                .is_some_and(|x| x.free_space().is_err_and(|e| e.contains("only erasing")))
        );
        assert!(get("/dev/zram0").is_some_and(|x| !x.installable()));
        assert!(get("/dev/loop0").is_none());
        assert_eq!(d.iter().filter(|x| x.installable()).count(), 2);
    }

    #[test]
    fn old_volumes_on_one_disk_are_held_on_two_refused_and_mounted_refused() {
        let json = r#"{"blockdevices":[
          {"path":"/dev/vdb","type":"disk","size":42949672960,"model":"A","serial":"1","tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
           "children":[{"path":"/dev/vdb1","type":"part","size":42949672960,"fstype":"crypto_LUKS","label":null,"mountpoints":[null],
             "children":[{"path":"/dev/mapper/old","type":"crypt","size":42949672960,"fstype":"LVM2_member","label":null,"mountpoints":[null],
               "children":[{"path":"/dev/mapper/vg-root","type":"lvm","size":42949672960,"fstype":"ext4","label":null,"mountpoints":[null]}]}]}]},
          {"path":"/dev/vdc","type":"disk","size":42949672960,"model":"B","serial":"2","tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
           "children":[{"path":"/dev/vdc1","type":"part","size":42949672960,"fstype":"linux_raid_member","label":null,"mountpoints":[null],
             "children":[{"path":"/dev/md0","type":"raid1","size":42949672960,"fstype":"ext4","label":null,"mountpoints":[null]}]}]},
          {"path":"/dev/vdd","type":"disk","size":42949672960,"model":"C","serial":"3","tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
           "children":[{"path":"/dev/vdd1","type":"part","size":42949672960,"fstype":"linux_raid_member","label":null,"mountpoints":[null],
             "children":[{"path":"/dev/md0","type":"raid1","size":42949672960,"fstype":"ext4","label":null,"mountpoints":[null]}]}]},
          {"path":"/dev/vde","type":"disk","size":42949672960,"model":"D","serial":"4","tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
           "children":[{"path":"/dev/vde1","type":"part","size":42949672960,"fstype":"LVM2_member","label":null,"mountpoints":[null],
             "children":[{"path":"/dev/mapper/data-home","type":"lvm","size":42949672960,"fstype":"ext4","label":null,"mountpoints":["/mnt/x"]}]}]}
        ]}"#;
        let d = parse(json, None).unwrap_or_default();
        let get = |p: &str| d.iter().find(|x| x.path == p);
        let vdb = get("/dev/vdb");
        assert!(vdb.is_some_and(Disk::installable));
        assert_eq!(
            vdb.map(|x| x.held.iter().map(Holder::what).collect::<Vec<_>>())
                .unwrap_or_default(),
            vec!["an unlocked encrypted volume", "an old LVM volume"]
        );
        for p in ["/dev/vdc", "/dev/vdd"] {
            assert!(
                get(p).is_some_and(|x| x
                    .refused
                    .as_deref()
                    .is_some_and(|r| r.contains("/dev/md0 also uses"))),
                "{p}"
            );
        }
        assert!(get("/dev/vde").is_some_and(|x| {
            x.refused
                .as_deref()
                .is_some_and(|r| r.contains("mounted at /mnt/x"))
        }));
    }

    /// Audit IC-15: the crate's doc said a disk with a device-mapper
    /// partition is never offered, while discovery offers one whose LVM,
    /// RAID, LUKS or other device-mapper devices are active but unmounted
    /// and on it alone, and the erase stops them
    /// (`old_volumes_on_one_disk_are_held_on_two_refused_and_mounted_refused`
    /// holds the behaviour). The doc now says what the code does.
    #[test]
    fn the_crate_doc_says_which_disks_discovery_offers() {
        let doc: String = include_str!("lib.rs")
            .lines()
            .filter_map(|l| l.strip_prefix("//!"))
            .map(str::trim)
            .collect::<Vec<_>>()
            .join(" ");
        assert!(!doc.contains("swap or device-mapper partition"), "{doc}");
        for says in [
            "never one with a mounted partition or volume, or active swap",
            "active but not mounted, on this disk alone, keep it offered",
            "the erase stops them first",
            "one shared with another disk refuses both",
        ] {
            assert!(doc.contains(says), "{says}: {doc}");
        }
    }

    /// Audit IL-08: a plain device-mapper mapping (dm-integrity, a
    /// `dmsetup create`) and a multipath map hold the disk like LVM does.
    #[test]
    fn plain_device_mapper_and_multipath_maps_are_holders() {
        let json = r#"{"blockdevices":[
          {"path":"/dev/vdb","type":"disk","size":42949672960,"model":"A","serial":"1","tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
           "children":[{"path":"/dev/vdb1","type":"part","size":42949672960,"fstype":null,"label":null,"mountpoints":[null],
             "children":[{"path":"/dev/mapper/plain","type":"dm","size":42949672960,"fstype":"ext4","label":null,"mountpoints":[null]}]}]},
          {"path":"/dev/sdc","type":"disk","size":42949672960,"model":"B","serial":"2","tran":null,"rm":false,"ro":false,"fstype":"mpath_member","label":null,"mountpoints":[null],
           "children":[{"path":"/dev/mapper/mpatha","type":"mpath","size":42949672960,"fstype":null,"label":null,"mountpoints":[null]}]},
          {"path":"/dev/vdc","type":"disk","size":42949672960,"model":"C","serial":"3","tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
           "children":[{"path":"/dev/vdc1","type":"part","size":42949672960,"fstype":"linux_raid_member","label":null,"mountpoints":[null],
             "children":[{"path":"/dev/md0","type":"linear","size":42949672960,"fstype":null,"label":null,"mountpoints":[null]}]}]}
        ]}"#;
        let d = parse(json, None).unwrap_or_default();
        let held = |p: &str| {
            d.iter()
                .find(|x| x.path == p)
                .map(|x| x.held.clone())
                .unwrap_or_default()
        };
        assert_eq!(
            held("/dev/vdb"),
            vec![Holder {
                path: "/dev/mapper/plain".into(),
                kind: "dm".into()
            }]
        );
        assert_eq!(
            held("/dev/sdc"),
            vec![Holder {
                path: "/dev/mapper/mpatha".into(),
                kind: "mpath".into()
            }]
        );
        assert!(
            d.iter()
                .find(|x| x.path == "/dev/vdb")
                .is_some_and(|x| x.free_space().is_err_and(|e| e.contains("device-mapper")))
        );
        // An md array named by a level other than raid* is an array still.
        let md = held("/dev/vdc");
        assert_eq!(
            md,
            vec![Holder {
                path: "/dev/md0".into(),
                kind: "linear".into()
            }]
        );
        assert_eq!(md[0].what(), "an old RAID array");
    }

    #[test]
    fn the_usb_stick_is_refused_even_when_boot_disk_is_unknown_if_mounted() {
        let d = parse(JSON, None).unwrap_or_default();
        assert!(d.iter().any(|x| {
            x.path == "/dev/sda"
                && x.refused
                    .as_deref()
                    .is_some_and(|r| r.contains("mounted at /run/archiso/bootmnt"))
        }));
    }

    /// Audit IC-8: the ISO runs (`/run/archiso`) from a stick it copied to
    /// RAM and unmounted, and the disk it started from cannot be found:
    /// every removable disk is refused, saying why; the internal disk is
    /// still offered. Outside the ISO nothing is refused for it.
    #[test]
    fn removable_disks_are_refused_when_the_iso_runs_from_an_unknown_disk() {
        use crate::fake::Script;
        let json = r#"{"blockdevices":[
          {"path":"/dev/sda","type":"disk","size":64023257088,"model":"Ultra","serial":"4C53","tran":"usb","rm":true,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
           "children":[{"path":"/dev/sda1","type":"part","size":1000000000,"fstype":"iso9660","label":"SIMURVAN","mountpoints":[null]}]},
          {"path":"/dev/nvme0n1","type":"disk","size":512110190592,"model":"NVMe","serial":"S","tran":"nvme","rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null]}]}"#;
        let t = tempfile::tempdir().expect("temp dir");
        let found = |iso: bool| {
            if iso {
                std::fs::create_dir_all(t.path().join("run/archiso")).expect("run/archiso");
            }
            let m = Machine {
                root: t.path().to_owned(),
                exec: Script::default().ok("lsblk", json).lenient(),
                arch: simurvan_system::Arch::X86_64,
            };
            discover(&m, None).unwrap_or_default()
        };
        let outside = found(false);
        assert_eq!(outside.len(), 2, "{outside:?}");
        assert!(outside.iter().all(|d| d.refused.is_none()), "{outside:?}");
        let d = found(true);
        let stick = d.iter().find(|d| d.path == "/dev/sda");
        assert!(
            stick.is_some_and(|s| s
                .refused
                .as_deref()
                .is_some_and(|r| r.contains("could not be found") && r.contains("removable"))),
            "{d:?}"
        );
        assert!(
            d.iter()
                .any(|d| d.path == "/dev/nvme0n1" && d.refused.is_none()),
            "{d:?}"
        );
        // Known, it is the one refused, by its own reason; others stay.
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default().ok("lsblk", json).lenient(),
            arch: simurvan_system::Arch::X86_64,
        };
        let d = discover(&m, Some("/dev/sda")).unwrap_or_default();
        assert!(d.iter().any(|d| d.path == "/dev/sda"
            && d.refused.as_deref() == Some("the Simurvan ISO runs from this disk")));
    }

    #[test]
    fn the_boot_disk_is_known_after_archiso_copied_the_iso_to_ram() {
        use crate::fake::Script;
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        assert!(std::fs::create_dir_all(r.join("dev/disk/by-uuid")).is_ok());
        assert!(std::fs::create_dir_all(r.join("proc")).is_ok());
        assert!(std::fs::write(r.join("dev/sda1"), "").is_ok());
        assert!(std::os::unix::fs::symlink("../../sda1", r.join("dev/disk/by-uuid/U")).is_ok());
        assert!(std::fs::write(r.join("proc/cmdline"), "archisosearchuuid=U\n").is_ok());
        sys_disk(r, "sda", &["sda1"]);
        sys_disk(r, "sdb", &["sdb1"]);
        sys_disk(r, "sr0", &[]);
        // Unmounted: findmnt finds nothing and fails.
        let m = Machine {
            root: r.to_path_buf(),
            exec: Script::default().fail("findmnt -n -o SOURCE /run/archiso/bootmnt", ""),
            arch: simurvan_system::Arch::X86_64,
        };
        assert_eq!(boot_disk(&m).as_deref(), Some("/dev/sda"));
        // Mounted: the mount says which.
        let m = Machine {
            root: r.to_path_buf(),
            exec: Script::default().ok("findmnt -n -o SOURCE /run/archiso/bootmnt", "/dev/sr0\n"),
            arch: simurvan_system::Arch::X86_64,
        };
        assert_eq!(boot_disk(&m).as_deref(), Some("/dev/sr0"));
        // The ISO as a file on a Ventoy stick: the disk holding the file.
        let m = Machine {
            root: r.to_path_buf(),
            exec: Script::default()
                .ok("findmnt -n -o SOURCE /run/archiso/bootmnt", "/dev/loop0\n")
                .ok(
                    "losetup -n -O BACK-FILE /dev/loop0",
                    "/run/simurvan/host/ISO/simurvan.iso\n",
                )
                .ok(
                    "findmnt -n -o SOURCE -T /run/simurvan/host/ISO/simurvan.iso",
                    "/dev/sdb1\n",
                ),
            arch: simurvan_system::Arch::X86_64,
        };
        assert_eq!(boot_disk(&m).as_deref(), Some("/dev/sdb"));
        // Neither: no boot disk, nothing guessed.
        assert!(std::fs::write(r.join("proc/cmdline"), "quiet\n").is_ok());
        let m = Machine {
            root: r.to_path_buf(),
            exec: Script::default().fail("findmnt", ""),
            arch: simurvan_system::Arch::X86_64,
        };
        assert_eq!(boot_disk(&m), None);
    }

    /// ADR 0175: an ISO kept as a file on a Ventoy stick, after archiso's
    /// copytoram let the initramfs's loop device go (`umount -d`). The
    /// file is attached again, so the stick holding it is still the boot
    /// disk, refused as a target; with the loop gone it was no disk at all.
    #[test]
    fn the_ventoy_stick_stays_the_boot_disk_after_copytoram() {
        use crate::fake::Script;
        const ISO: &str = "/run/simurvan/host/ISO/simurvan.iso";
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path().to_path_buf();
        let put = |rel: &str, data: &str| {
            let p = r.join(rel);
            assert!(std::fs::create_dir_all(p.parent().expect("a parent")).is_ok());
            assert!(std::fs::write(p, data).is_ok());
        };
        put("dev/loop0", "");
        put(&ISO[1..], "");
        put("proc/cmdline", "archisosearchuuid=U quiet\n");
        sys_disk(&r, "sdb", &["sdb1"]);
        put(
            "run/simurvan/medium-device",
            "/dev/loop0\n7:0\nISO/simurvan.iso\n",
        );
        let root = r.clone();
        let m = Machine {
            root: r.clone(),
            exec: Script::default()
                .fail("findmnt -n -o SOURCE /run/archiso/bootmnt", "")
                .effect(&format!("losetup -r -f --show {ISO}"), move || {
                    for (rel, data) in [
                        ("dev/loop2", ""),
                        (
                            "sys/block/loop2/loop/backing_file",
                            "/run/simurvan/host/ISO/simurvan.iso\n",
                        ),
                        ("sys/block/loop2/ro", "1\n"),
                    ] {
                        let p = root.join(rel);
                        assert!(std::fs::create_dir_all(p.parent().expect("a parent")).is_ok());
                        assert!(std::fs::write(p, data).is_ok());
                    }
                })
                .ok(&format!("losetup -r -f --show {ISO}"), "/dev/loop2\n")
                .ok("blkid -p -o value -s UUID /dev/loop2", "U\n")
                .ok("losetup -n -O BACK-FILE /dev/loop2", &format!("{ISO}\n"))
                .ok(&format!("findmnt -n -o SOURCE -T {ISO}"), "/dev/sdb1\n"),
            arch: simurvan_system::Arch::X86_64,
        };
        assert_eq!(
            boot_disk(&m).as_deref(),
            Some("/dev/sdb"),
            "{:?}",
            m.exec.seen()
        );
    }

    /// A USB disk as discovery saw it: its by-id link and serial.
    fn stick() -> Disk {
        let json = r#"{"blockdevices":[{"path":"/dev/sdb","type":"disk","size":64023257088,"model":"Ultra","serial":"4C53","wwn":"0x5000000000000001","id-link":"usb-SanDisk_Ultra_4C53-0:0","tran":"usb","rm":true,"ro":false,"fstype":null,"label":null,"mountpoints":[null]}]}"#;
        parse(json, None).expect("lsblk").remove(0)
    }

    fn lsblk_now(
        path: &str,
        size: u64,
        model: &str,
        serial: &str,
        wwn: &str,
        link: &str,
    ) -> String {
        format!(
            r#"{{"blockdevices":[{{"path":"{path}","type":"disk","size":{size},"model":"{model}","serial":"{serial}","wwn":"{wwn}","id-link":"{link}"}}]}}"#
        )
    }

    /// The machine under `t`, `/dev/disk/by-id/<link>` leading to `to`.
    fn by_id(
        t: &std::path::Path,
        link: &str,
        to: Option<&str>,
        lsblk: Option<String>,
    ) -> Machine<crate::fake::Script> {
        let dir = t.join("dev/disk/by-id");
        assert!(std::fs::create_dir_all(&dir).is_ok());
        if let Some(to) = to {
            assert!(std::os::unix::fs::symlink(to, dir.join(link)).is_ok());
        }
        let exec = crate::fake::Script::default();
        let exec = match lsblk {
            Some(j) => exec.respond("lsblk -J -b -d -o", move |_| j.clone()),
            None => exec,
        };
        Machine {
            root: t.to_owned(),
            exec: exec.lenient(),
            arch: simurvan_system::Arch::X86_64,
        }
    }

    /// Audit IC-1: discovery keeps what tells the disk apart (WWN and its
    /// /dev/disk/by-id/ link), and the same disk read again passes.
    #[test]
    fn the_same_disk_under_its_by_id_link_and_path_is_still_there() {
        let d = stick();
        assert_eq!(d.wwn.as_deref(), Some("0x5000000000000001"));
        assert_eq!(d.id_link.as_deref(), Some("usb-SanDisk_Ultra_4C53-0:0"));
        let t = tempfile::tempdir().expect("temp dir");
        let m = by_id(
            t.path(),
            "usb-SanDisk_Ultra_4C53-0:0",
            Some("../../sdb"),
            Some(lsblk_now(
                "/dev/sdb",
                64_023_257_088,
                "Ultra",
                "4C53",
                "0x5000000000000001",
                "usb-SanDisk_Ultra_4C53-0:0",
            )),
        );
        assert_eq!(still_there(&m, &d), Ok(()));
        assert!(
            m.exec
                .seen()
                .iter()
                .any(|c| c == "lsblk -J -b -d -o PATH,TYPE,SIZE,MODEL,SERIAL,WWN,ID-LINK /dev/sdb")
        );
    }

    /// Audit IC-1: the confirmed stick re-enumerated as /dev/sdc while
    /// another disk took /dev/sdb: its by-id link says so before lsblk is
    /// asked, and the words name both.
    #[test]
    fn a_disk_whose_by_id_link_now_leads_elsewhere_is_not_there() {
        let d = stick();
        let t = tempfile::tempdir().expect("temp dir");
        let m = by_id(
            t.path(),
            "usb-SanDisk_Ultra_4C53-0:0",
            Some("../../sdc"),
            None,
        );
        let r = still_there(&m, &d);
        assert!(
            r.as_ref().is_err_and(
                |w| w.contains("is now /dev/sdc, not /dev/sdb") && w.contains("serial 4C53")
            ),
            "{r:?}"
        );
        assert!(m.exec.seen().is_empty(), "nothing else was asked");
        // Its link gone altogether: unplugged.
        let t = tempfile::tempdir().expect("temp dir");
        let m = by_id(t.path(), "usb-SanDisk_Ultra_4C53-0:0", None, None);
        let r = still_there(&m, &d);
        assert!(
            r.as_ref()
                .is_err_and(|w| w.contains("no longer on this machine")),
            "{r:?}"
        );
    }

    /// Audit IC-1: under the same path and even the same model and size,
    /// another serial, WWN or by-id link is another disk.
    #[test]
    fn another_serial_wwn_or_link_under_the_same_path_is_another_disk() {
        let d = stick();
        for (serial, wwn, link) in [
            ("4C54", "0x5000000000000001", "usb-SanDisk_Ultra_4C53-0:0"),
            ("4C53", "0x5000000000000002", "usb-SanDisk_Ultra_4C53-0:0"),
            ("4C53", "0x5000000000000001", "usb-SanDisk_Ultra_9999-0:0"),
        ] {
            let t = tempfile::tempdir().expect("temp dir");
            let m = by_id(
                t.path(),
                "usb-SanDisk_Ultra_4C53-0:0",
                Some("/dev/sdb"),
                Some(lsblk_now(
                    "/dev/sdb",
                    64_023_257_088,
                    "Ultra",
                    serial,
                    wwn,
                    link,
                )),
            );
            let r = still_there(&m, &d);
            assert!(
                r.as_ref()
                    .is_err_and(|w| w.starts_with("/dev/sdb is now another disk")),
                "{serial} {wwn} {link}: {r:?}"
            );
        }
    }

    #[test]
    fn a_by_id_link_is_followed_by_name() {
        assert_eq!(
            lexical(std::path::Path::new("/dev/disk/by-id/../../sdb")),
            std::path::PathBuf::from("/dev/sdb")
        );
        assert_eq!(
            lexical(std::path::Path::new("/dev/disk/by-id/./../../nvme0n1")),
            std::path::PathBuf::from("/dev/nvme0n1")
        );
    }

    #[test]
    fn sizes_read_like_people_write_them() {
        assert_eq!(human(512_110_190_592), "476.9 GiB");
        assert_eq!(human(104_857_600), "100 MiB");
        assert!(parse("not json", None).is_err());
    }

    #[test]
    fn a_flat_list_still_shows_partitions_and_their_mounts() {
        let flat = r#"{"blockdevices":[
          {"name":"vda","pkname":null,"path":"/dev/vda","type":"disk","size":32212254720,"model":null,"serial":null,"tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null]},
          {"name":"vda1","pkname":"vda","path":"/dev/vda1","type":"part","size":1073741824,"model":null,"serial":null,"tran":null,"rm":false,"ro":false,"fstype":"vfat","label":"SIMURVAN","mountpoints":[null]},
          {"name":"vda2","pkname":"vda","path":"/dev/vda2","type":"part","size":31136415744,"model":null,"serial":null,"tran":null,"rm":false,"ro":false,"fstype":"btrfs","label":"simurvan","mountpoints":["/mnt","/mnt/home"]}
        ]}"#;
        let d = parse(flat, None).unwrap_or_default();
        assert_eq!(d.len(), 1);
        assert_eq!(d[0].parts.len(), 2, "{d:?}");
        assert!(
            d[0].refused
                .as_deref()
                .is_some_and(|r| r.contains("/dev/vda2 is mounted at /mnt")),
            "{d:?}"
        );
    }

    /// Audit IC-7: in a flat list, a child whose parent comes later waits
    /// for it; a cap of 64 waits over *all* devices made the 65th wait a
    /// top-level device, dropped as no disk, and an LV mounted on the disk
    /// never refused it. Seventy volumes in a volume group on a LUKS
    /// container, listed after it: every one stays under the disk, and the
    /// mounted one refuses it.
    #[test]
    fn a_deep_stack_in_a_flat_list_keeps_every_volume_under_its_disk() {
        let dev = |name: &str, pk: &str, kind: &str, mp: &str| {
            let mp = if mp.is_empty() {
                "null".to_owned()
            } else {
                format!("\"{mp}\"")
            };
            format!(
                r#"{{"name":"{name}","pkname":"{pk}","path":"/dev/{name}","type":"{kind}","size":1073741824,"model":null,"serial":null,"tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[{mp}]}}"#
            )
        };
        // The disk, its partitions and the container, then the volumes:
        // each volume's parent is placed only after all of them are seen.
        let mut devs = vec![
            r#"{"name":"vda","pkname":null,"path":"/dev/vda","type":"disk","size":512110190592,"model":null,"serial":null,"tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null]}"#
                .to_owned(),
            dev("vda1", "vda", "part", ""),
            dev("vda2", "vda", "part", ""),
            dev("luks", "vda2", "crypt", ""),
        ];
        devs.extend((0..70).map(|i| {
            let mp = if i == 0 { "/home" } else { "" };
            dev(&format!("vg-lv{i}"), "luks", "lvm", mp)
        }));
        let json = format!(r#"{{"blockdevices":[{}]}}"#, devs.join(","));
        let d = parse(&json, None).unwrap_or_default();
        assert_eq!(d.len(), 1, "{d:?}");
        assert_eq!(d[0].parts.len(), 2, "{d:?}");
        assert_eq!(d[0].held.len(), 71, "the LUKS container and 70 volumes");
        assert!(
            d[0].refused
                .as_deref()
                .is_some_and(|r| r.contains("/dev/vg-lv0 is mounted at /home")),
            "{:?}",
            d[0].refused
        );
    }

    /// A dual-boot laptop: ESP, MSR, the other system's NTFS partition,
    /// recovery at the end, 40 GiB free after that partition was shrunk.
    pub(crate) const DUAL_BOOT_TABLE: &str = r#"{"partitiontable":{"label":"gpt","id":"X","device":"/dev/nvme0n1","unit":"sectors","firstlba":34,"lastlba":1000215182,"sectorsize":512,
      "partitions":[
        {"node":"/dev/nvme0n1p1","start":2048,"size":204800,"type":"C12A7328-F81F-11D2-BA4B-00A0C93EC93B","uuid":"0F6A1D7C-2B3E-4C5D-8E9F-0A1B2C3D4E5F","name":"EFI system partition"},
        {"node":"/dev/nvme0n1p2","start":206848,"size":32768,"type":"E3C9E316-0B5C-4DB8-817D-F92DF00215AE","name":"Microsoft reserved partition"},
        {"node":"/dev/nvme0n1p3","start":239616,"size":914284544,"type":"EBD0A0A2-B9E5-4433-87C0-68B6B72699C7","name":"Basic data partition"},
        {"node":"/dev/nvme0n1p4","start":998166528,"size":2048000,"type":"DE94BBA4-06D1-4D40-A16A-BFD50179D6AC","name":"Recovery"}
      ]}}"#;

    #[test]
    fn free_gaps_are_found_aligned_and_largest_first() {
        let t = parse_table(DUAL_BOOT_TABLE, "/dev/nvme0n1");
        assert!(t.is_ok(), "{t:?}");
        let Ok(t) = t else { return };
        assert_eq!(t.label, "gpt");
        assert_eq!(t.numbers, [1, 2, 3, 4]);
        assert_eq!(t.reclaim, [0u32; 0]);
        let g = t.gaps[0];
        // Between the NTFS partition (ends at 914524159) and recovery (998166528).
        assert_eq!(g.start, 914_524_160);
        assert_eq!(g.end, 998_166_527);
        assert_eq!(g.start % 2048, 0);
        assert_eq!((g.end + 1) % 2048, 0);
        assert_eq!(human(g.bytes()), "39.9 GiB");
        // The space after the recovery partition is under 1 MiB: no gap.
        assert!(
            t.gaps
                .iter()
                .all(|x| x.start < 998_166_528 || x.bytes() >= 1 << 20)
        );
    }

    /// [`DUAL_BOOT_TABLE`] with the NTFS partition moved up by 1 GiB and an unfinished
    /// Simurvan root (partition 5) in the space before it: a leftover in a
    /// small gap, apart from the large one between the NTFS partition and recovery
    /// (audit IC-2).
    pub(crate) const LEFTOVER_OUTSIDE_THE_GAP: &str = r#"{"partitiontable":{"label":"gpt","id":"X","device":"/dev/nvme0n1","unit":"sectors","firstlba":34,"lastlba":1000215182,"sectorsize":512,
      "partitions":[
        {"node":"/dev/nvme0n1p1","start":2048,"size":204800,"type":"C12A7328-F81F-11D2-BA4B-00A0C93EC93B","name":"EFI system partition"},
        {"node":"/dev/nvme0n1p2","start":206848,"size":32768,"type":"E3C9E316-0B5C-4DB8-817D-F92DF00215AE","name":"Microsoft reserved partition"},
        {"node":"/dev/nvme0n1p5","start":239616,"size":2097152,"type":"4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709","name":"Simurvan (unfinished)"},
        {"node":"/dev/nvme0n1p3","start":2336768,"size":912187392,"type":"EBD0A0A2-B9E5-4433-87C0-68B6B72699C7","name":"Basic data partition"},
        {"node":"/dev/nvme0n1p4","start":998166528,"size":2048000,"type":"DE94BBA4-06D1-4D40-A16A-BFD50179D6AC","name":"Recovery"}
      ]}}"#;

    /// [`DUAL_BOOT_TABLE`] with Simurvan's two partitions in its gap, named
    /// `esp` and `root`.
    pub(crate) fn dual_boot_with_simurvan(esp: &str, root: &str) -> String {
        DUAL_BOOT_TABLE.replace(
            r#"{"node":"/dev/nvme0n1p4""#,
            &format!(
                r#"{{"node":"/dev/nvme0n1p5","start":914524160,"size":2097152,"type":"C12A7328-F81F-11D2-BA4B-00A0C93EC93B","name":"{esp}"}},
        {{"node":"/dev/nvme0n1p6","start":916621312,"size":81545216,"type":"4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709","name":"{root}"}},
        {{"node":"/dev/nvme0n1p4""#
            ),
        )
    }

    #[test]
    fn an_unfinished_install_is_counted_as_free_again() {
        let json = dual_boot_with_simurvan(ESP_NAME_UNFINISHED, ROOT_NAME_UNFINISHED);
        let t = parse_table(&json, "/dev/nvme0n1");
        assert!(t.is_ok(), "{t:?}");
        let Ok(t) = t else { return };
        assert_eq!(t.reclaim, [5, 6]);
        assert_eq!(
            t.gaps.first().map(|g| (g.start, g.end)),
            Some((914_524_160, 998_166_527))
        );
    }

    #[test]
    fn a_finished_install_is_kept_like_any_other_partition() {
        // ADR 0054: before it, these two names were reclaimed, and "next
        // to what is there" deleted a working Simurvan and its /home.
        let json = dual_boot_with_simurvan(ESP_NAME, ROOT_NAME);
        let t = parse_table(&json, "/dev/nvme0n1");
        assert!(t.is_ok(), "{t:?}");
        let Ok(t) = t else { return };
        assert_eq!(t.reclaim, [0u32; 0]);
        assert_eq!(t.numbers, [1, 2, 3, 4, 5, 6]);
        assert!(
            t.gaps.iter().all(|g| g.bytes() < MIN_SIZE),
            "no room left for a second install: {:?}",
            t.gaps
        );
        let mut d = parse(JSON, Some("/dev/sda")).unwrap_or_default().remove(1);
        d.table = Some(t);
        assert!(d.free_space().is_err(), "{:?}", d.free_space());
    }

    #[test]
    fn only_both_exact_unfinished_names_are_reclaimed() {
        // One finished, one unfinished (a crash cannot make this, a person
        // renaming by hand can): only the unfinished one goes.
        let json = dual_boot_with_simurvan(ESP_NAME_UNFINISHED, ROOT_NAME);
        let t = parse_table(&json, "/dev/nvme0n1").unwrap_or_default();
        assert_eq!(t.reclaim, [5]);
        // A name that only starts like ours is someone else's.
        let json =
            dual_boot_with_simurvan("Simurvan EFI (unfinished) copy", "Simurvan (unfinished)x");
        let t = parse_table(&json, "/dev/nvme0n1").unwrap_or_default();
        assert_eq!(t.reclaim, [0u32; 0]);
        // On an MBR disk nothing has a GPT name, so nothing is reclaimed.
        let json = dual_boot_with_simurvan(ESP_NAME_UNFINISHED, ROOT_NAME_UNFINISHED)
            .replace(r#""label":"gpt""#, r#""label":"dos""#);
        let t = parse_table(&json, "/dev/nvme0n1").unwrap_or_default();
        assert_eq!(t.reclaim, [0u32; 0]);
    }

    #[test]
    fn free_space_says_why_a_disk_cannot_take_it() {
        let mut d = parse(JSON, Some("/dev/sda")).unwrap_or_default().remove(1);
        assert!(
            d.free_space()
                .is_err_and(|e| e.contains("could not be read"))
        );
        d.table = parse_table(DUAL_BOOT_TABLE, "/dev/nvme0n1").ok();
        assert!(d.free_space().is_ok_and(|g| g.bytes() > MIN_SIZE));
        let small = DUAL_BOOT_TABLE.replace("914284544", "960000000");
        d.table = parse_table(&small, "/dev/nvme0n1").ok();
        assert!(
            d.free_space()
                .is_err_and(|e| e.contains("largest free space")),
            "{:?}",
            d.free_space()
        );
        if let Some(t) = d.table.as_mut() {
            t.label = "dos".into();
        }
        assert!(d.free_space().is_err_and(|e| e.contains("MBR")));
        assert!(parse_table("{}", "/dev/x").is_err());
    }
}
