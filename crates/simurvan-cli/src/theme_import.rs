//! Community themes (ADR 0420): `simurvan theme catalog`, `theme install
//! <slug>` and `theme update`.
//!
//! The reading and converting is the theme crate's (`simurvan_theme::import`);
//! this is the fetching and writing around it. The network is touched only
//! here, only when a person runs one of these (the menu's "More themes"
//! runs `theme catalog`), politely: the catalog is kept on disk and asked
//! again with its `ETag` at most once an hour, previews once ever, at most
//! four downloads at a time, with a User-Agent that names Simurvan. On any
//! failure the copy on disk is used.
//!
//! A theme is fetched from its author's repository at the commit the
//! catalog checked, with git (which verifies every object against its
//! id), without a checkout: its file list is read, decided by
//! `import::plan`, and only the blobs it takes are read, each under its
//! size cap. The converted theme is staged beside one's own themes and
//! published by one rename: a normal folder of one's own, with its origin
//! in `.import/`.

use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE, emit};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use simurvan_theme::import::catalog::{self, Catalog, Entry, Sort};
use simurvan_theme::import::plan::{self, Kind};
use simurvan_theme::import::{
    self, Contrast, ORIGIN_DIR, ORIGIN_FILE, Origin, REPORT_FILE, brand, palette, source,
};
use simurvan_theme::{Roots, Variant};
use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::io::Write as _;
use std::os::unix::fs::OpenOptionsExt as _;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Stdio};

/// How long the catalog on disk is taken as it is before it is asked again.
const FRESH_SECS: u64 = 3600;
/// The most downloads at once (previews).
const AT_ONCE: usize = 4;

fn fail(code: u8, why: impl std::fmt::Display) -> ExitCode {
    eprintln!("error: {why}");
    ExitCode::from(code)
}

/// The catalog's address: `SIMURVAN_THEME_CATALOG_URL`, else the registry's.
pub(crate) fn base() -> String {
    std::env::var("SIMURVAN_THEME_CATALOG_URL")
        .ok()
        .filter(|u| u.starts_with("https://") || u.starts_with("file://"))
        .map_or_else(source::catalog_base, |u| u.trim_end_matches('/').to_owned())
}

/// `$XDG_CACHE_HOME/simurvan/theme-catalog`, else `~/.cache/...`.
fn cache_dir() -> Option<PathBuf> {
    let env = |k: &str| std::env::var_os(k).map(PathBuf::from);
    env("XDG_CACHE_HOME")
        .filter(|p| p.is_absolute())
        .or_else(|| {
            env("HOME")
                .filter(|h| h.is_absolute())
                .map(|h| h.join(".cache"))
        })
        .map(|c| c.join("simurvan").join("theme-catalog"))
}

fn user_agent() -> String {
    format!(
        "Simurvan/{} (+https://github.com/simurlabs/os)",
        env!("CARGO_PKG_VERSION")
    )
}

/// Downloads `url` to `dest` (through a temporary file, renamed), asking
/// with the `ETag` kept beside it; `Ok(false)` when the server says the
/// copy on disk is current. What came is put in place, and its `ETag`
/// kept, only when `accept` takes it; else the copy on disk and its `ETag`
/// stay as they were.
fn download(
    url: &str,
    dest: &Path,
    max_bytes: u64,
    accept: &dyn Fn(&Path) -> bool,
) -> Result<bool, String> {
    let tmp = dest.with_extension(format!("part-{}", std::process::id()));
    let etag = dest.with_extension("etag");
    let etag_new = dest.with_extension(format!("etag-part-{}", std::process::id()));
    let mut cmd = Command::new("curl");
    cmd.args([
        "-fsSL",
        "--compressed",
        "--proto",
        "=https,file",
        "--connect-timeout",
        "5",
    ])
    .args(["--max-time", "60", "--max-filesize", &max_bytes.to_string()])
    .args(["-A", &user_agent(), "-w", "%{http_code}", "-o"])
    .arg(&tmp);
    if dest.is_file() && etag.is_file() {
        cmd.arg("--etag-compare").arg(&etag);
    }
    cmd.arg("--etag-save").arg(&etag_new).arg("--").arg(url);
    let out = cmd
        .stdin(Stdio::null())
        .output()
        .map_err(|e| format!("curl: {e}"))?;
    let code = String::from_utf8_lossy(&out.stdout).trim().to_owned();
    let drop_parts = || {
        let _ = std::fs::remove_file(&tmp);
        let _ = std::fs::remove_file(&etag_new);
    };
    if !out.status.success() {
        drop_parts();
        return Err(format!("could not reach {url} ({code})"));
    }
    if code == "304" {
        drop_parts();
        return Ok(false);
    }
    if !accept(&tmp) {
        drop_parts();
        return Err(format!("{url} did not answer with what it should"));
    }
    std::fs::rename(&tmp, dest).map_err(|e| format!("{}: {e}", dest.display()))?;
    if etag_new.is_file() {
        let _ = std::fs::rename(&etag_new, &etag);
    }
    Ok(true)
}

fn age_secs(p: &Path) -> Option<u64> {
    let m = std::fs::metadata(p).ok()?.modified().ok()?;
    m.elapsed().ok().map(|d| d.as_secs())
}

/// The catalog: the copy on disk, asked again first when `online` and it is
/// over an hour old. Whether what is returned is the copy on disk because
/// the catalog could not be reached.
fn load(online: bool) -> Result<(Catalog, bool), String> {
    let dir = cache_dir().ok_or("no HOME or XDG_CACHE_HOME to keep the catalog in")?;
    load_in(&dir, &base(), online)
}

/// [`load`] kept in `dir`, from the catalog at `base` (tests).
fn load_in(dir: &Path, base: &str, online: bool) -> Result<(Catalog, bool), String> {
    let dir = dir.to_path_buf();
    std::fs::create_dir_all(&dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    let file = dir.join("catalog.json");
    let mut unreachable = false;
    if online && age_secs(&file).is_none_or(|a| a > FRESH_SECS) {
        // Only a catalog that reads replaces the copy kept (review on #517).
        let reads =
            |p: &Path| std::fs::read_to_string(p).is_ok_and(|t| catalog::parse(&t, base).is_ok());
        match download(
            &format!("{base}/catalog.json"),
            &file,
            64 * 1024 * 1024,
            &reads,
        ) {
            Ok(_) => {
                // Touched, so the hour starts again after a 304 too.
                let _ = std::fs::File::options()
                    .append(true)
                    .open(&file)
                    .and_then(|f| f.set_modified(std::time::SystemTime::now()));
            }
            Err(e) => {
                eprintln!("note: {e}; using the copy kept on disk");
                unreachable = true;
            }
        }
    }
    let text = std::fs::read_to_string(&file)
        .map_err(|_| "the catalog cannot be reached and no copy is kept yet".to_owned())?;
    let c = catalog::parse(&text, base).map_err(|e| e.to_string())?;
    // The slugs listed now, one per line, for the switcher's "no longer
    // listed" (read on every list, so small).
    let slugs = c.entries.iter().fold(String::new(), |mut s, e| {
        let _ = writeln!(s, "{}", e.slug);
        s
    });
    let _ = crate::write_atomic(&dir.join("listed.txt"), slugs.as_bytes(), false);
    Ok((c, unreachable))
}

/// Whether `slug` is in the catalog last fetched; `None` when none was.
pub(crate) fn listed(slug: &str) -> Option<bool> {
    let text = std::fs::read_to_string(cache_dir()?.join("listed.txt")).ok()?;
    Some(text.lines().any(|l| l == slug))
}

/// A name a shipped theme has, which an import never takes.
fn taken(roots: &Roots) -> impl Fn(&str) -> bool + '_ {
    move |n: &str| roots.ships(n) || simurvan_theme::RENAMED.iter().any(|(old, _)| *old == n)
}

fn badge(c: &Contrast) -> &'static str {
    match c {
        Contrast::Reads => "readable",
        Contrast::Lifted { .. } => "auto-fixed",
        Contrast::Short { .. } => "warn",
    }
}

/// The preview `url` in the cache, when kept (its address holds the commit,
/// so a kept one is never asked again).
fn preview_path(url: &str) -> Option<PathBuf> {
    preview_path_in(&cache_dir()?, url)
}

/// [`preview_path`] under the cache `cache` (tests).
fn preview_path_in(cache: &Path, url: &str) -> Option<PathBuf> {
    let rest = url.split_once("/previews/")?.1;
    // Only plain parts: an empty one (a doubled slash would make the rest
    // absolute and `join` drop the cache), `.` or `..` are refused, so the
    // path is always inside the cache (review on #517).
    let rel = Path::new(rest);
    let plain = rest
        .split('/')
        .all(|p| !p.is_empty() && p != "." && p != "..")
        && rel
            .components()
            .all(|c| matches!(c, std::path::Component::Normal(_)));
    plain.then(|| cache.join("previews").join(rel))
}

/// Downloads the previews not kept yet, at most [`AT_ONCE`] at a time.
fn fetch_previews(urls: &[String]) {
    let wanted: Vec<(String, PathBuf)> = urls
        .iter()
        .filter_map(|u| preview_path(u).map(|p| (u.clone(), p)))
        .filter(|(_, p)| !p.is_file())
        .collect();
    for chunk in wanted.chunks(AT_ONCE) {
        std::thread::scope(|s| {
            for (url, path) in chunk {
                s.spawn(move || {
                    if let Some(d) = path.parent() {
                        let _ = std::fs::create_dir_all(d);
                    }
                    if let Err(e) = download(url, path, 8 * 1024 * 1024, &|_| true) {
                        eprintln!("note: {e}");
                    }
                });
            }
        });
    }
}

/// How `theme catalog` is asked.
#[derive(Debug, Clone)]
pub(crate) struct Ask {
    pub query: String,
    pub mode: Option<Variant>,
    pub sort: Sort,
    pub offset: usize,
    pub limit: usize,
    pub offline: bool,
    pub previews: bool,
}

fn entry_json(e: &Entry, installed: Option<&String>, c: Option<&Contrast>) -> Value {
    let hex = |k: &str| e.palette.get(k).map(|c| c.to_string());
    let kept = |u: &Option<String>| {
        u.as_deref()
            .and_then(preview_path)
            .filter(|p| p.is_file())
            .map(|p| p.display().to_string())
    };
    json!({
        "slug": e.slug,
        "title": e.title,
        "artist": e.artist,
        "artist_url": e.artist_url,
        "repo": e.repo,
        "license": e.license,
        "license_shown": e.license.clone().unwrap_or_else(|| source::NO_LICENCE.to_owned()),
        "source": source::SOURCE,
        "mode": match e.mode { Variant::Dark => "dark", Variant::Light => "light" },
        "hue": e.hue,
        "tags": e.tags,
        "stars": e.stars,
        "added": e.added,
        "pictures": e.pictures,
        "still_pictures": e.still_pictures,
        "has_film": e.has_film,
        "megabytes": (e.bytes.div_ceil(1024 * 1024)),
        "thumb_url": e.thumb,
        "preview_url": e.preview,
        "thumb": kept(&e.thumb),
        "preview": kept(&e.preview),
        "colors": {
            "base": hex("background"), "text": hex("foreground"),
            "accent": hex("accent").or_else(|| hex("blue")),
            "red": hex("red"), "green": hex("green"), "yellow": hex("yellow"),
            "blue": hex("blue"), "magenta": hex("magenta"), "cyan": hex("cyan"),
        },
        "badge": c.map(badge),
        "installed": installed,
    })
}

/// `simurvan theme catalog --json`: a page of the catalog, searched,
/// filtered and sorted, each entry with its readability badge and its
/// previews as kept on disk. Only what is asked is fetched.
pub(crate) fn catalog_cmd(ask: &Ask) -> ExitCode {
    let (c, stale) = match load(!ask.offline) {
        Ok(x) => x,
        Err(e) => return fail(EXIT_FAILED, e),
    };
    let roots = Roots::here();
    let taken = taken(&roots);
    let installed = installed_by_slug(&roots);
    let found = catalog::search(&c.entries, &ask.query, ask.mode, ask.sort);
    let total = found.len();
    let page: Vec<&Entry> = found.into_iter().skip(ask.offset).take(ask.limit).collect();
    if ask.previews && !ask.offline {
        let urls: Vec<String> = page.iter().filter_map(|e| e.thumb.clone()).collect();
        fetch_previews(&urls);
    }
    let entries: Vec<Value> = page
        .iter()
        .map(|e| {
            let c = e.contrast(&taken).ok();
            entry_json(
                e,
                installed.get(&e.slug).and_then(|v| v.first()),
                c.as_ref(),
            )
        })
        .collect();
    let out = json!({
        "label": source::LABEL,
        "source": source::SOURCE,
        "total": total,
        "offset": ask.offset,
        "stale": stale,
        "left_out": c.left_out,
        "entries": entries,
    });
    match emit(&format!("{out}\n")) {
        Ok(()) => ExitCode::SUCCESS,
        Err(code) => code,
    }
}

/// `simurvan theme catalog --preview <slug>`: the 1200 px preview of one
/// entry, fetched once and kept; prints its path.
pub(crate) fn preview_cmd(slug: &str, offline: bool) -> ExitCode {
    let (c, _) = match load(!offline) {
        Ok(x) => x,
        Err(e) => return fail(EXIT_FAILED, e),
    };
    let Some(url) = c
        .entries
        .iter()
        .find(|e| e.slug == slug)
        .and_then(|e| e.preview.clone())
    else {
        return fail(EXIT_USAGE, format!("{slug} is not in the catalog"));
    };
    if !offline {
        fetch_previews(std::slice::from_ref(&url));
    }
    match preview_path(&url).filter(|p| p.is_file()) {
        Some(p) => match emit(&format!("{}\n", p.display())) {
            Ok(()) => ExitCode::SUCCESS,
            Err(code) => code,
        },
        None => fail(EXIT_FAILED, "the preview could not be fetched"),
    }
}

/// Imported themes by slug: each one's folder names (two for two modes).
fn installed_by_slug(roots: &Roots) -> BTreeMap<String, Vec<String>> {
    let mut out: BTreeMap<String, Vec<String>> = BTreeMap::new();
    if let Some(own) = &roots.own {
        for n in simurvan_theme::own_names_in(own) {
            if let Some(o) = import::origin_of(&own.join(&n)) {
                out.entry(o.slug).or_default().push(n);
            }
        }
    }
    out
}

/// A git in `dir`, asking nothing and following nothing but https (and
/// `file://` for tests).
/// What every git run here is told.
const GIT_CONFIG: [&str; 8] = [
    "-c",
    "protocol.allow=never",
    "-c",
    "protocol.https.allow=always",
    "-c",
    "protocol.file.allow=always",
    "-c",
    "core.hooksPath=/dev/null",
];

fn git(dir: &Path) -> Command {
    let mut c = Command::new("git");
    c.arg("-C")
        .arg(dir)
        .args(GIT_CONFIG)
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_ASKPASS", "true")
        .stdin(Stdio::null());
    c
}

fn run(mut c: Command, what: &str) -> Result<Vec<u8>, String> {
    let out = c.output().map_err(|e| format!("git: {e}"))?;
    if out.status.success() {
        Ok(out.stdout)
    } else {
        Err(format!(
            "{what}: {}",
            String::from_utf8_lossy(&out.stderr).trim()
        ))
    }
}

/// One file of the tree: its entry and blob id; `sized` once its blob is
/// fetched and `entry.size` is its real size (0 until then).
struct Blob {
    entry: plan::Entry,
    id: String,
    sized: bool,
}

/// The repository at `commit`, fetched with no blobs into `work`: its
/// tree, every path with its kind and blob id. Its sizes are not asked:
/// git would fetch every blob to give them (review on #517); [`fetch`]
/// fetches only the files the plan may take.
fn tree(work: &Path, repo: &str, commit: &str) -> Result<Vec<Blob>, String> {
    std::fs::create_dir_all(work).map_err(|e| e.to_string())?;
    run(
        {
            let mut c = git(work);
            c.args(["init", "-q"]);
            c
        },
        "git init",
    )?;
    run(
        {
            let mut c = git(work);
            c.args(["remote", "add", "origin", "--", repo]);
            c
        },
        "git remote",
    )?;
    run(
        {
            let mut c = git(work);
            c.args([
                "fetch",
                "-q",
                "--depth",
                "1",
                "--no-tags",
                "--filter=blob:none",
                "origin",
                commit,
            ]);
            c
        },
        "could not fetch the theme",
    )?;
    let out = run(
        {
            let mut c = git(work);
            c.args(["ls-tree", "-r", "-z", commit])
                .env("GIT_NO_LAZY_FETCH", "1");
            c
        },
        "git ls-tree",
    )?;
    let mut blobs = Vec::new();
    for rec in out.split(|b| *b == 0).filter(|r| !r.is_empty()) {
        let rec = String::from_utf8_lossy(rec);
        let (meta, path) = rec.split_once('\t').ok_or("git ls-tree: an odd line")?;
        let mut it = meta.split_whitespace();
        let (mode, _ty, id) = (
            it.next().unwrap_or_default(),
            it.next().unwrap_or_default(),
            it.next().unwrap_or_default(),
        );
        let kind = match mode {
            "100644" => Kind::File { exec: false },
            "100755" => Kind::File { exec: true },
            "120000" => Kind::Symlink,
            _ => Kind::Submodule,
        };
        blobs.push(Blob {
            entry: plan::Entry {
                path: path.to_owned(),
                size: 0,
                kind,
            },
            id: id.to_owned(),
            sized: false,
        });
    }
    Ok(blobs)
}

/// The blobs of `ids` in `work` with their sizes, asking the server for
/// nothing; one not fetched is left out.
fn sizes_kept(work: &Path, ids: &[&str]) -> Result<BTreeMap<String, u64>, String> {
    let mut c = git(work);
    c.args([
        "cat-file",
        "--batch-check=%(objectname) %(objecttype) %(objectsize)",
    ])
    .env("GIT_NO_LAZY_FETCH", "1")
    .stdin(Stdio::piped())
    .stdout(Stdio::piped())
    .stderr(Stdio::piped());
    let mut child = c.spawn().map_err(|e| format!("git: {e}"))?;
    let input = ids.iter().fold(String::new(), |mut s, id| {
        let _ = writeln!(s, "{id}");
        s
    });
    if let Some(mut stdin) = child.stdin.take() {
        stdin
            .write_all(input.as_bytes())
            .map_err(|e| format!("git cat-file: {e}"))?;
    }
    let out = child
        .wait_with_output()
        .map_err(|e| format!("git cat-file: {e}"))?;
    if !out.status.success() {
        return Err(format!(
            "git cat-file: {}",
            String::from_utf8_lossy(&out.stderr).trim()
        ));
    }
    Ok(String::from_utf8_lossy(&out.stdout)
        .lines()
        .filter_map(|l| {
            let mut it = l.split_whitespace();
            let (id, ty, size) = (it.next()?, it.next()?, it.next()?);
            (ty == "blob").then(|| Some((id.to_owned(), size.parse().ok()?)))?
        })
        .collect())
}

/// Fetches the blobs of `paths` not fetched yet (and no other) from the
/// author's repository, in one pack held to [`plan::MAX_TOTAL`] bytes on
/// disk, and gives each its real size.
fn fetch(
    work: &Path,
    blobs: &mut [Blob],
    paths: &[String],
    share: &mut dyn FnMut(u64),
) -> Result<(), String> {
    let wanted: Vec<&str> = blobs
        .iter()
        .filter(|b| !b.sized && paths.contains(&b.entry.path))
        .map(|b| b.id.as_str())
        .collect();
    if wanted.is_empty() {
        return Ok(());
    }
    // A server that ignored the filter sent every blob already.
    let kept = sizes_kept(work, &wanted)?;
    let missing: Vec<&str> = wanted
        .iter()
        .copied()
        .filter(|id| !kept.contains_key(*id))
        .collect();
    if !missing.is_empty() {
        // The pack is one file, so a file size limit bounds every byte
        // fetched; git is stopped by the system beyond it.
        let kib = (plan::MAX_TOTAL + 8 * 1024 * 1024) / 1024;
        let mut c = Command::new("bash");
        c.args([
            "-c",
            "ulimit -f \"$0\" && exec git \"$@\"",
            &kib.to_string(),
        ])
        .arg("-C")
        .arg(work)
        .args(GIT_CONFIG)
        .args([
            "-c",
            "fetch.unpackLimit=1",
            "fetch",
            "--progress",
            "--no-tags",
            "--no-write-fetch-head",
            "--filter=blob:none",
            "origin",
        ])
        .args(&missing)
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_ASKPASS", "true")
        .stdin(Stdio::null());
        run_fetch(c, "could not fetch the theme's files", share)?;
    }
    let sizes = sizes_kept(work, &wanted)?;
    for b in blobs
        .iter_mut()
        .filter(|b| !b.sized && paths.contains(&b.entry.path))
    {
        let size = sizes
            .get(&b.id)
            .ok_or_else(|| format!("could not fetch {}", b.entry.path))?;
        b.entry.size = *size;
        b.sized = true;
    }
    Ok(())
}

/// A blob's bytes (fetched already by [`fetch`]; nothing is asked of the
/// server here), held to the size it had.
fn blob(work: &Path, b: &Blob) -> Result<Vec<u8>, String> {
    let bytes = run(
        {
            let mut c = git(work);
            c.args(["cat-file", "blob", &b.id])
                .env("GIT_NO_LAZY_FETCH", "1");
            c
        },
        &format!("could not fetch {}", b.entry.path),
    )?;
    if bytes.len() as u64 != b.entry.size {
        return Err(format!("{}: not the size its tree gives", b.entry.path));
    }
    Ok(bytes)
}

fn sha256(bytes: &[u8]) -> String {
    Sha256::digest(bytes)
        .iter()
        .fold(String::new(), |mut s, b| {
            use std::fmt::Write as _;
            let _ = write!(s, "{b:02x}");
            s
        })
}

/// Writes `bytes` to `folder/rel`, 0644, refusing anything but a new
/// plain file inside the staging folder.
fn put(folder: &Path, rel: &str, bytes: &[u8]) -> Result<(), String> {
    let path = folder.join(rel);
    if let Some(d) = path.parent() {
        std::fs::create_dir_all(d).map_err(|e| format!("{}: {e}", d.display()))?;
    }
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o644)
        .custom_flags(libc::O_NOFOLLOW)
        .open(&path)
        .map_err(|e| format!("{}: {e}", path.display()))?;
    f.write_all(bytes)
        .and_then(|()| f.sync_all())
        .map_err(|e| format!("{}: {e}", path.display()))
}

/// How many steps a whole install is told in: the download the first
/// [`FETCHED`], writing the files the rest.
const WHOLE: u64 = 1000;
const FETCHED: u64 = 900;

/// Progress, one line each on stderr, for the menu: `progress <done> <total>`,
/// `done` steps of the whole install out of [`WHOLE`].
fn progress(on: bool, done: u64, total: u64) {
    if on {
        eprintln!("progress {done} {total}");
    }
}

/// The share received (0 to 100) a line of `git fetch --progress` says,
/// when it is the "Receiving objects" line.
fn fetch_share(line: &str) -> Option<u64> {
    let rest = line.trim().strip_prefix("Receiving objects:")?.trim_start();
    let pct: u64 = rest.split_once('%')?.0.trim().parse().ok()?;
    (pct <= 100).then_some(pct)
}

/// The install's progress as the menu is told it: steps of [`WHOLE`],
/// from nothing before anything is fetched to whole once published, never
/// going back.
struct Steps<'a> {
    say: &'a mut dyn FnMut(u64, u64),
    last: Option<u64>,
}

impl Steps<'_> {
    fn to(&mut self, at: u64) {
        let at = at.min(WHOLE);
        if self.last.is_none_or(|l| at > l) {
            self.last = Some(at);
            (self.say)(at, WHOLE);
        }
    }
}

/// [`run`] for a `git fetch --progress`: each share it says received is
/// given to `share` as it comes; its other words make the error.
fn run_fetch(mut c: Command, what: &str, share: &mut dyn FnMut(u64)) -> Result<(), String> {
    use std::io::Read as _;
    let mut child = c
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| format!("git: {e}"))?;
    let mut said = String::new();
    if let Some(mut err) = child.stderr.take() {
        let mut buf = [0u8; 4096];
        let mut line: Vec<u8> = Vec::new();
        let mut take = |line: &[u8], said: &mut String| {
            let l = String::from_utf8_lossy(line);
            if let Some(p) = fetch_share(&l) {
                share(p);
            } else if !l.trim().is_empty() && !l.contains("objects:") && said.len() < 4096 {
                said.push_str(l.trim());
                said.push('\n');
            }
        };
        loop {
            let n = match err.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => n,
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
                Err(_) => break,
            };
            for &b in buf.get(..n).unwrap_or_default() {
                if b == b'\r' || b == b'\n' {
                    take(&line, &mut said);
                    line.clear();
                } else {
                    line.push(b);
                }
            }
        }
        take(&line, &mut said);
    }
    let status = child.wait().map_err(|e| format!("git: {e}"))?;
    if status.success() {
        Ok(())
    } else {
        Err(format!("{what}: {}", said.trim()))
    }
}

/// Removes its folder however the install ends.
struct Work(PathBuf);
impl Drop for Work {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// What an install found out and will write, for one catalog entry.
struct Prepared {
    plan: plan::Plan,
    converted: Vec<import::Converted>,
    palette_text: String,
}

/// `share` is told each share of the download received (0 to 100).
fn prepare(
    work: &Path,
    e: &Entry,
    blobs: &mut [Blob],
    roots: &Roots,
    share: &mut dyn FnMut(u64),
) -> Result<Prepared, String> {
    let listed =
        |blobs: &[Blob]| -> Vec<plan::Entry> { blobs.iter().map(|b| b.entry.clone()).collect() };
    // By path alone, every file a plan may take for either mode, every
    // palette file and every preview: fetched (and no other), so the plan
    // is then made with real sizes (review on #517).
    let by_path =
        plan::plan(&listed(blobs), &[Variant::Dark, Variant::Light]).map_err(|e| e.to_string())?;
    let mut wanted: Vec<String> = by_path
        .takes
        .values()
        .flatten()
        .map(|t| t.src.clone())
        .collect();
    wanted.extend(
        blobs
            .iter()
            .filter(|b| {
                let p = b.entry.path.as_str();
                palette::PALETTE_FILES.contains(&p) || simurvan_theme::preview_rank(p).is_some()
            })
            .map(|b| b.entry.path.clone()),
    );
    fetch(work, blobs, &wanted, share)?;
    let entries = listed(blobs);
    // The palette first, to know the modes; the plan for them then.
    let first = plan::plan(&entries, &[Variant::Dark]).map_err(|e| e.to_string())?;
    let pal = blobs
        .iter()
        .find(|b| b.entry.path == first.palette)
        .ok_or("no palette")?;
    let palette_text =
        String::from_utf8(blob(work, pal)?).map_err(|_| format!("{}: not text", first.palette))?;
    let src = palette::read(&first.palette, &palette_text, first.light_marker)
        .map_err(|e| e.to_string())?;
    let modes: Vec<Variant> = src.palettes.iter().map(|p| p.mode).collect();
    let mut plan = plan::plan(&entries, &modes).map_err(|e| e.to_string())?;
    // A picture the real sizes let in (one before it over its cap): fetched
    // too, once.
    let more: Vec<String> = plan
        .takes
        .values()
        .flatten()
        .map(|t| t.src.clone())
        .filter(|s| blobs.iter().any(|b| b.entry.path == *s && !b.sized))
        .collect();
    if !more.is_empty() {
        fetch(work, blobs, &more, share)?;
        plan = plan::plan(&listed(blobs), &modes).map_err(|e| e.to_string())?;
        if let Some(t) = plan
            .takes
            .values()
            .flatten()
            .find(|t| blobs.iter().any(|b| b.entry.path == t.src && !b.sized))
        {
            return Err(format!("{}: its size could not be known", t.src));
        }
    }
    let converted = import::convert(&e.about(), &src, &taken(roots)).map_err(|e| e.to_string())?;
    Ok(Prepared {
        plan,
        converted,
        palette_text,
    })
}

/// The first bytes of a picture as the installed theme's reader checks
/// them (`still::check_file` reads `still::HEAD`), so a picture kept here
/// is one the theme then lists (review on #518).
fn still_head(bytes: &[u8]) -> &[u8] {
    let head = usize::try_from(simurvan_theme::still::HEAD).unwrap_or(usize::MAX);
    bytes.get(..head).unwrap_or(bytes)
}

/// The bytes of take `t`, fetched once and kept in `cache`; `fetched` is
/// told the size of one fetched now.
fn take_bytes(
    work: &Path,
    blobs: &[Blob],
    cache: &mut BTreeMap<String, Vec<u8>>,
    t: &plan::Take,
    fetched: &mut dyn FnMut(u64),
) -> Result<Vec<u8>, String> {
    if let Some(b) = cache.get(&t.src) {
        return Ok(b.clone());
    }
    let b = blobs
        .iter()
        .find(|b| b.entry.path == t.src)
        .ok_or_else(|| format!("{}: not in the tree", t.src))?;
    let bytes = blob(work, b)?;
    fetched(t.size);
    cache.insert(t.src.clone(), bytes.clone());
    Ok(bytes)
}

/// Every take of every mode, the previews aside, that is a brand
/// wallpaper (its source and where it would go), read through `bytes`; a
/// picture that is no still is left out for that already, so not judged.
fn brands_of(
    p: &Prepared,
    bytes: &mut dyn FnMut(&plan::Take) -> Result<Vec<u8>, String>,
) -> Result<Vec<(String, String)>, String> {
    let mut brands = Vec::new();
    for t in p
        .plan
        .takes
        .values()
        .flatten()
        .filter(|t| !is_preview(&t.dst))
    {
        let b = bytes(t)?;
        let not_still = t.dst.strip_prefix("wallpapers/").is_some_and(|file| {
            simurvan_theme::still::split(file).is_some_and(|(_, ending)| {
                simurvan_theme::still::check(ending, still_head(&b)).is_err()
            })
        });
        if !not_still && is_brand(&t.dst, &b, &sha256(&b)) {
            brands.push((t.src.clone(), t.dst.clone()));
        }
    }
    Ok(brands)
}

/// Why take `t`, fetched as `bytes` (their `sum`), is left out, if it is:
/// a picture that is no still within its caps (ADR 0421), one of the
/// `brands` found over every mode, or a preview that is itself a brand
/// wallpaper (ADR 0420).
fn refusal(t: &plan::Take, bytes: &[u8], sum: &str, brands: &[(String, String)]) -> Option<String> {
    if let Some(file) = t.dst.strip_prefix("wallpapers/")
        && let Some((_, ending)) = simurvan_theme::still::split(file)
        && let Err(why) = simurvan_theme::still::check(ending, still_head(bytes))
    {
        return Some(why.to_string());
    }
    (brands.iter().any(|(s, d)| *s == t.src && *d == t.dst)
        || (is_preview(&t.dst) && is_brand(&t.dst, bytes, sum)))
    .then(|| brand::WHY.to_owned())
}

/// Stages every mode's theme of `e` in `stage` (one folder per name) and
/// returns the names.
fn stage_all(
    work: &Path,
    stage: &Path,
    e: &Entry,
    blobs: &[Blob],
    p: &Prepared,
    say: &mut dyn FnMut(u64),
) -> Result<Vec<String>, String> {
    // Every byte written from the fetch, the palette too, so it ends whole
    // (review on #517).
    let palette = p.palette_text.len() as u64;
    let total: u64 = p.plan.download + palette;
    let mut done = 0u64;
    let mut written = |done: u64| {
        say(FETCHED + (WHOLE - FETCHED) * done / total.max(1));
    };
    let mut cache: BTreeMap<String, Vec<u8>> = BTreeMap::new();
    let mut names = Vec::new();
    // Every mode's pictures and films judged for a brand before any
    // preview: both modes share the one preview, so a brand wallpaper
    // found under one mode's folder only leaves it out of every mode
    // (Greptile on #519).
    let brands = brands_of(p, &mut |t| {
        take_bytes(work, blobs, &mut cache, t, &mut |size| {
            done += size;
            written(done);
        })
    })?;
    let brand_found =
        !brands.is_empty() || p.plan.left_out.iter().any(|(_, why)| why == brand::WHY);
    for c in &p.converted {
        let a = &c.adapted;
        let folder = stage.join(&a.name);
        let mut files: BTreeMap<String, String> = BTreeMap::new();
        put(&folder, simurvan_theme::THEME_FILE, a.theme_toml.as_bytes())?;
        files.insert(
            simurvan_theme::THEME_FILE.to_owned(),
            sha256(a.theme_toml.as_bytes()),
        );
        // What is found, once fetched, to be no still within its caps (a
        // moving or oversized PNG or WebP, ADR 0421) is left out with its
        // films, and said in the report as the plan's other refusals are.
        let mut plan = p.plan.clone();
        let mut refused_stems: Vec<String> = Vec::new();
        // The preview last: it is judged by what the pictures turned out
        // to be. A preview of a theme one of whose pictures or films is a
        // brand wallpaper would show it, so it is left out too (ADR 0420).
        let mut takes: Vec<&plan::Take> = p.plan.takes.get(&a.mode).into_iter().flatten().collect();
        takes.sort_by_key(|t| is_preview(&t.dst));
        for t in takes {
            if is_preview(&t.dst) && brand_found {
                drop_take(&mut plan, a.mode, t, brand::PREVIEW_WHY.to_owned());
                continue;
            }
            if film_stem(&t.dst).is_some_and(|stem| refused_stems.iter().any(|s| s == stem)) {
                drop_take(
                    &mut plan,
                    a.mode,
                    t,
                    "the film of a picture left out".to_owned(),
                );
                continue;
            }
            let bytes = take_bytes(work, blobs, &mut cache, t, &mut |size| {
                done += size;
                written(done);
            })?;
            let sum = sha256(&bytes);
            if let Some(why) = refusal(t, &bytes, &sum, &brands) {
                if let Some(file) = t.dst.strip_prefix("wallpapers/")
                    && let Some((_, stem)) = simurvan_theme::safe::picture_file(file)
                {
                    refused_stems.push(stem.to_owned());
                }
                drop_take(&mut plan, a.mode, t, why);
                continue;
            }
            put(&folder, &t.dst, &bytes)?;
            files.insert(t.dst.clone(), sum);
        }
        let origin = Origin {
            slug: e.slug.clone(),
            repo: e.repo.clone(),
            commit: e.commit.clone(),
            title: Some(e.title.clone()),
            author: (!e.artist.is_empty()).then(|| e.artist.clone()),
            author_url: e.artist_url.clone(),
            license: e.license.clone(),
            palette: p.plan.palette.clone(),
            files,
        };
        put(
            &folder,
            &format!("{ORIGIN_DIR}/{ORIGIN_FILE}"),
            origin.to_toml()?.as_bytes(),
        )?;
        put(
            &folder,
            &format!("{ORIGIN_DIR}/{}", p.plan.palette),
            p.palette_text.as_bytes(),
        )?;
        if names.is_empty() {
            done += palette;
            written(done);
        }
        put(
            &folder,
            &format!("{ORIGIN_DIR}/{REPORT_FILE}"),
            import::report(c, &plan).as_bytes(),
        )?;
        // Read as the theme it now is, before anything is published.
        simurvan_theme::Theme::from_folder(&folder).map_err(|e| e.to_string())?;
        names.push(a.name.clone());
    }
    Ok(names)
}

/// Whether a fetched picture, film or preview is another desktop's brand
/// under another name (ADR 0420): a byte copy of a known brand file, or a
/// still (a wallpaper or the preview) whose band hash is near a known wordmark's. Nothing is read from the
/// network; a still that does not decode is judged by its sum alone.
fn is_brand(dst: &str, bytes: &[u8], sum: &str) -> bool {
    let hash = if dst.starts_with("wallpapers/") || is_preview(dst) {
        band_hash(bytes)
    } else {
        None
    };
    brand::Marks::known().matches(sum, hash.as_ref())
}

/// Whether `dst` is the theme's preview (`preview.<ending>`, ADR 0404).
fn is_preview(dst: &str) -> bool {
    !dst.contains('/') && simurvan_theme::preview_rank(dst).is_some()
}

/// The band hash of a still's pixels ([`brand::Hash`]); `None` for one
/// that does not decode or is larger than a still may be (ADR 0421: at
/// most `MAX_SIDE` a side, `MAX_PIXELS` in all), so a JPEG, whose size
/// the still check does not read, is never decoded past those caps.
fn band_hash(bytes: &[u8]) -> Option<brand::Hash> {
    use simurvan_theme::still::{MAX_PIXELS, MAX_SIDE};
    let mut reader = image::ImageReader::new(std::io::Cursor::new(bytes))
        .with_guessed_format()
        .ok()?;
    let mut limits = image::Limits::default();
    limits.max_image_width = Some(MAX_SIDE);
    limits.max_image_height = Some(MAX_SIDE);
    // Four bytes a pixel: the largest a decoder's picture may be.
    limits.max_alloc = Some(MAX_PIXELS * 4);
    reader.limits(limits);
    let img = reader.decode().ok()?.to_rgb8();
    let (w, h) = (
        usize::try_from(img.width()).ok()?,
        usize::try_from(img.height()).ok()?,
    );
    brand::Hash::of_rgb(w, h, img.as_raw())
}

/// The picture stem of `backgrounds/<intros|loops>/<stem>.<ending>`, a
/// picture's film.
fn film_stem(dst: &str) -> Option<&str> {
    let rest = dst.strip_prefix("backgrounds/")?;
    let (kind, file) = rest.split_once('/')?;
    let (stem, _) = file.rsplit_once('.')?;
    matches!(kind, "intros" | "loops").then_some(stem)
}

/// Takes `t` out of `plan`'s `mode` and says it left out, with `why`.
fn drop_take(plan: &mut plan::Plan, mode: Variant, t: &plan::Take, why: String) {
    if let Some(list) = plan.takes.get_mut(&mode) {
        list.retain(|x| x.dst != t.dst);
    }
    plan.left_out.push((t.src.clone(), why));
}

/// Whether the imported theme in `folder` is as the import wrote it: every
/// file it wrote still has its sum, and it holds no other file.
fn unchanged(folder: &Path, o: &Origin) -> bool {
    o.files.iter().all(|(rel, sum)| {
        std::fs::symlink_metadata(folder.join(rel)).is_ok_and(|m| m.is_file())
            && std::fs::read(folder.join(rel)).is_ok_and(|b| sha256(&b) == *sum)
    }) && count_files(folder) == o.files.len()
}

/// Files in `folder` outside `.import/`, any depth.
fn count_files(folder: &Path) -> usize {
    fn walk(d: &Path, top: bool) -> usize {
        let Ok(rd) = std::fs::read_dir(d) else {
            return 0;
        };
        rd.filter_map(Result::ok)
            .map(|e| {
                let p = e.path();
                match e.file_type() {
                    Ok(t) if t.is_dir() && !(top && e.file_name() == ORIGIN_DIR) => walk(&p, false),
                    Ok(t) if t.is_dir() => 0,
                    _ => 1,
                }
            })
            .sum()
    }
    walk(folder, true)
}

/// Publishes each staged theme: a new name by one rename; an imported one
/// of the same slug, unchanged, exchanged with the new in one step, so it
/// is never missing from one's themes (ADR 0423). A folder of one's own is
/// never replaced.
fn publish(own: &Path, stage: &Path, names: &[String], slug: &str) -> Result<(), String> {
    publish_with(own, stage, names, slug, &mut |_| {})
}

/// The imported theme at `folder` of `slug`, as the import wrote it.
fn as_imported(folder: &Path, slug: &str) -> bool {
    import::origin_of(folder).is_some_and(|o| o.slug == slug && unchanged(folder, &o))
}

/// [`publish`], `step` called with the target after the checks and after
/// each step of a swap (tests: what the watcher sees meanwhile).
fn publish_with(
    own: &Path,
    stage: &Path,
    names: &[String],
    slug: &str,
    step: &mut dyn FnMut(&Path),
) -> Result<(), String> {
    // One install publishes at a time (review on #517): a lock on the
    // themes folder, let go when this returns.
    let lock = std::fs::File::open(own).map_err(|e| format!("{}: {e}", own.display()))?;
    lock.lock().map_err(|e| format!("{}: {e}", own.display()))?;
    for n in names {
        // A theme of one's own kept as one file, `<name>.toml`, would be
        // hidden by a folder of that name (the folder is read first):
        // refused like a folder of one's own (review on #517).
        let single = own.join(format!("{n}.toml"));
        if std::fs::symlink_metadata(&single).is_ok() {
            return Err(format!(
                "{} is a theme of your own; it is never replaced (remove it first, or rename it)",
                single.display()
            ));
        }
        let target = own.join(n);
        if std::fs::symlink_metadata(&target).is_ok() {
            match import::origin_of(&target) {
                Some(o) if o.slug == slug && unchanged(&target, &o) => {}
                Some(o) if o.slug == slug => {
                    return Err(format!(
                        "{n} was changed since it was imported; it is left as it is (remove it first to install again)"
                    ));
                }
                _ => {
                    return Err(format!(
                        "{} is a theme of your own; it is never replaced (remove it first, or rename it)",
                        target.display()
                    ));
                }
            }
        }
    }
    for n in names {
        step(&own.join(n));
    }
    for n in names {
        let target = own.join(n);
        let new = stage.join(n);
        if std::fs::symlink_metadata(&target).is_ok() {
            swap(&new, &target)?;
            step(&target);
            // The old copy, now at `new`, checked again: a change made to
            // it since the check is put back in place, never deleted
            // (review on #517).
            if !as_imported(&new, slug) {
                swap(&new, &target)?;
                step(&target);
                return Err(format!(
                    "{n} was changed while the new one was put in place; it is left as it is"
                ));
            }
            let _ = std::fs::remove_dir_all(&new);
        } else {
            place(&new, &target)?;
            step(&target);
        }
    }
    Ok(())
}

/// Whether renaming with a flag failed because the file system or kernel
/// does not have that flag.
fn no_flag(e: rustix::io::Errno) -> bool {
    e == rustix::io::Errno::INVAL || e == rustix::io::Errno::NOSYS || e == rustix::io::Errno::NOTSUP
}

/// Exchanges folders `a` and `b` in one step (`RENAME_EXCHANGE`); where the
/// file system has no exchange, by three renames through a hidden name.
fn swap(a: &Path, b: &Path) -> Result<(), String> {
    use rustix::fs::{CWD, RenameFlags, renameat_with};
    swap_by(a, b, &|a, b| {
        renameat_with(CWD, a, CWD, b, RenameFlags::EXCHANGE)
    })
}

/// [`swap`] with the one-step exchange given (tests: a file system
/// without the flag).
fn swap_by(
    a: &Path,
    b: &Path,
    exchange: &dyn Fn(&Path, &Path) -> rustix::io::Result<()>,
) -> Result<(), String> {
    match exchange(a, b) {
        Ok(()) => Ok(()),
        Err(e) if no_flag(e) => {
            let by = |p: &Path| format!("{}: {e}", p.display());
            let via = b.with_file_name(format!(
                ".swap-{}-{}",
                std::process::id(),
                b.file_name()
                    .map_or_else(String::new, |n| n.to_string_lossy().into_owned())
            ));
            std::fs::rename(b, &via).map_err(|e| format!("{}: {e}", b.display()))?;
            if let Err(e) = std::fs::rename(a, b) {
                let _ = std::fs::rename(&via, b);
                return Err(format!("{}: {e}", b.display()));
            }
            std::fs::rename(&via, a).map_err(|_| by(a))
        }
        Err(e) => Err(format!("{}: {e}", b.display())),
    }
}

/// Moves folder `a` to `b`, which must not be there (`RENAME_NOREPLACE`,
/// so one made meanwhile is never replaced).
fn place(a: &Path, b: &Path) -> Result<(), String> {
    use rustix::fs::{CWD, RenameFlags, renameat_with};
    place_by(a, b, &|a, b| {
        renameat_with(CWD, a, CWD, b, RenameFlags::NOREPLACE)
    })
}

/// [`place`] with the no-replace rename given (tests: a file system
/// without the flag).
fn place_by(
    a: &Path,
    b: &Path,
    rename: &dyn Fn(&Path, &Path) -> rustix::io::Result<()>,
) -> Result<(), String> {
    match rename(a, b) {
        Ok(()) => Ok(()),
        Err(e) if no_flag(e) => {
            if std::fs::symlink_metadata(b).is_ok() {
                return Err(format!("{}: made meanwhile; left as it is", b.display()));
            }
            std::fs::rename(a, b).map_err(|e| format!("{}: {e}", b.display()))
        }
        Err(e) if e == rustix::io::Errno::EXIST => {
            Err(format!("{}: made meanwhile; left as it is", b.display()))
        }
        Err(e) => Err(format!("{}: {e}", b.display())),
    }
}

/// Installs catalog entry `e` (also what `update` runs for one theme):
/// fetched into `work_root` (the cache), staged and published in `own`.
fn install_entry(e: &Entry, dry_run: bool, say_progress: bool) -> Result<String, String> {
    let roots = Roots::here();
    let own = roots
        .own
        .clone()
        .ok_or("no HOME or XDG_CONFIG_HOME to keep your themes in")?;
    let work_root = cache_dir().ok_or("no HOME or XDG_CACHE_HOME")?;
    install_into(e, &roots, &own, &work_root, dry_run, say_progress)
}

/// [`install_entry`] with its places given (tests).
fn install_into(
    e: &Entry,
    roots: &Roots,
    own: &Path,
    work_root: &Path,
    dry_run: bool,
    say_progress: bool,
) -> Result<String, String> {
    install_with(e, roots, own, work_root, dry_run, &mut |done, total| {
        progress(say_progress, done, total);
    })
}

/// [`install_into`], each progress step given to `say` (tests: the steps
/// the menu is told).
fn install_with(
    e: &Entry,
    roots: &Roots,
    own: &Path,
    work_root: &Path,
    dry_run: bool,
    say: &mut dyn FnMut(u64, u64),
) -> Result<String, String> {
    let work = Work(work_root.join(format!("work-{}-{}", std::process::id(), e.slug)));
    let _ = std::fs::remove_dir_all(&work.0);
    let git_dir = work.0.join("git");
    let mut steps = Steps { say, last: None };
    steps.to(0);
    let mut blobs = tree(&git_dir, &e.repo, &e.commit)?;
    let p = prepare(&git_dir, e, &mut blobs, roots, &mut |pct| {
        steps.to(FETCHED * pct / 100);
    })?;
    if dry_run {
        let mut s = format!(
            "would install {} from {} at {} ({} MB to fetch)\n",
            e.slug,
            e.repo,
            e.commit,
            p.plan.download.div_ceil(1024 * 1024)
        );
        for c in &p.converted {
            s.push('\n');
            s.push_str(&import::report(c, &p.plan));
        }
        return Ok(s);
    }
    // Staged beside one's own themes (the same file system), so each is
    // published by one rename.
    std::fs::create_dir_all(own).map_err(|e| format!("{}: {e}", own.display()))?;
    let stage = Work(own.join(format!(".import-{}-{}", std::process::id(), e.slug)));
    let _ = std::fs::remove_dir_all(&stage.0);
    let names = stage_all(&git_dir, &stage.0, e, &blobs, &p, &mut |at| steps.to(at))?;
    publish(own, &stage.0, &names, &e.slug)?;
    steps.to(WHOLE);
    let mut s = String::new();
    for c in &p.converted {
        let how = match &c.contrast {
            Contrast::Reads => "reads as written".to_owned(),
            Contrast::Lifted { worst } => format!("worn lifted to read ({worst})"),
            Contrast::Short { worst } => format!("does not read everywhere ({worst})"),
        };
        let _ = writeln!(
            s,
            "installed {} by {} ({}); {how}; in the Themes room under {}, or wear it with `simurvan theme set {}`",
            c.adapted.name,
            if e.artist.is_empty() {
                "its author"
            } else {
                &e.artist
            },
            e.license.as_deref().unwrap_or(source::NO_LICENCE),
            source::LABEL,
            c.adapted.name,
        );
    }
    Ok(s)
}

/// `simurvan theme install <slug>`.
pub(crate) fn install(slug: &str, dry_run: bool, say_progress: bool) -> ExitCode {
    if !catalog::slug_ok(slug) {
        return fail(
            EXIT_USAGE,
            format!("`{slug}` is not a theme's name in the catalog"),
        );
    }
    let (c, _) = match load(true) {
        Ok(x) => x,
        Err(e) => return fail(EXIT_FAILED, e),
    };
    let Some(e) = c.entries.iter().find(|e| e.slug == slug) else {
        return fail(
            EXIT_USAGE,
            format!("{slug} is not in the catalog (no longer listed, or never was)"),
        );
    };
    match install_entry(e, dry_run, say_progress) {
        Ok(s) => match emit(&s) {
            Ok(()) => ExitCode::SUCCESS,
            Err(code) => code,
        },
        Err(why) => fail(EXIT_FAILED, why),
    }
}

/// `simurvan theme update`: each imported theme moved to the commit the
/// catalog lists now, when it is unchanged; one no longer listed, or
/// changed by its person, left as it is and said.
pub(crate) fn update(dry_run: bool) -> ExitCode {
    let roots = Roots::here();
    let by_slug = installed_by_slug(&roots);
    if by_slug.is_empty() {
        return match emit("no imported themes to update\n") {
            Ok(()) => ExitCode::SUCCESS,
            Err(code) => code,
        };
    }
    let (c, stale) = match load(true) {
        Ok(x) => x,
        Err(e) => return fail(EXIT_FAILED, e),
    };
    if stale {
        return fail(
            EXIT_IO,
            "the catalog cannot be reached; nothing was updated",
        );
    }
    let Some(own) = roots.own.clone() else {
        return fail(EXIT_FAILED, "no HOME or XDG_CONFIG_HOME");
    };
    let Some(work_root) = cache_dir() else {
        return fail(EXIT_FAILED, "no HOME or XDG_CACHE_HOME");
    };
    let (out, failed) = update_in(&roots, &own, &c, &work_root, dry_run);
    if emit(&out).is_err() {
        return ExitCode::from(EXIT_IO);
    }
    if failed {
        ExitCode::from(EXIT_FAILED)
    } else {
        ExitCode::SUCCESS
    }
}

/// [`update`] with its places and catalog given: what it says, and
/// whether an install failed.
fn update_in(
    roots: &Roots,
    own: &Path,
    c: &Catalog,
    work_root: &Path,
    dry_run: bool,
) -> (String, bool) {
    let by_slug = installed_by_slug(roots);
    let taken = taken(roots);
    let mut failed = false;
    let mut out = String::new();
    for (slug, names) in &by_slug {
        let Some(e) = c.entries.iter().find(|e| e.slug == *slug) else {
            let _ = writeln!(out, "{}: no longer listed; kept as it is", names.join(", "));
            continue;
        };
        let origins: Vec<Origin> = names
            .iter()
            .filter_map(|n| import::origin_of(&own.join(n)))
            .collect();
        if origins.iter().all(|o| o.commit == e.commit) {
            let _ = writeln!(out, "{}: up to date", names.join(", "));
            continue;
        }
        // A folder its person renamed is theirs now: kept, and no second
        // installed beside it under the name it had (review on #517).
        let first = import::adapt::local_name(slug, None, &taken).ok();
        let given = |n: &str| taken(n) || first.as_deref() == Some(n);
        let second = |m| import::adapt::local_name(slug, Some(m), &given).ok();
        let names_made = [first.clone(), second(Variant::Light), second(Variant::Dark)];
        if let Some(n) = names
            .iter()
            .find(|n| !names_made.iter().flatten().any(|m| m == *n))
        {
            let _ = writeln!(out, "{n}: renamed since it was imported; kept as it is");
            continue;
        }
        if let Some(n) = names
            .iter()
            .find(|n| import::origin_of(&own.join(n)).is_some_and(|o| !unchanged(&own.join(n), &o)))
        {
            let _ = writeln!(out, "{n}: changed since it was imported; kept as it is");
            continue;
        }
        match install_into(e, roots, own, work_root, dry_run, false) {
            Ok(s) => out.push_str(&s),
            Err(why) => {
                failed = true;
                let _ = writeln!(out, "{slug}: {why}");
            }
        }
    }
    (out, failed)
}

#[cfg(test)]
#[path = "theme_import_tests.rs"]
mod tests;
