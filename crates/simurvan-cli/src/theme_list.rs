//! The themes as the Themes room reads them (ADR 0251, 0398, 0418):
//! `simurvan theme list --json`, once, or with `--watch` again each time a
//! theme folder of one's own or an installed one comes, goes, is renamed
//! or changes.
//!
//! A theme of one's own is any folder in `~/.config/simurvan/themes/`
//! that holds a theme file which reads (ADR 0398): nothing to install, no
//! command to run. `--watch` follows that folder with inotify and writes
//! the whole list again, as one line of JSON, whenever it changed; a
//! folder still being copied shows once its theme file reads. Each theme
//! is read again only when one of its files or folders changed (its size,
//! its times of change, its permissions), so a copy of many pictures costs
//! one read of the theme. A theme folder kept elsewhere and linked into the
//! themes folder is followed as one kept there is; so is system.toml, whose
//! `theme.strict` decides which themes are offered.
//!
//! The themes a package installs beside the built-in ones
//! (`/usr/share/simurvan/themes/`, simurvan-themes; ADR 0418) are followed
//! the same way, so a theme installed or updated is in the room at once.

use crate::{EXIT_FAILED, theme_spec};
use std::collections::BTreeMap;
use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

use simurvan_theme::Roots;

/// How deep a theme folder is looked into, for its files and its watches:
/// as deep as a theme may name a film ([`simurvan_theme::manifest::FOLDER_DEPTH`]).
const DEPTH: usize = simurvan_theme::manifest::FOLDER_DEPTH;

/// What a theme folder holds now: each file's and folder's path, size,
/// time of change of its data (mtime) and of itself (ctime: a chmod, a
/// chown, a rename), and permissions, sorted, read through links as the
/// theme is read. Two equal stamps are the same theme.
pub(crate) type Stamp = Vec<(PathBuf, u64, i128, i128, u32)>;

/// A name a folder or file is skipped for: hidden (a copy being staged,
/// `.install-…`) or not text.
fn hidden(name: &std::ffi::OsStr) -> bool {
    name.to_str().is_none_or(|n| n.starts_with('.'))
}

/// The stamp of what is at `path`, a theme folder or a single theme file
/// from before; empty when nothing is there.
///
/// Links are followed, as reading the theme follows them (a theme folder
/// linked into the themes folder is read through its link), to [`DEPTH`],
/// so a link that loops ends there; a link that leads nowhere is stamped
/// as the link. The folders are stamped too, so a folder made readable
/// again is a change (Greptile on #484).
pub(crate) fn stamp(path: &Path) -> Stamp {
    fn walk(dir: &Path, depth: usize, out: &mut Stamp) {
        let Ok(rd) = std::fs::read_dir(dir) else {
            return;
        };
        for e in rd.filter_map(Result::ok) {
            if hidden(&e.file_name()) {
                continue;
            }
            let p = e.path();
            let Some(m) = meta(&p) else { continue };
            out.push(entry(&p, &m));
            if m.is_dir() && depth > 1 {
                walk(&p, depth - 1, out);
            }
        }
    }
    let mut out = Vec::new();
    if let Some(m) = meta(path) {
        out.push(entry(path, &m));
        if m.is_dir() {
            walk(path, DEPTH, &mut out);
        }
    }
    out.sort();
    out
}

/// What is at `p`, through a link; the link itself when it leads nowhere.
fn meta(p: &Path) -> Option<std::fs::Metadata> {
    std::fs::metadata(p)
        .or_else(|_| std::fs::symlink_metadata(p))
        .ok()
}

fn entry(p: &Path, m: &std::fs::Metadata) -> (PathBuf, u64, i128, i128, u32) {
    use std::os::unix::fs::MetadataExt as _;
    let ns = |s: i64, n: i64| i128::from(s) * 1_000_000_000 + i128::from(n);
    (
        p.to_path_buf(),
        if m.is_dir() { 0 } else { m.len() },
        ns(m.mtime(), m.mtime_nsec()),
        ns(m.ctime(), m.ctime_nsec()),
        m.mode(),
    )
}

/// A stamp as 16 hex digits (FNV-1a, 64 bits: the same in every run, so
/// the room can compare lists written by two watchers), with `strict`,
/// which decides what a theme that does not read is worn as.
pub(crate) fn stamp_hash(stamp: &Stamp, strict: bool) -> String {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    let mut eat = |bytes: &[u8]| {
        for b in bytes {
            h ^= u64::from(*b);
            h = h.wrapping_mul(0x0100_0000_01b3);
        }
    };
    eat(&[u8::from(strict)]);
    for (p, len, mtime, ctime, mode) in stamp {
        eat(p.as_os_str().as_encoded_bytes());
        eat(&[0]);
        eat(&len.to_le_bytes());
        eat(&mtime.to_le_bytes());
        eat(&ctime.to_le_bytes());
        eat(&mode.to_le_bytes());
    }
    format!("{h:016x}")
}

/// Each theme's card, kept with the stamp it was made from.
#[derive(Debug, Default)]
pub(crate) struct Cards {
    /// name → (its own folder's stamp, `theme.strict`, the card or none).
    kept: BTreeMap<String, (Stamp, bool, Option<serde_json::Value>)>,
}

impl Cards {
    /// The card for `name`, made again only when its folder changed: one's
    /// own, and the installed one of its name (ADR 0418).
    fn card(
        &mut self,
        roots: &Roots,
        name: &str,
        strict: bool,
        say: bool,
    ) -> Result<Option<serde_json::Value>, String> {
        let own = roots.own.as_deref();
        let installed = simurvan_theme::is_installed_in(&roots.share, name);
        let mut now = own.map_or_else(Vec::new, |d| own_stamp(d, name));
        if installed {
            now.extend(stamp(&roots.share.join(name)));
        }
        if let Some((s, st, card)) = self.kept.get(name)
            && *s == now
            && *st == strict
        {
            return Ok(card.clone());
        }
        let mut card = if roots.ships(name) {
            shipped_slot(roots, name, strict, say)?
        } else {
            own_card(own, name, strict, say)
        };
        // What the card was made from (Greptile on #484): its stamp, so a
        // change to a theme that its card does not show (its motion, its
        // shader's speed, a picture) is still a new list, and the Themes
        // room renders that theme again, and only that theme.
        if let Some(c) = card.as_mut() {
            c["stamp"] = serde_json::json!(stamp_hash(&now, strict));
        }
        self.kept
            .insert(name.to_owned(), (now, strict, card.clone()));
        Ok(card)
    }

    /// Every card, in the room's order, of every theme `roots` names
    /// ([`Roots::names`], the one list the CLI reads too): the built-in
    /// themes, then the installed ones (one's own of a shipped theme's
    /// name worn over it, ADR 0354, 0418), then one's own, then the
    /// community themes one installed (ADR 0420).
    ///
    /// # Errors
    /// A built-in theme does not read (a broken build).
    pub(crate) fn list(
        &mut self,
        roots: &Roots,
        say: bool,
    ) -> Result<Vec<serde_json::Value>, String> {
        let strict = theme_spec::strict();
        let names = roots.names();
        let mut out = Vec::new();
        for name in &names {
            if let Some(card) = self.card(roots, name, strict, say)? {
                out.push(card);
            }
        }
        // Community themes last, under their own section, after every
        // theme of Simurvan's and one's own (ADR 0420): a stable sort, so
        // each group keeps its order and Simurvan's own stay first.
        out.sort_by_key(|c| !c["community"].is_null());
        // Forget the themes that are gone.
        let keep: std::collections::BTreeSet<&String> = names.iter().collect();
        self.kept.retain(|n, _| keep.contains(n));
        Ok(out)
    }
}

/// The stamp of one's own theme `name` in `dir`: its folder, else its
/// single file from before.
fn own_stamp(dir: &Path, name: &str) -> Stamp {
    match simurvan_theme::own_source(dir, name) {
        Some(simurvan_theme::OwnSource::Folder(f) | simurvan_theme::OwnSource::File(f)) => {
            stamp(&f)
        }
        None => Vec::new(),
    }
}

/// A shipped theme's card, built-in or installed (ADR 0418), or one's own
/// of its name worn over it. An installed theme that does not read is
/// said and left out, so it never costs the room the others; a built-in
/// one that does not read is a broken build.
fn shipped_slot(
    roots: &Roots,
    name: &str,
    strict: bool,
    say: bool,
) -> Result<Option<serde_json::Value>, String> {
    let builtin = simurvan_theme::is_builtin(name);
    let r = match roots.resolve(name, strict) {
        Some(Ok(r)) => r,
        Some(Err(e)) if builtin => return Err(format!("theme {name} is broken: {e}")),
        Some(Err(e)) => {
            if say {
                eprintln!("warning: theme {name} is not offered: {e}");
            }
            return Ok(None);
        }
        None => return Ok(None),
    };
    if say && let Some(why) = &r.own_error {
        let shipped = if builtin { "built-in" } else { "installed" };
        eprintln!("warning: your {name} is not used, the {shipped} one is:\n{why}");
    }
    let mut card = crate::theme_card(&r.theme);
    // One's own only when it is worn over the shipped one: an installed
    // theme has a folder too, but it is not the person's.
    card["own"] = serde_json::json!(r.over_builtin);
    card["over_builtin"] = serde_json::json!(r.over_builtin);
    card["fallback"] = serde_json::json!(r.own_error);
    card["notice"] = serde_json::json!(r.notice);
    Ok(Some(card))
}

/// One's own theme's card (ADR 0252): one that does not read is said and
/// left out, so the room never offers a theme that cannot be kept; one
/// that fails its checks is offered with its notice (ADR 0381), unless
/// system.toml's `theme.strict` is on.
fn own_card(own: Option<&Path>, name: &str, strict: bool, say: bool) -> Option<serde_json::Value> {
    match own.and_then(|d| simurvan_theme::own_in(d, name)) {
        Some(Ok(t)) => {
            let issues = t.check();
            if issues.is_empty() || !strict {
                let notice = (!issues.is_empty()).then(|| {
                    simurvan_theme::readability::notice(&t)
                        .unwrap_or_else(|| issues[0].message.clone())
                });
                let mut card = crate::theme_card(&t);
                card["over_builtin"] = serde_json::json!(false);
                card["fallback"] = serde_json::Value::Null;
                card["notice"] = serde_json::json!(notice);
                Some(card)
            } else {
                if say {
                    for i in issues {
                        eprintln!("warning: {}", i.message);
                    }
                }
                None
            }
        }
        Some(Err(e)) => {
            if say {
                eprintln!("warning: {e}");
            }
            None
        }
        None => None,
    }
}

/// `simurvan theme list --json`.
pub(crate) fn once() -> ExitCode {
    match Cards::default().list(&Roots::here(), true) {
        Ok(cards) => match serde_json::to_string(&cards) {
            Ok(text) => {
                crate::emit(&format!("{text}\n")).map_or_else(|c| c, |()| ExitCode::SUCCESS)
            }
            Err(e) => fail(e),
        },
        Err(e) => fail(e),
    }
}

fn fail(why: impl std::fmt::Display) -> ExitCode {
    eprintln!("error: {why}");
    ExitCode::from(EXIT_FAILED)
}

/// Watch `path` with `flags`; its watch. A folder that went, is no
/// folder, cannot be opened or loops through a link is not watched (it is
/// tried again after the next change). Anything else, the user's limit of
/// watches reached above all, is an error (Greptile on #484): the watcher
/// ends, never sleeping on a folder it does not watch, and the shell starts
/// it again later.
fn add(
    fd: &rustix::fd::OwnedFd,
    path: &Path,
    flags: rustix::fs::inotify::WatchFlags,
) -> Result<Option<i32>, rustix::io::Errno> {
    use rustix::io::Errno;
    match rustix::fs::inotify::add_watch(fd, path, flags) {
        Ok(wd) => Ok(Some(wd)),
        Err(Errno::NOENT | Errno::NOTDIR | Errno::ACCESS | Errno::LOOP | Errno::NAMETOOLONG) => {
            Ok(None)
        }
        Err(e) => Err(e),
    }
}

/// Watch `dir` and every folder in it to [`DEPTH`], hidden ones left out;
/// a folder watched already keeps its watch. Links are followed as the
/// themes are read through them ([`stamp`]): the themes folder kept with
/// one's other settings, a theme folder kept elsewhere and linked in
/// (Greptile on #484); the depth ends a link that loops.
fn watch_tree(fd: &rustix::fd::OwnedFd, dir: &Path, depth: usize) -> Result<(), rustix::io::Errno> {
    use rustix::fs::inotify::WatchFlags;
    let flags = WatchFlags::CREATE
        | WatchFlags::DELETE
        | WatchFlags::MOVED_FROM
        | WatchFlags::MOVED_TO
        | WatchFlags::CLOSE_WRITE
        | WatchFlags::ATTRIB
        | WatchFlags::DELETE_SELF
        | WatchFlags::MOVE_SELF
        | WatchFlags::ONLYDIR;
    if add(fd, dir, flags)?.is_none() || depth <= 1 {
        return Ok(());
    }
    let Ok(rd) = std::fs::read_dir(dir) else {
        return Ok(());
    };
    for e in rd.filter_map(Result::ok) {
        let p = e.path();
        if !hidden(&e.file_name()) && p.is_dir() {
            watch_tree(fd, &p, depth - 1)?;
        }
    }
    Ok(())
}

/// A folder watched for one name in it only ([`watch_above`]): its
/// watch, and the name whose comings, goings and writes count there.
type Above = (i32, Vec<u8>);

/// Watch the nearest folder above `path` that is there, for the next part
/// of the way down to `path` coming, going and being written: a themes
/// folder removed and made again, moved away and back, or not made yet
/// (ADR 0418), so it is followed whatever happens to it; and system.toml
/// (Greptile on #484: its `theme.strict` decides which themes the room
/// offers). Once that part is made, the next round watches the part after
/// it, down to `path`. The folder itself removed or moved away counts too
/// (Greptile on #512): the next round watches the one put in its place,
/// never the one moved away. Its watch and the name that counts there, or none
/// when no folder above it can be watched. One folder watched for two
/// names is one watch, so its flags are added to.
fn watch_above(fd: &rustix::fd::OwnedFd, path: &Path) -> Result<Option<Above>, rustix::io::Errno> {
    use rustix::fs::inotify::WatchFlags;
    let flags = WatchFlags::CREATE
        | WatchFlags::DELETE
        | WatchFlags::MOVED_FROM
        | WatchFlags::MOVED_TO
        | WatchFlags::CLOSE_WRITE
        | WatchFlags::ATTRIB
        | WatchFlags::DELETE_SELF
        | WatchFlags::MOVE_SELF
        | WatchFlags::ONLYDIR
        | WatchFlags::MASK_ADD;
    let mut below = path;
    while let Some(up) = below.parent() {
        if up.is_dir() {
            let name = below.file_name().map(|n| n.as_encoded_bytes().to_vec());
            return Ok(add(fd, up, flags)?.zip(name));
        }
        below = up;
    }
    Ok(None)
}

/// The watches for one round of [`watch`], on an inotify of their own:
/// above every themes root and system.toml ([`watch_above`]; returned
/// with the name that counts in each) and every themes root to [`DEPTH`]
/// ([`watch_tree`]): one's own folder and the installed themes' folder
/// ([`Roots`], ADR 0418). Made anew each round, so a folder no longer
/// among the themes (a linked theme whose link was removed, a folder
/// moved away) is no longer watched once the round before is dropped, and
/// watches never pile up (Greptile on #484).
fn rewatch(
    roots: &Roots,
    config: Option<&Path>,
) -> Result<(rustix::fd::OwnedFd, Vec<Above>), rustix::io::Errno> {
    use rustix::fs::inotify::{self, CreateFlags};
    let fd = inotify::init(CreateFlags::CLOEXEC)?;
    let themes: Vec<&Path> = roots
        .own
        .as_deref()
        .into_iter()
        .chain([roots.share.as_path()])
        .collect();
    let mut above = Vec::new();
    for p in themes.iter().copied().chain(config) {
        above.extend(watch_above(&fd, p)?);
    }
    for t in themes {
        watch_tree(&fd, t, DEPTH + 1)?;
    }
    Ok((fd, above))
}

/// Sleeps until the themes have something to read (`true`) or the shell
/// that started the watcher is gone (`false`). A line is written only on
/// a change, so with nothing changing a write never says the reader left;
/// the shell's own end does: a pidfd that reads once it exits. Without a
/// pidfd (a kernel before 5.3) the parent is looked at once a minute.
fn wake(
    themes: &rustix::fd::OwnedFd,
    shell: Option<&rustix::fd::OwnedFd>,
    parent: u32,
) -> Result<bool, rustix::io::Errno> {
    use rustix::event::{PollFd, PollFlags, poll};
    loop {
        if std::os::unix::process::parent_id() != parent {
            return Ok(false);
        }
        let mut fds = vec![PollFd::new(themes, PollFlags::IN)];
        if let Some(s) = shell {
            fds.push(PollFd::new(s, PollFlags::IN));
        }
        match poll(&mut fds, if shell.is_some() { -1 } else { 60_000 }) {
            Ok(_) | Err(rustix::io::Errno::INTR) => {}
            Err(e) => return Err(e),
        }
        if fds.get(1).is_some_and(|f| !f.revents().is_empty()) {
            return Ok(false);
        }
        if fds.first().is_some_and(|f| !f.revents().is_empty()) {
            return Ok(true);
        }
    }
}

/// `simurvan theme list --json --watch` (ADR 0398): the list, then the
/// list again each time it changes, one line of JSON each, until the
/// reader goes away or the shell that started it ends. Started by the
/// shell with the session; it sleeps in the kernel between changes.
pub(crate) fn watch() -> ExitCode {
    use rustix::fs::inotify;
    // The shell that started us. When it ends (exits, restarts, is
    // killed) the watcher ends with it, written to or not: before, one
    // left over slept on its folders for good (CI's shell_live_test.sh
    // waited on it until its time ran out).
    let parent = std::os::unix::process::parent_id();
    let shell = i32::try_from(parent)
        .ok()
        .and_then(rustix::process::Pid::from_raw)
        .and_then(|p| rustix::process::pidfd_open(p, rustix::process::PidfdFlags::empty()).ok());
    if std::os::unix::process::parent_id() != parent {
        return ExitCode::SUCCESS;
    }
    let roots = Roots::here();
    let Some(dir) = roots.own.clone() else {
        return fail("no HOME or XDG_CONFIG_HOME to keep your themes in");
    };
    // The folder is made, empty, so a theme dropped in later is seen.
    if let Err(e) = std::fs::create_dir_all(&dir) {
        return fail(format!("{}: {e}", dir.display()));
    }
    let config = simurvan_config::default_path();
    let mut cards = Cards::default();
    let mut last = String::new();
    let mut buf = vec![std::mem::MaybeUninit::<u8>::uninit(); 64 * 1024];
    loop {
        // Watched before the list is read, so nothing that changes while
        // it is read is missed: new folders (a theme copied in, its
        // wallpapers/) and the themes folder made again after it went.
        let (fd, above) = match rewatch(&roots, config.as_deref()) {
            Ok(w) => w,
            // Ended, so the shell starts it again later (ADR 0398).
            Err(e) => {
                return fail(format!(
                    "cannot watch {}: {e} (the limit of folders one may watch, \
                     fs.inotify.max_user_watches, may be reached)",
                    dir.display()
                ));
            }
        };
        let text = match cards
            .list(&roots, false)
            .and_then(|c| serde_json::to_string(&c).map_err(|e| e.to_string()))
        {
            Ok(t) => t,
            Err(e) => return fail(e),
        };
        if text != last {
            let mut out = std::io::stdout().lock();
            if writeln!(out, "{text}").and_then(|()| out.flush()).is_err() {
                // The reader is gone: nothing to watch for.
                return ExitCode::SUCCESS;
            }
            last = text;
        }
        // Sleep until something in the themes changes, then take every
        // change already queued before the list is made again. In the
        // folders above, only the themes folders' own comings and goings,
        // system.toml's, and the folder above itself going count (not
        // other settings written beside).
        let mut changed = false;
        while !changed {
            match wake(&fd, shell.as_ref(), parent) {
                Ok(true) => {}
                Ok(false) => return ExitCode::SUCCESS,
                Err(e) => return fail(format!("watching {}: {e}", dir.display())),
            }
            let mut reader = inotify::Reader::new(&fd, &mut buf);
            loop {
                match reader.next() {
                    Ok(ev) => {
                        let name = ev.file_name().map(std::ffi::CStr::to_bytes);
                        let wd = ev.wd();
                        // One folder watched for two names is one watch.
                        let is_above = above.iter().any(|(w, _)| *w == wd);
                        let counts = above
                            .iter()
                            .any(|(w, n)| *w == wd && name == Some(n.as_slice()));
                        let gone = ev.events().intersects(
                            inotify::ReadFlags::DELETE_SELF | inotify::ReadFlags::MOVE_SELF,
                        );
                        changed |= !is_above || counts || gone;
                    }
                    Err(rustix::io::Errno::INTR) => continue,
                    Err(e) => return fail(format!("watching {}: {e}", dir.display())),
                }
                if reader.is_buffer_empty() {
                    break;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use super::*;

    /// Greptile on #484: a watch that cannot be made for any reason but
    /// the folder going (the user's limit of watches reached, ENOSPC) is
    /// an error, so the watcher ends and is started again, never sleeping
    /// on folders it does not watch. Here the kernel refuses the watch
    /// (EINVAL: what it is asked of is no watcher), as it refuses one over
    /// the limit; before, the refusal was passed over in silence.
    #[test]
    fn a_watch_the_kernel_refuses_is_an_error_not_silence() {
        let home = tempfile::tempdir().unwrap();
        let themes = home.path().join("themes");
        std::fs::create_dir_all(themes.join("moss")).unwrap();
        let not_a_watcher: rustix::fd::OwnedFd = std::fs::File::open(home.path()).unwrap().into();
        assert_eq!(
            watch_tree(&not_a_watcher, &themes, DEPTH + 1),
            Err(rustix::io::Errno::INVAL)
        );
        assert_eq!(
            watch_above(&not_a_watcher, &themes),
            Err(rustix::io::Errno::INVAL)
        );
    }

    /// Greptile on #484: every film a theme may name is in its stamp and
    /// in a watched folder, so editing it renders the theme again. Before,
    /// a film four parts deep (`films/season/day/loop.mp4`) was taken but
    /// neither stamped nor watched, and the room kept the old render.
    #[test]
    fn every_film_a_theme_may_name_is_stamped_and_watched() {
        use rustix::fs::inotify::{CreateFlags, Reader, init};
        for parts in 1..=DEPTH + 2 {
            let rel = (1..parts)
                .map(|i| format!("d{i}"))
                .chain(["loop.mp4".to_owned()])
                .collect::<Vec<_>>()
                .join("/");
            if !simurvan_theme::manifest::video_path_ok(&rel) {
                continue;
            }
            let home = tempfile::tempdir().unwrap();
            let themes = home.path().join("themes");
            let film = themes.join("moss").join(&rel);
            std::fs::create_dir_all(film.parent().unwrap()).unwrap();
            std::fs::write(&film, "a").unwrap();
            let fd = init(CreateFlags::CLOEXEC | CreateFlags::NONBLOCK).unwrap();
            watch_tree(&fd, &themes, DEPTH + 1).unwrap();
            let before = stamp(&themes.join("moss"));
            std::fs::write(&film, "ab").unwrap();
            assert_ne!(stamp(&themes.join("moss")), before, "{rel} is stamped");
            // Waited for, bounded: the write's close is queued only once
            // every copy of the file is closed, and a process another test
            // is starting holds a copy until it execs (CI on #484, under
            // load). A folder not watched never wakes this.
            let mut fds = [rustix::event::PollFd::new(
                &fd,
                rustix::event::PollFlags::IN,
            )];
            let woke = rustix::event::poll(&mut fds, 10_000).unwrap_or(0);
            let mut buf = vec![std::mem::MaybeUninit::<u8>::uninit(); 4096];
            assert!(
                woke == 1 && Reader::new(&fd, &mut buf).next().is_ok(),
                "{rel} is watched"
            );
        }
    }

    /// Greptile on #484: a theme folder linked in and then unlinked is no
    /// longer watched in the next round, so editing it wakes nothing and
    /// watches never pile up. Before, every round added to one inotify
    /// and nothing took the target's watches away.
    #[test]
    fn a_theme_unlinked_is_no_longer_watched() {
        let home = tempfile::tempdir().unwrap();
        let themes = home.path().join("themes");
        let kept = home.path().join("elsewhere/moss");
        std::fs::create_dir_all(&themes).unwrap();
        std::fs::create_dir_all(&kept).unwrap();
        std::os::unix::fs::symlink(&kept, themes.join("moss")).unwrap();
        let roots = Roots {
            own: Some(themes.clone()),
            share: home.path().join("share"),
        };
        let first = rewatch(&roots, None).unwrap();
        std::fs::remove_file(themes.join("moss")).unwrap();
        let (fd, _) = rewatch(&roots, None).unwrap();
        drop(first);
        rustix::io::ioctl_fionbio(&fd, true).unwrap();
        std::fs::write(kept.join("theme.toml"), "name = \"moss\"\n").unwrap();
        let mut buf = vec![std::mem::MaybeUninit::<u8>::uninit(); 4096];
        let woke = rustix::fs::inotify::Reader::new(&fd, &mut buf)
            .next()
            .is_ok();
        assert!(
            !woke,
            "an edit in a theme no longer linked woke the watcher"
        );
    }

    /// ADR 0405: a card carries its theme's own `pictures`, in order, for
    /// the wallpaper changer; a theme with none carries an empty list, and
    /// a built-in's are its shipped pictures.
    #[test]
    fn a_card_carries_its_themes_pictures_in_order() {
        let home = tempfile::tempdir().unwrap();
        let themes = home.path().join("themes");
        let moss = themes.join("moss");
        std::fs::create_dir_all(moss.join("wallpapers")).unwrap();
        std::fs::write(
            moss.join("theme.toml"),
            "name = \"moss\"\n[seed]\nbase = \"#141A17\"\ntext = \"#E6EEE8\"\naccent = \"#7FD1A0\"\nmode = \"dark\"\n",
        )
        .unwrap();
        let card = || own_card(Some(&themes), "moss", false, false).unwrap();
        assert_eq!(card()["pictures"], serde_json::json!([]));
        for f in ["2-fern.jpg", "1-moss.jpg"] {
            std::fs::write(moss.join("wallpapers").join(f), b"jpeg").unwrap();
        }
        let want: Vec<String> = ["1-moss.jpg", "2-fern.jpg"]
            .iter()
            .map(|f| moss.join("wallpapers").join(f).display().to_string())
            .collect();
        assert_eq!(card()["pictures"], serde_json::json!(want));
        let night = simurvan_theme::builtin("night").unwrap().unwrap();
        let shown = crate::theme_card(&night);
        assert_eq!(shown["pictures"], serde_json::json!(night.picture_paths()));
    }

    /// ADR 0404: the switcher shows a theme's `preview` when its folder
    /// has one (any of PNG, JPEG, WebP), else its wallpaper, with the
    /// palette strip's colours; adding, changing or removing the preview
    /// gives the theme a new stamp, so the switcher shows the new picture.
    #[test]
    fn a_card_carries_its_preview_and_palette_and_a_new_preview_is_a_new_stamp() {
        let home = tempfile::tempdir().unwrap();
        let themes = home.path().join("themes");
        let moss = themes.join("moss");
        std::fs::create_dir_all(&moss).unwrap();
        std::fs::write(
            moss.join("theme.toml"),
            "name = \"moss\"\n[seed]\nbase = \"#141A17\"\ntext = \"#E6EEE8\"\naccent = \"#7FD1A0\"\nmode = \"dark\"\n",
        )
        .unwrap();
        let card = || own_card(Some(&themes), "moss", false, false).unwrap();
        let hash = || stamp_hash(&own_stamp(&themes, "moss"), false);
        let none = card();
        assert!(none["preview"].is_null(), "{none}");
        for k in [
            "base",
            "surface",
            "accent",
            "turquoise",
            "success",
            "warning",
            "danger",
        ] {
            let c = none["colors"][k].as_str().unwrap_or_default();
            assert!(c.len() == 7 && c.starts_with('#'), "colors.{k}: {c:?}");
        }
        let before = hash();

        std::fs::write(moss.join("Preview.WEBP"), b"webp").unwrap();
        assert_eq!(
            card()["preview"],
            moss.join("Preview.WEBP").display().to_string()
        );
        let with = hash();
        assert_ne!(with, before, "a preview added is a new stamp");

        std::fs::write(moss.join("Preview.WEBP"), b"webp, again").unwrap();
        let changed = hash();
        assert_ne!(changed, with, "a preview changed is a new stamp");

        std::fs::write(moss.join("preview.png"), b"png").unwrap();
        assert_eq!(
            card()["preview"],
            moss.join("preview.png").display().to_string(),
            "PNG comes first"
        );
        std::fs::remove_file(moss.join("preview.png")).unwrap();
        std::fs::remove_file(moss.join("Preview.WEBP")).unwrap();
        assert!(card()["preview"].is_null());
        assert_ne!(hash(), changed, "a preview removed is a new stamp");
    }

    /// A folder that went, or is no folder, is not watched and is no
    /// error: it is tried again after the next change.
    #[test]
    fn a_folder_gone_or_not_a_folder_is_not_watched_and_no_error() {
        use rustix::fs::inotify::{CreateFlags, init};
        let home = tempfile::tempdir().unwrap();
        let fd = init(CreateFlags::CLOEXEC).unwrap();
        assert_eq!(
            watch_tree(&fd, &home.path().join("gone"), DEPTH + 1),
            Ok(())
        );
        let file = home.path().join("theme.toml");
        std::fs::write(&file, "").unwrap();
        assert_eq!(watch_tree(&fd, &file, DEPTH + 1), Ok(()));
    }

    /// ADR 0418: a themes root that is not there yet is waited for at the
    /// nearest folder above it that is, for the next part of its way: the
    /// installed themes' folder before the first package makes it.
    #[test]
    fn a_root_not_made_yet_is_watched_from_the_nearest_folder_there() {
        use rustix::fs::inotify::{CreateFlags, init};
        let home = tempfile::tempdir().unwrap();
        let fd = init(CreateFlags::CLOEXEC).unwrap();
        let (_, name) = watch_above(&fd, &home.path().join("gone/simurvan/themes"))
            .unwrap()
            .unwrap();
        assert_eq!(name, b"gone");
        std::fs::create_dir_all(home.path().join("gone/simurvan")).unwrap();
        let (_, name) = watch_above(&fd, &home.path().join("gone/simurvan/themes"))
            .unwrap()
            .unwrap();
        assert_eq!(name, b"themes");
    }

    /// ADR 0418: every installed theme that reads is in the list, each
    /// once, after the built-in ones and before one's own, whatever its
    /// name: the list is [`Roots::names`], the one the CLI reads, never a
    /// list of its own. One that does not read is left out.
    #[test]
    fn every_installed_theme_that_reads_is_in_the_list() {
        let home = tempfile::tempdir().unwrap();
        let roots = Roots {
            own: Some(home.path().join("own")),
            share: home.path().join("share"),
        };
        let seed = "[seed]\nbase = \"#2D353B\"\ntext = \"#EBDEC1\"\naccent = \"#A7C080\"\nmode = \"dark\"\n";
        let installed = [
            "catppuccin",
            "catppuccin-latte",
            "everforest",
            "gruvbox",
            "nord",
            "rose-pine",
            "tokyo-night",
        ];
        for (root, name) in installed.iter().map(|n| (&roots.share, *n)).chain([
            (&roots.share, "night"),
            (roots.own.as_ref().unwrap(), "moss"),
        ]) {
            std::fs::create_dir_all(root.join(name)).unwrap();
            std::fs::write(
                root.join(name).join("theme.toml"),
                format!("name = \"{name}\"\n{seed}"),
            )
            .unwrap();
        }
        std::fs::create_dir_all(roots.share.join("broken")).unwrap();
        std::fs::write(roots.share.join("broken/theme.toml"), "name =\n").unwrap();
        let listed: Vec<String> = Cards::default()
            .list(&roots, false)
            .unwrap()
            .iter()
            .map(|c| c["name"].as_str().unwrap().to_owned())
            .collect();
        let mut want: Vec<String> = simurvan_theme::ROOM_ORDER
            .iter()
            .chain(installed.iter())
            .map(|n| (*n).to_owned())
            .collect();
        want.push("moss".to_owned());
        assert_eq!(listed, want);
        for name in roots.installed() {
            if simurvan_theme::installed_in(&roots.share, &name).is_some_and(|t| t.is_ok()) {
                assert!(listed.contains(&name), "{name} is installed and reads");
            }
        }
    }

    /// ADR 0420: a community theme one installed (a folder of one's own
    /// with `.import/origin.toml`) is listed after every other theme, one's
    /// own too, and its card carries its section, source line and credits;
    /// a theme of one's own has none.
    #[test]
    fn community_themes_come_last_with_their_section() {
        let home = tempfile::tempdir().unwrap();
        let roots = Roots {
            own: Some(home.path().join("own")),
            share: home.path().join("share"),
        };
        let own = roots.own.clone().unwrap();
        let seed = "[seed]\nbase = \"#2D353B\"\ntext = \"#EBDEC1\"\naccent = \"#A7C080\"\nmode = \"dark\"\n";
        for name in ["aaa-harbor", "moss", "zzz-fern"] {
            std::fs::create_dir_all(own.join(name)).unwrap();
            std::fs::write(
                own.join(name).join("theme.toml"),
                format!("name = \"{name}\"\n{seed}"),
            )
            .unwrap();
        }
        let origin = simurvan_theme::import::Origin {
            slug: "harbor".into(),
            repo: "https://github.com/someone/harbor".into(),
            commit: "0".repeat(40),
            title: Some("Harbor".into()),
            author: Some("someone".into()),
            author_url: None,
            license: None,
            palette: "colors.toml".into(),
            files: std::collections::BTreeMap::new(),
        };
        std::fs::create_dir_all(own.join("aaa-harbor/.import")).unwrap();
        std::fs::write(
            own.join("aaa-harbor/.import/origin.toml"),
            origin.to_toml().unwrap(),
        )
        .unwrap();
        let cards = Cards::default().list(&roots, false).unwrap();
        let names: Vec<&str> = cards.iter().map(|c| c["name"].as_str().unwrap()).collect();
        let n = names.len();
        assert_eq!(&names[n - 3..], ["moss", "zzz-fern", "aaa-harbor"]);
        assert_eq!(
            &names[..simurvan_theme::ROOM_ORDER.len()],
            simurvan_theme::ROOM_ORDER,
            "Simurvan's own stay first"
        );
        let c = &cards[n - 1]["community"];
        assert_eq!(c["section"], "Community themes");
        assert_eq!(c["source"], "From the public theme registry");
        assert_eq!(c["license"], "No licence stated");
        assert_eq!(c["author"], "someone");
        assert!(cards[n - 2]["community"].is_null());
    }
}
