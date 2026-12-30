//! `simurvan update`: a pacman upgrade that can always be taken back.
//!
//! ```text
//! lock ─ journal clean? ─ checks ─ health before ─ copy /boot ─ journal
//!   ─ pacman -Sy ─ pre snapshot ─ pacman -Su ─ copy /boot ─ post snapshot
//!                                                     │
//!                nothing changed ◄── unchanged? ──────┤
//!                                                     ▼
//!   pacman failed, post snapshot failed, or a new health problem? ── no ──► keep, prune
//!                                     │ yes
//!                                     ▼
//!   snapper undochange pre..post, changed packages' files from pre, kernel files back into /boot
//! ```
//!
//! `--state-only` ([`Options::state_only`]) is the same update with no
//! pacman: no sync, no download, no transaction; the machine's state facts
//! ([`state::converge`]) are the whole change, between the same two
//! snapshots, with the same health check and undo.
//!
//! Every step is written to the [`journal`] before it starts. If the update
//! is cut off (power loss, a crash, a kill), the journal says how far it
//! got, and [`recover`] (run at boot by `simurvan-update-recover.service`,
//! or by hand with `simurvan update --recover`) finishes it: anything that
//! may have changed the system is undone to the pre snapshot. A new update
//! refuses to start until that has happened.
//!
//! Once pacman has started, no error leaves the system unverified: every
//! later failure either ends in the undo or leaves the journal in a state
//! that recovery undoes.

use crate::journal::{self, Entry, Phase};
use crate::progress;
use crate::{Error, Exec, Machine, boot, fallback, layout, snapper, state};
use std::path::{Path, PathBuf};

/// What the user asked for.
#[derive(Debug, Clone, PartialEq, Eq)]
#[expect(
    clippy::struct_excessive_bools,
    reason = "each is one of the command's own switches"
)]
pub struct Options {
    /// Show what would be upgraded; change nothing.
    pub dry_run: bool,
    /// Answer pacman's questions with their defaults (`--noconfirm`).
    pub yes: bool,
    /// `update.snapshot_before_update` from system.toml.
    pub snapshot: bool,
    /// `update.keep_snapshots` from system.toml: how many updates keep
    /// their snapshots (ADR 0103). `None` deletes none of them and leaves
    /// snapper to clean up to its own limits: a root service with no
    /// usable machine system.toml must not set the machine's retention
    /// (ADR 0096).
    pub keep_snapshots: Option<u32>,
    /// Packages to install, inside the same snapshot pair, health check and
    /// trial boot as an upgrade (`simurvan update --add`). With packages
    /// named, nothing else is upgraded and the machine stays on its Arch
    /// snapshot; the update is refused when an installed package has an
    /// upgrade in those databases, since installing beside it would be a
    /// partial upgrade.
    pub add: Vec<String>,
    /// Only the machine's state facts (ADR 0029), inside the same snapshot
    /// pair, health check and undo, with no pacman at all: nothing synced,
    /// downloaded, installed or upgraded, so no network is needed
    /// (`simurvan update --state-only`). `simurvan-hardware-later` runs it
    /// for a row left for later that has nothing to install, only kernel
    /// arguments, module lines or services (ADR 0045, ADR 0046). With every
    /// fact already true it ends as [`Outcome::UpToDate`], before any
    /// snapshot.
    pub state_only: bool,
}

/// How an update ended.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    /// Dry run: the packages that would be upgraded (`name old -> new`).
    Pending(Vec<String>),
    /// Nothing to upgrade.
    UpToDate,
    /// pacman ran and changed nothing (declined, or failed before changing
    /// anything); `pacman_code` is its exit code. The pair `pre`/`post` it
    /// took holds nothing new and is deleted again, so updates with nothing
    /// to do pile up no snapshots (audit SY-13); a deletion that failed is
    /// in `warnings`, with the boot default left on the fallback, if it was.
    Unchanged {
        pre: u32,
        post: u32,
        pacman_code: i32,
        warnings: Vec<String>,
        /// State facts that could not be made true and were left as they
        /// were ([`state::Converged::skipped`]): none can stop the next
        /// boot, each is tried again (ADR 0131).
        skipped: Vec<String>,
    },
    /// Upgraded and healthy. `reboot` is set when the running kernel's
    /// modules are gone, so a reboot is needed to load modules again.
    /// `warnings` never mean the system is unhealthy: problems that were
    /// already there before the update, or housekeeping that failed.
    Updated {
        pre: u32,
        post: u32,
        reboot: bool,
        warnings: Vec<String>,
        /// What the machine's state facts changed (ADR 0029), one line each.
        state: Vec<String>,
        /// State facts that could not be made true and were left as they
        /// were, one line each with why ([`state::Converged::skipped`]):
        /// none can stop the next boot, the update is kept, and each is
        /// tried again at the next update and boot (ADR 0131).
        skipped: Vec<String>,
        /// Kernels held back (ADR 0068 decision 3, ADR 0073): the whole
        /// upgrade would have left each without a module the hardware plan
        /// builds with DKMS, so it was undone and made again without that
        /// kernel and its headers (`pacman --ignore`); everything else is
        /// updated. Each as the first try left it. The hardware record
        /// keeps them ([`crate::hardware_rows::record_held`]).
        held: Vec<crate::dkms::Gap>,
    },
    /// Upgraded without snapshots (the user turned them off).
    UpdatedUnprotected { reboot: bool, problems: Vec<String> },
    /// The upgrade failed or broke the system and was undone in place.
    /// `post` is missing when the post snapshot could not be taken.
    /// `held`: the kernels it would have left without a module the hardware
    /// plan builds with DKMS (ADR 0068 decision 3), each as the update left
    /// it before the undo, when those were its only reasons. A whole upgrade
    /// is then made again without them ([`Outcome::Updated::held`]); this
    /// outcome stays only when that cannot help: an update that adds
    /// packages, one with nothing else to update (the record then keeps the
    /// held kernels), or a second try undone for its own `reasons`.
    /// `warnings`: what the undo could not tidy (the boot default left on
    /// the fallback, a progress record not written); the system is as it
    /// was all the same.
    Undone {
        pre: u32,
        post: Option<u32>,
        reasons: Vec<String>,
        held: Vec<crate::dkms::Gap>,
        warnings: Vec<String>,
    },
}

/// What [`recover`] found and did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Recovered {
    /// No update was left unfinished.
    Nothing,
    /// The update stopped before pacman ran; nothing to undo.
    Closed { phase: String },
    /// The update had already been verified healthy; it is kept.
    Kept { pre: u32, post: u32 },
    /// The update was undone back to snapshot `pre`.
    Undone { pre: u32 },
    /// The unfinished journal was written on another root (subvolume
    /// `root`): it came with the snapshot this root was restored from.
    /// Closed; nothing undone (audit SY-2, ADR 0095).
    AnotherRoot { phase: String, root: u64 },
}

/// [`recover`]'s result.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Recovery {
    pub action: Recovered,
    /// A rollback that was cut off, finished or taken back first
    /// ([`crate::rollback::recover`], ADR 0094).
    pub rollback: Option<crate::rollback::Resumed>,
    /// The running kernel no longer matches the modules on disk (the
    /// machine booted the fallback kernel, or the undone update's): reboot.
    pub reboot: bool,
}

const DESCRIPTION: &str = snapper::UPDATE;
/// The directory of the update lock: root's own, which nobody else can
/// write, so no other user can take the lock first and hold off every
/// update and rollback. `/run/lock` is world-writable on some systems
/// (audit SY-22), and `/run/simurvan` itself is not private (the
/// greeter's directories are in it).
const LOCK_DIR: &str = "/run/simurvan/lock";
/// The update lock, held with `flock` for a whole update, recovery,
/// rollback or boot loader move ([`lock`]).
const LOCK: &str = "/run/simurvan/lock/update";
pub(crate) const PACMAN_LOCK: &str = "/var/lib/pacman/db.lck";
/// Below this much free space on `/` an update is refused: snapshots,
/// pacman's cache and the undo all need room.
pub const MIN_FREE_BYTES: u64 = 1 << 30;

/// Run an update.
///
/// # Errors
///
/// Fails before changing anything when the user is not root, another update
/// or pacman is running, an earlier update was left unfinished, the layout
/// is wrong, or there is too little free space. Fails after pacman only when
/// the automatic undo fails too; the journal then makes the next boot try
/// again, and the message names the snapshot to roll back to.
pub fn run<E: Exec>(m: &Machine<E>, opts: &Options) -> Result<Outcome, Error> {
    if opts.dry_run {
        if opts.snapshot {
            layout::check(m)?;
        }
        return pending(m);
    }
    if !m.is_root() {
        return Err(Error::NotRoot);
    }
    let _lock = lock(m)?;
    crate::sweep_stale_temps(m);
    ready(m)?;
    if opts.state_only && !state_differs(m, opts)? {
        // A fact written down as skipped that holds now (the admin made it
        // true, or took it over) waits for nothing any more. The base
        // packages are not looked at without pacman: their record, its
        // attempts and its last error stay for the next full update (ADR
        // 0131, ADR 0222).
        let _ = state::forget_settled(m, state::Scope::NoPacman);
        return Ok(Outcome::UpToDate);
    }

    if !opts.snapshot {
        // Said like the protected update (review on #397): the sync, the
        // download a package at a time, then the install.
        progress::step(&progress::Step::Sync);
        sync_for(m, &opts.add, false)?;
        let base = base_additions(m, opts);
        let watch = watch_download(m, &opts.add, &base);
        let fetched = download(m, &opts.add, &base);
        drop(watch);
        fetched?;
        let installs = incoming(m, &opts.add, &base)?;
        let transaction = transaction(opts, &base);
        let pacman_args: Vec<&str> = transaction.iter().map(String::as_str).collect();
        return unprotected(m, &pacman_args, &installs);
    }

    layout::check(m)?;
    if !journal::filter_installed(m) {
        return Err(Error::Layout(format!(
            "{} must contain the line {}: without it snapper would undo the update journal along with the update. Reinstall the package: sudo pacman -S simurvan",
            journal::FILTER,
            journal::FILTER_LINE
        )));
    }
    check_space(m)?;
    check_boot(m)?;
    // Package files inside app data's own subvolume (a unit a package took
    // over since the last boot) are in no snapshot: the pre snapshot must
    // hold every file an undo puts back (ADR 0260).
    crate::appdata::refuse_update(m)?;
    // The databases before anything is changed: a repository that cannot
    // be reached, or is half way through publishing (database and signature
    // from different moments), stops the update here, with nothing to undo.
    // Then -Su upgrades from exactly these databases.
    // A state-only update has no transaction: none of this.
    let (installs, base) = if opts.state_only {
        (Vec::new(), Vec::new())
    } else {
        progress::step(&progress::Step::Sync);
        sync_for(m, &opts.add, true)?;
        // The base packages a fresh install has and this machine lacks
        // (ADR 0222), from the databases just synced: in the upgrade's own
        // transaction, never beside it.
        let base = base_additions(m, opts);
        // Every package before the snapshot: a download that fails (a cache
        // without a signature and the archive down too) stops here, with no
        // snapshot to clean up and nothing changed (ADR 0019).
        let watch = watch_download(m, &opts.add, &base);
        let fetched = download(m, &opts.add, &base);
        drop(watch);
        fetched?;
        // What the transaction installs, while nothing has changed yet: a
        // kept kernel directory of a release that comes back is moved out
        // of pacman's way just before it runs (modules::stash_for).
        (incoming(m, &opts.add, &base)?, base)
    };
    let transaction = transaction(opts, &base);
    let pacman_args: Vec<&str> = transaction.iter().map(String::as_str).collect();
    // A fallback left armed by an update that did finish: take it off.
    fallback::disarm(m)?;
    // A copy of the Limine config left by an update that already ended is
    // not this update's to put back; one that cannot be removed stops the
    // update here, before the snapshot (audit SYS-17).
    state::forget(m)?;
    let desktop = present_desktop(m);
    let before = health(m, &desktop);
    // The modules the hardware plan builds with DKMS whose packages are in
    // before this update (ADR 0068 decision 3): only these can hold a
    // kernel back. A module this update brings for the first time and
    // cannot build took nothing away: its row is said to wait instead.
    let had = dkms_modules(m);
    let pass = Pass {
        opts,
        args: &pacman_args,
        installs: &installs,
        before: &before,
        desktop: &desktop,
        had: &had,
        held_back: &[],
    };
    // From the journal's first line to the verdict, Ctrl+C, SIGTERM and a
    // hangup are held (ADR 0120, ADR 0154): before pacman they stop the update cleanly,
    // after it the update is carried to its verdict in this run.
    let ctrl_c = crate::interrupt::hold();
    progress::step(&progress::Step::Snapshot);
    let upgrade = opts.add.is_empty() && !opts.state_only;
    let done = protect(m, &pass).and_then(|first| match &first {
        // A held-back retry is a second transaction: not after a Ctrl+C
        // or a hangup.
        Outcome::Undone { held, .. }
            if upgrade && !held.is_empty() && m.exec.interrupted().is_none() =>
        {
            let held = held.clone();
            held_back(m, &pass, first, held)
        }
        _ => Ok(first),
    });
    drop(ctrl_c);
    let stopped =
        matches!(&done, Err(Error::Failed { program, code: None, .. }) if program == STOPPED);
    if let Some(sig) = m.exec.interrupted()
        && !stopped
    {
        crate::warn(&format!(
            "simurvan: {} came while the system was being changed: the update was carried to its end and checked first, never cut off half way (ADR 0120)",
            crate::interrupt::name(sig)
        ));
    }
    done
}

/// The program an update stopped by Ctrl+C, SIGTERM or a hangup before
/// pacman started fails as ([`Error::Failed`] with no exit code): nothing
/// was changed, and nothing more is said about the signal.
const STOPPED: &str = "simurvan update";

/// The upgrade again after `first` was undone because the modules of
/// `held` did not build (ADR 0073): only those kernels and their headers
/// are left as they are (`pacman --ignore`), everything else goes in.
fn held_back<E: Exec>(
    m: &Machine<E>,
    pass: &Pass<'_>,
    first: Outcome,
    held: Vec<crate::dkms::Gap>,
) -> Result<Outcome, Error> {
    let ignore = held_packages(&held);
    crate::warn(&format!(
        "simurvan: {}; updating everything else, {} held back",
        held.iter()
            .map(crate::dkms::Gap::text)
            .collect::<Vec<_>>()
            .join("; "),
        ignore
    ));
    state::forget(m)?;
    let mut args: Vec<&str> = pass.args.to_vec();
    args.extend(["--ignore", ignore.as_str()]);
    progress::hold_back(&ignore);
    let second = protect(
        m,
        &Pass {
            args: &args,
            held_back: &held,
            ..*pass
        },
    )?;
    Ok(match second {
        Outcome::Updated { .. } => second,
        // Nothing else to update: the held kernels are all there was. The
        // record keeps them, as a kept update would.
        Outcome::Unchanged {
            warnings: second, ..
        } => {
            if let Err(e) = crate::hardware_rows::record_held(&m.path("/"), &held) {
                crate::warn(&format!("simurvan: {e}"));
            }
            match first {
                Outcome::Undone {
                    pre,
                    post,
                    reasons,
                    held,
                    mut warnings,
                } => {
                    warnings.extend(second);
                    Outcome::Undone {
                        pre,
                        post,
                        reasons,
                        held,
                        warnings,
                    }
                }
                other => other,
            }
        }
        Outcome::Undone {
            pre,
            post,
            reasons,
            warnings,
            ..
        } => Outcome::Undone {
            pre,
            post,
            reasons,
            held,
            warnings,
        },
        other => other,
    })
}

/// The packages `--ignore` holds back for `held`: each kernel's package
/// and its headers', comma separated, each once.
fn held_packages(held: &[crate::dkms::Gap]) -> String {
    held.iter()
        .flat_map(|g| [g.kernel.pkgbase.clone(), g.kernel.headers()])
        .collect::<std::collections::BTreeSet<_>>()
        .into_iter()
        .collect::<Vec<_>>()
        .join(",")
}

/// One protected pass of an update: what [`protect`] needs.
struct Pass<'a> {
    opts: &'a Options,
    args: &'a [&'a str],
    installs: &'a [(String, PathBuf)],
    before: &'a [Problem],
    desktop: &'a [String],
    had: &'a [String],
    held_back: &'a [crate::dkms::Gap],
}

/// The update's transaction inside its own snapshot pair, journal and
/// fallback, then [`settle`].
fn protect<E: Exec>(m: &Machine<E>, p: &Pass<'_>) -> Result<Outcome, Error> {
    let Pass {
        opts,
        args: pacman_args,
        installs,
        before,
        desktop,
        had,
        held_back,
    } = *p;
    boot::backup(m)?;

    let mut j = Entry {
        started: crate::now_unix(),
        phase: Phase::Started,
        desktop: desktop.to_vec(),
        known: before.iter().map(|p| p.key.clone()).collect(),
        root: None,
        boot: this_boot(m),
    };
    journal::write(m, &j)?;
    let pre = match snapper::create_pre(&m.exec, DESCRIPTION) {
        Ok(pre) => pre,
        Err(e) => {
            finish(m, &mut j, &format!("stopped: no pre snapshot ({e})"));
            return Err(e);
        }
    };
    j.phase = Phase::PreTaken { pre };
    record_before_pacman(m, &mut j, pre)?;
    // If pacman dies half way through /boot, the next boot must still start:
    // boot the kernel from before the update until it is over.
    if let Err(e) = fallback::arm(m) {
        let _ = fallback::disarm(m);
        finish(
            m,
            &mut j,
            &format!("stopped: could not set up the fallback boot entry ({e})"),
        );
        warn_lone_pre(m, pre);
        return Err(e);
    }
    // The last point where nothing has changed: a Ctrl+C, SIGTERM or
    // hangup held since the journal's first line (`run`) stops the update
    // here (ADR 0120, ADR 0154).
    if let Some(sig) = m.exec.interrupted() {
        let why = format!(
            "stopped by {} before pacman started; nothing was changed",
            crate::interrupt::name(sig)
        );
        return Err(Error::Failed {
            program: STOPPED.into(),
            code: None,
            stderr: stop_before_pacman(m, &mut j, pre, why),
        });
    }
    // A pacman started by someone else since the checks (`ready`): the
    // update's own would fail on its lock, and its undo would then run
    // underneath that pacman (audit RX-SY-2). Stopped here instead. Its
    // lock is what the update's pacman would fail on; a pacman that holds
    // none (`pacman -Q`, or one in a container) is no reason to stop
    // (audit RV-SYS-4).
    if m.path(PACMAN_LOCK).exists() {
        return Err(Error::Busy(stop_before_pacman(
            m,
            &mut j,
            pre,
            "another pacman started while the update got ready, so it stopped before its own; nothing was changed. Update again when that pacman is done".into(),
        )));
    }
    j.phase = Phase::Pacman { pre };
    record_before_pacman(m, &mut j, pre)?;

    // snap-pac would take its own pre/post pair inside ours; this pair
    // already covers the whole transaction, so skip it (snap-pac reads
    // SNAP_PAC_SKIP).
    let mut skip_snap_pac = vec!["SNAP_PAC_SKIP=y", "pacman"];
    skip_snap_pac.extend(pacman_args);
    // State only: no pacman; the facts below are the whole change.
    // Watched from pacman to the end of the state facts (review on #397):
    // the base packages they install or remove are ticked too.
    let watch = install_watch(m);
    let code = if opts.state_only {
        0
    } else {
        pacman_with_kept(m, &mut j, pre, &skip_snap_pac, installs)?
    };

    let settled = settle(
        m,
        &mut j,
        Settle {
            pre,
            code,
            keep: opts.keep_snapshots,
            before,
            upgrade: opts.add.is_empty() && !opts.state_only,
            scope: if opts.state_only {
                state::Scope::NoPacman
            } else {
                state::Scope::Synced
            },
            had,
            held_back,
        },
    );
    drop(watch);
    settled
}

/// End the update at its last point before pacman, where nothing has
/// changed: the fallback off, the journal finished as stopped for `why`,
/// then the lone pre snapshot deleted. Returns `why`, with the command to
/// delete the snapshot when that failed.
fn stop_before_pacman<E: Exec>(m: &Machine<E>, j: &mut Entry, pre: u32, mut why: String) -> String {
    let _ = fallback::disarm(m);
    finish(m, j, &format!("stopped: {why}"));
    if let Some(how) = delete_lone_pre(m, pre) {
        why.push_str("; ");
        why.push_str(&how);
    }
    why
}

/// Delete the pre snapshot of an update that ended before pacman, once its
/// journal is finished, as for an update that changed nothing: it holds
/// nothing anyone needs, and left behind it would count as an update when
/// old ones are pruned (audit RX-SY-8). Returns how to delete it by hand
/// when that failed.
fn delete_lone_pre<E: Exec>(m: &Machine<E>, pre: u32) -> Option<String> {
    snapper::delete(&m.exec, &[pre]).err().map(|e| {
        format!("snapshot {pre} could not be deleted ({e}): `sudo snapper -c root delete {pre}`")
    })
}

/// [`delete_lone_pre`] where the update ends with another error: a failed
/// delete is a warning.
fn warn_lone_pre<E: Exec>(m: &Machine<E>, pre: u32) {
    if let Some(how) = delete_lone_pre(m, pre) {
        crate::warn(&format!("simurvan: {how}"));
    }
}

/// For `--state-only`: whether a state fact differs, so there is something
/// to change. The facts change only inside a snapshot pair (an update
/// without one never converges them).
///
/// # Errors
///
/// With packages to add, or with snapshots off; nothing is changed then.
fn state_differs<E: Exec>(m: &Machine<E>, opts: &Options) -> Result<bool, Error> {
    if !opts.add.is_empty() {
        return Err(Error::Invalid(
            "--state-only installs nothing; it cannot be given packages to add".into(),
        ));
    }
    if !opts.snapshot {
        return Err(Error::Invalid(
            "the machine's state changes only between two snapshots, and update.snapshot_before_update is off in system.toml".into(),
        ));
    }
    // The base packages are not this update's to bring: it runs no pacman.
    Ok(state::check_in(m, state::Scope::NoPacman)
        .iter()
        .any(|r| matches!(r.status, state::Status::Differs(_))))
}

/// pacman for the protected update, with the kept kernel directories of
/// releases it installs again out of its way (see
/// [`crate::modules::stash_for`]). On an error nothing was changed: the
/// fallback is off, the journal says why, and the pre snapshot `pre` is
/// deleted.
fn pacman_with_kept<E: Exec>(
    m: &Machine<E>,
    j: &mut Entry,
    pre: u32,
    args: &[&str],
    installs: &[(String, PathBuf)],
) -> Result<i32, Error> {
    if let Err(e) = crate::modules::stash_for(m, installs) {
        let _ = crate::modules::unstash(m);
        let _ = fallback::disarm(m);
        finish(
            m,
            j,
            &format!("stopped: could not move a kept kernel's modules aside ({e})"),
        );
        warn_lone_pre(m, pre);
        return Err(e);
    }
    // The install is watched by the caller, through the state facts after
    // it (review on #397); from here on the update checks.
    let ran = m.exec.live("env", args);
    progress::step(&progress::Step::Check);
    // Before anything reads the result: a kept directory pacman did not
    // replace goes back where it was (the undo, if one follows, starts
    // from the system as pacman left it, kept modules in place).
    let unstashed = crate::modules::unstash(m);
    let code = match ran {
        Ok(code) => code,
        Err(e) => {
            // pacman never started, so nothing changed.
            let _ = fallback::disarm(m);
            finish(m, j, &format!("stopped: pacman did not start ({e})"));
            warn_lone_pre(m, pre);
            return Err(e);
        }
    };
    if let Err(e) = unstashed {
        crate::warn(&format!(
            "simurvan: a kept kernel's modules are still in {} ({e}); the next update, or the next blessed boot, puts them back",
            crate::modules::STASH
        ));
    }
    Ok(code)
}

/// Record the phase `j` reached before pacman starts. When that write
/// fails, nothing has changed but the pre snapshot: the update ends there as
/// when arming the fallback fails, with the fallback off and the journal
/// finished, so the next update does not refuse over a run that changed
/// nothing (audit SYS-19), and the pre snapshot `pre` deleted. A fallback
/// that cannot be taken off now is taken off by the next update or boot
/// (recovery), and the journal says so.
fn record_before_pacman<E: Exec>(m: &Machine<E>, j: &mut Entry, pre: u32) -> Result<(), Error> {
    let Err(e) = journal::write(m, j) else {
        return Ok(());
    };
    let reached = j.phase.to_string();
    let left = fallback::disarm(m).err().map_or_else(String::new, |d| {
        format!("; the fallback boot entry is still the default ({d}), the next update or boot takes it off")
    });
    finish(
        m,
        j,
        &format!("stopped: could not record that the update reached {reached} ({e}){left}"),
    );
    warn_lone_pre(m, pre);
    Err(e)
}

/// Nothing in the way of an update: no unfinished one, no pacman running;
/// kept modules an earlier update stopped short of putting back are back.
fn ready<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    settle_dead_update(m)?;
    refuse_unfinished(m)?;
    // Kept modules an update stopped short of putting back (a crash
    // between pacman and the step after it).
    crate::modules::unstash(m)?;
    Ok(())
}

/// The update lock for a package change made outside `simurvan update`
/// (`simurvan apps remove`, and the package `simurvan apps add` takes out
/// before its update): held while the returned [`Lock`] lives, so no
/// update, recovery or rollback can run its checks, undo or restore
/// beside the change, and taken only when none was left unfinished. Never
/// waited for: a held lock is refused at once.
///
/// # Errors
///
/// [`Error::Busy`] when an update, rollback or boot change holds the lock,
/// an update or rollback was cut off and waits for `--recover`, a finished
/// rollback waits for the restart, or pacman is running. Nothing has been
/// changed then.
pub fn lock_for_change<E: Exec>(m: &Machine<E>) -> Result<Lock, Error> {
    let held = lock(m)?;
    refuse_unfinished(m)?;
    Ok(held)
}

/// How old a pacman lock no process holds must be before it is said as
/// one a stopped pacman left (ADR 0368): libalpm makes the file and holds
/// it open in one call, so an unheld one this old is no starting pacman's.
/// It is never removed here: a removal by name could take the lock of a
/// pacman that made it again meanwhile (review on #426).
const STALE_PACMAN_LOCK: std::time::Duration = std::time::Duration::from_secs(30);

/// Settle an update that was killed or hung up and stopped (ADR 0368):
/// its journal is unfinished, yet the update lock this run holds was free,
/// so no process of it is left. What `simurvan update --recover` does at
/// boot is done here, so the update never says that one is running or
/// waits for a restart over it: closed when it stopped before pacman, kept
/// when it was checked, undone back to its pre snapshot otherwise. A
/// pacman still running is waited for (`Busy`, said as pacman's); an undo
/// that left the running kernel without its modules asks for the restart.
///
/// # Errors
///
/// As [`recover_journal`], and `Busy` when the restart is needed first.
fn settle_dead_update<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    // An undo here that left the running kernel without its modules is
    // asked to be restarted until it is: the mark is in /run, gone at the
    // next boot (Greptile on #426).
    if m.path(RESTART_FIRST).exists() {
        return Err(restart_first());
    }
    // A rollback cut off first decides which root this is: left to
    // refuse_unfinished, which says how to finish it.
    if crate::rollback::pending(m) || crate::rollback::reboot_pending(m).is_some() {
        return Ok(());
    }
    let Some(j) = read_journal(m)? else {
        return Ok(());
    };
    if j.phase.is_finished() {
        return Ok(());
    }
    if pacman_lock_held(m) {
        return Err(Error::Busy(
            "pacman is running; update again when it is done".into(),
        ));
    }
    let at = j.phase.to_string();
    let _held = crate::interrupt::hold();
    let done = recover_journal(m)?;
    // As `recover`: the normal boot entry is the default again, now, not
    // only once this update reaches its own disarm (Greptile on #426).
    if done != Recovered::Nothing {
        fallback::disarm(m)?;
    }
    let what = match &done {
        Recovered::Nothing => return Ok(()),
        Recovered::Closed { .. } | Recovered::AnotherRoot { .. } => {
            "it had changed nothing and was closed".to_owned()
        }
        Recovered::Kept { pre, post } => {
            format!("it had finished and is kept (snapshots {pre}..{post})")
        }
        Recovered::Undone { pre } => format!("it was undone back to snapshot {pre}"),
    };
    crate::warn(&format!(
        "simurvan: an earlier update was stopped at {at} and is not running; {what}"
    ));
    if matches!(done, Recovered::Undone { .. }) && modules_missing(m) {
        if let Err(e) = crate::write_atomic(&m.path(RESTART_FIRST), b"undone\n") {
            crate::warn(&format!(
                "simurvan: could not note the restart needed ({e})"
            ));
        }
        return Err(restart_first());
    }
    Ok(())
}

/// Written when [`settle_dead_update`] undid an update and the running
/// kernel lost its modules: every update waits for the restart. In `/run`,
/// so the restart itself clears it.
const RESTART_FIRST: &str = "/run/simurvan/update-restart";

fn restart_first() -> Error {
    Error::Busy(
        "An earlier update was stopped half way and has been undone; your system is as it was. Restart the computer, then update again".into(),
    )
}

/// [`Error::Busy`] while an update or rollback is unfinished, a rollback
/// waits for the restart, or pacman holds its lock. Reads only.
fn refuse_unfinished<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    // The old root still runs after a rollback until the reboot (audit
    // SY-9): said here, not left to the layout check it happens to fail.
    crate::rollback::refuse_if_reboot_pending(m)?;
    if crate::rollback::pending(m) {
        return Err(Error::Busy(
            "a rollback was cut off before it finished. Run `sudo simurvan update --recover` first"
                .into(),
        ));
    }
    if let Some(j) = read_journal(m)?
        && !j.phase.is_finished()
    {
        return Err(Error::Busy(format!(
            "an earlier update did not finish (it stopped at: {}). Run `sudo simurvan update --recover` first",
            j.phase
        )));
    }
    // pacman first: a running one works on /usr/lib/modules, where the
    // kept modules below go back (audit SYS-20). A pacman that changes
    // anything holds its lock the whole time ([`pacman_lock_held`]); one
    // that holds none (`pacman -Q`) changes nothing (audit RV-SYS-4).
    if let Ok(md) = std::fs::metadata(m.path(PACMAN_LOCK)) {
        let old = md
            .modified()
            .ok()
            .and_then(|t| t.elapsed().ok())
            .is_some_and(|age| age >= STALE_PACMAN_LOCK);
        return Err(Error::Busy(if old && !pacman_lock_held(m) {
            format!(
                "no pacman is running, but one that was stopped left {PACMAN_LOCK} behind; nothing was changed. Remove it with `sudo rm {PACMAN_LOCK}`, then update again"
            )
        } else {
            "pacman is running; update again when it is done".to_owned()
        }));
    }
    Ok(())
}

/// Tries to sync pacman's databases before giving up.
const SYNC_ATTEMPTS: u32 = 3;
/// Seconds between those tries: a publish of the simurvan repository
/// replaces its database and signature within this.
const SYNC_RETRY_SECS: u64 = 20;

fn pause(secs: u64) {
    #[cfg(not(test))]
    std::thread::sleep(std::time::Duration::from_secs(secs));
    #[cfg(test)]
    let _ = secs;
}

/// `pacman -Sy`, tried again a little later when it fails.
///
/// # Errors
///
/// Fails when every try fails; nothing has been changed then.
fn sync_once<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let mut code = 0;
    for attempt in 1..=SYNC_ATTEMPTS {
        code = m.exec.live("pacman", &["-Sy"])?;
        if code == 0 {
            return Ok(());
        }
        // No network: said at once, never after the retries' wait.
        if offline(m) {
            return Err(connection_lost());
        }
        if attempt < SYNC_ATTEMPTS {
            crate::warn(&format!(
                "simurvan: could not sync the package databases; trying again in {SYNC_RETRY_SECS}s ({attempt}/{SYNC_ATTEMPTS})"
            ));
            pause(SYNC_RETRY_SECS);
        }
    }
    Err(Error::Failed {
        program: "pacman".into(),
        code: Some(code),
        stderr: "could not download the package databases: a repository is unreachable, or is being published right now and its database and signature do not match yet. Nothing was changed; try again in a few minutes".into(),
    })
}

/// Whether `NetworkManager` says the internet is not reached (ADR 0368):
/// its `Connectivity` is none, a captive portal or limited (1, 2, 3).
/// Unknown (0), no `NetworkManager` or no answer proves nothing: false, and
/// the failure is said as the repository's.
fn offline<E: Exec>(m: &Machine<E>) -> bool {
    m.exec
        .output(
            "busctl",
            &[
                "get-property",
                "org.freedesktop.NetworkManager",
                "/org/freedesktop/NetworkManager",
                "org.freedesktop.NetworkManager",
                "Connectivity",
            ],
        )
        .is_ok_and(|a| matches!(a.trim(), "u 1" | "u 2" | "u 3"))
}

/// The line a lost connection is said with: every package is fetched
/// before the pre snapshot (ADR 0019), so nothing was changed, and the
/// update is safe to run again.
fn connection_lost() -> Error {
    Error::Offline(
        "Connection lost — nothing was changed. Update again once you are back online".into(),
    )
}

/// The package that names the day of Arch this machine follows (ADR 0012).
/// Downloads a transaction's packages first, from the package caches and,
/// if one fails (a signature missing on a live mirror), again from the
/// archive alone (ADR 0019). Shipped by the simurvan package.
pub const PACMAN_FETCH: &str = "/usr/share/simurvan/bin/pacman-fetch";

/// The base packages a whole upgrade installs with it (ADR 0222): those a
/// fresh install has, this machine lacks and never removed on purpose,
/// and the synced repositories offer. None for `--add` (its rule against a
/// partial upgrade stands; the `packages` fact brings them right after
/// its transaction) and `--state-only`.
fn base_additions<E: Exec>(m: &Machine<E>, opts: &Options) -> Vec<String> {
    if opts.add.is_empty() && !opts.state_only {
        let base = crate::baseline::packages_to_add(m);
        // Written down before the transaction, so what it brings counts as
        // Simurvan's and may leave again with the base set (ADR 0223).
        if let Err(e) = crate::baseline::intend(m, &base) {
            crate::warn(&format!("simurvan: {e}"));
        }
        base
    } else {
        Vec::new()
    }
}

/// pacman's sync arguments for the transaction: `-Su` for an upgrade,
/// with `--needed BASE...` when the machine lacks base packages a fresh
/// install has (ADR 0222); `-S --needed PKG...` for packages added on the
/// current snapshot.
fn transaction(opts: &Options, base: &[String]) -> Vec<String> {
    let mut args: Vec<String> = if opts.add.is_empty() {
        let mut a = vec!["-Su".to_owned()];
        if !base.is_empty() {
            a.push("--needed".into());
            a.extend(base.iter().cloned());
        }
        a
    } else {
        ["-S", "--needed"]
            .into_iter()
            .map(str::to_owned)
            .chain(opts.add.iter().cloned())
            .collect()
    };
    if opts.yes {
        args.push("--noconfirm".into());
    }
    args
}

/// The transaction's arguments without `-S`, for `pacman-fetch` and
/// `pacman -Sp`: `-u` (with `--needed BASE...`), or `--needed PKG...`.
fn targets<'a>(add: &'a [String], base: &'a [String]) -> Vec<&'a str> {
    if add.is_empty() {
        let mut t = vec!["-u"];
        if !base.is_empty() {
            t.push("--needed");
            t.extend(base.iter().map(String::as_str));
        }
        t
    } else {
        std::iter::once("--needed")
            .chain(add.iter().map(String::as_str))
            .collect()
    }
}

/// Sync before the transaction. An upgrade may move the machine to a newer
/// Arch snapshot ([`sync_databases`], in a snapshot pair of its own when
/// `snapshot`); packages added on their own keep it where it is, and only
/// when nothing installed is behind those databases.
///
/// # Errors
///
/// Fails when the databases cannot be synced, or when an installed package
/// has an upgrade and packages were named to add; nothing is changed then.
pub(crate) fn sync_for<E: Exec>(
    m: &Machine<E>,
    add: &[String],
    snapshot: bool,
) -> Result<(), Error> {
    if add.is_empty() {
        return sync_databases(m, snapshot);
    }
    sync_once(m)?;
    // pacman -Qu exits 1, printing nothing, when nothing has an upgrade.
    // Any other failure (a database it cannot open) says nothing about what
    // is behind, so it never lets the packages through (audit SYS-10).
    let behind = match m.exec.output("pacman", &["-Qqu"]) {
        Ok(out) => out,
        Err(Error::Failed {
            code: Some(1),
            stderr,
            ..
        }) if stderr.trim().is_empty() => String::new(),
        Err(e) => return Err(e),
    };
    let behind: Vec<&str> = behind
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .collect();
    if behind.is_empty() {
        return Ok(());
    }
    Err(Error::Busy(format!(
        "{} installed package(s) have upgrades ({}); installing {} now would be a partial upgrade. Run `sudo simurvan update` first",
        behind.len(),
        behind.join(" "),
        add.join(" ")
    )))
}

/// Download what `pacman -Su` will install, before anything changes
/// (ADR 0019). Without [`PACMAN_FETCH`] pacman downloads as it installs,
/// and a package cache missing a signature stops the transaction half way
/// instead of here; that is said ([`missing_fetch_warning`]), so a
/// packaging mistake cannot turn ADR 0019 off without a word (audit SY-21).
fn download<E: Exec>(m: &Machine<E>, add: &[String], base: &[String]) -> Result<(), Error> {
    if !m.path(PACMAN_FETCH).exists() {
        crate::warn(&format!("simurvan: warning: {}", missing_fetch_warning()));
        return Ok(());
    }
    let code = m.exec.live(PACMAN_FETCH, &targets(add, base))?;
    if code != 0 && offline(m) {
        return Err(connection_lost());
    }
    if code != 0 {
        return Err(Error::Failed {
            program: PACMAN_FETCH.into(),
            code: Some(code),
            // pacman-fetch says which above: a refused transaction is also
            // how a kernel waits for its NVIDIA modules (ADR 0043).
            stderr: "the packages could not be downloaded, from the package caches nor from the archive, or pacman refused the transaction (its reason is above; a new linux waits this way for NVIDIA's modules from [simurvan-nonfree]). Nothing was changed".into(),
        });
    }
    Ok(())
}

/// pacman's package caches (`pacman-conf CacheDir`), or its default.
fn caches<E: Exec>(m: &Machine<E>) -> Vec<String> {
    m.exec.output("pacman-conf", &["CacheDir"]).map_or_else(
        |_| vec!["/var/cache/pacman/pkg/".to_owned()],
        |o| {
            o.lines()
                .map(|l| l.trim().to_owned())
                .filter(|l| !l.is_empty())
                .collect()
        },
    )
}

/// pacman's log as pacman itself is set to write it (`LogFile` in
/// pacman.conf, review on #397), else the usual place.
fn pacman_log<E: Exec>(m: &Machine<E>) -> String {
    m.exec
        .output("pacman-conf", &["LogFile"])
        .ok()
        .and_then(|o| {
            o.lines()
                .map(str::trim)
                .find(|l| !l.is_empty())
                .map(str::to_owned)
        })
        .unwrap_or_else(|| PACMAN_LOG.to_owned())
}

/// The install watched (ADR 0338), in the log pacman writes; only while
/// progress is on, so nothing extra runs otherwise.
fn install_watch<E: Exec>(m: &Machine<E>) -> Option<progress::Watch> {
    if !progress::enabled() {
        return None;
    }
    progress::watch_install(&m.path(&pacman_log(m)))
}

/// The download watched (ADR 0338): what the transaction brings, each
/// with its size, from `pacman -Sp`, against pacman's caches. Only while
/// progress is on: nothing extra runs otherwise. What cannot be read
/// leaves the download unwatched, never stopped.
fn watch_download<E: Exec>(
    m: &Machine<E>,
    add: &[String],
    base: &[String],
) -> Option<progress::Watch> {
    if !progress::enabled() {
        return None;
    }
    let mut args = if add.is_empty() {
        let mut print = vec!["-Sup"];
        print.extend(targets(add, base).into_iter().skip(1));
        print
    } else {
        let mut print = vec!["-Sp"];
        print.extend(targets(add, base));
        print
    };
    args.extend(["--print-format", progress::INCOMING_FORMAT]);
    let mut list = progress::parse_incoming(&m.exec.output("pacman", &args).ok()?);
    // ADR 0369: the version each has now, for the window's rows; a local
    // database that cannot be read leaves them without, never unwatched.
    let installed = m.exec.output("pacman", &["-Q"]).unwrap_or_default();
    progress::with_installed(&mut list, &installed);
    progress::expect(list.iter().map(|i| i.name.clone()).collect());
    let caches = caches(m).iter().map(|c| m.path(c)).collect();
    progress::watch_download(list, caches)
}

/// What [`download`] says when [`PACMAN_FETCH`] is not installed.
fn missing_fetch_warning() -> String {
    format!(
        "{PACMAN_FETCH} is missing, so packages are not downloaded before the snapshot (ADR 0019): pacman downloads them itself, and a package cache without a signature stops it after the snapshot. Reinstall it: sudo pacman -S simurvan"
    )
}

/// The packages `pacman -Su` will install, each with its downloaded file,
/// when a kept kernel directory exists (only then is this needed; see
/// [`crate::modules::stash_for`]). A package whose file is not found is
/// listed with the path it would have; reading it fails, which counts as
/// bringing the release back.
///
/// # Errors
///
/// Fails when pacman cannot say what it will install; nothing has been
/// changed then.
fn incoming<E: Exec>(
    m: &Machine<E>,
    add: &[String],
    base: &[String],
) -> Result<Vec<(String, PathBuf)>, Error> {
    if !crate::modules::any_kept(m) {
        return Ok(Vec::new());
    }
    let mut args = if add.is_empty() {
        let mut print = vec!["-Sup"];
        print.extend(targets(add, base).into_iter().skip(1));
        print
    } else {
        let mut print = vec!["-Sp"];
        print.extend(targets(add, base));
        print
    };
    args.extend(["--print-format", "%n %l"]);
    let list = m.exec.output("pacman", &args)?;
    let caches = caches(m);
    let mut out = Vec::new();
    for line in list.lines() {
        let Some((name, loc)) = line.trim().split_once(' ') else {
            continue;
        };
        let file = if let Some(local) = loc.strip_prefix("file://") {
            m.path(local)
        } else {
            let base = loc.rsplit('/').next().unwrap_or(loc);
            caches
                .iter()
                .map(|c| m.path(c).join(base))
                .find(|p| p.is_file())
                .unwrap_or_else(|| {
                    m.path(&caches.first().cloned().unwrap_or_default())
                        .join(base)
                })
        };
        out.push((name.to_owned(), file));
    }
    Ok(out)
}

const SNAPSHOT_PKG: &str = "simurvan-snapshot";

/// The `Version` line of `pacman -Si` output.
fn si_version(info: &str) -> Option<&str> {
    info.lines().find_map(|l| {
        let (k, v) = l.split_once(':')?;
        (k.trim() == "Version")
            .then(|| v.trim())
            .filter(|v| !v.is_empty())
    })
}

fn snapshot_version<E: Exec>(m: &Machine<E>) -> Option<String> {
    m.exec
        .output("pacman", &["-Q", SNAPSHOT_PKG])
        .ok()
        .map(|v| v.trim().to_owned())
}

/// What a snapshot pair of [`pacman_in_pair`] for a newer
/// `simurvan-snapshot` is called.
pub const SNAPSHOT_PAIR: &str = "simurvan update: newer Arch snapshot";

/// `pacman ARGS` for a package installed before, or apart from, an update's
/// own pair, inside a snapshot pair of its own (ADR 0006: every operation
/// that changes the system first takes a snapshot; audit SY-6). snap-pac
/// is told to skip its own pair inside this one. A post snapshot that
/// cannot be taken is said, not a failure: the pre snapshot is what a
/// rollback needs.
///
/// # Errors
///
/// Fails when the pre snapshot cannot be taken (pacman does not run then)
/// or pacman fails; the message names the snapshot from before it.
pub(crate) fn pacman_in_pair<E: Exec>(
    m: &Machine<E>,
    description: &str,
    args: &[&str],
) -> Result<(), Error> {
    let pre = snapper::create_pre(&m.exec, description)?;
    let mut all = vec!["SNAP_PAC_SKIP=y", "pacman"];
    all.extend(args);
    let ran = m.exec.live("env", &all);
    if let Err(e) = snapper::create_post(&m.exec, pre, description) {
        crate::warn(&format!(
            "simurvan: no snapshot after `pacman {}` ({e}); snapshot {pre} is the system before it",
            args.join(" ")
        ));
    }
    match ran? {
        0 => Ok(()),
        code => Err(Error::Failed {
            program: "pacman".into(),
            code: Some(code),
            stderr: format!(
                "`pacman {}` failed; snapshot {pre} is the system before it (`sudo simurvan rollback {pre}` goes back to it)",
                args.join(" ")
            ),
        }),
    }
}

/// Sync the databases, and move to a newer Arch snapshot first when the
/// channel has one: install the newer `simurvan-snapshot` alone (it only
/// carries the archive's server list), then sync again, so the upgrade
/// that follows reads Arch's databases for the new day. Without that, the
/// new snapshot would only take effect one update later. With `snapshot`
/// (an update with snapshots on), that install has a snapshot pair of its
/// own ([`SNAPSHOT_PAIR`]), before the update's pair and before anything is
/// downloaded for it (ADR 0019).
///
/// # Errors
///
/// Fails when the databases cannot be synced, or the snapshot package
/// cannot be installed; the system's packages are unchanged then.
fn sync_databases<E: Exec>(m: &Machine<E>, snapshot: bool) -> Result<(), Error> {
    sync_once(m)?;
    let Some(before) = snapshot_version(m) else {
        return Ok(());
    };
    // A repository that does not offer the package (an older publish) is
    // not a reason to stop: the machine stays on its snapshot.
    let Ok(info) = m.exec.output("pacman", &["-Si", SNAPSHOT_PKG]) else {
        crate::warn(&format!(
            "simurvan: the repository offers no {SNAPSHOT_PKG}; staying on {before}"
        ));
        return Ok(());
    };
    // Never back (ADR 0374): a channel behind this machine (back to Stable
    // from Edge) offers an older snapshot, and `-S` would install it, moving
    // Arch's server lists back under newer packages. The machine keeps its
    // own until the channel reaches it. A version vercmp cannot order is
    // not installed either.
    if let Some(offered) = si_version(&info) {
        let have = before.split_whitespace().nth(1).unwrap_or_default();
        let newer = m
            .exec
            .output("vercmp", &[offered, have])
            .ok()
            .and_then(|o| o.trim().parse::<i32>().ok());
        match newer {
            Some(n) if n >= 0 => {}
            Some(_) => {
                crate::warn(&format!(
                    "simurvan: this channel's {SNAPSHOT_PKG} {offered} is older than {have}; staying on {have} until it catches up"
                ));
                return Ok(());
            }
            None => {
                crate::warn(&format!(
                    "simurvan: could not order {SNAPSHOT_PKG} {offered} against {have}; staying on {have}"
                ));
                return Ok(());
            }
        }
    }
    let install = ["-S", "--needed", "--noconfirm", SNAPSHOT_PKG];
    if snapshot {
        pacman_in_pair(m, SNAPSHOT_PAIR, &install).map_err(|e| match e {
            Error::Failed {
                program,
                code,
                stderr,
            } => Error::Failed {
                program,
                code,
                stderr: format!(
                    "could not install the newer {SNAPSHOT_PKG}; nothing else was changed ({stderr})"
                ),
            },
            other => other,
        })?;
    } else {
        let code = m.exec.live("pacman", &install)?;
        if code != 0 {
            return Err(Error::Failed {
                program: "pacman".into(),
                code: Some(code),
                stderr: format!(
                    "could not install the newer {SNAPSHOT_PKG}; nothing else was changed"
                ),
            });
        }
    }
    if snapshot_version(m).as_deref() != Some(before.as_str()) {
        sync_once(m)?;
    }
    Ok(())
}

/// The update the user asked to run without snapshots: pacman, then a
/// report of what is wrong; nothing can be undone.
fn unprotected<E: Exec>(
    m: &Machine<E>,
    pacman_args: &[&str],
    installs: &[(String, PathBuf)],
) -> Result<Outcome, Error> {
    let desktop = present_desktop(m);
    if let Err(e) = crate::modules::stash_for(m, installs) {
        let _ = crate::modules::unstash(m);
        return Err(e);
    }
    // Watched like the protected path (review on #397): the packages it
    // touches decide the restart prompt and the shell's restart.
    let watch = install_watch(m);
    let ran = m.exec.live("pacman", pacman_args);
    drop(watch);
    progress::step(&progress::Step::Check);
    let unstashed = crate::modules::unstash(m);
    let code = ran?;
    unstashed?;
    if code != 0 {
        return Err(Error::Failed {
            program: "pacman".into(),
            code: Some(code),
            stderr: "update failed; snapshots are off in system.toml, so nothing was undone".into(),
        });
    }
    let mut problems: Vec<String> = health(m, &desktop).into_iter().map(|p| p.text).collect();
    if let Err(e) = boot::backup(m) {
        problems.push(format!("could not copy the new kernel files: {e}"));
    }
    Ok(Outcome::UpdatedUnprotected {
        reboot: reboot_needed(m),
        problems,
    })
}

/// What [`settle`] needs to know about the transaction.
#[derive(Clone, Copy)]
struct Settle<'a> {
    pre: u32,
    code: i32,
    keep: Option<u32>,
    before: &'a [Problem],
    /// A whole upgrade (not `--add`, not `--state-only`): kept, the record
    /// holds exactly `held_back` ([`settle`]).
    upgrade: bool,
    /// Which state facts this pass converges (`--state-only` installs no
    /// base package, ADR 0222).
    scope: state::Scope,
    /// The DKMS modules whose packages were in before the update.
    had: &'a [String],
    /// The kernels this pass leaves out (`--ignore`): held back.
    held_back: &'a [crate::dkms::Gap],
}

/// pacman has run: verify the result and keep it, or undo it. Never returns
/// with the update in place unverified.
fn settle<E: Exec>(m: &Machine<E>, j: &mut Entry, t: Settle<'_>) -> Result<Outcome, Error> {
    let Settle {
        pre, code, scope, ..
    } = t;
    let desktop = j.desktop.clone();
    // From here on pacman may have changed the system: no early return
    // without the verdict, and every failure is a reason to undo.
    let mut warnings = Vec::new();
    let mut verdict = Verdict::default();
    let (changed_state, post) = converge_and_snapshot(
        m,
        j,
        (pre, code, scope),
        &mut verdict.reasons,
        &mut warnings,
    );
    if let Some(post) = post
        && nothing_changed(
            m,
            pre,
            post,
            changed_state.as_ref().is_some_and(|c| c.changed.is_empty()),
            &mut warnings,
        )
    {
        disarm(m, &mut warnings);
        finish(m, j, "nothing changed");
        // After the journal is finished: a cut before this leaves a journal
        // whose snapshots are all still there to recover with.
        if let Err(e) = snapper::delete(&m.exec, &[pre, post]) {
            warnings.push(format!(
                "snapshots {pre} and {post} hold nothing this update changed and could not be deleted ({e}); delete them with `sudo snapper -c root delete {pre} {post}`"
            ));
        }
        let changed_state = changed_state.unwrap_or_default();
        warnings.extend(changed_state.blocked);
        return Ok(Outcome::Unchanged {
            pre,
            post,
            pacman_code: code,
            warnings,
            skipped: changed_state.skipped,
        });
    }
    if verdict.reasons.is_empty() {
        verdict = verify(m, &desktop, t, &mut warnings);
    }
    match post {
        Some(post) if verdict.reasons.is_empty() => {
            keep_update(m, j, t, post, &verdict.gaps, changed_state, warnings)
        }
        _ => undo_update(m, j, pre, post, &desktop, verdict, warnings),
    }
}

/// What [`verify`] found after pacman: why to undo (none: keep), the
/// kernels to hold back when only they are why, and the DKMS modules
/// missing for a kernel.
#[derive(Default)]
struct Verdict {
    reasons: Vec<String>,
    held: Vec<crate::dkms::Gap>,
    gaps: Vec<crate::dkms::Gap>,
}

/// The journal says pacman `code` has run; converge the machine's state
/// and take the post snapshot. Returns the state facts changed (None: one
/// failed half way, so something may have changed) and the post snapshot
/// (None: it could not be taken, a reason to undo).
fn converge_and_snapshot<E: Exec>(
    m: &Machine<E>,
    j: &mut Entry,
    (pre, code, scope): (u32, i32, state::Scope),
    reasons: &mut Vec<String>,
    warnings: &mut Vec<String>,
) -> (Option<state::Converged>, Option<u32>) {
    j.phase = Phase::Applied {
        pre,
        code,
        post: None,
    };
    note(m, j, warnings);
    if code != 0 {
        reasons.push(format!("pacman exited with code {code}"));
    }
    // The machine's state facts (ADR 0029), after the packages they may
    // come with and before the post snapshot, so the snapshot, the health
    // check and the undo cover them like the packages.
    // None: a fact failed half way, so something may have changed.
    let changed_state = if code == 0 {
        converge_state(m, scope, reasons)
    } else {
        Some(state::Converged::default())
    };
    // The pacman hook copies /boot after every transaction; do it here too
    // so the post snapshot is consistent even without the hook.
    if code == 0
        && let Err(e) = boot::backup(m)
    {
        reasons.push(format!("could not copy the new kernel files: {e}"));
    }
    let post = match crate::fail_point("update:post")
        .and_then(|()| snapper::create_post(&m.exec, pre, DESCRIPTION))
    {
        Ok(post) => Some(post),
        Err(e) => {
            reasons.push(format!("could not take the post-update snapshot: {e}"));
            None
        }
    };
    j.phase = Phase::Applied { pre, code, post };
    note(m, j, warnings);
    (changed_state, post)
}

/// Whether the update changed nothing: the snapshots `pre` and `post` are
/// the same and no state fact changed (`state_unchanged`).
fn nothing_changed<E: Exec>(
    m: &Machine<E>,
    pre: u32,
    post: u32,
    state_unchanged: bool,
    warnings: &mut Vec<String>,
) -> bool {
    match crate::fail_point("update:compare").and_then(|()| snapper::changed(&m.exec, pre, post)) {
        // The Limine config is on the EFI partition, which no snapshot
        // sees: a state change there is still a change to verify.
        Ok(false) => state_unchanged,
        Ok(true) => false,
        // Cannot tell whether anything changed: assume it did, and
        // let the health check decide.
        Err(e) => {
            warnings.push(format!(
                "could not compare snapshots {pre} and {post} ({e}); the update was verified as a change"
            ));
            false
        }
    }
}

/// The checks of an update pacman applied cleanly: the DKMS modules, then
/// the health against `t.before`.
///
/// The modules the hardware plan builds with DKMS (ADR 0068 decision 3),
/// as this update left them. One the machine had that is now missing for
/// a kernel is a new problem: the update is undone, and the kernel held
/// back (`held`; [`run`] makes the update again without it). One this
/// update brought for the first time and could not build took nothing
/// away: no reason to undo; the packages stay, and the record says the
/// row waits and why, as the install does.
fn verify<E: Exec>(
    m: &Machine<E>,
    desktop: &[String],
    t: Settle<'_>,
    warnings: &mut Vec<String>,
) -> Verdict {
    let Settle { before, had, .. } = t;
    let gaps = dkms_gaps(m);
    let firsts: Vec<String> = gaps
        .iter()
        .filter(|g| !had.contains(&g.module))
        .map(crate::dkms::Gap::key)
        .collect();
    warnings.extend(gaps.iter().filter(|g| !had.contains(&g.module)).map(|g| {
        format!(
            "{}: {} (its packages are kept; simurvan doctor says it)",
            g.text(),
            g.action()
        )
    }));
    let mut held: Vec<crate::dkms::Gap> = gaps
        .iter()
        .filter(|g| had.contains(&g.module) && !before.iter().any(|b| b.key == g.key()))
        .cloned()
        .collect();
    let after: Vec<Problem> = health(m, desktop)
        .into_iter()
        .filter(|p| !firsts.contains(&p.key))
        .collect();
    let (new, old) = split_new(before, after);
    // Undone only for its held kernels: `run` tries again without them.
    let only_held = !held.is_empty()
        && new.len() == held.len()
        && new
            .iter()
            .all(|t| held.iter().any(|g| t.starts_with(&g.text())));
    if !only_held {
        held.clear();
    }
    warnings.extend(
        old.into_iter()
            .map(|p| format!("already before the update: {p}")),
    );
    Verdict {
        reasons: new,
        held,
        gaps,
    }
}

/// Keep a verified update: the journal says so, old snapshots are pruned,
/// and the hardware record follows the DKMS `gaps` and the kernels held
/// back.
///
/// # Errors
///
/// The journal cannot record the update as verified, its commit point
/// (audit RX-SY-9): nothing after it runs, so the fallback boot entry and
/// the boot config's copy from before stay for the undo the next boot
/// makes of an update its journal still calls applied.
fn keep_update<E: Exec>(
    m: &Machine<E>,
    j: &mut Entry,
    t: Settle<'_>,
    post: u32,
    gaps: &[crate::dkms::Gap],
    changed_state: Option<state::Converged>,
    mut warnings: Vec<String>,
) -> Result<Outcome, Error> {
    let Settle {
        pre,
        keep,
        upgrade,
        held_back,
        ..
    } = t;
    let changed = changed_state.unwrap_or_default();
    warnings.extend(changed.blocked);
    j.phase = Phase::Verified { pre, post };
    if let Err(e) = journal::write(m, j) {
        return Err(Error::NotPutBack(format!(
            "the update passed its checks, but its journal could not record it as kept ({e}), so the next start takes it back to snapshot {pre}, with the boot entry and boot menu from before the update. Free space on / if it is full, then update again"
        )));
    }
    if let Err(e) = snapper::prune(&m.exec, keep) {
        warnings.push(format!("old snapshots were not pruned: {e}"));
    }
    disarm(m, &mut warnings);
    if let Err(e) = state::forget(m) {
        warnings.push(e.to_string());
    }
    // What the record says of the DKMS rows follows their modules: a
    // row whose module this update could not build waits, with why; one
    // built now is applied again.
    let root = m.path("/");
    if let Err(e) = crate::hardware_rows::record_modules(
        &root,
        gaps,
        &crate::hardware_rows::installed_names(&root),
    ) {
        warnings.push(e.to_string());
    }
    // A whole upgrade kept: every kernel it did not leave out is the
    // snapshot's, with the modules it had, so the record holds exactly
    // the kernels this pass left out. An update that only added
    // packages or settings did not bring a held kernel: it stays held.
    if upgrade {
        match crate::hardware_rows::record_held(&root, held_back) {
            Ok(_) => {}
            Err(e) => warnings.push(e.to_string()),
        }
    }
    finish(m, j, &format!("updated, snapshots {pre}..{post}"));
    Ok(Outcome::Updated {
        pre,
        post,
        reboot: reboot_needed(m) || state_needs_reboot(m),
        warnings,
        state: changed.changed,
        skipped: changed.skipped,
        held: held_back.to_vec(),
    })
}

/// Undo an update that failed its `verdict`, back to snapshot `pre`.
///
/// # Errors
///
/// Fails when the undo itself fails; the journal stays at `undoing` then.
fn undo_update<E: Exec>(
    m: &Machine<E>,
    j: &mut Entry,
    pre: u32,
    post: Option<u32>,
    desktop: &[String],
    verdict: Verdict,
    mut warnings: Vec<String>,
) -> Result<Outcome, Error> {
    let Verdict { reasons, held, .. } = verdict;
    j.phase = Phase::Undoing { pre, post };
    note(m, j, &mut warnings);
    // The undo puts back pacman's database and files: never underneath a
    // pacman someone else started (audit RX-SY-2).
    if other_pacman_stays(m) {
        return Err(Error::Busy(format!(
            "the update failed ({}), and another pacman is still running, so it was not undone underneath it. The kernel from before the update stays the boot default and the journal is left for recovery: once that pacman is done, run `sudo simurvan update --recover` (a reboot does the same before login). Your system before the update is snapshot {pre}",
            reasons.join("; ")
        )));
    }
    match undo(m, pre, post, desktop, &j.known) {
        Ok(()) => {
            disarm(m, &mut warnings);
            finish(m, j, &format!("undone: {}", reasons.join("; ")));
            Ok(Outcome::Undone {
                pre,
                post,
                reasons,
                held,
                warnings,
            })
        }
        // The journal stays at `undoing` and the fallback (the kernel from
        // before the update) stays the default: the next boot tries again.
        Err(e) => Err(Error::Invalid(format!(
            "the update failed ({}) and undoing it failed too ({e}). The next boot will try the undo again. Your system before the update is snapshot {pre}: to go back to it now, run `sudo simurvan rollback {pre}`, then reboot",
            reasons.join("; ")
        ))),
    }
}

/// How long the undo of a failed update waits for a pacman someone else
/// started before it leaves the undo to recovery.
const OTHER_PACMAN_WAIT_SECS: u64 = 300;

/// Whether a pacman still holds the lock after waiting up to
/// [`OTHER_PACMAN_WAIT_SECS`] for it. The update's own pacman has exited
/// by now, so a holder is someone else's (the lock file alone proves
/// nothing: the update's pacman may have been killed holding it).
fn other_pacman_stays<E: Exec>(m: &Machine<E>) -> bool {
    if !pacman_lock_held(m) {
        return false;
    }
    crate::warn(&format!(
        "simurvan: another pacman is running; the failed update is undone once it is done (waiting up to {} minutes)",
        OTHER_PACMAN_WAIT_SECS / 60
    ));
    for _ in 0..OTHER_PACMAN_WAIT_SECS {
        pause(1);
        if !pacman_lock_held(m) {
            return false;
        }
    }
    true
}

/// Finish an update that was cut off, as the journal describes it. Safe to
/// run at any time: with no unfinished update it changes nothing.
///
/// # Errors
///
/// Fails when the user is not root, an update or pacman is running, the
/// journal cannot be read, or the undo fails (the journal then stays, so
/// the next run tries again; the message names the snapshot to roll back to).
pub fn recover<E: Exec>(m: &Machine<E>) -> Result<Recovery, Error> {
    if !m.is_root() {
        return Err(Error::NotRoot);
    }
    let _lock = lock(m)?;
    // Ctrl+C, SIGTERM and a hangup are held while the system is put back
    // (audit RX-SY-12), as an update holds them (ADR 0120): the programs it
    // starts get a group of their own, and an undo is never cut off half
    // way by a manual `--recover`'s Ctrl+C or the unit's stop.
    let _held = crate::interrupt::hold();
    crate::sweep_stale_temps(m);
    let armed = fallback::is_armed(m);
    // A rollback cut off first: it decides which root this is, and the
    // update journal below is that root's (ADR 0094).
    let rollback = crate::rollback::recover(m)?;
    let action = recover_journal(m)?;
    // Recovered (or nothing to recover): the normal entry is the default
    // again. The undo above already ran on the fallback kernel if the
    // machine booted it.
    fallback::disarm(m)?;
    let reboot = modules_missing(m) && reboot_once(m, &action, rollback.as_ref(), armed);
    Ok(Recovery {
        action,
        rollback,
        reboot,
    })
}

/// Where recovery writes what it last rebooted for (inside the snapper
/// filter's directory, so an undo leaves it as it is).
const REBOOTED_FOR: &str = "/var/lib/simurvan/update/rebooted-for";

/// Whether recovery reboots, the running kernel's modules being gone: only
/// when this run changed what the next boot starts (an update undone, a
/// rollback finished, or a fallback it took off, `armed`), and at most once
/// for that recovery (audit RX-SY-3). A machine whose running kernel has no
/// modules for any other reason (a custom kernel, a VM started with
/// `-kernel`) is not rebooted at every boot, which looped before login.
/// The recovery is named by its journals in [`REBOOTED_FOR`]; a name that
/// cannot be written there is no reboot, so the loop cannot come back.
fn reboot_once<E: Exec>(
    m: &Machine<E>,
    action: &Recovered,
    rollback: Option<&crate::rollback::Resumed>,
    armed: bool,
) -> bool {
    let mut what = Vec::new();
    if let Some(crate::rollback::Resumed::Finished { number, .. }) = rollback {
        what.push(format!("rollback to snapshot {number}"));
    }
    if matches!(action, Recovered::Undone { .. }) || armed {
        let started = read_journal(m).ok().flatten().map_or(0, |j| j.started);
        what.push(format!("update started at {started}"));
    }
    if what.is_empty() {
        return false;
    }
    let name = what.join(", ");
    let path = m.path(REBOOTED_FOR);
    if std::fs::read_to_string(&path).is_ok_and(|done| done.trim() == name) {
        return false;
    }
    match crate::write_atomic(&path, format!("{name}\n").as_bytes()) {
        Ok(()) => true,
        Err(e) => {
            crate::warn(&format!(
                "simurvan: the running kernel has no modules, but recovery cannot record a reboot ({e}); reboot by hand"
            ));
            false
        }
    }
}

fn recover_journal<E: Exec>(m: &Machine<E>) -> Result<Recovered, Error> {
    let Some(mut j) = read_journal(m)? else {
        return Ok(Recovered::Nothing);
    };
    if j.phase.is_finished() {
        return Ok(Recovered::Nothing);
    }
    if let Some(root) = journal::written_on_another_root(m, &j) {
        let what = j.phase.to_string();
        finish(
            m,
            &mut j,
            &format!(
                "left at {what} on another root (subvolume {root}), which this root was restored from; nothing undone"
            ),
        );
        return Ok(Recovered::AnotherRoot { phase: what, root });
    }
    if pacman_lock_held(m) {
        return Err(Error::Busy(
            "pacman is running; recover when it is done".into(),
        ));
    }
    let phase = j.phase.clone();
    match phase {
        Phase::Started | Phase::PreTaken { .. } | Phase::Finished { .. } => {
            let what = phase.to_string();
            finish(
                m,
                &mut j,
                &format!("stopped at {what}, before pacman ran; nothing changed"),
            );
            // `started` names no snapshot: one taken before the cut is left
            // to the prune, which counts only pairs (audit RX-SY-8).
            if let Phase::PreTaken { pre } = phase {
                warn_lone_pre(m, pre);
            }
            Ok(Recovered::Closed { phase: what })
        }
        Phase::Verified { pre, post } => {
            finish(m, &mut j, &format!("updated, snapshots {pre}..{post}"));
            Ok(Recovered::Kept { pre, post })
        }
        Phase::Pacman { pre }
            if no_transaction_since(m, j.started) && unchanged_since(m, &j, pre) =>
        {
            close_before_transaction(m, &mut j, pre)
        }
        Phase::Pacman { pre }
        | Phase::Applied {
            pre, post: None, ..
        }
        | Phase::Undoing { pre, post: None } => recover_undo(m, &mut j, pre, None),
        Phase::Applied {
            pre,
            post: Some(post),
            ..
        }
        | Phase::Undoing {
            pre,
            post: Some(post),
        } => recover_undo(m, &mut j, pre, Some(post)),
    }
}

/// pacman's log: libalpm writes `[ALPM] transaction started` to it after
/// its download and its `PreTransaction` hooks, before it changes the first
/// package (lib/libalpm/trans.c, `alpm_trans_commit`). Each hook it runs is
/// logged before it as `[ALPM] running '<hook>'...` (lib/libalpm/hook.c),
/// and what hooks and install scriptlets print as `[ALPM-SCRIPTLET]`.
const PACMAN_LOG: &str = "/var/log/pacman.log";

/// What pacman logs when something may have changed the system: the
/// transaction itself, a hook (a `PreTransaction` hook runs before the
/// transaction and may change files, such as mkinitcpio's removal hook
/// deleting a kernel from `/boot`), or a scriptlet's output (ADR 0172).
const MAY_HAVE_CHANGED: [&str; 3] = [
    "] [ALPM] transaction started",
    "] [ALPM] running '",
    "] [ALPM-SCRIPTLET] ",
];

/// Whether pacman's log proves that no pacman transaction began since
/// `since` (Unix seconds): a pacman run is logged since then
/// (`[PACMAN] Running`), so the log is the one pacman writes, and none of
/// [`MAY_HAVE_CHANGED`] is: no transaction, and no hook ran. Anything else
/// (no log, a `LogFile` elsewhere, a log with no line since then) proves
/// nothing, and the caller undoes as before (ADR 0154).
///
/// The log is in the order pacman wrote it, but its times are the wall
/// clock's, which can step back (NTP correcting a fast clock early in
/// boot, a manual `date`). So the time only finds the first line at or
/// after `since`; every line after that one counts, whatever its time
/// (audit RV-SYS-3).
fn no_transaction_since<E: Exec>(m: &Machine<E>, since: u64) -> bool {
    let Ok(log) = std::fs::read(m.path(PACMAN_LOG)) else {
        return false;
    };
    let mut ran = false;
    let mut reached = false;
    for line in String::from_utf8_lossy(&log).lines() {
        reached = reached || log_time(line).is_some_and(|at| at >= since);
        if !reached {
            continue;
        }
        if MAY_HAVE_CHANGED.iter().any(|mark| line.contains(mark)) {
            return false;
        }
        ran |= line.contains("] [PACMAN] Running '");
    }
    ran
}

/// The Unix time a pacman log line starts with
/// (`[2026-12-14T13:09:00+0330] …`); `None` for another form.
fn log_time(line: &str) -> Option<u64> {
    /// The three numbers `text` holds between `sep`; `None` for any other
    /// count.
    fn three(text: &str, sep: char) -> Option<[i64; 3]> {
        let mut parts = text.split(sep).map(|p| p.parse::<i64>().ok());
        let all = [parts.next()??, parts.next()??, parts.next()??];
        parts.next().is_none().then_some(all)
    }
    let stamp = line.strip_prefix('[')?.split(']').next()?;
    let (date, rest) = stamp.split_once('T')?;
    let (clock, zone) = rest.split_at(rest.find(['+', '-'])?);
    let [year, month, day] = three(date, '-')?;
    let [hour, minute, second] = three(clock, ':')?;
    let (sign, offset) = match zone.split_at(1) {
        ("+", offset) => (1, offset),
        (_, offset) => (-1, offset),
    };
    let (zone_hours, zone_minutes) = offset.split_at_checked(2)?;
    if zone_minutes.len() != 2 {
        return None;
    }
    let shift =
        sign * (zone_hours.parse::<i64>().ok()? * 3600 + zone_minutes.parse::<i64>().ok()? * 60);
    let local =
        crate::days_from_civil(year, month, day) * 86_400 + hour * 3600 + minute * 60 + second;
    u64::try_from(local - shift).ok()
}

/// Where the kernel names the running boot.
const BOOT_ID: &str = "/proc/sys/kernel/random/boot_id";

/// The kernel's id of the running boot, when it can be read.
fn this_boot<E: Exec>(m: &Machine<E>) -> Option<String> {
    std::fs::read_to_string(m.path(BOOT_ID))
        .ok()
        .map(|s| s.trim().to_owned())
        .filter(|s| !s.is_empty())
}

/// Where a package transaction leaves its mark in `@`: libalpm removes an
/// old version's files and then its entry under `/var/lib/pacman/local`,
/// and creates the new version's entry there before it extracts the new
/// files; nearly every package has files under `/usr` (ADR 0172).
const PACKAGE_TREES: [&str; 2] = ["/usr", "/var/lib/pacman/local"];

/// Whether the pacman log's proof ([`no_transaction_since`]) can stand for
/// the update in `j`, cut off at `pacman` with pre snapshot `pre` (ADR
/// 0172). libalpm writes its log with `fflush` and no `fsync`, so after a
/// power cut or a crash the line `transaction started` can be lost while
/// the changes made after it were committed. Within the boot the update
/// started in, the log is read from the same page cache pacman wrote it to,
/// so it is the whole log. In any other boot (or with no boot recorded) the
/// proof stands only when `snapper status pre..0` also lists no change
/// under [`PACKAGE_TREES`]; a status that cannot be read is a change.
fn unchanged_since<E: Exec>(m: &Machine<E>, j: &Entry, pre: u32) -> bool {
    if j.boot.is_some() && j.boot == this_boot(m) {
        return true;
    }
    snapper::changed_paths(&m.exec, pre, 0).is_ok_and(|paths| {
        !paths.iter().any(|p| {
            PACKAGE_TREES.iter().any(|tree| {
                p.strip_prefix(tree)
                    .is_some_and(|rest| rest.is_empty() || rest.starts_with('/'))
            })
        })
    })
}

/// An update cut off at `pacman` whose pacman began no transaction (its
/// log says so, [`no_transaction_since`], and [`unchanged_since`] lets that
/// stand): it changed nothing, so nothing is undone; whatever changed in
/// `@` since its pre snapshot is someone else's (ADR 0154). The lock a
/// killed pacman left is removed. The pre snapshot `pre` is kept: if the
/// judgement was wrong, it is still the way back, and the prune removes it
/// with the older updates (ADR 0172).
///
/// `/boot` is put back from `@`'s boot backup first, while the fallback is
/// still the boot default (the caller takes it off after): a hook logged in
/// a line a power cut lost may have changed it, and the EFI partition is in
/// no snapshot `snapper status` compares. The backup holds the kernel set
/// from before the update, as the update's own `PostTransaction` hook that
/// refreshes it never ran (ADR 0172).
///
/// # Errors
///
/// Fails when `/boot` cannot be put back; the journal then stays at
/// `pacman` and the fallback the default, and the next recovery tries again.
fn close_before_transaction<E: Exec>(
    m: &Machine<E>,
    j: &mut Entry,
    pre: u32,
) -> Result<Recovered, Error> {
    let what = j.phase.to_string();
    boot::restore_from(m, &boot::source_in(&m.root)).map_err(|e| {
        Error::Invalid(format!(
            "an update cut off before pacman changed its packages could not put /boot back ({e}). The next boot tries again. Your system before that update is snapshot {pre}: to go back to it now, run `sudo simurvan rollback {pre}`, then reboot"
        ))
    })?;
    // No pacman is running (checked by the caller).
    let lck = m.path(PACMAN_LOCK);
    if lck.exists() {
        std::fs::remove_file(&lck).map_err(crate::io_err(&lck))?;
    }
    finish(
        m,
        j,
        &format!(
            "stopped at {what}: pacman began no transaction (pacman.log); nothing undone, snapshot {pre} kept"
        ),
    );
    crate::warn(&format!(
        "simurvan: an update cut off before pacman changed anything was closed without an undo; snapshot {pre}, from before it, is kept. If something is wrong, `sudo simurvan rollback {pre}` goes back to it"
    ));
    Ok(Recovered::Closed { phase: what })
}

fn recover_undo<E: Exec>(
    m: &Machine<E>,
    j: &mut Entry,
    pre: u32,
    post: Option<u32>,
) -> Result<Recovered, Error> {
    layout::check_to_finish(m)?;
    // Keep the state the interrupted update left as a snapshot: it is what
    // gets undone, and it shows later what happened.
    let post = post.or_else(|| {
        snapper::create_post(&m.exec, pre, &format!("{DESCRIPTION} (interrupted)")).ok()
    });
    j.phase = Phase::Undoing { pre, post };
    journal::write(m, j)?;
    // pacman was killed holding its lock, and no pacman is running now
    // (checked above): remove the lock before the undo's health check runs
    // pacman.
    let lck = m.path(PACMAN_LOCK);
    if lck.exists() {
        std::fs::remove_file(&lck).map_err(crate::io_err(&lck))?;
    }
    let (desktop, known) = (j.desktop.clone(), j.known.clone());
    undo(m, pre, post, &desktop, &known).map_err(|e| {
        Error::Invalid(format!(
            "an interrupted update could not be undone ({e}). The next boot tries again. Your system before that update is snapshot {pre}: to go back to it now, run `sudo simurvan rollback {pre}`, then reboot"
        ))
    })?;
    finish(m, j, "undone after the update was interrupted");
    Ok(Recovered::Undone { pre })
}

/// Put the root back as it was at `pre`, then the kernel files of that
/// time, and check the result. Every step is idempotent, so an undo that
/// was cut off is finished by running it again.
fn undo<E: Exec>(
    m: &Machine<E>,
    pre: u32,
    post: Option<u32>,
    desktop: &[String],
    known: &[String],
) -> Result<(), Error> {
    // The package database after the update, read before undochange puts
    // the live one back, and saved: an undo cut off after undochange finds
    // the old database everywhere it could read it again (audit SY-3).
    let post_db = if let Some(db) = crate::pkgfiles::saved_post_db(m, pre)? {
        db
    } else {
        let db = match post {
            Some(p) => crate::pkgfiles::read_db(&m.path(&format!("/.snapshots/{p}/snapshot")))?,
            None => crate::pkgfiles::read_db(&m.root)?,
        };
        crate::pkgfiles::save_post_db(m, pre, &db)?;
        db
    };
    crate::fail_point("undo:undochange")?;
    // The Limine config from before the state facts changed it (it is on
    // the EFI partition, outside every snapshot).
    state::restore_config(m)?;
    // App and service data stays as the update window left it (ADR 0260):
    // snapper's filter keeps every data unit out of the undo.
    crate::appdata::write_filter(m, &m.path(&format!("/.snapshots/{pre}/snapshot")), &post_db)?;
    // Without a post snapshot, `pre..0` compares with the live system.
    snapper::undochange(&m.exec, pre, post.unwrap_or(0))?;
    // snapper misses content changes that kept their mtime; package files
    // are put back from the pre snapshot as a whole (see pkgfiles).
    crate::pkgfiles::restore(m, pre, &post_db)?;
    // The kernel files of the pre snapshot's time, from its own copy (not
    // the live one, which depends on undochange having seen it change).
    boot::restore_from(
        m,
        &boot::source_in(&m.path(&format!("/.snapshots/{pre}/snapshot"))),
    )?;
    // The Limine binary the update's hook put on the EFI partition goes
    // back with the package (audit SY-5).
    crate::limine::restore_binary(m)?;
    let left: Vec<Problem> = health(m, desktop)
        .into_iter()
        .filter(|p| !known.contains(&p.key))
        .collect();
    if left.is_empty() {
        crate::pkgfiles::forget_post_db(m)
    } else {
        Err(Error::Invalid(format!(
            "still unhealthy after undo: {}",
            left.iter()
                .map(|p| p.text.as_str())
                .collect::<Vec<_>>()
                .join("; ")
        )))
    }
}

fn read_journal<E: Exec>(m: &Machine<E>) -> Result<Option<Entry>, Error> {
    journal::read(m).map_err(|e| {
        Error::Invalid(format!(
            "the update journal {} is unreadable ({e}). Check `simurvan rollback --list` and the system, then remove the file to continue",
            journal::PATH
        ))
    })
}

/// Record progress; a failed write is a warning, not a reason to stop
/// halfway (the previous, still accurate state stays on disk).
fn note<E: Exec>(m: &Machine<E>, j: &Entry, warnings: &mut Vec<String>) {
    if let Err(e) = journal::write(m, j) {
        warnings.push(format!("could not record progress ({}): {e}", j.phase));
    }
}

/// Make the normal boot entry the default again; a failure is a warning
/// (the fallback still boots, and the next recovery or update retries).
fn disarm<E: Exec>(m: &Machine<E>, warnings: &mut Vec<String>) {
    if let Err(e) = fallback::disarm(m) {
        warnings.push(format!(
            "the fallback boot entry is still the default ({e}); `sudo simurvan update --recover` resets it"
        ));
    }
}

/// Mark the update over. Best effort: if this write fails the journal still
/// holds an earlier state, and recovery of that state is harmless.
fn finish<E: Exec>(m: &Machine<E>, j: &mut Entry, result: &str) {
    j.phase = Phase::Finished {
        result: result.to_owned(),
    };
    let _ = journal::write(m, j);
    // ADR 0257: the day of the last kept update outlives the next journal.
    if result.starts_with("updated") {
        let _ = crate::write_atomic(
            &m.path(journal::LAST_UPDATED),
            format!("{}\n", j.started).as_bytes(),
        );
    }
}

/// Whether a process holds pacman's database lock in this root: libalpm
/// opens [`PACMAN_LOCK`] (`O_CREAT|O_EXCL`) and keeps it open until it
/// unlocks (lib/libalpm/handle.c, `_alpm_handle_lock`), for its whole
/// transaction. So a process with that very file open (the same device and
/// inode, read through `/proc/PID/fd`) is a pacman, or another libalpm
/// program, changing this root. A `pacman -Q` holds no lock, and a pacman
/// in a container holds its own root's lock file, so neither counts
/// (audit RV-SYS-4). A lock file no process holds is one a killed pacman
/// left.
///
/// The open file is stat'ed only when it is a `db.lck` on this lock's own
/// filesystem, so a lock on a hung network or FUSE mount (a container's,
/// a `pacman -r` on one) cannot hang the check (audit RV7R-1). Both are
/// read from procfs text, which never touches the open file's filesystem:
/// the fd's link for its name, and for its filesystem the `mnt_id` in
/// `/proc/PID/fdinfo/N`, looked up in that process's own mountinfo
/// ([`fd_on_filesystem`]). A pacman in another mount namespace (a unit
/// with `PrivateTmp=` or `ProtectSystem=`, an `arch-chroot`, a container
/// given this root's `/var/lib/pacman`) holding this root's lock is on
/// the same filesystem, so it is still found.
///
/// When that cannot be told (this root's mountinfo, or the process's
/// fdinfo or mountinfo, unreadable), the `db.lck` counts as held without
/// a stat: a wrong "held" only makes the undo of a failed update, or a
/// recovery, wait for later, while a wrong "not held" would undo
/// underneath a live pacman.
pub(crate) fn pacman_lock_held<E: Exec>(m: &Machine<E>) -> bool {
    use std::os::unix::fs::MetadataExt;
    let Ok(lock) = std::fs::metadata(m.path(PACMAN_LOCK)) else {
        return false;
    };
    let name = Path::new(PACMAN_LOCK).file_name();
    let ours = std::fs::read_to_string(m.path("/proc/self/mountinfo"))
        .ok()
        .and_then(|t| layout::device_holding(&t, PACMAN_LOCK));
    let is_lock = |pid: &Path, fd: &Path| {
        if !std::fs::read_link(fd).is_ok_and(|t| t.file_name() == name) {
            return false;
        }
        match ours.as_deref().and_then(|o| fd_on_filesystem(pid, fd, o)) {
            Some(true) => {
                std::fs::metadata(fd).is_ok_and(|f| f.dev() == lock.dev() && f.ino() == lock.ino())
            }
            Some(false) => false,
            None => true,
        }
    };
    std::fs::read_dir(m.path("/proc")).is_ok_and(|d| {
        d.filter_map(Result::ok)
            .filter(|e| {
                e.file_name()
                    .to_string_lossy()
                    .bytes()
                    .all(|b| b.is_ascii_digit())
            })
            .any(|e| {
                let pid = e.path();
                std::fs::read_dir(pid.join("fd")).is_ok_and(|fds| {
                    fds.filter_map(Result::ok)
                        .any(|fd| is_lock(&pid, &fd.path()))
                })
            })
    })
}

/// Whether the file open as `fd` (`/proc/PID/fd/N`, `pid` being
/// `/proc/PID`) is on the filesystem whose mountinfo `major:minor` is
/// `ours`: the `mnt_id` of `/proc/PID/fdinfo/N` (procfs prints it from the
/// open file's mount, Linux 3.15 on), found in `/proc/PID/mountinfo`.
/// `None` when either cannot be read (the process exited, or the mount is
/// not listed).
fn fd_on_filesystem(pid: &Path, fd: &Path, ours: &str) -> Option<bool> {
    let info = std::fs::read_to_string(pid.join("fdinfo").join(fd.file_name()?)).ok()?;
    let id = info
        .lines()
        .find_map(|l| l.strip_prefix("mnt_id:"))?
        .trim()
        .to_owned();
    let mounts = std::fs::read_to_string(pid.join("mountinfo")).ok()?;
    layout::device_of_mount(&mounts, &id).map(|dev| dev == ours)
}

/// Refuse when `/` has less than [`MIN_FREE_BYTES`] available.
/// The boot side must be able to take an update before anything changes:
/// the EFI partition mounted where fstab puts it (unmounted, pacman would
/// write the new kernel into the root's empty `/boot` and the firmware would
/// keep the old one), and on Limine machines (ADR 0021) a config that parses
/// and room on the partition for the previous kernel's slot copy. Each
/// refusal comes before the snapshot, with nothing to undo.
fn check_boot<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    if crate::migrate::pending(m) {
        return Err(Error::Busy(
            "a move to Limine waits for its trial boot; restart first, then update".into(),
        ));
    }
    let fstab = std::fs::read_to_string(m.path("/etc/fstab")).unwrap_or_default();
    let lists_boot = fstab.lines().any(|l| {
        let l = l.trim();
        !l.starts_with('#') && l.split_whitespace().nth(1) == Some(boot::BOOT_DIR)
    });
    if lists_boot
        && let Ok(text) = std::fs::read_to_string(m.path("/proc/self/mountinfo"))
        && layout::mounted_at(&layout::parse_mountinfo(&text), boot::BOOT_DIR).is_none()
    {
        return Err(Error::Layout(format!(
            "/etc/fstab mounts the EFI partition at {0}, but nothing is mounted there; mount it (sudo mount {0}) and update again",
            boot::BOOT_DIR
        )));
    }
    if !crate::limine::configured(m) {
        return Ok(());
    }
    // The boot path is critical whoever changed it (ADR 0131): a Limine
    // that checks an enrolled checksum panics at the update's first change
    // to its config, and an entry without its root boots nothing.
    crate::limine::refuse_enrolled_hash(m)?;
    let cfg = crate::limine::read_config(m)?;
    if !cfg.names_the_root() {
        return Err(Error::Invalid(format!(
            "the `{}` entry of {} has no root= in its cmdline, so the next boot would not find the system; put it back (sudo simurvan doctor names the entry), then update",
            crate::limine::Own::Current,
            crate::limine::CONFIG
        )));
    }
    let files = crate::limine::current_files(&cfg)?;
    let esp = m.path(crate::limine::ESP);
    let vars = crate::limine::EfiVars::of(m);
    // A damaged default slot leaves nothing known to boot to fall back on
    // (audit SYS-12): refused here, before the snapshot, not at arm.
    if crate::limine::default_slot(&esp, &vars)?.is_some() {
        crate::limine::esp_check(m, crate::limine::ARM_HEADROOM)?;
        return Ok(());
    }
    let (slot, _) = crate::limine::slot_to_fill(&esp, &vars);
    let need = crate::limine::slot_need(&esp, slot, &esp, &files)?;
    crate::limine::esp_check(m, need + crate::limine::ARM_HEADROOM)?;
    Ok(())
}

fn check_space<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let out = m.exec.output("df", &["--output=avail", "-B1", "/"])?;
    let avail: u64 = out
        .lines()
        .nth(1)
        .and_then(|l| l.trim().parse().ok())
        .ok_or_else(|| Error::Invalid(format!("df printed {out:?}, not a size")))?;
    if avail < MIN_FREE_BYTES {
        return Err(Error::NoSpace(format!(
            "only {} MiB free on /; an update needs at least {} MiB (snapshots, packages and a possible undo). Free space first (`sudo paccache -r`, old snapshots)",
            avail >> 20,
            MIN_FREE_BYTES >> 20
        )));
    }
    Ok(())
}

/// The update lock, held while this lives ([`lock`]).
///
/// Dropping it unlocks the file, then closes it. A `flock` belongs to the
/// open file, and a process forked while it is held shares that file until
/// its `exec` closes the copy, so a close alone left the lock taken while a
/// program started from another thread was on its way: the next [`lock`]
/// said `Busy` with no update running (Packages run 49098794905: a test's
/// second `simurvan boot reset`, beside the tests that run `sh`). An unlock
/// frees it for every copy.
#[derive(Debug)]
#[must_use = "the update lock is held only while this lives"]
pub struct Lock(std::fs::File, Option<PathBuf>);

impl Drop for Lock {
    fn drop(&mut self) {
        // The owner record first: once unlocked, a next holder writes its
        // own, which this must never remove.
        if let Some(owner) = &self.1 {
            let _ = std::fs::remove_file(owner);
        }
        // Should it fail, the close frees the lock once the last copy goes.
        let _ = self.0.unlock();
    }
}

/// Who holds the update lock, for readers without root (ADR 0368): this
/// process's id and start time (clock ticks after boot, `/proc/PID/stat`
/// field 22), so a record a killed holder left, or one whose id another
/// program has since, never reads as an update running. In `/run`, gone at
/// every boot; in `/run/simurvan`, which only root writes.
const OWNER: &str = "/run/simurvan/update-owner";

/// Fields 3 and 22 of `/proc/PID/stat`: the process's state and its start
/// time in clock ticks after boot. They follow the name's closing
/// parenthesis (a name can hold spaces and parentheses) as its 1st and
/// 20th fields.
fn process_start(stat: &str) -> Option<(char, u64)> {
    let rest = &stat[stat.rfind(')')? + 1..];
    let mut fields = rest.split_whitespace();
    let state = fields.next()?.chars().next()?;
    Some((state, fields.nth(18)?.parse().ok()?))
}

/// This process's start time ([`process_start`]).
fn start_time(stat: &str) -> Option<u64> {
    process_start(stat).map(|(_, start)| start)
}

/// Write [`OWNER`] for this process; `None` when its start time cannot be
/// read or the record cannot be written (the lock holds all the same).
///
/// Readable by everyone whatever the umask (Greptile on #426): the file is
/// made 0644 explicitly before it is written and renamed into place, and
/// its folder can be passed by everyone ([`reachable_dirs`]).
fn write_owner<E: Exec>(m: &Machine<E>) -> Option<PathBuf> {
    use std::io::Write as _;
    use std::os::unix::fs::PermissionsExt as _;
    let start = start_time(&std::fs::read_to_string(m.path("/proc/self/stat")).ok()?)?;
    let path = m.path(OWNER);
    reachable_dirs(path.parent()?).ok()?;
    let text = format!("pid={}\nstart={start}\n", std::process::id());
    let tmp = path.with_extension(format!("tmp-{}", std::process::id()));
    let made = (|| {
        let mut f = std::fs::File::create(&tmp)?;
        f.set_permissions(std::fs::Permissions::from_mode(0o644))?;
        f.write_all(text.as_bytes())?;
        drop(f);
        std::fs::rename(&tmp, &path)
    })();
    if made.is_err() {
        let _ = std::fs::remove_file(&tmp);
        return None;
    }
    Some(path)
}

/// Make `dir` and every missing folder above it 0755 whatever the umask, so
/// everyone can pass through them; folders already there are left as they
/// are (Greptile on #426).
fn reachable_dirs(dir: &Path) -> std::io::Result<()> {
    use std::os::unix::fs::PermissionsExt as _;
    if dir.is_dir() {
        return Ok(());
    }
    if let Some(parent) = dir.parent() {
        reachable_dirs(parent)?;
    }
    match std::fs::create_dir(dir) {
        Ok(()) => std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o755)),
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => Ok(()),
        Err(e) => Err(e),
    }
}

/// The live holder of the update lock as [`OWNER`] names it: its id when
/// that process still runs and started when the record says.
fn live_owner<E: Exec>(m: &Machine<E>) -> Option<u32> {
    let text = std::fs::read_to_string(m.path(OWNER)).ok()?;
    let field = |k: &str| {
        text.lines()
            .find_map(|l| l.strip_prefix(k)?.strip_prefix('='))
            .map(str::trim)
    };
    let pid: u32 = field("pid")?.parse().ok()?;
    let start: u64 = field("start")?.parse().ok()?;
    let proc_stat = std::fs::read_to_string(m.path(&format!("/proc/{pid}/stat"))).ok()?;
    let (state, started) = process_start(&proc_stat)?;
    // A zombie (killed, not yet collected by pkexec) or a dead process
    // keeps its stat and start time: not running (Greptile on #426).
    (started == start && !matches!(state, 'Z' | 'X' | 'x')).then_some(pid)
}

/// Whether an update, recovery, rollback or boot change is running now.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Status {
    pub running: bool,
    /// The process running it.
    pub pid: Option<u32>,
}

/// Whether the update lock has a live holder (ADR 0368), read without
/// root from [`OWNER`]: a record whose process is gone (killed, hung up
/// and stopped, or a pid used again since) is not running.
#[must_use]
pub fn status<E: Exec>(m: &Machine<E>) -> Status {
    let pid = live_owner(m);
    Status {
        running: pid.is_some(),
        pid,
    }
}

/// [`status`] as the one JSON line `simurvan update --status` prints.
#[must_use]
pub fn status_json(s: &Status) -> String {
    serde_json::json!({ "running": s.running, "pid": s.pid }).to_string()
}

/// Hold the update lock for as long as the returned [`Lock`] lives.
///
/// # Errors
///
/// `Busy` when another update holds it, or when [`LOCK_DIR`] is not a
/// directory of this user's that only it can write (someone else made it,
/// or made it a link); the message says how to clear it.
pub(crate) fn lock<E: Exec>(m: &Machine<E>) -> Result<Lock, Error> {
    let (f, path) = lock_file(m)?;
    match f.try_lock() {
        Ok(()) => Ok(Lock(f, write_owner(m))),
        Err(std::fs::TryLockError::WouldBlock) => Err(Error::Busy(live_owner(m).map_or_else(
            || "another `simurvan update` is running".to_owned(),
            |pid| format!("another `simurvan update` is running (process {pid})"),
        ))),
        Err(std::fs::TryLockError::Error(e)) => Err(crate::io_err(&path)(e)),
    }
}

/// [`lock`], waiting for an update, rollback or boot change that holds it
/// to end: for the boot's own check, which must make its verdict this boot
/// and never beside an update that arms the boot entries (audit RX-SY-6).
///
/// # Errors
///
/// As [`lock`], except that a held lock is waited for, not refused.
pub(crate) fn wait_lock<E: Exec>(m: &Machine<E>) -> Result<Lock, Error> {
    let (f, path) = lock_file(m)?;
    f.lock().map_err(crate::io_err(&path))?;
    Ok(Lock(f, write_owner(m)))
}

/// A lock of its own in the update lock's private directory ([`LOCK_DIR`]),
/// for one small record many writers change (the hardware record, the
/// firmware answer), held while this lives ([`lock_named`]).
#[derive(Debug)]
#[must_use = "the lock is held only while this lives"]
pub struct NamedLock(std::fs::File);

impl Drop for NamedLock {
    fn drop(&mut self) {
        // As [`Lock`]: an unlock frees every copy a fork shares.
        let _ = self.0.unlock();
    }
}

/// Take the lock `name` in [`LOCK_DIR`] under `root`, waiting at most
/// `wait` for whoever holds it: `None` when it is still held then. Never
/// waited for longer, so no boot or tap is held up behind a stuck holder.
///
/// # Errors
///
/// As [`lock`]: the directory is not root's own private one, or the file
/// cannot be opened.
pub(crate) fn lock_named(
    root: &Path,
    name: &str,
    wait: std::time::Duration,
) -> Result<Option<NamedLock>, Error> {
    let dir = root.join(LOCK_DIR.trim_start_matches('/'));
    private_dir(&dir)?;
    let path = dir.join(name);
    let f = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(&path)
        .map_err(crate::io_err(&path))?;
    let until = std::time::Instant::now() + wait;
    loop {
        match f.try_lock() {
            Ok(()) => return Ok(Some(NamedLock(f))),
            Err(std::fs::TryLockError::WouldBlock) if std::time::Instant::now() < until => {
                std::thread::sleep(std::time::Duration::from_millis(10));
            }
            Err(std::fs::TryLockError::WouldBlock) => return Ok(None),
            Err(std::fs::TryLockError::Error(e)) => return Err(crate::io_err(&path)(e)),
        }
    }
}

/// The lock file, opened in its private directory.
fn lock_file<E: Exec>(m: &Machine<E>) -> Result<(std::fs::File, PathBuf), Error> {
    private_dir(&m.path(LOCK_DIR))?;
    let path = m.path(LOCK);
    let f = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(&path)
        .map_err(crate::io_err(&path))?;
    Ok((f, path))
}

/// Make `dir` (mode 0700) when it is missing, and check that it is a real
/// directory owned by the user this process runs as, which no one else
/// can write. Inside such a directory no other user can create, replace or
/// link the lock file, so the file needs no checks of its own.
fn private_dir(dir: &Path) -> Result<(), Error> {
    use std::os::unix::fs::{DirBuilderExt as _, MetadataExt as _};
    if let Some(parent) = dir.parent() {
        // Everyone passes through the folders above it (`/run/simurvan`
        // holds the lock's public owner record): 0755, whatever the umask.
        reachable_dirs(parent).map_err(crate::io_err(parent))?;
    }
    match std::fs::DirBuilder::new().mode(0o700).create(dir) {
        Err(e) if e.kind() != std::io::ErrorKind::AlreadyExists => {
            return Err(crate::io_err(dir)(e));
        }
        _ => {}
    }
    let md = std::fs::symlink_metadata(dir).map_err(crate::io_err(dir))?;
    let wrong = if md.file_type().is_symlink() {
        Some("a link".to_owned())
    } else if !md.is_dir() {
        Some("not a directory".to_owned())
    } else if crate::effective_uid() != Some(md.uid()) {
        Some(format!("owned by user {}", md.uid()))
    } else if md.mode() & 0o022 != 0 {
        Some(format!(
            "writable by others (mode {:o})",
            md.mode() & 0o7777
        ))
    } else {
        None
    };
    match wrong {
        None => Ok(()),
        Some(wrong) => Err(Error::Busy(format!(
            "{} holds the update lock and must be root's own directory, but it is {wrong}: someone else may have made it to hold off updates. Remove it (`sudo rm -r {}`) and run the command again",
            dir.display(),
            dir.display()
        ))),
    }
}

/// Packages with an upgrade, from `checkupdates` (pacman-contrib), which
/// syncs into a temporary database and never touches the system's.
/// The base packages the update adds (ADR 0222) follow, each as
/// `NAME (new)` ([`NEW`]), then those it removes (ADR 0223), each as
/// `NAME (dropped)` ([`DROPPED`]).
fn pending<E: Exec>(m: &Machine<E>) -> Result<Outcome, Error> {
    let db = format!("CHECKUPDATES_DB={}", checkup_db(m));
    let mut list: Vec<String> = match m.exec.output("env", &[&db, "checkupdates", "--nocolor"]) {
        Ok(out) => out
            .lines()
            .map(str::trim)
            .filter(|l| !l.is_empty())
            .map(str::to_owned)
            .collect(),
        // checkupdates(8): exit 2 means no updates are available.
        Err(Error::Failed { code: Some(2), .. }) => Vec::new(),
        Err(e) => return Err(e),
    };
    list.extend(crate::baseline::dry_run_lines(m, NEW, DROPPED));
    Ok(if list.is_empty() {
        Outcome::UpToDate
    } else {
        Outcome::Pending(list)
    })
}

/// Where `checkupdates` keeps its copy of the package databases for this
/// user (`/tmp/checkup-db-UID`), named so the sizes are read from the same
/// copy ([`sizes`], ADR 0338).
fn checkup_db<E: Exec>(m: &Machine<E>) -> String {
    let uid = std::fs::read_to_string(m.path("/proc/self/status"))
        .ok()
        .and_then(|s| {
            s.lines()
                .find_map(|l| l.strip_prefix("Uid:"))
                .and_then(|v| v.split_whitespace().nth(1).map(str::to_owned))
        })
        .unwrap_or_else(|| "0".into());
    format!("/tmp/checkup-db-{uid}")
}

/// Each package a dry run lists (`list`, as [`run`] gives it) with what it
/// downloads, in bytes, and every package it brings along that is not
/// there yet (ADR 0338): `pacman -Sp` against the copy of the databases
/// the dry run read, without root. A package pacman cannot size is left
/// out; nothing here fails the dry run.
#[must_use]
pub fn sizes<E: Exec>(m: &Machine<E>, list: &[String]) -> Vec<(String, u64)> {
    let names: Vec<&str> = list
        .iter()
        .filter(|l| !l.ends_with(DROPPED))
        .filter_map(|l| l.split_whitespace().next())
        .collect();
    if names.is_empty() {
        return Vec::new();
    }
    let db = checkup_db(m);
    let mut args = vec![
        "-Sp",
        "--dbpath",
        db.as_str(),
        "--logfile",
        "/dev/null",
        "--print-format",
        "%n %s",
    ];
    args.extend(names);
    m.exec
        .output("pacman", &args)
        .map(|out| {
            out.lines()
                .filter_map(|l| {
                    let (n, s) = l.trim().split_once(' ')?;
                    Some((n.to_owned(), s.trim().parse().ok()?))
                })
                .collect()
        })
        .unwrap_or_default()
}

/// How a dry run marks a base package the update adds (ADR 0222): a fresh
/// install has it, this machine does not yet.
pub const NEW: &str = "(new)";

/// How a dry run marks a package the update removes because it left the
/// base set (ADR 0223): Simurvan installed it, and nothing that stays
/// needs it.
pub const DROPPED: &str = "(dropped)";

/// Programs every simurvan system needs: without them it cannot update,
/// roll back, or boot. Always checked.
const CORE: [(&str, &str); 4] = [
    ("/usr/bin/pacman", "pacman"),
    ("/usr/bin/snapper", "snapper"),
    ("/usr/lib/systemd/systemd", "systemd"),
    ("/usr/bin/simurvan", "simurvan"),
];

/// The desktop's programs. Checked when they were installed before the
/// update (recorded in the journal), so an update that removes or breaks
/// one is caught, while a machine without a desktop (a test VM) can update.
const DESKTOP: [(&str, &str); 2] = [("/usr/bin/Hyprland", "Hyprland"), ("/usr/bin/qs", "qs")];

/// One thing wrong with the system. `key` names the check, so a problem
/// that was already there before an update is recognised after it even
/// when its message changed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Problem {
    pub key: String,
    pub text: String,
}

fn problem(key: impl Into<String>, text: impl Into<String>) -> Problem {
    Problem {
        key: key.into(),
        text: text.into(),
    }
}

/// The desktop programs installed now.
pub fn present_desktop<E: Exec>(m: &Machine<E>) -> Vec<String> {
    DESKTOP
        .iter()
        .filter(|(path, _)| std::fs::symlink_metadata(m.path(path)).is_ok())
        .map(|(_, name)| (*name).to_owned())
        .collect()
}

/// The health check of a new kernel's trial boot (ADR 0021 decision 6):
/// what [`health`] finds now that the update which brought the kernel did
/// not already have before it ran. The journal keeps that update's desktop
/// programs and known problems after it finished. Without a journal that
/// reads, every problem counts: a trial that cannot be judged is not
/// blessed, and the previous kernel, which did boot, stays the default.
/// That is the conservative reading (audit SYS-03); blessing instead would
/// prune the previous kernel's kept modules on a guess.
pub fn trial_problems<E: Exec>(m: &Machine<E>) -> Vec<Problem> {
    let (desktop, known) = match journal::read(m) {
        Ok(Some(j)) => (j.desktop, j.known),
        _ => (present_desktop(m), Vec::new()),
    };
    health(m, &desktop)
        .into_iter()
        .filter(|p| !known.contains(&p.key))
        .collect()
}

/// Whether a health problem can be the booted kernel's fault, so a trial
/// boot that has it fails (audit SY-20): its modules (`modules:`), its
/// files in `/boot` (`boot:`, `kernel:`, `kernel` when none is installed),
/// a boot entry's files (`entry:`), or a DKMS module missing for it
/// (`dkms:`). Everything else (pacman's database, a program that does not
/// start, `/etc/fstab`) comes with the packages, whichever kernel runs:
/// booting the previous kernel would not fix it, and blaming the new one
/// would keep it from ever being tried again.
pub fn blames_the_kernel(problem: &Problem) -> bool {
    let key = problem.key.as_str();
    key == "kernel"
        || ["modules:", "boot:", "kernel:", "entry:", "dkms:"]
            .iter()
            .any(|p| key.starts_with(p))
}

/// Problems that make the system unsafe to boot or use. Empty means
/// healthy. `desktop` names the desktop programs that must work (see
/// [`present_desktop`]).
///
/// A program counts as working only when it is an executable file that
/// starts and loads all its libraries (`--version` exits 0). Beyond
/// programs: pacman's database must be consistent, every installed kernel
/// must have its modules index, kernel and a non-empty initramfs in
/// `/boot`, every boot loader entry's files must exist, and `/etc/fstab`
/// and `/etc/passwd` must still describe a bootable system.
pub fn health<E: Exec>(m: &Machine<E>, desktop: &[String]) -> Vec<Problem> {
    let mut problems = Vec::new();
    if let Err(e) = m.exec.output("pacman", &["-Dk"]) {
        problems.push(problem(
            "pacman-db",
            format!("pacman database check failed: {e}"),
        ));
    }
    problems.extend(kernel_problems(m));
    problems.extend(dkms_problems(m));
    problems.extend(entry_problems(m));
    problems.extend(config_problems(m));
    let wanted = DESKTOP
        .iter()
        .filter(|(_, name)| desktop.iter().any(|d| d == name));
    for (path, name) in CORE.iter().chain(wanted) {
        if let Some(p) = program_problem(m, path, name) {
            problems.push(p);
        }
    }
    problems
}

fn program_problem<E: Exec>(m: &Machine<E>, path: &str, name: &str) -> Option<Problem> {
    use std::os::unix::fs::PermissionsExt;
    let key = format!("program:{name}");
    match std::fs::metadata(m.path(path)) {
        Err(_) => Some(problem(key, format!("{name} is missing ({path})"))),
        Ok(meta) if !meta.is_file() || meta.permissions().mode() & 0o111 == 0 => Some(problem(
            key,
            format!("{name} is not an executable file ({path})"),
        )),
        Ok(_) => m
            .exec
            .output(path, &["--version"])
            .err()
            .map(|e| problem(key, format!("{name} does not start: {e}"))),
    }
}

/// `before`'s problems split out of `after`: (new ones, as reasons to undo;
/// ones that were already there, as warnings).
fn split_new(before: &[Problem], after: Vec<Problem>) -> (Vec<String>, Vec<String>) {
    let (old, new): (Vec<Problem>, Vec<Problem>) = after
        .into_iter()
        .partition(|p| before.iter().any(|b| b.key == p.key));
    (
        new.into_iter().map(|p| p.text).collect(),
        old.into_iter().map(|p| p.text).collect(),
    )
}

/// Every installed kernel (a `/usr/lib/modules/*/pkgbase`) must have its
/// modules index, and its kernel and a non-empty initramfs in `/boot`, or
/// its boot entry cannot start or cannot load modules.
fn kernel_problems<E: Exec>(m: &Machine<E>) -> Vec<Problem> {
    let modules = m.path("/usr/lib/modules");
    let mut found: Vec<(String, std::path::PathBuf)> = std::fs::read_dir(&modules)
        .map(|d| {
            d.filter_map(Result::ok)
                .filter_map(|e| {
                    std::fs::read_to_string(e.path().join("pkgbase"))
                        .ok()
                        .map(|s| (s.trim().to_owned(), e.path()))
                })
                .filter(|(s, _)| !s.is_empty())
                .collect()
        })
        .unwrap_or_default();
    found.sort();
    let mut problems = Vec::new();
    if found.is_empty() {
        problems.push(problem(
            "kernel",
            "no kernel is installed (/usr/lib/modules/*/pkgbase)",
        ));
        return problems;
    }
    for (base, dir) in &found {
        if !dir.join("modules.dep").is_file() {
            let ver = dir
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_default();
            problems.push(problem(
                format!("modules:{ver}"),
                format!("/usr/lib/modules/{ver}/modules.dep is missing: depmod did not run, modules of {base} cannot load"),
            ));
        }
    }
    let mut bases: Vec<&String> = found.iter().map(|(b, _)| b).collect();
    bases.dedup();
    let boot = m.path(boot::BOOT_DIR);
    for b in bases {
        for f in [format!("vmlinuz-{b}"), format!("initramfs-{b}.img")] {
            let size = std::fs::metadata(boot.join(&f))
                .ok()
                .filter(std::fs::Metadata::is_file)
                .map(|md| md.len());
            match size {
                None => problems.push(problem(
                    format!("boot:{f}"),
                    format!("/boot/{f} is missing for the installed kernel {b}"),
                )),
                Some(0) => {
                    problems.push(problem(format!("boot:{f}"), format!("/boot/{f} is empty")));
                }
                Some(_) => {}
            }
        }
    }
    problems
}

/// The modules the hardware plan's rows build with DKMS (ADR 0068 decision
/// 3), missing for an installed kernel, as of now under `m`'s root: one
/// [`crate::dkms::Gap`] per module and kernel. Only rows whose packages are
/// installed count. No signature is checked: the machine-local Secure Boot
/// key does not exist yet (ADR 0053; [`crate::dkms::Signer`]).
pub fn dkms_gaps<E: Exec>(m: &Machine<E>) -> Vec<crate::dkms::Gap> {
    crate::dkms::gaps(&m.path("/"), &dkms_modules(m), None)
}

/// The modules the hardware plan builds with DKMS whose rows' packages are
/// installed under `m`'s root (ADR 0068 decision 3).
fn dkms_modules<E: Exec>(m: &Machine<E>) -> Vec<String> {
    let root = m.path("/");
    crate::hardware_rows::read(&root)
        .map(|rows| {
            crate::hardware_rows::dkms_modules(&rows, &crate::hardware_rows::installed_names(&root))
        })
        .unwrap_or_default()
}

/// [`dkms_gaps`] as health problems, keyed by module and kernel package:
/// a kernel that had its module before an update and lacks it after is a
/// new problem, so the update is undone and the kernel held back (ADR 0068
/// decision 3, as ADR 0043 decision 6 holds it for NVIDIA's modules).
fn dkms_problems<E: Exec>(m: &Machine<E>) -> Vec<Problem> {
    dkms_gaps(m)
        .into_iter()
        .map(|g| problem(g.key(), format!("{}: {}", g.text(), g.action())))
        .collect()
}

/// Every file a boot loader entry names must be in `/boot`.
fn entry_problems<E: Exec>(m: &Machine<E>) -> Vec<Problem> {
    let boot = m.path(boot::BOOT_DIR);
    let mut files = boot::entry_files(&boot);
    files.extend(crate::limine::entry_files(&boot));
    files
        .into_iter()
        .filter(|(_, f)| {
            std::fs::metadata(boot.join(f)).map_or(true, |md| !md.is_file() || md.len() == 0)
        })
        .map(|(entry, f)| {
            problem(
                format!("entry:{entry}:{f}"),
                format!("the boot entry {entry} needs /boot/{f}, which is missing or empty"),
            )
        })
        .chain(limine_kernel_problems(m.arch, &boot))
        .collect()
}

/// Kernels Limine's entries start must be kernel images of the machine's
/// architecture ([`crate::Arch::is_kernel_image`]: an x86 bzImage's boot
/// protocol signature, an arm64 Image's or EFI zboot image's header):
/// Limine refuses an image without it ("PANIC: linux: Invalid kernel
/// signature") and then waits for a key, so a trial of a corrupted vmlinuz
/// would not come back by itself (Limine probe, PR #63). Caught here, the
/// update is undone before the reboot. On aarch64 the x86 signature made
/// every kernel look corrupt (audit SY-7).
fn limine_kernel_problems(arch: crate::Arch, boot: &std::path::Path) -> Vec<Problem> {
    let mut seen = std::collections::BTreeSet::new();
    crate::limine::entry_files(boot)
        .into_iter()
        .filter(|(_, f)| {
            std::path::Path::new(f)
                .file_name()
                .is_some_and(|n| n.to_string_lossy().starts_with("vmlinuz"))
        })
        .filter(|(_, f)| seen.insert(f.clone()))
        .filter_map(|(entry, f)| {
            let p = boot.join(&f);
            let ok = std::fs::File::open(&p).is_ok_and(|h| {
                use std::io::Read;
                let mut head = Vec::with_capacity(crate::Arch::KERNEL_HEAD);
                h.take(crate::Arch::KERNEL_HEAD as u64)
                    .read_to_end(&mut head)
                    .is_ok()
                    && arch.is_kernel_image(&head)
            });
            // A missing or empty file is already named above.
            let present = std::fs::metadata(&p).is_ok_and(|md| md.is_file() && md.len() > 0);
            (present && !ok).then(|| {
                problem(
                    format!("kernel:{f}"),
                    format!(
                        "/boot/{f}, which the boot entry {entry} starts, is not a Linux kernel image (no boot signature): it would not boot"
                    ),
                )
            })
        })
        .collect()
}

/// The files the boot itself reads must still make sense.
fn config_problems<E: Exec>(m: &Machine<E>) -> Vec<Problem> {
    let mut problems = Vec::new();
    let fstab = std::fs::read_to_string(m.path("/etc/fstab")).unwrap_or_default();
    let mounts_root = fstab.lines().any(|l| {
        let f: Vec<&str> = l.split_whitespace().collect();
        !l.trim_start().starts_with('#') && f.len() >= 3 && f[1] == "/"
    });
    if !mounts_root {
        problems.push(problem(
            "fstab",
            "/etc/fstab is missing or mounts nothing at /",
        ));
    }
    let passwd = std::fs::read_to_string(m.path("/etc/passwd")).unwrap_or_default();
    if !passwd.lines().any(|l| l.starts_with("root:")) {
        problems.push(problem(
            "passwd",
            "/etc/passwd is missing or has no root user",
        ));
    }
    problems
}

/// [`state::converge`] after pacman: what it changed, or `None` when it
/// failed (a reason to undo, and something may have changed already).
fn converge_state<E: Exec>(
    m: &Machine<E>,
    scope: state::Scope,
    reasons: &mut Vec<String>,
) -> Option<state::Converged> {
    match state::converge_in(m, scope) {
        Ok(done) => Some(done),
        Err(e) => {
            reasons.push(format!(
                "could not bring the machine's state up to date: {e}"
            ));
            None
        }
    }
}

/// A state fact is on disk but not in the running system (a kernel
/// parameter waits for the next boot).
fn state_needs_reboot<E: Exec>(m: &Machine<E>) -> bool {
    state::check(m)
        .iter()
        .any(|r| matches!(r.status, state::Status::Reboot(_)))
}

/// After an update: the running kernel's package is gone (it was
/// upgraded), so the next boot starts another kernel. Its modules may still
/// load from a kept copy ([`crate::modules`]), so this asks for a reboot "when
/// convenient", never forces one.
fn reboot_needed<E: Exec>(m: &Machine<E>) -> bool {
    running_release(m).is_some_and(|r| {
        !m.path(crate::modules::MODULES).join(&r).is_dir() || crate::modules::is_kept(m, &r)
    })
}

/// At boot, after recovery: the running kernel has no modules on disk at
/// all, so the machine cannot load a driver until it reboots. A kept copy
/// is not missing: it is how the previous kernel's slot runs (ADR 0021),
/// and rebooting from it would leave the fallback the moment it is used.
fn modules_missing<E: Exec>(m: &Machine<E>) -> bool {
    running_release(m).is_some_and(|r| !m.path(crate::modules::MODULES).join(r).is_dir())
}

fn running_release<E: Exec>(m: &Machine<E>) -> Option<String> {
    std::fs::read_to_string(m.path("/proc/sys/kernel/osrelease"))
        .ok()
        .map(|r| r.trim().to_owned())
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
    use crate::layout::tests::good_root;
    use std::path::{Path, PathBuf};

    const PRE: &str = "snapper --no-dbus -c root create --type pre --print-number --userdata important=yes --description simurvan update";
    const PACMAN: &str = "env SNAP_PAC_SKIP=y pacman -Su --noconfirm";
    const SYNC: &str = "pacman -Sy";
    const QSNAP: &str = "pacman -Q simurvan-snapshot";
    const DF: &str = "df --output=avail -B1 /";
    const PRUNE: [&str; 2] = [
        "snapper --no-dbus --jsonout -c root list",
        "snapper --no-dbus -c root cleanup number",
    ];

    /// What `snapper list` shows when no update older than the kept ones
    /// is there: [`snapper::prune`] deletes nothing.
    const NO_OLDER_UPDATES: &str = r#"{"root":[]}"#;

    fn post(pre: u32) -> String {
        post_as(pre, "simurvan update")
    }
    fn post_as(pre: u32, description: &str) -> String {
        format!(
            "snapper --no-dbus -c root create --type post --pre-number {pre} --print-number --userdata important=yes --description {description}"
        )
    }

    fn write(r: &Path, rel: &str, s: &str) {
        let p = r.join(rel);
        assert!(std::fs::create_dir_all(p.parent().unwrap_or(r)).is_ok());
        assert!(std::fs::write(&p, s).is_ok());
    }

    /// A `pacman` process `pid` holding this root's database lock, as
    /// libalpm does from its lock to its unlock.
    fn holds_lock(r: &Path, pid: u32) {
        write(r, &format!("proc/{pid}/comm"), "pacman\n");
        write(r, "var/lib/pacman/db.lck", "");
        let fd = r.join(format!("proc/{pid}/fd"));
        assert!(std::fs::create_dir_all(&fd).is_ok());
        assert!(std::os::unix::fs::symlink(r.join("var/lib/pacman/db.lck"), fd.join("3")).is_ok());
        open_on(r, pid, 3, "36");
    }

    /// Process `pid`'s fd `n` is open on mount `mnt_id`, as procfs shows it
    /// in `/proc/PID/fdinfo/N`; the process sees this machine's mounts
    /// (mount 36 is its root, on this root's filesystem `0:30`).
    fn open_on(r: &Path, pid: u32, n: u32, mnt_id: &str) {
        write(
            r,
            &format!("proc/{pid}/fdinfo/{n}"),
            &format!("pos:\t0\nflags:\t02100002\nmnt_id:\t{mnt_id}\nino:\t7\n"),
        );
        write(
            r,
            &format!("proc/{pid}/mountinfo"),
            crate::layout::tests::MOUNTINFO,
        );
    }

    fn executable(r: &Path, rel: &str) {
        use std::os::unix::fs::PermissionsExt;
        write(r, rel, "#!/bin/true\n");
        assert!(
            std::fs::set_permissions(r.join(rel), std::fs::Permissions::from_mode(0o755)).is_ok()
        );
    }

    /// A healthy simurvan machine: the layout, root, kernel 6.17 installed
    /// and running with its modules index, the core programs, the snapper
    /// filter, and no desktop programs.
    fn setup() -> Option<tempfile::TempDir> {
        let t = tempfile::tempdir().ok()?;
        let r = t.path();
        good_root(r);
        write_boot(r, "k6.17");
        write(r, "proc/self/status", "Uid:\t0\t0\t0\t0\n");
        write(r, "proc/sys/kernel/osrelease", "6.17.0-arch1-1\n");
        write(r, "usr/lib/modules/6.17.0-arch1-1/pkgbase", "linux\n");
        write(r, "usr/lib/modules/6.17.0-arch1-1/modules.dep", "");
        write(r, "etc/passwd", "root:x:0:0::/root:/bin/bash\n");
        write(
            r,
            "etc/snapper/filters/simurvan.txt",
            "/var/lib/simurvan/update\n",
        );
        for (path, _) in CORE {
            executable(r, path.trim_start_matches('/'));
        }
        Some(t)
    }

    #[test]
    fn the_install_is_watched_in_the_log_pacman_writes() {
        // Review on #397: a `LogFile` set in pacman.conf is the one read.
        let t = tempfile::tempdir().expect("a temporary folder");
        let m = machine(
            t.path(),
            Script::default().out("pacman-conf LogFile", "/srv/logs/pacman.log\n"),
        );
        assert_eq!(pacman_log(&m), "/srv/logs/pacman.log");
        // pacman-conf cannot say: the usual place.
        let m = machine(
            t.path(),
            Script::default().fail("pacman-conf LogFile", "no"),
        );
        assert_eq!(pacman_log(&m), PACMAN_LOG);
    }

    fn machine(r: &Path, s: Script) -> Machine<Script> {
        Machine {
            root: r.to_owned(),
            exec: s,
            arch: crate::Arch::X86_64,
        }
    }

    /// The calls of a health check that finds nothing wrong.
    fn healthy(s: Script, desktop: &[&str]) -> Script {
        let mut s = s.out("pacman -Dk", "");
        for (path, _) in CORE {
            s = s.out(&format!("{path} --version"), "ok");
        }
        for (path, name) in DESKTOP {
            if desktop.contains(&name) {
                s = s.out(&format!("{path} --version"), "ok");
            }
        }
        s
    }

    /// The calls before pacman: free space, health before, the pre snapshot.
    fn begin(desktop: &[&str], pre: u32) -> Script {
        healthy(
            Script::default()
                .out(DF, "Avail\n53687091200\n")
                .out(SYNC, "")
                .fail(QSNAP, "error: package 'simurvan-snapshot' was not found"),
            desktop,
        )
        .out(PRE, &format!("{pre}\n"))
    }

    fn phase(r: &Path) -> String {
        std::fs::read_to_string(r.join("var/lib/simurvan/update/journal"))
            .unwrap_or_default()
            .lines()
            .find_map(|l| l.strip_prefix("phase="))
            .unwrap_or("")
            .to_owned()
    }

    fn journal_at(r: &Path, text: &str) {
        write(r, "var/lib/simurvan/update/journal", text);
    }

    /// pacman databases in snapshots `pre` and `post`: the update took the
    /// canary from 2-1 to 3-1. Returns the `cp` call undo makes.
    fn snap_dbs(r: &Path, pre: u32, post: Option<u32>) -> String {
        let pre_root = r.join(format!(".snapshots/{pre}/snapshot"));
        let post_root = post.map_or_else(
            || r.to_owned(),
            |post| r.join(format!(".snapshots/{post}/snapshot")),
        );
        crate::pkgfiles::tests::add_pkg(
            &pre_root,
            "canary",
            "2-1",
            &["usr/", "usr/bin/", "usr/bin/qs"],
        );
        crate::pkgfiles::tests::add_pkg(
            &post_root,
            "canary",
            "3-1",
            &["usr/", "usr/bin/", "usr/bin/qs"],
        );
        let _ = std::fs::create_dir_all(pre_root.join("usr/bin"));
        let _ = std::fs::write(pre_root.join("usr/bin/qs"), "good");
        let copy = pre_root.join("var/lib/simurvan/boot");
        let _ = std::fs::create_dir_all(&copy);
        for f in [
            "vmlinuz-linux",
            "initramfs-linux.img",
            "initramfs-linux-fallback.img",
        ] {
            let _ = std::fs::write(copy.join(f), "k6.17");
        }
        format!(
            "env -C {} cp -a --reflink=auto --remove-destination --parents -t {} -- usr/bin/qs",
            pre_root.display(),
            r.display()
        )
    }

    fn opts() -> Options {
        Options {
            dry_run: false,
            yes: true,
            snapshot: true,
            keep_snapshots: Some(10),
            add: Vec::new(),
            state_only: false,
        }
    }

    /// What pacman does to the fake root on a kernel upgrade.
    fn upgrade_kernel(r: PathBuf) -> impl Fn() {
        move || {
            let _ = std::fs::remove_dir_all(r.join("usr/lib/modules/6.17.0-arch1-1"));
            let d = r.join("usr/lib/modules/6.18.0-arch1-1");
            let _ = std::fs::create_dir_all(&d);
            let _ = std::fs::write(d.join("pkgbase"), "linux\n");
            let _ = std::fs::write(d.join("modules.dep"), "");
            for f in ["vmlinuz-linux", "initramfs-linux.img"] {
                let _ = std::fs::write(r.join("boot").join(f), "k6.18");
            }
        }
    }

    /// What `snapper undochange` does to the modules after `upgrade_kernel`.
    fn undo_kernel(r: PathBuf) -> impl Fn() {
        move || {
            let _ = std::fs::remove_dir_all(r.join("usr/lib/modules/6.18.0-arch1-1"));
            let d = r.join("usr/lib/modules/6.17.0-arch1-1");
            let _ = std::fs::create_dir_all(&d);
            let _ = std::fs::write(d.join("pkgbase"), "linux\n");
            let _ = std::fs::write(d.join("modules.dep"), "");
        }
    }

    fn read(p: &Path) -> String {
        std::fs::read_to_string(p).unwrap_or_default()
    }

    /// ADR 0257: an update that ends kept leaves the day it started in a
    /// mark of its own, and a later one that changed nothing (it replaces
    /// the journal) or was undone leaves that mark as it was, so About
    /// still says when the system was last updated.
    #[test]
    fn the_last_kept_update_outlives_a_later_one_that_changed_nothing() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let m = machine(r, Script::default());
        let entry = |started| Entry {
            started,
            phase: Phase::Started,
            desktop: Vec::new(),
            known: Vec::new(),
            root: None,
            boot: None,
        };
        let mark = r.join(journal::LAST_UPDATED.trim_start_matches('/'));
        finish(&m, &mut entry(1_765_000_000), "updated, snapshots 4..5");
        assert_eq!(read(&mark), "1765000000\n");
        finish(&m, &mut entry(1_765_100_000), "nothing changed");
        finish(&m, &mut entry(1_765_200_000), "undone: x");
        finish(&m, &mut entry(1_765_300_000), "stopped: y");
        assert_eq!(read(&mark), "1765000000\n");
        assert_eq!(phase(r), "finished");
        finish(&m, &mut entry(1_765_400_000), "updated, snapshots 8..9");
        assert_eq!(read(&mark), "1765400000\n");
    }

    #[test]
    fn healthy_upgrade_keeps_changes_and_prunes() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = healthy(
            begin(&[], 10)
                .effect(PACMAN, upgrade_kernel(r.to_owned()), Reply::Code(0))
                .out(&post(10), "11\n")
                .out(
                    "snapper --no-dbus -c root status 10..11",
                    "c..... /usr/lib/modules\n",
                ),
            &[],
        )
        .out(PRUNE[0], NO_OLDER_UPDATES)
        .out(PRUNE[1], "");
        let m = machine(r, s);
        assert_eq!(
            run(&m, &opts()).ok(),
            Some(Outcome::Updated {
                pre: 10,
                post: 11,
                reboot: true,
                skipped: Vec::new(),
                warnings: vec![],
                state: vec![],
                held: vec![],
            })
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(
            read(&r.join("var/lib/simurvan/boot/vmlinuz-linux")),
            "k6.18"
        );
        assert_eq!(phase(r), "finished");
    }

    /// Audit RX-SY-9: the journal cannot record a healthy update as
    /// verified (its commit point). Nothing after it runs: no prune, the
    /// fallback and the boot config's copy from before stay for the undo
    /// the next boot makes, and the run fails saying so.
    #[test]
    fn an_update_its_journal_cannot_mark_verified_keeps_its_way_back() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let journal = r.join(crate::journal::PATH.trim_start_matches('/'));
        let jam = journal.clone();
        let s = healthy(
            begin(&[], 10)
                .effect(PACMAN, upgrade_kernel(r.to_owned()), Reply::Code(0))
                .out(&post(10), "11\n")
                .effect(
                    "snapper --no-dbus -c root status 10..11",
                    move || {
                        // From here on no journal write can land.
                        let _ = std::fs::remove_file(&jam);
                        let _ = std::fs::create_dir_all(jam.join("in-the-way"));
                    },
                    Reply::Out("c..... /usr/lib/modules\n".into()),
                ),
            &[],
        );
        let m = machine(r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(&got, Err(Error::NotPutBack(why))
                if why.contains("could not record it as kept") && why.contains("snapshot 10")),
            "{got:?}"
        );
        let seen = m.exec.seen();
        assert!(!seen.iter().any(|c| c.as_str() == PRUNE[0]), "{seen:?}");
        assert!(journal.is_dir());
    }

    /// Audit SY-14: `keep_snapshots = 1` keeps the update that just
    /// finished and deletes the one before it, pair and all; it was raised
    /// to two snapshots (one update) and written into snapper's config as
    /// `NUMBER_LIMIT`, over the admin's.
    #[test]
    fn an_update_keeps_the_snapshots_of_as_many_updates_as_keep_snapshots_names() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let listed = r#"{"root":[
            {"number":1,"type":"single","description":"Simurvan as installed"},
            {"number":4,"type":"pre","description":"simurvan update","userdata":{"important":"yes"}},
            {"number":5,"type":"post","pre-number":4,"description":"simurvan update","userdata":{"important":"yes"}},
            {"number":10,"type":"pre","description":"simurvan update","userdata":{"important":"yes"}},
            {"number":11,"type":"post","pre-number":10,"description":"simurvan update","userdata":{"important":"yes"}}
        ]}"#;
        let s = healthy(
            begin(&[], 10)
                .effect(PACMAN, upgrade_kernel(r.to_owned()), Reply::Code(0))
                .out(&post(10), "11\n")
                .out(
                    "snapper --no-dbus -c root status 10..11",
                    "c..... /usr/lib/modules\n",
                ),
            &[],
        )
        .out(PRUNE[0], listed)
        .out("snapper --no-dbus -c root delete 4 5", "")
        .out(PRUNE[1], "");
        let m = machine(r, s);
        let one_update = Options {
            keep_snapshots: Some(1),
            ..opts()
        };
        let outcome = run(&m, &one_update);
        assert!(
            matches!(
                outcome,
                Ok(Outcome::Updated {
                    pre: 10,
                    post: 11,
                    ref warnings,
                    ..
                }) if warnings.is_empty()
            ),
            "{outcome:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(
            !m.exec.seen().iter().any(|c| c.contains("set-config")),
            "{:?}",
            m.exec.seen()
        );
    }

    /// ADR 0096: a root service with no usable machine system.toml asks
    /// for no retention; the update deletes none of its snapshots and keeps
    /// snapper's limit (it must not be set to the default 10, which deleted
    /// the snapshots a person kept, CR-01): snapper only cleans up to it.
    #[test]
    fn an_update_with_no_retention_asked_keeps_snappers_limit() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = healthy(
            begin(&[], 10)
                .effect(PACMAN, upgrade_kernel(r.to_owned()), Reply::Code(0))
                .out(&post(10), "11\n")
                .out(
                    "snapper --no-dbus -c root status 10..11",
                    "c..... /usr/lib/modules\n",
                ),
            &[],
        )
        .out(PRUNE[1], "");
        let m = machine(r, s);
        let no_limit = Options {
            keep_snapshots: None,
            ..opts()
        };
        assert!(matches!(
            run(&m, &no_limit),
            Ok(Outcome::Updated {
                pre: 10,
                post: 11,
                ..
            })
        ));
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(
            !m.exec.seen().iter().any(|c| c.contains("set-config")),
            "{:?}",
            m.exec.seen()
        );
    }

    /// fstrim.timer installed and not enabled: the state fact `fstrim`
    /// differs (ADR 0029).
    fn fstrim_installed(r: &Path) {
        write(r, "usr/lib/systemd/system/fstrim.timer", "[Timer]\n");
    }

    fn enable_fstrim(r: PathBuf) -> impl Fn() {
        move || {
            let w = r.join("etc/systemd/system/timers.target.wants");
            let _ = std::fs::create_dir_all(&w);
            let _ = std::os::unix::fs::symlink(
                "/usr/lib/systemd/system/fstrim.timer",
                w.join("fstrim.timer"),
            );
        }
    }

    #[test]
    fn the_machines_state_is_brought_up_to_date_inside_the_snapshot_pair() {
        let t = setup().expect("test fixture");
        let r = t.path();
        fstrim_installed(r);
        // Nothing to upgrade, and snapper sees no change: the state change
        // alone still goes through the health check and is reported.
        let s = healthy(
            begin(&[], 40)
                .code(PACMAN, 0)
                .effect(
                    "systemctl enable --quiet fstrim.timer",
                    enable_fstrim(r.to_owned()),
                    Reply::Out(String::new()),
                )
                .out(&post(40), "41\n")
                .out("snapper --no-dbus -c root status 40..41", ""),
            &[],
        )
        .out(PRUNE[0], NO_OLDER_UPDATES)
        .out(PRUNE[1], "");
        let m = machine(r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(&got, Ok(Outcome::Updated { pre: 40, post: 41, state, .. })
                if state.len() == 1 && state[0].starts_with("fstrim:")),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(phase(r), "finished");
    }

    /// Audit SY-8: a state fact whose failure cannot stop the next boot
    /// (here the weekly TRIM timer) undid every update, security updates
    /// included, for as long as it failed. It is left as it was, named,
    /// written down for the next try, and the upgrade is kept (ADR 0131).
    #[test]
    fn a_fact_that_cannot_stop_the_next_boot_no_longer_undoes_the_update() {
        let t = setup().expect("test fixture");
        let r = t.path();
        fstrim_installed(r);
        let s = healthy(
            begin(&[], 50)
                .effect(PACMAN, upgrade_kernel(r.to_owned()), Reply::Code(0))
                .fail("systemctl enable --quiet fstrim.timer", "no such unit")
                .out(&post(50), "51\n")
                .out(
                    "snapper --no-dbus -c root status 50..51",
                    "c..... /usr/lib/modules\n",
                ),
            &[],
        )
        .out(PRUNE[0], NO_OLDER_UPDATES)
        .out(PRUNE[1], "");
        let m = machine(r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(
                &got,
                Ok(Outcome::Updated {
                    pre: 50,
                    post: 51,
                    ..
                })
            ),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(phase(r), "finished");
        assert_eq!(
            read(&r.join("var/lib/simurvan/boot/vmlinuz-linux")),
            "k6.18",
            "the upgrade is kept"
        );
    }

    /// The skipped fact of the update above is said, with why, and written
    /// down for the next update and boot (ADR 0131, R5).
    #[test]
    fn a_skipped_fact_is_named_and_written_down_for_the_next_try() {
        let t = setup().expect("test fixture");
        let r = t.path();
        fstrim_installed(r);
        let s = healthy(
            begin(&[], 50)
                .effect(PACMAN, upgrade_kernel(r.to_owned()), Reply::Code(0))
                .fail("systemctl enable --quiet fstrim.timer", "no such unit")
                .out(&post(50), "51\n")
                .out(
                    "snapper --no-dbus -c root status 50..51",
                    "c..... /usr/lib/modules\n",
                ),
            &[],
        )
        .out(PRUNE[0], NO_OLDER_UPDATES)
        .out(PRUNE[1], "");
        let m = machine(r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(&got, Ok(Outcome::Updated { skipped, state, .. })
                if state.is_empty() && skipped.len() == 1
                    && skipped[0].starts_with("fstrim: ")
                    && skipped[0].contains("no such unit")
                    && skipped[0].contains("tried again")),
            "{got:?}"
        );
        let pending = crate::pending::read(&m);
        assert_eq!(pending.len(), 1, "{pending:?}");
        assert_eq!(
            (pending[0].fact.as_str(), pending[0].attempts),
            ("fstrim", 1)
        );
        assert!(
            !r.join("etc/systemd/system/timers.target.wants/fstrim.timer")
                .exists()
        );
    }

    fn chromium() -> Options {
        Options {
            add: vec!["chromium".into()],
            ..opts()
        }
    }

    #[test]
    fn added_packages_install_inside_the_snapshot_pair_on_the_same_snapshot() {
        // No newer Arch snapshot is installed and nothing else is upgraded:
        // only the named package, inside the pair, with the health check.
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = healthy(
            healthy(
                Script::default()
                    .out(DF, "Avail\n53687091200\n")
                    .out(SYNC, "")
                    .code("pacman -Qqu", 1),
                &[],
            )
            .out(PRE, "20\n")
            .code(
                "env SNAP_PAC_SKIP=y pacman -S --needed chromium --noconfirm",
                0,
            )
            .out(&post(20), "21\n")
            .out(
                "snapper --no-dbus -c root status 20..21",
                "+..... /usr/bin/chromium\n",
            ),
            &[],
        )
        .out(PRUNE[0], NO_OLDER_UPDATES)
        .out(PRUNE[1], "");
        let m = machine(r, s);
        assert_eq!(
            run(&m, &chromium()).ok(),
            Some(Outcome::Updated {
                pre: 20,
                post: 21,
                reboot: false,
                skipped: Vec::new(),
                warnings: vec![],
                state: vec![],
                held: vec![],
            })
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(phase(r), "finished");
    }

    /// The record of a row left for later (ADR 0045) or found at boot
    /// (ADR 0046): thermald, its service and a module line.
    fn thermald_later(r: &Path) {
        write(
            r,
            "var/lib/simurvan/hardware-plan.json",
            r#"{"format":4,"rows":[{"row":"intel-thermald","reason":"r","status":"pending","later":true,"packages":["thermald"],"nonfree":[],"cmdline":[],"modprobe":["options x y=1"],"services":["thermald.service"]}]}"#,
        );
    }

    /// What pacman does installing thermald.
    fn install_thermald(r: PathBuf) -> impl Fn() {
        move || {
            crate::pkgfiles::tests::add_pkg(
                &r,
                "thermald",
                "2.5-1",
                &["usr/lib/systemd/system/thermald.service"],
            );
            write(
                &r,
                "usr/lib/systemd/system/thermald.service",
                "[Service]\nExecStart=/x\n[Install]\nWantedBy=multi-user.target\n",
            );
        }
    }

    fn enable_thermald(r: PathBuf) -> impl Fn() {
        move || {
            let w = r.join("etc/systemd/system/multi-user.target.wants");
            let _ = std::fs::create_dir_all(&w);
            let _ = std::os::unix::fs::symlink(
                "/usr/lib/systemd/system/thermald.service",
                w.join("thermald.service"),
            );
        }
    }

    /// The calls of `simurvan update --add thermald` up to pacman.
    fn add_thermald(pre: u32) -> Script {
        healthy(
            Script::default()
                .out(DF, "Avail\n53687091200\n")
                .out(SYNC, "")
                .code("pacman -Qqu", 1),
            &[],
        )
        .out(PRE, &format!("{pre}\n"))
    }

    const ADD_THERMALD: &str = "env SNAP_PAC_SKIP=y pacman -S --needed thermald --noconfirm";

    #[test]
    fn a_later_rows_service_and_module_lines_come_with_its_packages_in_the_pair() {
        // simurvan-hardware-later's update: the row's package, then its
        // service enabled and its module lines written with the initramfs
        // built again, all before the post snapshot and the health check.
        let t = setup().expect("test fixture");
        let r = t.path();
        thermald_later(r);
        let s = healthy(
            add_thermald(60)
                .effect(ADD_THERMALD, install_thermald(r.to_owned()), Reply::Code(0))
                .out("mkinitcpio -P", "")
                .effect(
                    "systemctl enable --quiet thermald.service",
                    enable_thermald(r.to_owned()),
                    Reply::Out(String::new()),
                )
                .out(&post(60), "61\n")
                .out(
                    "snapper --no-dbus -c root status 60..61",
                    "+..... /usr/bin/thermald\n",
                ),
            &[],
        )
        .out(PRUNE[0], NO_OLDER_UPDATES)
        .out(PRUNE[1], "");
        let m = machine(r, s);
        let got = run(
            &m,
            &Options {
                add: vec!["thermald".into()],
                ..opts()
            },
        );
        assert!(
            matches!(&got, Ok(Outcome::Updated { pre: 60, post: 61, state, .. })
                if state.len() == 2 && state[0].starts_with("modprobe:") && state[1].starts_with("services:")),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(
            read(&r.join("etc/modprobe.d/simurvan-hardware.conf"))
                .ends_with("\n# intel-thermald: r\noptions x y=1\n")
        );
        assert_eq!(phase(r), "finished");
    }

    #[test]
    fn a_later_row_whose_initramfs_cannot_be_built_is_undone_whole() {
        let t = setup().expect("test fixture");
        let r = t.path();
        thermald_later(r);
        let cp = snap_dbs(r, 70, Some(71));
        let s = healthy(
            add_thermald(70)
                .effect(ADD_THERMALD, install_thermald(r.to_owned()), Reply::Code(0))
                .fail("mkinitcpio -P", "==> ERROR: no room")
                .out(&post(70), "71\n")
                .out("snapper --no-dbus -c root status 70..71", "")
                .out("snapper --no-dbus -c root undochange 70..71", "")
                .out(&cp, ""),
            &[],
        );
        let m = machine(r, s);
        let got = run(
            &m,
            &Options {
                add: vec!["thermald".into()],
                ..opts()
            },
        );
        assert!(
            matches!(&got, Ok(Outcome::Undone { pre: 70, post: Some(71), reasons, .. })
                if reasons.len() == 1 && reasons[0].contains("machine's state") && reasons[0].contains("mkinitcpio")),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(phase(r), "finished");
    }

    #[test]
    fn an_undone_update_keeps_the_data_services_wrote_meanwhile() {
        // ADR 0260: the undo's snapper filter names every data place, of
        // the live root and of the pre snapshot, and nothing a package
        // lists.
        let t = setup().expect("test fixture");
        let r = t.path();
        thermald_later(r);
        let cp = snap_dbs(r, 70, Some(71));
        write(
            r,
            "var/lib/postgres/data/base/1",
            "written during the update",
        );
        write(
            r,
            ".snapshots/70/snapshot/var/lib/gone-since/x",
            "only before",
        );
        crate::pkgfiles::tests::add_pkg(
            &r.join(".snapshots/71/snapshot"),
            "shipped",
            "1-1",
            &["var/lib/shipped/", "var/lib/shipped/defaults.conf"],
        );
        write(r, "var/lib/shipped/defaults.conf", "a package's");
        let s = healthy(
            add_thermald(70)
                .effect(ADD_THERMALD, install_thermald(r.to_owned()), Reply::Code(0))
                .fail("mkinitcpio -P", "==> ERROR: no room")
                .out(&post(70), "71\n")
                .out("snapper --no-dbus -c root status 70..71", "")
                .out("snapper --no-dbus -c root undochange 70..71", "")
                .out(&cp, ""),
            &[],
        );
        let m = machine(r, s);
        let got = run(
            &m,
            &Options {
                add: vec!["thermald".into()],
                ..opts()
            },
        );
        assert!(matches!(&got, Ok(Outcome::Undone { .. })), "{got:?}");
        let filter = read(&r.join("etc/snapper/filters/simurvan-data.txt"));
        let lines: Vec<&str> = filter.lines().filter(|l| l.starts_with('/')).collect();
        assert!(lines.contains(&"/var/lib/postgres"), "{filter}");
        assert!(lines.contains(&"/var/lib/gone-since"), "{filter}");
        assert!(
            !lines.iter().any(|l| l.starts_with("/var/lib/shipped")),
            "{filter}"
        );
        assert!(
            !lines.iter().any(|l| l.starts_with("/var/lib/simurvan")),
            "{filter}"
        );
    }

    /// A row left for later with nothing to install (ADR 0045, ADR 0046):
    /// only a service the system already has and a module line.
    fn state_row_later(r: &Path) {
        write(
            r,
            "var/lib/simurvan/hardware-plan.json",
            r#"{"format":4,"rows":[{"row":"state-only","reason":"r","status":"pending","later":true,"packages":[],"nonfree":[],"cmdline":[],"modprobe":["options dummy numdummies=1"],"services":["thermald.service"]}]}"#,
        );
        write(
            r,
            "usr/lib/systemd/system/thermald.service",
            "[Service]\nExecStart=/x\n[Install]\nWantedBy=multi-user.target\n",
        );
    }

    fn state_only() -> Options {
        Options {
            state_only: true,
            ..opts()
        }
    }

    /// The calls of `simurvan update --state-only` up to the pre snapshot:
    /// no sync, no download, no pacman.
    fn begin_state(pre: u32) -> Script {
        healthy(Script::default().out(DF, "Avail\n53687091200\n"), &[])
            .out(PRE, &format!("{pre}\n"))
    }

    #[test]
    fn a_state_only_update_applies_a_later_row_without_pacman_in_the_pair() {
        // simurvan-hardware-later's update for a row with no packages: its
        // module lines (initramfs built again) and its service, inside a
        // snapshot pair with the health check; pacman never runs.
        let t = setup().expect("test fixture");
        let r = t.path();
        state_row_later(r);
        let s = healthy(
            begin_state(80)
                .out("mkinitcpio -P", "")
                .effect(
                    "systemctl enable --quiet thermald.service",
                    enable_thermald(r.to_owned()),
                    Reply::Out(String::new()),
                )
                .out(&post(80), "81\n")
                .out(
                    "snapper --no-dbus -c root status 80..81",
                    "c..... /etc/modprobe.d/simurvan-hardware.conf\n",
                ),
            &[],
        )
        .out(PRUNE[0], NO_OLDER_UPDATES)
        .out(PRUNE[1], "");
        let m = machine(r, s);
        let got = run(&m, &state_only());
        assert!(
            matches!(&got, Ok(Outcome::Updated { pre: 80, post: 81, state, .. })
                if state.len() == 2 && state[0].starts_with("modprobe:") && state[1].starts_with("services:")),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(
            !m.exec.seen().iter().any(|c| c.contains("pacman -S")
                || c.contains("pacman -Sy")
                || c.contains(PACMAN_FETCH)),
            "{:?}",
            m.exec.seen()
        );
        let conf = read(&r.join("etc/modprobe.d/simurvan-hardware.conf"));
        assert!(
            conf.starts_with(crate::hardware_rows::MODPROBE_MARK)
                && conf.ends_with("\n# state-only: r\noptions dummy numdummies=1\n"),
            "{conf}"
        );
        assert_eq!(phase(r), "finished");
        // Done: a second state-only update finds every fact true and takes
        // no snapshot.
        let m = machine(r, Script::default());
        assert_eq!(run(&m, &state_only()).ok(), Some(Outcome::UpToDate));
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
    }

    #[test]
    fn a_state_only_update_whose_initramfs_cannot_be_built_is_undone() {
        let t = setup().expect("test fixture");
        let r = t.path();
        state_row_later(r);
        let cp = snap_dbs(r, 90, Some(91));
        let s = healthy(
            begin_state(90)
                .fail("mkinitcpio -P", "==> ERROR: no room")
                .out(&post(90), "91\n")
                .out("snapper --no-dbus -c root status 90..91", "")
                .out("snapper --no-dbus -c root undochange 90..91", "")
                .out(&cp, ""),
            &[],
        );
        let m = machine(r, s);
        let got = run(&m, &state_only());
        assert!(
            matches!(&got, Ok(Outcome::Undone { pre: 90, post: Some(91), reasons, .. })
                if reasons.len() == 1 && reasons[0].contains("machine's state") && reasons[0].contains("mkinitcpio")),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(phase(r), "finished");
    }

    #[test]
    fn a_state_only_update_with_nothing_to_do_or_no_snapshots_changes_nothing() {
        let t = setup().expect("test fixture");
        let r = t.path();
        // Every fact holds: up to date, no snapshot, nothing run.
        let m = machine(r, Script::default());
        assert_eq!(run(&m, &state_only()).ok(), Some(Outcome::UpToDate));
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        // A fact differs, but snapshots are off: the facts never change
        // outside a pair.
        state_row_later(r);
        let no_snapshots = Options {
            snapshot: false,
            ..state_only()
        };
        let m = machine(r, Script::default());
        assert!(
            matches!(run(&m, &no_snapshots), Err(Error::Invalid(why)) if why.contains("snapshot_before_update")),
        );
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        // Packages are not a state.
        let with_add = Options {
            add: vec!["thermald".into()],
            ..state_only()
        };
        let m = machine(r, Script::default());
        assert!(matches!(run(&m, &with_add), Err(Error::Invalid(_))));
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        assert!(!r.join("etc/modprobe.d/simurvan-hardware.conf").exists());
    }

    #[test]
    fn a_state_only_update_with_nothing_to_do_keeps_the_skipped_base_packages_on_record() {
        // The boot retry (`--retry-pending`) runs a state-only update; it
        // never runs pacman, so it cannot answer for the base packages: their
        // record (attempts, last error) stays for the next full update. A
        // fact it does look at and finds holding leaves the record.
        let t = setup().expect("test fixture");
        let r = t.path();
        let m = machine(r, Script::default());
        assert!(crate::pending::failed(&m, state::PACKAGES, "mirror down", 100).is_ok());
        assert!(crate::pending::failed(&m, state::PACKAGES, "mirror down again", 200).is_ok());
        assert!(crate::pending::failed(&m, "fstrim", "systemctl failed", 150).is_ok());
        assert_eq!(run(&m, &state_only()).ok(), Some(Outcome::UpToDate));
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        let left = crate::pending::read(&m);
        assert_eq!(
            left.iter()
                .map(|p| (p.fact.as_str(), p.attempts, p.first, p.last, p.why.as_str()))
                .collect::<Vec<_>>(),
            [(state::PACKAGES, 2, 100, 200, "mirror down again")],
            "{left:?}"
        );
    }

    #[test]
    fn added_packages_are_refused_while_an_installed_one_is_behind() {
        // Installing beside an outdated package is a partial upgrade: refused
        // before any snapshot, with nothing changed.
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = Script::default()
            .out(DF, "Avail\n53687091200\n")
            .out(SYNC, "")
            .out("pacman -Qqu", "linux\nmesa\n");
        let m = machine(r, s);
        let refused = run(&m, &chromium());
        assert!(
            matches!(&refused, Err(Error::Busy(why)) if why.contains("partial upgrade") && why.contains("linux mesa")),
            "{refused:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(!r.join("var/lib/simurvan/update/journal").exists());
    }

    #[test]
    fn a_failing_upgrade_check_refuses_added_packages() {
        // `pacman -Qqu` that fails for any reason other than "nothing to
        // upgrade" (exit 1, nothing said) cannot tell what is behind: the
        // added packages are refused, never installed beside outdated ones
        // (audit SYS-10).
        for (reply, why) in [
            (
                Reply::Fail("error: could not open database".into()),
                "could not open database",
            ),
            (Reply::Code(2), ""),
        ] {
            let t = setup().expect("test fixture");
            let r = t.path();
            let s = Script::default()
                .out(DF, "Avail\n53687091200\n")
                .out(SYNC, "");
            s.calls.borrow_mut().push(("pacman -Qqu".into(), reply));
            let m = machine(r, s);
            let refused = run(&m, &chromium());
            assert!(
                matches!(&refused, Err(Error::Failed { program, stderr, .. }) if program == "pacman" && stderr.contains(why)),
                "{refused:?}"
            );
            assert!(m.exec.done(), "{:?}", m.exec.seen());
            assert!(!r.join("var/lib/simurvan/update/journal").exists());
        }
    }

    #[test]
    fn the_transaction_is_an_upgrade_or_the_named_packages() {
        assert_eq!(transaction(&opts(), &[]), ["-Su", "--noconfirm"]);
        assert_eq!(
            transaction(&chromium(), &[]),
            ["-S", "--needed", "chromium", "--noconfirm"]
        );
        assert_eq!(targets(&[], &[]), ["-u"]);
        assert_eq!(
            targets(&["chromium".to_owned()], &[]),
            ["--needed", "chromium"]
        );
        // ADR 0222: base packages a fresh install has ride in the upgrade's
        // own transaction and download, never beside it.
        let fzf = ["fzf".to_owned()];
        assert_eq!(
            transaction(&opts(), &fzf),
            ["-Su", "--needed", "fzf", "--noconfirm"]
        );
        assert_eq!(targets(&[], &fzf), ["-u", "--needed", "fzf"]);
    }

    #[test]
    fn the_journal_says_pacman_while_pacman_runs() {
        // If power is lost while pacman runs, the journal on disk must say
        // so, with the pre snapshot to go back to.
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        let seen = std::rc::Rc::new(std::cell::RefCell::new(String::new()));
        let (r2, seen2) = (r.clone(), seen.clone());
        let s = begin(&[], 12)
            .effect(
                PACMAN,
                move || *seen2.borrow_mut() = read(&r2.join(journal::PATH.trim_start_matches('/'))),
                Reply::Code(1),
            )
            .out(&post(12), "13\n")
            .out("snapper --no-dbus -c root status 12..13", "");
        let m = machine(&r, s);
        assert!(matches!(run(&m, &opts()), Ok(Outcome::Unchanged { .. })));
        let at_pacman = Entry::parse(&seen.borrow()).ok().map(|e| e.phase);
        assert_eq!(at_pacman, Some(Phase::Pacman { pre: 12 }));
    }

    #[test]
    fn failed_pacman_is_undone_with_the_old_kernel() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        let cp = snap_dbs(&r, 20, Some(21));
        let s = healthy(
            begin(&[], 20)
                .effect(PACMAN, upgrade_kernel(r.clone()), Reply::Code(1))
                .out(&post(20), "21\n")
                .out("snapper --no-dbus -c root status 20..21", "c..... /usr\n")
                .effect(
                    "snapper --no-dbus -c root undochange 20..21",
                    undo_kernel(r.clone()),
                    Reply::Out(String::new()),
                )
                .out(&cp, ""),
            &[],
        );
        let m = machine(&r, s);
        assert_eq!(
            run(&m, &opts()).ok(),
            Some(Outcome::Undone {
                pre: 20,
                post: Some(21),
                reasons: vec!["pacman exited with code 1".into()],
                held: Vec::new(),
                warnings: Vec::new(),
            })
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(read(&r.join("boot/vmlinuz-linux")), "k6.17");
        assert_eq!(phase(&r), "finished");
    }

    /// Audit SY-11, ADR 0120: Ctrl+C reaches pacman and simurvan alike.
    /// pacman stops (here during its downloads, exit 1); simurvan used to
    /// die with it, leaving the journal at `pacman` and the fallback armed
    /// until the next boot. It now carries the update to its verdict, the
    /// undo, in the same run.
    #[test]
    fn a_ctrl_c_while_pacman_runs_is_carried_to_the_undo_in_the_same_run() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        let cp = snap_dbs(&r, 20, Some(21));
        let kernel = upgrade_kernel(r.clone());
        let s = healthy(
            begin(&[], 20)
                .signal(
                    PACMAN,
                    signal_hook::consts::SIGINT,
                    Reply::Effect(Box::new(kernel), Box::new(Reply::Code(1))),
                )
                .out(&post(20), "21\n")
                .out("snapper --no-dbus -c root status 20..21", "c..... /usr\n")
                .effect(
                    "snapper --no-dbus -c root undochange 20..21",
                    undo_kernel(r.clone()),
                    Reply::Out(String::new()),
                )
                .out(&cp, ""),
            &[],
        );
        let m = machine(&r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(
                &got,
                Ok(Outcome::Undone {
                    pre: 20,
                    post: Some(21),
                    ..
                })
            ),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(read(&r.join("boot/vmlinuz-linux")), "k6.17");
        assert_eq!(phase(&r), "finished");
    }

    /// The script's programs, with the real machine's word on signals
    /// ([`Exec::interrupted`]'s default): a real Ctrl+C sent to this
    /// process is what the update sees.
    #[derive(Debug)]
    struct RealSignals(Script);

    impl Exec for RealSignals {
        fn output(&self, program: &str, args: &[&str]) -> Result<String, Error> {
            self.0.output(program, args)
        }
        fn live(&self, program: &str, args: &[&str]) -> Result<i32, Error> {
            self.0.live(program, args)
        }
    }

    /// Audit SY-11, ADR 0120: a real SIGINT, sent to the process while
    /// pacman runs, as the terminal sends Ctrl+C. It used to end the
    /// process there (the test binary itself died); the update now goes on
    /// to its undo and finishes the journal.
    #[test]
    fn a_real_ctrl_c_while_pacman_runs_does_not_end_the_update() {
        // SIGINT, as Ctrl+C sends it; SIGTERM, handled the same, when the
        // test runner was started with SIGINT ignored (a background job).
        let sig = crate::interrupt::sendable().expect("SIGINT or SIGTERM not ignored");
        a_real_signal_while_pacman_runs_does_not_end_the_update(sig);
    }

    /// Audit RX-SY-1, ADR 0154: a real SIGHUP while pacman runs, as the
    /// kernel sends it when the terminal window is closed or the SSH link
    /// drops. It ended the process there (the test binary itself died), so
    /// the journal stayed at `pacman` and the next boot undid everything
    /// changed since; the update now goes on to its verdict. (A runner
    /// started under `nohup` ignores SIGHUP, and so does the update then.)
    #[test]
    fn a_real_hangup_while_pacman_runs_does_not_end_the_update() {
        a_real_signal_while_pacman_runs_does_not_end_the_update(signal_hook::consts::SIGHUP);
    }

    /// `sig`, sent for real while pacman runs (which then fails): the
    /// update is undone in the same run and its journal finished.
    fn a_real_signal_while_pacman_runs_does_not_end_the_update(sig: i32) {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        let cp = snap_dbs(&r, 20, Some(21));
        let kernel = upgrade_kernel(r.clone());
        let _one = crate::interrupt::sending();
        let s = healthy(
            begin(&[], 20)
                .effect(
                    PACMAN,
                    move || {
                        kernel();
                        assert!(signal_hook::low_level::raise(sig).is_ok());
                    },
                    Reply::Code(1),
                )
                .out(&post(20), "21\n")
                .out("snapper --no-dbus -c root status 20..21", "c..... /usr\n")
                .effect(
                    "snapper --no-dbus -c root undochange 20..21",
                    undo_kernel(r.clone()),
                    Reply::Out(String::new()),
                )
                .out(&cp, ""),
            &[],
        );
        let m = Machine {
            root: r.clone(),
            exec: RealSignals(s),
            arch: crate::Arch::X86_64,
        };
        let got = run(&m, &opts());
        assert!(
            matches!(
                &got,
                Ok(Outcome::Undone {
                    pre: 20,
                    post: Some(21),
                    ..
                })
            ),
            "{got:?}"
        );
        assert!(m.exec.0.done(), "{:?}", m.exec.0.seen());
        assert_eq!(read(&r.join("boot/vmlinuz-linux")), "k6.17");
        assert_eq!(phase(&r), "finished");
    }

    /// Audit SY-11, ADR 0120: a Ctrl+C before pacman starts (here while
    /// the pre snapshot is taken) stops the update at its last point where
    /// nothing has changed: no pacman, the fallback off, the journal
    /// finished, the lone snapshot deleted.
    #[test]
    fn a_ctrl_c_before_pacman_stops_the_update_with_nothing_changed() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        let s = healthy(
            Script::default()
                .out(DF, "Avail\n53687091200\n")
                .out(SYNC, "")
                .fail(QSNAP, "error: package 'simurvan-snapshot' was not found"),
            &[],
        )
        .signal(PRE, signal_hook::consts::SIGINT, Reply::Out("20\n".into()))
        .out("snapper --no-dbus -c root delete 20", "");
        let m = machine(&r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(&got, Err(Error::Failed { stderr, .. })
                if stderr.contains("Ctrl+C (SIGINT) before pacman started") && stderr.contains("nothing was changed")),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(!m.exec.seen().iter().any(|c| c.contains("pacman -Su")));
        assert!(!fallback::is_armed(&m), "the fallback is off again");
        assert_eq!(phase(&r), "finished");
        assert_eq!(read(&r.join("boot/vmlinuz-linux")), "k6.17");
    }

    /// Audit RX-SY-2: someone runs `pacman -S foo` while the update takes
    /// its pre snapshot. The update's own pacman would fail on the lock
    /// and its undo would run underneath that pacman; it stops before its
    /// own instead, with nothing changed.
    #[test]
    fn a_pacman_started_after_the_checks_stops_the_update_before_its_own() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        let other = r.clone();
        let s = healthy(
            Script::default()
                .out(DF, "Avail\n53687091200\n")
                .out(SYNC, "")
                .fail(QSNAP, "error: package 'simurvan-snapshot' was not found"),
            &[],
        )
        .effect(
            PRE,
            move || {
                write(&other, "proc/4243/comm", "pacman\n");
                write(&other, "var/lib/pacman/db.lck", "");
            },
            Reply::Out("20\n".into()),
        )
        .out("snapper --no-dbus -c root delete 20", "");
        let m = machine(&r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(&got, Err(Error::Busy(why))
                if why.contains("another pacman started") && why.contains("nothing was changed")),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(!m.exec.seen().iter().any(|c| c.contains("pacman -Su")));
        assert!(!fallback::is_armed(&m), "the fallback is off again");
        assert_eq!(phase(&r), "finished");
    }

    /// Audit RX-SY-2: the update's pacman failed (here: another pacman
    /// took the lock between the check and its start). The undo would put
    /// back pacman's database and files underneath that pacman; it waits,
    /// and when that pacman stays, the journal is left for recovery with
    /// the fallback the boot default.
    #[test]
    fn a_failed_update_is_not_undone_underneath_another_pacman() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        let other = r.clone();
        let s = begin(&[], 20)
            .effect(PACMAN, move || holds_lock(&other, 4243), Reply::Code(1))
            .out(&post(20), "21\n")
            .out("snapper --no-dbus -c root status 20..21", "c..... /usr\n");
        let m = machine(&r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(&got, Err(Error::Busy(why))
                if why.contains("another pacman is still running") && why.contains("not undone")),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(!m.exec.seen().iter().any(|c| c.contains("undochange")));
        assert_eq!(phase(&r), "undoing");
        // Once that pacman is done, recovery undoes it.
        assert!(std::fs::remove_dir_all(r.join("proc/4243")).is_ok());
        assert!(!other_pacman_stays(&m));
    }

    /// Audit RV-SYS-4: a pacman that holds no lock (`pacman -Qq`, which
    /// Simurvan's own boot helpers run) is no other pacman: the update
    /// reaches its own. Nor is a pacman in a container, which holds its own
    /// root's lock file; this root's lock, left by a killed pacman, is held
    /// by no one, so the undo of a failed update does not wait.
    #[test]
    fn a_pacman_that_holds_no_lock_does_not_stop_the_update() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        write(&r, "proc/123/comm", "pacman\n");
        write(&r, "proc/123/cmdline", "pacman\0-Qq\0foo\0");
        let s = begin(&[], 20)
            .out(PACMAN, "")
            .out(&post(20), "21\n")
            .out("snapper --no-dbus -c root status 20..21", "");
        let m = machine(&r, s);
        let got = run(&m, &opts());
        assert!(matches!(got, Ok(Outcome::Unchanged { .. })), "{got:?}");
        assert!(m.exec.done(), "{:?}", m.exec.seen());

        // A container's pacman holds its own lock file; ours is stale.
        let other = r.join("var/lib/containers/arch/var/lib/pacman/db.lck");
        write(&r, "var/lib/containers/arch/var/lib/pacman/db.lck", "");
        write(&r, "var/lib/pacman/db.lck", "");
        let fd = r.join("proc/123/fd");
        assert!(std::fs::create_dir_all(&fd).is_ok());
        assert!(std::os::unix::fs::symlink(&other, fd.join("3")).is_ok());
        open_on(&r, 123, 3, "36");
        assert!(!pacman_lock_held(&m));
        assert!(!other_pacman_stays(&m));
        // The same process holding this root's lock is one.
        assert!(std::fs::remove_file(fd.join("3")).is_ok());
        assert!(std::os::unix::fs::symlink(r.join("var/lib/pacman/db.lck"), fd.join("4")).is_ok());
        open_on(&r, 123, 4, "36");
        assert!(pacman_lock_held(&m));
    }

    /// Audit RV-SYS-4: the lock-holder scan stats only an fd whose link names
    /// a `db.lck`; any other open file (one on a dead network mount would
    /// hang the stat) is passed over unread. Here a pacman's fd links to
    /// another name for this root's very lock file (a hard link, the same
    /// device and inode): only a stat could match it, so it counts only if
    /// it was stat'ed.
    #[test]
    fn the_lock_holder_scan_does_not_stat_other_open_files() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        let m = machine(&r, Script::default());
        write(&r, "var/lib/pacman/db.lck", "");
        let other = r.join("var/lib/pacman/lock-link");
        assert!(std::fs::hard_link(r.join("var/lib/pacman/db.lck"), &other).is_ok());
        write(&r, "proc/321/comm", "pacman\n");
        let fd = r.join("proc/321/fd");
        assert!(std::fs::create_dir_all(&fd).is_ok());
        assert!(std::os::unix::fs::symlink(&other, fd.join("3")).is_ok());
        open_on(&r, 321, 3, "36");
        assert!(!pacman_lock_held(&m));
        assert!(!other_pacman_stays(&m));
        // The same process opening the lock by its own name holds it.
        assert!(std::os::unix::fs::symlink(r.join("var/lib/pacman/db.lck"), fd.join("4")).is_ok());
        open_on(&r, 321, 4, "36");
        assert!(pacman_lock_held(&m));
    }

    /// Audit RV7R-1: a `db.lck` open on another filesystem (a container's
    /// overlay, a `pacman -r` on an sshfs or NFS mount, any of which can
    /// hang a stat) is passed over without a stat. Here the fd links to
    /// this root's very lock file, so a stat would match it: it counts
    /// only if it was stat'ed. Its fdinfo names a mount on `0:99`, not
    /// this root's `0:30`.
    #[test]
    fn the_lock_holder_scan_does_not_stat_a_lock_on_another_filesystem() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        let m = machine(&r, Script::default());
        write(&r, "var/lib/pacman/db.lck", "");
        write(&r, "proc/77/comm", "pacman\n");
        let fd = r.join("proc/77/fd");
        assert!(std::fs::create_dir_all(&fd).is_ok());
        assert!(std::os::unix::fs::symlink(r.join("var/lib/pacman/db.lck"), fd.join("3")).is_ok());
        open_on(&r, 77, 3, "91");
        let sshfs = format!(
            "{}91 36 0:99 / /home/me/remote rw,nosuid,nodev - fuse.sshfs me@host: rw\n",
            crate::layout::tests::MOUNTINFO
        );
        write(&r, "proc/77/mountinfo", &sshfs);
        assert!(!pacman_lock_held(&m));
        assert!(!other_pacman_stays(&m));
        // The same fd on this root's filesystem is this root's lock, held.
        open_on(&r, 77, 3, "36");
        assert!(pacman_lock_held(&m));
    }

    /// Audit RV7R-1: a pacman in another mount namespace (a unit with
    /// `ProtectSystem=`, an `arch-chroot`, a container given this root's
    /// `/var/lib/pacman`) has other mount ids, but its mount of this
    /// root's filesystem has the same `major:minor`: its hold on this
    /// root's lock still counts, whichever path it opened it by.
    #[test]
    fn a_lock_holder_in_another_mount_namespace_still_counts() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        let m = machine(&r, Script::default());
        write(&r, "var/lib/pacman/db.lck", "");
        write(&r, "proc/88/comm", "pacman\n");
        let fd = r.join("proc/88/fd");
        assert!(std::fs::create_dir_all(&fd).is_ok());
        assert!(std::os::unix::fs::symlink(r.join("var/lib/pacman/db.lck"), fd.join("3")).is_ok());
        let ns = "\
700 650 0:30 /@ / ro,noatime - btrfs /dev/vda2 rw,subvol=/@
701 700 0:61 / /tmp rw,nosuid - tmpfs tmpfs rw
702 700 0:30 /@/var/lib/pacman /host/pacman rw,noatime - btrfs /dev/vda2 rw,subvol=/@
";
        for mnt_id in ["700", "702"] {
            write(
                &r,
                "proc/88/fdinfo/3",
                &format!("pos:\t0\nflags:\t02100002\nmnt_id:\t{mnt_id}\n"),
            );
            write(&r, "proc/88/mountinfo", ns);
            assert!(pacman_lock_held(&m), "mount {mnt_id}");
        }
        // Its tmpfs is another filesystem: not this root's lock.
        write(&r, "proc/88/fdinfo/3", "pos:\t0\nmnt_id:\t701\n");
        assert!(!pacman_lock_held(&m));
    }

    /// Audit RV7R-1: when a `db.lck`'s filesystem cannot be told (the
    /// process's fdinfo or mountinfo unreadable, its mount not listed, or
    /// this root's own mountinfo unreadable), it counts as held and is not
    /// stat'ed: a wrong "held" makes the undo wait, a wrong "not held"
    /// would undo underneath a live pacman. The fd here links to a
    /// `db.lck` that is gone, so a stat would not count it.
    #[test]
    fn a_lock_whose_filesystem_cannot_be_told_counts_without_a_stat() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        let m = machine(&r, Script::default());
        write(&r, "var/lib/pacman/db.lck", "");
        let fd = r.join("proc/99/fd");
        assert!(std::fs::create_dir_all(&fd).is_ok());
        assert!(std::os::unix::fs::symlink(r.join("gone/db.lck"), fd.join("3")).is_ok());
        // No fdinfo, no mountinfo.
        assert!(pacman_lock_held(&m));
        // Its mount is not in its mountinfo.
        open_on(&r, 99, 3, "500");
        assert!(pacman_lock_held(&m));
        // On this root's filesystem it is stat'ed, and the stat finds no
        // lock; with its mountinfo unreadable it counts again, unstat'ed.
        open_on(&r, 99, 3, "36");
        assert!(!pacman_lock_held(&m));
        assert!(std::fs::remove_file(r.join("proc/99/mountinfo")).is_ok());
        assert!(pacman_lock_held(&m));
        // This root's own mountinfo is unreadable.
        open_on(&r, 99, 3, "36");
        assert!(std::fs::remove_file(r.join("proc/self/mountinfo")).is_ok());
        assert!(pacman_lock_held(&m));
    }

    #[test]
    fn a_failed_post_snapshot_is_undone_against_the_live_system() {
        // The bug this guards against: pacman succeeded, then the post
        // snapshot failed and the update was left in place unverified.
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        let cp = snap_dbs(&r, 22, None);
        let s = healthy(
            begin(&[], 22)
                .effect(PACMAN, upgrade_kernel(r.clone()), Reply::Code(0))
                .fail(&post(22), "No space left on device")
                .effect(
                    "snapper --no-dbus -c root undochange 22..0",
                    undo_kernel(r.clone()),
                    Reply::Out(String::new()),
                )
                .out(&cp, ""),
            &[],
        );
        let m = machine(&r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(&got, Ok(Outcome::Undone { pre: 22, post: None, reasons, .. })
                if reasons[0].contains("post-update snapshot")),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(read(&r.join("boot/vmlinuz-linux")), "k6.17");
    }

    #[test]
    fn a_failed_comparison_does_not_skip_verification() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let s = healthy(
            begin(&[], 24)
                .code(PACMAN, 0)
                .out(&post(24), "25\n")
                .fail("snapper --no-dbus -c root status 24..25", "boom"),
            &[],
        )
        .out(PRUNE[0], NO_OLDER_UPDATES)
        .out(PRUNE[1], "");
        let m = machine(r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(&got, Ok(Outcome::Updated { pre: 24, warnings, .. })
                if warnings[0].contains("could not compare")),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    #[test]
    fn unhealthy_upgrade_is_undone() {
        let t = setup().expect("test fixture");
        let r = t.path();
        executable(r, "usr/bin/Hyprland");
        let cp = snap_dbs(r, 30, Some(31));
        let s = Script::default()
            .out(DF, "Avail\n53687091200\n")
            .out(SYNC, "")
            .fail(QSNAP, "error: package 'simurvan-snapshot' was not found");
        let s = healthy(s, &["Hyprland"])
            .out(PRE, "30\n")
            .code(PACMAN, 0)
            .out(&post(30), "31\n")
            .out(
                "snapper --no-dbus -c root status 30..31",
                "c..... /usr/lib/libfoo.so\n",
            )
            .out("pacman -Dk", "");
        let mut s = s;
        for (path, _) in CORE {
            s = s.out(&format!("{path} --version"), "ok");
        }
        let s = s
            .fail(
                "/usr/bin/Hyprland --version",
                "libfoo.so.3: cannot open shared object file",
            )
            .out("snapper --no-dbus -c root undochange 30..31", "")
            .out(&cp, "");
        let s = healthy(s, &["Hyprland"]);
        let m = machine(r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(&got, Ok(Outcome::Undone { pre: 30, reasons, .. }) if reasons[0].contains("Hyprland does not start")),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    #[test]
    fn an_update_that_removes_a_desktop_program_is_undone() {
        // The old check skipped a program whose file was gone.
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        executable(&r, "usr/bin/qs");
        let cp = snap_dbs(&r, 32, Some(33));
        let r2 = r.clone();
        let s = begin(&["qs"], 32)
            .effect(
                PACMAN,
                move || {
                    let _ = std::fs::remove_file(r2.join("usr/bin/qs"));
                },
                Reply::Code(0),
            )
            .out(&post(32), "33\n")
            .out(
                "snapper --no-dbus -c root status 32..33",
                "-..... /usr/bin/qs\n",
            );
        // Health after: qs is missing, so its --version is never run.
        let s = healthy(s, &[]);
        let s = s
            .out("snapper --no-dbus -c root undochange 32..33", "")
            .effect(
                &cp,
                {
                    let r = r.clone();
                    move || executable(&r, "usr/bin/qs")
                },
                Reply::Out(String::new()),
            );
        let s = healthy(s, &["qs"]);
        let m = machine(&r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(&got, Ok(Outcome::Undone { pre: 32, reasons, .. }) if reasons == &["qs is missing (/usr/bin/qs)"]),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    // ---- Broadcom's wl, built by DKMS (ADR 0068 decision 3, ADR 0073)

    const WL_PKGS: [&str; 3] = ["broadcom-wl-dkms", "dkms", "linux-headers"];
    const RECORD_PATH: &str = "var/lib/simurvan/hardware-plan.json";

    /// pacman's local database says `name` is installed.
    fn installed_pkg(r: &Path, name: &str) {
        write(
            r,
            &format!("var/lib/pacman/local/{name}-1-1/desc"),
            &format!("%NAME%\n{name}\n\n%VERSION%\n1-1\n"),
        );
    }

    /// The install's record with the broadcom-wl row, `status` and `later`
    /// as given, and an applied row of no concern.
    fn wl_record(r: &Path, status: &str, later: bool) {
        write(
            r,
            RECORD_PATH,
            &serde_json::json!({"format": 4, "source": "image", "rows": [
                {"row": "intel-microcode", "status": "applied", "later": false,
                 "packages": ["intel-ucode"], "nonfree": []},
                {"row": "broadcom-wl", "status": status, "later": later,
                 "because": ["pci 0000:02:00.0 [14e4:43a0]"],
                 "packages": WL_PKGS, "nonfree": [], "dkms": ["wl"]}
            ]})
            .to_string(),
        );
    }

    /// A kernel's module tree: `pkgbase`, its index, its headers, and wl
    /// when `wl`.
    fn kernel_tree(r: &Path, release: &str, wl: bool) {
        let d = format!("usr/lib/modules/{release}");
        write(r, &format!("{d}/pkgbase"), "linux\n");
        write(r, &format!("{d}/modules.dep"), "");
        write(r, &format!("{d}/build/include/linux/version.h"), "");
        if wl {
            write(r, &format!("{d}/updates/dkms/wl.ko.zst"), "wl");
        }
    }

    /// A wl machine: its packages installed and wl built for 6.17.
    fn wl_machine(r: &Path) {
        wl_record(r, "applied", false);
        for p in WL_PKGS {
            installed_pkg(r, p);
        }
        kernel_tree(r, "6.17.0-arch1-1", true);
    }

    /// pacman upgrading linux to 6.18, with wl built for it or not.
    fn upgrade_kernel_wl(r: PathBuf, wl: bool) -> impl Fn() {
        move || {
            upgrade_kernel(r.clone())();
            kernel_tree(&r, "6.18.0-arch1-1", wl);
        }
    }

    /// `snapper undochange` after [`upgrade_kernel_wl`]: 6.17 back, with wl.
    fn undo_kernel_wl(r: PathBuf) -> impl Fn() {
        move || {
            undo_kernel(r.clone())();
            kernel_tree(&r, "6.17.0-arch1-1", true);
        }
    }

    fn wl_gap(release: &str) -> crate::dkms::Gap {
        crate::dkms::Gap {
            module: "wl".into(),
            kernel: crate::dkms::Kernel {
                pkgbase: "linux".into(),
                release: release.into(),
            },
            cause: crate::dkms::Cause::NotBuilt { log: None },
        }
    }

    fn record_row(r: &Path) -> serde_json::Value {
        let v: serde_json::Value =
            serde_json::from_str(&read(&r.join(RECORD_PATH))).unwrap_or_default();
        v["rows"]
            .as_array()
            .and_then(|rows| rows.iter().find(|x| x["row"] == "broadcom-wl").cloned())
            .unwrap_or_default()
    }

    const HELD_PACMAN: &str =
        "env SNAP_PAC_SKIP=y pacman -Su --noconfirm --ignore linux,linux-headers";

    #[test]
    fn a_kernel_whose_wl_does_not_build_is_held_back_alone_and_the_rest_is_updated() {
        // ADR 0073 decision 2: the whole upgrade would leave linux 6.18
        // without wl. It is undone, then made again in its own pair with
        // linux and its headers left out; everything else goes in.
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        wl_machine(&r);
        let cp = snap_dbs(&r, 40, Some(41));
        let s = healthy(
            begin(&[], 40)
                .effect(PACMAN, upgrade_kernel_wl(r.clone(), false), Reply::Code(0))
                .out(&post(40), "41\n")
                .out(
                    "snapper --no-dbus -c root status 40..41",
                    "c..... /usr/lib/modules\n",
                ),
            &[],
        )
        .effect(
            "snapper --no-dbus -c root undochange 40..41",
            undo_kernel_wl(r.clone()),
            Reply::Out(String::new()),
        )
        .out(&cp, "");
        // The undo's own health check, then the second pass.
        let s = healthy(
            healthy(s, &[])
                .out(PRE, "42\n")
                .code(HELD_PACMAN, 0)
                .out(&post(42), "43\n")
                .out(
                    "snapper --no-dbus -c root status 42..43",
                    "c..... /usr/bin/qs\n",
                ),
            &[],
        )
        .out(PRUNE[0], NO_OLDER_UPDATES)
        .out(PRUNE[1], "");
        let m = machine(&r, s);
        let got = run(&m, &opts());
        assert_eq!(
            got.ok(),
            Some(Outcome::Updated {
                pre: 42,
                post: 43,
                reboot: false,
                skipped: Vec::new(),
                warnings: vec![],
                state: vec![],
                held: vec![wl_gap("6.18.0-arch1-1")],
            })
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(phase(&r), "finished");
        // The machine keeps the kernel whose wl works.
        assert!(
            r.join("usr/lib/modules/6.17.0-arch1-1/updates/dkms/wl.ko.zst")
                .is_file()
        );
        // The record keeps what is held, and why, for doctor and the notice.
        assert_eq!(
            record_row(&r)["held"],
            serde_json::json!([{
                "module": "wl", "kernel": "linux", "release": "6.18.0-arch1-1",
                "why": "the wl module did not build for linux 6.18.0-arch1-1 (DKMS)",
                "todo": "nothing to type: every Simurvan update tries linux again, and the first one whose wl builds for it installs it"
            }])
        );
        assert_eq!(record_row(&r)["status"], "applied");
    }

    /// Audit RX-SY-13, ADR 0154: the held-back update above warns before
    /// its snapshot (no pacman-fetch here) and says what it holds back
    /// while it is being carried to its verdict. Run again with its
    /// standard error a pipe nobody reads (`| tee log` after Ctrl+C; a
    /// terminal that hung up answers EIO the same way), `eprintln!`
    /// panicked at the first of these; in the held window that leaves the
    /// journal with no verdict.
    #[test]
    fn a_dead_standard_error_does_not_end_an_update_half_way() {
        let exe = std::env::current_exe().expect("the test binary");
        let (reader, writer) = std::io::pipe().expect("a pipe");
        drop(reader);
        let status = std::process::Command::new(exe)
            .args([
                "--exact",
                "update::tests::a_kernel_whose_wl_does_not_build_is_held_back_alone_and_the_rest_is_updated",
                "--nocapture",
                "--test-threads=1",
            ])
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(writer)
            .status()
            .expect("the test binary runs");
        assert!(status.success(), "{status}");
    }

    #[test]
    fn a_held_kernel_with_nothing_else_to_update_stays_held_and_said() {
        // The second pass changes nothing: the held kernel was all there
        // was. The update ends undone (the kernel waits), and the record
        // keeps it.
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        wl_machine(&r);
        let cp = snap_dbs(&r, 40, Some(41));
        let s = healthy(
            begin(&[], 40)
                .effect(PACMAN, upgrade_kernel_wl(r.clone(), false), Reply::Code(0))
                .out(&post(40), "41\n")
                .out(
                    "snapper --no-dbus -c root status 40..41",
                    "c..... /usr/lib/modules\n",
                ),
            &[],
        )
        .effect(
            "snapper --no-dbus -c root undochange 40..41",
            undo_kernel_wl(r.clone()),
            Reply::Out(String::new()),
        )
        .out(&cp, "");
        let s = healthy(s, &[])
            .out(PRE, "42\n")
            .code(HELD_PACMAN, 0)
            .out(&post(42), "43\n")
            .out("snapper --no-dbus -c root status 42..43", "");
        let m = machine(&r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(&got, Ok(Outcome::Undone { pre: 40, post: Some(41), reasons, held, .. })
                if reasons.len() == 1
                    && reasons[0].starts_with("the wl module did not build for linux 6.18.0-arch1-1 (DKMS): ")
                    && *held == [wl_gap("6.18.0-arch1-1")]),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(record_row(&r)["held"][0]["release"], "6.18.0-arch1-1");
    }

    #[test]
    fn a_kept_upgrade_whose_wl_builds_holds_nothing_any_more() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        wl_machine(&r);
        let mut row = record_row(&r);
        row["held"] = serde_json::json!([{"module": "wl", "kernel": "linux",
            "release": "6.18.0-arch1-1", "why": "w", "todo": "t"}]);
        write(
            &r,
            RECORD_PATH,
            &serde_json::json!({"format": 4, "rows": [row]}).to_string(),
        );
        let s = healthy(
            begin(&[], 50)
                .effect(PACMAN, upgrade_kernel_wl(r.clone(), true), Reply::Code(0))
                .out(&post(50), "51\n")
                .out(
                    "snapper --no-dbus -c root status 50..51",
                    "c..... /usr/lib/modules\n",
                ),
            &[],
        )
        .out(PRUNE[0], NO_OLDER_UPDATES)
        .out(PRUNE[1], "");
        let m = machine(&r, s);
        assert!(
            matches!(run(&m, &opts()), Ok(Outcome::Updated { pre: 50, post: 51, ref held, .. }) if held.is_empty())
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(record_row(&r).get("held"), None);
    }

    fn add_wl() -> Options {
        Options {
            add: WL_PKGS.iter().map(|p| (*p).to_owned()).collect(),
            ..opts()
        }
    }

    const ADD_WL: &str =
        "env SNAP_PAC_SKIP=y pacman -S --needed broadcom-wl-dkms dkms linux-headers --noconfirm";

    #[test]
    fn a_wl_that_does_not_build_the_first_time_keeps_its_packages_and_its_row_waits() {
        // ADR 0073 decision 3: the first boot with a network installs the
        // row's packages (`--add`); DKMS cannot build wl. Nothing was taken
        // away: the update is kept, said, and the row waits with why,
        // never `later` again (no retry with a rebuild every back-off).
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        wl_record(&r, "pending", true);
        kernel_tree(&r, "6.17.0-arch1-1", false);
        let installs = {
            let r = r.clone();
            move || {
                for p in WL_PKGS {
                    installed_pkg(&r, p);
                }
            }
        };
        let s = healthy(
            healthy(
                Script::default()
                    .out(DF, "Avail\n53687091200\n")
                    .out(SYNC, "")
                    .code("pacman -Qqu", 1),
                &[],
            )
            .out(PRE, "60\n")
            .effect(ADD_WL, installs, Reply::Code(0))
            .out(&post(60), "61\n")
            .out(
                "snapper --no-dbus -c root status 60..61",
                "+..... /usr/src\n",
            ),
            &[],
        )
        .out(PRUNE[0], NO_OLDER_UPDATES)
        .out(PRUNE[1], "");
        let m = machine(&r, s);
        let why = "the wl module did not build for linux 6.17.0-arch1-1 (DKMS): nothing to type: every Simurvan update builds wl again, and one that brings a version of it that builds for this kernel fixes it";
        assert_eq!(
            run(&m, &add_wl()).ok(),
            Some(Outcome::Updated {
                pre: 60,
                post: 61,
                reboot: false,
                skipped: Vec::new(),
                warnings: vec![format!(
                    "{why} (its packages are kept; simurvan doctor says it)"
                )],
                state: vec![],
                held: vec![],
            })
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        let row = record_row(&r);
        assert_eq!(
            (&row["status"], &row["later"], &row["why"]),
            (&"pending".into(), &false.into(), &why.into())
        );
        // Built later (a newer broadcom-wl-dkms in an update): applied
        // again, why gone.
        kernel_tree(&r, "6.17.0-arch1-1", true);
        assert_eq!(
            crate::hardware_rows::record_modules(
                &r,
                &[],
                &crate::hardware_rows::installed_names(&r)
            )
            .ok(),
            Some(true)
        );
        let row = record_row(&r);
        assert_eq!((&row["status"], row.get("why")), (&"applied".into(), None));
    }

    #[test]
    fn an_added_kernel_that_would_lack_wl_is_undone_whole_and_not_tried_again() {
        // `--add` brings no upgrade to leave a kernel out of: a module the
        // machine had, missing for a kernel the update adds, undoes it all.
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        wl_machine(&r);
        let cp = snap_dbs(&r, 70, Some(71));
        let lts = {
            let r = r.clone();
            move || {
                write(&r, "usr/lib/modules/6.12.9-1-lts/pkgbase", "linux-lts\n");
                write(&r, "usr/lib/modules/6.12.9-1-lts/modules.dep", "");
                write(&r, "boot/vmlinuz-linux-lts", "lts");
                write(&r, "boot/initramfs-linux-lts.img", "lts");
            }
        };
        let s = healthy(
            healthy(
                Script::default()
                    .out(DF, "Avail\n53687091200\n")
                    .out(SYNC, "")
                    .code("pacman -Qqu", 1),
                &[],
            )
            .out(PRE, "70\n")
            .effect(
                "env SNAP_PAC_SKIP=y pacman -S --needed linux-lts --noconfirm",
                lts,
                Reply::Code(0),
            )
            .out(&post(70), "71\n")
            .out(
                "snapper --no-dbus -c root status 70..71",
                "+..... /usr/lib/modules\n",
            ),
            &[],
        )
        .effect(
            "snapper --no-dbus -c root undochange 70..71",
            {
                let r = r.clone();
                move || {
                    let _ = std::fs::remove_dir_all(r.join("usr/lib/modules/6.12.9-1-lts"));
                }
            },
            Reply::Out(String::new()),
        )
        .out(&cp, "");
        let s = healthy(s, &[]);
        let m = machine(&r, s);
        let got = run(
            &m,
            &Options {
                add: vec!["linux-lts".into()],
                ..opts()
            },
        );
        assert!(
            matches!(&got, Ok(Outcome::Undone { pre: 70, held, .. })
                if held.len() == 1 && held[0].kernel.pkgbase == "linux-lts"
                    && held[0].cause == crate::dkms::Cause::NoHeaders),
            "{got:?}"
        );
        // No second pass: no other pre snapshot was asked for.
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(record_row(&r).get("held"), None);
    }

    #[test]
    fn a_problem_from_before_the_update_is_a_warning_not_a_reason() {
        let t = setup().expect("test fixture");
        let r = t.path();
        assert!(std::fs::remove_file(r.join("etc/passwd")).is_ok());
        let s = healthy(
            begin(&[], 34)
                .code(PACMAN, 0)
                .out(&post(34), "35\n")
                .out("snapper --no-dbus -c root status 34..35", "c..... /usr\n"),
            &[],
        )
        .out(PRUNE[0], NO_OLDER_UPDATES)
        .out(PRUNE[1], "");
        let m = machine(r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(&got, Ok(Outcome::Updated { pre: 34, warnings, .. })
                if warnings == &["already before the update: /etc/passwd is missing or has no root user"]),
            "{got:?}"
        );
    }

    #[test]
    fn failed_undo_names_the_snapshot_and_leaves_the_journal_for_the_next_boot() {
        let t = setup().expect("test fixture");
        let r = t.path();
        snap_dbs(r, 40, Some(41));
        let s = begin(&[], 40)
            .code(PACMAN, 1)
            .out(&post(40), "41\n")
            .out("snapper --no-dbus -c root status 40..41", "c..... /usr\n")
            .fail("snapper --no-dbus -c root undochange 40..41", "boom");
        let m = machine(r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(&got, Err(Error::Invalid(msg)) if msg.contains("sudo simurvan rollback 40") && msg.contains("next boot")),
            "{got:?}"
        );
        assert_eq!(phase(r), "undoing");
        // A new update tries the undo again first (ADR 0368: no process of
        // the old one is left), and stops on it with the same way back; it
        // never starts its own over a half undone system.
        let s = Script::default().fail("snapper --no-dbus -c root undochange 40..41", "boom");
        let m = machine(r, s);
        let again = run(&m, &opts());
        assert!(
            matches!(&again, Err(Error::Invalid(msg)) if msg.contains("sudo simurvan rollback 40")),
            "{again:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(phase(r), "undoing");
    }

    #[test]
    fn an_update_that_changed_nothing_leaves_no_snapshots() {
        // audit SY-13: every `simurvan update` runs pacman (ADR 0029), so a
        // machine updated often with nothing new kept two important
        // snapshots per run, until a kept update pruned them.
        let t = setup().expect("test fixture");
        let s = begin(&[], 60)
            .code(PACMAN, 0)
            .out(&post(60), "61\n")
            .out("snapper --no-dbus -c root status 60..61", "")
            .out("snapper --no-dbus -c root delete 60 61", "");
        let m = machine(t.path(), s);
        let got = run(&m, &opts());
        assert!(matches!(got, Ok(Outcome::Unchanged { .. })), "{got:?}");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(phase(t.path()), "finished");
    }

    #[test]
    fn declined_upgrade_changes_nothing() {
        let t = setup().expect("test fixture");
        let s = begin(&[], 50)
            .code("env SNAP_PAC_SKIP=y pacman -Su", 1)
            .out(&post(50), "51\n")
            .out("snapper --no-dbus -c root status 50..51", "")
            .out("snapper --no-dbus -c root delete 50 51", "");
        let m = machine(t.path(), s);
        let o = Options {
            yes: false,
            ..opts()
        };
        assert_eq!(
            run(&m, &o).ok(),
            Some(Outcome::Unchanged {
                pre: 50,
                post: 51,
                pacman_code: 1,
                skipped: Vec::new(),
                warnings: Vec::new(),
            })
        );
        assert_eq!(phase(t.path()), "finished");
    }

    #[test]
    fn a_failed_pre_snapshot_changes_nothing() {
        let t = setup().expect("test fixture");
        let s = healthy(
            Script::default()
                .out(DF, "Avail\n53687091200\n")
                .out(SYNC, "")
                .fail(QSNAP, "error: package 'simurvan-snapshot' was not found"),
            &[],
        )
        .fail(PRE, "No space left on device");
        let m = machine(t.path(), s);
        assert!(run(&m, &opts()).is_err());
        assert!(m.exec.done(), "pacman must not run: {:?}", m.exec.seen());
        assert_eq!(phase(t.path()), "finished");
    }

    #[test]
    fn a_stale_config_copy_that_cannot_be_removed_stops_the_update_first() {
        // A copy of the Limine config from an earlier update is never
        // replaced (state::keep_config_before keeps the first one), so this
        // update's undo would write that older config back. One that cannot
        // be removed stops the update before the snapshot (audit SYS-17).
        let t = setup().expect("test fixture");
        let r = t.path();
        let stale = r.join(crate::state::CONFIG_BEFORE.trim_start_matches('/'));
        assert!(std::fs::create_dir_all(stale.join("in-the-way")).is_ok());
        let s = Script::default()
            .out(DF, "Avail\n53687091200\n")
            .out(SYNC, "")
            .fail(QSNAP, "error: package 'simurvan-snapshot' was not found");
        let m = machine(r, s);
        let got = run(&m, &opts());
        assert!(
            matches!(&got, Err(Error::Invalid(why)) if why.contains("limine.conf.before")),
            "{got:?}"
        );
        assert!(
            !m.exec.seen().iter().any(|c| c.starts_with("snapper")),
            "no snapshot: {:?}",
            m.exec.seen()
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(phase(r), "", "no update was started");
        assert!(stale.is_dir());
    }

    #[test]
    fn a_running_pacman_is_checked_before_the_stash_is_touched() {
        // Kept modules left in the stash by an earlier update are put back
        // under /usr/lib/modules, the tree a running pacman works on: a
        // lock file, or a pacman holding it, stops the update before that
        // (audit SYS-20). A pacman that holds no lock changes nothing there
        // (audit RV-SYS-4: `a_pacman_that_holds_no_lock_does_not_stop_the_update`).
        for (what, lock, holder) in [("lock", true, false), ("held", true, true)] {
            let t = setup().expect("test fixture");
            let r = t.path();
            let kept = "usr/lib/modules/.simurvan-stash/6.16.0-arch1-1/pkgbase";
            write(r, kept, "kept");
            if lock {
                write(r, "var/lib/pacman/db.lck", "");
            }
            if holder {
                holds_lock(r, 4242);
            }
            let m = machine(r, Script::default());
            let got = run(&m, &opts());
            assert!(
                matches!(&got, Err(Error::Busy(e)) if e.contains("pacman")),
                "{what}: {got:?}"
            );
            assert!(m.exec.seen().is_empty(), "{what}: {:?}", m.exec.seen());
            assert_eq!(
                read(&r.join(kept)),
                "kept",
                "{what}: the stash is untouched"
            );
            assert!(
                !r.join("usr/lib/modules/6.16.0-arch1-1").exists(),
                "{what}: nothing moved under /usr/lib/modules"
            );
        }
    }

    #[test]
    fn refusals_change_nothing() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let refused = |e: fn(&Error) -> bool| {
            let m = machine(r, Script::default());
            let got = run(&m, &opts());
            assert!(got.as_ref().is_err_and(e), "{got:?}");
            assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        };
        write(r, "proc/self/status", "Uid:\t1000\t1000\t1000\t1000\n");
        refused(|e| matches!(e, Error::NotRoot));
        write(r, "proc/self/status", "Uid:\t0\t0\t0\t0\n");

        write(r, "var/lib/pacman/db.lck", "");
        refused(|e| matches!(e, Error::Busy(_)));
        assert!(std::fs::remove_file(r.join("var/lib/pacman/db.lck")).is_ok());

        // An unfinished record is settled by the update itself now (ADR
        // 0368, the tests of a killed update below); one no one can read
        // still stops it.
        journal_at(r, "rubbish");
        refused(|e| matches!(e, Error::Invalid(m) if m.contains("unreadable")));
        journal_at(r, "version=1\nphase=finished\nresult=ok\n");

        assert!(std::fs::remove_file(r.join("etc/snapper/filters/simurvan.txt")).is_ok());
        refused(|e| matches!(e, Error::Layout(m) if m.contains("simurvan.txt")));
        write(
            r,
            "etc/snapper/filters/simurvan.txt",
            "/var/lib/simurvan/update\n",
        );

        assert!(std::fs::remove_file(r.join("etc/snapper/configs/root")).is_ok());
        refused(|e| matches!(e, Error::Layout(_)));
        write(r, "etc/snapper/configs/root", "SUBVOLUME=\"/\"\n");

        let m = machine(r, Script::default().out(DF, "Avail\n104857600\n"));
        assert!(matches!(run(&m, &opts()), Err(Error::NoSpace(_))));
        assert!(m.exec.done());
    }

    #[test]
    fn an_unreachable_repository_stops_before_anything_changes() {
        let tmp = setup().expect("test fixture");
        let root = tmp.path();
        let script = Script::default()
            .out(DF, "Avail\n53687091200\n")
            .code(SYNC, 1)
            .out(NM, "u 4\n")
            .code(SYNC, 1)
            .out(NM, "u 4\n")
            .code(SYNC, 1)
            .out(NM, "u 4\n");
        let m = machine(root, script);
        let e = run(&m, &opts());
        assert!(
            matches!(&e, Err(Error::Failed { stderr, .. }) if stderr.contains("Nothing was changed")),
            "{e:?}"
        );
        // three tries (the network up each time), and no snapshot, journal
        // or pacman -Su after them
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(m.exec.seen().len(), 7, "{:?}", m.exec.seen());
        assert!(!root.join("var/lib/simurvan/update/journal").exists());
    }

    const FETCH: &str = "/usr/share/simurvan/bin/pacman-fetch -u";

    #[test]
    fn packages_are_downloaded_first_when_pacman_fetch_is_there() {
        let tmp = setup().expect("test fixture");
        write(
            tmp.path(),
            "usr/share/simurvan/bin/pacman-fetch",
            "#!/bin/sh\n",
        );
        let m = machine(tmp.path(), Script::default().code(FETCH, 0));
        assert!(download(&m, &[], &[]).is_ok());
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    #[test]
    fn without_pacman_fetch_pacman_downloads_as_before() {
        let tmp = setup().expect("test fixture");
        let m = machine(tmp.path(), Script::default());
        assert!(download(&m, &[], &[]).is_ok());
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
    }

    #[test]
    fn a_failed_download_stops_the_update_before_the_snapshot() {
        let tmp = setup().expect("test fixture");
        let root = tmp.path();
        write(root, "usr/share/simurvan/bin/pacman-fetch", "#!/bin/sh\n");
        let script = Script::default()
            .out(DF, "Avail\n53687091200\n")
            .out(SYNC, "")
            .fail(QSNAP, "error: package 'simurvan-snapshot' was not found")
            .code(FETCH, 1)
            .out(NM, "u 4\n");
        let m = machine(root, script);
        let e = run(&m, &opts());
        assert!(
            matches!(&e, Err(Error::Failed { stderr, .. }) if stderr.contains("Nothing was changed")),
            "{e:?}"
        );
        // A kernel held by NVIDIA's modules (ADR 0043) stops here too, with
        // pacman's reason: the message does not claim a download failed.
        assert!(
            matches!(&e, Err(Error::Failed { stderr, .. }) if stderr.contains("or pacman refused the transaction") && stderr.contains("[simurvan-nonfree]")),
            "{e:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(
            !m.exec.seen().iter().any(|c| c.contains("snapper")),
            "{:?}",
            m.exec.seen()
        );
        assert!(!root.join("var/lib/simurvan/update/journal").exists());
    }

    const SNAP_S: &str = "pacman -S --needed --noconfirm simurvan-snapshot";
    const SNAP_SI: &str = "pacman -Si simurvan-snapshot";

    #[test]
    fn a_newer_snapshot_is_installed_first_and_the_databases_synced_again() {
        let script = Script::default()
            .out(SYNC, "")
            .out(QSNAP, "simurvan-snapshot 2026.11.28-1\n")
            .out(SNAP_SI, "Name : simurvan-snapshot\n")
            .out(SNAP_S, "")
            .out(QSNAP, "simurvan-snapshot 2026.12.05-1\n")
            .out(SYNC, "");
        let tmp = setup().expect("test fixture");
        let m = machine(tmp.path(), script);
        assert!(sync_databases(&m, false).is_ok(), "{:?}", m.exec.seen());
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    #[test]
    fn an_older_snapshot_from_a_channel_behind_is_never_installed() {
        // Back to Stable from Edge (ADR 0374): the channel's snapshot is
        // older than the machine's; nothing is installed, no second sync.
        let script = Script::default()
            .out(SYNC, "")
            .out(QSNAP, "simurvan-snapshot 2026.12.05-1\n")
            .out(
                SNAP_SI,
                "Name            : simurvan-snapshot\nVersion         : 2026.11.28-1\n",
            )
            .out("vercmp 2026.11.28-1 2026.12.05-1", "-1\n");
        let tmp = setup().expect("test fixture");
        let m = machine(tmp.path(), script);
        assert!(sync_databases(&m, false).is_ok(), "{:?}", m.exec.seen());
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(
            !m.exec.seen().iter().any(|c| c == SNAP_S),
            "{:?}",
            m.exec.seen()
        );
    }

    #[test]
    fn a_newer_snapshot_with_its_version_is_still_installed() {
        let script = Script::default()
            .out(SYNC, "")
            .out(QSNAP, "simurvan-snapshot 2026.11.28-1\n")
            .out(
                SNAP_SI,
                "Name            : simurvan-snapshot\nVersion         : 2026.12.05-1\n",
            )
            .out("vercmp 2026.12.05-1 2026.11.28-1", "1\n")
            .out(SNAP_S, "")
            .out(QSNAP, "simurvan-snapshot 2026.12.05-1\n")
            .out(SYNC, "");
        let tmp = setup().expect("test fixture");
        let m = machine(tmp.path(), script);
        assert!(sync_databases(&m, false).is_ok(), "{:?}", m.exec.seen());
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    #[test]
    fn the_same_snapshot_needs_no_second_sync() {
        let script = Script::default()
            .out(SYNC, "")
            .out(QSNAP, "simurvan-snapshot 2026.11.28-1\n")
            .out(SNAP_SI, "Name : simurvan-snapshot\n")
            .out(SNAP_S, "")
            .out(QSNAP, "simurvan-snapshot 2026.11.28-1\n");
        let tmp = setup().expect("test fixture");
        let m = machine(tmp.path(), script);
        assert!(sync_databases(&m, false).is_ok());
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(m.exec.seen().iter().filter(|c| *c == SYNC).count(), 1);
    }

    #[test]
    fn a_repository_without_the_snapshot_package_is_not_an_error() {
        let script = Script::default()
            .out(SYNC, "")
            .out(QSNAP, "simurvan-snapshot 2026.11.28-1\n")
            .fail(SNAP_SI, "error: package 'simurvan-snapshot' was not found");
        let tmp = setup().expect("test fixture");
        let m = machine(tmp.path(), script);
        assert!(sync_databases(&m, false).is_ok());
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    #[test]
    fn a_snapshot_that_cannot_install_stops_the_update() {
        let script = Script::default()
            .out(SYNC, "")
            .out(QSNAP, "simurvan-snapshot 2026.11.28-1\n")
            .out(SNAP_SI, "Name : simurvan-snapshot\n")
            .code(SNAP_S, 1);
        let tmp = setup().expect("test fixture");
        let m = machine(tmp.path(), script);
        let e = sync_databases(&m, false);
        assert!(
            matches!(&e, Err(Error::Failed { stderr, .. }) if stderr.contains("simurvan-snapshot")),
            "{e:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    #[test]
    fn a_newer_snapshot_package_is_installed_inside_its_own_snapshot_pair() {
        // audit SY-6 (ADR 0006): every change to the system comes after a
        // snapshot, the package naming the Arch day included.
        let tmp = setup().expect("test fixture");
        let pre = "snapper --no-dbus -c root create --type pre --print-number --userdata important=yes --description simurvan update: newer Arch snapshot";
        let install = "env SNAP_PAC_SKIP=y pacman -S --needed --noconfirm simurvan-snapshot";
        let post = "snapper --no-dbus -c root create --type post --pre-number 5 --print-number --userdata important=yes --description simurvan update: newer Arch snapshot";
        let script = Script::default()
            .out(DF, "Avail\n53687091200\n")
            .out(SYNC, "")
            .out(QSNAP, "simurvan-snapshot 2026.11.28-1\n")
            .out(SNAP_SI, "Name : simurvan-snapshot\n")
            .out(pre, "5\n")
            .code(install, 0)
            .out(post, "6\n")
            .out(QSNAP, "simurvan-snapshot 2026.12.05-1\n")
            .out(SYNC, "");
        let m = machine(tmp.path(), script);
        // The script ends after the second sync.
        let _ = run(&m, &opts());
        let seen = m.exec.seen();
        let at = |c: &str| seen.iter().position(|s| s == c);
        assert!(
            at(pre).is_some() && at(pre) < at(install),
            "simurvan-snapshot was installed with no snapshot before it: {seen:?}"
        );
        assert!(at(install) < at(post), "{seen:?}");
        assert!(m.exec.done(), "{seen:?}");
    }

    #[test]
    fn a_repository_being_published_is_tried_again() {
        let tmp = setup().expect("test fixture");
        let root = tmp.path();
        let script = healthy(
            Script::default()
                .out(DF, "Avail\n53687091200\n")
                .code(SYNC, 1)
                .out(NM, "u 4\n")
                .out(SYNC, "")
                .fail(QSNAP, "error: package 'simurvan-snapshot' was not found"),
            &[],
        )
        .out(PRE, "7\n");
        let m = machine(root, script);
        // It got past the sync to the pre snapshot (the script ends there).
        let _ = run(&m, &opts());
        assert!(
            m.exec.seen().iter().any(|c| c.starts_with("snapper")),
            "{:?}",
            m.exec.seen()
        );
        assert_eq!(m.exec.seen().iter().filter(|c| *c == SYNC).count(), 2);
    }

    #[test]
    fn an_update_after_a_rollback_waits_for_the_reboot() {
        // audit SY-9: the rollback is done, the old root still runs until
        // the reboot; an update now would write its kernel into the /boot
        // the restored root boots from.
        let t = setup().expect("test fixture");
        write(
            t.path(),
            "run/simurvan/rollback-pending",
            "simurvan: the rollback to snapshot 7 is done, but this computer still runs the system it replaced; restart it now\n",
        );
        let m = machine(t.path(), Script::default());
        let got = run(&m, &opts());
        assert!(
            matches!(&got, Err(Error::Busy(e)) if e.contains("snapshot 7") && e.contains("restart")),
            "{got:?}"
        );
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
    }

    #[test]
    fn a_second_update_waits_for_the_first() {
        let t = setup().expect("test fixture");
        let m = machine(t.path(), Script::default());
        let held = lock(&m);
        assert!(held.is_ok());
        assert!(matches!(run(&m, &opts()), Err(Error::Busy(_))));
        assert!(matches!(recover(&m), Err(Error::Busy(_))));
    }

    /// A program started while the lock is held shares its open file
    /// until it execs (here a copy of the descriptor plays it): the lock
    /// is free the moment the hold ends all the same, not when the last
    /// copy closes.
    #[test]
    fn the_update_lock_is_free_when_its_hold_ends_though_a_copy_of_it_lives() {
        let t = setup().expect("test fixture");
        let m = machine(t.path(), Script::default());
        let held = lock(&m);
        let copy = held.as_ref().ok().and_then(|l| l.0.try_clone().ok());
        assert!(copy.is_some(), "{held:?}");
        drop(held);
        let again = lock(&m);
        assert!(again.is_ok(), "{again:?}");
        drop(copy);
    }

    #[test]
    fn the_update_lock_is_in_a_directory_only_its_owner_can_write() {
        // audit SY-22: a lock in a directory others can write (/run/lock is
        // 1777 on some systems) lets any user take it first and block
        // every update and rollback.
        use std::os::unix::fs::{MetadataExt as _, PermissionsExt as _};
        let t = setup().expect("test fixture");
        let m = machine(t.path(), Script::default());
        {
            let held = lock(&m);
            assert!(held.is_ok(), "{held:?}");
            let dir = std::fs::symlink_metadata(t.path().join("run/simurvan/lock"));
            assert!(
                dir.as_ref()
                    .is_ok_and(|d| d.is_dir() && d.mode() & 0o777 == 0o700),
                "{dir:?}"
            );
            assert!(t.path().join("run/simurvan/lock/update").is_file());
            assert!(matches!(lock(&m), Err(Error::Busy(_))));
        }
        let dir = t.path().join("run/simurvan/lock");
        assert!(std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o1777)).is_ok());
        let got = lock(&m);
        assert!(
            matches!(&got, Err(Error::Busy(e)) if e.contains("run/simurvan/lock") && e.contains("rm -r")),
            "{got:?}"
        );
        assert!(std::fs::remove_dir_all(&dir).is_ok());
        let elsewhere = t.path().join("elsewhere");
        assert!(std::fs::create_dir_all(&elsewhere).is_ok());
        assert!(
            std::fs::set_permissions(&elsewhere, std::fs::Permissions::from_mode(0o700)).is_ok()
        );
        assert!(std::os::unix::fs::symlink(&elsewhere, &dir).is_ok());
        assert!(
            matches!(lock(&m), Err(Error::Busy(_))),
            "a link is not ours"
        );
    }

    #[test]
    fn dry_run_lists_without_root() {
        let t = setup().expect("test fixture");
        let r = t.path();
        write(r, "proc/self/status", "Uid:\t1000\t1000\t1000\t1000\n");
        let script = Script::default()
            .out(
                "env CHECKUPDATES_DB=/tmp/checkup-db-1000 checkupdates --nocolor",
                "linux 6.17.0 -> 6.18.0\nmesa 25.2 -> 25.3\n",
            )
            .code(
                "env CHECKUPDATES_DB=/tmp/checkup-db-1000 checkupdates --nocolor",
                2,
            );
        let m = machine(r, script);
        let dry = Options {
            dry_run: true,
            ..opts()
        };
        assert_eq!(
            run(&m, &dry).ok(),
            Some(Outcome::Pending(vec![
                "linux 6.17.0 -> 6.18.0".into(),
                "mesa 25.2 -> 25.3".into()
            ]))
        );
        assert_eq!(run(&m, &dry).ok(), Some(Outcome::UpToDate));
    }

    // Recovery: one test per journal phase a crash can leave behind.

    #[test]
    fn recovery_sweeps_the_temp_files_a_crash_left() {
        // audit SY-15: a crash between writing a temp file and renaming it
        // left `.NAME.simurvan-PID.tmp` on the EFI partition (whose room an
        // update needs) and in /var/lib/simurvan and /etc (carried into
        // every snapshot). Only the boot copy's fixed name was ever swept.
        let t = setup().expect("test fixture");
        let r = t.path();
        let stale = [
            "boot/limine/.limine.conf.simurvan-4001.tmp",
            "boot/simurvan/.armed.simurvan-4002.tmp",
            "boot/simurvan/slot-a/.vmlinuz-linux.simurvan.tmp",
            "var/lib/simurvan/.update-journal.simurvan-4003.tmp",
            "var/lib/simurvan/boot/.initramfs-linux.img.simurvan-4004.tmp",
            "etc/modprobe.d/.simurvan-hardware.conf.simurvan-4005.tmp",
        ];
        // A process still running writes this one; the others are not ours.
        let kept = [
            "var/lib/simurvan/.hardware-plan.json.simurvan-4242.tmp",
            "etc/.fstab.tmp",
            "boot/.simurvan-notes.tmp",
            "etc/modprobe.d/.x.simurvan-12ab.tmp",
        ];
        for f in stale.iter().chain(&kept) {
            write(r, f, "partial");
        }
        assert!(std::fs::create_dir_all(r.join("proc/4242")).is_ok());
        let m = machine(r, Script::default());
        assert_eq!(recover(&m).ok().map(|r| r.action), Some(Recovered::Nothing));
        for f in stale {
            assert!(!r.join(f).exists(), "{f} left");
        }
        for f in kept {
            assert!(r.join(f).exists(), "{f} removed");
        }
    }

    #[test]
    fn recover_with_no_journal_or_a_finished_one_does_nothing() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let m = machine(r, Script::default());
        assert_eq!(recover(&m).ok().map(|r| r.action), Some(Recovered::Nothing));
        journal_at(r, "version=1\nphase=finished\nresult=ok\n");
        assert_eq!(recover(&m).ok().map(|r| r.action), Some(Recovered::Nothing));
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
    }

    #[test]
    fn recovery_on_the_previous_kernels_slot_does_not_reboot() {
        // The previous kernel's slot runs on its kept modules: its package
        // is gone, but rebooting would leave the fallback the moment it is
        // needed (a failed new kernel would then boot again).
        let t = setup().expect("test fixture");
        let r = t.path();
        write(r, "proc/sys/kernel/osrelease", "6.16.0-arch1-1\n");
        write(r, "usr/lib/modules/6.16.0-arch1-1/modules.dep", "");
        write(
            r,
            &format!(
                "usr/lib/modules/6.16.0-arch1-1/{}",
                crate::modules::KEPT_MARK
            ),
            "",
        );
        let m = machine(r, Script::default());
        let rec = recover(&m).ok();
        assert_eq!(rec.as_ref().map(|r| &r.action), Some(&Recovered::Nothing));
        assert_eq!(rec.map(|r| r.reboot), Some(false));
        assert!(
            reboot_needed(&m),
            "an update still says: reboot when convenient"
        );
    }

    /// Audit RX-SY-3: a running kernel with no modules on disk (a custom
    /// kernel, a VM started with `-kernel`) and nothing recovered: the
    /// recovery service ran at every boot (the journal stays) and rebooted
    /// every time, a loop before login. Nothing recovered is no reboot.
    #[test]
    fn recovery_with_nothing_recovered_does_not_reboot() {
        let t = setup().expect("test fixture");
        let r = t.path();
        write(r, "proc/sys/kernel/osrelease", "6.16.0-arch1-1\n");
        let m = machine(r, Script::default());
        assert_eq!(recover(&m).ok().map(|r| r.reboot), Some(false));
        journal_at(
            r,
            "version=1\nstarted=1795000000\nphase=finished\nresult=ok\n",
        );
        for _ in 0..2 {
            let rec = recover(&m).ok();
            assert_eq!(rec.as_ref().map(|r| &r.action), Some(&Recovered::Nothing));
            assert_eq!(rec.map(|r| r.reboot), Some(false));
        }
    }

    /// Audit RX-SY-3, ADR 0010: an undo on the kernel it took away reboots
    /// into the restored one, once for that recovery.
    #[test]
    fn recovery_reboots_once_after_undoing_the_running_kernel() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        upgrade_kernel(r.clone())();
        // The new kernel runs; the undo takes its modules away.
        write(&r, "proc/sys/kernel/osrelease", "6.18.0-arch1-1\n");
        journal_at(
            &r,
            "version=1\nstarted=1795000000\nphase=pacman\npre=60\ndesktop=\n",
        );
        let cp = snap_dbs(&r, 60, Some(61));
        let s = Script::default()
            .out(&post_as(60, "simurvan update (interrupted)"), "61\n")
            .effect(
                "snapper --no-dbus -c root undochange 60..61",
                undo_kernel(r.clone()),
                Reply::Out(String::new()),
            )
            .out(&cp, "");
        let m = machine(&r, healthy(s, &[]));
        let rec = recover(&m).ok();
        assert_eq!(
            rec.as_ref().map(|r| &r.action),
            Some(&Recovered::Undone { pre: 60 })
        );
        assert_eq!(rec.map(|r| r.reboot), Some(true));
        // The same recovery again (its finish not on disk) reboots no more.
        assert!(!reboot_once(
            &m,
            &Recovered::Undone { pre: 60 },
            None,
            false
        ));
        assert!(!r.join("usr/lib/modules/6.18.0-arch1-1").exists());
    }

    /// ADR 0010: a verified update whose fallback was still the default
    /// (the machine booted the kernel from before it, without its modules):
    /// recovery takes the fallback off and reboots into the new kernel.
    #[test]
    fn recovery_reboots_after_taking_off_the_fallback_of_a_verified_update() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        with_entry(&r);
        write(&r, "boot/simurvan-fallback/armed", "");
        write(&r, "proc/sys/kernel/osrelease", "6.16.0-arch1-1\n");
        journal_at(
            &r,
            "version=1\nstarted=1795000000\nphase=verified\npre=7\npost=8\n",
        );
        let m = machine(&r, Script::default().out(DISARM, ""));
        let rec = recover(&m).ok();
        assert_eq!(
            rec.as_ref().map(|r| &r.action),
            Some(&Recovered::Kept { pre: 7, post: 8 })
        );
        assert_eq!(rec.map(|r| r.reboot), Some(true));
        assert!(!fallback::is_armed(&m));
    }

    #[test]
    fn recovery_on_the_installed_kernel_does_not_reboot() {
        let t = setup().expect("test fixture");
        let m = machine(t.path(), Script::default());
        assert_eq!(recover(&m).ok().map(|r| r.reboot), Some(false));
    }

    #[test]
    fn recover_closes_an_update_that_stopped_before_pacman() {
        // Nothing to undo; the lone pre snapshot, when the journal names
        // it, is deleted (audit RX-SY-8).
        for (text, deleted) in [
            ("version=1\nphase=started\n", None),
            (
                "version=1\nphase=pre-taken\npre=7\n",
                Some("snapper --no-dbus -c root delete 7"),
            ),
        ] {
            let t = setup().expect("test fixture");
            let r = t.path();
            journal_at(r, text);
            let s = deleted.map_or_else(Script::default, |d| Script::default().out(d, ""));
            let m = machine(r, s);
            assert!(
                matches!(recover(&m).map(|r| r.action), Ok(Recovered::Closed { .. })),
                "{text}"
            );
            assert_eq!(
                m.exec.seen(),
                Vec::from_iter(deleted.map(str::to_owned)),
                "nothing to undo: {text}"
            );
            assert!(m.exec.done(), "{text}");
            assert_eq!(phase(r), "finished");
        }
    }

    /// `/` is the subvolume with this btrfs id.
    fn root_is(r: &Path, id: u32) {
        let text = crate::layout::tests::MOUNTINFO.replace(
            "rw,compress=zstd:3,subvol=/@\n",
            &format!("rw,compress=zstd:3,subvolid={id},subvol=/@\n"),
        );
        write(r, "proc/self/mountinfo", &text);
    }

    #[test]
    fn a_root_restored_by_hand_is_not_undone_further() {
        // The after snapshot of the last good update holds the journal as it
        // was when it was taken: `applied`, written on the root of that time
        // (subvolume 256). Restored by hand as subvolume 300, it is a new
        // root: recovery must not undo that update on it as well (audit
        // SY-2, ADR 0095).
        const APPLIED: &str = "version=1\nphase=applied\npre=60\ncode=0\nroot=256\n";
        let t = setup().expect("test fixture");
        let r = t.path();
        root_is(r, 300);
        journal_at(r, APPLIED);
        let m = machine(r, Script::default());
        let rec = recover(&m);
        assert!(
            rec.as_ref()
                .is_ok_and(|r| !matches!(r.action, Recovered::Undone { .. })),
            "{rec:?}"
        );
        assert!(
            m.exec.seen().is_empty(),
            "nothing undone: {:?}",
            m.exec.seen()
        );
        assert_eq!(phase(r), "finished");
        assert_eq!(read(&r.join("boot/vmlinuz-linux")), "k6.17");
        // On the root that wrote it, the same journal is still undone.
        let t = setup().expect("test fixture");
        let r = t.path();
        root_is(r, 256);
        journal_at(r, APPLIED);
        let m = machine(r, Script::default());
        let _ = recover(&m);
        assert!(!m.exec.seen().is_empty(), "its own root's update is undone");
    }

    #[test]
    fn recover_keeps_a_verified_update() {
        let t = setup().expect("test fixture");
        let r = t.path();
        journal_at(r, "version=1\nphase=verified\npre=7\npost=8\n");
        let m = machine(r, Script::default());
        assert_eq!(
            recover(&m).ok().map(|r| r.action),
            Some(Recovered::Kept { pre: 7, post: 8 })
        );
        assert_eq!(phase(r), "finished");
    }

    #[test]
    fn recover_undoes_an_update_cut_off_during_pacman() {
        // Power lost mid-transaction: the new kernel is in /boot, pacman's
        // lock is left behind, no post snapshot exists.
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        upgrade_kernel(r.clone())();
        journal_at(&r, "version=1\nphase=pacman\npre=60\ndesktop=\n");
        write(&r, "var/lib/pacman/db.lck", "");
        let cp = snap_dbs(&r, 60, Some(61));
        let s = Script::default()
            .out(&post_as(60, "simurvan update (interrupted)"), "61\n")
            .effect(
                "snapper --no-dbus -c root undochange 60..61",
                undo_kernel(r.clone()),
                Reply::Out(String::new()),
            )
            .out(&cp, "");
        let m = machine(&r, healthy(s, &[]));
        assert_eq!(
            recover(&m).ok(),
            Some(Recovery {
                action: Recovered::Undone { pre: 60 },
                rollback: None,
                reboot: false
            })
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(read(&r.join("boot/vmlinuz-linux")), "k6.17");
        assert!(!r.join("var/lib/pacman/db.lck").exists());
        assert_eq!(phase(&r), "finished");
        // Running it again is a no-op.
        assert_eq!(
            recover(&machine(&r, Script::default()))
                .ok()
                .map(|r| r.action),
            Some(Recovered::Nothing)
        );
    }

    /// Audit RX-SY-12: the undo runs with Ctrl+C, SIGTERM and a hangup
    /// held, as an update's work does, so a stop never cuts it off half way.
    #[test]
    fn recovery_undoes_with_the_signals_held() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        upgrade_kernel(r.clone())();
        journal_at(&r, "version=1\nphase=pacman\npre=60\ndesktop=\n");
        write(&r, "var/lib/pacman/db.lck", "");
        let cp = snap_dbs(&r, 60, Some(61));
        let held = std::rc::Rc::new(std::cell::Cell::new(false));
        let during = std::rc::Rc::clone(&held);
        let undo = undo_kernel(r.clone());
        let s = Script::default()
            .out(&post_as(60, "simurvan update (interrupted)"), "61\n")
            .effect(
                "snapper --no-dbus -c root undochange 60..61",
                move || {
                    during.set(crate::interrupt::held());
                    undo();
                },
                Reply::Out(String::new()),
            )
            .out(&cp, "");
        let m = machine(&r, healthy(s, &[]));
        assert!(recover(&m).is_ok());
        assert!(held.get(), "the undo ran with the signals not held");
    }

    /// Audit RX-SY-1, ADR 0154: the update was cut off while its pacman
    /// was still downloading (a hangup of an older simurvan, a kill): pacman's
    /// log has its run but no transaction since the update started, and
    /// recovery runs in the boot the update started in, so the log is
    /// whole. Nothing it did needs undoing, and an undo would take back
    /// everything changed in `@` since (the person's own work included), so
    /// the journal is closed: no snapshot taken, nothing undone, the stale
    /// lock gone. The pre snapshot is kept (audit RV-SYS-1, ADR 0172).
    #[test]
    fn recover_closes_an_update_whose_pacman_began_no_transaction() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        write(&r, "proc/sys/kernel/random/boot_id", "boot-a\n");
        assert!(boot::backup(&machine(&r, Script::default())).is_ok());
        // started=1795000000 is 2026-11-18T11:06:40Z, 14:36:40 at +0330.
        journal_at(
            &r,
            "version=1\nstarted=1795000000\nphase=pacman\npre=60\ndesktop=\nboot=boot-a\n",
        );
        write(&r, "var/lib/pacman/db.lck", "");
        write(
            &r,
            "var/log/pacman.log",
            "[2026-11-17T10:00:00+0330] [PACMAN] Running 'pacman -S foo'\n\
             [2026-11-17T10:00:01+0330] [ALPM] transaction started\n\
             [2026-11-17T10:00:02+0330] [ALPM] installed foo (1-1)\n\
             [2026-11-17T10:00:02+0330] [ALPM] transaction completed\n\
             [2026-11-18T14:36:41+0330] [PACMAN] Running 'pacman -Su --noconfirm'\n\
             [2026-11-18T14:36:41+0330] [PACMAN] starting full system upgrade\n",
        );
        let m = machine(&r, Script::default());
        assert_eq!(
            recover(&m).ok().map(|r| r.action),
            Some(Recovered::Closed {
                phase: "pacman (snapshot 60)".into()
            })
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(!r.join("var/lib/pacman/db.lck").exists());
        assert_eq!(phase(&r), "finished");
    }

    /// A journal at `pacman` whose log has the update's pacman run and no
    /// `transaction started`, read in boot `now`.
    fn cut_at_pacman(r: &Path, recorded: Option<&str>, now: &str) {
        write(r, "proc/sys/kernel/random/boot_id", &format!("{now}\n"));
        let boot = recorded.map_or_else(String::new, |b| format!("boot={b}\n"));
        journal_at(
            r,
            &format!("version=1\nstarted=1795000000\nphase=pacman\npre=60\ndesktop=\n{boot}"),
        );
        write(r, "var/lib/pacman/db.lck", "");
        write(
            r,
            "var/log/pacman.log",
            "[2026-11-18T11:06:41+0000] [PACMAN] Running 'pacman -Su --noconfirm'\n",
        );
        // The update copied `/boot` into `@` before its journal's first line.
        assert!(boot::backup(&machine(r, Script::default())).is_ok());
    }

    /// Audit RV-SYS-1, ADR 0172: libalpm writes `transaction started`
    /// without an fsync, so after a power cut the log can lack it while the
    /// upgrade's changes reached the disk. In a later boot the log alone is
    /// no proof: `snapper status` lists a change under `/usr`, so the update
    /// is undone, and its pre snapshot is never deleted.
    #[test]
    fn a_log_line_lost_in_a_power_cut_is_no_proof_that_nothing_changed() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        upgrade_kernel(r.clone())();
        cut_at_pacman(&r, Some("boot-a"), "boot-b");
        let cp = snap_dbs(&r, 60, Some(61));
        let s = Script::default()
            .out(
                "snapper --no-dbus -c root status 60..0",
                "c..... /usr/lib/modules\n",
            )
            .out(&post_as(60, "simurvan update (interrupted)"), "61\n")
            .effect(
                "snapper --no-dbus -c root undochange 60..61",
                undo_kernel(r.clone()),
                Reply::Out(String::new()),
            )
            .out(&cp, "");
        let m = machine(&r, healthy(s, &[]));
        let got = recover(&m).map(|r| r.action);
        assert_eq!(got.ok(), Some(Recovered::Undone { pre: 60 }));
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(
            !m.exec.seen().iter().any(|c| c.contains(" delete ")),
            "the pre snapshot is the way back: {:?}",
            m.exec.seen()
        );
        assert_eq!(read(&r.join("boot/vmlinuz-linux")), "k6.17");
        assert_eq!(phase(&r), "finished");
    }

    /// ADR 0172: in a later boot, or with no boot recorded (a journal from
    /// before this), the log's proof stands when snapper sees no change
    /// where a transaction leaves one first (`/usr`,
    /// `/var/lib/pacman/local`); changes elsewhere are someone else's. The
    /// journal is closed and the pre snapshot kept.
    #[test]
    fn a_later_boot_closes_only_when_snapper_sees_no_package_change() {
        for recorded in [Some("boot-a"), None] {
            let t = setup().expect("test fixture");
            let r = t.path().to_owned();
            cut_at_pacman(&r, recorded, "boot-b");
            let s = Script::default().out(
                "snapper --no-dbus -c root status 60..0",
                "c..... /etc/hostname\n+..... /var/lib/pacman/sync/core.db\n+..... /usr2/x\n",
            );
            let m = machine(&r, s);
            assert_eq!(
                recover(&m).ok().map(|r| r.action),
                Some(Recovered::Closed {
                    phase: "pacman (snapshot 60)".into()
                }),
                "{recorded:?}"
            );
            assert!(m.exec.done(), "{recorded:?}: {:?}", m.exec.seen());
            assert!(!r.join("var/lib/pacman/db.lck").exists());
            assert_eq!(phase(&r), "finished");
        }
        // A change in the package database, or a status that cannot be
        // read, is no proof.
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        cut_at_pacman(&r, Some("boot-a"), "boot-b");
        let j = read_journal(&machine(&r, Script::default()))
            .ok()
            .flatten()
            .expect("journal");
        let local = Script::default().out(
            "snapper --no-dbus -c root status 60..0",
            "-..... /var/lib/pacman/local/linux-6.17-1\n",
        );
        assert!(!unchanged_since(&machine(&r, local), &j, 60));
        let fails = Script::default().fail("snapper --no-dbus -c root status 60..0", "no");
        assert!(!unchanged_since(&machine(&r, fails), &j, 60));
    }

    /// What mkinitcpio's `60-mkinitcpio-remove.hook` does to `/boot` when
    /// the kernel's version changes, before the transaction starts.
    fn remove_hook_ran(r: &Path) {
        for f in [
            "vmlinuz-linux",
            "initramfs-linux.img",
            "initramfs-linux-fallback.img",
        ] {
            assert!(std::fs::remove_file(r.join("boot").join(f)).is_ok());
        }
    }

    /// Audit RV-SYS-2: a kernel upgrade cut off during its
    /// `PreTransaction` hooks, after mkinitcpio's removal hook deleted the
    /// kernel from `/boot`, before `transaction started`. A hook ran, so
    /// something may have changed: the update is undone and `/boot` holds
    /// its kernel again, where the closed recovery left the default entry
    /// with no kernel (`/boot/vmlinuz-linux exists = false`).
    #[test]
    fn a_cut_during_the_pre_transaction_hooks_is_undone_with_boot() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        with_entry(&r);
        write(&r, "boot/simurvan-fallback/armed", "");
        cut_at_pacman(&r, Some("boot-a"), "boot-a");
        write(
            &r,
            "var/log/pacman.log",
            "[2026-11-18T11:06:41+0000] [PACMAN] Running 'pacman -Su --noconfirm'\n\
             [2026-11-18T11:07:30+0000] [ALPM] running '60-mkinitcpio-remove.hook'...\n",
        );
        remove_hook_ran(&r);
        let cp = snap_dbs(&r, 60, Some(61));
        let s = Script::default()
            .out(&post_as(60, "simurvan update (interrupted)"), "61\n")
            .out("snapper --no-dbus -c root undochange 60..61", "")
            .out(&cp, "");
        let m = machine(&r, healthy(s, &[]).out(DISARM, ""));
        let got = recover(&m).map(|r| r.action);
        assert!(
            matches!(got, Ok(Recovered::Undone { pre: 60 })),
            "{got:?}: {:?}",
            m.exec.seen()
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(read(&r.join("boot/vmlinuz-linux")), "k6.17");
        assert!(!fallback::is_armed(&m));
        // A scriptlet's output is a change as well.
        let since = 1_795_000_000;
        write(
            &r,
            "var/log/pacman.log",
            "[2026-11-18T11:06:41+0000] [PACMAN] Running 'pacman -Su'\n\
             [2026-11-18T11:06:42+0000] [ALPM-SCRIPTLET] ==> dkms remove\n",
        );
        assert!(!no_transaction_since(&m, since));
    }

    /// Audit RV-SYS-2, ADR 0172: in a later boot the hook's log line can be
    /// lost with the rest, and snapper does not see the EFI partition. A
    /// closed recovery puts `/boot` back from `@`'s boot backup before the
    /// fallback goes off; when it cannot, nothing is closed and the
    /// fallback stays the default.
    #[test]
    fn a_closed_recovery_puts_boot_back_before_the_fallback_goes_off() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        with_entry(&r);
        write(&r, "boot/simurvan-fallback/armed", "");
        cut_at_pacman(&r, Some("boot-a"), "boot-b");
        remove_hook_ran(&r);
        let s = Script::default()
            .out("snapper --no-dbus -c root status 60..0", "")
            .out(DISARM, "");
        let m = machine(&r, s);
        assert_eq!(
            recover(&m).ok().map(|r| r.action),
            Some(Recovered::Closed {
                phase: "pacman (snapshot 60)".into()
            })
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(read(&r.join("boot/vmlinuz-linux")), "k6.17");
        assert_eq!(read(&r.join("boot/initramfs-linux-fallback.img")), "k6.17");
        assert!(!fallback::is_armed(&m));

        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        with_entry(&r);
        write(&r, "boot/simurvan-fallback/armed", "");
        cut_at_pacman(&r, Some("boot-a"), "boot-b");
        remove_hook_ran(&r);
        assert!(std::fs::remove_dir_all(r.join("var/lib/simurvan/boot")).is_ok());
        let m = machine(
            &r,
            Script::default().out("snapper --no-dbus -c root status 60..0", ""),
        );
        let got = recover(&m);
        assert!(
            matches!(&got, Err(Error::Invalid(why)) if why.contains("could not put /boot back")),
            "{got:?}"
        );
        assert!(fallback::is_armed(&m), "the fallback stays the default");
        assert_eq!(phase(&r), "pacman");
    }

    /// ADR 0172: the journal names the boot the update started in.
    #[test]
    fn the_journal_names_the_boot_the_update_started_in() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        write(&r, "proc/sys/kernel/random/boot_id", "boot-a\n");
        let seen = std::rc::Rc::new(std::cell::RefCell::new(String::new()));
        let (r2, seen2) = (r.clone(), seen.clone());
        let s = begin(&[], 12)
            .effect(
                PACMAN,
                move || *seen2.borrow_mut() = read(&r2.join(journal::PATH.trim_start_matches('/'))),
                Reply::Code(1),
            )
            .out(&post(12), "13\n")
            .out("snapper --no-dbus -c root status 12..13", "");
        let m = machine(&r, s);
        assert!(matches!(run(&m, &opts()), Ok(Outcome::Unchanged { .. })));
        let at_pacman = Entry::parse(&seen.borrow()).ok().and_then(|e| e.boot);
        assert_eq!(at_pacman.as_deref(), Some("boot-a"));
    }

    /// ADR 0154: only a log that proves no transaction began closes an
    /// update cut off at `pacman`; anything else is undone as before.
    #[test]
    fn only_pacmans_log_proves_that_no_transaction_began() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        let m = machine(&r, Script::default());
        let since = 1_795_000_000;
        let ran = "[2026-11-18T11:06:41+0000] [PACMAN] Running 'pacman -Su'\n";
        // No log at all: the log may be elsewhere (LogFile) or syslog.
        assert!(!no_transaction_since(&m, since));
        write(&r, "var/log/pacman.log", ran);
        assert!(no_transaction_since(&m, since));
        // A transaction began after the update started: undo.
        write(
            &r,
            "var/log/pacman.log",
            &format!("{ran}[2026-11-18T07:37:00-0330] [ALPM] transaction started\n"),
        );
        assert!(!no_transaction_since(&m, since));
        // No pacman run logged since the update started: no proof.
        write(
            &r,
            "var/log/pacman.log",
            "[2026-11-18T11:06:39+0000] [PACMAN] Running 'pacman -Sy'\n",
        );
        assert!(!no_transaction_since(&m, since));
        assert_eq!(log_time("[2026-11-18T14:36:40+0330] [ALPM] x"), Some(since));
        assert_eq!(log_time("[2026-11-18T07:36:40-0330] [ALPM] x"), Some(since));
        assert_eq!(log_time("[2026-11-18 11:06] [PACMAN] old form"), None);
        assert_eq!(log_time("not a log line"), None);
    }

    /// Audit RV-SYS-3: the clock stepped back between pacman's start and
    /// its transaction, so `transaction started` carries a time before the
    /// update's. It is after the update's pacman run in the log, so it
    /// counts: no proof that nothing changed.
    #[test]
    fn a_clock_step_back_does_not_hide_the_transaction() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        let m = machine(&r, Script::default());
        // 2026-11-18T11:06:40Z.
        let since = 1_795_000_000;
        write(
            &r,
            "var/log/pacman.log",
            "[2026-11-18T11:00:00+0000] [PACMAN] Running 'pacman -Q'\n\
             [2026-11-18T11:06:41+0000] [PACMAN] Running 'pacman -Su --noconfirm'\n\
             [2026-11-18T11:06:30+0000] [ALPM] transaction started\n\
             [2026-11-18T11:06:31+0000] [ALPM] upgraded linux (6.17-1 -> 6.18-1)\n",
        );
        assert!(!no_transaction_since(&m, since));
        // Lines before the first one at or after the update's start are
        // still another run's.
        write(
            &r,
            "var/log/pacman.log",
            "[2026-11-18T11:00:00+0000] [PACMAN] Running 'pacman -S foo'\n\
             [2026-11-18T11:00:01+0000] [ALPM] transaction started\n\
             [2026-11-18T11:06:41+0000] [PACMAN] Running 'pacman -Su --noconfirm'\n",
        );
        assert!(no_transaction_since(&m, since));
    }

    /// Audit SY-17 review: a boot that does not name `@` stops a new update
    /// or rollback, never the undo of one that was cut off; refusing that
    /// would leave the half-applied update in place.
    #[test]
    fn a_boot_that_does_not_name_the_root_still_undoes_a_cut_off_update() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        write(&r, "proc/cmdline", "root=UUID=x rw quiet\n");
        assert!(
            matches!(crate::layout::check(&machine(&r, Script::default())), Err(Error::Layout(e)) if e.contains("this boot")),
            "a new update is refused"
        );
        upgrade_kernel(r.clone())();
        journal_at(&r, "version=1\nphase=pacman\npre=60\ndesktop=\n");
        write(&r, "var/lib/pacman/db.lck", "");
        let cp = snap_dbs(&r, 60, Some(61));
        let s = Script::default()
            .out(&post_as(60, "simurvan update (interrupted)"), "61\n")
            .effect(
                "snapper --no-dbus -c root undochange 60..61",
                undo_kernel(r.clone()),
                Reply::Out(String::new()),
            )
            .out(&cp, "");
        let m = machine(&r, healthy(s, &[]));
        let got = recover(&m).map(|r| r.action);
        assert_eq!(got.ok(), Some(Recovered::Undone { pre: 60 }));
        assert_eq!(read(&r.join("boot/vmlinuz-linux")), "k6.17");
        assert_eq!(phase(&r), "finished");
    }

    #[test]
    fn recover_without_room_for_a_snapshot_undoes_against_the_live_system() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        journal_at(&r, "version=1\nphase=applied\npre=62\ncode=0\n");
        let cp = snap_dbs(&r, 62, None);
        let s = Script::default()
            .fail(&post_as(62, "simurvan update (interrupted)"), "no space")
            .out("snapper --no-dbus -c root undochange 62..0", "")
            .out(&cp, "");
        let m = machine(&r, healthy(s, &[]));
        assert!(matches!(
            recover(&m).map(|r| r.action),
            Ok(Recovered::Undone { pre: 62, .. })
        ));
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    #[test]
    fn recover_finishes_an_undo_that_was_cut_off() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        journal_at(&r, "version=1\nphase=undoing\npre=64\npost=65\n");
        let cp = snap_dbs(&r, 64, Some(65));
        let s = Script::default()
            .out("snapper --no-dbus -c root undochange 64..65", "")
            .out(&cp, "");
        let m = machine(&r, healthy(s, &[]));
        assert!(matches!(
            recover(&m).map(|r| r.action),
            Ok(Recovered::Undone { pre: 64, .. })
        ));
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    #[test]
    fn a_failed_recovery_keeps_the_journal_and_names_the_snapshot() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        journal_at(&r, "version=1\nphase=undoing\npre=66\npost=67\n");
        snap_dbs(&r, 66, Some(67));
        let s = Script::default().fail("snapper --no-dbus -c root undochange 66..67", "boom");
        let m = machine(&r, s);
        let got = recover(&m);
        assert!(
            matches!(&got, Err(Error::Invalid(msg)) if msg.contains("sudo simurvan rollback 66")),
            "{got:?}"
        );
        assert_eq!(phase(&r), "undoing");
    }

    #[test]
    fn recover_waits_for_a_running_pacman() {
        let t = setup().expect("test fixture");
        let r = t.path();
        journal_at(r, "version=1\nphase=pacman\npre=1\n");
        holds_lock(r, 4242);
        let m = machine(r, Script::default());
        assert!(matches!(recover(&m), Err(Error::Busy(_))));
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        assert_eq!(phase(r), "pacman");
    }

    #[test]
    fn a_failure_at_any_undo_step_is_recovered_by_running_again() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        journal_at(&r, "version=1\nphase=undoing\npre=68\npost=69\n");
        let cp = snap_dbs(&r, 68, Some(69));
        crate::failpoint::arm("undo:undochange");
        assert!(recover(&machine(&r, Script::default())).is_err());
        crate::failpoint::disarm_all();
        assert_eq!(phase(&r), "undoing");
        let s = Script::default()
            .out("snapper --no-dbus -c root undochange 68..69", "")
            .out(&cp, "");
        let m = machine(&r, healthy(s, &[]));
        assert!(matches!(
            recover(&m).map(|r| r.action),
            Ok(Recovered::Undone { pre: 68, .. })
        ));
    }

    /// What `snapper undochange` does to pacman's database: the canary
    /// back from 3-1 to 2-1 in the live root.
    fn undo_db(r: PathBuf) -> impl Fn() {
        move || {
            let _ = std::fs::remove_dir_all(r.join("var/lib/pacman/local/canary-3-1"));
            crate::pkgfiles::tests::add_pkg(
                &r,
                "canary",
                "2-1",
                &["usr/", "usr/bin/", "usr/bin/qs"],
            );
        }
    }

    #[test]
    fn an_undo_cut_off_after_undochange_still_puts_the_package_files_back() {
        // audit SY-3: the first undo puts the database back, then stops
        // before the package files are copied. The next run's comparison
        // of databases would find nothing changed; the files must still
        // come back.
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        journal_at(&r, "version=1\nphase=undoing\npre=70\n");
        let cp = snap_dbs(&r, 70, None);
        let s = Script::default()
            .fail(&post_as(70, "simurvan update (interrupted)"), "no space")
            .effect(
                "snapper --no-dbus -c root undochange 70..0",
                undo_db(r.clone()),
                Reply::Out(String::new()),
            )
            .fail(&cp, "cp: power lost");
        assert!(recover(&machine(&r, s)).is_err());
        assert_eq!(phase(&r), "undoing");
        // The next boot: now there is room for the interrupted post
        // snapshot, which holds the half undone root (database already back).
        let half = r.join(".snapshots/71/snapshot");
        crate::pkgfiles::tests::add_pkg(
            &half,
            "canary",
            "2-1",
            &["usr/", "usr/bin/", "usr/bin/qs"],
        );
        let s = Script::default()
            .out(&post_as(70, "simurvan update (interrupted)"), "71\n")
            .out("snapper --no-dbus -c root undochange 70..71", "")
            .out(&cp, "");
        let m = machine(&r, healthy(s, &[]));
        let got = recover(&m).map(|r| r.action);
        assert!(
            m.exec.seen().contains(&cp),
            "the package files were not put back: {got:?} {:?}",
            m.exec.seen()
        );
        assert!(
            matches!(got, Ok(Recovered::Undone { pre: 70, .. })),
            "{got:?}"
        );
        assert!(
            m.exec.seen().contains(&cp),
            "the package files were not put back: {:?}",
            m.exec.seen()
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        // The saved database went with the finished undo.
        assert!(!r.join("var/lib/simurvan/update/undo-post-db").exists());
    }

    /// A kernel image Limine's health check takes for one: the boot
    /// protocol's signature at 0x202.
    fn bzimage(tag: &str) -> Vec<u8> {
        let mut b = vec![0u8; 0x210];
        b[0x202..0x206].copy_from_slice(b"HdrS");
        b.extend(tag.bytes());
        b
    }

    #[test]
    fn an_undone_update_puts_the_previous_limine_binary_back() {
        // audit SY-5: the update brought a new limine; its hook wrote the
        // new binary to the firmware entry's copy and marked it pending.
        // The undo puts the package back, and the binary with it.
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        journal_at(&r, "version=1\nphase=undoing\npre=72\npost=73\n");
        let cp = snap_dbs(&r, 72, Some(73));
        let old_kernel = bzimage("k6.17");
        assert!(std::fs::write(r.join("boot/vmlinuz-linux"), &old_kernel).is_ok());
        assert!(
            std::fs::write(
                r.join(".snapshots/72/snapshot/var/lib/simurvan/boot/vmlinuz-linux"),
                &old_kernel
            )
            .is_ok()
        );
        let files = crate::limine::KernelFiles::arch_linux(None);
        let esp = r.join("boot");
        for slot in [crate::limine::SLOT_A, crate::limine::SLOT_B] {
            assert!(crate::limine::fill_slot(&esp, slot, &esp, &files).is_ok());
        }
        write(
            &r,
            "boot/limine/limine.conf",
            &crate::limine::standard(&files, "root=UUID=x rw rootflags=subvol=@").render(),
        );
        write(&r, "usr/share/limine/BOOTX64.EFI", "limine-12.11.3");
        write(&r, "boot/EFI/simurvan/BOOTX64.EFI", "limine-12.11.3");
        write(&r, "boot/EFI/BOOT/BOOTX64.EFI", "limine-12.11.1");
        write(
            &r,
            &format!("boot/{}", crate::limine::LIMINE_PENDING),
            "pending",
        );
        let rr = r.clone();
        let s = Script::default()
            .effect(
                "snapper --no-dbus -c root undochange 72..73",
                move || {
                    let _ =
                        std::fs::write(rr.join("usr/share/limine/BOOTX64.EFI"), "limine-12.11.1");
                },
                Reply::Out(String::new()),
            )
            .out(&cp, "")
            .out(
                "findmnt -n -o SOURCE,FSTYPE,OPTIONS --mountpoint /boot",
                "/dev/vda1 vfat rw,relatime\n",
            )
            .out("df -B1 --output=avail /boot", "Avail\n524288000\n");
        let m = machine(&r, healthy(s, &[]));
        let got = recover(&m).map(|r| r.action);
        assert_eq!(
            read(&r.join("boot/EFI/simurvan/BOOTX64.EFI")),
            "limine-12.11.1",
            "the firmware entry still starts the Limine the undo took away: {got:?} {:?}",
            m.exec.seen()
        );
        assert!(
            !r.join(format!("boot/{}", crate::limine::LIMINE_PENDING))
                .exists(),
            "nothing new is pending any more"
        );
        assert_eq!(read(&r.join("boot/EFI/BOOT/BOOTX64.EFI")), "limine-12.11.1");
        assert!(
            matches!(got, Ok(Recovered::Undone { pre: 72, .. })),
            "{got:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    // Health checks.

    #[test]
    fn health_catches_broken_kernels_entries_and_programs() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let m = machine(r, healthy(Script::default(), &[]));
        let none = health(&m, &[]);
        assert!(none.is_empty(), "{none:?}");

        let texts = |m: &Machine<Script>| -> Vec<String> {
            health(m, &[]).into_iter().map(|p| p.text).collect()
        };
        write(r, "boot/initramfs-linux.img", "");
        assert!(std::fs::remove_file(r.join("usr/lib/modules/6.17.0-arch1-1/modules.dep")).is_ok());
        write(
            r,
            "boot/loader/entries/arch.conf",
            "linux /vmlinuz-linux\ninitrd /intel-ucode.img\n",
        );
        write(r, "etc/fstab", "# empty\n");
        {
            use std::os::unix::fs::PermissionsExt;
            let p = r.join("usr/bin/simurvan");
            assert!(std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o644)).is_ok());
        }
        let s = Script::default()
            .out("pacman -Dk", "")
            .out("/usr/bin/pacman --version", "")
            .out("/usr/bin/snapper --version", "")
            .fail("/usr/lib/systemd/systemd --version", "libsystemd-shared.so");
        let got = texts(&machine(r, s));
        let want = [
            "/usr/lib/modules/6.17.0-arch1-1/modules.dep is missing",
            "/boot/initramfs-linux.img is empty",
            "arch.conf needs /boot/intel-ucode.img",
            "/etc/fstab is missing or mounts nothing at /",
            "systemd does not start",
            "simurvan is not an executable file",
        ];
        assert_eq!(got.len(), want.len(), "{got:?}");
        for w in want {
            assert!(got.iter().any(|g| g.contains(w)), "{w} not in {got:?}");
        }
    }

    #[test]
    fn health_reads_limines_config_for_the_files_the_boot_needs() {
        let t = setup().expect("test fixture");
        let r = t.path();
        write(
            r,
            "boot/limine/limine.conf",
            "timeout: 0\n\n/simurvan\n    protocol: linux\n    path: boot():/vmlinuz-linux\n    module_path: boot():/intel-ucode.img\n    module_path: boot():/initramfs-linux.img\n    cmdline: root=UUID=x rw rootflags=subvol=@\n",
        );
        // A real bzImage carries "HdrS" at 0x202.
        let mut kernel = vec![0u8; 0x400];
        kernel[0x202..0x206].copy_from_slice(b"HdrS");
        assert!(std::fs::write(r.join("boot/vmlinuz-linux"), &kernel).is_ok());
        let m = machine(r, healthy(Script::default(), &[]));
        let got: Vec<String> = health(&m, &[]).into_iter().map(|p| p.text).collect();
        assert_eq!(got.len(), 1, "{got:?}");
        assert!(
            got[0].contains("simurvan needs /boot/intel-ucode.img"),
            "{got:?}"
        );
        // A corrupted kernel image: present, not empty, no boot signature.
        write(r, "boot/intel-ucode.img", "U");
        kernel[0x202..0x206].copy_from_slice(b"\0\0\0\0");
        assert!(std::fs::write(r.join("boot/vmlinuz-linux"), &kernel).is_ok());
        let m = machine(r, healthy(Script::default(), &[]));
        let got: Vec<String> = health(&m, &[]).into_iter().map(|p| p.text).collect();
        assert_eq!(got.len(), 1, "{got:?}");
        assert!(
            got[0].contains(
                "vmlinuz-linux, which the boot entry simurvan starts, is not a Linux kernel image"
            ),
            "{got:?}"
        );
    }

    #[test]
    fn the_boot_side_refuses_before_anything_changes() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let mnt = "36 1 0:30 /@ / rw - btrfs /dev/vda2 rw,subvol=/@\n";
        let esp = "40 36 254:1 / /boot rw,relatime - vfat /dev/vda1 rw\n";
        write(
            r,
            "etc/fstab",
            "UUID=a / btrfs rw,subvol=/@ 0 0\nUUID=B /boot vfat rw 0 2\n",
        );
        write(r, "proc/self/mountinfo", mnt);
        let none = || machine(r, Script::default());
        assert!(
            matches!(check_boot(&none()), Err(Error::Layout(e)) if e.contains("nothing is mounted there"))
        );
        write(r, "proc/self/mountinfo", &format!("{mnt}{esp}"));
        // Not a Limine machine: nothing more to check.
        assert!(check_boot(&none()).is_ok());
        for (n, b) in [
            ("vmlinuz-linux", "K"),
            ("initramfs-linux.img", "I"),
            ("intel-ucode.img", "U"),
        ] {
            write(r, &format!("boot/{n}"), b);
        }
        let files = crate::limine::KernelFiles::arch_linux(Some("intel-ucode.img"));
        let conf = crate::limine::standard(&files, "root=UUID=x rw").render();
        write(
            r,
            "boot/limine/limine.conf",
            &conf.replace("timeout: 0\n", "timeout: 0\ndefault_entry: 2\n"),
        );
        assert!(
            matches!(check_boot(&none()), Err(Error::Invalid(e)) if e.contains("line 7") && e.contains("default_entry"))
        );
        write(r, "boot/limine/limine.conf", &conf);
        let fm = "findmnt -n -o SOURCE,FSTYPE,OPTIONS --mountpoint /boot";
        let df = "df -B1 --output=avail /boot";
        let full = Script::default()
            .out(fm, "/dev/vda1 vfat rw,relatime\n")
            .out(df, "Avail\n1048576\n");
        assert!(
            matches!(check_boot(&machine(r, full)), Err(Error::NoSpace(e)) if e.contains("1 MiB free"))
        );
        let ro = Script::default().out(fm, "/dev/vda1 vfat ro,relatime\n");
        assert!(
            matches!(check_boot(&machine(r, ro)), Err(Error::Layout(e)) if e.contains("read-only"))
        );
        let room = Script::default()
            .out(fm, "/dev/vda1 vfat rw,relatime\n")
            .out(df, "Avail\n524288000\n");
        assert!(check_boot(&machine(r, room)).is_ok());
    }

    /// A Limine machine whose boot side is fine but for `conf`: the mounts,
    /// the kernel files and room on the EFI partition, as `check_boot` reads
    /// them. Returns `check_boot`'s verdict.
    fn check_boot_with(conf: &str) -> Result<(), Error> {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        write(
            r,
            "etc/fstab",
            "UUID=a / btrfs rw,subvol=/@ 0 0\nUUID=B /boot vfat rw 0 2\n",
        );
        write(
            r,
            "proc/self/mountinfo",
            "36 1 0:30 /@ / rw - btrfs /dev/vda2 rw,subvol=/@\n40 36 254:1 / /boot rw,relatime - vfat /dev/vda1 rw\n",
        );
        for (n, b) in [("vmlinuz-linux", "K"), ("initramfs-linux.img", "I")] {
            write(r, &format!("boot/{n}"), b);
        }
        write(r, "boot/limine/limine.conf", conf);
        let room = Script::default()
            .out(
                "findmnt -n -o SOURCE,FSTYPE,OPTIONS --mountpoint /boot",
                "/dev/vda1 vfat rw,relatime\n",
            )
            .out("df -B1 --output=avail /boot", "Avail\n524288000\n");
        check_boot(&machine(r, room))
    }

    /// Audit SY-8: options of the admin's own in limine.conf (Limine's
    /// `verbose`, `graphics`, another wallpaper) and a menu entry of their
    /// own stopped every update before its snapshot, security updates too,
    /// because the config was read as exactly what Simurvan writes. They are
    /// the admin's to keep (ADR 0131): the update goes on.
    #[test]
    fn an_admins_own_boot_options_and_entry_no_longer_stop_the_update() {
        let files = crate::limine::KernelFiles::arch_linux(None);
        let conf = crate::limine::standard(&files, "root=UUID=x rw").render();
        let edited = format!(
            "{}\n/my-lts\n    protocol: linux\n    path: boot():/vmlinuz-linux-lts#0123abcd\n    cmdline: root=UUID=x rw\n",
            conf.replace(
                "timeout: 0\n",
                "timeout: 0\nverbose: yes\ngraphics: no\nwallpaper: boot():/w.png\n"
            )
        );
        let got = check_boot_with(&edited);
        assert!(got.is_ok(), "{got:?}");
    }

    /// The boot path stays critical (ADR 0131): an entry that lost its
    /// root, or a Limine that checks an enrolled config checksum (every
    /// change to the config would stop the next boot at its panic), stops
    /// the update before its snapshot.
    #[test]
    fn a_boot_path_that_would_break_the_next_boot_still_stops_the_update() {
        let files = crate::limine::KernelFiles::arch_linux(None);
        let rootless = crate::limine::standard(&files, "rw quiet").render();
        assert!(
            matches!(check_boot_with(&rootless), Err(Error::Invalid(e)) if e.contains("no root=")),
            "{:?}",
            check_boot_with(&rootless)
        );
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let conf = crate::limine::standard(&files, "root=UUID=x rw").render();
        for (n, b) in [("vmlinuz-linux", "K"), ("initramfs-linux.img", "I")] {
            write(r, &format!("boot/{n}"), b);
        }
        write(r, "boot/limine/limine.conf", &conf);
        write(r, "etc/fstab", "UUID=a / btrfs rw,subvol=/@ 0 0\n");
        let mut bin = b"MZ....++CONFIG_B2SUM_SIGNATURE++".to_vec();
        bin.extend(std::iter::repeat_n(b'0', 128));
        write(
            r,
            "boot/EFI/simurvan/BOOTX64.EFI",
            &String::from_utf8_lossy(&bin),
        );
        let room = || {
            Script::default()
                .out(
                    "findmnt -n -o SOURCE,FSTYPE,OPTIONS --mountpoint /boot",
                    "/dev/vda1 vfat rw,relatime\n",
                )
                .out("df -B1 --output=avail /boot", "Avail\n524288000\n")
        };
        assert!(
            check_boot(&machine(r, room())).is_ok(),
            "no checksum enrolled"
        );
        let mut enrolled = b"MZ....++CONFIG_B2SUM_SIGNATURE++".to_vec();
        enrolled.extend(std::iter::repeat_n(b'a', 128));
        write(
            r,
            "boot/EFI/simurvan/BOOTX64.EFI",
            &String::from_utf8_lossy(&enrolled),
        );
        let got = check_boot(&machine(r, Script::default()));
        assert!(
            matches!(&got, Err(Error::Invalid(e)) if e.contains("checksum enrolled") && e.contains("EFI/simurvan/BOOTX64.EFI") && e.contains("sudo cp /usr/share/limine/BOOTX64.EFI /boot/EFI/simurvan/BOOTX64.EFI")),
            "{got:?}"
        );
        // A checksum that starts with `0`, and a BLAKE3 one in the upper
        // half of a 256-digit slot, are enrolled all the same (Limine's
        // `hash_enrolled_empty`: any digit not `0`); the empty slot ends
        // where its digits do.
        for (sum, enrolled) in [
            (format!("0{}", "f".repeat(127)), true),
            (format!("{}{}", "0".repeat(128), "1".repeat(128)), true),
            (format!("{}\0abc", "0".repeat(256)), false),
            (format!("{}\0ffff", "0".repeat(128)), false),
        ] {
            let mut bin = b"MZ....++CONFIG_B2SUM_SIGNATURE++".to_vec();
            bin.extend(sum.as_bytes());
            write(
                r,
                "boot/EFI/simurvan/BOOTX64.EFI",
                &String::from_utf8_lossy(&bin),
            );
            let got = check_boot(&machine(r, room()));
            assert_eq!(
                matches!(&got, Err(Error::Invalid(e)) if e.contains("checksum enrolled")),
                enrolled,
                "{sum}: {got:?}"
            );
        }
    }

    /// A default slot that is not whole stops the update before anything
    /// changes, before the EFI partition is even looked at (audit SYS-12).
    #[test]
    fn a_damaged_default_slot_is_refused_before_anything_changes() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        write(
            r,
            "etc/fstab",
            "UUID=a / btrfs rw,subvol=/@ 0 0\nUUID=B /boot vfat rw 0 2\n",
        );
        write(
            r,
            "proc/self/mountinfo",
            "36 1 0:30 /@ / rw - btrfs /dev/vda2 rw,subvol=/@\n40 36 254:1 / /boot rw,relatime - vfat /dev/vda1 rw\n",
        );
        for (n, b) in [
            ("vmlinuz-linux", "K"),
            ("initramfs-linux.img", "I"),
            ("intel-ucode.img", "U"),
        ] {
            write(r, &format!("boot/{n}"), b);
        }
        let files = crate::limine::KernelFiles::arch_linux(Some("intel-ucode.img"));
        let esp = r.join("boot");
        for slot in [crate::limine::SLOT_A, crate::limine::SLOT_B] {
            assert!(crate::limine::fill_slot(&esp, slot, &esp, &files).is_ok());
        }
        write(
            r,
            "boot/limine/limine.conf",
            &crate::limine::standard(&files, "root=UUID=x rw").render(),
        );
        let mut var = vec![7u8, 0, 0, 0];
        var.extend(
            crate::limine::Own::PreviousB
                .menu_id()
                .encode_utf16()
                .chain([0])
                .flat_map(u16::to_le_bytes),
        );
        let name = format!(
            "sys/firmware/efi/efivars/LoaderEntryDefault-{}",
            crate::limine::LOADER_GUID
        );
        assert!(std::fs::create_dir_all(r.join("sys/firmware/efi/efivars")).is_ok());
        assert!(std::fs::write(r.join(&name), &var).is_ok());
        // Same size, other bytes: only the hash can tell.
        write(r, "boot/simurvan/slot-b/vmlinuz-linux", "X");
        // No findmnt, no df: the refusal comes first.
        let m = machine(r, Script::default());
        let got = check_boot(&m);
        assert!(
            matches!(&got, Err(Error::Invalid(e))
                if e.contains(crate::limine::Own::PreviousB.menu_id())
                    && e.contains("has changed since it was copied")
                    && e.contains("sudo simurvan doctor")),
            "{got:?}"
        );
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        // The slot whole again: the boot side only checks the partition.
        write(r, "boot/simurvan/slot-b/vmlinuz-linux", "K");
        let room = Script::default()
            .out(
                "findmnt -n -o SOURCE,FSTYPE,OPTIONS --mountpoint /boot",
                "/dev/vda1 vfat rw,relatime\n",
            )
            .out("df -B1 --output=avail /boot", "Avail\n524288000\n");
        let m = machine(r, room);
        assert!(check_boot(&m).is_ok());
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    #[test]
    fn missing_initramfs_is_a_health_problem() {
        let t = setup().expect("test fixture");
        assert!(std::fs::remove_file(t.path().join("boot/initramfs-linux.img")).is_ok());
        let m = machine(t.path(), healthy(Script::default(), &[]));
        let p = health(&m, &[]);
        assert_eq!(p.len(), 1);
        assert!(p[0].text.contains("initramfs-linux.img"));
    }

    /// A Limine machine whose new kernel's trial is pending and whose
    /// running boot came up through it (`LoaderEntrySelected` names the
    /// trial entry), after an update that recorded `known` as the problems
    /// it already had. Returns the EFI variable directory.
    fn trial_booted(r: &Path, known: &str) -> PathBuf {
        let files = crate::limine::KernelFiles::arch_linux(None);
        write(
            r,
            "boot/limine/limine.conf",
            &crate::limine::standard(&files, "root=UUID=x rw").render(),
        );
        // A real bzImage carries "HdrS" at 0x202.
        let mut kernel = vec![0u8; 0x400];
        kernel[0x202..0x206].copy_from_slice(b"HdrS");
        // The current entry and both slots (the previous kernel) complete.
        for dir in ["boot", "boot/simurvan/slot-a", "boot/simurvan/slot-b"] {
            write(r, &format!("{dir}/initramfs-linux.img"), "I");
            assert!(std::fs::write(r.join(dir).join("vmlinuz-linux"), &kernel).is_ok());
        }
        write(
            r,
            &format!("boot/{}", crate::limine::TRIAL),
            &format!("{}\n", crate::limine::Own::PreviousA.menu_id()),
        );
        journal_at(
            r,
            &format!("version=1\nphase=finished\nresult=updated, snapshots 1..2\nknown={known}\n"),
        );
        let vars = r.join("sys/firmware/efi/efivars");
        assert!(std::fs::create_dir_all(&vars).is_ok());
        for (name, value) in [
            ("LoaderEntrySelected", crate::limine::Own::Trial.menu_id()),
            (
                "LoaderEntryDefault",
                crate::limine::Own::PreviousA.menu_id(),
            ),
        ] {
            let mut bytes = vec![7u8, 0, 0, 0];
            bytes.extend(value.encode_utf16().chain([0]).flat_map(u16::to_le_bytes));
            assert!(
                std::fs::write(
                    vars.join(format!("{name}-{}", crate::limine::LOADER_GUID)),
                    bytes
                )
                .is_ok()
            );
        }
        vars
    }

    /// An arm64 kernel Image: no x86 setup header, `ARM\x64` at 0x38
    /// (Documentation/arch/arm64/booting.rst), then `tag` so two kernels
    /// differ.
    fn arm64_image(tag: &str) -> Vec<u8> {
        let mut b = vec![0u8; 0x210];
        b[0..2].copy_from_slice(b"MZ");
        b[0x38..0x3C].copy_from_slice(b"ARM\x64");
        b.extend(tag.bytes());
        b
    }

    /// An EFI zboot kernel (arm64's compressed image): `MZ`, then `zimg`
    /// at 4 (drivers/firmware/efi/libstub/zboot-header.S).
    fn zboot_image(tag: &str) -> Vec<u8> {
        let mut b = vec![0u8; 0x210];
        b[0..2].copy_from_slice(b"MZ");
        b[4..8].copy_from_slice(b"zimg");
        b.extend(tag.bytes());
        b
    }

    fn machine_of(arch: crate::Arch, r: &Path, s: Script) -> Machine<Script> {
        Machine {
            root: r.to_owned(),
            exec: s,
            arch,
        }
    }

    /// Audit SY-7: the update's health check tested every Limine kernel for
    /// the x86 boot protocol's `HdrS`, so on aarch64 every good kernel was
    /// "not a Linux kernel image" (and a really corrupt one was hidden
    /// among them). Each machine judges images by its own architecture.
    #[test]
    fn a_kernel_image_is_judged_by_the_machines_own_architecture() {
        let t = setup().expect("test fixture");
        let r = t.path();
        write(
            r,
            "boot/limine/limine.conf",
            "timeout: 0\n\n/simurvan\n    protocol: linux\n    path: boot():/vmlinuz-linux\n    module_path: boot():/initramfs-linux.img\n    cmdline: root=UUID=x rw rootflags=subvol=@\n",
        );
        let texts = |arch| -> Vec<String> {
            let m = machine_of(arch, r, healthy(Script::default(), &[]));
            health(&m, &[]).into_iter().map(|p| p.text).collect()
        };
        let not_a_kernel =
            "vmlinuz-linux, which the boot entry simurvan starts, is not a Linux kernel image";
        for (arch, image, good) in [
            (crate::Arch::Aarch64, arm64_image("k6.18"), true),
            (crate::Arch::Aarch64, zboot_image("k6.18"), true),
            (crate::Arch::Aarch64, bzimage("k6.18"), false),
            (crate::Arch::Aarch64, b"MZ not a kernel".to_vec(), false),
            (crate::Arch::X86_64, bzimage("k6.18"), true),
            (crate::Arch::X86_64, arm64_image("k6.18"), false),
        ] {
            assert!(std::fs::write(r.join("boot/vmlinuz-linux"), &image).is_ok());
            let got = texts(arch);
            if good {
                assert!(got.is_empty(), "{arch:?}: {got:?}");
            } else {
                assert!(
                    got.len() == 1 && got[0].contains(not_a_kernel),
                    "{arch:?}: {got:?}"
                );
            }
        }
    }

    #[test]
    fn a_trial_that_boots_but_fails_the_health_check_is_not_blessed() {
        // ADR 0021 decision 6: the new kernel is blessed when its trial boot
        // reaches the boot check *and passes the health check* (audit SYS-03).
        let t = setup().expect("test fixture");
        let r = t.path();
        trial_booted(r, "");
        // The trial kernel came up, but its modules cannot load.
        assert!(std::fs::remove_file(r.join("usr/lib/modules/6.17.0-arch1-1/modules.dep")).is_ok());
        let m = machine(r, healthy(Script::default(), &[]));
        let got = crate::limine::boot_check(&m);
        assert_ne!(got.as_ref().ok(), Some(&crate::limine::Check::Blessed));
        assert!(format!("{got:?}").contains("modules.dep"), "{got:?}");
        assert!(!format!("{got:?}").contains("slot-"), "{got:?}");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        // The previous kernel stays the default, and the failure is on
        // record (doctor shows it; the next update does not try it again).
        assert_eq!(
            crate::limine::EfiVars::of(&m)
                .get("LoaderEntryDefault")
                .as_deref(),
            Some(crate::limine::Own::PreviousA.menu_id())
        );
        assert!(
            r.join(format!("boot/{}", crate::limine::TRIAL_FAILED))
                .exists()
        );
        assert!(!r.join(format!("boot/{}", crate::limine::TRIAL)).exists());
    }

    /// Audit SY-24 (aarch64 fixtures): an aarch64 machine through the end
    /// of an update on Limine: its new arm64 kernel boots as the trial, the
    /// boot check finds the machine healthy and blesses it. With the x86
    /// signature every arm64 kernel was "not a Linux kernel image", a
    /// kernel problem, so every trial failed and the machine stayed on the
    /// kernel from before every update.
    #[test]
    fn an_aarch64_machines_new_kernel_is_blessed_after_its_trial_boot() {
        let t = setup().expect("test fixture");
        let r = t.path();
        trial_booted(r, "");
        for (dir, image) in [
            ("boot", arm64_image("k6.18")),
            ("boot/simurvan/slot-a", arm64_image("k6.17")),
            ("boot/simurvan/slot-b", zboot_image("k6.17")),
        ] {
            assert!(std::fs::write(r.join(dir).join("vmlinuz-linux"), image).is_ok());
        }
        let s = healthy(Script::default(), &[]).any_out("chattr -i", "");
        let m = machine_of(crate::Arch::Aarch64, r, s);
        assert_eq!(
            crate::limine::boot_check(&m).ok(),
            Some(crate::limine::Check::Blessed)
        );
        assert_eq!(
            crate::limine::EfiVars::of(&m).get("LoaderEntryDefault"),
            None,
            "the kernel from before is still the default"
        );
        assert!(!r.join(format!("boot/{}", crate::limine::TRIAL)).exists());
        assert!(
            !r.join(format!("boot/{}", crate::limine::TRIAL_FAILED))
                .exists()
        );
    }

    #[test]
    fn a_trial_whose_userspace_fails_the_health_check_keeps_its_kernel() {
        // audit SY-20: a program that no longer starts after the update is
        // not the kernel's doing. Booting the previous kernel would not fix
        // it, and blaming the new one would keep it from ever being tried
        // again: it is blessed, and the problem is said.
        let t = setup().expect("test fixture");
        let r = t.path();
        trial_booted(r, "");
        let s = Script::default()
            .out("pacman -Dk", "")
            .out("/usr/bin/pacman --version", "ok")
            .out("/usr/bin/snapper --version", "ok")
            .out("/usr/lib/systemd/systemd --version", "ok")
            .fail(
                "/usr/bin/simurvan --version",
                "error while loading shared libraries: libfoo.so.1",
            )
            .any_out("chattr -i", "");
        let m = machine(r, s);
        let got = crate::limine::boot_check(&m);
        let said = format!("{got:?}");
        assert!(said.starts_with("Ok(Blessed"), "{said}");
        assert!(said.contains("simurvan"), "the problem is not said: {said}");
        assert_eq!(
            crate::limine::EfiVars::of(&m).get("LoaderEntryDefault"),
            None,
            "the previous kernel is still the default"
        );
        assert!(
            !r.join(format!("boot/{}", crate::limine::TRIAL_FAILED))
                .exists(),
            "the new kernel is on record as failed"
        );
    }

    #[test]
    fn a_problem_the_update_already_knew_does_not_fail_the_trial() {
        let t = setup().expect("test fixture");
        let r = t.path();
        trial_booted(r, "modules:6.17.0-arch1-1");
        assert!(std::fs::remove_file(r.join("usr/lib/modules/6.17.0-arch1-1/modules.dep")).is_ok());
        let s = healthy(Script::default(), &[]).any_out("chattr -i", "");
        let m = machine(r, s);
        assert_eq!(
            crate::limine::boot_check(&m).ok(),
            Some(crate::limine::Check::Blessed)
        );
        assert_eq!(
            crate::limine::EfiVars::of(&m).get("LoaderEntryDefault"),
            None
        );
    }

    #[test]
    fn without_the_updates_journal_every_kernel_problem_fails_the_trial() {
        // No baseline to judge against: the strict reading. The previous
        // kernel booted before, so keeping it is the safe side; blessing
        // would prune its kept modules (audit SYS-03, decision for Saman).
        let t = setup().expect("test fixture");
        let r = t.path();
        trial_booted(r, "modules:6.17.0-arch1-1");
        assert!(std::fs::remove_file(r.join(&crate::journal::PATH[1..])).is_ok());
        assert!(std::fs::remove_file(r.join("usr/lib/modules/6.17.0-arch1-1/modules.dep")).is_ok());
        let m = machine(r, healthy(Script::default(), &[]));
        let got = crate::limine::boot_check(&m);
        assert!(
            matches!(got, Ok(crate::limine::Check::Unhealthy { ref problems }) if problems.len() == 1),
            "{got:?}"
        );
        assert_eq!(
            crate::limine::EfiVars::of(&m)
                .get("LoaderEntryDefault")
                .as_deref(),
            Some(crate::limine::Own::PreviousA.menu_id())
        );
    }

    // The fallback boot entry.

    const ENTRY: &str = "title Arch Linux\nlinux /vmlinuz-linux\ninitrd /amd-ucode.img\ninitrd /initramfs-linux.img\noptions root=PARTUUID=abc rootflags=subvol=@ rw\n";
    const ARM: &str = "bootctl set-default simurvan-fallback-*";
    const DISARM: &str = "bootctl set-default ";

    fn with_entry(r: &Path) {
        write(r, "boot/loader/entries/arch.conf", ENTRY);
    }

    #[test]
    fn the_fallback_is_default_only_while_the_update_runs() {
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        with_entry(&r);
        let armed = std::rc::Rc::new(std::cell::Cell::new(false));
        let (r2, armed2) = (r.clone(), armed.clone());
        let s = healthy(
            begin(&[], 70)
                .out(ARM, "")
                .effect(
                    PACMAN,
                    move || armed2.set(r2.join("boot/simurvan-fallback/armed").exists()),
                    Reply::Code(0),
                )
                .out(&post(70), "71\n")
                .out("snapper --no-dbus -c root status 70..71", "c..... /usr\n"),
            &[],
        )
        .out(PRUNE[0], NO_OLDER_UPDATES)
        .out(PRUNE[1], "")
        .out(DISARM, "");
        let m = machine(&r, s);
        assert!(matches!(
            run(&m, &opts()),
            Ok(Outcome::Updated { pre: 70, .. })
        ));
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(armed.get(), "the fallback must be armed while pacman runs");
        assert!(!fallback::is_armed(&m));
        assert_eq!(
            std::fs::read_dir(r.join("boot/simurvan-fallback"))
                .into_iter()
                .flatten()
                .filter_map(Result::ok)
                .filter(|e| e.file_name().to_string_lossy().ends_with("-vmlinuz-linux"))
                .map(|e| read(&e.path()))
                .collect::<Vec<_>>(),
            vec!["k6.17".to_owned()],
            "the fallback boots the kernel from before the update"
        );
    }

    #[test]
    fn an_update_that_changed_nothing_says_when_the_fallback_stays_the_default() {
        // audit SY-13: the "nothing changed" end and the undo dropped the
        // warning that the boot default could not be taken off the
        // fallback; the user was not told the machine boots the old kernel
        // until `simurvan update --recover`.
        let t = setup().expect("test fixture");
        let r = t.path();
        with_entry(r);
        let s = begin(&[], 74)
            .out(ARM, "")
            .code(PACMAN, 0)
            .out(&post(74), "75\n")
            .out("snapper --no-dbus -c root status 74..75", "")
            .fail(DISARM, "Failed to write EFI variable")
            .fail("snapper --no-dbus -c root delete 74 75", "busy");
        let m = machine(r, s);
        let got = run(&m, &opts());
        assert!(matches!(got, Ok(Outcome::Unchanged { .. })), "{got:?}");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        let Ok(Outcome::Unchanged { warnings, .. }) = &got else {
            return;
        };
        assert_eq!(warnings.len(), 2, "{warnings:?}");
        assert!(
            warnings[0].contains("still the default") && warnings[0].contains("--recover"),
            "{warnings:?}"
        );
        assert!(
            warnings[1].contains("snapper -c root delete 74 75"),
            "{warnings:?}"
        );
    }

    #[test]
    fn every_stop_before_pacman_deletes_its_lone_pre_snapshot() {
        // A pre snapshot without its post counts as an update when old
        // ones are pruned, so lone ones pushed real rollback points out
        // (audit RX-SY-8). Each stop after the pre snapshot and before
        // pacman deletes it once the journal is finished.
        for (point, pre) in [
            ("arm", 72),
            ("journal:pre-taken", 73),
            ("journal:pacman", 74),
        ] {
            let t = setup().expect("test fixture");
            let r = t.path();
            with_entry(r);
            let delete = format!("snapper --no-dbus -c root delete {pre}");
            let s = match point {
                "arm" => begin(&[], pre).fail(ARM, "Failed to write EFI variable"),
                "journal:pacman" => begin(&[], pre).out(ARM, "").out(DISARM, ""),
                _ => begin(&[], pre),
            }
            .out(&delete, "");
            let m = machine(r, s);
            if point.starts_with("journal:") {
                crate::failpoint::arm(point);
            }
            let got = run(&m, &opts());
            crate::failpoint::disarm_all();
            assert!(got.is_err(), "{point}: {got:?}");
            assert!(m.exec.done(), "{point}: {:?}", m.exec.seen());
            assert_eq!(m.exec.seen().last(), Some(&delete), "{point}");
            assert_eq!(phase(r), "finished", "{point}");
        }
    }

    #[test]
    fn no_fallback_no_update() {
        let t = setup().expect("test fixture");
        let r = t.path();
        with_entry(r);
        let s = begin(&[], 72).fail(ARM, "Failed to write EFI variable");
        let m = machine(r, s);
        assert!(run(&m, &opts()).is_err());
        assert!(m.exec.done(), "pacman must not run: {:?}", m.exec.seen());
        assert!(!fallback::is_armed(&m));
        assert_eq!(phase(r), "finished");
    }

    #[test]
    fn a_journal_write_failing_before_pacman_ends_the_update() {
        // Nothing has changed before pacman starts: a journal write that
        // fails there ends the update like a failed arm does, with the
        // fallback off and the journal finished, so the next update does
        // not refuse over a run that changed nothing (audit SYS-19).
        for (point, armed_first) in [("journal:pacman", true), ("journal:pre-taken", false)] {
            let t = setup().expect("test fixture");
            let r = t.path();
            with_entry(r);
            let s = if armed_first {
                begin(&[], 73).out(ARM, "").out(DISARM, "")
            } else {
                begin(&[], 73)
            };
            let m = machine(r, s);
            crate::failpoint::arm(point);
            let got = run(&m, &opts());
            crate::failpoint::disarm_all();
            assert!(
                matches!(&got, Err(Error::Io { path, .. }) if path.ends_with(point)),
                "{point}: {got:?}"
            );
            assert!(
                m.exec.done(),
                "{point}: pacman must not run, the fallback must be taken off: {:?}",
                m.exec.seen()
            );
            assert!(!fallback::is_armed(&m), "{point}");
            assert_eq!(phase(r), "finished", "{point}");
        }
    }

    #[test]
    fn a_failed_undo_keeps_booting_the_fallback() {
        let t = setup().expect("test fixture");
        let r = t.path();
        with_entry(r);
        snap_dbs(r, 74, Some(75));
        let s = begin(&[], 74)
            .out(ARM, "")
            .code(PACMAN, 1)
            .out(&post(74), "75\n")
            .out("snapper --no-dbus -c root status 74..75", "c..... /usr\n")
            .fail("snapper --no-dbus -c root undochange 74..75", "boom");
        let m = machine(r, s);
        assert!(run(&m, &opts()).is_err());
        assert!(fallback::is_armed(&m));
        assert_eq!(phase(r), "undoing");
    }

    #[test]
    fn recovery_takes_the_fallback_off() {
        // Booted the fallback after a power cut: undo, then the normal entry
        // is the default again.
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        with_entry(&r);
        write(&r, "boot/simurvan-fallback/armed", "");
        journal_at(&r, "version=1\nphase=pacman\npre=76\n");
        let cp = snap_dbs(&r, 76, Some(77));
        let s = Script::default()
            .out(&post_as(76, "simurvan update (interrupted)"), "77\n")
            .out("snapper --no-dbus -c root undochange 76..77", "")
            .out(&cp, "");
        let s = healthy(s, &[]).out(DISARM, "");
        let m = machine(&r, s);
        assert!(matches!(
            recover(&m).map(|r| r.action),
            Ok(Recovered::Undone { pre: 76 })
        ));
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(!fallback::is_armed(&m));
        // A fallback left armed after a finished update is taken off too.
        write(&r, "boot/simurvan-fallback/armed", "");
        let m = machine(&r, Script::default().out(DISARM, ""));
        assert_eq!(recover(&m).ok().map(|r| r.action), Some(Recovered::Nothing));
        assert!(!fallback::is_armed(&m));
    }

    /// The texts that name pacman-fetch, the systemd-boot fallback entry
    /// and the Limine slots say what the code does (audit SY-21). ADRs are
    /// never rewritten: their Status line carries the correction.
    #[test]
    fn the_docs_name_what_the_code_uses() {
        let status = |adr: &str| {
            adr.lines()
                .find(|l| l.starts_with("- Status:"))
                .unwrap_or_default()
                .to_owned()
        };
        let adr19 = status(include_str!(
            "../../../docs/adr/0019-signature-missing-on-a-package-cache.md"
        ));
        assert!(adr19.contains(&format!("`{PACMAN_FETCH}`")), "{adr19}");
        let adr10 = status(include_str!(
            "../../../docs/adr/0010-fallback-boot-entry.md"
        ));
        let entry = format!("`{}-<hash>.conf`", fallback::ENTRY_PREFIX);
        assert!(adr10.contains(&entry), "{adr10}");
        let guide = include_str!("../../../docs/ROLLBACK.md");
        assert!(
            !guide.contains("Until phase 1A is done"),
            "ROLLBACK.md says Limine's slots are only planned"
        );
        for slot in [
            crate::limine::SLOT_A,
            crate::limine::SLOT_B,
            crate::limine::ARMED,
        ] {
            assert!(guide.contains(&format!("`/{slot}`")), "ROLLBACK.md: {slot}");
        }
        assert!(guide.contains(&entry), "ROLLBACK.md: {entry}");
    }

    #[test]
    fn a_missing_pacman_fetch_is_said_with_its_way_back() {
        // audit SY-21: without it ADR 0019 is off; the update says so
        // instead of skipping the download in silence.
        let w = missing_fetch_warning();
        assert!(w.contains(PACMAN_FETCH) && w.contains("ADR 0019"), "{w}");
        assert!(w.contains("sudo pacman -S simurvan"), "{w}");
    }

    /// `NetworkManager`'s answer to whether the internet is reached.
    const NM: &str = "busctl get-property org.freedesktop.NetworkManager /org/freedesktop/NetworkManager org.freedesktop.NetworkManager Connectivity";

    /// Make `rel` under `r` look written `secs` seconds ago.
    fn aged(r: &Path, rel: &str, secs: u64) {
        let f = std::fs::File::options()
            .write(true)
            .open(r.join(rel))
            .expect("the file");
        let then = std::time::SystemTime::now() - std::time::Duration::from_secs(secs);
        f.set_modified(then).expect("its time");
    }

    #[test]
    fn a_connection_lost_while_syncing_stops_at_once_with_nothing_changed() {
        // ADR 0368: no waiting through the retries for a network that is
        // gone; one plain line the panel shows as it is.
        let tmp = setup().expect("test fixture");
        let root = tmp.path();
        let script = Script::default()
            .out(DF, "Avail\n53687091200\n")
            .code(SYNC, 1)
            .out(NM, "u 1\n");
        let m = machine(root, script);
        let e = run(&m, &opts());
        assert!(
            matches!(&e, Err(Error::Offline(why)) if why.starts_with("Connection lost") && why.contains("nothing was changed")),
            "{e:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(!root.join("var/lib/simurvan/update/journal").exists());
    }

    #[test]
    fn a_connection_lost_while_downloading_says_so_and_changes_nothing() {
        let tmp = setup().expect("test fixture");
        let root = tmp.path();
        write(root, "usr/share/simurvan/bin/pacman-fetch", "#!/bin/sh\n");
        let script = Script::default()
            .out(DF, "Avail\n53687091200\n")
            .out(SYNC, "")
            .fail(QSNAP, "error: package 'simurvan-snapshot' was not found")
            .code(FETCH, 1)
            .out(NM, "u 3\n");
        let m = machine(root, script);
        let e = run(&m, &opts());
        assert!(
            matches!(&e, Err(Error::Offline(why)) if why.starts_with("Connection lost") && why.contains("nothing was changed")),
            "{e:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(
            !m.exec.seen().iter().any(|c| c.contains("snapper")),
            "{:?}",
            m.exec.seen()
        );
        assert!(!root.join("var/lib/simurvan/update/journal").exists());
    }

    #[test]
    fn no_network_manager_answer_keeps_the_repository_message() {
        // Nothing proves the network is gone: the failure is said as before.
        assert!(!offline(&machine(
            Path::new("/"),
            Script::default().fail(NM, "no bus")
        )));
        assert!(offline(&machine(
            Path::new("/"),
            Script::default().out(NM, "u 1\n")
        )));
        assert!(offline(&machine(
            Path::new("/"),
            Script::default().out(NM, "u 2\n")
        )));
        assert!(!offline(&machine(
            Path::new("/"),
            Script::default().out(NM, "u 4\n")
        )));
        assert!(!offline(&machine(
            Path::new("/"),
            Script::default().out(NM, "u 0\n")
        )));
    }

    #[test]
    fn an_update_killed_before_pacman_is_closed_by_the_next_one() {
        // kill -9 at the pre snapshot: the lock went with the process. The
        // next update closes the record and goes on; it never says an
        // update is running or waits for a restart.
        let t = setup().expect("test fixture");
        let r = t.path();
        journal_at(r, "version=1\nstarted=1795000000\nphase=started\n");
        let script = Script::default()
            .out(DF, "Avail\n53687091200\n")
            .code(SYNC, 1)
            .out(NM, "u 1\n");
        let m = machine(r, script);
        let e = run(&m, &opts());
        assert!(matches!(&e, Err(Error::Offline(_))), "{e:?}");
        assert_eq!(phase(r), "finished");
        assert!(m.exec.done(), "{:?}", m.exec.seen());
    }

    #[test]
    fn an_update_killed_after_its_check_is_kept_by_the_next_one() {
        let t = setup().expect("test fixture");
        let r = t.path();
        journal_at(
            r,
            "version=1\nstarted=1795000000\nphase=verified\npre=7\npost=8\n",
        );
        let script = Script::default()
            .out(DF, "Avail\n53687091200\n")
            .code(SYNC, 1)
            .out(NM, "u 1\n");
        let m = machine(r, script);
        let e = run(&m, &opts());
        assert!(matches!(&e, Err(Error::Offline(_))), "{e:?}");
        assert_eq!(phase(r), "finished");
    }

    #[test]
    fn a_dead_update_beside_a_live_pacman_is_said_as_pacman() {
        // A pacman someone else runs holds its lock: the record waits for
        // it, and the message names pacman, not an update.
        let t = setup().expect("test fixture");
        let r = t.path();
        journal_at(r, "version=1\nstarted=1795000000\nphase=pacman\npre=9\n");
        holds_lock(r, 4242);
        let m = machine(r, Script::default());
        let e = run(&m, &opts());
        assert!(
            matches!(&e, Err(Error::Busy(why)) if why.contains("pacman is running")),
            "{e:?}"
        );
        assert!(!matches!(&e, Err(Error::Busy(why)) if why.contains("another `simurvan update`")));
        assert_eq!(phase(r), "pacman");
    }

    #[test]
    fn a_pacman_lock_no_process_holds_is_said_as_left_behind_never_removed() {
        // A pacman killed with -9 leaves db.lck; no process has it open.
        // It is never "running", and never removed by us (Greptile and
        // CodeRabbit on #426: a removal by name can take a live pacman's
        // lock made again meanwhile); the message says how to clear it.
        let t = setup().expect("test fixture");
        let r = t.path();
        write(r, "var/lib/pacman/db.lck", "");
        aged(r, "var/lib/pacman/db.lck", 120);
        let m = machine(r, Script::default());
        let e = run(&m, &opts());
        assert!(
            matches!(&e, Err(Error::Busy(why)) if why.contains("no pacman is running") && why.contains("sudo rm /var/lib/pacman/db.lck") && !why.starts_with("pacman is running")),
            "{e:?}"
        );
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        assert!(r.join("var/lib/pacman/db.lck").exists());
    }

    #[test]
    fn a_pacman_lock_just_made_or_held_is_never_cleared() {
        let t = setup().expect("test fixture");
        let r = t.path();
        // A pacman that is starting this moment: young, kept.
        write(r, "var/lib/pacman/db.lck", "");
        let m = machine(r, Script::default());
        assert!(matches!(run(&m, &opts()), Err(Error::Busy(_))));
        assert!(r.join("var/lib/pacman/db.lck").exists());
        // An old one a live pacman holds: kept, and said as pacman's.
        aged(r, "var/lib/pacman/db.lck", 120);
        holds_lock(r, 4243);
        let m = machine(r, Script::default());
        let e = run(&m, &opts());
        assert!(
            matches!(&e, Err(Error::Busy(why)) if why.contains("pacman is running")),
            "{e:?}"
        );
        assert!(r.join("var/lib/pacman/db.lck").exists());
    }

    /// `/proc/PID/stat` for a process started at `start` clock ticks, its
    /// name with a space and a parenthesis as a kernel thread's can have.
    fn stat_of(r: &Path, pid: u32, start: u64) {
        stat_in(r, pid, 'S', start);
    }
    /// As [`stat_of`], in the process state `state` (field 3).
    fn stat_in(r: &Path, pid: u32, state: char, start: u64) {
        let rest = (4..=21)
            .map(|i| i.to_string())
            .collect::<Vec<_>>()
            .join(" ");
        write(
            r,
            &format!("proc/{pid}/stat"),
            &format!("{pid} (simurvan (x)) {state} {rest} {start} 0 0\n"),
        );
    }

    #[test]
    fn the_running_update_is_its_live_lock_owner_only() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let me = std::process::id();
        stat_of(r, me, 777);
        write(
            r,
            "proc/self/stat",
            &std::fs::read_to_string(r.join(format!("proc/{me}/stat"))).expect("stat"),
        );
        let m = machine(r, Script::default());
        assert_eq!(
            status(&m),
            Status {
                running: false,
                pid: None
            }
        );
        let held = lock(&m).expect("the lock");
        assert_eq!(
            status(&m),
            Status {
                running: true,
                pid: Some(me)
            }
        );
        // A second taker names who holds it.
        let e = lock(&m).expect_err("held");
        assert!(
            matches!(&e, Error::Busy(why) if why.contains("another `simurvan update` is running") && why.contains(&format!("process {me}"))),
            "{e:?}"
        );
        drop(held);
        assert_eq!(
            status(&m),
            Status {
                running: false,
                pid: None
            }
        );
        assert!(!r.join("run/simurvan/update-owner").exists());
    }

    #[test]
    fn a_killed_or_reused_owner_is_never_running() {
        let t = setup().expect("test fixture");
        let r = t.path();
        let m = machine(r, Script::default());
        // kill -9: the record stays, the process is gone.
        write(r, "run/simurvan/update-owner", "pid=31337\nstart=99\n");
        assert_eq!(
            status(&m),
            Status {
                running: false,
                pid: None
            }
        );
        // The pid came back as another program, started later.
        stat_of(r, 31337, 12345);
        assert_eq!(
            status(&m),
            Status {
                running: false,
                pid: None
            }
        );
        // A record no one can read is not an update either.
        write(r, "run/simurvan/update-owner", "rubbish");
        assert_eq!(
            status(&m),
            Status {
                running: false,
                pid: None
            }
        );
        // The same process, still there.
        stat_of(r, 31337, 99);
        write(r, "run/simurvan/update-owner", "pid=31337\nstart=99\n");
        assert_eq!(
            status(&m),
            Status {
                running: true,
                pid: Some(31337)
            }
        );
        let line: serde_json::Value =
            serde_json::from_str(&status_json(&status(&m))).expect("json");
        assert_eq!(line, serde_json::json!({ "running": true, "pid": 31337 }));
    }

    #[test]
    fn a_killed_owner_its_parent_has_not_reaped_is_not_running() {
        // Greptile on #426: after SIGKILL the process stays a zombie, its
        // stat and start time unchanged, until pkexec collects it.
        let t = setup().expect("test fixture");
        let r = t.path();
        let m = machine(r, Script::default());
        write(r, "run/simurvan/update-owner", "pid=31337\nstart=99\n");
        for dead in ['Z', 'X', 'x'] {
            stat_in(r, 31337, dead, 99);
            assert_eq!(
                status(&m),
                Status {
                    running: false,
                    pid: None
                },
                "{dead}"
            );
        }
        for alive in ['R', 'S', 'D', 'T'] {
            stat_in(r, 31337, alive, 99);
            assert_eq!(
                status(&m),
                Status {
                    running: true,
                    pid: Some(31337)
                },
                "{alive}"
            );
        }
    }

    /// Run by [`the_owner_record_is_readable_by_everyone_under_umask_077`]
    /// under that umask, never on its own.
    #[test]
    #[ignore = "run under umask 077 by the test below"]
    fn owner_under_umask_077_inner() {
        use std::os::unix::fs::PermissionsExt as _;
        let t = setup().expect("test fixture");
        let r = t.path();
        let me = std::process::id();
        stat_of(r, me, 777);
        write(
            r,
            "proc/self/stat",
            &std::fs::read_to_string(r.join(format!("proc/{me}/stat"))).expect("stat"),
        );
        let m = machine(r, Script::default());
        let held = lock(&m).expect("the lock");
        let mode = |p: &str| std::fs::metadata(r.join(p)).expect(p).permissions().mode() & 0o777;
        // Anyone reads the record, and reaches it through its folder; the
        // lock's own folder stays root's alone.
        assert_eq!(mode("run/simurvan/update-owner"), 0o644);
        assert_eq!(mode("run/simurvan") & 0o005, 0o005);
        assert_eq!(mode("run/simurvan/lock"), 0o700);
        drop(held);
    }

    #[test]
    fn the_owner_record_is_readable_by_everyone_under_umask_077() {
        // Greptile on #426: an update started under umask 077 left a
        // record only root could read, so `--status` said not running.
        let exe = std::env::current_exe().expect("this test");
        let out = std::process::Command::new("sh")
            .args([
                "-c",
                "umask 077 && exec \"$0\" --ignored --exact update::tests::owner_under_umask_077_inner --test-threads 1",
            ])
            .arg(&exe)
            .output()
            .expect("the inner test");
        assert!(
            out.status.success(),
            "{}{}",
            String::from_utf8_lossy(&out.stdout),
            String::from_utf8_lossy(&out.stderr)
        );
        assert!(String::from_utf8_lossy(&out.stdout).contains("1 passed"));
    }

    /// An update cut off during pacman, its kernel in /boot and pacman's
    /// lock left; the calls of its undo, as recovery makes them.
    fn cut_off_in_pacman(r: &Path) -> Script {
        upgrade_kernel(r.to_owned())();
        journal_at(r, "version=1\nphase=pacman\npre=60\ndesktop=\n");
        write(r, "var/lib/pacman/db.lck", "");
        aged(r, "var/lib/pacman/db.lck", 120);
        let cp = snap_dbs(r, 60, Some(61));
        let s = Script::default()
            .out(&post_as(60, "simurvan update (interrupted)"), "61\n")
            .effect(
                "snapper --no-dbus -c root undochange 60..61",
                undo_kernel(r.to_owned()),
                Reply::Out(String::new()),
            )
            .out(&cp, "");
        healthy(s, &[])
    }

    #[test]
    fn an_undo_that_needs_a_restart_is_asked_for_until_the_restart() {
        // Greptile on #426: the undo finishes the journal, so a second
        // press found nothing to settle and updated on a kernel whose
        // modules are gone.
        let t = setup().expect("test fixture");
        let r = t.path();
        let undo = cut_off_in_pacman(r);
        // The running kernel's modules went with the undo.
        write(r, "proc/sys/kernel/osrelease", "6.18.0-arch1-1\n");
        let m = machine(r, undo);
        let e = run(&m, &opts());
        assert!(
            matches!(&e, Err(Error::Busy(why)) if why.contains("Restart the computer")),
            "{e:?}"
        );
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert_eq!(phase(r), "finished");
        // Pressed again before the restart: asked again, nothing run.
        let m = machine(r, Script::default());
        let e = run(&m, &opts());
        assert!(
            matches!(&e, Err(Error::Busy(why)) if why.contains("Restart the computer")),
            "{e:?}"
        );
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        // After the restart (/run is empty again) the update goes on.
        assert!(std::fs::remove_dir_all(r.join("run/simurvan")).is_ok());
        let m = machine(
            r,
            Script::default()
                .out(DF, "Avail\n53687091200\n")
                .code(SYNC, 1)
                .out(NM, "u 1\n"),
        );
        assert!(matches!(run(&m, &opts()), Err(Error::Offline(_))));
    }

    #[test]
    fn a_settled_update_takes_its_fallback_off_even_when_the_update_stops() {
        // Greptile on #426: as `recover`, the settle takes the fallback
        // boot entry off itself; the update's own later disarm never runs
        // when its sync fails.
        let t = setup().expect("test fixture");
        let r = t.path().to_owned();
        with_entry(&r);
        write(&r, "boot/simurvan-fallback/armed", "");
        journal_at(
            &r,
            "version=1\nstarted=1795000000\nphase=verified\npre=7\npost=8\n",
        );
        let m = machine(
            &r,
            Script::default()
                .out(DISARM, "")
                .out(DF, "Avail\n53687091200\n")
                .code(SYNC, 1)
                .out(NM, "u 1\n"),
        );
        assert!(matches!(run(&m, &opts()), Err(Error::Offline(_))));
        assert!(m.exec.done(), "{:?}", m.exec.seen());
        assert!(!fallback::is_armed(&m));
    }
}
