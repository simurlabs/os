//! `simurvan theme set | install | remove | new --from-seed/--from-image`
//! and the fallback note (ADR 0354).

use crate::appearance_panel::{self, Change, Choice};
use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE, emit, write_atomic};
use simurvan_theme::manifest::{self, MANIFEST_FILE};
use simurvan_theme::{COLORS_FILE, Rgb, Theme, Variant, generate, install as data};
use std::io::{self, BufRead as _, BufReader, Read as _, Write};
use std::path::{Path, PathBuf};
use std::process::{ChildStdout, Command, ExitCode, Stdio};

/// Where the reason a theme of one's own was not worn is kept, for the
/// shell to show: `$XDG_STATE_HOME/simurvan/theme-error.json`.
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

/// Say, and keep for the shell, why one's own `name` gave way to the
/// built-in one; with no reason, clear a note about `name`. The note is
/// about the theme, so an earlier name is kept and cleared as its name
/// now (review on #414). The warning is always said; only keeping it
/// needs a state location.
pub fn note_fallback(name: &str, why: Option<&str>) {
    let name = simurvan_theme::canonical(name);
    if let Some(why) = why {
        eprintln!("warning: your theme {name} is not used, the built-in {name} is:\n{why}");
    }
    let Some(path) = state_file() else {
        return;
    };
    let Some(why) = why else {
        let about_it = std::fs::read_to_string(&path)
            .ok()
            .and_then(|t| serde_json::from_str::<serde_json::Value>(&t).ok())
            .is_some_and(|v| v["theme"] == name);
        if about_it {
            let _ = std::fs::remove_file(&path);
        }
        return;
    };
    let text = serde_json::json!({
        "theme": name,
        "using": "built-in",
        "error": why,
        "check": format!("simurvan theme check {name}"),
    })
    .to_string()
        + "\n";
    if let Some(dir) = path.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    if let Err(e) = write_atomic(&path, text.as_bytes(), false) {
        eprintln!("warning: {}: {e}", path.display());
    }
}

/// `simurvan theme set <name>`: kept as the Appearance choice and worn now.
pub fn set(name: &str, apply: &dyn Fn(&str, &Choice) -> ExitCode) -> ExitCode {
    match simurvan_theme::resolve(name) {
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
    if let Err(e) = m.to_theme() {
        return fail(EXIT_FAILED, manifest::joined(&e));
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

/// The name a theme folder gives itself, read before anything is copied.
fn name_in(src: &Path) -> Result<String, String> {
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

struct GitFile {
    path: PathBuf,
    object: String,
    size: u64,
    executable: bool,
}

/// Consume Git output with a caller-supplied bound, reaping Git even on rejection.
fn read_git<T>(
    repo: &Path,
    args: &[&str],
    read: impl FnOnce(ChildStdout) -> Result<T, String>,
) -> Result<T, String> {
    let mut child = Command::new("git")
        .arg("--git-dir")
        .arg(repo)
        .args(args)
        .stdout(Stdio::piped())
        .spawn()
        .map_err(|e| format!("git {}: {e}", args[0]))?;
    let result = child
        .stdout
        .take()
        .ok_or_else(|| "could not read git output".to_owned())
        .and_then(read);
    if result.is_err() {
        let _ = child.kill();
    }
    let status = child.wait();
    let value = result?;
    if !status.is_ok_and(|s| s.success()) {
        return Err(format!("git {} failed", args[0]));
    }
    Ok(value)
}

fn git_files(repo: &Path) -> Result<Vec<GitFile>, String> {
    // Include directories in the walk so repeated subtrees also consume
    // the listing budget. Allow all parent paths of every permitted file,
    // plus the two Git metadata files we discard.
    const MAX_ENTRIES: usize = data::MAX_FILES * manifest::MAX_VIDEO_PATH + 2;
    const MAX_RECORD: u64 = manifest::MAX_VIDEO_PATH as u64 + 128;
    read_git(repo, &["ls-tree", "-rtlz", "HEAD", "--"], |stdout| {
        let mut input = BufReader::new(stdout);
        let mut record = Vec::new();
        let mut files = Vec::new();
        for index in 0..=MAX_ENTRIES {
            record.clear();
            if input
                .by_ref()
                .take(MAX_RECORD)
                .read_until(0, &mut record)
                .map_err(|e| format!("reading git tree: {e}"))?
                == 0
            {
                break;
            }
            if index == MAX_ENTRIES {
                return Err("too many entries in git theme tree".into());
            }
            let Some(bytes) = record.strip_suffix(&[0]) else {
                return Err("invalid or oversized git tree entry".into());
            };
            let line = std::str::from_utf8(bytes).map_err(|_| "non-UTF-8 git tree entry")?;
            let (info, path) = line.split_once('\t').ok_or("invalid git tree entry")?;
            if path.len() > manifest::MAX_VIDEO_PATH
                || path.split('/').any(|part| {
                    matches!(part, "" | "." | "..") || part.eq_ignore_ascii_case(".git")
                })
            {
                return Err(format!("{path:?}: refused: invalid theme path"));
            }
            let fields: Vec<_> = info.split_ascii_whitespace().collect();
            match fields.as_slice() {
                ["040000", "tree", _, "-"] => {}
                ["120000", "blob", _, _] => {
                    return Err(format!("{path:?}: refused: a symbolic link"));
                }
                [mode @ ("100644" | "100755"), "blob", object, size] => {
                    if matches!(path, ".gitignore" | ".gitattributes") {
                        continue;
                    }
                    if files.len() == data::MAX_FILES {
                        return Err(format!("holds more than {} files", data::MAX_FILES));
                    }
                    files.push(GitFile {
                        path: PathBuf::from(path),
                        object: (*object).to_owned(),
                        size: size.parse().map_err(|_| "invalid git blob size")?,
                        executable: *mode == "100755",
                    });
                }
                _ => return Err(format!("{path:?}: refused: not a regular file")),
            }
        }
        Ok(files)
    })
}

fn read_blob(repo: &Path, file: &GitFile, out: &mut impl Write) -> Result<(), String> {
    read_git(repo, &["cat-file", "blob", &file.object], |mut input| {
        let n = io::copy(&mut input.by_ref().take(file.size), out)
            .map_err(|e| format!("{}: {e}", file.path.display()))?;
        if n != file.size || input.read(&mut [0]).map_err(|e| e.to_string())? != 0 {
            return Err(format!("{}: git blob size changed", file.path.display()));
        }
        Ok(())
    })
}

fn materialize_theme(repo: &Path, into: &Path) -> Result<(), String> {
    let files = git_files(repo)?;
    let mut named = Vec::new();
    if let Some(file) = files.iter().find(|f| f.path == Path::new(MANIFEST_FILE)) {
        data::check_file(&file.path, file.executable, file.size, &[])?;
        let mut buf = Vec::new();
        read_blob(repo, file, &mut buf)?;
        if let Ok(text) = std::str::from_utf8(&buf) {
            named = data::named_films_in_manifest(text);
        }
    } else if !files.iter().any(|f| f.path == Path::new(COLORS_FILE)) {
        return Err(format!("holds neither {MANIFEST_FILE} nor {COLORS_FILE}"));
    }
    // Check the expanded size at each path, including repeated blob IDs.
    // Together with the count limit this bounds every write to the theme tree.
    for file in &files {
        data::check_file(&file.path, file.executable, file.size, &named)?;
    }
    std::fs::create_dir(into).map_err(|e| e.to_string())?;
    for file in &files {
        let target = into.join(&file.path);
        let parent = target.parent().ok_or("missing theme directory")?;
        std::fs::create_dir_all(parent).map_err(|e| format!("{}: {e}", parent.display()))?;
        let mut out =
            std::fs::File::create_new(&target).map_err(|e| format!("{}: {e}", target.display()))?;
        read_blob(repo, file, &mut out)?;
    }
    Ok(())
}

/// The folder to install from: `source` itself, or checked files from a
/// shallow Git fetch. Never check out the remote tree or run its filters.
fn fetched(source: &str, staging: &Path) -> Result<PathBuf, ExitCode> {
    if source.starts_with("https://") || source.starts_with("file://") {
        let repo = staging.join("objects.git");
        let ok = Command::new("git")
            .args([
                "clone",
                "--quiet",
                "--bare",
                "--no-local",
                "--depth",
                "1",
                "--no-tags",
                "--",
                source,
            ])
            .arg(&repo)
            .env("GIT_TERMINAL_PROMPT", "0")
            .status()
            .is_ok_and(|s| s.success());
        if !ok {
            return Err(fail(
                EXIT_FAILED,
                format!("could not fetch {source} with git"),
            ));
        }
        let into = staging.join("fetched");
        materialize_theme(&repo, &into).map_err(|why| fail(EXIT_FAILED, why))?;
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
    // A first look, to name the theme and refuse early; the copy below is
    // checked again as it is made.
    if let Err(why) = data::check_tree(&src) {
        return fail(EXIT_FAILED, why);
    }
    let name = match name_in(&src) {
        Ok(n) => n,
        Err(why) => return fail(EXIT_FAILED, why),
    };
    if !simurvan_theme::own_name_ok(&name) {
        return fail(EXIT_FAILED, format!("`{name}` cannot be a theme's name"));
    }
    // Copied through checked handles and checked again (data::import),
    // then checked as the theme it will be, inside `place`: a theme that
    // does not pass leaves nothing behind. The copy, not the source, is
    // what is judged and kept (CodeRabbit on #414).
    let copied = place(&dir, &name, &|folder| {
        data::import(&src, folder)?;
        let t = Theme::from_folder(folder).map_err(|e| e.to_string())?;
        if t.name != name {
            return Err(format!("the copy names itself {}, not {name}", t.name));
        }
        let issues: Vec<String> = t.check().into_iter().map(|i| i.message).collect();
        if issues.is_empty() {
            Ok(())
        } else {
            Err(issues.join("\n"))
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
        "installed {name} in {}{over}; wear it with `simurvan theme set {name}`\n",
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
/// it now (the built-in of its name, or the configured fallback).
pub fn remove(name: &str, worn: Option<&str>, reapply: &dyn Fn() -> ExitCode) -> ExitCode {
    if !simurvan_theme::own_name_ok(name) {
        return fail(EXIT_USAGE, format!("`{name}` is not a theme's name"));
    }
    let dir = match own_dir() {
        Ok(d) => d,
        Err(code) => return code,
    };
    let Some(source) = simurvan_theme::own_source(&dir, name) else {
        if simurvan_theme::is_builtin(name) {
            return fail(
                EXIT_USAGE,
                format!("{name} is a built-in theme; only your own can be removed"),
            );
        }
        return fail(EXIT_USAGE, format!("you have no theme called {name}"));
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
    let back = if simurvan_theme::is_builtin(name) {
        "; the built-in one of its name is back"
    } else {
        ""
    };
    if let Err(code) = emit(&format!("removed your {name}{back}\n")) {
        return code;
    }
    if worn.map(simurvan_theme::canonical) == Some(name) {
        return reapply();
    }
    ExitCode::SUCCESS
}
