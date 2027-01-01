//! The themes as the Themes room reads them (ADR 0251, 0398): `simurvan
//! theme list --json`, once, or with `--watch` again each time a theme
//! folder of one's own comes, goes, is renamed or changes.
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

use crate::{EXIT_FAILED, appearance_panel, theme_spec};
use std::collections::BTreeMap;
use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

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
    /// The card for `name`, made again only when its folder changed.
    fn card(
        &mut self,
        own: Option<&Path>,
        name: &str,
        strict: bool,
        say: bool,
    ) -> Result<Option<serde_json::Value>, String> {
        let now = own.map_or_else(Vec::new, |d| own_stamp(d, name));
        if let Some((s, st, card)) = self.kept.get(name)
            && *s == now
            && *st == strict
        {
            return Ok(card.clone());
        }
        let mut card = if simurvan_theme::is_builtin(name) {
            builtin_slot(own, name, strict, say)?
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

    /// Every card, in the room's order: the built-in themes (one's own of
    /// a built-in's name worn over it, ADR 0354), then one's own.
    ///
    /// # Errors
    /// A built-in theme does not read (a broken build).
    pub(crate) fn list(&mut self, say: bool) -> Result<Vec<serde_json::Value>, String> {
        let own = simurvan_theme::own_dir();
        let strict = theme_spec::strict();
        let mut out = Vec::new();
        let mut names: Vec<String> = appearance_panel::THEMES
            .iter()
            .map(|n| (*n).to_owned())
            .collect();
        if let Some(d) = &own {
            names.extend(
                simurvan_theme::own_names_in(d)
                    .into_iter()
                    .filter(|n| !simurvan_theme::is_builtin(n)),
            );
        }
        for name in &names {
            if let Some(card) = self.card(own.as_deref(), name, strict, say)? {
                out.push(card);
            }
        }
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

/// A built-in theme's card, or one's own of its name worn over it.
fn builtin_slot(
    own: Option<&Path>,
    name: &str,
    strict: bool,
    say: bool,
) -> Result<Option<serde_json::Value>, String> {
    let r = match simurvan_theme::resolve_in_with(own, name, strict) {
        Some(Ok(r)) => r,
        Some(Err(e)) => return Err(format!("theme {name} is broken: {e}")),
        None => return Ok(None),
    };
    if say && let Some(why) = &r.own_error {
        eprintln!("warning: your {name} is not used, the built-in one is:\n{why}");
    }
    let mut card = crate::theme_card(&r.theme);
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
    match Cards::default().list(true) {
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

/// Watch the folder that holds `path` for `path` itself coming, going
/// and being written: the themes folder (removed and made again, moved
/// away and back), so it is followed whatever happens to it, and
/// system.toml (Greptile on #484: its `theme.strict` decides which themes
/// the room offers). Its watch, or none when that folder is gone too. One
/// folder watched for both is one watch, so its flags are added to.
fn watch_above(fd: &rustix::fd::OwnedFd, path: &Path) -> Result<Option<i32>, rustix::io::Errno> {
    use rustix::fs::inotify::WatchFlags;
    let flags = WatchFlags::CREATE
        | WatchFlags::DELETE
        | WatchFlags::MOVED_FROM
        | WatchFlags::MOVED_TO
        | WatchFlags::CLOSE_WRITE
        | WatchFlags::ATTRIB
        | WatchFlags::ONLYDIR
        | WatchFlags::MASK_ADD;
    match path.parent() {
        Some(up) => add(fd, up, flags),
        None => Ok(None),
    }
}

/// The watches for one round of [`watch`], on an inotify of their own:
/// the folders above the themes folder and system.toml ([`watch_above`];
/// their watches returned) and the themes to [`DEPTH`] ([`watch_tree`]).
/// Made anew each round, so a folder no longer among the themes (a linked
/// theme whose link was removed, a folder moved away) is no longer
/// watched once the round before is dropped, and watches never pile up
/// (Greptile on #484).
fn rewatch(
    dir: &Path,
    config: Option<&Path>,
) -> Result<(rustix::fd::OwnedFd, Option<i32>, Option<i32>), rustix::io::Errno> {
    use rustix::fs::inotify::{self, CreateFlags};
    let fd = inotify::init(CreateFlags::CLOEXEC)?;
    let above = watch_above(&fd, dir)?;
    let above_config = match config {
        Some(c) => watch_above(&fd, c)?,
        None => None,
    };
    watch_tree(&fd, dir, DEPTH + 1)?;
    Ok((fd, above, above_config))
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
    let Some(dir) = simurvan_theme::own_dir() else {
        return fail("no HOME or XDG_CONFIG_HOME to keep your themes in");
    };
    // The folder is made, empty, so a theme dropped in later is seen.
    if let Err(e) = std::fs::create_dir_all(&dir) {
        return fail(format!("{}: {e}", dir.display()));
    }
    let own_name = dir.file_name().map(std::ffi::OsStr::as_encoded_bytes);
    let config = simurvan_config::default_path();
    let config_name = config
        .as_deref()
        .and_then(Path::file_name)
        .map(std::ffi::OsStr::as_encoded_bytes);
    let mut cards = Cards::default();
    let mut last = String::new();
    let mut buf = vec![std::mem::MaybeUninit::<u8>::uninit(); 64 * 1024];
    loop {
        // Watched before the list is read, so nothing that changes while
        // it is read is missed: new folders (a theme copied in, its
        // wallpapers/) and the themes folder made again after it went.
        let (fd, above, above_config) = match rewatch(&dir, config.as_deref()) {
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
            .list(false)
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
        // folders above, only the themes folder's own comings and goings
        // and system.toml's count (not other settings written beside).
        let mut changed = false;
        while !changed {
            match wake(&fd, shell.as_ref(), parent) {
                Ok(true) => {}
                Ok(false) => return ExitCode::SUCCESS,
                Err(e) => return fail(format!("watching {}: {e}", dir.display())),
            }
            let mut reader = inotify::Reader::new(&fd, &mut buf);
            loop {
                let (wd, name_counts) = match reader.next() {
                    Ok(ev) => {
                        let name = ev.file_name().map(std::ffi::CStr::to_bytes);
                        let name_counts = (name.is_some() && name == own_name)
                            || (name.is_some() && name == config_name);
                        (ev.wd(), name_counts)
                    }
                    Err(rustix::io::Errno::INTR) => continue,
                    Err(e) => return fail(format!("watching {}: {e}", dir.display())),
                };
                let is_above = Some(wd) == above || Some(wd) == above_config;
                changed |= !is_above || name_counts;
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
        let first = rewatch(&themes, None).unwrap();
        std::fs::remove_file(themes.join("moss")).unwrap();
        let (fd, _, _) = rewatch(&themes, None).unwrap();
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
        assert!(watch_above(&fd, &home.path().join("gone/themes")).is_ok_and(|w| w.is_none()));
    }
}
