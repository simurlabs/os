//! `simurvan theme check` (what it says, and `--fix`), `simurvan theme
//! migrate` and system.toml's `theme.strict` (ADR 0381).

use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE, emit, write_atomic};
use simurvan_theme::readability::{self, Failing};
use simurvan_theme::{COLORS_FILE, THEME_FILE, Theme, manifest, spec};
use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

fn fail(code: u8, why: impl std::fmt::Display) -> ExitCode {
    eprintln!("error: {why}");
    ExitCode::from(code)
}

/// system.toml's `theme.strict` (ADR 0381): a theme of one's own that
/// fails the check is not worn, the built-in one of its name is. Off when
/// there is no system.toml or it does not read (the theme is then worn,
/// with its notice, as by default).
pub fn strict() -> bool {
    simurvan_config::default_path()
        .filter(|p| p.exists())
        .and_then(|p| simurvan_config::load(&p).ok())
        .is_some_and(|l| l.config.theme.strict)
}

/// The words a failing pair is said in, with its fix.
fn pair_lines(f: &Failing) -> String {
    let mut s = format!(
        "  {}: {:.2}:1, needs {}:1; drawn in {}\n",
        f.role_pair(),
        f.ratio,
        f.need,
        f.where_drawn()
    );
    match f.fix {
        Some(fix) => {
            let _ = writeln!(
                s,
                "    fix: {} {} -> {} reaches {}:1 (lightness only)",
                fix.slot.key(),
                fix.from,
                fix.to,
                f.need
            );
        }
        None => s.push_str("    no single colour of the theme's can fix it in lightness alone\n"),
    }
    s
}

/// What `theme check` says about a theme's colours (ADR 0381): `ok`, with
/// the high-readability badge when it has it; else every role pair below
/// 4.5:1, where it is drawn, its ratio and the nearest lightness-only fix,
/// then the other rules it breaks. Whether it passes.
pub fn said(t: &Theme) -> (String, bool) {
    let failing = readability::failing(t);
    let rules = t.rule_issues();
    let mut s = String::new();
    if !failing.is_empty() {
        let n = failing.len();
        let _ = writeln!(
            s,
            "{}: {n} {} below {}:1 (`simurvan theme check --fix {}` writes the fixes)",
            t.name,
            if n == 1 { "pair" } else { "pairs" },
            simurvan_theme::MIN_TEXT_CONTRAST,
            t.name
        );
        for f in &failing {
            s.push_str(&pair_lines(f));
        }
    }
    for i in &rules {
        s.push_str(&i.message);
        s.push('\n');
    }
    (s, t.check().is_empty())
}

/// The badge after `ok` (ADR 0381): body text at 7:1 on every ground.
pub fn badge(t: &Theme) -> &'static str {
    if readability::high_readability(t) {
        ", high readability"
    } else {
        ""
    }
}

/// Said on stderr: that a file from before is read as it is; with
/// `verbose`, seeds that do nothing (TH-6, TH-10) as hints. A seed that
/// changes nothing is harmless, so it is no warning (ADR 0399).
pub fn warnings(t: &Theme, verbose: bool) {
    if verbose {
        for w in readability::seed_warnings(t) {
            eprintln!("hint: {w}");
        }
    }
    if t.spec.is_none() && t.dir.is_some() {
        let file = t.source.as_deref().and_then(Path::file_name).map_or_else(
            || COLORS_FILE.to_owned(),
            |f| f.to_string_lossy().into_owned(),
        );
        eprintln!(
            "note: {}: {file} still reads; `simurvan theme migrate {}` writes it as theme.toml (docs/THEME-SPEC.md)",
            t.name, t.name
        );
    }
}

/// The folder a theme argument names: a folder, or the file in one; else
/// one's own theme folder by name.
fn folder_of(arg: &str) -> Option<PathBuf> {
    let p = Path::new(arg);
    if p.is_dir() {
        return Some(p.to_path_buf());
    }
    let named_file = p
        .file_name()
        .is_some_and(|f| f == THEME_FILE || f == COLORS_FILE || f == manifest::MANIFEST_FILE);
    if named_file && p.is_file() {
        return p
            .parent()
            .map(|d| {
                if d.as_os_str().is_empty() {
                    Path::new(".")
                } else {
                    d
                }
            })
            .map(Path::to_path_buf);
    }
    if arg.contains('/') {
        return None;
    }
    let dir = simurvan_theme::own_dir()?;
    match simurvan_theme::own_source(&dir, simurvan_theme::canonical(arg))? {
        simurvan_theme::OwnSource::Folder(f) => Some(f),
        simurvan_theme::OwnSource::File(_) => None,
    }
}

/// `simurvan theme check --fix <name | folder>` (ADR 0381): the nearest
/// lightness-only fix of each failing colour written into the theme's
/// own `theme.toml`, its comments and order kept, atomically; again
/// until nothing more can be fixed, then reported by `check`, which is
/// `theme check` itself, films included. With `dry_run`, the new file is
/// printed and nothing is written.
pub fn fix(arg: &str, dry_run: bool, check: &dyn Fn(&str) -> ExitCode) -> ExitCode {
    let Some(folder) = folder_of(arg) else {
        return fail(
            EXIT_USAGE,
            format!("--fix writes into a theme folder of your own; `{arg}` is none"),
        );
    };
    let file = folder.join(THEME_FILE);
    if !std::fs::symlink_metadata(&file).is_ok_and(|m| m.is_file()) {
        return fail(
            EXIT_USAGE,
            format!(
                "--fix writes only into a theme.toml, and {} has none; `simurvan theme migrate {arg}` writes one",
                folder.display()
            ),
        );
    }
    let text = match simurvan_theme::read_small(&file) {
        Ok(t) => t,
        Err(e) => return fail(EXIT_FAILED, e),
    };
    let mut now = text.clone();
    let mut changed: Vec<(readability::Slot, simurvan_theme::Rgb, simurvan_theme::Rgb)> =
        Vec::new();
    for _ in 0..12 {
        let t = match spec::parse(&now) {
            Ok(t) => t,
            Err(why) => return fail(EXIT_FAILED, format!("{}: {why}", file.display())),
        };
        let fixes = readability::fixes(&t);
        if fixes.is_empty() {
            break;
        }
        let values: Vec<_> = fixes.iter().map(|f| (f.slot, f.to)).collect();
        now = match spec::with_values(&now, &values, &t.terminal.ansi) {
            Ok(n) => n,
            Err(why) => return fail(EXIT_FAILED, format!("{}: {why}", file.display())),
        };
        for f in fixes {
            match changed.iter_mut().find(|c| c.0 == f.slot) {
                Some(c) => c.2 = f.to,
                None => changed.push((f.slot, f.from, f.to)),
            }
        }
    }
    if dry_run {
        return emit(&now).map_or_else(|c| c, |()| ExitCode::SUCCESS);
    }
    let mut out = String::new();
    if now == text {
        let _ = writeln!(out, "{}: nothing to fix", file.display());
    } else {
        if let Err(e) = write_atomic(&file, now.as_bytes(), false) {
            return fail(EXIT_IO, format!("could not write {}: {e}", file.display()));
        }
        for (slot, from, to) in &changed {
            let _ = writeln!(out, "fixed {}: {from} -> {to}", slot.key());
        }
        let _ = writeln!(out, "wrote {}", file.display());
    }
    if let Err(code) = emit(&out) {
        return code;
    }
    // Then checked as `theme check` checks it, films and all (ADR 0357):
    // one checker, so a fixed theme is never `ok` with a broken film.
    check(&folder.to_string_lossy())
}

/// `simurvan theme migrate <name | folder>` (ADR 0381): the theme's
/// `colors.toml` or `theme.json` written again as `theme.toml` beside it,
/// atomically, only once it is proven to render all nineteen app files
/// byte for byte as the old one does. The old file is left; the new one
/// is read in its place. A built-in theme, or `dry_run`, prints it.
pub fn migrate(arg: &str, dry_run: bool) -> ExitCode {
    let folder = folder_of(arg);
    let (old, src) = if let Some(f) = &folder {
        match Theme::from_folder(f) {
            Ok(t) => {
                let src = if t.manifest.is_none() {
                    t.source
                        .as_deref()
                        .and_then(|p| simurvan_theme::read_small(p).ok())
                } else {
                    None
                };
                (t, src)
            }
            Err(e) => return fail(EXIT_FAILED, e),
        }
    } else {
        let name = simurvan_theme::canonical(arg);
        if simurvan_theme::own_dir()
            .and_then(|d| simurvan_theme::own_source(&d, name))
            .is_some()
        {
            return fail(
                EXIT_USAGE,
                format!(
                    "your {name} is a single file; move it into a folder, {name}/colors.toml, then migrate it"
                ),
            );
        }
        match simurvan_theme::builtin(name) {
            Some(Ok(mut t)) => {
                if !dry_run {
                    return fail(
                        EXIT_USAGE,
                        format!(
                            "{name} is a built-in theme; `simurvan theme migrate {name} --dry-run` prints it as theme.toml"
                        ),
                    );
                }
                let src = simurvan_theme::BUILTIN
                    .iter()
                    .find(|(n, _)| *n == name)
                    .map(|(_, s)| (*s).to_owned());
                t.manifest =
                    simurvan_theme::background::builtin_manifest_in(None, name).map(Box::new);
                (t, src)
            }
            Some(Err(e)) => return fail(EXIT_FAILED, e),
            None => {
                return fail(
                    EXIT_USAGE,
                    format!("no theme `{arg}`: a theme folder, or one of your own by name"),
                );
            }
        }
    };
    if old.spec.is_some() {
        return emit(&format!("{}: theme.toml already\n", old.name))
            .map_or_else(|c| c, |()| ExitCode::SUCCESS);
    }
    let text = match spec::migrate(&old, src.as_deref()) {
        Ok(t) => t,
        Err(why) => return fail(EXIT_FAILED, why),
    };
    // Proven before anything is written: the same nineteen files.
    let mut new = match spec::parse(&text) {
        Ok(t) => t,
        Err(why) => return fail(EXIT_FAILED, why),
    };
    new.dir.clone_from(&old.dir);
    new.pictures.clone_from(&old.pictures);
    new.preview.clone_from(&old.preview);
    new.overrides.clone_from(&old.overrides);
    if let Some(target) = spec::first_difference(&old, &new) {
        return fail(
            EXIT_FAILED,
            format!(
                "{}: the theme.toml would render {} differently; nothing written",
                old.name,
                target.name()
            ),
        );
    }
    let Some(folder) = folder.filter(|_| !dry_run) else {
        return emit(&text).map_or_else(|c| c, |()| ExitCode::SUCCESS);
    };
    let file = folder.join(THEME_FILE);
    if let Err(e) = write_atomic(&file, text.as_bytes(), false) {
        return fail(EXIT_IO, format!("could not write {}: {e}", file.display()));
    }
    let was = old
        .source
        .as_deref()
        .and_then(Path::file_name)
        .map(|f| f.to_string_lossy().into_owned())
        .unwrap_or_default();
    emit(&format!(
        "wrote {}; it is read in place of {was}, which you may now remove. Every app's file is the same as before.\n",
        file.display()
    ))
    .map_or_else(|c| c, |()| ExitCode::SUCCESS)
}
