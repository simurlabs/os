//! Moving a machine installed with systemd-boot to Limine, and back
//! (ADR 0021, amendment of 2026-12-01).
//!
//! Machines installed before 2026-11-30 boot through systemd-boot and the
//! ADR 0010 fallback entry. [`to_limine`] sets Limine up next to it without
//! touching anything systemd-boot needs, and asks the firmware for one boot
//! through Limine (`BootNext`), the trial entry (`LoaderEntryOneShot`, with
//! `panic=10`): a kernel that does not come up resets, and the firmware
//! falls back to systemd-boot, still first in `BootOrder`. The boot check
//! ([`check`], run by simurvan-boot-check before Limine's own) then either
//! commits (Limine first in `BootOrder`, Limine as the removable copy) or
//! undoes the move (config set aside, firmware entry removed). [`back`]
//! goes back to systemd-boot from a committed move.
//!
//! [`crate::limine::configured`] (the config on the ESP) is what makes the
//! update path use Limine, so the config is written last, and updates are
//! refused while a move waits for its trial boot.

use crate::limine::{self, EfiVars, KernelFiles, Loader};
use crate::{Arch, Error, Exec, Machine, io_err};
use std::path::Path;

/// The move's record on the ESP: `state=trial|done|failed`, the boot that
/// wrote it, the firmware entry it made and the `BootOrder` before it.
pub const MARKER: &str = "simurvan/migration";
/// systemd-boot's removable copy on a machine of `arch`, kept beside the
/// removable path for the way back.
#[must_use]
pub fn removable_kept(arch: Arch) -> String {
    format!("{}.systemd-boot", limine::limine_removable(arch))
}
/// Where a config that lost its trial is set aside.
pub const CONFIG_FAILED: &str = "limine/limine.conf.failed";
/// Where the config goes on the way back.
pub const CONFIG_OFF: &str = "limine/limine.conf.off";
/// systemd-boot's own binary on a machine of `arch`
/// ([`Arch::systemd_boot`]), which the way back needs.
#[must_use]
pub fn systemd_boot(arch: Arch) -> String {
    format!("EFI/systemd/{}", arch.systemd_boot())
}
const FW_LABEL: &str = "Simurvan";

/// The move's record.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Marker {
    pub state: State,
    /// `boot_id` of the boot that wrote it.
    pub boot: String,
    /// The firmware entry made for Limine (`0003`).
    pub entry: String,
    /// `BootOrder` before the move (`0001,0000`).
    pub order: Vec<String>,
    /// Why a trial failed.
    pub reason: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum State {
    Trial,
    Done,
    Failed,
}

impl Marker {
    fn render(&self) -> String {
        let state = match self.state {
            State::Trial => "trial",
            State::Done => "done",
            State::Failed => "failed",
        };
        format!(
            "state={state}\nboot={}\nentry={}\norder={}\nreason={}\n",
            self.boot,
            self.entry,
            self.order.join(","),
            self.reason
        )
    }
    fn parse(text: &str) -> Option<Self> {
        let get = |k: &str| {
            text.lines()
                .find_map(|l| l.strip_prefix(k)?.strip_prefix('='))
                .map(str::trim)
        };
        let state = match get("state")? {
            "trial" => State::Trial,
            "done" => State::Done,
            "failed" => State::Failed,
            _ => return None,
        };
        Some(Self {
            state,
            boot: get("boot").unwrap_or_default().to_owned(),
            entry: get("entry")?.to_owned(),
            order: get("order")
                .unwrap_or_default()
                .split(',')
                .filter(|s| !s.is_empty())
                .map(str::to_owned)
                .collect(),
            reason: get("reason").unwrap_or_default().to_owned(),
        })
    }
}

/// The move's record, if there is one (`None` also for an unreadable one).
pub fn marker<E: Exec>(m: &Machine<E>) -> Option<Marker> {
    Marker::parse(&std::fs::read_to_string(m.path(limine::ESP).join(MARKER)).ok()?)
}

fn write_marker<E: Exec>(m: &Machine<E>, mk: &Marker) -> Result<(), Error> {
    let p = m.path(limine::ESP).join(MARKER);
    if let Some(d) = p.parent() {
        std::fs::create_dir_all(d).map_err(io_err(d))?;
    }
    crate::write_atomic(&p, mk.render().as_bytes())
}

/// Whether a move waits for its trial boot: updates must wait too.
pub fn pending<E: Exec>(m: &Machine<E>) -> bool {
    marker(m).is_some_and(|mk| mk.state == State::Trial)
}

fn this_boot<E: Exec>(m: &Machine<E>) -> String {
    std::fs::read_to_string(m.path("/proc/sys/kernel/random/boot_id"))
        .map(|s| s.trim().to_owned())
        .unwrap_or_default()
}

/// `BootOrder` as `efibootmgr` prints it.
fn boot_order(listing: &str) -> Vec<String> {
    listing
        .lines()
        .find_map(|l| l.strip_prefix("BootOrder:"))
        .map(|o| {
            o.split(',')
                .map(|n| n.trim().to_owned())
                .filter(|n| !n.is_empty())
                .collect()
        })
        .unwrap_or_default()
}

/// The numbers of the `Boot####` lines that `matches` accepts (the rest of
/// the line after `Boot####* `).
fn entries_where(listing: &str, matches: impl Fn(&str) -> bool) -> Vec<String> {
    listing
        .lines()
        .filter_map(|l| {
            let rest = l.strip_prefix("Boot")?;
            let (num, rest) = rest.split_at_checked(4)?;
            if !num.chars().all(|c| c.is_ascii_hexdigit()) {
                return None;
            }
            let rest = rest.strip_prefix('*').unwrap_or(rest);
            matches(rest.trim_start()).then(|| num.to_owned())
        })
        .collect()
}

fn simurvan_entries(listing: &str) -> Vec<String> {
    entries_where(listing, |r| {
        r.trim_end() == FW_LABEL || r.starts_with(&format!("{FW_LABEL}\t"))
    })
}

fn systemd_boot_entries(arch: Arch, listing: &str) -> Vec<String> {
    entries_where(listing, |r| {
        r.starts_with("Linux Boot Manager") || r.to_ascii_lowercase().contains(arch.systemd_boot())
    })
}

/// The disk and partition number of the mounted ESP (`/dev/vda`, `1`).
fn esp_disk<E: Exec>(m: &Machine<E>, source: &str) -> Result<(String, String), Error> {
    let name = source.rsplit('/').next().unwrap_or(source);
    let disk = m.exec.output("lsblk", &["-ndo", "PKNAME", source])?;
    let disk = disk.trim();
    let part = std::fs::read_to_string(m.path(&format!("/sys/class/block/{name}/partition")))
        .map(|s| s.trim().to_owned())
        .unwrap_or_default();
    if disk.is_empty() || part.is_empty() {
        return Err(Error::Layout(format!(
            "cannot tell the disk and partition number of the EFI partition {source}"
        )));
    }
    Ok((format!("/dev/{disk}"), part))
}

/// The kernel files and command line of the systemd-boot entry this boot
/// came through (or its default), in Limine's terms.
fn from_systemd_boot<E: Exec>(m: &Machine<E>) -> Result<(KernelFiles, String), Error> {
    let entries = m.path(limine::ESP).join("loader/entries");
    let selected = EfiVars::of(m)
        .get("LoaderEntrySelected")
        .unwrap_or_default();
    if selected.starts_with(crate::fallback::ENTRY_PREFIX) {
        return Err(Error::Invalid(format!(
            "this boot came through the update fallback entry {selected}; restart into the normal entry first"
        )));
    }
    let file = [selected.clone(), format!("{selected}.conf")]
        .into_iter()
        .filter(|n| !n.is_empty())
        .find(|n| {
            Path::new(n)
                .extension()
                .is_some_and(|x| x.eq_ignore_ascii_case("conf"))
                && entries.join(n).is_file()
        });
    let name = if let Some(f) = file {
        f
    } else {
        crate::fallback::normal_entry(m)
            .ok_or_else(|| {
                Error::Layout("no systemd-boot entry to move from in /boot/loader/entries".into())
            })?
            .file
    };
    let path = entries.join(&name);
    let text = std::fs::read_to_string(&path).map_err(io_err(&path))?;
    let mut linux = None;
    let mut initrds = Vec::new();
    let mut options = Vec::new();
    for line in text.lines() {
        let line = line.trim();
        let (k, v) = line.split_once(char::is_whitespace).unwrap_or((line, ""));
        let v = v.trim().trim_start_matches('/');
        match k {
            "linux" => linux = Some(v.to_owned()),
            "initrd" => initrds.push(v.to_owned()),
            "options" => options.push(v.to_owned()),
            _ => {}
        }
    }
    if linux.as_deref() != Some("vmlinuz-linux") {
        return Err(Error::Invalid(format!(
            "the systemd-boot entry starts {}, not /vmlinuz-linux; only Arch's linux kernel moves to Limine",
            linux.unwrap_or_else(|| "nothing".into())
        )));
    }
    let ucode = initrds.iter().find(|i| i.ends_with("-ucode.img")).cloned();
    let rest: Vec<&String> = initrds
        .iter()
        .filter(|i| !i.ends_with("-ucode.img"))
        .collect();
    if rest.len() != 1 || rest[0] != "initramfs-linux.img" {
        return Err(Error::Invalid(format!(
            "the systemd-boot entry loads {}; Limine's entries need exactly /initramfs-linux.img (and microcode)",
            initrds.join(", ")
        )));
    }
    let cmdline = options.join(" ");
    if cmdline.trim().is_empty() {
        return Err(Error::Invalid(
            "the systemd-boot entry has no options".into(),
        ));
    }
    let mut files = KernelFiles::arch_linux(ucode.as_deref());
    if !m
        .path(limine::ESP)
        .join("initramfs-linux-fallback.img")
        .is_file()
    {
        files.fallback_initramfs = None;
    }
    Ok((
        files,
        cmdline.split_whitespace().collect::<Vec<_>>().join(" "),
    ))
}

/// Copy `from` to `to` on the ESP (written beside, synced, renamed, read back).
fn copy_verified(from: &Path, to: &Path) -> Result<(), Error> {
    if to.exists() && crate::boot::same_file(from, to) {
        return Ok(());
    }
    if let Some(d) = to.parent() {
        std::fs::create_dir_all(d).map_err(io_err(d))?;
    }
    let tmp = crate::boot::stage(from, to)?;
    if let Err(e) = std::fs::rename(&tmp, to) {
        let _ = std::fs::remove_file(&tmp);
        return Err(io_err(to)(e));
    }
    crate::settle_rename(to).map_err(io_err(to))?;
    if !crate::boot::same_file(from, to) {
        return Err(Error::Invalid(format!(
            "{} reads back different from {}",
            to.display(),
            from.display()
        )));
    }
    Ok(())
}

/// What the snapshot pair around [`install_limine`] is called.
pub const LIMINE_PAIR: &str = "simurvan boot migrate: install limine";
/// snapper's config for the root subvolume: with it, the install has a
/// snapshot pair.
const SNAPPER_ROOT: &str = "/etc/snapper/configs/root";

/// Install the snapshot's limine, the version it pins, before
/// [`to_limine`] (which refuses any other version): its databases first (a
/// fresh install keeps none), from the repositories this machine already
/// uses. Those databases may be newer than what is installed (the snapshot
/// moved since the last `simurvan update`): installing limine against them
/// would be a partial upgrade, so it is refused then, as `simurvan update
/// --add` refuses it. It holds the update lock, so no update runs beside
/// it, and on a machine with snapper's `root` config pacman runs inside a
/// snapshot pair of its own ([`LIMINE_PAIR`]; ADR 0006, audit SY-6).
///
/// # Errors
///
/// Fails when an update is running, the databases cannot be synced, the
/// pre snapshot cannot be taken or pacman cannot install limine; refuses
/// (`Busy`) when an installed package has an upgrade.
pub fn install_limine<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let _lock = crate::update::lock(m)?;
    crate::update::sync_for(m, &["limine".to_owned()], false)?;
    let install = ["-S", "--needed", "--noconfirm", "limine"];
    if m.path(SNAPPER_ROOT).is_file() {
        return crate::update::pacman_in_pair(m, LIMINE_PAIR, &install);
    }
    let code = m.exec.live("pacman", &install)?;
    if code != 0 {
        return Err(Error::Failed {
            program: "pacman".into(),
            code: Some(code),
            stderr: "could not install limine".into(),
        });
    }
    Ok(())
}

/// What [`to_limine`] did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Moved {
    pub entry: String,
    pub cmdline: String,
}

/// Set Limine up next to systemd-boot and ask for one trial boot through it.
/// Nothing systemd-boot reads is changed: its files, its entries, its place
/// first in `BootOrder`. Can be run again after it failed half way.
///
/// It holds the update lock from before its checks to its end: an update
/// started after the check for one under way would choose between
/// systemd-boot's fallback and Limine's slots ([`limine::configured`])
/// while this writes Limine's config (audit SY-16).
///
/// # Errors
///
/// Refuses when this boot did not come through systemd-boot, Limine is set
/// up already, the pinned limine package is not installed, an update is
/// running or under way, or the ESP is short of room; fails on a write or a firmware
/// call, leaving the config unwritten (systemd-boot stays in charge).
#[allow(
    clippy::too_many_lines,
    reason = "the move's steps in the order that keeps systemd-boot in charge until the end"
)]
pub fn to_limine<E: Exec>(m: &Machine<E>) -> Result<Moved, Error> {
    let _lock = crate::update::lock(m)?;
    match limine::running_loader(m) {
        Loader::Other(s) if s.starts_with("systemd-boot") => {}
        Loader::Limine(_) => {
            return Err(Error::Invalid(
                "this machine already boots through Limine".into(),
            ));
        }
        Loader::NotUefi => return Err(Error::Invalid("not booted by UEFI firmware".into())),
        other => {
            return Err(Error::Invalid(format!(
                "this boot did not come through systemd-boot ({other:?}); nothing to move"
            )));
        }
    }
    if limine::configured(m) {
        return Err(Error::Invalid(format!(
            "Limine is set up already ({} exists)",
            limine::CONFIG
        )));
    }
    if crate::fallback::is_armed(m)
        || crate::journal::read(m)?.is_some_and(|j| !j.phase.is_finished())
    {
        return Err(Error::Busy(
            "an update is under way; let it finish first".into(),
        ));
    }
    let installed = limine::installed_limine_package(m);
    let pinned = limine::pinned_limine(m);
    match (&installed, &pinned) {
        (Some(i), Some(p)) if i == p => {}
        (_, None) => {
            return Err(Error::Invalid(
                "the snapshot package names no Limine version; update first (sudo simurvan update)"
                    .into(),
            ));
        }
        (i, Some(p)) => {
            return Err(Error::Invalid(format!(
                "limine {p} is needed, {} is installed",
                i.as_deref().unwrap_or("none")
            )));
        }
    }
    let esp = m.path(limine::ESP);
    let systemd_boot = systemd_boot(m.arch);
    if !esp.join(&systemd_boot).is_file() {
        return Err(Error::Layout(format!(
            "/boot/{systemd_boot} is missing: the way back to systemd-boot would not work"
        )));
    }
    let (files, cmdline) = from_systemd_boot(m)?;
    let shipped = m.path(&limine::limine_shipped(m.arch));
    let mut need =
        std::fs::metadata(&shipped).map_err(io_err(&shipped))?.len() + limine::ARM_HEADROOM;
    for slot in [limine::SLOT_A, limine::SLOT_B] {
        need += limine::slot_need(&esp, slot, &esp, &files)?;
    }
    let state = limine::esp_check(m, need)?;
    let (disk, part) = esp_disk(m, &state.source)?;

    // 1. Limine's files: slots, wallpaper, binary. systemd-boot reads none.
    for slot in [limine::SLOT_A, limine::SLOT_B] {
        limine::fill_slot(&esp, slot, &esp, &files)?;
    }
    let look = limine::place_wallpaper(m)?;
    crate::fail_point("migrate:binary")?;
    copy_verified(&shipped, &esp.join(limine::limine_primary(m.arch)))?;
    let removable = esp.join(limine::limine_removable(m.arch));
    let kept = esp.join(removable_kept(m.arch));
    if removable.is_file() && !kept.exists() {
        copy_verified(&removable, &kept)?;
    }

    // 2. The firmware entry, not first: systemd-boot keeps its place.
    let before = m.exec.output("efibootmgr", &[])?;
    let mut order: Vec<String> = boot_order(&before);
    let entry = if let Some(e) = simurvan_entries(&before).into_iter().next() {
        e
    } else {
        crate::fail_point("migrate:firmware")?;
        let after = m.exec.output(
            "efibootmgr",
            &[
                "--create",
                "--disk",
                &disk,
                "--part",
                &part,
                "--loader",
                &limine::limine_loader_path(m.arch),
                "--label",
                FW_LABEL,
                "--unicode",
            ],
        )?;
        simurvan_entries(&after)
            .into_iter()
            .next()
            .ok_or_else(|| Error::Invalid("efibootmgr made no Simurvan entry".into()))?
    };
    order.retain(|n| n != &entry);
    m.exec
        .output("efibootmgr", &["--bootorder", &order.join(",")])?;

    // 3. The record, then the config: from here updates take the Limine
    //    path, and wait until the trial boot answered.
    write_marker(
        m,
        &Marker {
            state: State::Trial,
            boot: this_boot(m),
            entry: entry.clone(),
            order,
            reason: String::new(),
        },
    )?;
    let mut config = limine::standard(&files, &cmdline);
    if look {
        config = config.with_look();
    }
    crate::fail_point("migrate:config")?;
    limine::write_config(m, &config)?;

    // 4. One boot through Limine, its trial entry (panic=10: a kernel that
    //    does not come up resets, and the firmware starts systemd-boot).
    let trial = limine::read_config(m)?.id(limine::Own::Trial);
    EfiVars::of(m).set(&m.exec, "LoaderEntryOneShot", trial)?;
    m.exec.output("efibootmgr", &["--bootnext", &entry])?;
    Ok(Moved { entry, cmdline })
}

/// What [`check`] found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Check {
    /// No move waits for its trial (or the trial is the next boot).
    Nothing,
    /// The trial boot came through Limine: Limine is first from now on.
    Committed,
    /// It did not: systemd-boot stays, Limine's config is set aside.
    Undone { booted: String },
}

/// After a boot: answer a move that waited for its trial boot.
///
/// # Errors
///
/// Fails on a write or firmware call; the record stays `trial` and the next
/// boot check tries again.
pub fn check<E: Exec>(m: &Machine<E>) -> Result<Check, Error> {
    let Some(mut mk) = marker(m) else {
        return Ok(Check::Nothing);
    };
    if mk.state != State::Trial || (!mk.boot.is_empty() && mk.boot == this_boot(m)) {
        return Ok(Check::Nothing);
    }
    let esp = m.path(limine::ESP);
    if let Loader::Limine(_) = limine::running_loader(m) {
        // Limine first; the trial's one-shot is spent.
        let listing = m.exec.output("efibootmgr", &[])?;
        let mut order = vec![mk.entry.clone()];
        order.extend(boot_order(&listing).into_iter().filter(|n| n != &mk.entry));
        m.exec
            .output("efibootmgr", &["--bootorder", &order.join(",")])?;
        EfiVars::of(m).remove(&m.exec, "LoaderEntryOneShot")?;
        crate::fail_point("migrate:removable")?;
        copy_verified(
            &esp.join(limine::limine_primary(m.arch)),
            &esp.join(limine::limine_removable(m.arch)),
        )?;
        mk.state = State::Done;
        write_marker(m, &mk)?;
        return Ok(Check::Committed);
    }
    // The trial did not come up (or the firmware never started Limine):
    // systemd-boot stays in charge, as if nothing had been done.
    let booted = format!("{:?}", limine::running_loader(m));
    set_config_aside(m, CONFIG_FAILED)?;
    EfiVars::of(m).remove(&m.exec, "LoaderEntryOneShot")?;
    let listing = m.exec.output("efibootmgr", &[])?;
    let _ = m.exec.output("efibootmgr", &["--delete-bootnext"]);
    if simurvan_entries(&listing).contains(&mk.entry) {
        m.exec
            .output("efibootmgr", &["--bootnum", &mk.entry, "--delete-bootnum"])?;
    }
    mk.state = State::Failed;
    mk.reason = format!("the trial boot did not come through Limine (this boot: {booted})");
    write_marker(m, &mk)?;
    Ok(Check::Undone { booted })
}

fn set_config_aside<E: Exec>(m: &Machine<E>, to: &str) -> Result<(), Error> {
    let esp = m.path(limine::ESP);
    let from = esp.join(limine::CONFIG);
    if from.exists() {
        let to = esp.join(to);
        std::fs::rename(&from, &to).map_err(io_err(&from))?;
        crate::settle_rename(&to).map_err(io_err(&to))?;
    }
    Ok(())
}

/// Back to systemd-boot after a committed move: its removable copy and its
/// place first in `BootOrder` come back, Limine's firmware entry goes,
/// Limine's config is set aside (so updates use systemd-boot's fallback
/// again) and its slots, its boot markers and the removable path's
/// known-good config are removed. systemd-boot's entries were never
/// changed; the kernel files they name are the ones updates keep current.
/// Under the update lock, as [`to_limine`] (audit SY-16).
///
/// # Errors
///
/// Refuses when no move is on record, systemd-boot's files are gone, or an
/// update is running or under way.
pub fn back<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let _lock = crate::update::lock(m)?;
    let esp = m.path(limine::ESP);
    let Some(mk) = marker(m) else {
        return Err(Error::Invalid(
            "no move to Limine is on record (this machine was installed with Limine)".into(),
        ));
    };
    if mk.state == State::Failed && !limine::configured(m) {
        return Err(Error::Invalid(
            "the move to Limine was undone already; systemd-boot is in charge".into(),
        ));
    }
    let systemd_boot = systemd_boot(m.arch);
    if !esp.join(&systemd_boot).is_file() || crate::fallback::normal_entry(m).is_none() {
        return Err(Error::Layout(format!(
            "systemd-boot is not complete on /boot ({systemd_boot} and an entry in loader/entries are needed)"
        )));
    }
    if limine::is_armed(m) || crate::journal::read(m)?.is_some_and(|j| !j.phase.is_finished()) {
        return Err(Error::Busy(
            "an update is under way; let it finish first".into(),
        ));
    }
    limine::esp_check(m, 0)?;
    // 1. Firmware: systemd-boot first, Limine's entry gone.
    let listing = m.exec.output("efibootmgr", &[])?;
    let sd = systemd_boot_entries(m.arch, &listing);
    let mut order: Vec<String> = sd.clone();
    order.extend(
        boot_order(&listing)
            .into_iter()
            .filter(|n| !sd.contains(n) && n != &mk.entry),
    );
    m.exec
        .output("efibootmgr", &["--bootorder", &order.join(",")])?;
    for e in simurvan_entries(&listing) {
        m.exec
            .output("efibootmgr", &["--bootnum", &e, "--delete-bootnum"])?;
    }
    // 2. The removable copy: systemd-boot's again.
    let kept = esp.join(removable_kept(m.arch));
    let removable = esp.join(limine::limine_removable(m.arch));
    if kept.is_file() {
        copy_verified(&kept, &removable)?;
    } else {
        copy_verified(&esp.join(&systemd_boot), &removable)?;
    }
    // 3. Limine's config aside: updates use systemd-boot's fallback again.
    EfiVars::of(m).remove(&m.exec, "LoaderEntryOneShot")?;
    EfiVars::of(m).remove(&m.exec, "LoaderEntryDefault")?;
    set_config_aside(m, CONFIG_OFF)?;
    // 4. What only Limine used. Its boot markers and the removable path's
    // known-good config (ADR 0059) go too: systemd-boot reads none of them,
    // and a later move to Limine must not trust them (a config naming a
    // slot refilled since, a trial nobody armed). The removable copy is
    // systemd-boot's again (step 2), so nothing reads that config now.
    for d in [limine::SLOT_A, limine::SLOT_B, "EFI/simurvan"] {
        let p = esp.join(d);
        if p.exists() {
            std::fs::remove_dir_all(&p).map_err(io_err(&p))?;
        }
    }
    for f in [
        limine::KNOWN_GOOD_CONFIG,
        limine::KNOWN_GOOD_PENDING,
        limine::TRIAL,
        limine::TRIAL_FAILED,
        limine::LIMINE_PENDING,
    ] {
        let p = esp.join(f);
        if p.exists() {
            std::fs::remove_file(&p).map_err(io_err(&p))?;
        }
    }
    crate::boot::sync_dir(&esp.join("EFI/BOOT"))?;
    let p = esp.join(MARKER);
    std::fs::remove_file(&p).map_err(io_err(&p))?;
    crate::boot::sync_dir(&esp.join("simurvan"))?;
    Ok(())
}

#[cfg(test)]
#[allow(
    clippy::many_single_char_names,
    reason = "t, m, s, e, c: the test's root, machine, script, ESP, config"
)]
#[allow(
    clippy::expect_used,
    reason = "a test fails loudly when its temp dir or fixture cannot be made"
)]
mod tests {
    use super::*;
    use crate::fake::Script;
    use std::path::PathBuf;

    #[test]
    fn limine_is_not_installed_over_databases_newer_than_the_installed_set() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = mm(
            t.path(),
            Script::default()
                .code("pacman -Sy", 0)
                .out("pacman -Qqu", "glibc\nmesa\n"),
        );
        write(t.path(), "etc/snapper/configs/root", "");
        let r = install_limine(&m);
        let seen = m.exec.seen();
        assert!(
            !seen.iter().any(|c| c.starts_with("pacman -S ")),
            "a partial upgrade ran: {seen:?}"
        );
        assert!(
            !seen
                .iter()
                .any(|c| c.contains("pacman -S ") || c.starts_with("snapper")),
            "a partial upgrade or its snapshot ran: {seen:?}"
        );
        assert!(
            matches!(&r, Err(Error::Busy(s)) if s.contains("glibc mesa") && s.contains("simurvan update")),
            "{r:?}"
        );
    }

    #[test]
    fn limine_is_installed_when_nothing_installed_is_behind() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = mm(
            t.path(),
            Script::default()
                .code("pacman -Sy", 0)
                .code("pacman -Qqu", 1)
                .code("pacman -S --needed --noconfirm limine", 0),
        );
        assert!(install_limine(&m).is_ok(), "{:?}", m.exec.seen());
        assert!(m.exec.done());
    }

    #[test]
    fn limine_is_installed_inside_a_snapshot_pair_under_the_update_lock() {
        // audit SY-6 (ADR 0006): the install changes the system, so it
        // comes after a snapshot, and no update runs beside it.
        let t = tempfile::tempdir().expect("temp dir");
        let pair = |kind: &str| {
            format!(
                "snapper --no-dbus -c root create --type {kind} --print-number --userdata important=yes --description {LIMINE_PAIR}"
            )
        };
        let post = pair("post --pre-number 8");
        let m = mm(
            t.path(),
            Script::default()
                .code("pacman -Sy", 0)
                .code("pacman -Qqu", 1)
                .out(&pair("pre"), "8\n")
                .code(
                    "env SNAP_PAC_SKIP=y pacman -S --needed --noconfirm limine",
                    0,
                )
                .out(&post, "9\n"),
        );
        write(
            t.path(),
            "etc/snapper/configs/root",
            "NUMBER_LIMIT=\"10\"\n",
        );
        {
            let held = crate::update::lock(&m);
            assert!(held.is_ok());
            assert!(matches!(install_limine(&m), Err(Error::Busy(_))));
            assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        }
        assert!(install_limine(&m).is_ok(), "{:?}", m.exec.seen());
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    const LISTING_SD: &str = "BootCurrent: 0001\nTimeout: 0 seconds\nBootOrder: 0001,0000,0002\nBoot0000* UiApp\tFvVol(7cb8bdc9)/FvFile(462caa21)\nBoot0001* Linux Boot Manager\tHD(1,GPT,abc,0x800,0x200000)/\\EFI\\systemd\\systemd-bootx64.efi\nBoot0002* UEFI Misc Device\tPciRoot(0x0)\n";
    const LISTING_BOTH: &str = "BootCurrent: 0001\nBootOrder: 0003,0001,0000,0002\nBoot0000* UiApp\nBoot0001* Linux Boot Manager\tHD(1)/\\EFI\\systemd\\systemd-bootx64.efi\nBoot0002* UEFI Misc Device\nBoot0003* Simurvan\tHD(1)/\\EFI\\simurvan\\BOOTX64.EFI\n";
    const ORDER_SD_FIRST: &str = "BootCurrent: 0003\nBootOrder: 0001,0000,0002\nBoot0000* UiApp\nBoot0001* Linux Boot Manager\tHD(1)/\\EFI\\systemd\\systemd-bootx64.efi\nBoot0002* UEFI Misc Device\nBoot0003* Simurvan\tHD(1)/\\EFI\\simurvan\\BOOTX64.EFI\n";

    fn var(t: &Path, name: &str, v: &str) {
        let d = t.join("sys/firmware/efi/efivars");
        assert!(std::fs::create_dir_all(&d).is_ok());
        let mut b = vec![7, 0, 0, 0];
        b.extend(v.encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
        assert!(std::fs::write(d.join(format!("{name}-{}", limine::LOADER_GUID)), b).is_ok());
    }
    fn write(t: &Path, rel: &str, body: &str) {
        let p = t.join(rel);
        if let Some(d) = p.parent() {
            assert!(std::fs::create_dir_all(d).is_ok());
        }
        assert!(std::fs::write(p, body).is_ok());
    }
    /// A machine installed with systemd-boot, booted through it, with the
    /// pinned limine package installed.
    fn sd_machine(t: &Path) {
        for (n, b) in [
            ("vmlinuz-linux", "K1"),
            ("initramfs-linux.img", "I1"),
            ("initramfs-linux-fallback.img", "F1"),
            ("intel-ucode.img", "U1"),
        ] {
            write(t, &format!("boot/{n}"), b);
        }
        write(t, "boot/EFI/systemd/systemd-bootx64.efi", "SDBOOT");
        write(t, "boot/EFI/BOOT/BOOTX64.EFI", "SDBOOT");
        write(
            t,
            "boot/loader/loader.conf",
            "default simurvan.conf\ntimeout 0\n",
        );
        write(
            t,
            "boot/loader/entries/simurvan.conf",
            "title Simurvan\nlinux /vmlinuz-linux\ninitrd /intel-ucode.img\ninitrd /initramfs-linux.img\noptions root=UUID=r rw rootflags=subvol=@\noptions quiet splash\n",
        );
        write(t, "usr/share/limine/BOOTX64.EFI", "LIMINE");
        write(t, "usr/share/simurvan/boot/limine.png", "PNG");
        write(
            t,
            "var/lib/pacman/local/limine-12.11.1-1/desc",
            "%NAME%\nlimine\n\n%VERSION%\n12.11.1-1\n",
        );
        write(t, "usr/lib/simurvan-snapshot/pins", "limine 12.11.1-1\n");
        write(t, "proc/sys/kernel/random/boot_id", "boot-1\n");
        write(t, "sys/class/block/vda1/partition", "1\n");
        var(t, "LoaderInfo", "systemd-boot 258.2-1-arch");
        var(t, "LoaderEntrySelected", "simurvan.conf");
    }
    fn mm(t: &Path, s: Script) -> Machine<Script> {
        Machine {
            root: t.to_owned(),
            exec: s,
            arch: crate::Arch::X86_64,
        }
    }
    const FINDMNT: &str = "findmnt -n -o SOURCE,FSTYPE,OPTIONS --mountpoint /boot";
    fn boot(t: &Path, id: &str) {
        write(t, "proc/sys/kernel/random/boot_id", id);
    }
    fn esp(t: &Path) -> PathBuf {
        t.join("boot")
    }

    #[test]
    fn the_move_sets_limine_up_beside_systemd_boot_and_asks_for_one_trial_boot() {
        let t = tempfile::tempdir().expect("temp dir");
        sd_machine(t.path());
        // LoaderEntryOneShot does not exist yet: no chattr.
        let s = Script::default()
            .out(FINDMNT, "/dev/vda1 vfat rw,relatime\n")
            .out("df -B1 --output=avail /boot", "Avail\n900000000\n")
            .out("lsblk -ndo PKNAME /dev/vda1", "vda\n")
            .out("efibootmgr", LISTING_SD)
            .out(
                "efibootmgr --create --disk /dev/vda --part 1 --loader \\EFI\\simurvan\\BOOTX64.EFI --label Simurvan --unicode",
                LISTING_BOTH,
            )
            .out("efibootmgr --bootorder 0001,0000,0002", "")
            .out("efibootmgr --bootnext 0003", "");
        let m = mm(t.path(), s);
        let r = to_limine(&m);
        assert!(r.is_ok(), "{r:?}");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        let e = esp(t.path());
        // systemd-boot untouched.
        assert_eq!(
            std::fs::read_to_string(e.join("EFI/BOOT/BOOTX64.EFI"))
                .ok()
                .as_deref(),
            Some("SDBOOT")
        );
        assert_eq!(
            std::fs::read_to_string(e.join(removable_kept(Arch::X86_64)))
                .ok()
                .as_deref(),
            Some("SDBOOT")
        );
        assert!(e.join("loader/entries/simurvan.conf").is_file());
        // Limine beside it.
        assert_eq!(
            std::fs::read_to_string(e.join(limine::limine_primary(crate::Arch::X86_64)))
                .ok()
                .as_deref(),
            Some("LIMINE")
        );
        assert!(
            limine::slot_ok(&e, limine::SLOT_A).is_ok()
                && limine::slot_ok(&e, limine::SLOT_B).is_ok()
        );
        let c = limine::read_config(&m);
        assert!(c.is_ok(), "{c:?}");
        let Ok(c) = c else { return };
        let cur = c.entry(limine::Own::Current);
        assert_eq!(
            cur.map(|e| e.cmdline.as_str()),
            Some("root=UUID=r rw rootflags=subvol=@ quiet splash")
        );
        assert_eq!(
            cur.map(|e| e.modules.clone()),
            Some(vec![
                "intel-ucode.img".to_owned(),
                "initramfs-linux.img".to_owned()
            ])
        );
        assert!(c.look);
        assert_eq!(
            EfiVars::of(&m).get("LoaderEntryOneShot").as_deref(),
            Some(limine::Own::Trial.menu_id())
        );
        let mk = marker(&m);
        assert_eq!(mk.as_ref().map(|k| k.state), Some(State::Trial));
        assert_eq!(
            mk.as_ref().map(|k| k.order.join(",")),
            Some("0001,0000,0002".into())
        );
        assert!(pending(&m));
    }

    #[test]
    fn the_move_is_refused_where_it_does_not_belong() {
        let t = tempfile::tempdir().expect("temp dir");
        sd_machine(t.path());
        // Through Limine already.
        var(t.path(), "LoaderInfo", "Limine 12.11.1");
        assert!(to_limine(&mm(t.path(), Script::default())).is_err());
        var(t.path(), "LoaderInfo", "systemd-boot 258.2-1-arch");
        // Not the pinned limine.
        write(
            t.path(),
            "usr/lib/simurvan-snapshot/pins",
            "limine 12.11.3-1\n",
        );
        let r = to_limine(&mm(t.path(), Script::default()));
        assert!(
            matches!(&r, Err(Error::Invalid(s)) if s.contains("12.11.3-1")),
            "{r:?}"
        );
        write(
            t.path(),
            "usr/lib/simurvan-snapshot/pins",
            "limine 12.11.1-1\n",
        );
        // Through the update fallback entry.
        var(
            t.path(),
            "LoaderEntrySelected",
            "simurvan-fallback-0123.conf",
        );
        assert!(to_limine(&mm(t.path(), Script::default())).is_err());
        var(t.path(), "LoaderEntrySelected", "simurvan.conf");
        // No systemd-boot binary: no way back.
        let _ = std::fs::remove_file(esp(t.path()).join(systemd_boot(Arch::X86_64)));
        assert!(matches!(
            to_limine(&mm(t.path(), Script::default())),
            Err(Error::Layout(_))
        ));
        write(t.path(), "boot/EFI/systemd/systemd-bootx64.efi", "SDBOOT");
        // A full ESP: nothing written.
        let s = Script::default()
            .out(FINDMNT, "/dev/vda1 vfat rw\n")
            .out("df -B1 --output=avail /boot", "Avail\n1000\n");
        let m = mm(t.path(), s);
        assert!(matches!(to_limine(&m), Err(Error::NoSpace(_))));
        assert!(!esp(t.path()).join("simurvan").exists());
        assert!(!limine::configured(&m));
    }

    #[test]
    fn a_move_cut_off_before_the_config_leaves_systemd_boot_in_charge_and_can_run_again() {
        let t = tempfile::tempdir().expect("temp dir");
        sd_machine(t.path());
        for point in ["migrate:binary", "migrate:firmware", "migrate:config"] {
            crate::failpoint::disarm_all();
            crate::failpoint::arm(point);
            let listing = if point == "migrate:config" {
                LISTING_BOTH
            } else {
                LISTING_SD
            };
            let mut s = Script::default()
                .out(FINDMNT, "/dev/vda1 vfat rw\n")
                .out("df -B1 --output=avail /boot", "Avail\n900000000\n")
                .out("lsblk -ndo PKNAME /dev/vda1", "vda\n");
            if point != "migrate:binary" {
                s = s.out("efibootmgr", listing);
            }
            if point == "migrate:config" {
                s = s.out("efibootmgr --bootorder 0001,0000,0002", "");
            }
            let m = mm(t.path(), s);
            assert!(to_limine(&m).is_err(), "{point}");
            assert!(m.exec.done(), "{point}: {:?}", m.exec.seen());
            assert!(
                !limine::configured(&m),
                "{point}: the config must not be written"
            );
            assert_eq!(
                std::fs::read_to_string(esp(t.path()).join("EFI/BOOT/BOOTX64.EFI"))
                    .ok()
                    .as_deref(),
                Some("SDBOOT"),
                "{point}"
            );
            assert!(
                EfiVars::of(&m).get("LoaderEntryOneShot").is_none(),
                "{point}"
            );
        }
        crate::failpoint::disarm_all();
        // Again, whole: the firmware entry made last time is reused.
        let s = Script::default()
            .out(FINDMNT, "/dev/vda1 vfat rw\n")
            .out("df -B1 --output=avail /boot", "Avail\n900000000\n")
            .out("lsblk -ndo PKNAME /dev/vda1", "vda\n")
            .out("efibootmgr", ORDER_SD_FIRST)
            .out("efibootmgr --bootorder 0001,0000,0002", "")
            .out("efibootmgr --bootnext 0003", "");
        let m = mm(t.path(), s);
        let r = to_limine(&m);
        assert!(r.is_ok(), "{r:?}");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(limine::configured(&m));
    }

    fn moved(t: &Path) {
        sd_machine(t);
        let s = Script::default()
            .out(FINDMNT, "/dev/vda1 vfat rw\n")
            .out("df -B1 --output=avail /boot", "Avail\n900000000\n")
            .out("lsblk -ndo PKNAME /dev/vda1", "vda\n")
            .out("efibootmgr", LISTING_SD)
            .any_out("efibootmgr --create ", LISTING_BOTH)
            .out("efibootmgr --bootorder 0001,0000,0002", "")
            .out("efibootmgr --bootnext 0003", "");
        assert!(to_limine(&mm(t, s)).is_ok());
    }

    #[test]
    fn the_move_and_the_way_back_wait_for_an_update() {
        // audit SY-16: both check for an update under way and then act; an
        // update started in between would decide between systemd-boot's
        // and Limine's path while the move rewrites the boot loader. Under
        // the update lock nothing starts in between.
        let t = tempfile::tempdir().expect("temp dir");
        sd_machine(t.path());
        let m = mm(t.path(), Script::default());
        {
            let held = crate::update::lock(&m);
            assert!(held.is_ok(), "{held:?}");
            let got = to_limine(&m);
            assert!(matches!(&got, Err(Error::Busy(_))), "{got:?}");
            assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
            assert!(!limine::configured(&m) && marker(&m).is_none());
        }
        moved(t.path());
        boot(t.path(), "boot-2");
        var(t.path(), "LoaderInfo", "Limine 12.11.1");
        let s = Script::default()
            .out("efibootmgr", ORDER_SD_FIRST)
            .out("efibootmgr --bootorder 0003,0001,0000,0002", "")
            .any_out("chattr -i ", "");
        assert_eq!(check(&mm(t.path(), s)).ok(), Some(Check::Committed));
        let m = mm(t.path(), Script::default());
        let held = crate::update::lock(&m);
        assert!(held.is_ok(), "{held:?}");
        let got = back(&m);
        assert!(matches!(&got, Err(Error::Busy(_))), "{got:?}");
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        assert!(limine::configured(&m) && marker(&m).is_some());
    }

    #[test]
    fn the_boot_that_wrote_the_move_does_not_judge_it() {
        let t = tempfile::tempdir().expect("temp dir");
        moved(t.path());
        let m = mm(t.path(), Script::default());
        assert_eq!(check(&m).ok(), Some(Check::Nothing));
        assert!(pending(&m));
    }

    #[test]
    fn a_trial_boot_through_limine_commits_the_move() {
        let t = tempfile::tempdir().expect("temp dir");
        moved(t.path());
        boot(t.path(), "boot-2");
        var(t.path(), "LoaderInfo", "Limine 12.11.1");
        var(
            t.path(),
            "LoaderEntrySelected",
            limine::Own::Trial.menu_id(),
        );
        let s = Script::default()
            .out("efibootmgr", ORDER_SD_FIRST)
            .out("efibootmgr --bootorder 0003,0001,0000,0002", "")
            .any_out("chattr -i ", "");
        let m = mm(t.path(), s);
        assert_eq!(check(&m).ok(), Some(Check::Committed));
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        let e = esp(t.path());
        assert_eq!(
            std::fs::read_to_string(e.join("EFI/BOOT/BOOTX64.EFI"))
                .ok()
                .as_deref(),
            Some("LIMINE")
        );
        assert_eq!(marker(&m).map(|k| k.state), Some(State::Done));
        assert!(!pending(&m));
        assert!(limine::configured(&m));
        // Answered once.
        boot(t.path(), "boot-3");
        assert_eq!(
            check(&mm(t.path(), Script::default())).ok(),
            Some(Check::Nothing)
        );
    }

    #[test]
    fn a_trial_that_came_back_through_systemd_boot_undoes_the_move() {
        let t = tempfile::tempdir().expect("temp dir");
        moved(t.path());
        boot(t.path(), "boot-2");
        // LoaderInfo still systemd-boot: the kernel panicked and reset.
        let s = Script::default()
            .any_out("chattr -i ", "")
            .out("efibootmgr", ORDER_SD_FIRST)
            .out("efibootmgr --delete-bootnext", "")
            .out("efibootmgr --bootnum 0003 --delete-bootnum", "");
        let m = mm(t.path(), s);
        let r = check(&m);
        assert!(matches!(r, Ok(Check::Undone { .. })), "{r:?}");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        let e = esp(t.path());
        assert!(!limine::configured(&m));
        assert!(e.join(CONFIG_FAILED).is_file());
        assert_eq!(
            std::fs::read_to_string(e.join("EFI/BOOT/BOOTX64.EFI"))
                .ok()
                .as_deref(),
            Some("SDBOOT")
        );
        assert!(EfiVars::of(&m).get("LoaderEntryOneShot").is_none());
        assert_eq!(marker(&m).map(|k| k.state), Some(State::Failed));
        assert!(!pending(&m));
        // Nothing to go back from.
        assert!(back(&mm(t.path(), Script::default())).is_err());
    }

    #[test]
    fn the_way_back_restores_systemd_boot_and_takes_limine_away() {
        let t = tempfile::tempdir().expect("temp dir");
        moved(t.path());
        boot(t.path(), "boot-2");
        var(t.path(), "LoaderInfo", "Limine 12.11.1");
        let s = Script::default()
            .out("efibootmgr", ORDER_SD_FIRST)
            .out("efibootmgr --bootorder 0003,0001,0000,0002", "")
            .any_out("chattr -i ", "");
        assert_eq!(check(&mm(t.path(), s)).ok(), Some(Check::Committed));
        let s = Script::default()
            .out(FINDMNT, "/dev/vda1 vfat rw\n")
            .out("df -B1 --output=avail /boot", "Avail\n900000000\n")
            .out("efibootmgr", LISTING_BOTH)
            .out("efibootmgr --bootorder 0001,0000,0002", "")
            .out("efibootmgr --bootnum 0003 --delete-bootnum", "");
        let m = mm(t.path(), s);
        let r = back(&m);
        assert!(r.is_ok(), "{r:?}");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        let e = esp(t.path());
        assert_eq!(
            std::fs::read_to_string(e.join("EFI/BOOT/BOOTX64.EFI"))
                .ok()
                .as_deref(),
            Some("SDBOOT")
        );
        assert!(!limine::configured(&m));
        assert!(e.join(CONFIG_OFF).is_file());
        assert!(!e.join(limine::SLOT_A).exists() && !e.join("EFI/simurvan").exists());
        assert!(marker(&m).is_none());
        assert!(e.join("loader/entries/simurvan.conf").is_file());
        // Once.
        assert!(back(&mm(t.path(), Script::default())).is_err());
    }

    #[test]
    fn the_way_back_leaves_none_of_limines_boot_markers_behind() {
        // After blessed trials under Limine the removable path holds the
        // known-good config (ADR 0059), and a trial or a new Limine may
        // wait. Left behind, a later move to Limine would trust them: the
        // removable Limine would read a config naming a slot refilled since,
        // and the boot check would judge a trial nobody armed.
        let t = tempfile::tempdir().expect("temp dir");
        moved(t.path());
        boot(t.path(), "boot-2");
        var(t.path(), "LoaderInfo", "Limine 12.11.1");
        let s = Script::default()
            .out("efibootmgr", ORDER_SD_FIRST)
            .out("efibootmgr --bootorder 0003,0001,0000,0002", "")
            .any_out("chattr -i ", "");
        assert_eq!(check(&mm(t.path(), s)).ok(), Some(Check::Committed));
        let left = [
            limine::KNOWN_GOOD_CONFIG,
            limine::KNOWN_GOOD_PENDING,
            limine::TRIAL,
            limine::TRIAL_FAILED,
            limine::LIMINE_PENDING,
        ];
        for f in left {
            write(t.path(), &format!("boot/{f}"), "simurvan-previous-a\n");
        }
        let s = Script::default()
            .out(FINDMNT, "/dev/vda1 vfat rw\n")
            .out("df -B1 --output=avail /boot", "Avail\n900000000\n")
            .out("efibootmgr", LISTING_BOTH)
            .out("efibootmgr --bootorder 0001,0000,0002", "")
            .out("efibootmgr --bootnum 0003 --delete-bootnum", "");
        let m = mm(t.path(), s);
        let r = back(&m);
        assert!(r.is_ok(), "{r:?}");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        let e = esp(t.path());
        let still: Vec<&str> = left.into_iter().filter(|f| e.join(f).exists()).collect();
        assert!(still.is_empty(), "left behind by the way back: {still:?}");
        // systemd-boot's own removable copy stays.
        assert_eq!(
            std::fs::read_to_string(e.join(limine::limine_removable(crate::Arch::X86_64)))
                .ok()
                .as_deref(),
            Some("SDBOOT")
        );
    }

    #[test]
    fn efibootmgr_listings_are_read_by_number_and_label() {
        assert_eq!(boot_order(LISTING_BOTH), ["0003", "0001", "0000", "0002"]);
        assert_eq!(simurvan_entries(LISTING_BOTH), ["0003"]);
        assert_eq!(systemd_boot_entries(Arch::X86_64, LISTING_SD), ["0001"]);
        assert_eq!(
            simurvan_entries("Boot0004* Simurvan Old\n"),
            Vec::<String>::new()
        );
        assert_eq!(simurvan_entries("Boot000A  Simurvan\n"), ["000A"]);
    }

    #[test]
    fn the_marker_reads_back_as_written() {
        let mk = Marker {
            state: State::Failed,
            boot: "b".into(),
            entry: "0003".into(),
            order: vec!["0001".into(), "0000".into()],
            reason: "why".into(),
        };
        assert_eq!(Marker::parse(&mk.render()), Some(mk));
        assert_eq!(Marker::parse("state=odd\nentry=1\n"), None);
    }
}
