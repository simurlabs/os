//! `simurvan rollback N`: make snapshot N the root again, from the next boot.
//!
//! The procedure is the Arch wiki's "Restoring / to its previous snapshot"
//! for the suggested snapper layout, done from the running system (as the
//! `snapper-rollback` tool does) instead of from a live USB, in an order
//! that a power cut or a kill at any point leaves bootable (ADR 0094):
//!
//! 1. mount the btrfs top level (`subvolid=5`) at [`TOP`], and write the
//!    rollback's [`JOURNAL`] into `@snapshots`, which every root mounts at
//!    `/.snapshots` and no rollback replaces;
//! 2. make the update fallback (a Limine slot or the systemd-boot fallback
//!    entry, ADR 0010/0021) the boot default: from here until step 5 the
//!    machine starts that kernel, never the files in `/boot` being
//!    replaced;
//! 3. `btrfs subvolume snapshot @snapshots/N/snapshot @.rollback-<id>` (a
//!    writable copy), and prepare it: no `subvolid=` in its fstab, no
//!    update journal the snapshot carried (that update is not the new
//!    root's), [`MARK`] naming this rollback, and a kept copy of the
//!    fallback kernel's modules when the copy has none, so that kernel
//!    finds its modules whichever root it starts;
//! 4. swap `@` and the copy in one atomic step (`renameat2`
//!    `RENAME_EXCHANGE`), then name the old root `@.broken-<id>`. This is
//!    the commit point: cut off before it, the next boot takes the
//!    rollback back; after it, the next boot finishes it ([`recover`]);
//! 5. put the kernel files of snapshot N into `/boot`, then make the normal
//!    entry the default again (take the fallback off), so the next boot
//!    starts N's own kernel;
//! 6. make the Limine entries' command lines follow N's own records (the
//!    display fallback, the hardware plan's arguments): the EFI partition
//!    is in no snapshot.
//!
//! The running system keeps using the old root (now named `@.broken-…`)
//! until the reboot. Any step that fails puts back what the earlier steps
//! changed.

use crate::{Error, Exec, Machine, boot, layout, update};
use std::path::Path;

/// Where the btrfs top level is mounted during a rollback.
pub const TOP: &str = "/run/simurvan/btrfs-top";
/// The rollback journal, in `@snapshots`: every root sees it at the same
/// place, and replacing `@` leaves it. snapper reads only numbered entries
/// there (`SDir::number_entries`), so it ignores this file.
pub const JOURNAL: &str = "/.snapshots/.simurvan-rollback";
/// In the copy a rollback makes of its snapshot: that rollback's id. It
/// tells which root is which after a cut-off (see [`recover`]), and goes
/// once the rollback is done.
pub const MARK: &str = "/var/lib/simurvan/rollback-of";
/// Present from a finished rollback until the reboot (`/run` is a tmpfs,
/// so the reboot is what removes it). Until then the old root still runs,
/// and anything it writes to `/boot` (a kernel pacman installs, an
/// initramfs `mkinitcpio` or DKMS builds) is what the restored root boots,
/// without modules for it (audit SY-9). The pacman hook
/// `00-simurvan-rollback-pending.hook`, `simurvan update` and `simurvan
/// rollback` refuse while it is there. It holds the words they print.
pub const REBOOT_PENDING: &str = "/run/simurvan/rollback-pending";
const VERSION: &str = "1";

/// A finished rollback.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Done {
    pub number: u32,
    /// The previous root, kept under this name at the top level.
    pub kept_as: String,
}

/// What [`recover`] did with a rollback that was cut off.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Resumed {
    /// It had swapped the roots: it was finished, and snapshot `number` is
    /// the root (the one before is `kept_as`).
    Finished { number: u32, kept_as: String },
    /// It stopped before the swap: it was taken back; the system is as it
    /// was.
    Cancelled { number: u32 },
}

/// One rollback's record.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Journal {
    /// The UTC time it started (`utc_stamp`): names its subvolumes.
    id: String,
    number: u32,
}

impl Journal {
    /// The copy of the snapshot until the swap; the old root right after.
    fn copy(&self) -> String {
        format!("{}.rollback-{}", layout::ROOT_SUBVOL, self.id)
    }
    /// The old root once the rollback is in place.
    fn kept(&self) -> String {
        format!("{}.broken-{}", layout::ROOT_SUBVOL, self.id)
    }
    fn render(&self) -> String {
        format!(
            "version={VERSION}\nid={}\nnumber={}\n",
            self.id, self.number
        )
    }
    fn parse(text: &str) -> Result<Self, Error> {
        let get = |key: &str| {
            text.lines()
                .find_map(|l| l.strip_prefix(key).and_then(|r| r.strip_prefix('=')))
        };
        let bad = || {
            Error::Invalid(format!(
                "the rollback journal {JOURNAL} cannot be read; check `simurvan rollback --list` and the subvolumes, then remove it"
            ))
        };
        if get("version") != Some(VERSION) {
            return Err(bad());
        }
        let id = get("id")
            .filter(|i| !i.is_empty() && i.bytes().all(|b| b.is_ascii_alphanumeric()))
            .ok_or_else(bad)?
            .to_owned();
        let number = get("number").and_then(|n| n.parse().ok()).ok_or_else(bad)?;
        Ok(Self { id, number })
    }
}

fn read_journal<E: Exec>(m: &Machine<E>) -> Result<Option<Journal>, Error> {
    let p = m.path(JOURNAL);
    match std::fs::read_to_string(&p) {
        Ok(text) => Journal::parse(&text).map(Some),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(crate::io_err(&p)(e)),
    }
}

fn write_journal<E: Exec>(m: &Machine<E>, j: &Journal) -> Result<(), Error> {
    crate::fail_point("rollback:journal")?;
    crate::write_atomic(&m.path(JOURNAL), j.render().as_bytes())
}

fn remove_journal<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let p = m.path(JOURNAL);
    crate::fail_point("rollback:journal-done")?;
    match std::fs::remove_file(&p) {
        Ok(()) => {}
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(e) => return Err(crate::io_err(&p)(e)),
    }
    p.parent().map_or(Ok(()), boot::sync_dir)
}

/// Whether a rollback was cut off and is not finished yet: updates and
/// rollbacks wait for [`recover`].
pub fn pending<E: Exec>(m: &Machine<E>) -> bool {
    m.path(JOURNAL).exists()
}

/// What a finished rollback to `number` left for the reboot to do, if the
/// machine has not restarted since: the words to refuse with.
pub fn reboot_pending<E: Exec>(m: &Machine<E>) -> Option<String> {
    std::fs::read_to_string(m.path(REBOOT_PENDING))
        .ok()
        .map(|s| s.trim().to_owned())
}

/// Refuses with [`reboot_pending`]'s words while a finished rollback waits
/// for the restart (ADR 0100): nothing in Simurvan writes `/boot` or the
/// boot menu from the root that is going away. Every command that writes
/// them calls it (audit SY-9, audit RX-SY-11).
///
/// # Errors
///
/// [`Error::Busy`] while [`REBOOT_PENDING`] is there.
pub fn refuse_if_reboot_pending<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    reboot_pending(m).map_or(Ok(()), |why| Err(Error::Busy(why)))
}

/// Leave [`REBOOT_PENDING`] for the rollback to `number` that just swapped
/// the roots.
fn mark_reboot_pending<E: Exec>(m: &Machine<E>, number: u32) -> Result<(), Error> {
    crate::write_atomic(
        &m.path(REBOOT_PENDING),
        format!(
            "simurvan: the rollback to snapshot {number} is done, but this computer still runs the system it replaced; restart it now. Until then pacman and updates are refused: a kernel installed now would land in the /boot the restored system boots, without its modules\n"
        )
        .as_bytes(),
    )
}

/// What a rollback writes into pacman's lock while it holds it.
const PACMAN_LOCK_OWNER: &str = "simurvan rollback\n";

/// pacman's own database lock ([`update::PACMAN_LOCK`]), held by a
/// rollback, and its recovery, from before its first check to its end.
/// libalpm takes it with `O_CREAT|O_EXCL` for every transaction
/// (lib/libalpm/handle.c, `_alpm_handle_lock`), so a pacman started
/// meanwhile refuses ("unable to lock database") instead of writing a
/// kernel into the `/boot` the rollback is replacing; one already running
/// holds it, and the rollback refuses. The file stays open while held, as
/// libalpm keeps it, so the update's check for a live pacman
/// ([`update::pacman_lock_held`]) sees a holder. It names its holder
/// ([`PACMAN_LOCK_OWNER`]); a rollback cut off leaves it, and the recovery
/// that finishes the rollback removes it first ([`PacmanLock::forget_stale`]).
/// Taking it again after the restart is not needed: from then on
/// [`REBOOT_PENDING`] and its pacman hook keep pacman off.
struct PacmanLock {
    path: std::path::PathBuf,
    _open: std::fs::File,
}

impl PacmanLock {
    /// Take it; nothing to take on a root without pacman's database.
    ///
    /// # Errors
    ///
    /// [`Error::Busy`] when pacman holds it (or crashed and left it);
    /// an I/O error when it cannot be written.
    fn take<E: Exec>(m: &Machine<E>) -> Result<Option<Self>, Error> {
        use std::io::Write as _;
        let path = m.path(update::PACMAN_LOCK);
        let Some(dir) = path.parent().filter(|d| d.is_dir()) else {
            return Ok(None);
        };
        let mut f = match std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&path)
        {
            Ok(f) => f,
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
                return Err(Error::Busy(format!(
                    "pacman is running, or crashed and left {} behind; try again when it is done (remove the file only if no pacman is running)",
                    update::PACMAN_LOCK
                )));
            }
            Err(e) => return Err(crate::io_err(&path)(e)),
        };
        let written = f
            .write_all(PACMAN_LOCK_OWNER.as_bytes())
            .and_then(|()| f.sync_all())
            .map_err(crate::io_err(&path))
            .and_then(|()| boot::sync_dir(dir));
        if let Err(e) = written {
            let _ = std::fs::remove_file(&path);
            return Err(e);
        }
        Ok(Some(Self { path, _open: f }))
    }

    /// Remove the lock a rollback cut off left: only one that names a
    /// rollback, never pacman's. Run under the update lock, which every
    /// rollback holds for its whole run, so none holds this one.
    ///
    /// # Errors
    ///
    /// Fails when it cannot be removed.
    fn forget_stale<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
        let path = m.path(update::PACMAN_LOCK);
        if std::fs::read_to_string(&path).is_ok_and(|t| t == PACMAN_LOCK_OWNER) {
            std::fs::remove_file(&path).map_err(crate::io_err(&path))?;
            path.parent().map_or(Ok(()), boot::sync_dir)?;
        }
        Ok(())
    }
}

impl Drop for PacmanLock {
    fn drop(&mut self) {
        if std::fs::read_to_string(&self.path).is_ok_and(|t| t == PACMAN_LOCK_OWNER) {
            let _ = std::fs::remove_file(&self.path);
            if let Some(d) = self.path.parent() {
                let _ = boot::sync_dir(d);
            }
        }
    }
}

/// Whether the subvolume at `dir` is the copy rollback `id` made.
fn marked(dir: &Path, id: &str) -> bool {
    std::fs::read_to_string(dir.join(MARK.trim_start_matches('/'))).is_ok_and(|s| s.trim() == id)
}

/// Whether rollback `j` got past its commit point: `@` is its copy, or the
/// old root already has its kept name.
fn committed(top: &Path, j: &Journal) -> bool {
    committed_id(top, &j.id)
}

/// [`committed`] for the rollback with this id, as the data carry of ADR
/// 0260 reads it (its own record names the rollback by id).
pub(crate) fn committed_id(top: &Path, id: &str) -> bool {
    let kept = top.join(format!("{}.broken-{id}", layout::ROOT_SUBVOL));
    marked(&top.join(layout::ROOT_SUBVOL), id) || (kept.is_dir() && !marked(&kept, id))
}

/// [`marked`], for the data carry.
pub(crate) fn marked_id(dir: &Path, id: &str) -> bool {
    marked(dir, id)
}

/// Swap two subvolumes in one step: `renameat2(RENAME_EXCHANGE)`, which
/// btrfs allows for subvolumes (fs/btrfs/inode.c, `btrfs_rename_exchange`),
/// through coreutils' `mv --exchange`. Either both names changed or none.
fn exchange<E: Exec>(m: &Machine<E>, a: &str, b: &str) -> Result<(), Error> {
    m.exec
        .output("mv", &["--exchange", "--no-target-directory", a, b])
        .map(|_| ())
}

/// The release of the kernel the armed fallback starts, so the restored
/// root can be given its modules: from the image as the architecture tells
/// it ([`crate::modules::kernel_release`]), else the running kernel's (the
/// fallback is a copy of what booted). `None` when nothing is armed (no
/// boot entries to protect, as a VM started with `-kernel`).
fn window_kernel<E: Exec>(m: &Machine<E>) -> Option<String> {
    let image = crate::fallback::armed_kernel(m)?;
    crate::modules::kernel_release(m, &image).or_else(|| {
        std::fs::read_to_string(m.path("/proc/sys/kernel/osrelease"))
            .ok()
            .map(|r| r.trim().to_owned())
            .filter(|r| !r.is_empty())
    })
}

/// Roll back to snapshot `number`. `unix_now` names the kept root.
///
/// # Errors
///
/// Fails, with everything put back, when the user is not root, an update
/// or pacman is running, an earlier rollback is not finished, the layout
/// is wrong, the snapshot does not exist, or a step fails. When a step of
/// the way back fails too, the error says so: where `@` and the old root
/// are, and how to finish by hand.
pub fn run<E: Exec>(m: &Machine<E>, number: u32, unix_now: u64) -> Result<Done, Error> {
    if number == 0 {
        return Err(Error::Invalid(
            "snapshot 0 is the running system; pick a number from `simurvan rollback --list`"
                .into(),
        ));
    }
    if !m.is_root() {
        return Err(Error::NotRoot);
    }
    let _lock = update::lock(m)?;
    refuse_if_reboot_pending(m)?;
    // pacman's own lock, for the whole rollback: a pacman started now
    // could put a kernel into /boot after the rollback put snapshot N's
    // there (audit SY-9 covers only the time after it).
    let _pacman = PacmanLock::take(m)?;
    if let Some(j) = read_journal(m)? {
        return Err(Error::Busy(format!(
            "a rollback to snapshot {} was cut off before it finished; `sudo simurvan update --recover` finishes it (the next boot does too)",
            j.number
        )));
    }
    let lay = layout::check(m)?;
    let snap = m.path(&format!("/.snapshots/{number}/snapshot"));
    if !snap.is_dir() {
        return Err(Error::Invalid(format!(
            "there is no snapshot {number} (see `simurvan rollback --list`)"
        )));
    }
    if !boot::has_kernel(&boot::source_in(&snap)) {
        return Err(Error::Invalid(format!(
            "snapshot {number} has no copy of its kernel ({}); it was taken before simurvan kept one, so booting it could fail. Pick a newer snapshot",
            boot::BACKUP_DIR
        )));
    }

    let top_dir = m.path(TOP);
    std::fs::create_dir_all(&top_dir).map_err(crate::io_err(&top_dir))?;
    m.exec.output(
        "mount",
        &["-t", "btrfs", "-o", "subvolid=5", &lay.device, TOP],
    )?;
    let result = swap_root(m, number, unix_now, &lay.device);
    // Unmount even on failure; a failure here does not undo a good rollback.
    let _ = m.exec.output("sync", &[]);
    let _ = m.exec.output("umount", &[TOP]);
    result
}

/// Finish, or take back, a rollback that was cut off (a power cut, a
/// crash, `kill -9`), as its journal and the subvolumes say: past the swap
/// it is finished (N's kernel into `/boot`, the fallback off, the entries'
/// command lines), before it the copy is deleted and the root's own kernel
/// and boot default are put back. Every step can run again, so a recovery
/// that is cut off is finished by the next. `None` when no rollback is
/// unfinished. Run by `simurvan update --recover` (the boot service).
///
/// # Errors
///
/// Fails when the journal cannot be read, the layout is wrong, or a step
/// fails; the journal then stays, and the next run tries again.
pub fn recover<E: Exec>(m: &Machine<E>) -> Result<Option<Resumed>, Error> {
    let Some(j) = read_journal(m)? else {
        return Ok(None);
    };
    // The lock the cut-off rollback held is left behind; this run holds it
    // again while it finishes the rollback, or takes it back.
    // A lock file no process holds (a pacman killed in a snapshot's time,
    // carried by the copy this root came from) keeps pacman off as well;
    // it is no reason to leave the rollback unfinished.
    PacmanLock::forget_stale(m)?;
    let _pacman = match PacmanLock::take(m) {
        Err(Error::Busy(_)) if !update::pacman_lock_held(m) => None,
        taken => taken?,
    };
    let lay = layout::check_to_finish(m)?;
    let top_dir = m.path(TOP);
    std::fs::create_dir_all(&top_dir).map_err(crate::io_err(&top_dir))?;
    m.exec.output(
        "mount",
        &["-t", "btrfs", "-o", "subvolid=5", &lay.device, TOP],
    )?;
    let result = resume(m, &j);
    let _ = m.exec.output("sync", &[]);
    let _ = m.exec.output("umount", &[TOP]);
    result.map(Some)
}

fn resume<E: Exec>(m: &Machine<E>, j: &Journal) -> Result<Resumed, Error> {
    let top = m.path(TOP);
    if committed(&top, j) {
        forward(m, j, &top, &top.join(j.kept()))?;
        remove_journal(m)?;
        return Ok(Resumed::Finished {
            number: j.number,
            kept_as: j.kept(),
        });
    }
    // Before the swap `@` is the old root and the machine booted it (or
    // never stopped running it). Only the copy goes: under its own name, or
    // under the kept name after a way back that swapped it there.
    for name in [j.copy(), j.kept()] {
        let p = top.join(&name);
        if p.exists() && (name == j.copy() || marked(&p, &j.id)) {
            crate::fail_point("rollback:delete-copy")?;
            m.exec
                .output("btrfs", &["subvolume", "delete", &format!("{TOP}/{name}")])?;
        }
    }
    boot::restore_from(m, &boot::source_in(&m.root))?;
    // A way back cut off after the boot steps filled the slots with the
    // copy's kernel: the root's own again, before the fallback goes.
    crate::limine::slots_back(m, &boot::source_in(&m.root), &snapshot_kernel(m, j.number))?;
    crate::fallback::disarm(m)?;
    crate::appdata::forget(m, &j.id);
    remove_journal(m)?;
    Ok(Resumed::Cancelled { number: j.number })
}

/// Snapshot `number`'s copy of its kernel files, as every root sees it
/// (`/.snapshots`): the kernel a rollback to it puts into `/boot` and the
/// slots.
fn snapshot_kernel<E: Exec>(m: &Machine<E>, number: u32) -> std::path::PathBuf {
    boot::source_in(&m.path(&format!("/.snapshots/{number}/snapshot")))
}

/// After the swap: the old root gets its kept name, N's kernel goes into
/// `/boot` (the fallback is still the default, so a cut-off here boots
/// that), the normal entry becomes the default, the entries follow N's
/// records, and the copy's mark goes. Each step finds its work done when it
/// runs again.
/// `previous` is where the old root is seen: the running root while the
/// rollback runs, its kept name when it is finished later.
fn forward<E: Exec>(m: &Machine<E>, j: &Journal, top: &Path, previous: &Path) -> Result<(), Error> {
    let root = top.join(layout::ROOT_SUBVOL);
    let (copy, kept) = (top.join(j.copy()), top.join(j.kept()));
    if copy.exists() && !kept.exists() {
        crate::fail_point("rollback:name-kept")?;
        std::fs::rename(&copy, &kept).map_err(crate::io_err(&copy))?;
    }
    crate::fail_point("rollback:kernel")?;
    boot::restore_from(m, &boot::source_in(&root))?;
    crate::fail_point("rollback:default")?;
    crate::fallback::after_rollback(m)?;
    // Last: a step that fails after it would leave the entries on the
    // restored root's facts while the old root is put back.
    crate::fail_point("rollback:entries")?;
    crate::state::after_rollback_from(m, previous, &root)?;
    let mark = root.join(MARK.trim_start_matches('/'));
    if mark.exists() {
        crate::fail_point("rollback:unmark")?;
        std::fs::remove_file(&mark).map_err(crate::io_err(&mark))?;
        mark.parent().map_or(Ok(()), boot::sync_dir)?;
    }
    Ok(())
}

/// The copy of snapshot N at `copy` (`dst` for btrfs), made ready to be
/// the root: see the module's step 3.
fn prepare<E: Exec>(
    m: &Machine<E>,
    j: &Journal,
    (src, dst): (&str, &str),
    copy: &Path,
) -> Result<(), Error> {
    crate::fail_point("rollback:snapshot")?;
    m.exec
        .output("btrfs", &["subvolume", "snapshot", src, dst])?;
    let fstab = copy.join("etc/fstab");
    if let Ok(text) = std::fs::read_to_string(&fstab) {
        let clean = layout::strip_subvolid(&text);
        if clean != text {
            crate::write_atomic(&fstab, clean.as_bytes())?;
        }
    }
    let journal = copy.join(crate::journal::PATH.trim_start_matches('/'));
    if journal.exists() {
        std::fs::remove_file(&journal).map_err(crate::io_err(&journal))?;
    }
    if let Some(version) = window_kernel(m) {
        crate::modules::keep_in(m, &version, copy)?;
    }
    crate::fail_point("rollback:mark")?;
    crate::write_atomic(&copy.join(MARK.trim_start_matches('/')), j.id.as_bytes())
}

fn swap_root<E: Exec>(
    m: &Machine<E>,
    number: u32,
    unix_now: u64,
    device: &str,
) -> Result<Done, Error> {
    let top = m.path(TOP);
    let root = top.join(layout::ROOT_SUBVOL);
    let source_rel = format!("{}/{number}/snapshot", layout::SNAPSHOTS_SUBVOL);
    if !root.is_dir() || !top.join(&source_rel).is_dir() {
        return Err(Error::Layout(format!(
            "the btrfs top level has no {} or {source_rel}",
            layout::ROOT_SUBVOL
        )));
    }
    let j = Journal {
        id: crate::utc_stamp(unix_now),
        number,
    };
    let kept_as = j.kept();
    for name in [j.copy(), j.kept()] {
        if top.join(&name).exists() {
            return Err(Error::Busy(format!(
                "{name} already exists; wait a second and retry"
            )));
        }
    }
    // What the boot steps change, as it is now: a failure puts it back with
    // the old root, or the old root would boot with the restored root's
    // boot state (a failed kernel as the default again).
    let before = BootState::read(m);
    write_journal(m, &j)?;
    // The app and service data of the root being replaced moves to the
    // restored one as the machine shuts down (ADR 0260): recorded before
    // the swap, so a cut-off after it still finds the record.
    if let Err(e) = crate::appdata::begin(m, &j.id, number) {
        let _ = remove_journal(m);
        return Err(e);
    }

    let src = format!("{TOP}/{source_rel}");
    let at = format!("{TOP}/{}", layout::ROOT_SUBVOL);
    let copy = format!("{TOP}/{}", j.copy());
    // Before the swap, the old root is `@` whatever happens; a failure
    // deletes the copy and puts the boot state back.
    let prepared = (|| {
        crate::fail_point("rollback:arm")
            .and_then(|()| crate::fallback::arm(m))
            .map_err(|e| {
                Error::Invalid(format!(
                    "the boot fallback could not be set up, and without it a rollback cut off half way could leave nothing to boot, so nothing was changed: {e}"
                ))
            })?;
        let armed = BootState::read(m);
        prepare(m, &j, (&src, &copy), &top.join(j.copy()))?;
        // The copy's files reach the disk before the swap that makes them
        // the root.
        m.exec.output("sync", &[])?;
        crate::fail_point("rollback:swap")?;
        exchange(m, &copy, &at)?;
        Ok(armed)
    })();
    let armed = match prepared {
        Ok(armed) => armed,
        Err(e) => return Err(cancel(m, &j, &top, &before, device, e)),
    };
    let finished = (|| {
        // The swap reaches the disk before `/boot` follows it.
        m.exec.output("sync", &[])?;
        forward(m, &j, &top, &m.root)
    })();
    if let Err(e) = finished {
        return Err(take_back(m, &j, &top, (&armed, &before), device, e));
    }
    // From here until the reboot the old root runs on top of the restored
    // one's /boot. Written before the journal goes, so a run cut off here
    // still has its recovery, which runs only after a reboot.
    if let Err(e) = mark_reboot_pending(m, number) {
        crate::warn(&format!(
            "simurvan: could not record that a restart is due ({e}); restart now, and do not run pacman until then"
        ));
    }
    // Done; a journal left by a failure here only makes the next recovery
    // find the work done and close it.
    let _ = remove_journal(m);
    Ok(Done { number, kept_as })
}

/// A failure before the swap: delete the copy, put the boot state back,
/// close the journal. `@` was never touched.
fn cancel<E: Exec>(
    m: &Machine<E>,
    j: &Journal,
    top: &Path,
    before: &BootState,
    device: &str,
    failure: Error,
) -> Error {
    let copy = j.copy();
    let deleted = if top.join(&copy).exists() {
        m.exec
            .output("btrfs", &["subvolume", "delete", &format!("{TOP}/{copy}")])
            .map(|_| ())
    } else {
        Ok(())
    };
    let state = before.put_back(m);
    match (deleted, state) {
        (Ok(()), Ok(())) => {
            crate::appdata::forget(m, &j.id);
            let _ = remove_journal(m);
            failure
        }
        (deleted, state) => {
            let mut left = Vec::new();
            if let Err(e) = deleted {
                left.push(format!(
                    "the unfinished copy of snapshot {} is left as {copy} (deleting it failed: {e}); `@` is still your system",
                    j.number
                ));
            }
            if let Err(what) = state {
                left.push(format!("its boot state could not be put back ({what})"));
            }
            Error::NotPutBack(format!(
                "the rollback failed ({failure}) and could not put everything back: {}. The next boot finishes the clean-up; by hand: `sudo simurvan update --recover`, or as root `mount -o subvolid=5 {device} /mnt`, `btrfs subvolume delete /mnt/{copy}`, `rm {JOURNAL}`, `umount /mnt`, then run `simurvan doctor`",
                left.join("; ")
            ))
        }
    }
}

/// A failure after the swap: the fallback (the old root's kernel) is the
/// default again, the roots are swapped back, the old root's kernel goes
/// into `/boot` and its boot state is put back; then the copy is deleted.
/// The journal stays until all of it is done, so a cut-off here is taken
/// back at the next boot.
fn take_back<E: Exec>(
    m: &Machine<E>,
    j: &Journal,
    top: &Path,
    (armed, before): (&BootState, &BootState),
    device: &str,
    failure: Error,
) -> Error {
    let at = layout::ROOT_SUBVOL;
    let number = j.number;
    let (name, failed_back) = match roots_back(m, j, top, armed) {
        Ok(name) => (name, None),
        Err((name, e)) => (name, Some(e)),
    };
    if let Some(back) = failed_back {
        return not_back(
            &failure,
            Left::OldRootKept(format!(
                "{at} is still the copy of snapshot {number} ({back}) and the old root is kept as {name}; /boot may hold either one's kernel (a restart now finishes the rollback to snapshot {number} instead)"
            )),
            device,
            &name,
        );
    }
    let kernel = boot::restore_from(m, &boot::source_in(&m.root));
    let state = before.put_back(m);
    // The copy, now under `name`: it is the rollback's (marked), never the
    // old root.
    let path = top.join(&name);
    if marked(&path, &j.id)
        && m.exec
            .output("btrfs", &["subvolume", "delete", &format!("{TOP}/{name}")])
            .is_ok()
        && kernel.is_ok()
        && state.is_ok()
    {
        crate::appdata::forget(m, &j.id);
        let _ = remove_journal(m);
    }
    match (kernel, state) {
        (Ok(_), Ok(())) => failure,
        (Ok(_), Err(what)) => not_back(
            &failure,
            Left::RootBack {
                state: format!(
                    "the old root is {at} again with its kernel, but its boot state could not be put back ({what})"
                ),
                steps: "Put back by hand what is named there, then run `simurvan doctor`: its boot check must not name a default entry, trial or fallback that is off".to_owned(),
            },
            device,
            &name,
        ),
        (Err(e), state) => {
            let also = state
                .err()
                .map(|what| format!("; its boot state could not be put back either ({what})"))
                .unwrap_or_default();
            not_back(
                &failure,
                Left::RootBack {
                    state: format!(
                        "the old root is {at} again, but /boot did not get its kernel back ({e}){also}"
                    ),
                    steps: format!(
                        "As root: `cp {}/* /boot/` (the old root's kernel)",
                        boot::BACKUP_DIR
                    ),
                },
                device,
                &name,
            )
        }
    }
}

/// The fallback the default again, then `@` and the old root swapped back.
/// Returns the name the copy has now; on failure, the name the old root
/// still has and why.
fn roots_back<E: Exec>(
    m: &Machine<E>,
    j: &Journal,
    top: &Path,
    armed: &BootState,
) -> Result<String, (String, String)> {
    let name = if top.join(j.kept()).exists() {
        j.kept()
    } else {
        j.copy()
    };
    // Until the old root's kernel is back in /boot, the machine must start
    // the fallback, whose modules both roots have. After the boot steps the
    // slots hold the restored root's kernel, the armed one too: each gets
    // the old root's own kernel back first, or making the fallback the
    // default would start a kernel the old root has no modules for. When
    // that fails, the roots stay as they are: `@` is the copy, and /boot
    // and the slots boot its kernel.
    if let Err(e) =
        crate::limine::slots_back(m, &boot::source_in(&m.root), &snapshot_kernel(m, j.number))
    {
        return Err((
            name,
            format!(
                "the boot fallback could not be given the old root's kernel again, so the roots were not swapped back: {e}"
            ),
        ));
    }
    let rearmed = armed.put_back(m);
    let swapped = exchange(
        m,
        &format!("{TOP}/{name}"),
        &format!("{TOP}/{}", layout::ROOT_SUBVOL),
    )
    .and_then(|()| m.exec.output("sync", &[]).map(|_| ()));
    match (swapped, rearmed) {
        (Ok(()), _) => Ok(name),
        (Err(e), Ok(())) => Err((name, format!("putting the old root back failed: {e}"))),
        (Err(e), Err(what)) => Err((
            name,
            format!(
                "putting the old root back failed: {e}; the fallback could not be made the default again either ({what})"
            ),
        )),
    }
}

/// The error for a way back that stopped in `left`, with the hand steps
/// for that state.
fn not_back(failure: &Error, left: Left, device: &str, name: &str) -> Error {
    let (state, steps) = match left {
        Left::OldRootKept(state) => (
            state,
            format!(
                "To keep the old root, before you restart, as root: `mount -o subvolid=5 {device} /mnt`; if /mnt/{at} exists, `btrfs subvolume delete /mnt/{at}`; then `mv /mnt/{name} /mnt/{at}`, `cp {backup}/* /boot/` (the old root's kernel), `rm {JOURNAL}` and `umount /mnt`",
                at = layout::ROOT_SUBVOL,
                backup = boot::BACKUP_DIR,
            ),
        ),
        Left::RootBack { state, steps } => (
            state,
            format!(
                "Do not restart until this is fixed. The old root is {} again; do not touch the subvolumes. {steps}",
                layout::ROOT_SUBVOL
            ),
        ),
    };
    Error::NotPutBack(format!(
        "the rollback failed ({failure}) and could not put everything back: {state}. {steps}"
    ))
}

/// Where a way back that stopped left the machine; the hand steps that
/// finish it depend on it.
enum Left {
    /// The old root is still kept under another name; `@` is the copy of
    /// the snapshot.
    OldRootKept(String),
    /// The old root is `@` again; `steps` is what is still not as it was.
    RootBack { state: String, steps: String },
}

/// One part of [`BootState`] as it was.
#[derive(Debug, PartialEq, Eq)]
enum Was<T> {
    /// It could not be read: it is left as it is, never removed on a guess.
    Unread,
    /// It did not exist.
    Absent,
    Present(T),
}

/// What the rollback's boot steps change outside the subvolumes (the
/// boot variables, the markers and Limine's config on the EFI partition),
/// as it was before them.
struct BootState {
    vars: Vec<(&'static str, Was<String>)>,
    files: Vec<(std::path::PathBuf, Was<Vec<u8>>)>,
}

/// A file as it is now, in the terms of [`Was`].
fn file_now(path: &std::path::Path) -> Was<Vec<u8>> {
    match std::fs::read(path) {
        Ok(b) => Was::Present(b),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Was::Absent,
        Err(_) => Was::Unread,
    }
}

impl BootState {
    const VARS: [&'static str; 2] = ["LoaderEntryDefault", "LoaderEntryOneShot"];

    fn read<E: Exec>(m: &Machine<E>) -> Self {
        let efi = crate::limine::EfiVars::of(m);
        let vars = Self::VARS
            .into_iter()
            .map(|name| {
                let file = efi
                    .dir
                    .join(format!("{name}-{}", crate::limine::LOADER_GUID));
                let before = match std::fs::symlink_metadata(&file) {
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => Was::Absent,
                    Err(_) => Was::Unread,
                    Ok(_) => efi.get(name).map_or(Was::Unread, Was::Present),
                };
                (name, before)
            })
            .collect();
        let esp = m.path(crate::limine::ESP);
        let files = [
            esp.join(crate::limine::CONFIG),
            esp.join(crate::limine::TRIAL),
            esp.join(crate::limine::TRIAL_FAILED),
            esp.join(crate::limine::ARMED),
            // The removable path's known-good config and its marker:
            // [`crate::limine::after_rollback`] points them at the restored
            // root's kernel.
            esp.join(crate::limine::KNOWN_GOOD_CONFIG),
            esp.join(crate::limine::KNOWN_GOOD_PENDING),
            m.path(crate::fallback::ARMED),
        ]
        .into_iter()
        .map(|p| {
            let before = file_now(&p);
            (p, before)
        })
        .collect();
        Self { vars, files }
    }

    /// Put back each part that differs from what [`BootState::read`]
    /// found. Every part is tried; the error names each one that could not
    /// be put back, and what it should be.
    fn put_back<E: Exec>(&self, m: &Machine<E>) -> Result<(), String> {
        let mut failed = Vec::new();
        for (path, before) in &self.files {
            let (done, want) = match before {
                Was::Unread => continue,
                _ if file_now(path) == *before => continue,
                Was::Present(bytes) => (crate::write_atomic(path, bytes), "back as it was"),
                Was::Absent => (
                    std::fs::remove_file(path).map_err(crate::io_err(path)),
                    "gone",
                ),
            };
            let done = done.and_then(|()| path.parent().map_or(Ok(()), boot::sync_dir));
            if let Err(e) = done {
                failed.push(format!("{} should be {want} ({e})", path.display()));
            }
        }
        let efi = crate::limine::EfiVars::of(m);
        for (name, before) in &self.vars {
            let now = efi.get(name);
            let (done, want) = match before {
                Was::Unread => continue,
                Was::Present(v) if now.as_ref() == Some(v) => continue,
                Was::Absent if now.is_none() => continue,
                Was::Present(v) => (efi.set(&m.exec, name, v), format!("`{v}`")),
                Was::Absent => (efi.remove(&m.exec, name), "unset".to_owned()),
            };
            if let Err(e) = done {
                failed.push(format!("the EFI variable {name} should be {want} ({e})"));
            }
        }
        if failed.is_empty() {
            Ok(())
        } else {
            Err(failed.join("; "))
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
    use crate::boot::tests::write_boot;
    use crate::fake::{Reply, Script};
    use crate::layout::tests::{FSTAB, good_root};
    use std::path::Path;

    const NOW: u64 = 1_795_000_000;
    const KEPT: &str = "@.broken-20261118T110640Z";
    const COPY: &str = "@.rollback-20261118T110640Z";
    const MOUNT: &str = "mount -t btrfs -o subvolid=5 /dev/vda2 /run/simurvan/btrfs-top";
    const SNAP: &str = "btrfs subvolume snapshot /run/simurvan/btrfs-top/@snapshots/7/snapshot /run/simurvan/btrfs-top/@.rollback-20261118T110640Z";
    /// The swap, the commit point (ADR 0094).
    const SWAP: &str = "mv --exchange --no-target-directory /run/simurvan/btrfs-top/@.rollback-20261118T110640Z /run/simurvan/btrfs-top/@";
    /// The way back after it, once the old root has its kept name.
    const SWAP_BACK: &str = "mv --exchange --no-target-directory /run/simurvan/btrfs-top/@.broken-20261118T110640Z /run/simurvan/btrfs-top/@";
    const DELETE_KEPT: &str =
        "btrfs subvolume delete /run/simurvan/btrfs-top/@.broken-20261118T110640Z";

    /// The running root (kernel 6.18) and snapshot 7 (kernel 6.17, with the
    /// old subvolid fstab), visible both at /.snapshots and in the top level.
    fn setup() -> Option<tempfile::TempDir> {
        let t = tempfile::tempdir().ok()?;
        let r = t.path();
        good_root(r);
        write_boot(r, "k6.18");
        std::fs::write(r.join("proc/self/status"), "Uid:\t0\t0\t0\t0\n").ok()?;
        for base in [
            r.join(".snapshots/7/snapshot"),
            r.join("run/simurvan/btrfs-top/@snapshots/7/snapshot"),
        ] {
            let b = base.join("var/lib/simurvan/boot");
            std::fs::create_dir_all(&b).ok()?;
            std::fs::write(b.join("vmlinuz-linux"), "k6.17").ok()?;
            std::fs::write(b.join("initramfs-linux.img"), "k6.17").ok()?;
            std::fs::create_dir_all(base.join("etc")).ok()?;
            let j = base.join("var/lib/simurvan/update");
            std::fs::create_dir_all(&j).ok()?;
            std::fs::write(j.join("journal"), "version=1\nphase=pacman\npre=6\n").ok()?;
            std::fs::write(
                base.join("etc/fstab"),
                FSTAB.replace("subvol=/@\t", "subvolid=256,subvol=/@\t"),
            )
            .ok()?;
        }
        std::fs::create_dir_all(r.join("run/simurvan/btrfs-top/@/etc")).ok()?;
        Some(t)
    }

    /// What `btrfs subvolume snapshot` does: copy the snapshot to the
    /// rollback's copy.
    fn copy_snapshot(r: &Path) -> impl Fn() + use<> {
        let top = r.join("run/simurvan/btrfs-top");
        move || {
            let _ = copy_tree(&top.join("@snapshots/7/snapshot"), &top.join(COPY));
        }
    }

    /// What `mv --exchange` does: swap the two names.
    fn read(p: &Path) -> String {
        std::fs::read_to_string(p).unwrap_or_default()
    }

    fn swap(r: &Path, a: &str, b: &str) -> impl Fn() + use<> {
        let top = r.join("run/simurvan/btrfs-top");
        let (a, b, tmp) = (top.join(a), top.join(b), top.join(".swap"));
        move || {
            let _ = std::fs::rename(&a, &tmp);
            let _ = std::fs::rename(&b, &a);
            let _ = std::fs::rename(&tmp, &b);
        }
    }

    fn delete(r: &Path, name: &str) -> impl Fn() + use<> {
        let p = r.join("run/simurvan/btrfs-top").join(name);
        move || {
            let _ = std::fs::remove_dir_all(&p);
        }
    }

    /// The commands a rollback runs up to the swap, on a machine with no
    /// fallback to arm.
    fn to_the_swap(s: Script, r: &Path) -> Script {
        after_arming(s.out(MOUNT, ""), r)
    }

    /// From the snapshot to the swap.
    fn after_arming(s: Script, r: &Path) -> Script {
        s.effect(SNAP, copy_snapshot(r), Reply::Out(String::new()))
            .out("sync", "")
            .effect(SWAP, swap(r, COPY, "@"), Reply::Out(String::new()))
            .out("sync", "")
    }

    /// Up to the swap on Limine: arming a slot asks about the EFI
    /// partition first (ADR 0021).
    fn to_the_swap_on_limine(s: Script, r: &Path) -> Script {
        after_arming(
            s.out(MOUNT, "")
                .any_out("findmnt ", "/dev/vda1 vfat rw,relatime\n")
                .any_out("df ", "Avail\n9999999999\n"),
            r,
        )
    }

    fn copy_tree(from: &Path, to: &Path) -> std::io::Result<()> {
        std::fs::create_dir_all(to)?;
        for e in std::fs::read_dir(from)? {
            let e = e?;
            if e.file_type()?.is_dir() {
                copy_tree(&e.path(), &to.join(e.file_name()))?;
            } else {
                std::fs::copy(e.path(), to.join(e.file_name()))?;
            }
        }
        Ok(())
    }

    fn m(r: &Path, s: Script) -> Machine<Script> {
        Machine {
            root: r.to_owned(),
            exec: s,
            arch: crate::Arch::X86_64,
        }
    }

    #[test]
    fn swaps_root_keeps_the_old_one_and_restores_its_kernel() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = to_the_swap(Script::default(), r)
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        let got = run(&mach, 7, NOW);
        assert_eq!(
            got.ok(),
            Some(Done {
                number: 7,
                kept_as: KEPT.into()
            })
        );
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        let top = r.join("run/simurvan/btrfs-top");
        assert!(top.join(KEPT).join("etc").is_dir(), "old root kept");
        let fstab = std::fs::read_to_string(top.join("@/etc/fstab")).unwrap_or_default();
        assert!(layout::fstab_subvolid_lines(&fstab).is_empty(), "{fstab}");
        assert!(
            !top.join("@/var/lib/simurvan/update/journal").exists(),
            "the restored root must not inherit the snapshot's unfinished update"
        );
        assert_eq!(
            std::fs::read_to_string(r.join("boot/vmlinuz-linux"))
                .ok()
                .as_deref(),
            Some("k6.17")
        );
    }

    #[test]
    fn after_a_rollback_pacman_and_updates_wait_for_the_reboot() {
        // audit SY-9: until the reboot the old root still runs; pacman on
        // it would put a kernel in /boot the restored root has no modules
        // for. The rollback leaves a marker in /run (gone at the reboot)
        // that the pacman hook and `simurvan update` refuse on.
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = to_the_swap(Script::default(), r)
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        assert!(run(&mach, 7, NOW).is_ok());
        let marker =
            std::fs::read_to_string(r.join("run/simurvan/rollback-pending")).unwrap_or_default();
        assert!(
            marker.contains("snapshot 7") && marker.contains("restart"),
            "{marker:?}"
        );
        // A second rollback before the reboot is refused too.
        let again = m(r, Script::default());
        assert!(matches!(run(&again, 7, NOW), Err(Error::Busy(_))));
        assert!(again.exec.seen().is_empty(), "{:?}", again.exec.seen());
    }

    /// A rollback swaps the root that an update or pacman is changing at
    /// that moment, and a cut-off rollback must be finished or taken back
    /// first (ADR 0094): each is refused before any command runs.
    #[test]
    fn a_running_update_holds_a_rollback_off() {
        let t = setup().expect("test fixture");
        let mach = m(t.path(), Script::default());
        let held = update::lock(&mach).expect("the update lock is free");
        let got = run(&mach, 7, NOW);
        assert!(
            matches!(&got, Err(Error::Busy(why)) if why.contains("simurvan update")),
            "{got:?}"
        );
        assert!(mach.exec.seen().is_empty(), "{:?}", mach.exec.seen());
        // Free again once the update is done.
        drop(held);
        assert!(update::lock(&mach).is_ok());
    }

    #[test]
    fn a_running_pacman_holds_a_rollback_off() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let db_lock = r.join(update::PACMAN_LOCK.trim_start_matches('/'));
        std::fs::create_dir_all(db_lock.parent().expect("a parent")).expect("pacman's dir");
        std::fs::write(&db_lock, "").expect("pacman's lock");
        let mach = m(r, Script::default());
        let got = run(&mach, 7, NOW);
        assert!(
            matches!(&got, Err(Error::Busy(why)) if why.contains("pacman is running")),
            "{got:?}"
        );
        assert!(mach.exec.seen().is_empty(), "{:?}", mach.exec.seen());
    }

    /// A pacman that tries to start: libalpm's lock, `O_CREAT|O_EXCL` on
    /// [`update::PACMAN_LOCK`]. `started` says whether it got it.
    fn pacman_tries(
        r: &Path,
        started: &std::rc::Rc<std::cell::Cell<Option<bool>>>,
    ) -> impl Fn() + use<> {
        let lock = r.join(update::PACMAN_LOCK.trim_start_matches('/'));
        let started = std::rc::Rc::clone(started);
        move || {
            let got = std::fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(&lock)
                .is_ok();
            if got {
                let _ = std::fs::remove_file(&lock);
            }
            started.set(Some(got));
        }
    }

    #[test]
    fn a_pacman_started_while_a_rollback_runs_is_refused() {
        // audit SY-9's marker comes only at the end: a pacman started after
        // the rollback's first check, while it prepares the copy, would put
        // a kernel into the /boot it is about to replace. pacman's own lock
        // keeps it off for the whole rollback, and is free again after.
        let t = setup().expect("test fixture");
        let r = t.path();
        let lock = r.join(update::PACMAN_LOCK.trim_start_matches('/'));
        assert!(std::fs::create_dir_all(lock.parent().expect("a parent")).is_ok());
        let started = std::rc::Rc::new(std::cell::Cell::new(None));
        let s = Script::default()
            .out(MOUNT, "")
            .effect(SNAP, copy_snapshot(r), Reply::Out(String::new()))
            .effect("sync", pacman_tries(r, &started), Reply::Out(String::new()))
            .effect(SWAP, swap(r, COPY, "@"), Reply::Out(String::new()))
            .out("sync", "")
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        let got = run(&mach, 7, NOW);
        assert!(got.is_ok(), "{got:?}");
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        assert_eq!(
            started.get(),
            Some(false),
            "pacman started during the rollback"
        );
        assert!(!lock.exists(), "pacman's lock is free again");
    }

    #[test]
    fn a_rollback_cut_off_frees_pacmans_lock_when_it_is_recovered() {
        // The lock a cut-off rollback held stays in the root it ran on;
        // the recovery that takes the rollback back removes it. A lock
        // that names no rollback is pacman's and stays.
        let t = setup().expect("test fixture");
        let r = t.path();
        let lock = r.join(update::PACMAN_LOCK.trim_start_matches('/'));
        assert!(std::fs::create_dir_all(lock.parent().expect("a parent")).is_ok());
        assert!(std::fs::write(&lock, PACMAN_LOCK_OWNER).is_ok());
        let backup = r.join("var/lib/simurvan/boot");
        assert!(std::fs::create_dir_all(&backup).is_ok());
        for n in ["vmlinuz-linux", "initramfs-linux.img"] {
            assert!(std::fs::copy(r.join("boot").join(n), backup.join(n)).is_ok());
        }
        let mach = m(r, Script::default());
        let cut = Journal {
            id: crate::utc_stamp(NOW),
            number: 7,
        };
        write_journal(&mach, &cut).expect("a rollback journal");
        let s = Script::default()
            .out(MOUNT, "")
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        let got = recover(&mach);
        assert_eq!(
            got.as_ref().ok(),
            Some(&Some(Resumed::Cancelled { number: 7 })),
            "{got:?}"
        );
        assert!(!lock.exists(), "the rollback's lock is left behind");
        assert!(std::fs::write(&lock, "").is_ok());
        assert!(PacmanLock::forget_stale(&mach).is_ok());
        assert!(lock.exists(), "pacman's own lock is removed");
    }

    #[test]
    fn a_cut_off_rollback_is_finished_before_another_starts() {
        let t = setup().expect("test fixture");
        let mach = m(t.path(), Script::default());
        let cut = Journal {
            id: crate::utc_stamp(NOW - 60),
            number: 5,
        };
        write_journal(&mach, &cut).expect("a rollback journal");
        let got = run(&mach, 7, NOW);
        assert!(
            matches!(&got, Err(Error::Busy(why)) if why.contains("snapshot 5") && why.contains("--recover")),
            "{got:?}"
        );
        assert!(mach.exec.seen().is_empty(), "{:?}", mach.exec.seen());
        // The cut-off rollback's journal is left for its recovery.
        assert_eq!(
            read_journal(&mach).ok().flatten().map(|j| j.number),
            Some(5)
        );
    }

    /// The pacman hook refuses on the marker this module writes, before
    /// the transaction. Its behaviour is run in
    /// `tests/rollback_pending_hook_test.sh` (a process spawned here could
    /// hold another test's update lock across its fork).
    #[test]
    fn the_pacman_hook_reads_the_marker_a_rollback_leaves() {
        let hook = include_str!(
            "../../../system/usr/share/libalpm/hooks/00-simurvan-rollback-pending.hook"
        );
        for line in ["When = PreTransaction", "AbortOnFail", "Target = *"] {
            assert!(hook.lines().any(|l| l == line), "{line}");
        }
        let exec = hook
            .lines()
            .find(|l| l.starts_with("Exec = "))
            .unwrap_or_default();
        assert!(exec.contains(REBOOT_PENDING), "{exec}");
    }

    #[test]
    fn a_rollback_that_did_not_happen_leaves_pacman_alone() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = Script::default()
            .out(MOUNT, "")
            .fail(SNAP, "ERROR: cannot snapshot")
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        assert!(run(&m(r, s), 7, NOW).is_err());
        assert!(!r.join("run/simurvan/rollback-pending").exists());
    }

    #[test]
    fn a_rollback_takes_the_systemd_boot_update_fallback_off() {
        // An interrupted update left the fallback entry (the kernel from
        // before that update) the default. The restored root boots with its
        // own kernel through the normal entry, so the rollback takes the
        // fallback off itself, as it does on Limine (audit SYS-06).
        let t = setup().expect("test fixture");
        let r = t.path();
        assert!(std::fs::create_dir_all(r.join("boot/simurvan-fallback")).is_ok());
        assert!(
            std::fs::write(
                r.join("boot/simurvan-fallback/armed"),
                "simurvan-fallback-1.conf"
            )
            .is_ok()
        );
        let s = to_the_swap(Script::default(), r)
            .out("bootctl set-default ", "")
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        assert!(run(&mach, 7, NOW).is_ok());
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        assert!(!crate::fallback::is_armed(&mach));
    }

    /// The machine boots through Limine: both slots filled, every entry on
    /// `cmdline`.
    fn on_limine(r: &Path, cmdline: &str) {
        assert!(std::fs::create_dir_all(r.join("sys/firmware/efi/efivars")).is_ok());
        let files = crate::limine::KernelFiles::arch_linux(Some("amd-ucode.img"));
        let esp = r.join("boot");
        for slot in [crate::limine::SLOT_A, crate::limine::SLOT_B] {
            assert!(crate::limine::fill_slot(&esp, slot, &esp, &files).is_ok());
        }
        let mach = m(r, Script::default());
        assert!(
            crate::limine::write_config(&mach, &crate::limine::standard(&files, cmdline)).is_ok()
        );
    }

    fn fallback_record(root: &Path) -> crate::display::Record {
        let rec = crate::display::Record {
            want: crate::display::Want::Fallback,
            cause: crate::display::Cause::NoDisplay,
            gpu: "amdgpu 0x1002".into(),
            since: 1,
            added: true,
        };
        assert!(crate::display::write(&m(root, Script::default()), &rec).is_ok());
        rec
    }

    fn entries_with_nomodeset(r: &Path) -> (usize, usize) {
        let c = crate::limine::read_config(&m(r, Script::default())).expect("config");
        let with = c
            .entries
            .iter()
            .filter(|e| crate::display::has_param(&e.cmdline))
            .count();
        (with, c.entries.len())
    }

    fn rollback_7(r: &Path) {
        let s = to_the_swap_on_limine(Script::default(), r)
            .any_out("chattr -i", "")
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        let got = run(&mach, 7, NOW);
        assert!(got.is_ok(), "{got:?}");
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
    }

    #[test]
    fn a_rollback_takes_out_the_display_fallback_the_snapshot_never_had() {
        // The display fallback put `nomodeset` on every entry after snapshot
        // 7. The restored root has no record of it, so the entries must not
        // keep the GPU's driver off (audit SYS-04).
        let t = setup().expect("test fixture");
        let r = t.path();
        on_limine(r, "root=UUID=x rw rootflags=subvol=@ quiet nomodeset");
        fallback_record(r);
        rollback_7(r);
        assert_eq!(entries_with_nomodeset(r).0, 0);
    }

    #[test]
    fn a_rollback_to_a_root_with_the_display_fallback_puts_it_back() {
        // The way back: snapshot 7 holds the fallback, the running root
        // (after a retry that took it out) does not.
        let t = setup().expect("test fixture");
        let r = t.path();
        on_limine(r, "root=UUID=x rw rootflags=subvol=@ quiet");
        for snap in [
            ".snapshots/7/snapshot",
            "run/simurvan/btrfs-top/@snapshots/7/snapshot",
        ] {
            fallback_record(&r.join(snap));
        }
        rollback_7(r);
        let (with, all) = entries_with_nomodeset(r);
        assert!(with == all && all > 0, "{with} of {all}");
    }

    #[test]
    fn after_a_rollback_on_limine_every_entry_and_the_removable_path_boot_the_restored_kernel() {
        // audit SY-10: the slots held the old root's kernels, whose modules
        // went with it, and the removable path's known-good config named
        // one of them. Picking "previous" in the menu, or a firmware that
        // falls back to /EFI/BOOT, started a kernel the restored root has
        // no modules for.
        let t = setup().expect("test fixture");
        let r = t.path();
        on_limine(r, "root=UUID=x rw rootflags=subvol=@ quiet");
        let esp = r.join("boot");
        let mach = m(r, Script::default());
        assert!(
            std::fs::write(
                esp.join(crate::limine::KNOWN_GOOD_PENDING),
                format!("{}\n", crate::limine::Own::PreviousA.menu_id())
            )
            .is_ok()
        );
        assert_eq!(crate::limine::place_known_good(&mach).ok(), Some(true));
        let old = std::fs::read_to_string(esp.join("vmlinuz-linux")).unwrap_or_default();
        rollback_7(r);
        let restored = std::fs::read_to_string(esp.join("vmlinuz-linux")).unwrap_or_default();
        assert_ne!(old, restored, "the fixture's rollback changes the kernel");
        for slot in [crate::limine::SLOT_A, crate::limine::SLOT_B] {
            assert_eq!(
                std::fs::read_to_string(esp.join(slot).join("vmlinuz-linux")).unwrap_or_default(),
                restored,
                "{slot} still boots the kernel the rollback took away"
            );
            assert_eq!(crate::limine::slot_ok(&esp, slot), Ok(()), "{slot}");
        }
        let known = crate::limine::known_good_slot(&esp);
        assert!(known.is_some(), "the removable path keeps a config");
        assert_eq!(
            std::fs::read_to_string(esp.join(known.unwrap_or_default()).join("vmlinuz-linux"))
                .unwrap_or_default(),
            restored
        );
    }

    #[test]
    fn failed_snapshot_puts_the_root_back() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = Script::default()
            .out(MOUNT, "")
            .fail(SNAP, "ERROR: cannot snapshot")
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        assert!(run(&mach, 7, NOW).is_err());
        let top = r.join("run/simurvan/btrfs-top");
        assert!(top.join("@/etc").is_dir());
        assert!(!top.join(KEPT).exists());
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        assert_eq!(
            std::fs::read_to_string(r.join("boot/vmlinuz-linux"))
                .ok()
                .as_deref(),
            Some("k6.18")
        );
    }

    #[test]
    fn a_way_back_that_fails_says_where_the_roots_are() {
        // The new root is in place, its kernel cannot go into /boot, and the
        // roots cannot be swapped back (ADR 0094: the way back after the
        // swap is the swap again). "Everything put back" would be false
        // (audit SYS-08).
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = to_the_swap(Script::default(), r)
            .fail(SWAP_BACK, "mv: cannot exchange: Device or resource busy")
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        crate::failpoint::arm("boot.restore:install");
        let got = run(&mach, 7, NOW);
        crate::failpoint::disarm_all();
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        let e = got.err().map(|e| e.to_string()).unwrap_or_default();
        assert!(e.contains("could not put everything back"), "{e}");
        assert!(e.contains("@ is still the copy of snapshot 7"), "{e}");
        assert!(e.contains(KEPT), "{e}");
        assert!(e.contains("/dev/vda2"), "{e}");
        // Nothing went on after the way back stopped: the old root is where
        // the message says.
        assert!(r.join("run/simurvan/btrfs-top").join(KEPT).is_dir());
    }

    #[test]
    fn a_way_back_that_put_the_old_root_back_never_says_to_delete_it() {
        // The copy of snapshot 7 was deleted and the old root renamed back
        // to `@`; only its kernel could not go into /boot. The hand steps
        // must then be only that copy: "delete /mnt/@, then mv the kept
        // root" would delete the old root itself, and the kept name is gone.
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = to_the_swap(Script::default(), r)
            .effect(SWAP_BACK, swap(r, KEPT, "@"), Reply::Out(String::new()))
            .out("sync", "")
            .effect(DELETE_KEPT, delete(r, KEPT), Reply::Out(String::new()))
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        // The restored root's copy into /boot fails (injected), and so does
        // the old root's: this running root keeps no copy of its kernel.
        crate::failpoint::arm("boot.restore:install");
        let got = run(&mach, 7, NOW);
        crate::failpoint::disarm_all();
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        assert!(r.join("run/simurvan/btrfs-top/@").is_dir());
        assert!(!r.join("run/simurvan/btrfs-top").join(KEPT).exists());
        let e = got.err().map(|e| e.to_string()).unwrap_or_default();
        assert!(e.contains("the old root is @ again"), "{e}");
        assert!(!e.contains("subvolume delete"), "{e}");
        assert!(!e.contains(KEPT), "{e}");
        assert!(e.contains("cp /var/lib/simurvan/boot/* /boot/"), "{e}");
    }

    #[test]
    fn a_rollback_that_fails_after_its_boot_steps_puts_the_old_roots_boot_state_back() {
        // A failed trial is on record: the previous kernel's slot is the
        // default, so the kernel that failed is never started again. The
        // rollback takes that off for the restored root, then writing the
        // entries' command lines fails: the old root comes back, and so must
        // its boot state, or the next boot starts the kernel that failed
        // through the normal entry, with nothing on record (audit SYS-08).
        let t = setup().expect("test fixture");
        let r = t.path();
        on_limine(r, "root=UUID=x rw rootflags=subvol=@ quiet nomodeset");
        fallback_record(r);
        // The running root's own copy of its kernel, which the way back
        // puts into /boot again.
        let backup = r.join("var/lib/simurvan/boot");
        assert!(std::fs::create_dir_all(&backup).is_ok());
        for n in ["vmlinuz-linux", "initramfs-linux.img"] {
            assert!(std::fs::write(backup.join(n), "k6.18").is_ok());
        }
        // and the rest of /boot's kernel files, as the pacman hook copies
        // them: the slots get them back too.
        for (n, s) in [
            ("initramfs-linux-fallback.img", "k6.18"),
            ("amd-ucode.img", "ucode"),
        ] {
            assert!(std::fs::write(backup.join(n), s).is_ok());
        }
        let esp = r.join("boot");
        let failed = esp.join(crate::limine::TRIAL_FAILED);
        assert!(
            std::fs::write(
                &failed,
                "booted simurvan-previous-a instead of simurvan-trial\n"
            )
            .is_ok()
        );
        let vars = r.join("sys/firmware/efi/efivars");
        assert!(std::fs::create_dir_all(&vars).is_ok());
        let mut default = vec![7u8, 0, 0, 0];
        default.extend(
            crate::limine::Own::PreviousA
                .menu_id()
                .encode_utf16()
                .chain([0])
                .flat_map(u16::to_le_bytes),
        );
        assert!(
            std::fs::write(
                vars.join(format!("LoaderEntryDefault-{}", crate::limine::LOADER_GUID)),
                default
            )
            .is_ok()
        );
        let config = std::fs::read(esp.join(crate::limine::CONFIG)).ok();
        // Arming keeps the failed trial's slot the default (it is set again);
        // the swap; the default taken off for the restored root; then the
        // way back: the roots swapped back and the copy deleted.
        let s = Script::default()
            .out(MOUNT, "")
            .any_out("findmnt ", "/dev/vda1 vfat rw,relatime\n")
            .any_out("df ", "Avail\n9999999999\n")
            .any_out("chattr -i", "");
        let s = after_arming(s, r)
            .any_out("chattr -i", "")
            .effect(SWAP_BACK, swap(r, KEPT, "@"), Reply::Out(String::new()))
            .out("sync", "")
            .effect(DELETE_KEPT, delete(r, KEPT), Reply::Out(String::new()))
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        crate::failpoint::arm("limine.config:write");
        let got = run(&mach, 7, NOW);
        crate::failpoint::disarm_all();
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        // The rollback failed and was put back whole: the old root is `@`.
        assert!(
            matches!(got, Err(ref e) if !matches!(e, Error::NotPutBack(_))),
            "{got:?}"
        );
        assert!(r.join("run/simurvan/btrfs-top/@").is_dir());
        assert!(!r.join("run/simurvan/btrfs-top").join(KEPT).exists());
        // Its boot state too: the failure on record, the slot the default,
        // the entries as they were.
        assert!(failed.exists(), "the failed trial's record is gone");
        assert_eq!(
            crate::limine::EfiVars::of(&mach)
                .get("LoaderEntryDefault")
                .as_deref(),
            Some(crate::limine::Own::PreviousA.menu_id())
        );
        assert_eq!(std::fs::read(esp.join(crate::limine::CONFIG)).ok(), config);
    }

    #[test]
    fn a_rollback_taken_back_after_the_slots_followed_gives_them_the_old_roots_kernel() {
        // The boot steps filled both slots with snapshot 7's kernel and
        // pointed the removable path's known-good config at one; then
        // writing the entries fails and the old root comes back. Its slots
        // (the fallback made the default again, "previous", the known-good
        // config) must start its own kernel, never 7's, whose modules it
        // does not have.
        let t = setup().expect("test fixture");
        let r = t.path();
        on_limine(r, "root=UUID=x rw rootflags=subvol=@ quiet");
        // The running root's own copy of its kernel, as the pacman hook
        // keeps it: every kernel file of /boot.
        let backup = r.join("var/lib/simurvan/boot");
        assert!(std::fs::create_dir_all(&backup).is_ok());
        for n in [
            "vmlinuz-linux",
            "initramfs-linux.img",
            "initramfs-linux-fallback.img",
            "amd-ucode.img",
        ] {
            assert!(std::fs::copy(r.join("boot").join(n), backup.join(n)).is_ok());
        }
        let esp = r.join("boot");
        let mach = m(r, Script::default());
        assert!(
            std::fs::write(
                esp.join(crate::limine::KNOWN_GOOD_PENDING),
                format!("{}\n", crate::limine::Own::PreviousB.menu_id())
            )
            .is_ok()
        );
        assert_eq!(crate::limine::place_known_good(&mach).ok(), Some(true));
        let known_good = std::fs::read(esp.join(crate::limine::KNOWN_GOOD_CONFIG)).ok();
        assert!(known_good.is_some());
        let s = Script::default()
            .out(MOUNT, "")
            .any_out("findmnt ", "/dev/vda1 vfat rw,relatime\n")
            .any_out("df ", "Avail\n9999999999\n");
        let s = after_arming(s, r)
            .any_out("chattr -i", "")
            .effect(SWAP_BACK, swap(r, KEPT, "@"), Reply::Out(String::new()))
            .out("sync", "")
            .any_out("chattr -i", "")
            .effect(DELETE_KEPT, delete(r, KEPT), Reply::Out(String::new()))
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        crate::failpoint::arm("rollback:entries");
        let got = run(&mach, 7, NOW);
        crate::failpoint::disarm_all();
        assert!(mach.exec.done(), "{got:?} {:?}", mach.exec.seen());
        assert!(
            matches!(got, Err(ref e) if !matches!(e, Error::NotPutBack(_))),
            "{got:?}"
        );
        assert!(r.join("run/simurvan/btrfs-top/@").is_dir());
        assert_eq!(read(&esp.join("vmlinuz-linux")), "k6.18");
        for slot in [crate::limine::SLOT_A, crate::limine::SLOT_B] {
            assert_eq!(
                read(&esp.join(slot).join("vmlinuz-linux")),
                "k6.18",
                "{slot} still holds snapshot 7's kernel"
            );
            assert_eq!(crate::limine::slot_ok(&esp, slot), Ok(()), "{slot}");
        }
        assert_eq!(
            std::fs::read(esp.join(crate::limine::KNOWN_GOOD_CONFIG)).ok(),
            known_good,
            "the removable path's config is as it was"
        );
        assert!(!esp.join(crate::limine::KNOWN_GOOD_PENDING).exists());
        assert!(!crate::limine::is_armed(&mach));
    }

    #[test]
    fn a_way_back_cut_off_after_the_slots_followed_is_finished_with_the_old_roots_kernel() {
        // A recovery that finds the roots swapped back (the copy not yet
        // deleted) and the slots on snapshot 7's kernel: they get the
        // root's own again before the fallback goes.
        let t = setup().expect("test fixture");
        let r = t.path();
        on_limine(r, "root=UUID=x rw rootflags=subvol=@ quiet");
        let backup = r.join("var/lib/simurvan/boot");
        assert!(std::fs::create_dir_all(&backup).is_ok());
        for n in [
            "vmlinuz-linux",
            "initramfs-linux.img",
            "initramfs-linux-fallback.img",
            "amd-ucode.img",
        ] {
            assert!(std::fs::copy(r.join("boot").join(n), backup.join(n)).is_ok());
        }
        let esp = r.join("boot");
        let files = crate::limine::KernelFiles::arch_linux(Some("amd-ucode.img"));
        let theirs = r.join(".snapshots/7/snapshot/var/lib/simurvan/boot");
        assert!(std::fs::write(theirs.join("amd-ucode.img"), "ucode").is_ok());
        for slot in [crate::limine::SLOT_A, crate::limine::SLOT_B] {
            assert!(crate::limine::fill_slot(&esp, slot, &theirs, &files).is_ok());
        }
        assert!(
            std::fs::write(
                r.join(JOURNAL.trim_start_matches('/')),
                "version=1\nid=20261118T110640Z\nnumber=7\n"
            )
            .is_ok()
        );
        let s = Script::default()
            .out(MOUNT, "")
            .any_out("chattr -i", "")
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        let got = recover(&mach);
        assert_eq!(
            got.as_ref().ok(),
            Some(&Some(Resumed::Cancelled { number: 7 })),
            "{got:?}"
        );
        for slot in [crate::limine::SLOT_A, crate::limine::SLOT_B] {
            assert_eq!(
                read(&esp.join(slot).join("vmlinuz-linux")),
                "k6.18",
                "{slot}"
            );
            assert_eq!(crate::limine::slot_ok(&esp, slot), Ok(()), "{slot}");
        }
    }

    #[test]
    fn a_boot_state_that_cannot_be_put_back_is_named_with_what_it_should_be() {
        // As above, and the default cannot be set again either: the error
        // says what it should be, and asks for no subvolume steps (the old
        // root is `@` again).
        let t = setup().expect("test fixture");
        let r = t.path();
        on_limine(r, "root=UUID=x rw rootflags=subvol=@ quiet nomodeset");
        fallback_record(r);
        // The running root's own copy of its kernel, which the way back
        // puts into /boot again.
        let backup = r.join("var/lib/simurvan/boot");
        assert!(std::fs::create_dir_all(&backup).is_ok());
        for n in ["vmlinuz-linux", "initramfs-linux.img"] {
            assert!(std::fs::write(backup.join(n), "k6.18").is_ok());
        }
        // and the rest of /boot's kernel files, as the pacman hook copies
        // them: the slots get them back too.
        for (n, s) in [
            ("initramfs-linux-fallback.img", "k6.18"),
            ("amd-ucode.img", "ucode"),
        ] {
            assert!(std::fs::write(backup.join(n), s).is_ok());
        }
        let esp = r.join("boot");
        let failed = esp.join(crate::limine::TRIAL_FAILED);
        assert!(
            std::fs::write(
                &failed,
                "booted simurvan-previous-a instead of simurvan-trial\n"
            )
            .is_ok()
        );
        let vars = r.join("sys/firmware/efi/efivars");
        assert!(std::fs::create_dir_all(&vars).is_ok());
        let mut default = vec![7u8, 0, 0, 0];
        default.extend(
            crate::limine::Own::PreviousA
                .menu_id()
                .encode_utf16()
                .chain([0])
                .flat_map(u16::to_le_bytes),
        );
        assert!(
            std::fs::write(
                vars.join(format!("LoaderEntryDefault-{}", crate::limine::LOADER_GUID)),
                default
            )
            .is_ok()
        );
        let config = std::fs::read(esp.join(crate::limine::CONFIG)).ok();
        // Arming keeps the failed trial's slot the default (it is set again);
        // the swap; the default taken off for the restored root; then the
        // way back: the roots swapped back and the copy deleted.
        let s = Script::default()
            .out(MOUNT, "")
            .any_out("findmnt ", "/dev/vda1 vfat rw,relatime\n")
            .any_out("df ", "Avail\n9999999999\n")
            .any_out("chattr -i", "");
        let s = after_arming(s, r)
            .any_out("chattr -i", "")
            .effect(SWAP_BACK, swap(r, KEPT, "@"), Reply::Out(String::new()))
            .out("sync", "")
            .effect(DELETE_KEPT, delete(r, KEPT), Reply::Out(String::new()))
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        crate::failpoint::arm("limine.config:write");
        // The default is written three times: by arming (the same slot
        // again), by the way back making the fallback the default again,
        // and by putting the state before it back. The last two fail.
        crate::failpoint::arm_nth("efivar:LoaderEntryDefault", 2);
        crate::failpoint::arm_nth("efivar:LoaderEntryDefault", 3);
        let got = run(&mach, 7, NOW);
        crate::failpoint::disarm_all();
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        let e = got.err().map(|e| e.to_string()).unwrap_or_default();
        assert!(e.contains("could not put everything back"), "{e}");
        assert!(
            e.contains(&format!(
                "LoaderEntryDefault should be `{}`",
                crate::limine::Own::PreviousA.menu_id()
            )),
            "{e}"
        );
        assert!(!e.contains("subvolume delete"), "{e}");
        // What could be put back was: the failed trial's record, and the
        // entries were never changed.
        assert!(failed.exists());
        assert_eq!(std::fs::read(esp.join(crate::limine::CONFIG)).ok(), config);
    }

    #[test]
    fn a_way_back_that_fails_is_a_failure_not_a_layout_error() {
        // A half-undone rollback is not a wrong layout or a usage mistake:
        // the CLI must exit with "failed", not the usage code (audit SYS-08).
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = to_the_swap(Script::default(), r)
            .fail(SWAP_BACK, "mv: cannot exchange: Device or resource busy")
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        crate::failpoint::arm("boot.restore:install");
        let got = run(&mach, 7, NOW);
        crate::failpoint::disarm_all();
        let e = got.err();
        assert!(!matches!(e, Some(Error::Layout(_))), "{e:?}");
        assert!(matches!(e, Some(Error::NotPutBack(_))), "{e:?}");
        assert!(e.is_some_and(|e| e.to_string().contains("could not put everything back")));
    }

    #[test]
    fn a_failed_snapshot_that_cannot_put_the_root_back_says_so() {
        // The snapshot failed half way, leaving a partial copy. Before the
        // swap `@` is never moved (ADR 0094), so what cannot be put back
        // is that copy: it cannot be deleted, and the error must say so,
        // with where it is.
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = Script::default()
            .out(MOUNT, "")
            .effect(
                SNAP,
                copy_snapshot(r),
                Reply::Fail("ERROR: cannot snapshot".into()),
            )
            .fail(
                &format!("btrfs subvolume delete /run/simurvan/btrfs-top/{COPY}"),
                "ERROR: Device or resource busy",
            )
            .out("sync", "")
            .out("umount /run/simurvan/btrfs-top", "");
        let mach = m(r, s);
        let e = run(&mach, 7, NOW)
            .err()
            .map(|e| e.to_string())
            .unwrap_or_default();
        assert!(mach.exec.done(), "{:?}", mach.exec.seen());
        assert!(e.contains("cannot snapshot"), "{e}");
        assert!(e.contains("could not put everything back"), "{e}");
        assert!(e.contains(&format!("left as {COPY}")), "{e}");
        assert!(e.contains("/dev/vda2"), "{e}");
        // `@` is still the running root, and the journal stays for the
        // next recovery to finish the clean-up.
        assert!(r.join("run/simurvan/btrfs-top/@/etc").is_dir());
        assert!(r.join(".snapshots/.simurvan-rollback").exists());
    }

    #[test]
    fn refuses_bad_numbers_and_snapshots_without_a_kernel_copy() {
        let t = setup().expect("test fixture");
        let r = t.path();
        assert!(matches!(
            run(&m(r, Script::default()), 0, NOW),
            Err(Error::Invalid(_))
        ));
        assert!(
            matches!(run(&m(r, Script::default()), 99, NOW), Err(Error::Invalid(e)) if e.contains("no snapshot 99"))
        );
        assert!(
            std::fs::remove_dir_all(r.join(".snapshots/7/snapshot/var/lib/simurvan/boot")).is_ok()
        );
        let mach = m(r, Script::default());
        assert!(
            matches!(run(&mach, 7, NOW), Err(Error::Invalid(e)) if e.contains("no copy of its kernel"))
        );
        assert_eq!(mach.exec.seen(), Vec::<String>::new());
    }

    /// A whole machine to cut off (ADR 0094): subvolumes are directories in
    /// `vols/`, the btrfs top level `top/` names them with symlinks (as
    /// dirents name subvolumes), and each root reaches the EFI partition,
    /// the EFI variables, `@snapshots` and the top level through symlinks,
    /// so a root keeps running on its own subvolume whatever `@` names,
    /// like a real mount. [`Sim`] runs the programs on it; every program is
    /// a step boundary before and after it, and so is every fail point, so
    /// a test can kill the run at each one ([`crate::failpoint::count`]).
    mod cut {
        use super::*;
        use crate::failpoint;
        use crate::modules::tests::image;
        use std::cell::Cell;
        use std::path::PathBuf;

        const K_OLD: &str = "6.18.1-arch1-1";
        const K_N: &str = "6.17.9-arch1-1";
        const K_PREV: &str = "6.16.5-arch1-1";
        const CMDLINE: &str = "root=UUID=x rw rootflags=subvol=@ quiet";

        #[derive(Clone, Copy, Debug)]
        enum Boots {
            /// systemd-boot: the normal entry and the fallback entry.
            SystemdBoot,
            /// Limine with both slots holding the running kernel.
            Limine,
            /// Limine after a failed trial: slot A (the kernel before,
            /// whose modules the old root keeps) is the default.
            LimineFailedTrial,
        }

        struct World {
            _t: tempfile::TempDir,
            w: PathBuf,
            id: Cell<u32>,
        }

        impl World {
            fn top(&self) -> PathBuf {
                self.w.join("top")
            }
            fn esp(&self) -> PathBuf {
                self.w.join("esp")
            }
            fn vol(&self, name: &str) -> PathBuf {
                std::fs::canonicalize(self.top().join(name)).unwrap_or_default()
            }
            fn new_vol(&self) -> (u32, PathBuf) {
                let id = self.id.get() + 1;
                self.id.set(id);
                (id, self.w.join(format!("vols/{id}")))
            }
            /// The subvolumes at the top level, by name.
            fn names(&self) -> Vec<String> {
                let mut v: Vec<String> = std::fs::read_dir(self.top())
                    .map(|d| {
                        d.filter_map(Result::ok)
                            .map(|e| e.file_name().to_string_lossy().into_owned())
                            .collect()
                    })
                    .unwrap_or_default();
                v.sort();
                v
            }
        }

        /// A subvolume's id: its directory's name in `vols/`.
        fn vol_id(dir: &Path) -> u32 {
            dir.file_name()
                .and_then(|n| n.to_str())
                .and_then(|n| n.parse().ok())
                .unwrap_or(0)
        }

        fn copy_all(from: &Path, to: &Path) -> std::io::Result<()> {
            std::fs::create_dir_all(to)?;
            for e in std::fs::read_dir(from)? {
                let e = e?;
                let (src, dst) = (e.path(), to.join(e.file_name()));
                let ty = e.file_type()?;
                if ty.is_symlink() {
                    std::os::unix::fs::symlink(std::fs::read_link(&src)?, &dst)?;
                } else if ty.is_dir() {
                    copy_all(&src, &dst)?;
                } else {
                    std::fs::copy(&src, &dst)?;
                }
            }
            Ok(())
        }

        fn put(p: &Path, bytes: &[u8]) {
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(p)).is_ok());
            assert!(std::fs::write(p, bytes).is_ok());
        }

        fn link(target: &Path, at: &Path) {
            assert!(std::fs::create_dir_all(at.parent().unwrap_or(at)).is_ok());
            assert!(std::os::unix::fs::symlink(target, at).is_ok());
        }

        fn initramfs(k: &str) -> Vec<u8> {
            format!("initramfs {k}").into_bytes()
        }

        /// The kernel files of kernel `k` in `dir`.
        fn kernel_files(dir: &Path, k: &str) {
            put(&dir.join("vmlinuz-linux"), &image(k));
            put(&dir.join("initramfs-linux.img"), &initramfs(k));
            put(&dir.join("initramfs-linux-fallback.img"), &initramfs(k));
            put(&dir.join("amd-ucode.img"), b"ucode");
        }

        /// A root with kernel `k` installed, named `who`, reaching the
        /// shared parts of the machine through symlinks.
        fn root(world: &World, dir: &Path, k: &str, who: &str) {
            let w = &world.w;
            link(&world.esp(), &dir.join("boot"));
            link(&w.join("vols/2"), &dir.join(".snapshots"));
            link(&world.top(), &dir.join("run/simurvan/btrfs-top"));
            link(&w.join("efivars"), &dir.join("sys/firmware/efi/efivars"));
            put(&dir.join("etc/hostname"), who.as_bytes());
            put(
                &dir.join("etc/fstab"),
                crate::layout::tests::FSTAB.as_bytes(),
            );
            put(&dir.join("etc/snapper/configs/root"), b"SUBVOLUME=\"/\"\n");
            let modules = dir.join("usr/lib/modules").join(k);
            put(&modules.join("pkgbase"), b"linux\n");
            put(&modules.join("modules.dep"), b"");
            kernel_files(&dir.join("var/lib/simurvan/boot"), k);
        }

        fn world(boots: Boots) -> World {
            let t = tempfile::tempdir().expect("temp dir");
            let w = t.path().to_owned();
            let world = World {
                _t: t,
                w: w.clone(),
                id: Cell::new(2),
            };
            for d in ["top", "esp", "efivars", "vols/1", "vols/2"] {
                assert!(std::fs::create_dir_all(w.join(d)).is_ok());
            }
            link(&w.join("vols/1"), &world.top().join("@"));
            link(&w.join("vols/2"), &world.top().join("@snapshots"));
            let old = w.join("vols/1");
            root(&world, &old, K_OLD, "old");
            let seven = w.join("vols/2/7/snapshot");
            root(&world, &seven, K_N, "seven");
            put(
                &seven.join("etc/fstab"),
                crate::layout::tests::FSTAB
                    .replace("subvol=/@\t", "subvolid=256,subvol=/@\t")
                    .as_bytes(),
            );
            put(
                &seven.join("var/lib/simurvan/update/journal"),
                b"version=1\nphase=pacman\npre=6\n",
            );
            let esp = world.esp();
            kernel_files(&esp, K_OLD);
            match boots {
                Boots::SystemdBoot => put(
                    &esp.join("loader/entries/arch.conf"),
                    format!("title   Arch Linux\nlinux   /vmlinuz-linux\ninitrd  /amd-ucode.img\ninitrd  /initramfs-linux.img\noptions {CMDLINE}\n").as_bytes(),
                ),
                Boots::Limine | Boots::LimineFailedTrial => {
                    let files = crate::limine::KernelFiles::arch_linux(Some("amd-ucode.img"));
                    for slot in [crate::limine::SLOT_A, crate::limine::SLOT_B] {
                        assert!(crate::limine::fill_slot(&esp, slot, &esp, &files).is_ok());
                    }
                    let m = Machine {
                        root: old.clone(),
                        exec: Script::default(),
                        arch: crate::Arch::X86_64,
                    };
                    assert!(
                        crate::limine::write_config(&m, &crate::limine::standard(&files, CMDLINE))
                            .is_ok()
                    );
                    if let Boots::LimineFailedTrial = boots {
                        let prev = w.join("prev");
                        kernel_files(&prev, K_PREV);
                        assert!(
                            crate::limine::fill_slot(&esp, crate::limine::SLOT_A, &prev, &files)
                                .is_ok()
                        );
                        let kept = old.join("usr/lib/modules").join(K_PREV);
                        put(&kept.join(crate::modules::KEPT_MARK), b"kept\n");
                        put(&kept.join("modules.dep"), b"");
                        let print = crate::limine::fingerprint(&esp, &files).unwrap_or_default();
                        put(
                            &esp.join(crate::limine::TRIAL_FAILED),
                            format!("booted simurvan-previous-a instead of simurvan-trial\n{print}").as_bytes(),
                        );
                        set_var(&w, "LoaderEntryDefault", crate::limine::Own::PreviousA.menu_id());
                    }
                }
            }
            boot_vol(&old, K_OLD);
            world
        }

        fn var_file(w: &Path, name: &str) -> PathBuf {
            w.join("efivars")
                .join(format!("{name}-{}", crate::limine::LOADER_GUID))
        }

        fn set_var(w: &Path, name: &str, value: &str) {
            let mut b = vec![7u8, 0, 0, 0];
            b.extend(value.encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
            put(&var_file(w, name), &b);
        }

        fn get_var(w: &Path, name: &str) -> Option<String> {
            let b = std::fs::read(var_file(w, name)).ok()?;
            let units: Vec<u16> = b
                .get(4..)?
                .as_chunks::<2>()
                .0
                .iter()
                .map(|c| u16::from_le_bytes(*c))
                .take_while(|&u| u != 0)
                .collect();
            String::from_utf16(&units).ok()
        }

        /// What `/proc` says on a boot of subvolume `dir` with kernel `k`.
        fn boot_vol(dir: &Path, k: &str) {
            let id = vol_id(dir);
            put(
                &dir.join("proc/self/mountinfo"),
                format!(
                    "36 1 0:30 /@ / rw,noatime shared:1 - btrfs /dev/vda2 rw,subvolid={id},subvol=/@\n38 36 0:30 /@snapshots /.snapshots rw shared:3 - btrfs /dev/vda2 rw,subvolid=2,subvol=/@snapshots\n39 36 259:1 / /boot rw,relatime shared:4 - vfat /dev/vda1 rw\n"
                )
                .as_bytes(),
            );
            put(&dir.join("proc/self/status"), b"Uid:\t0\t0\t0\t0\n");
            put(
                &dir.join("proc/sys/kernel/osrelease"),
                format!("{k}\n").as_bytes(),
            );
        }

        /// What the firmware and the boot loader start now: the kernel's
        /// release, the initramfs's, and the root subvolume.
        fn what_boots(world: &World) -> (String, String, PathBuf) {
            let esp = world.esp();
            let default = get_var(&world.w, "LoaderEntryDefault").filter(|d| !d.is_empty());
            let oneshot = get_var(&world.w, "LoaderEntryOneShot").filter(|d| !d.is_empty());
            let (kernel, initrd) =
                if let Ok(text) = std::fs::read_to_string(esp.join(crate::limine::CONFIG)) {
                    let c = crate::limine::Config::parse(&text).expect("Limine reads its config");
                    let e = [oneshot, default]
                        .into_iter()
                        .flatten()
                        .find_map(|t| c.entry_by_id(&t).cloned())
                        .or_else(|| c.entries.first().cloned())
                        .expect("an entry");
                    (e.kernel, e.modules.last().cloned().unwrap_or_default())
                } else {
                    let dir = esp.join("loader/entries");
                    let mut names: Vec<String> = std::fs::read_dir(&dir)
                        .expect("entries")
                        .filter_map(Result::ok)
                        .map(|e| e.file_name().to_string_lossy().into_owned())
                        .collect();
                    names.sort();
                    let pick = default
                        .filter(|d| names.contains(d))
                        .or_else(|| names.first().cloned())
                        .unwrap_or_default();
                    let text = std::fs::read_to_string(dir.join(pick)).expect("entry");
                    let field = |k: &str| {
                        text.lines()
                            .filter_map(|l| l.strip_prefix(k))
                            .map(|v| v.trim().trim_start_matches('/').to_owned())
                            .collect::<Vec<_>>()
                    };
                    (
                        field("linux").first().cloned().unwrap_or_default(),
                        field("initrd").last().cloned().unwrap_or_default(),
                    )
                };
            let k = crate::modules::kernel_version(&esp.join(&kernel))
                .unwrap_or_else(|| format!("unreadable {kernel}"));
            let i = std::fs::read_to_string(esp.join(&initrd))
                .ok()
                .and_then(|s| s.strip_prefix("initramfs ").map(str::to_owned))
                .unwrap_or_else(|| format!("unreadable {initrd}"));
            (k, i, world.vol("@"))
        }

        /// Boot the machine as the disk is now. Panics unless it starts a
        /// kernel with its own initramfs on a root that has that kernel's
        /// modules. Returns the booted machine.
        fn boot<'a>(world: &'a World, when: &str) -> Machine<Sim<'a>> {
            let (k, i, root) = what_boots(world);
            assert_eq!(k, i, "{when}: the kernel and initramfs differ");
            assert!(
                root.join("usr/lib/modules").join(&k).is_dir(),
                "{when}: kernel {k} boots {} ({}), which has no modules for it",
                root.display(),
                std::fs::read_to_string(root.join("etc/hostname")).unwrap_or_default()
            );
            boot_vol(&root, &k);
            Machine {
                root,
                exec: Sim(world),
                arch: crate::Arch::X86_64,
            }
        }

        /// Runs programs on a [`World`].
        struct Sim<'a>(&'a World);

        impl std::fmt::Debug for Sim<'_> {
            fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str("Sim")
            }
        }

        impl Sim<'_> {
            fn at_top(&self, p: &str) -> PathBuf {
                self.0
                    .top()
                    .join(p.trim_start_matches(TOP).trim_start_matches('/'))
            }
            fn run(&self, program: &str, args: &[&str]) -> Result<String, Error> {
                let world = self.0;
                let io = |e: std::io::Error| Error::Invalid(format!("{program}: {e}"));
                match (program, args) {
                    ("mount" | "umount" | "sync" | "chattr", _) => Ok(String::new()),
                    ("findmnt", _) => Ok("/dev/vda1 vfat rw,relatime\n".into()),
                    ("df", _) => Ok("Avail\n9999999999\n".into()),
                    ("btrfs", ["subvolume", "snapshot", src, dst]) => {
                        let (_, vol) = world.new_vol();
                        copy_all(&self.at_top(src), &vol).map_err(io)?;
                        std::os::unix::fs::symlink(&vol, self.at_top(dst))
                            .map_err(io)
                            .map(|()| String::new())
                    }
                    ("btrfs", ["subvolume", "delete", p]) => {
                        let l = self.at_top(p);
                        let vol = std::fs::read_link(&l).map_err(io)?;
                        std::fs::remove_dir_all(&vol).map_err(io)?;
                        std::fs::remove_file(&l).map_err(io).map(|()| String::new())
                    }
                    ("mv", ["--exchange", "--no-target-directory", a, b]) => {
                        let (a, b) = (self.at_top(a), self.at_top(b));
                        let (ta, tb) = (
                            std::fs::read_link(&a).map_err(io)?,
                            std::fs::read_link(&b).map_err(io)?,
                        );
                        std::fs::remove_file(&a).map_err(io)?;
                        std::fs::remove_file(&b).map_err(io)?;
                        std::os::unix::fs::symlink(tb, &a).map_err(io)?;
                        std::os::unix::fs::symlink(ta, &b)
                            .map_err(io)
                            .map(|()| String::new())
                    }
                    ("cp", ["-a", "--reflink=auto", from, to]) => {
                        copy_all(Path::new(from), Path::new(to))
                            .map_err(io)
                            .map(|()| String::new())
                    }
                    ("bootctl", ["set-default", id]) => {
                        if id.is_empty() {
                            let _ = std::fs::remove_file(var_file(&world.w, "LoaderEntryDefault"));
                        } else {
                            set_var(&world.w, "LoaderEntryDefault", id);
                        }
                        Ok(String::new())
                    }
                    _ => Err(Error::Invalid(format!(
                        "the simulated machine has no `{program} {}`",
                        args.join(" ")
                    ))),
                }
            }
        }

        impl Exec for Sim<'_> {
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

        /// Silence the panics that stand for a kill; others print as usual.
        fn quiet_kills() {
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

        /// Run `f`, killed at boundary `at` (none: to the end). Returns the
        /// boundaries passed and whether it was killed.
        fn killed_at<T>(at: Option<usize>, f: impl FnOnce() -> T) -> (Vec<String>, Option<T>) {
            quiet_kills();
            failpoint::count(at);
            let r = std::panic::catch_unwind(std::panic::AssertUnwindSafe(f));
            let seen = failpoint::counted();
            match r {
                Ok(v) => (seen, Some(v)),
                Err(p) if p.downcast_ref::<failpoint::Crash>().is_some() => (seen, None),
                Err(p) => std::panic::resume_unwind(p),
            }
        }

        /// After recovery: no journal or mark left, no fallback armed, and
        /// the subvolumes are the rollback's whole result (`seven` starting
        /// its own kernel, the old root kept) or none of it (`old`, nothing
        /// else, booting as before the rollback: `before`). Returns which.
        fn settled(world: &World, when: &str, before: &str) -> String {
            let m = boot(world, when);
            assert!(
                !m.path(JOURNAL).exists(),
                "{when}: the journal is still there"
            );
            assert!(
                !crate::fallback::is_armed(&m),
                "{when}: the fallback is still armed"
            );
            let who = std::fs::read_to_string(m.path("/etc/hostname")).unwrap_or_default();
            let (k, _, _) = what_boots(world);
            every_way_to_boot_has_its_modules(world, when);
            let names = world.names();
            for name in &names {
                assert!(
                    !world
                        .top()
                        .join(name)
                        .join(MARK.trim_start_matches('/'))
                        .exists(),
                    "{when}: {name} still has the rollback's mark"
                );
            }
            if who == "seven" {
                assert_eq!(k, K_N, "{when}: snapshot 7 does not start its own kernel");
                assert_eq!(names.len(), 3, "{when}: {names:?}");
                let kept = names.iter().find(|n| n.starts_with("@.broken-"));
                assert_eq!(
                    kept.and_then(|n| std::fs::read_to_string(
                        world.top().join(n).join("etc/hostname")
                    )
                    .ok())
                        .as_deref(),
                    Some("old"),
                    "{when}: the old root is not kept ({names:?})"
                );
                assert!(
                    !m.path(crate::journal::PATH).exists(),
                    "{when}: the restored root kept the snapshot's update journal"
                );
            } else {
                assert_eq!(who, "old", "{when}");
                assert_eq!(k, before, "{when}: the old root does not boot as before");
                assert_eq!(names, ["@", "@snapshots"], "{when}");
            }
            who
        }

        /// On Limine, after recovery: each whole slot ("previous" in the
        /// menu) and the slot the removable path's known-good config names
        /// start a kernel the root at `@` has modules for (audit SY-10).
        fn every_way_to_boot_has_its_modules(world: &World, when: &str) {
            let esp = world.esp();
            if !esp.join(crate::limine::CONFIG).is_file() {
                return;
            }
            let root = world.vol("@");
            for slot in [crate::limine::SLOT_A, crate::limine::SLOT_B] {
                if crate::limine::slot_ok(&esp, slot).is_err() {
                    continue;
                }
                let k = crate::modules::kernel_version(&esp.join(slot).join("vmlinuz-linux"))
                    .unwrap_or_else(|| format!("unreadable {slot}"));
                assert!(
                    root.join("usr/lib/modules").join(&k).is_dir(),
                    "{when}: {slot} starts {k}, which the root has no modules for"
                );
            }
            if let Some(slot) = crate::limine::known_good_slot(&esp) {
                assert!(
                    crate::limine::slot_ok(&esp, slot).is_ok(),
                    "{when}: the removable path's config names {slot}, which is not whole"
                );
            }
        }

        /// Recover until done; `cut` kills the first recovery at that
        /// boundary. Every boot in between must be consistent.
        fn recover_after(world: &World, when: &str, cut: Option<usize>) -> Vec<String> {
            let m = boot(world, when);
            let (seen, done) = killed_at(cut, || crate::update::recover(&m));
            if let Some(r) = done {
                assert!(
                    r.as_ref().is_ok_and(|r| !r.reboot),
                    "{when}: recovery failed, or the running kernel has no modules: {r:?}"
                );
            } else {
                let when = format!(
                    "{when}, recovery cut at {}",
                    seen.last().map_or("", String::as_str)
                );
                let m = boot(world, &when);
                let r = crate::update::recover(&m);
                assert!(r.is_ok(), "{when}: {r:?}");
            }
            seen
        }

        fn every_cut(boots: Boots) {
            let world = world(boots);
            let before = what_boots(&world).0;
            let m = Machine {
                root: world.vol("@"),
                exec: Sim(&world),
                arch: crate::Arch::X86_64,
            };
            let (steps, done) = killed_at(None, || run(&m, 7, NOW));
            let done = done.expect("not killed");
            assert!(done.is_ok(), "{boots:?}: {done:?}");
            assert_eq!(
                settled(&world, "after the whole rollback", &before),
                "seven"
            );
            assert!(steps.len() > 10, "{steps:?}");
            let mut outcomes = std::collections::BTreeSet::new();
            for at in 1..=steps.len() {
                let world = self::world(boots);
                let m = Machine {
                    root: world.vol("@"),
                    exec: Sim(&world),
                    arch: crate::Arch::X86_64,
                };
                let (seen, done) = killed_at(Some(at), || run(&m, 7, NOW));
                assert!(done.is_none(), "{boots:?}: not killed at {at}");
                let when = format!(
                    "{boots:?}, rollback cut at {at} ({})",
                    seen.last().map_or("", String::as_str)
                );
                let rec = recover_after(&world, &when, None);
                outcomes.insert(settled(&world, &when, &before));
                // And a recovery that is itself cut off, at each of its
                // boundaries: the next one finishes the job.
                for cut in 1..rec.len() {
                    let world = self::world(boots);
                    let m = Machine {
                        root: world.vol("@"),
                        exec: Sim(&world),
                        arch: crate::Arch::X86_64,
                    };
                    let _ = killed_at(Some(at), || run(&m, 7, NOW));
                    let when = format!("{when}, recovery cut at {cut}");
                    recover_after(&world, &when, Some(cut));
                    settled(&world, &when, &before);
                }
            }
            // Both ends happen: cut before the swap, taken back; after it,
            // finished.
            assert_eq!(outcomes.len(), 2, "{boots:?}: {outcomes:?}");
        }

        #[test]
        fn a_rollback_cut_off_anywhere_boots_and_is_recovered_on_systemd_boot() {
            every_cut(Boots::SystemdBoot);
        }

        #[test]
        fn a_rollback_cut_off_anywhere_boots_and_is_recovered_on_limine() {
            every_cut(Boots::Limine);
        }

        #[test]
        fn a_rollback_cut_off_anywhere_boots_and_is_recovered_after_a_failed_trial() {
            every_cut(Boots::LimineFailedTrial);
        }
    }
}
