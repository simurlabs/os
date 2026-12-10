//! `simurvan theme apply` (ADR 0080): the six generated theme files in the
//! person's home, written only where the theme's text for them changed.
//!
//! simurvan keeps what it last wrote to each file as a SHA-256 in
//! `$XDG_STATE_HOME/simurvan/theme-applied`. A file whose text is the one on
//! record is left alone, whatever it holds now: an edit survives every login
//! until the theme's text changes. When it changes, the file is written, and
//! a file that differs from the record (someone changed it, or it predates
//! the record) is kept beside it as `<file>.bak`.

use sha2::{Digest, Sha256};
use simurvan_theme::render::Target;
use std::collections::BTreeMap;
use std::io;
use std::path::{Path, PathBuf};

/// The record's file name, in `$XDG_STATE_HOME/simurvan`.
pub(crate) const RECORD: &str = "theme-applied";

const RECORD_HEADER: &str = "# Written by `simurvan theme apply` (ADR 0080): the SHA-256 of what\n# simurvan last wrote to each theme file. Removing it is safe.\n";

/// Where `setup-user` and the login keep each target's generated file,
/// under the config home (`$XDG_CONFIG_HOME`, else `~/.config`). The
/// user's own files include these (skel's `hyprland.lua`, `foot.ini`,
/// `mako/config`, `fuzzel.ini`; the shell reads `theme.json`).
pub(crate) fn user_file(t: Target) -> &'static str {
    match t {
        Target::Hyprland => "hypr/simurvan-theme.lua",
        Target::Hyprlock => "hypr/hyprlock.conf",
        Target::Quickshell => "simurvan/theme.json",
        Target::Foot => "foot/simurvan-theme.ini",
        Target::Fuzzel => "fuzzel/simurvan-theme.ini",
        Target::Mako => "mako/simurvan-theme",
    }
}

/// What happened to one file.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Outcome {
    /// The text on record is the theme's text: not even read.
    Unchanged,
    /// The file already held the theme's text; only the record was missing
    /// or stale. The file is not written (its time stays).
    Recorded,
    /// Written: it was missing or held simurvan's earlier text.
    Written,
    /// Written; the file differed from the record, and that copy is kept.
    WrittenKept(PathBuf),
}

/// Writes `bytes` to a file atomically; with `keep`, copies the old file to
/// `<file>.bak` first and returns that path (`crate::write_atomic`).
pub(crate) type Write<'a> = dyn Fn(&Path, &[u8], bool) -> io::Result<Option<PathBuf>> + 'a;

/// The result for every target, in [`Target::ALL`] order.
#[derive(Debug, Default)]
pub(crate) struct Report {
    pub files: Vec<(PathBuf, Outcome)>,
    pub errors: Vec<(PathBuf, io::Error)>,
}

fn sha256(bytes: &[u8]) -> String {
    use std::fmt::Write as _;
    Sha256::digest(bytes)
        .iter()
        .fold(String::with_capacity(64), |mut s, b| {
            let _ = write!(s, "{b:02x}");
            s
        })
}

/// The record: target name to SHA-256. A missing or unreadable record, or a
/// line that is not `target<TAB>64 hex digits`, is simply not on record.
fn read_record(path: &Path) -> BTreeMap<String, String> {
    let Ok(text) = std::fs::read_to_string(path) else {
        return BTreeMap::new();
    };
    text.lines()
        .filter(|l| !l.starts_with('#'))
        .filter_map(|l| l.split_once('\t'))
        .filter(|(t, h)| {
            Target::from_name(t).is_some()
                && h.len() == 64
                && h.bytes().all(|b| b.is_ascii_hexdigit())
        })
        .map(|(t, h)| (t.to_owned(), h.to_ascii_lowercase()))
        .collect()
}

fn record_text(record: &BTreeMap<String, String>) -> String {
    let mut s = String::from(RECORD_HEADER);
    for t in Target::ALL {
        if let Some(h) = record.get(t.name()) {
            s.push_str(t.name());
            s.push('\t');
            s.push_str(h);
            s.push('\n');
        }
    }
    s
}

/// Writes `texts` (each target's text for one theme) under `config`, as the
/// module says; `force` writes every file whose bytes differ from its text,
/// on record or not (`setup-user`). `write(path, bytes, keep)` writes
/// atomically and, with `keep`, copies the old file to `<file>.bak` first,
/// returning that path ([`Write`]). The record at `record` is written only
/// when it changed; a target whose write failed keeps its old line.
pub(crate) fn apply(
    texts: &[(Target, String)],
    config: &Path,
    record: &Path,
    force: bool,
    write: &Write<'_>,
) -> Report {
    let old = read_record(record);
    let mut new = old.clone();
    let mut report = Report::default();
    for (t, text) in texts {
        let path = config.join(user_file(*t));
        let want = sha256(text.as_bytes());
        let on_record = old.get(t.name());
        if !force && on_record == Some(&want) && path.exists() {
            report.files.push((path, Outcome::Unchanged));
            continue;
        }
        let current = match std::fs::read(&path) {
            Ok(b) => Some(b),
            Err(e) if e.kind() == io::ErrorKind::NotFound => None,
            // Never written over unread: it could be someone's edit.
            Err(e) => {
                report.errors.push((path, e));
                continue;
            }
        };
        let outcome = match current {
            Some(ref b) if b == text.as_bytes() => {
                if on_record == Some(&want) {
                    Outcome::Unchanged
                } else {
                    Outcome::Recorded
                }
            }
            _ => {
                let changed = current
                    .as_deref()
                    .is_some_and(|b| on_record != Some(&sha256(b)));
                match write(&path, text.as_bytes(), changed) {
                    Ok(Some(kept)) => Outcome::WrittenKept(kept),
                    Ok(None) => Outcome::Written,
                    Err(e) => {
                        report.errors.push((path, e));
                        continue;
                    }
                }
            }
        };
        new.insert(t.name().to_owned(), want);
        report.files.push((path, outcome));
    }
    if new != old
        && let Err(e) = write(record, record_text(&new).as_bytes(), false)
    {
        report.errors.push((record.to_path_buf(), e));
    }
    report
}

/// `$XDG_CONFIG_HOME` and `$XDG_STATE_HOME/simurvan`, each from `HOME` when
/// unset or relative (the XDG spec ignores a relative one).
pub(crate) fn dirs(
    xdg_config: Option<PathBuf>,
    xdg_state: Option<PathBuf>,
    home: Option<PathBuf>,
) -> Option<(PathBuf, PathBuf)> {
    let home = home.filter(|h| h.is_absolute());
    let config = xdg_config
        .filter(|p| p.is_absolute())
        .or_else(|| home.as_ref().map(|h| h.join(".config")))?;
    let state = xdg_state
        .filter(|p| p.is_absolute())
        .or_else(|| home.as_ref().map(|h| h.join(".local/state")))?;
    Some((config, state.join("simurvan")))
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]
    use super::*;
    use std::cell::RefCell;

    fn texts(theme: &str) -> Vec<(Target, String)> {
        Target::ALL
            .into_iter()
            .map(|t| (t, format!("{} for {theme}\n", t.name())))
            .collect()
    }

    struct Fs {
        dir: tempfile::TempDir,
        writes: RefCell<Vec<PathBuf>>,
    }

    impl Fs {
        fn new() -> Self {
            Self {
                dir: tempfile::tempdir().unwrap(),
                writes: RefCell::new(Vec::new()),
            }
        }
        fn config(&self) -> PathBuf {
            self.dir.path().join("config")
        }
        fn record(&self) -> PathBuf {
            self.dir.path().join("state/simurvan").join(RECORD)
        }
        fn file(&self, t: Target) -> PathBuf {
            self.config().join(user_file(t))
        }
        fn run(&self, theme: &str, force: bool) -> Report {
            self.writes.borrow_mut().clear();
            apply(
                &texts(theme),
                &self.config(),
                &self.record(),
                force,
                &|p, b, keep| {
                    self.writes.borrow_mut().push(p.to_path_buf());
                    crate::write_atomic(p, b, keep)
                },
            )
        }
        fn writes(&self) -> Vec<PathBuf> {
            self.writes.borrow().clone()
        }
    }

    fn outcomes(r: &Report) -> Vec<&Outcome> {
        r.files.iter().map(|(_, o)| o).collect()
    }

    fn of(r: &Report, t: Target) -> &Outcome {
        &r.files
            .iter()
            .find(|(p, _)| p.ends_with(user_file(t)))
            .unwrap()
            .1
    }

    #[test]
    fn a_first_apply_writes_every_file_and_the_record() {
        let fs = Fs::new();
        let r = fs.run("chini", false);
        assert!(r.errors.is_empty(), "{:?}", r.errors);
        assert_eq!(outcomes(&r), vec![&Outcome::Written; 6]);
        for t in Target::ALL {
            assert_eq!(
                std::fs::read_to_string(fs.file(t)).unwrap(),
                format!("{} for chini\n", t.name())
            );
        }
        let rec = read_record(&fs.record());
        assert_eq!(rec.len(), 6);
        assert_eq!(rec["foot"], sha256(b"foot for chini\n"));
    }

    #[test]
    fn nothing_changed_nothing_is_read_or_written() {
        let fs = Fs::new();
        fs.run("chini", false);
        let r = fs.run("chini", false);
        assert_eq!(outcomes(&r), vec![&Outcome::Unchanged; 6]);
        assert!(fs.writes().is_empty(), "{:?}", fs.writes());
    }

    #[test]
    fn a_changed_theme_writes_every_file_without_a_backup() {
        let fs = Fs::new();
        fs.run("chini", false);
        let r = fs.run("lajvard", false);
        assert_eq!(outcomes(&r), vec![&Outcome::Written; 6]);
        assert_eq!(
            std::fs::read_to_string(fs.file(Target::Mako)).unwrap(),
            "mako for lajvard\n"
        );
        assert!(!fs.config().join("mako/simurvan-theme.bak").exists());
    }

    #[test]
    fn an_edit_is_kept_until_the_theme_changes_then_set_aside() {
        let fs = Fs::new();
        fs.run("chini", false);
        std::fs::write(fs.file(Target::Foot), "my foot colours\n").unwrap();
        let r = fs.run("chini", false);
        assert!(fs.writes().is_empty(), "{:?}", fs.writes());
        assert_eq!(*of(&r, Target::Foot), Outcome::Unchanged);
        assert_eq!(
            std::fs::read_to_string(fs.file(Target::Foot)).unwrap(),
            "my foot colours\n"
        );

        let r = fs.run("lajvard", false);
        let bak = fs.config().join("foot/simurvan-theme.ini.bak");
        assert_eq!(*of(&r, Target::Foot), Outcome::WrittenKept(bak.clone()));
        assert_eq!(std::fs::read_to_string(&bak).unwrap(), "my foot colours\n");
        assert_eq!(
            std::fs::read_to_string(fs.file(Target::Foot)).unwrap(),
            "foot for lajvard\n"
        );
        let others: Vec<_> = r
            .files
            .iter()
            .filter(|(p, _)| !p.ends_with("foot/simurvan-theme.ini"))
            .map(|(_, o)| o)
            .collect();
        assert_eq!(others, vec![&Outcome::Written; 5]);
    }

    #[test]
    fn a_missing_file_is_written_again() {
        let fs = Fs::new();
        fs.run("chini", false);
        std::fs::remove_file(fs.file(Target::Quickshell)).unwrap();
        let r = fs.run("chini", false);
        assert_eq!(*of(&r, Target::Quickshell), Outcome::Written);
        assert_eq!(fs.writes(), vec![fs.file(Target::Quickshell)]);
    }

    #[test]
    fn without_a_record_a_stale_file_is_kept_and_a_current_one_only_recorded() {
        let fs = Fs::new();
        // Written by setup-user before ADR 0080: no record.
        std::fs::create_dir_all(fs.file(Target::Foot).parent().unwrap()).unwrap();
        std::fs::create_dir_all(fs.file(Target::Mako).parent().unwrap()).unwrap();
        std::fs::write(fs.file(Target::Foot), "foot from an older simurvan\n").unwrap();
        std::fs::write(fs.file(Target::Mako), "mako for chini\n").unwrap();
        let before = std::fs::metadata(fs.file(Target::Mako))
            .unwrap()
            .modified()
            .unwrap();
        let r = fs.run("chini", false);
        let bak = fs.config().join("foot/simurvan-theme.ini.bak");
        assert_eq!(*of(&r, Target::Foot), Outcome::WrittenKept(bak.clone()));
        assert_eq!(
            std::fs::read_to_string(bak).unwrap(),
            "foot from an older simurvan\n"
        );
        assert_eq!(*of(&r, Target::Mako), Outcome::Recorded);
        assert!(!fs.writes().contains(&fs.file(Target::Mako)));
        let after = std::fs::metadata(fs.file(Target::Mako))
            .unwrap()
            .modified()
            .unwrap();
        assert_eq!(before, after);
        assert_eq!(read_record(&fs.record()).len(), 6);
    }

    #[test]
    fn force_rewrites_an_edit_and_keeps_it_but_leaves_a_current_file() {
        let fs = Fs::new();
        fs.run("chini", false);
        std::fs::write(fs.file(Target::Hyprlock), "mine\n").unwrap();
        let r = fs.run("chini", true);
        let bak = fs.config().join("hypr/hyprlock.conf.bak");
        assert_eq!(*of(&r, Target::Hyprlock), Outcome::WrittenKept(bak));
        assert_eq!(fs.writes(), vec![fs.file(Target::Hyprlock)]);
        assert_eq!(
            outcomes(&r)
                .iter()
                .filter(|o| ***o == Outcome::Unchanged)
                .count(),
            5
        );
    }

    #[test]
    fn a_file_that_cannot_be_written_keeps_its_old_line_on_record() {
        let fs = Fs::new();
        fs.run("chini", false);
        let r = apply(
            &texts("lajvard"),
            &fs.config(),
            &fs.record(),
            false,
            &|p, b, keep| {
                if p.ends_with("theme.json") {
                    Err(io::Error::other("disk full"))
                } else {
                    crate::write_atomic(p, b, keep)
                }
            },
        );
        assert_eq!(r.errors.len(), 1);
        assert!(r.errors[0].0.ends_with("simurvan/theme.json"));
        let rec = read_record(&fs.record());
        assert_eq!(rec["quickshell"], sha256(b"quickshell for chini\n"));
        assert_eq!(rec["foot"], sha256(b"foot for lajvard\n"));
        // The next try writes it, with no backup: it is simurvan's old text.
        let r = fs.run("lajvard", false);
        assert_eq!(*of(&r, Target::Quickshell), Outcome::Written);
    }

    #[test]
    fn a_garbled_record_line_is_not_on_record() {
        let fs = Fs::new();
        std::fs::create_dir_all(fs.record().parent().unwrap()).unwrap();
        std::fs::write(
            fs.record(),
            format!(
                "foot\tnot-a-hash\nnope\t{}\nmako\t{}\n",
                "0".repeat(64),
                sha256(b"x")
            ),
        )
        .unwrap();
        let rec = read_record(&fs.record());
        assert_eq!(rec.keys().collect::<Vec<_>>(), vec!["mako"]);
    }

    #[test]
    fn the_dirs_follow_xdg_and_ignore_relative_ones() {
        let h = Some(PathBuf::from("/home/s"));
        assert_eq!(
            dirs(None, None, h.clone()),
            Some((
                PathBuf::from("/home/s/.config"),
                PathBuf::from("/home/s/.local/state/simurvan")
            ))
        );
        assert_eq!(
            dirs(Some("/c".into()), Some("rel".into()), h),
            Some((
                PathBuf::from("/c"),
                PathBuf::from("/home/s/.local/state/simurvan")
            ))
        );
        assert_eq!(dirs(None, Some("/s".into()), None), None);
    }

    #[test]
    fn the_files_are_the_ones_the_users_files_include() {
        let skel =
            Path::new(env!("CARGO_MANIFEST_DIR")).join("../../system/usr/share/simurvan/skel");
        let read = |p: &str| std::fs::read_to_string(skel.join(p)).unwrap();
        assert!(read("hypr/hyprland.lua").contains("simurvan-theme"));
        assert!(read("foot/foot.ini").contains(user_file(Target::Foot)));
        assert!(read("mako/config").contains(user_file(Target::Mako)));
        assert!(read("fuzzel/fuzzel.ini").contains(user_file(Target::Fuzzel)));
    }
}
