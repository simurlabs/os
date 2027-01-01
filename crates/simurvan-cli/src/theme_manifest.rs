//! `simurvan theme set | install | remove | new --from-seed/--from-image`
//! and the fallback note (ADR 0354).

use crate::appearance_panel::{self, Change, Choice};
use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE, emit, write_atomic};
use simurvan_theme::manifest::{self, MANIFEST_FILE};
use simurvan_theme::{COLORS_FILE, Rgb, THEME_FILE, Theme, Variant, generate, install as data};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

/// Where the notes about themes of one's own are kept, one per theme, for
/// the shell to show: `$XDG_STATE_HOME/simurvan/theme-error.json`.
pub fn state_file() -> Option<PathBuf> {
    let state = std::env::var_os("XDG_STATE_HOME")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .or_else(|| {
            std::env::var_os("HOME")
                .map(PathBuf::from)
                .filter(|p| p.is_absolute())
                .map(|h| h.join(".local/state"))
        })?;
    Some(state.join("simurvan").join("theme-error.json"))
}

/// The notes kept in `text`, by theme (ADR 0417). A file from before held
/// one note, the last theme's, and is read as that theme's.
fn notes_in(text: Option<&str>) -> serde_json::Map<String, serde_json::Value> {
    match text.and_then(|t| serde_json::from_str::<serde_json::Value>(t).ok()) {
        Some(serde_json::Value::Object(m)) => match m.get("theme").and_then(|v| v.as_str()) {
            Some(theme) if m.contains_key("using") => {
                let mut one = serde_json::Map::new();
                one.insert(theme.to_owned(), serde_json::Value::Object(m));
                one
            }
            _ => m,
        },
        _ => serde_json::Map::new(),
    }
}

/// Change the notes kept at `path` with `change`, which says whether it
/// changed them, and keep what it leaves; none left is no file. The lock
/// beside the file is held from the read to the write, so two commands at
/// once never drop each other's note (review on #511). Says whether the
/// notes changed.
fn change_notes(
    path: &Path,
    change: impl FnOnce(&mut serde_json::Map<String, serde_json::Value>) -> bool,
) -> bool {
    let _held = match crate::layouts::lock(path) {
        Ok(f) => f,
        Err(e) => {
            eprintln!(
                "warning: {}: {e}",
                crate::layouts::lock_path(path).display()
            );
            return false;
        }
    };
    let before = std::fs::read_to_string(path).ok();
    let mut notes = notes_in(before.as_deref());
    if !change(&mut notes) {
        return false;
    }
    if notes.is_empty() {
        let _ = std::fs::remove_file(path);
    } else {
        let text = serde_json::Value::Object(notes).to_string() + "\n";
        if let Err(e) = write_atomic(path, text.as_bytes(), false) {
            eprintln!("warning: {}: {e}", path.display());
        }
    }
    true
}

/// Say, and keep for the shell, what is true of one's own `name` now: it
/// gave way to the built-in one (`fallback`, ADR 0354), or it is worn
/// although it fails the check (`notice`, ADR 0381); with neither, clear
/// its note. The note is about the theme, so an earlier name is kept and
/// cleared as its name now (review on #414). The warning is always said;
/// only keeping it needs a state location. Each theme has its own note
/// (ADR 0417): a note that is new for its theme is shown on the desktop,
/// once, as a notification, so switching between themes never shows one
/// again.
pub fn note(name: &str, fallback: Option<&str>, notice: Option<&str>) {
    let name = simurvan_theme::canonical(name);
    if let Some(why) = fallback {
        eprintln!("warning: your theme {name} is not used, the built-in {name} is:\n{why}");
    } else if let Some(n) = notice {
        eprintln!(
            "note: {n}; your theme is worn, with what does not read lifted until it does (`simurvan theme check {name}` says every pair, `--fix` writes the fixes into it)"
        );
    }
    let Some(path) = state_file() else {
        return;
    };
    let said = match (fallback, notice) {
        (Some(why), _) => Some((
            serde_json::json!({
                "theme": name,
                "using": "built-in",
                "error": why,
                "check": format!("simurvan theme check {name}"),
            }),
            format!("Your theme {name} is not worn"),
            format!("The built-in {name} is. simurvan theme check {name} says why."),
        )),
        (None, Some(n)) => Some((
            serde_json::json!({
                "theme": name,
                "using": "yours",
                "notice": n,
                "check": format!("simurvan theme check {name}"),
            }),
            "Theme lifted to read".to_owned(),
            format!(
                "{n}. It is worn lifted where it did not read; simurvan theme check --fix {name} writes that into it."
            ),
        )),
        (None, None) => None,
    };
    let (value, shown) = said.map(|(v, title, body)| (v, (title, body))).unzip();
    let changed = change_notes(&path, |notes| match value {
        Some(value) if notes.get(name) != Some(&value) => {
            notes.insert(name.to_owned(), value);
            true
        }
        Some(_) => false,
        None => notes.remove(name).is_some(),
    });
    let shown = shown.filter(|_| changed);
    // Shown once, on the desktop the person is at; the shell is the
    // notification service. Never waited on: a login is not held up.
    if let Some((title, body)) = shown
        && std::env::var_os("WAYLAND_DISPLAY").is_some()
    {
        let _ = Command::new("notify-send")
            .args(["-a", "Simurvan", &title, &body])
            .spawn();
    }
}

/// `simurvan theme set <name>`: kept as the Appearance choice and worn now.
pub fn set(name: &str, apply: &dyn Fn(&str, &Choice) -> ExitCode) -> ExitCode {
    match simurvan_theme::resolve_with(name, crate::theme_spec::strict()) {
        Some(Ok(_)) => {}
        Some(Err(e)) => {
            eprintln!("error: theme {name} is broken: {e}");
            return ExitCode::from(EXIT_FAILED);
        }
        None => {
            eprintln!("error: unknown theme `{name}`; see `simurvan theme list`");
            return ExitCode::from(EXIT_USAGE);
        }
    }
    appearance_panel::set(
        Change {
            theme: Some(simurvan_theme::canonical(name).to_owned()),
            ..Change::default()
        },
        apply,
    )
}

fn fail(code: u8, why: impl std::fmt::Display) -> ExitCode {
    eprintln!("error: {why}");
    ExitCode::from(code)
}

fn own_dir() -> Result<PathBuf, ExitCode> {
    simurvan_theme::own_dir().ok_or_else(|| {
        fail(
            EXIT_FAILED,
            "no HOME or XDG_CONFIG_HOME to keep your themes in",
        )
    })
}

/// The pixels of a picture, made small first.
fn pixels(path: &Path) -> Result<Vec<Rgb>, String> {
    let img = image::ImageReader::open(path)
        .map_err(|e| format!("{}: {e}", path.display()))?
        .with_guessed_format()
        .map_err(|e| format!("{}: {e}", path.display()))?
        .decode()
        .map_err(|e| format!("{}: {e}", path.display()))?;
    Ok(img
        .thumbnail(96, 96)
        .to_rgb8()
        .pixels()
        .map(|p| Rgb(p[0], p[1], p[2]))
        .collect())
}

/// `simurvan theme new <name> --from-seed #RRGGBB | --from-image <file>`.
pub fn new_grown(
    name: &str,
    seed: Option<&str>,
    image: Option<&Path>,
    variant: &str,
    title: Option<&str>,
) -> ExitCode {
    if !simurvan_theme::own_name_ok(name) {
        return fail(
            EXIT_USAGE,
            format!(
                "`{name}` cannot be a theme's name: a lowercase letter, then lowercase letters, digits or dashes (at most 32)"
            ),
        );
    }
    let variant = match variant {
        "dark" => Variant::Dark,
        "light" => Variant::Light,
        _ => return fail(EXIT_USAGE, "--variant must be dark or light"),
    };
    let (accent, base) = match (seed, image) {
        (Some(s), _) => match s.parse::<Rgb>() {
            Ok(c) => (c, None),
            Err(why) => return fail(EXIT_USAGE, format!("--from-seed {why}")),
        },
        (None, Some(p)) => match pixels(p) {
            Ok(px) => {
                let (a, b) = generate::seeds_from_pixels(&px);
                (a, Some(b))
            }
            Err(why) => return fail(EXIT_USAGE, why),
        },
        (None, None) => return fail(EXIT_USAGE, "give --from-seed or --from-image"),
    };
    let mut m = generate::from_seed(name, accent, base, variant);
    if let Some(t) = title {
        if let Err(why) = simurvan_theme::safe::words_ok(t, simurvan_theme::safe::MAX_DISPLAY_NAME)
        {
            return fail(EXIT_USAGE, format!("--title {why}"));
        }
        t.clone_into(&mut m.display_name);
    }
    // Grown and checked: a theme made here always reads (ADR 0381).
    match m.to_theme() {
        Err(e) => return fail(EXIT_FAILED, manifest::joined(&e)),
        Ok(t) => {
            let issues = t.check();
            if !issues.is_empty() {
                let text: Vec<String> = issues.into_iter().map(|i| i.message).collect();
                return fail(EXIT_FAILED, text.join("\n"));
            }
        }
    }
    let dir = match own_dir() {
        Ok(d) => d,
        Err(code) => return code,
    };
    let text = m.to_json();
    let path = match place(&dir, name, &|folder| {
        std::fs::write(folder.join(MANIFEST_FILE), &text)
            .map_err(|e| format!("{MANIFEST_FILE}: {e}"))
    }) {
        Ok(folder) => folder.join(MANIFEST_FILE),
        Err(code) => return code,
    };
    match emit(&format!(
        "{}\nAccent {}, grown and checked; wear it with `simurvan theme set {name}`.\n",
        path.display(),
        m.seed.accent
    )) {
        Ok(()) => ExitCode::SUCCESS,
        Err(code) => code,
    }
}

/// The name a theme is installed under: its folder's, as for a folder
/// copied in by hand (ADR 0398; for a git URL, the repository's, `.git`
/// left off). A folder named as no theme can be (`Forest Night`) falls
/// back to the name its theme file gives, and says so.
fn install_name(source: &str, src: &Path) -> Result<String, String> {
    let folder = if fetches(source) {
        source
            .trim_end_matches('/')
            .rsplit('/')
            .next()
            .map(|n| n.strip_suffix(".git").unwrap_or(n).to_owned())
    } else {
        std::fs::canonicalize(src)
            .ok()
            .and_then(|p| p.file_name().map(|n| n.to_string_lossy().into_owned()))
    };
    if let Some(n) = folder.as_deref().filter(|n| simurvan_theme::own_name_ok(n)) {
        return Ok(n.to_owned());
    }
    let named = name_in(src)?;
    if !simurvan_theme::own_name_ok(&named) {
        return Err(format!("`{named}` cannot be a theme's name"));
    }
    eprintln!(
        "note: {} cannot be a theme's name (a lowercase letter, then lowercase letters, digits or dashes); installed as {named}, the name its theme file gives",
        folder.unwrap_or_default()
    );
    Ok(named)
}

/// Whether `source` is a git URL to fetch rather than a folder.
fn fetches(source: &str) -> bool {
    source.starts_with("https://") || source.starts_with("file://")
}

/// The name a theme folder gives itself, read before anything is copied.
fn name_in(src: &Path) -> Result<String, String> {
    let spec_file = src.join(THEME_FILE);
    if spec_file.is_file() {
        let text = std::fs::read_to_string(&spec_file)
            .map_err(|e| format!("{}: {e}", spec_file.display()))?;
        return simurvan_theme::spec::parse(&text)
            .map(|t| t.name)
            .map_err(|e| format!("{}: {e}", spec_file.display()));
    }
    let json = src.join(MANIFEST_FILE);
    if json.is_file() {
        let text =
            std::fs::read_to_string(&json).map_err(|e| format!("{}: {e}", json.display()))?;
        return manifest::parse(&text)
            .map(|m| m.name)
            .map_err(|e| format!("{}:\n{}", json.display(), manifest::joined(&e)));
    }
    let toml = src.join(COLORS_FILE);
    let text = std::fs::read_to_string(&toml).map_err(|e| format!("{}: {e}", toml.display()))?;
    Theme::from_toml_str(&text)
        .map(|t| t.name)
        .map_err(|e| format!("{}: {e}", toml.display()))
}

/// A new theme folder `<dir>/<name>/`, made whole or not at all
/// (ADR 0354): refused when a theme of that name is there (a folder or a
/// single `<name>.toml`), filled by `fill` in a staging folder beside it,
/// then renamed into place in one step. On any failure nothing is left.
///
/// # Errors
/// The exit code, the reason said on stderr.
pub fn place(
    dir: &Path,
    name: &str,
    fill: &dyn Fn(&Path) -> Result<(), String>,
) -> Result<PathBuf, ExitCode> {
    let target = dir.join(name);
    for there in [target.clone(), dir.join(format!("{name}.toml"))] {
        if std::fs::symlink_metadata(&there).is_ok() {
            return Err(fail(
                EXIT_USAGE,
                format!(
                    "{} is there already; change it, `simurvan theme remove {name}`, or choose another name",
                    there.display()
                ),
            ));
        }
    }
    let staging = Staging(dir.join(format!(".stage-{}-{name}", std::process::id())));
    let folder = staging.0.join(name);
    let made = std::fs::create_dir_all(dir)
        .and_then(|()| {
            let _ = std::fs::remove_dir_all(&staging.0);
            std::fs::create_dir_all(&folder)
        })
        .map_err(|e| fail(EXIT_IO, format!("{}: {e}", staging.0.display())));
    made?;
    fill(&folder).map_err(|why| fail(EXIT_FAILED, why))?;
    // rename(2) of a folder onto a name that appeared meanwhile fails
    // rather than replacing it (a non-empty folder), so a theme made by
    // another at the same moment stays theirs.
    if std::fs::symlink_metadata(&target).is_ok() {
        return Err(fail(
            EXIT_USAGE,
            format!("{} is there already", target.display()),
        ));
    }
    std::fs::rename(&folder, &target)
        .map_err(|e| fail(EXIT_IO, format!("{}: {e}", target.display())))?;
    Ok(target)
}

/// Removes the staging folder however `install` ends.
struct Staging(PathBuf);

impl Drop for Staging {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// The folder to install from: `source` itself, or a git repository
/// cloned (shallow, no prompts) into `staging`.
fn fetched(source: &str, staging: &Path) -> Result<PathBuf, ExitCode> {
    if fetches(source) {
        let into = staging.join("fetched");
        let ok = Command::new("git")
            .args([
                "clone",
                "--quiet",
                "--depth",
                "1",
                "--no-tags",
                "--",
                source,
            ])
            .arg(&into)
            .env("GIT_TERMINAL_PROMPT", "0")
            .status()
            .is_ok_and(|s| s.success());
        if !ok {
            return Err(fail(
                EXIT_FAILED,
                format!("could not fetch {source} with git"),
            ));
        }
        return Ok(into);
    }
    if source.contains("://") || source.starts_with("git@") {
        return Err(fail(
            EXIT_USAGE,
            "a git URL must start with https:// (or file://)",
        ));
    }
    Ok(PathBuf::from(source))
}

/// `simurvan theme install <folder | https:// or file:// git URL>`.
pub fn install(source: &str) -> ExitCode {
    let dir = match own_dir() {
        Ok(d) => d,
        Err(code) => return code,
    };
    if let Err(e) = std::fs::create_dir_all(&dir) {
        return fail(EXIT_IO, format!("{}: {e}", dir.display()));
    }
    let staging = Staging(dir.join(format!(".install-{}", std::process::id())));
    let _ = std::fs::remove_dir_all(&staging.0);
    if let Err(e) = std::fs::create_dir(&staging.0) {
        return fail(EXIT_IO, format!("{}: {e}", staging.0.display()));
    }
    let src = match fetched(source, &staging.0) {
        Ok(p) => p,
        Err(code) => return code,
    };
    if !std::fs::symlink_metadata(&src).is_ok_and(|m| m.is_dir()) {
        return fail(EXIT_USAGE, format!("{source} is not a theme folder"));
    }
    // A first look, to name the theme; the copy below is checked again
    // as it is made. What is no theme's file is left out and said, never
    // a reason to refuse the theme (ADR 0398).
    match data::look(&src) {
        Ok(l) => {
            for why in &l.left_out {
                eprintln!("note: left out {why}");
            }
            if l.more_left_out > 0 {
                eprintln!("note: and {} more files left out", l.more_left_out);
            }
        }
        Err(why) => return fail(EXIT_FAILED, why),
    }
    // Named by its folder, as a folder copied in by hand is (ADR 0398).
    let name = match install_name(source, &src) {
        Ok(n) => n,
        Err(why) => return fail(EXIT_FAILED, why),
    };
    // Copied through checked handles and checked again (data::import),
    // then checked as the theme it will be, inside `place`: a theme that
    // does not pass leaves nothing behind. The copy, not the source, is
    // what is judged and kept (CodeRabbit on #414).
    let copied = place(&dir, &name, &|folder| {
        data::import(&src, folder).map(|_| ())?;
        // The copy's folder is `name`, so it is that theme (ADR 0398).
        let t = Theme::from_folder(folder).map_err(|e| e.to_string())?;
        // One that does not read everywhere is installed and said, and
        // worn with its notice (ADR 0381); refused when system.toml's
        // `theme.strict` is on.
        let issues: Vec<String> = t.check().into_iter().map(|i| i.message).collect();
        if issues.is_empty() {
            Ok(())
        } else if crate::theme_spec::strict() {
            Err(issues.join("\n"))
        } else {
            eprintln!(
                "warning: {}; `simurvan theme check {name}` says every pair",
                simurvan_theme::readability::notice(&t).unwrap_or_else(|| issues.join("\n"))
            );
            Ok(())
        }
    });
    let target = match copied {
        Ok(t) => t,
        Err(code) => return code,
    };
    let over = if simurvan_theme::is_builtin(&name) {
        ", worn over the built-in one of its name"
    } else {
        ""
    };
    match emit(&format!(
        "installed {name} in {}{over}; it is in the Themes room now (SUPER+SHIFT+T), or wear it with `simurvan theme set {name}`\n",
        target.display()
    )) {
        Ok(()) => ExitCode::SUCCESS,
        Err(code) => code,
    }
}

/// `simurvan theme remove <name>`: one's own only, the very source the
/// lookup reads ([`simurvan_theme::own_source`]), taken out of the themes
/// in one rename before it is deleted, so no half theme is ever looked up.
/// When it was the theme being worn, `reapply` puts on what stands behind
/// it now (the built-in or installed one of its name, or the configured
/// fallback).
pub fn remove(name: &str, worn: Option<&str>, reapply: &dyn Fn() -> ExitCode) -> ExitCode {
    if !simurvan_theme::own_name_ok(name) {
        return fail(EXIT_USAGE, format!("`{name}` is not a theme's name"));
    }
    let dir = match own_dir() {
        Ok(d) => d,
        Err(code) => return code,
    };
    // The theme the system ships of its name (ADR 0418), which stands
    // behind one's own.
    let shipped = if simurvan_theme::is_builtin(name) {
        Some(("a", "built-in"))
    } else if simurvan_theme::is_installed_in(&simurvan_theme::Roots::here().share, name) {
        Some(("an", "installed"))
    } else {
        None
    };
    let Some(source) = simurvan_theme::own_source(&dir, name) else {
        return match shipped {
            Some((a, kind)) => fail(
                EXIT_USAGE,
                format!("{name} is {a} {kind} theme; only your own can be removed"),
            ),
            None => fail(EXIT_USAGE, format!("you have no theme called {name}")),
        };
    };
    let (path, folder) = match &source {
        simurvan_theme::OwnSource::Folder(p) => (p, true),
        simurvan_theme::OwnSource::File(p) => (p, false),
    };
    let trash = dir.join(format!(".remove-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&trash);
    let _ = std::fs::remove_file(&trash);
    if let Err(e) = std::fs::rename(path, &trash) {
        return fail(EXIT_IO, format!("{}: {e}", path.display()));
    }
    let gone = if folder {
        std::fs::remove_dir_all(&trash)
    } else {
        std::fs::remove_file(&trash)
    };
    if let Err(e) = gone {
        // Already out of the themes; only the hidden leftover remains.
        eprintln!("warning: {}: {e}", trash.display());
    }
    let back = shipped.map_or_else(String::new, |(_, kind)| {
        format!("; the {kind} one of its name is back")
    });
    if let Err(code) = emit(&format!("removed your {name}{back}\n")) {
        return code;
    }
    if worn.map(simurvan_theme::canonical) == Some(name) {
        return reapply();
    }
    ExitCode::SUCCESS
}

#[cfg(test)]
mod notes_tests {
    #![allow(clippy::expect_used)]
    use super::{change_notes, notes_in};

    /// ADR 0417: a note kept before, the last theme's alone, is read as
    /// that theme's; one per theme is read as it is.
    #[test]
    fn a_note_from_before_is_its_themes() {
        let old = r#"{"theme":"tokyo-night","using":"yours","notice":"n","check":"c"}"#;
        let n = notes_in(Some(old));
        assert_eq!(n.len(), 1);
        assert_eq!(n["tokyo-night"]["using"], "yours");
        let now = r#"{"night":{"theme":"night","using":"yours"},"mire":{"theme":"mire","using":"built-in"}}"#;
        let n = notes_in(Some(now));
        assert_eq!(n.len(), 2);
        assert_eq!(n["mire"]["using"], "built-in");
        assert!(notes_in(Some("not json")).is_empty());
        assert!(notes_in(None).is_empty());
    }

    /// Review on #511: the lock beside the notes is held from the read to
    /// the write, so a second command waits and reads what the first kept;
    /// each theme's note stays, and the last one cleared takes the file.
    #[test]
    fn notes_are_changed_one_command_at_a_time() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("simurvan").join("theme-error.json");
        let lock = crate::layouts::lock_path(&path);
        let held = change_notes(&path, |n| {
            let other = std::fs::OpenOptions::new()
                .write(true)
                .open(&lock)
                .expect("lock file");
            assert!(matches!(
                other.try_lock(),
                Err(std::fs::TryLockError::WouldBlock)
            ));
            n.insert("night".into(), serde_json::json!({"theme": "night"}));
            true
        });
        assert!(held);
        assert!(change_notes(&path, |n| {
            n.insert("mire".into(), serde_json::json!({"theme": "mire"}));
            true
        }));
        let kept = std::fs::read_to_string(&path).expect("kept");
        let n = notes_in(Some(&kept));
        assert_eq!(n.len(), 2, "{kept}");
        assert!(!change_notes(&path, |_| false));
        assert!(change_notes(&path, |n| n.remove("night").is_some()));
        assert!(change_notes(&path, |n| n.remove("mire").is_some()));
        assert!(!path.exists());
    }
}
