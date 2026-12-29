//! Any package of the enabled repositories, from the menu's Install tab
//! (ADR 0258): Arch's official repositories and Simurvan's own, as
//! pacman.conf enables them; never the AUR.
//!
//! - `simurvan apps search WORDS... [--json]` ranks the synced databases'
//!   packages: the name itself, then names that start with the words,
//!   then graphical apps whose name has them, other names, and last the
//!   descriptions. The databases are read directly (ADR 0362, `syncdb`)
//!   into the machine's index, /var/cache/simurvan, which a pacman hook
//!   makes again after every transaction, or into the account's cache when
//!   that one is missing or stale; a search reads only an index and the
//!   names of the installed packages, never pacman.
//! - `simurvan apps index [--system]` makes the index and the Install
//!   page's list (every package A to Z with its state) when what they
//!   were made from changed; `simurvan apps multilib on` turns Arch's
//!   32-bit packages on for a machine that had them off (ADR 0240).
//! - `simurvan apps info NAME [--json]` says what an install brings (the
//!   packages with it, the download and the room it takes) or what a
//!   removal frees, and why a removal is refused.
//! - `simurvan apps mine [--json]` lists what the person installed:
//!   packages installed on purpose that are not Simurvan's own.
//! - `simurvan apps add --package NAME...` installs through
//!   `simurvan update --add`, as an app of the list does; `simurvan apps
//!   remove --package NAME...` takes packages out under the update lock.
//!   Simurvan's own packages (the base set, what it placed, the machine's
//!   hardware packages) and a package another one needs are refused with
//!   the reason.
use crate::apps::{Catalog, size_words};
use serde::Serialize;
use simurvan_system::baseline;
use simurvan_system::{Arch, Exec, Machine, update};
use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

/// pacman's lock: there while a pacman changes anything.
const PACMAN_LOCK: &str = "/var/lib/pacman/db.lck";
/// The synced databases.
const SYNC_DIR: &str = "/var/lib/pacman/sync";
/// The installed packages.
const LOCAL_DIR: &str = "/var/lib/pacman/local";
/// pacman's configuration: which repositories are on, in what order.
const PACMAN_CONF: &str = "/etc/pacman.conf";
/// The hardware packages the installer and hardware-later chose.
const HARDWARE_PLAN: &str = "/var/lib/simurvan/hardware-plan.json";
/// The index's first line, before the databases' signature.
const INDEX_HEAD: &str = "# simurvan package index 1 ";
/// Results a search gives by default.
pub const LIMIT: usize = 40;

/// A package of a synced database.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Pkg {
    pub repo: String,
    pub name: String,
    pub version: String,
    pub about: String,
    /// Bytes to download.
    pub download: u64,
    /// Bytes once installed.
    pub size: u64,
    /// A graphical app, inferred from what it depends on.
    pub app: bool,
}

/// `pacman -Si`'s size (`123.45 MiB`, C locale) in bytes: the tests' stand-in
/// databases are written as `pacman -Si` says them.
#[cfg(test)]
pub fn bytes(v: &str) -> u64 {
    let mut it = v.split_whitespace();
    let n: f64 = it.next().and_then(|n| n.parse().ok()).unwrap_or(0.0);
    let unit = match it.next() {
        Some("KiB") => 1024.0,
        Some("MiB") => 1_048_576.0,
        Some("GiB") => 1_073_741_824.0,
        _ => 1.0,
    };
    let b = (n * unit).round();
    if b.is_finite() && b > 0.0 {
        // A size in a database is never near u64's end.
        #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
        let b = b as u64;
        b
    } else {
        0
    }
}

/// Bytes the way the menu says a size.
pub fn said(b: u64) -> String {
    // Megabytes, for a sentence; exact to a tenth of a gigabyte.
    #[allow(clippy::cast_precision_loss)]
    let mib = b as f64 / 1_048_576.0;
    size_words(mib)
}

/// The toolkits only a graphical program links: a package that depends on
/// one of them, or ships a menu entry's helpers, is shown as an app.
const GRAPHICAL: [&str; 9] = [
    "gtk3",
    "gtk4",
    "gtk2",
    "qt5-base",
    "qt6-base",
    "libadwaita",
    "desktop-file-utils",
    "hicolor-icon-theme",
    "sdl2",
];

/// Whether `name`, depending on `depends`, is a graphical app: a library,
/// a language's module or a documentation package is not, whatever it
/// links.
pub fn graphical(name: &str, depends: &[&str]) -> bool {
    let library = name.starts_with("lib")
        || [
            "python-", "perl-", "ruby-", "haskell-", "lua-", "r-", "rust-", "go-", "nodejs-",
        ]
        .iter()
        .any(|p| name.starts_with(p))
        || ["-docs", "-doc", "-devel", "-headers", "-bindings"]
            .iter()
            .any(|s| name.ends_with(s));
    !library
        && depends.iter().any(|d| {
            let d = d.split(['=', '<', '>', ':']).next().unwrap_or(d).trim();
            GRAPHICAL.contains(&d) || d.starts_with("electron")
        })
}

/// Every package `pacman -Si` (no names, C locale) gives, in its order.
#[cfg(test)]
pub fn parse_si(text: &str) -> Vec<Pkg> {
    let mut out = Vec::new();
    let mut p = Pkg::default();
    let mut depends: Vec<String> = Vec::new();
    let mut key = String::new();
    let mut finish = |p: &mut Pkg, depends: &mut Vec<String>| {
        if !p.name.is_empty() {
            let d: Vec<&str> = depends.iter().map(String::as_str).collect();
            p.app = graphical(&p.name, &d);
            out.push(std::mem::take(p));
        }
        depends.clear();
    };
    for l in text.lines() {
        if l.trim().is_empty() {
            finish(&mut p, &mut depends);
            key.clear();
            continue;
        }
        // A field's next line, where a long one is wrapped.
        let (k, v) = match l.split_once(" : ") {
            Some((k, v)) if !l.starts_with(' ') => (k.trim().to_owned(), v.trim()),
            _ => (key.clone(), l.trim()),
        };
        match k.as_str() {
            "Repository" => v.clone_into(&mut p.repo),
            "Name" => v.clone_into(&mut p.name),
            "Version" => v.clone_into(&mut p.version),
            "Description" if key == "Description" => {
                p.about.push(' ');
                p.about.push_str(v);
            }
            "Description" => v.clone_into(&mut p.about),
            "Depends On" if v != "None" => {
                depends.extend(v.split_whitespace().map(str::to_owned));
            }
            "Download Size" => p.download = bytes(v),
            "Installed Size" => p.size = bytes(v),
            _ => {}
        }
        key = k;
    }
    finish(&mut p, &mut depends);
    out
}

/// The synced databases' signature (name, size, time of change) and
/// what pacman.conf says with the files it includes (which repositories
/// are on, in what order), or `None` when none was ever synced.
pub fn signature(root: &Path) -> Option<String> {
    let rd = std::fs::read_dir(root.join(SYNC_DIR.trim_start_matches('/'))).ok()?;
    let mut parts: Vec<String> = rd
        .filter_map(Result::ok)
        .filter(|e| e.path().extension().is_some_and(|x| x == "db"))
        .filter_map(|e| {
            let md = e.metadata().ok()?;
            let t = md
                .modified()
                .ok()?
                .duration_since(std::time::UNIX_EPOCH)
                .ok()?;
            Some(format!(
                "{}:{}:{}.{:09}",
                e.file_name().to_string_lossy(),
                md.len(),
                t.as_secs(),
                t.subsec_nanos()
            ))
        })
        .collect();
    if parts.is_empty() {
        return None;
    }
    parts.sort();
    Some(format!("{};conf={}", parts.join(","), conf_print(root)))
}

/// The files an `Include =` of pacman.conf names, globbed as pacman
/// globs it (glob(3)): `*`, `?`, `[...]` classes (`!` or `^` negates,
/// `a-z` ranges, POSIX classes) and `\\` escapes in any part of the path, a dot file only for a part that
/// starts with a dot, A to Z; a path with no pattern is itself, one whose
/// pattern matches nothing names nothing.
pub fn included(root: &Path, path: &str) -> Vec<PathBuf> {
    let parts: Vec<&str> = path.split('/').filter(|p| !p.is_empty()).collect();
    if !parts.iter().any(|p| p.contains(['*', '?', '[', '\\'])) {
        return vec![root.join(path.trim_start_matches('/'))];
    }
    let mut at: Vec<PathBuf> = vec![root.to_path_buf()];
    for (i, part) in parts.iter().enumerate() {
        let last = i + 1 == parts.len();
        let mut next = Vec::new();
        for dir in &at {
            if !part.contains(['*', '?', '[', '\\']) {
                let p = dir.join(part);
                if last || p.is_dir() {
                    next.push(p);
                }
                continue;
            }
            let Ok(rd) = std::fs::read_dir(dir) else {
                continue;
            };
            let mut hits: Vec<PathBuf> = rd
                .filter_map(Result::ok)
                .filter(|e| {
                    let n = e.file_name().to_string_lossy().into_owned();
                    (!n.starts_with('.') || part.starts_with('.')) && glob_match(part, &n)
                })
                .map(|e| e.path())
                .filter(|p| last || p.is_dir())
                .collect();
            hits.sort();
            next.append(&mut hits);
        }
        at = next;
    }
    at.sort();
    at
}

/// Whether `name` matches the glob part `pat` as glob(3) matches one:
/// `*`, `?`, `[...]` classes and `\\` taking the next character as it is.
fn glob_match(pat: &str, name: &str) -> bool {
    let p: Vec<char> = pat.chars().collect();
    let n: Vec<char> = name.chars().collect();
    // One `*` to come back to: the classic linear matcher.
    let (mut pi, mut ni) = (0, 0);
    let mut star: Option<(usize, usize)> = None;
    while ni < n.len() {
        let step = match p.get(pi) {
            Some('*') => {
                star = Some((pi, ni));
                pi += 1;
                continue;
            }
            Some('?') => Some(pi + 1),
            Some('[') => class(&p, pi, n[ni]),
            Some('\\') if pi + 1 < p.len() => (p[pi + 1] == n[ni]).then_some(pi + 2),
            Some(c) if *c == n[ni] => Some(pi + 1),
            _ => None,
        };
        match (step, star) {
            (Some(np), _) => {
                pi = np;
                ni += 1;
            }
            (None, Some((sp, sn))) => {
                pi = sp + 1;
                ni = sn + 1;
                star = Some((sp, sn + 1));
            }
            (None, None) => return false,
        }
    }
    p[pi..].iter().all(|c| *c == '*')
}

/// Whether `c` is in the POSIX class `name` (`alpha`, `digit`, ...).
fn posix_class(name: &str, c: char) -> bool {
    match name {
        "alpha" => c.is_ascii_alphabetic(),
        "digit" => c.is_ascii_digit(),
        "alnum" => c.is_ascii_alphanumeric(),
        "upper" => c.is_ascii_uppercase(),
        "lower" => c.is_ascii_lowercase(),
        "space" => c.is_ascii_whitespace() || c == '\u{b}',
        "blank" => c == ' ' || c == '\t',
        "punct" => c.is_ascii_punctuation(),
        "xdigit" => c.is_ascii_hexdigit(),
        "cntrl" => c.is_ascii_control(),
        "print" => c.is_ascii_graphic() || c == ' ',
        "graph" => c.is_ascii_graphic(),
        _ => false,
    }
}

/// The class `[...]` at `p[at]` against `c`: the index after it when `c`
/// is in it, else `None`. `!` or `^` first negates, a `]` first is
/// itself, `a-z` is a range, `[:digit:]` and the other POSIX classes are
/// theirs, `\\` takes the next character as it is; a `[` with no closing
/// `]` is itself.
fn class(p: &[char], at: usize, c: char) -> Option<usize> {
    let mut i = at + 1;
    let neg = matches!(p.get(i), Some('!' | '^'));
    if neg {
        i += 1;
    }
    let start = i;
    let mut hit = false;
    while i < p.len() && (p[i] != ']' || i == start) {
        if p[i] == '[' && p.get(i + 1) == Some(&':') {
            let rest: String = p[i + 2..].iter().collect();
            if let Some(end) = rest.find(":]") {
                hit |= posix_class(&rest[..end], c);
                i += 2 + rest[..end].chars().count() + 2;
                continue;
            }
        }
        let (lo, after) = if p[i] == '\\' && i + 1 < p.len() {
            (p[i + 1], i + 2)
        } else {
            (p[i], i + 1)
        };
        if p.get(after) == Some(&'-') && p.get(after + 1).is_some_and(|e| *e != ']') {
            let (hi, next) = if p[after + 1] == '\\' && after + 2 < p.len() {
                (p[after + 2], after + 3)
            } else {
                (p[after + 1], after + 2)
            };
            hit |= lo <= c && c <= hi;
            i = next;
        } else {
            hit |= lo == c;
            i = after;
        }
    }
    if i >= p.len() {
        // No closing bracket: a literal `[`.
        return (c == '[').then_some(at + 1);
    }
    (hit != neg).then_some(i + 1)
}

/// A print of pacman.conf and every file it includes (nested ones too),
/// as read now, with the repositories they turn on in pacman's order:
/// the same walk the index reads its repositories by.
fn conf_print(root: &Path) -> String {
    use std::hash::{Hash as _, Hasher as _};
    let (repos, files) = crate::syncdb::conf_walk(root);
    let mut h = std::hash::DefaultHasher::new();
    for f in files {
        f.to_string_lossy().hash(&mut h);
        std::fs::read_to_string(&f).unwrap_or_default().hash(&mut h);
    }
    format!("{}:{:016x}", repos.join("+"), h.finish())
}

fn clean(s: &str) -> String {
    s.replace(['\t', '\n', '\r'], " ")
}

/// The index file's text for `pkgs` from databases of signature `sig`.
pub fn index_text(sig: &str, pkgs: &[Pkg]) -> String {
    let mut t = format!("{INDEX_HEAD}{sig}\n");
    for p in pkgs {
        let _ = writeln!(
            t,
            "{}\t{}\t{}\t{}\t{}\t{}\t{}",
            clean(&p.repo),
            clean(&p.name),
            clean(&p.version),
            p.download,
            p.size,
            u8::from(p.app),
            clean(&p.about)
        );
    }
    t
}

/// The packages of an index file written for `sig`; `None` when it was
/// written for other databases or does not read.
pub fn read_index(text: &str, sig: &str) -> Option<Vec<Pkg>> {
    let mut lines = text.lines();
    if lines.next()?.strip_prefix(INDEX_HEAD)? != sig {
        return None;
    }
    lines
        .map(|l| {
            let f: Vec<&str> = l.splitn(7, '\t').collect();
            (f.len() == 7).then(|| Pkg {
                repo: f[0].to_owned(),
                name: f[1].to_owned(),
                version: f[2].to_owned(),
                download: f[3].parse().unwrap_or(0),
                size: f[4].parse().unwrap_or(0),
                app: f[5] == "1",
                about: f[6].to_owned(),
            })
        })
        .collect()
}

/// Where the index is kept: the account's cache.
pub fn cache_path() -> Option<PathBuf> {
    let base = std::env::var_os("XDG_CACHE_HOME")
        .filter(|v| Path::new(v).is_absolute())
        .map(PathBuf::from)
        .or_else(|| {
            std::env::var_os("HOME")
                .filter(|v| Path::new(v).is_absolute())
                .map(|h| PathBuf::from(h).join(".cache"))
        })?;
    Some(base.join("simurvan/packages.tsv"))
}

/// The machine's own index and the Install page's list (ADR 0362), made
/// by the pacman hook after every transaction, readable by every account.
pub const SYSTEM_INDEX: &str = "var/cache/simurvan/packages.tsv";
/// The machine's cache folder ([`SYSTEM_INDEX`]'s), made if missing and
/// opened to 0755 whatever the umask, so every account reads the files
/// in it; an account's own cache folder is never touched.
///
/// # Errors
///
/// It could not be made or opened.
pub fn machine_cache_dir(root: &Path) -> Result<(), String> {
    use std::os::unix::fs::PermissionsExt as _;
    let dir = root.join("var/cache/simurvan");
    std::fs::create_dir_all(&dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o755))
        .map_err(|e| format!("{}: {e}", dir.display()))
}

/// The Install page's list: every package A to Z, once, with its
/// repository and whether it is installed.
pub const SYSTEM_LIST: &str = "var/cache/simurvan/packages.list";
/// The list's first line, before its count and what it was made from.
pub const LIST_HEAD: &str = "# simurvan package list 1 ";

/// The installed packages' print: the local database folder's time of
/// change, which moves with every package installed or removed.
pub fn local_print(root: &Path) -> String {
    std::fs::metadata(root.join(LOCAL_DIR.trim_start_matches('/')))
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map_or_else(
            || "none".to_owned(),
            |t| format!("{}.{:09}", t.as_secs(), t.subsec_nanos()),
        )
}

/// The list's text for `pkgs` (pacman's order) from databases of
/// signature `sig` and installed packages of print `local`, made at
/// `made` (ms since 1970): a first line with the count, what it was made
/// from and `made=MS` (the page shows the newer of the machine's list
/// and the account's own by it), then one row per package
/// name, A to Z whatever the case, the copy pacman takes (the first
/// repository's): `NAME\tREPO\tINSTALLED\tICON`, the icon's key empty
/// for the one shared package glyph.
pub fn list_text(
    sig: &str,
    local: &str,
    made: u128,
    pkgs: &[Pkg],
    installed: &BTreeSet<String>,
) -> String {
    let mut seen = BTreeSet::new();
    let mut rows: Vec<&Pkg> = pkgs
        .iter()
        .filter(|p| seen.insert(p.name.as_str()))
        .collect();
    rows.sort_by(|a, b| {
        a.name
            .to_lowercase()
            .cmp(&b.name.to_lowercase())
            .then_with(|| a.name.cmp(&b.name))
    });
    let mut t = String::with_capacity(rows.len() * 28 + 128);
    let _ = writeln!(
        t,
        "{LIST_HEAD}{}\t{};local={}\tmade={made}",
        rows.len(),
        clean(sig),
        clean(local)
    );
    for p in rows {
        let _ = writeln!(
            t,
            "{}\t{}\t{}\t",
            clean(&p.name),
            clean(&p.repo),
            u8::from(installed.contains(&p.name))
        );
    }
    t
}

/// Whether a list's text was made from databases of `sig` and installed
/// packages of print `local`.
pub fn list_matches(text: &str, sig: &str, local: &str) -> bool {
    let first = text.lines().next().unwrap_or("");
    first
        .strip_prefix(LIST_HEAD)
        .and_then(|r| r.split('\t').nth(1))
        .is_some_and(|from| from == format!("{};local={}", clean(sig), clean(local)))
}

/// Now, in ms since 1970 (0 on a clock before it).
pub fn now_ms() -> u128 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_millis())
}

/// What [`make`] did.
#[derive(Debug, PartialEq, Eq)]
pub enum Made {
    /// No database was ever synced: nothing written.
    NoDb,
    /// The index and the list were both current.
    Kept,
    /// The list was written again from the index (a package installed or
    /// removed).
    List,
    /// The databases were read and both written.
    Both,
}

/// `text` written to `at` whole or not at all: a file of its own beside
/// it, readable by all, renamed over it.
fn write_whole(at: &Path, text: &str) -> Result<(), String> {
    use std::io::Write as _;
    use std::os::unix::fs::{OpenOptionsExt as _, PermissionsExt as _};
    let dir = at
        .parent()
        .ok_or_else(|| format!("{} has no folder", at.display()))?;
    std::fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    let name = at
        .file_name()
        .map_or_else(String::new, |n| n.to_string_lossy().into_owned());
    let tmp = dir.join(format!(".{name}.{}", std::process::id()));
    // One left by a run of the same number that was stopped (the hook's
    // timeout) is ours to replace.
    let _ = std::fs::remove_file(&tmp);
    let done = (|| {
        let mut f = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o644)
            .open(&tmp)?;
        f.write_all(text.as_bytes())?;
        // The umask may have narrowed it: readable by every account.
        f.set_permissions(std::fs::Permissions::from_mode(0o644))?;
        f.sync_all()?;
        std::fs::rename(&tmp, at)
    })();
    if let Err(e) = done {
        let _ = std::fs::remove_file(&tmp);
        return Err(format!("{}: {e}", at.display()));
    }
    Ok(())
}

/// The index at `index_at` and the list at `list_at` for the machine at
/// `root`, each written again (atomically, readable by all) only when
/// what it was made from changed.
///
/// # Errors
///
/// When a file cannot be written.
pub fn make(root: &Path, index_at: &Path, list_at: &Path) -> Result<Made, String> {
    let Some(sig) = signature(root) else {
        return Ok(Made::NoDb);
    };
    let local = local_print(root);
    let kept = std::fs::read_to_string(index_at)
        .ok()
        .and_then(|t| read_index(&t, &sig));
    let (pkgs, made) = if let Some(p) = kept {
        if std::fs::read_to_string(list_at).is_ok_and(|t| list_matches(&t, &sig, &local)) {
            return Ok(Made::Kept);
        }
        (p, Made::List)
    } else {
        let (p, bad) = crate::syncdb::read_all(root);
        for b in &bad {
            tell!("warning: {b}");
        }
        write_whole(index_at, &index_text(&sig, &p))?;
        (p, Made::Both)
    };
    write_whole(
        list_at,
        &list_text(&sig, &local, now_ms(), &pkgs, &installed_names(root)),
    )?;
    Ok(made)
}

/// What a search can read.
#[derive(Debug, PartialEq, Eq)]
pub enum Index {
    /// No database was ever synced: nothing to search yet.
    NoDb,
    Ready(Vec<Pkg>),
}

/// The index of `m`'s synced databases: the machine's own (the pacman
/// hook's, [`SYSTEM_INDEX`]) or the one in `cache` when it was made from
/// these databases, else read from them again (never pacman, ADR 0362)
/// and kept in `cache` (a cache that cannot be written is only slower).
/// A database that does not read leaves only its own packages out.
pub fn index<E: Exec>(m: &Machine<E>, cache: Option<&Path>) -> Index {
    index_with(m, cache, &mut |w| tell!("warning: {w}"))
}

/// [`index`], each database that does not read said through `warn`
/// (its packages left out, the others' kept), as [`make`] says them.
pub fn index_with<E: Exec>(
    m: &Machine<E>,
    cache: Option<&Path>,
    warn: &mut dyn FnMut(String),
) -> Index {
    let Some(sig) = signature(&m.root) else {
        return Index::NoDb;
    };
    let system = m.root.join(SYSTEM_INDEX);
    for c in std::iter::once(system.as_path()).chain(cache) {
        if let Ok(text) = std::fs::read_to_string(c)
            && let Some(pkgs) = read_index(&text, &sig)
        {
            return Index::Ready(pkgs);
        }
    }
    let (pkgs, bad) = crate::syncdb::read_all(&m.root);
    for b in bad {
        warn(b);
    }
    if let Some(c) = cache {
        let _ = write_whole(c, &index_text(&sig, &pkgs));
    }
    Index::Ready(pkgs)
}

/// The names of the installed packages, from the local database's
/// folders (`NAME-VERSION-RELEASE`): no file is opened.
pub fn installed_names(root: &Path) -> BTreeSet<String> {
    let Ok(rd) = std::fs::read_dir(root.join(LOCAL_DIR.trim_start_matches('/'))) else {
        return BTreeSet::new();
    };
    rd.filter_map(Result::ok)
        .filter(|e| e.file_type().is_ok_and(|t| t.is_dir()))
        .filter_map(|e| {
            let f = e.file_name().to_string_lossy().into_owned();
            let (rest, _rel) = f.rsplit_once('-')?;
            let (name, _ver) = rest.rsplit_once('-')?;
            (!name.is_empty()).then(|| name.to_owned())
        })
        .collect()
}

/// A search result.
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct Hit {
    pub name: String,
    pub repo: String,
    pub version: String,
    pub about: String,
    /// Its installed size, said.
    pub size: String,
    pub installed: bool,
    pub app: bool,
    /// The Install list's app it belongs to, when it does.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub curated: String,
}

/// How well `p` answers `words` (lowercase, at least one): lower is
/// better; `None` when a word is neither in its name nor its description.
fn tier(p: &Pkg, words: &[String], joined: &str, about: &str) -> Option<u8> {
    let in_name = words.iter().all(|w| p.name.contains(w.as_str()));
    if !in_name
        && !words
            .iter()
            .all(|w| p.name.contains(w.as_str()) || about.contains(w.as_str()))
    {
        return None;
    }
    Some(if p.name == joined {
        0
    } else if p.name.starts_with(joined) {
        1
    } else if in_name && p.app {
        2
    } else if in_name {
        3
    } else if p.app {
        4
    } else {
        5
    })
}

/// The packages of `pkgs` that answer `query`, best first, at most
/// `limit`, and how many answered in all. `repos` is pacman.conf's order
/// (the index's): among equals the first repository's comes first, as
/// pacman takes it.
pub fn search(
    pkgs: &[Pkg],
    query: &str,
    installed: &BTreeSet<String>,
    curated: &BTreeMap<String, String>,
    limit: usize,
) -> (Vec<Hit>, usize) {
    let words: Vec<String> = query.split_whitespace().map(str::to_lowercase).collect();
    if words.is_empty() {
        return (Vec::new(), 0);
    }
    let joined = words.join("-");
    let mut repos: Vec<&str> = Vec::new();
    for p in pkgs {
        if !repos.contains(&p.repo.as_str()) {
            repos.push(&p.repo);
        }
    }
    // A package in two repositories once, before it is matched: the copy
    // pacman takes, the first repository's.
    let mut seen = BTreeSet::new();
    let mut found: Vec<(u8, usize, usize, &Pkg)> = pkgs
        .iter()
        .filter(|p| seen.insert(p.name.as_str()))
        .filter_map(|p| {
            let t = tier(p, &words, &joined, &p.about.to_lowercase())?;
            let r = repos
                .iter()
                .position(|x| *x == p.repo)
                .unwrap_or(usize::MAX);
            // A shorter name is closer to the words; the descriptions'
            // matches keep the repositories' order.
            let len = if t <= 3 { p.name.len() } else { 0 };
            Some((t, len, r, p))
        })
        .collect();
    found.sort_by(|a, b| (a.0, a.1, a.2, &a.3.name).cmp(&(b.0, b.1, b.2, &b.3.name)));
    let total = found.len();
    let hits = found
        .into_iter()
        .take(limit)
        .map(|(_, _, _, p)| Hit {
            name: p.name.clone(),
            repo: p.repo.clone(),
            version: p.version.clone(),
            about: p.about.clone(),
            size: said(p.size),
            installed: installed.contains(&p.name),
            app: p.app,
            curated: curated.get(&p.name).cloned().unwrap_or_default(),
        })
        .collect();
    (hits, total)
}

/// Each package of the Install list, with its app's id.
pub fn curated_map(c: &Catalog) -> BTreeMap<String, String> {
    let mut out = BTreeMap::new();
    for a in &c.apps {
        for p in &a.packages {
            out.entry(p.clone()).or_insert_with(|| a.id.clone());
        }
    }
    out
}

/// Whether `root` has a way out: a default route, IPv4 or IPv6, on an
/// interface other than loopback.
pub fn online(root: &Path) -> bool {
    let read = |p: &str| std::fs::read_to_string(root.join(p)).unwrap_or_default();
    let v4 = read("proc/net/route").lines().skip(1).any(|l| {
        let f: Vec<&str> = l.split_whitespace().collect();
        f.len() > 2 && f[0] != "lo" && f[1] == "00000000"
    });
    let v6 = read("proc/net/ipv6_route").lines().any(|l| {
        let f: Vec<&str> = l.split_whitespace().collect();
        f.len() == 10 && f[0] == "00000000000000000000000000000000" && f[1] == "00" && f[9] != "lo"
    });
    v4 || v6
}

/// What a pacman holding its lock means, said; `None` when none does.
pub fn busy(root: &Path) -> Option<String> {
    root.join(PACMAN_LOCK.trim_start_matches('/'))
        .exists()
        .then(|| {
            "another install or update is running (pacman holds its lock); try again when it is done"
                .to_owned()
        })
}

/// Simurvan's own packages on `root` of `arch`: the base set, what
/// Simurvan placed or has had of it, the machine's hardware packages, and
/// Simurvan's own. Never offered for removal.
pub fn essentials(root: &Path, arch: Arch) -> BTreeSet<String> {
    let mut out: BTreeSet<String> = baseline::package_list(arch, baseline::BASE_TXT)
        .into_iter()
        .collect();
    let rec = baseline::read_record(root);
    out.extend(rec.packages);
    out.extend(rec.placed);
    out.extend(rec.placing);
    if let Ok(text) = std::fs::read_to_string(root.join(HARDWARE_PLAN.trim_start_matches('/')))
        && let Ok(v) = serde_json::from_str::<serde_json::Value>(&text)
    {
        for key in ["packages", "simurvan", "nonfree"] {
            if let Some(a) = v.get(key).and_then(serde_json::Value::as_array) {
                out.extend(a.iter().filter_map(|x| x.as_str().map(str::to_owned)));
            }
        }
    }
    out
}

/// An installed package, from its `desc`.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Local {
    pub name: String,
    pub version: String,
    pub about: String,
    pub size: u64,
    pub explicit: bool,
    pub depends: Vec<String>,
    pub provides: Vec<String>,
    /// It has a menu entry (`usr/share/applications/*.desktop`).
    pub app: bool,
}

fn bare(dep: &str) -> &str {
    dep.split(['=', '<', '>', ':']).next().unwrap_or(dep).trim()
}

/// Every installed package under `root`, by name, from the local
/// database's files.
pub fn local(root: &Path) -> BTreeMap<String, Local> {
    let Ok(rd) = std::fs::read_dir(root.join(LOCAL_DIR.trim_start_matches('/'))) else {
        return BTreeMap::new();
    };
    let mut out = BTreeMap::new();
    for d in rd.filter_map(Result::ok) {
        let Ok(desc) = std::fs::read_to_string(d.path().join("desc")) else {
            continue;
        };
        let mut p = Local {
            explicit: true,
            ..Local::default()
        };
        let mut section = "";
        for l in desc.lines().map(str::trim) {
            if l.starts_with('%') && l.ends_with('%') {
                section = l;
                continue;
            }
            if l.is_empty() {
                continue;
            }
            match section {
                "%NAME%" => l.clone_into(&mut p.name),
                "%VERSION%" => l.clone_into(&mut p.version),
                "%DESC%" => l.clone_into(&mut p.about),
                "%SIZE%" => p.size = l.parse().unwrap_or(0),
                "%REASON%" => p.explicit = l != "1",
                "%DEPENDS%" => p.depends.push(bare(l).to_owned()),
                "%PROVIDES%" => p.provides.push(bare(l).to_owned()),
                _ => {}
            }
        }
        p.app = std::fs::read_to_string(d.path().join("files")).is_ok_and(|f| {
            f.lines().any(|l| {
                l.strip_prefix("usr/share/applications/")
                    .is_some_and(|n| n.ends_with(".desktop") && !n.contains('/'))
            })
        });
        if !p.name.is_empty() {
            out.insert(p.name.clone(), p);
        }
    }
    out
}

/// Why `name` may not be removed by the person, or `None` when it may:
/// not installed, Simurvan's own, brought by another package, or needed
/// by an installed one that no other installed package serves.
pub fn refusal(
    name: &str,
    local: &BTreeMap<String, Local>,
    essentials: &BTreeSet<String>,
) -> Option<String> {
    refusal_among(name, &[name.to_owned()], local, essentials)
}

/// [`refusal`] for `name` when all of `leaving` go together: a package
/// that leaves too serves no requirement.
pub fn refusal_among(
    name: &str,
    leaving: &[String],
    local: &BTreeMap<String, Local>,
    essentials: &BTreeSet<String>,
) -> Option<String> {
    let Some(p) = local.get(name) else {
        return Some(format!("{name} is not installed"));
    };
    if essentials.contains(name) || name == "simurvan" || name.starts_with("simurvan-") {
        return Some(format!(
            "{name} is part of Simurvan: every machine keeps it"
        ));
    }
    if !p.explicit {
        return Some(format!(
            "{name} came with another package; it leaves with that one"
        ));
    }
    let mut gives: Vec<&str> = vec![name];
    gives.extend(p.provides.iter().map(String::as_str));
    // Another installed package that stays and gives `d`.
    let served = |d: &str| {
        local.values().any(|q| {
            q.name != name
                && !leaving.contains(&q.name)
                && (q.name == d || q.provides.iter().any(|x| x == d))
        })
    };
    let needs: Vec<&str> = local
        .values()
        .filter(|o| {
            o.name != name
                && o.depends
                    .iter()
                    .any(|d| gives.contains(&d.as_str()) && !served(d))
        })
        .map(|o| o.name.as_str())
        .collect();
    match needs.as_slice() {
        [] => None,
        [one] => Some(format!("{one} needs {name}; remove {one} first")),
        [one, rest @ ..] => Some(format!(
            "{one} and {} more need {name}; remove them first",
            rest.len()
        )),
    }
}

/// A row of "Installed by you".
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct Mine {
    pub name: String,
    pub title: String,
    pub version: String,
    pub about: String,
    pub size: String,
    pub app: bool,
    /// The Install list's app: removed as that app, its packages together.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub curated: String,
}

/// What the person installed: each installed app of the Install list once,
/// then every other package installed on purpose that is not Simurvan's
/// own, apps first, each A to Z.
pub fn mine(
    local: &BTreeMap<String, Local>,
    essentials: &BTreeSet<String>,
    c: &Catalog,
) -> Vec<Mine> {
    let mut out = Vec::new();
    let mut taken: BTreeSet<&str> = BTreeSet::new();
    for a in &c.apps {
        // Every package the app is, a vendor app's made one included
        // (ADR 0366), which names the row: its version is the app's.
        let owned = a.owned();
        let Some(main) = (if a.vendor.is_some() {
            owned.last()
        } else {
            owned.first()
        }) else {
            continue;
        };
        // A vendor app is there when its made package is (its unpacking
        // tool may have gone since); any other app when all its packages are.
        let there = if a.vendor.is_some() {
            local.contains_key(main)
        } else {
            owned.iter().all(|p| local.contains_key(p))
        };
        if there && owned.iter().any(|p| !essentials.contains(p)) {
            let first = &local[main];
            out.push(Mine {
                name: first.name.clone(),
                title: a.title.clone(),
                version: first.version.clone(),
                about: a.about.clone(),
                size: said(
                    owned
                        .iter()
                        .filter_map(|p| local.get(p))
                        .map(|l| l.size)
                        .sum(),
                ),
                app: true,
                curated: a.id.clone(),
            });
            for p in &owned {
                if let Some((k, _)) = local.get_key_value(p) {
                    taken.insert(k.as_str());
                }
            }
        }
    }
    let mut rest: Vec<&Local> = local
        .values()
        .filter(|p| p.explicit && !taken.contains(p.name.as_str()))
        .filter(|p| {
            !essentials.contains(&p.name)
                && p.name != "simurvan"
                && !p.name.starts_with("simurvan-")
        })
        .collect();
    rest.sort_by(|a, b| (!a.app, &a.name).cmp(&(!b.app, &b.name)));
    out.extend(rest.into_iter().map(|p| Mine {
        name: p.name.clone(),
        title: p.name.clone(),
        version: p.version.clone(),
        about: p.about.clone(),
        size: said(p.size),
        app: p.app,
        curated: String::new(),
    }));
    out
}

/// `pacman -Sp`/`-Rp --print-format "%n"` lines: one name each.
fn names(out: &str) -> Vec<String> {
    out.lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with(':') && !l.contains(' '))
        .map(str::to_owned)
        .collect()
}

/// What `info` says: the menu's JSON, a flag a fact.
#[allow(clippy::struct_excessive_bools)]
#[derive(Debug, Serialize, PartialEq, Eq)]
pub struct Info {
    pub name: String,
    pub repo: String,
    pub version: String,
    pub about: String,
    pub app: bool,
    pub installed: bool,
    pub online: bool,
    /// A pacman holds its lock: said, else empty.
    pub busy: String,
    /// Installing: the other packages that come with it.
    pub brings: Vec<String>,
    pub download: String,
    pub disk: String,
    /// Removing: may the person, and why not.
    pub removable: bool,
    pub why: String,
    /// The packages that leave with it (installed only for it).
    pub takes: Vec<String>,
    pub frees: String,
}

/// `info` for `name` on `m`.
///
/// # Errors
///
/// When it is in no enabled repository and not installed
/// ([`crate::EXIT_USAGE`]), or pacman cannot plan its install, with
/// pacman's words ([`crate::EXIT_FAILED`]).
pub fn info<E: Exec>(
    m: &Machine<E>,
    pkgs: &[Pkg],
    name: &str,
    essentials: &BTreeSet<String>,
) -> Result<Info, (u8, String)> {
    let local = local(&m.root);
    let sync = pkgs.iter().find(|p| p.name == name);
    let here = local.get(name);
    if sync.is_none() && here.is_none() {
        return Err((
            crate::EXIT_USAGE,
            format!(
                "no package \"{name}\" in the enabled repositories (simurvan apps search finds them)"
            ),
        ));
    }
    let mut i = Info {
        name: name.to_owned(),
        repo: sync.map(|p| p.repo.clone()).unwrap_or_default(),
        version: here
            .map(|p| p.version.clone())
            .or_else(|| sync.map(|p| p.version.clone()))
            .unwrap_or_default(),
        about: sync
            .map(|p| p.about.clone())
            .or_else(|| here.map(|p| p.about.clone()))
            .unwrap_or_default(),
        app: here.map_or_else(|| sync.is_some_and(|p| p.app), |p| p.app),
        installed: here.is_some(),
        online: online(&m.root),
        busy: busy(&m.root).unwrap_or_default(),
        brings: Vec::new(),
        download: String::new(),
        disk: String::new(),
        removable: false,
        why: String::new(),
        takes: Vec::new(),
        frees: String::new(),
    };
    let size_of = |n: &str| pkgs.iter().find(|p| p.name == n);
    if here.is_none() {
        // What pacman would install for it, read from the synced
        // databases (no root, no lock). pacman unable to plan it (a
        // dependency nowhere, a damaged database) is said, never taken
        // for "nothing else".
        let all = m
            .exec
            .output("pacman", &["-Sp", "--print-format", "%n", name])
            .map(|o| names(&o))
            .map_err(|e| {
                (
                    crate::EXIT_FAILED,
                    format!("pacman cannot install {name}: {e}"),
                )
            })?;
        if all.is_empty() {
            return Err((
                crate::EXIT_FAILED,
                format!("pacman cannot install {name}: it named nothing to install"),
            ));
        }
        let (mut down, mut disk) = (0, 0);
        for n in &all {
            if let Some(p) = size_of(n) {
                down += p.download;
                disk += p.size;
            }
        }
        i.brings = all.into_iter().filter(|n| n != name).collect();
        i.download = said(down);
        i.disk = said(disk);
    } else if let Some(why) = refusal(name, &local, essentials) {
        i.why = why;
    } else {
        match removal(m, &[name.to_owned()], essentials) {
            Err(why) => i.why = why,
            Ok(plan) => {
                i.removable = true;
                let gone = plan.unwrap_or_else(|| vec![name.to_owned()]);
                i.frees = said(
                    gone.iter()
                        .filter_map(|n| local.get(n))
                        .map(|p| p.size)
                        .sum(),
                );
                i.takes = gone.into_iter().filter(|n| n != name).collect();
            }
        }
    }
    Ok(i)
}

/// What removing all of `targets` together takes (`pacman -Rs` planned
/// for them at once): them and the packages installed only for them;
/// `Ok(None)` when that holds one of Simurvan's own, so only they may
/// leave.
///
/// # Errors
///
/// pacman cannot plan it (it checks every need, versions too, that the
/// names alone do not show): its words, and nothing may leave.
fn removal<E: Exec>(
    m: &Machine<E>,
    targets: &[String],
    essentials: &BTreeSet<String>,
) -> Result<Option<Vec<String>>, String> {
    let mut args = vec!["-Rsp", "--print-format", "%n"];
    args.extend(targets.iter().map(String::as_str));
    let all = m
        .exec
        .output("pacman", &args)
        .map(|o| names(&o))
        .map_err(|e| format!("pacman cannot remove {}: {e}", targets.join(" ")))?;
    if all.is_empty() {
        return Err(format!(
            "pacman cannot remove {}: it named nothing to remove",
            targets.join(" ")
        ));
    }
    Ok((!all.iter().any(|n| essentials.contains(n))).then_some(all))
}

#[derive(Serialize)]
struct Found<'a> {
    /// "ok", or "nodb" when no database was ever synced.
    state: &'a str,
    online: bool,
    busy: String,
    total: usize,
    results: Vec<Hit>,
}

fn catalog() -> Catalog {
    Catalog::load().unwrap_or_else(|_| Catalog {
        sections: Vec::new(),
        apps: Vec::new(),
    })
}

fn print_json<T: Serialize>(v: &T) -> ExitCode {
    match serde_json::to_string(v) {
        Ok(t) => crate::emit(&(t + "\n")).map_or_else(|c| c, |()| ExitCode::SUCCESS),
        Err(e) => {
            tell!("{e}");
            ExitCode::from(crate::EXIT_FAILED)
        }
    }
}

/// `simurvan apps search WORDS... [--json] [--limit N]`.
pub fn search_cmd(words: &[String], json: bool, limit: usize) -> ExitCode {
    let m = Machine::system();
    let query = words.join(" ");
    let (state, hits, total) = match index(&m, cache_path().as_deref()) {
        Index::NoDb => ("nodb", Vec::new(), 0),
        Index::Ready(pkgs) => {
            let (h, t) = search(
                &pkgs,
                &query,
                &installed_names(&m.root),
                &curated_map(&catalog()),
                limit,
            );
            ("ok", h, t)
        }
    };
    if json {
        return print_json(&Found {
            state,
            online: online(&m.root),
            busy: busy(&m.root).unwrap_or_default(),
            total,
            results: hits,
        });
    }
    if state == "nodb" {
        tell!("The package list is not downloaded yet: run `sudo simurvan update` once online.");
        return ExitCode::from(crate::EXIT_FAILED);
    }
    let mut t = String::new();
    for h in &hits {
        let _ = writeln!(
            t,
            "{}/{} {}{}\n    {}",
            h.repo,
            h.name,
            h.version,
            if h.installed { " [installed]" } else { "" },
            h.about
        );
    }
    if total > hits.len() {
        let _ = writeln!(
            t,
            "{} more; say more words to narrow it",
            total - hits.len()
        );
    }
    crate::emit(&t).map_or_else(|c| c, |()| ExitCode::SUCCESS)
}

/// `simurvan apps index [--system]`: the index and the Install page's
/// list made now if the databases (or, for the list, the installed
/// packages) changed. `--system` (root, the pacman hook) writes the
/// machine's own under /var/cache/simurvan; without it an account makes
/// its own in its cache, only when the machine's is missing or stale.
pub fn index_cmd(system: bool) -> ExitCode {
    let m = Machine::system();
    let started = std::time::Instant::now();
    let (index_at, list_at) = if system {
        if !m.is_root() {
            tell!("error: the machine's package index needs root (the pacman hook runs it)");
            return ExitCode::from(crate::EXIT_USAGE);
        }
        // Open to every account whatever the hook's umask: the files
        // alone being 0644 would not let them in.
        if let Err(e) = machine_cache_dir(&m.root) {
            tell!("{e}");
            return ExitCode::from(crate::EXIT_FAILED);
        }
        (m.root.join(SYSTEM_INDEX), m.root.join(SYSTEM_LIST))
    } else {
        let Some(c) = cache_path() else {
            tell!("error: no cache folder for this account (HOME is not set)");
            return ExitCode::from(crate::EXIT_FAILED);
        };
        let list = c.with_file_name("packages.list");
        (c, list)
    };
    let done = if system {
        make(&m.root, &index_at, &list_at).map(Some)
    } else {
        account_index(&m.root, &index_at, &list_at)
    };
    match done {
        Ok(None) => ExitCode::SUCCESS,
        Ok(Some(made)) => {
            if std::env::var_os("SIMURVAN_INDEX_TIME").is_some() {
                tell!("{made:?} in {} ms", started.elapsed().as_millis());
            }
            ExitCode::SUCCESS
        }
        Err(e) => {
            tell!("{e}");
            ExitCode::from(crate::EXIT_FAILED)
        }
    }
}

/// An account's index and list (`index_at`, `list_at` in its cache):
/// `None` when the machine's list is current for these databases and
/// installed packages, and the account's own list, older, is removed so
/// the page never shows it over the machine's; else [`make`] in the
/// cache.
///
/// # Errors
///
/// The account's list could not be removed, or [`make`]'s.
pub fn account_index(root: &Path, index_at: &Path, list_at: &Path) -> Result<Option<Made>, String> {
    if let Some(sig) = signature(root)
        && std::fs::read_to_string(root.join(SYSTEM_LIST))
            .is_ok_and(|t| list_matches(&t, &sig, &local_print(root)))
    {
        return match std::fs::remove_file(list_at) {
            Ok(()) => Ok(None),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(format!("{}: {e}", list_at.display())),
        };
    }
    make(root, index_at, list_at).map(Some)
}

/// The machine's own repository choices (ADR 0240): `MULTILIB=off` here
/// leaves Arch's [multilib] off.
pub const LOCAL_REPO_CONF: &str = "etc/simurvan/repo.conf";

/// `text` (a repo.conf) with its `MULTILIB=` lines made `MULTILIB=on`,
/// or the line added at its end.
pub fn multilib_on_text(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 12);
    let mut set = false;
    for l in text.lines() {
        if l.trim_start().starts_with("MULTILIB=") {
            if !set {
                out.push_str("MULTILIB=on\n");
                set = true;
            }
        } else {
            out.push_str(l);
            out.push('\n');
        }
    }
    if !set {
        out.push_str("MULTILIB=on\n");
    }
    out
}

/// Arch's 32-bit packages ([multilib]) on for `m`, which had
/// `MULTILIB=off`: the machine's repo.conf says on, pacman.conf gets the
/// section (`pacman-repo`), its database is synced and the Install page's
/// index made again.
///
/// # Errors
///
/// Not root, not `x86_64`, a pacman running, or a step failing (said).
pub fn multilib_on<E: Exec>(m: &Machine<E>) -> Result<(), String> {
    if m.arch != Arch::X86_64 {
        return Err("32-bit packages are for x86_64 machines only".into());
    }
    if let Some(b) = busy(&m.root) {
        return Err(b);
    }
    let at = m.root.join(LOCAL_REPO_CONF);
    let was = std::fs::read_to_string(&at).unwrap_or_default();
    write_whole(&at, &multilib_on_text(&was))?;
    let step = |program: &str, args: &[&str]| -> Result<(), String> {
        match m.exec.live(program, args) {
            Ok(0) => Ok(()),
            Ok(c) => Err(format!("{program} {} failed (exit {c})", args.join(" "))),
            Err(e) => Err(format!("{program}: {e}")),
        }
    };
    let conf = format!("/{}", PACMAN_CONF.trim_start_matches('/'));
    if let Err(e) = step("/usr/share/simurvan/bin/pacman-repo", &[&conf]) {
        // pacman.conf unchanged: the machine's choice put back as it was.
        let _ = write_whole(&at, &was);
        return Err(e);
    }
    step("pacman", &["-Sy", "--noconfirm"])?;
    make(
        &m.root,
        &m.root.join(SYSTEM_INDEX),
        &m.root.join(SYSTEM_LIST),
    )?;
    Ok(())
}

/// `simurvan apps multilib on`. Needs root.
pub fn multilib_cmd() -> ExitCode {
    let m = Machine::system();
    if !m.is_root() {
        tell!("error: turning on 32-bit packages needs root: run it with sudo");
        return ExitCode::from(crate::EXIT_USAGE);
    }
    match multilib_on(&m) {
        Ok(()) => {
            say!("32-bit packages are on");
            ExitCode::SUCCESS
        }
        Err(e) => {
            tell!("{e}");
            ExitCode::from(crate::EXIT_FAILED)
        }
    }
}

fn ready<E: Exec>(m: &Machine<E>) -> Vec<Pkg> {
    match index(m, cache_path().as_deref()) {
        Index::Ready(p) => p,
        Index::NoDb => Vec::new(),
    }
}

/// `simurvan apps info NAME [--json]`.
pub fn info_cmd(name: &str, json: bool) -> ExitCode {
    let m = Machine::system();
    let pkgs = ready(&m);
    let i = match info(&m, &pkgs, name, &essentials(&m.root, m.arch)) {
        Ok(i) => i,
        Err((code, e)) => {
            if json {
                // The menu's sheet says why it cannot go ahead.
                let _ = print_json(&serde_json::json!({"name": name, "failed": true, "why": e}));
            }
            tell!("{e}");
            return ExitCode::from(code);
        }
    };
    if json {
        return print_json(&i);
    }
    let mut t = format!("{} {} ({})\n  {}\n", i.name, i.version, i.repo, i.about);
    if i.installed {
        if i.removable {
            let _ = writeln!(
                t,
                "  removing frees {}; with it: {}",
                i.frees,
                i.takes.join(" ")
            );
        } else {
            let _ = writeln!(t, "  not removable: {}", i.why);
        }
    } else {
        let _ = writeln!(
            t,
            "  installing downloads {} and takes {}; {} more package(s) come with it",
            i.download,
            i.disk,
            i.brings.len()
        );
    }
    crate::emit(&t).map_or_else(|c| c, |()| ExitCode::SUCCESS)
}

/// `simurvan apps mine [--json]`.
pub fn mine_cmd(json: bool) -> ExitCode {
    let m = Machine::system();
    let rows = mine(&local(&m.root), &essentials(&m.root, m.arch), &catalog());
    if json {
        return print_json(&rows);
    }
    let mut t = String::new();
    for r in &rows {
        let _ = writeln!(t, "{:<28} {:<20} {}", r.title, r.version, r.size);
    }
    crate::emit(&t).map_or_else(|c| c, |()| ExitCode::SUCCESS)
}

/// Why installing `names` on `m` cannot start, or `None`: each must be a
/// package of the enabled repositories not installed yet, the machine
/// online, and no pacman running.
pub fn install_refusal<E: Exec>(
    m: &Machine<E>,
    pkgs: &[Pkg],
    names: &[String],
) -> Option<(u8, String)> {
    let have = installed_names(&m.root);
    for n in names {
        if !pkgs.iter().any(|p| &p.name == n) {
            return Some((
                crate::EXIT_USAGE,
                format!(
                    "no package \"{n}\" in the enabled repositories (simurvan apps search finds them)"
                ),
            ));
        }
        if have.contains(n) {
            return Some((crate::EXIT_FAILED, format!("{n} is installed already")));
        }
    }
    if !online(&m.root) {
        return Some((
            crate::EXIT_FAILED,
            "you are offline: installing needs the internet; nothing was changed".into(),
        ));
    }
    busy(&m.root).map(|b| (crate::EXIT_FAILED, b))
}

/// `simurvan apps add --package NAME...`. Needs root.
pub fn add_packages(names: &[String]) -> ExitCode {
    let m = Machine::system();
    if !m.is_root() {
        tell!("error: installing needs root: run it with sudo");
        return ExitCode::from(crate::EXIT_USAGE);
    }
    let pkgs = match index(&m, cache_path().as_deref()) {
        Index::Ready(p) => p,
        Index::NoDb => {
            tell!(
                "The package list is not downloaded yet: run `sudo simurvan update` once online."
            );
            return ExitCode::from(crate::EXIT_FAILED);
        }
    };
    if let Some((code, why)) = install_refusal(&m, &pkgs, names) {
        tell!("{why}");
        return ExitCode::from(code);
    }
    say!("Installing {}", names.join(" "));
    let code = crate::sys_cmds::update(false, true, None, names.to_vec(), false);
    if crate::sys_cmds::kept(code) {
        say!("Installed: {}", names.join(" "));
    }
    code
}

/// `simurvan apps remove --package NAME...`. Needs root.
pub fn remove_packages(names: &[String]) -> ExitCode {
    let m = Machine::system();
    if !m.is_root() {
        tell!("error: removing needs root: run it with sudo");
        return ExitCode::from(crate::EXIT_USAGE);
    }
    remove_on(&m, names)
}

/// [`remove_packages`] on `m`: under the update lock (refused at once
/// while it is held, an update or rollback is unfinished, or pacman
/// runs), what is installed read under it, each name checked
/// ([`refusal`]), then `pacman -Rns`, or `-Rn` when what would leave with
/// it holds one of Simurvan's own.
pub fn remove_on<E: Exec>(m: &Machine<E>, names: &[String]) -> ExitCode {
    let _lock = match update::lock_for_change(m) {
        Ok(l) => l,
        Err(e) => return crate::sys_cmds::fail(&e),
    };
    let local = local(&m.root);
    let ess = essentials(&m.root, m.arch);
    for n in names {
        if let Some(why) = refusal_among(n, names, &local, &ess) {
            tell!("Not removed: {why}.");
            return ExitCode::from(crate::EXIT_FAILED);
        }
    }
    // Planned for all of them at once: what they share leaves only when
    // none stays to need it, so one plan sees all that would go.
    let keep_deps = match removal(m, names, &ess) {
        Ok(plan) => plan.is_none(),
        Err(why) => {
            tell!("Not removed: {why}");
            return ExitCode::from(crate::EXIT_FAILED);
        }
    };
    say!("Removing {}", names.join(" "));
    let mut args = vec![if keep_deps { "-Rn" } else { "-Rns" }, "--noconfirm"];
    args.extend(names.iter().map(String::as_str));
    match m.exec.live("pacman", &args) {
        Ok(0) => {
            say!("Removed: {}", names.join(" "));
            ExitCode::SUCCESS
        }
        Ok(code) => {
            tell!("pacman {}: exit {code}", args.join(" "));
            ExitCode::from(crate::EXIT_FAILED)
        }
        Err(e) => {
            tell!("pacman: {e}");
            ExitCode::from(crate::EXIT_FAILED)
        }
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]
    use super::*;
    use std::cell::RefCell;

    /// A stand-in sync database as `pacman -Si` says it.
    const SI: &str = "\
Repository      : core
Name            : bash
Version         : 5.2.037-1
Description     : The GNU Bourne Again shell
Depends On      : readline  glibc
Download Size   : 1.80 MiB
Installed Size  : 9.20 MiB

Repository      : extra
Name            : firefox
Version         : 134.0-1
Description     : Fast, Private & Safe Web Browser
Depends On      : gtk3  libxt  nss
Download Size   : 70.00 MiB
Installed Size  : 260.00 MiB

Repository      : extra
Name            : firefox-i18n-fa
Version         : 134.0-1
Description     : Persian language pack for Firefox
Depends On      : firefox
Download Size   : 500.00 KiB
Installed Size  : 600.00 KiB

Repository      : extra
Name            : python-firefox-tools
Version         : 1.0-1
Description     : Scripts that drive firefox
Depends On      : python  gtk3
Download Size   : 40.00 KiB
Installed Size  : 120.00 KiB

Repository      : extra
Name            : librewolf-like-browser
Version         : 2.0-1
Description     : A web browser built from firefox
                  with telemetry removed
Depends On      : gtk3
Download Size   : 60.00 MiB
Installed Size  : 240.00 MiB

Repository      : extra
Name            : gimp
Version         : 3.0.0-1
Description     : GNU Image Manipulation Program
Depends On      : gtk3  babl
Download Size   : 20.00 MiB
Installed Size  : 100.00 MiB

Repository      : simurvan
Name            : gimp
Version         : 3.0.0-2
Description     : GNU Image Manipulation Program (rebuilt)
Depends On      : gtk3
Download Size   : 20.00 MiB
Installed Size  : 100.00 MiB

Repository      : simurvan
Name            : simurvan-greeter
Version         : 1.0-1
Description     : The Simurvan greeter
Depends On      : None
Download Size   : 1.00 MiB
Installed Size  : 2.00 MiB

";

    fn ready(i: Index) -> Vec<Pkg> {
        match i {
            Index::Ready(p) => p,
            Index::NoDb => Vec::new(),
        }
    }

    fn set(v: &[&str]) -> BTreeSet<String> {
        v.iter().map(|s| (*s).to_owned()).collect()
    }
    fn names_of(h: &[Hit]) -> Vec<&str> {
        h.iter().map(|h| h.name.as_str()).collect()
    }

    #[test]
    fn the_databases_are_read_whole_with_sizes_and_apps() {
        let p = parse_si(SI);
        assert_eq!(p.len(), 8);
        let ff = &p[1];
        assert_eq!(
            (ff.repo.as_str(), ff.name.as_str(), ff.version.as_str()),
            ("extra", "firefox", "134.0-1")
        );
        assert_eq!(ff.download, 70 * 1_048_576);
        assert_eq!(ff.size, 260 * 1_048_576);
        assert!(ff.app, "gtk3 makes it an app");
        assert!(!p[0].app, "bash is no app");
        assert!(
            !p[3].app,
            "a language's module is no app, whatever it links"
        );
        assert!(p[2].size == 600 * 1024 && !p[2].app);
        assert_eq!(
            p[4].about,
            "A web browser built from firefox with telemetry removed"
        );
        assert_eq!(said(p[1].size), "260 MB");
        assert_eq!(bytes("1.50 GiB"), 1_610_612_736);
        assert_eq!(bytes("12 B"), 12);
        assert_eq!(bytes("nothing"), 0);
    }

    #[test]
    fn results_rank_the_name_then_its_start_then_apps_then_descriptions() {
        let p = parse_si(SI);
        let none = BTreeSet::new();
        let (h, total) = search(&p, "firefox", &none, &BTreeMap::new(), LIMIT);
        assert_eq!(
            names_of(&h),
            [
                "firefox",
                "firefox-i18n-fa",
                "python-firefox-tools",
                "librewolf-like-browser"
            ]
        );
        assert_eq!(total, 4);
        // Every word must be there, in the name or the description; case
        // is not minded.
        let (h, _) = search(&p, "Web BROWSER", &none, &BTreeMap::new(), LIMIT);
        assert_eq!(names_of(&h), ["firefox", "librewolf-like-browser"]);
        // Words that join into a name: that name first.
        let (h, _) = search(&p, "firefox i18n", &none, &BTreeMap::new(), LIMIT);
        assert_eq!(h[0].name, "firefox-i18n-fa");
        assert_eq!(
            search(&p, "  ", &none, &BTreeMap::new(), LIMIT).0,
            Vec::<Hit>::new()
        );
        assert_eq!(
            search(&p, "nowhere", &none, &BTreeMap::new(), LIMIT).0,
            Vec::<Hit>::new()
        );
        // The limit cuts the list, never the count.
        let (h, total) = search(&p, "firefox", &none, &BTreeMap::new(), 2);
        assert_eq!((h.len(), total), (2, 4));
    }

    #[test]
    fn installed_packages_are_marked_and_a_package_in_two_repositories_shows_once() {
        let p = parse_si(SI);
        let have = set(&["gimp"]);
        let cur: BTreeMap<String, String> = [("gimp".to_owned(), "gimp".to_owned())].into();
        let (h, total) = search(&p, "gimp", &have, &cur, LIMIT);
        assert_eq!(total, 1);
        assert_eq!(h[0].repo, "extra", "pacman.conf's first repository wins");
        assert!(h[0].installed && h[0].app);
        assert_eq!(h[0].curated, "gimp");
        assert_eq!(h[0].size, "100 MB");
    }

    /// A machine with `pacman.conf` turning on `repos` and a synced
    /// database for each (`pkgs` per repository).
    type Fixture<'a> = &'a [(&'a str, &'a str, &'a str, &'a [&'a str])];

    fn synced(root: &Path, dbs: &[(&str, Fixture)]) {
        let sync = root.join("var/lib/pacman/sync");
        std::fs::create_dir_all(&sync).unwrap();
        std::fs::create_dir_all(root.join("etc")).unwrap();
        let mut conf = String::from("[options]\n");
        for (repo, pkgs) in dbs {
            let _ = write!(conf, "[{repo}]\nServer = x\n");
            std::fs::write(
                sync.join(format!("{repo}.db")),
                crate::syncdb::tests::db(pkgs),
            )
            .unwrap();
        }
        std::fs::write(root.join("etc/pacman.conf"), conf).unwrap();
    }

    #[test]
    fn the_index_is_read_from_the_databases_and_kept_until_one_changes() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        // pacman is never asked: a call would fail the test.
        let m = Machine {
            root: root.to_path_buf(),
            exec: Script::new(&[]),
            arch: Arch::X86_64,
        };
        let cache = root.join("cache/simurvan/packages.tsv");
        // Never synced: nothing to search.
        assert_eq!(index(&m, Some(&cache)), Index::NoDb);
        synced(
            root,
            &[
                (
                    "core",
                    &[("bash", "5.2-1", "The GNU Bourne Again shell", &["glibc"])],
                ),
                (
                    "extra",
                    &[(
                        "firefox",
                        "134.0-1",
                        "Fast, Private & Safe Web Browser",
                        &["gtk3"],
                    )],
                ),
            ],
        );
        let first = ready(index(&m, Some(&cache)));
        let got: Vec<(&str, &str, bool)> = first
            .iter()
            .map(|p| (p.repo.as_str(), p.name.as_str(), p.app))
            .collect();
        assert_eq!(got, [("core", "bash", false), ("extra", "firefox", true)]);
        assert_eq!(m.exec.ran(), Vec::<String>::new());
        // Read back from the cache, not the databases: a cache of the
        // same databases holding one other package is what comes back.
        let sig = signature(root).unwrap();
        let fake = [Pkg {
            repo: "core".into(),
            name: "from-the-cache".into(),
            ..Pkg::default()
        }];
        std::fs::write(&cache, index_text(&sig, &fake)).unwrap();
        assert_eq!(ready(index(&m, Some(&cache))), fake);
        // A sync changes a database: read again.
        synced(
            root,
            &[
                (
                    "core",
                    &[("bash", "5.3-1", "The GNU Bourne Again shell", &["glibc"])],
                ),
                (
                    "extra",
                    &[(
                        "firefox",
                        "135.0-1",
                        "Fast, Private & Safe Web Browser, newer",
                        &["gtk3"],
                    )],
                ),
            ],
        );
        let again = ready(index(&m, Some(&cache)));
        assert_eq!(again[0].version, "5.3-1");
        // An index of other databases is not read.
        assert!(read_index(&std::fs::read_to_string(&cache).unwrap(), "other").is_none());
    }

    #[test]
    fn the_machines_own_index_is_read_first_and_the_accounts_is_not_written() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        let m = Machine {
            root: root.to_path_buf(),
            exec: Script::new(&[]),
            arch: Arch::X86_64,
        };
        synced(root, &[("core", &[("bash", "5.2-1", "shell", &[])])]);
        let sys = root.join(SYSTEM_INDEX);
        let list = root.join(SYSTEM_LIST);
        assert_eq!(make(root, &sys, &list).unwrap(), Made::Both);
        let cache = root.join("home/cache/simurvan/packages.tsv");
        let p = ready(index(&m, Some(&cache)));
        assert_eq!(p[0].name, "bash");
        assert!(
            !cache.exists(),
            "the machine's index was current: nothing of the account's written"
        );
    }

    #[test]
    fn the_list_is_every_package_a_to_z_once_with_its_state() {
        let mk = |repo: &str, name: &str| Pkg {
            repo: repo.into(),
            name: name.into(),
            ..Pkg::default()
        };
        let pkgs = [
            mk("core", "zsh"),
            mk("core", "bash"),
            mk("extra", "Abiword"),
            mk("extra", "bash"),
            mk("multilib", "lib32-glibc"),
        ];
        let t = list_text("SIG", "LOCAL", 1_767_000_000_123, &pkgs, &set(&["bash"]));
        let lines: Vec<&str> = t.lines().collect();
        // Its head says when it was made (ms since 1970), so the page
        // shows the newer of the machine's list and the account's own.
        assert_eq!(
            lines[0],
            format!("{LIST_HEAD}4\tSIG;local=LOCAL\tmade=1767000000123")
        );
        // A to Z whatever the case, one row per name: the copy pacman
        // takes, pacman.conf's first repository's. The last field is the
        // icon's key: empty for the one shared package glyph.
        assert_eq!(
            &lines[1..],
            [
                "Abiword\textra\t0\t",
                "bash\tcore\t1\t",
                "lib32-glibc\tmultilib\t0\t",
                "zsh\tcore\t0\t"
            ]
        );
        assert!(list_matches(&t, "SIG", "LOCAL"));
        assert!(!list_matches(&t, "SIG", "OTHER"));
        assert!(!list_matches(&t, "OTHER", "LOCAL"));
        assert!(!list_matches("", "SIG", "LOCAL"));
    }

    #[test]
    fn the_machines_cache_folder_is_open_to_every_account() {
        use std::os::unix::fs::PermissionsExt as _;
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        // Made by a run under umask 0077, or left so: opened to 0755.
        let dir = root.join("var/cache/simurvan");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700)).unwrap();
        machine_cache_dir(root).unwrap();
        let mode = std::fs::metadata(&dir).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o755);
        // Missing: made, open.
        std::fs::remove_dir(&dir).unwrap();
        machine_cache_dir(root).unwrap();
        let mode = std::fs::metadata(&dir).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode, 0o755);
    }

    #[test]
    fn a_search_read_from_the_databases_says_one_that_does_not_read() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        let m = Machine {
            root: root.to_path_buf(),
            exec: Script::new(&[]),
            arch: Arch::X86_64,
        };
        synced(
            root,
            &[("core", &[("bash", "5.2-1", "shell", &[])]), ("extra", &[])],
        );
        std::fs::write(root.join("var/lib/pacman/sync/extra.db"), "not a database").unwrap();
        let mut said = Vec::new();
        let p = ready(index_with(&m, None, &mut |w| said.push(w)));
        let names: Vec<&str> = p.iter().map(|p| p.name.as_str()).collect();
        assert_eq!(names, ["bash"]);
        assert_eq!(said.len(), 1, "{said:?}");
        assert!(said[0].contains("extra.db"), "{said:?}");
    }

    #[test]
    fn a_list_says_when_it_was_made() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        let list = root.join(SYSTEM_LIST);
        synced(root, &[("core", &[("bash", "5.2-1", "shell", &[])])]);
        let before = now_ms();
        make(root, &root.join(SYSTEM_INDEX), &list).unwrap();
        let t = std::fs::read_to_string(&list).unwrap();
        let made: u128 = t
            .lines()
            .next()
            .and_then(|l| l.rsplit_once("\tmade="))
            .and_then(|(_, v)| v.parse().ok())
            .unwrap();
        assert!(made >= before && made <= now_ms(), "{t}");
    }

    #[test]
    fn an_accounts_list_goes_once_the_machines_is_current() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        let cache = root.join("home/a/.cache/simurvan");
        let (index_at, list_at) = (cache.join("packages.tsv"), cache.join("packages.list"));
        synced(root, &[("core", &[("bash", "5.2-1", "shell", &[])])]);
        // No machine list yet: the account makes its own.
        assert_eq!(
            account_index(root, &index_at, &list_at).unwrap(),
            Some(Made::Both)
        );
        assert!(list_at.exists());
        // The hook made the machine's for these databases: the account's
        // own, now older, goes, so it can never show over it.
        make(root, &root.join(SYSTEM_INDEX), &root.join(SYSTEM_LIST)).unwrap();
        assert_eq!(account_index(root, &index_at, &list_at).unwrap(), None);
        assert!(!list_at.exists(), "the account's list stayed");
        // Gone already: still nothing to do, no error.
        assert_eq!(account_index(root, &index_at, &list_at).unwrap(), None);
        // A sync with no transaction: the machine's is stale, the
        // account's own is made again.
        synced(root, &[("core", &[("bash", "5.3-1", "shell", &[])])]);
        assert_eq!(
            account_index(root, &index_at, &list_at).unwrap(),
            Some(Made::Both)
        );
        assert!(list_at.exists());
    }

    #[test]
    fn make_writes_both_files_readable_by_all_and_again_only_what_changed() {
        use std::os::unix::fs::PermissionsExt as _;
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        let sys = root.join(SYSTEM_INDEX);
        let list = root.join(SYSTEM_LIST);
        // Never synced: nothing written, no error (the hook goes on).
        assert_eq!(make(root, &sys, &list).unwrap(), Made::NoDb);
        assert!(!sys.exists() && !list.exists());
        // A file left by a stopped run of this same number is replaced.
        std::fs::create_dir_all(sys.parent().unwrap()).unwrap();
        let stale = sys.with_file_name(format!(".packages.tsv.{}", std::process::id()));
        std::fs::write(&stale, "half").unwrap();
        synced(
            root,
            &[
                ("core", &[("bash", "5.2-1", "shell", &[])]),
                (
                    "extra",
                    &[
                        ("gimp", "3.0-1", "images", &["gtk3"]),
                        ("bash", "5.3-1", "newer", &[]),
                    ],
                ),
            ],
        );
        assert_eq!(make(root, &sys, &list).unwrap(), Made::Both);
        for f in [&sys, &list] {
            let mode = std::fs::metadata(f).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode, 0o644, "{f:?}");
        }
        let dir = std::fs::read_dir(sys.parent().unwrap()).unwrap().count();
        assert_eq!(dir, 2, "no temporary file left beside them");
        let t = std::fs::read_to_string(&list).unwrap();
        assert!(t.contains("\nbash\tcore\t0\t\n"), "{t}");
        assert_eq!(make(root, &sys, &list).unwrap(), Made::Kept);
        // bash installed: the list again, from the index.
        std::fs::create_dir_all(root.join("var/lib/pacman/local/bash-5.2-1")).unwrap();
        let local = root.join("var/lib/pacman/local");
        let later = std::time::SystemTime::now() + std::time::Duration::from_secs(5);
        std::fs::File::open(&local)
            .unwrap()
            .set_modified(later)
            .unwrap();
        assert_eq!(make(root, &sys, &list).unwrap(), Made::List);
        let t = std::fs::read_to_string(&list).unwrap();
        assert!(t.contains("\nbash\tcore\t1\t\n"), "{t}");
        // A damaged list is written again; a sync reads the databases.
        std::fs::write(&list, "garbage").unwrap();
        assert_eq!(make(root, &sys, &list).unwrap(), Made::List);
        synced(
            root,
            &[(
                "core",
                &[
                    ("bash", "5.4-1", "shell", &[]),
                    ("nano", "8-1", "editor", &[]),
                ],
            )],
        );
        assert_eq!(make(root, &sys, &list).unwrap(), Made::Both);
        assert!(
            std::fs::read_to_string(&list)
                .unwrap()
                .contains("\nnano\tcore\t0\t\n")
        );
    }

    #[test]
    fn multilib_on_sets_the_line_turns_the_section_on_syncs_and_indexes() {
        assert_eq!(multilib_on_text(""), "MULTILIB=on\n");
        assert_eq!(
            multilib_on_text("REPO_CHANNEL=stable\nMULTILIB=off\n# x\nMULTILIB=off\n"),
            "REPO_CHANNEL=stable\nMULTILIB=on\n# x\n"
        );
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        synced(root, &[("core", &[("bash", "5.2-1", "shell", &[])])]);
        std::fs::create_dir_all(root.join("etc/simurvan")).unwrap();
        std::fs::write(
            root.join(LOCAL_REPO_CONF),
            "REPO_CHANNEL=stable\nMULTILIB=off\n",
        )
        .unwrap();
        let m = Machine {
            root: root.to_path_buf(),
            exec: Script::new(&[]),
            arch: Arch::X86_64,
        };
        multilib_on(&m).unwrap();
        assert_eq!(
            std::fs::read_to_string(root.join(LOCAL_REPO_CONF)).unwrap(),
            "REPO_CHANNEL=stable\nMULTILIB=on\n"
        );
        assert_eq!(
            m.exec.ran(),
            [
                "/usr/share/simurvan/bin/pacman-repo /etc/pacman.conf",
                "pacman -Sy --noconfirm"
            ]
        );
        assert!(
            root.join(SYSTEM_LIST).exists(),
            "the list made again after the sync"
        );
        // A pacman running: refused, nothing changed.
        std::fs::write(root.join(LOCAL_REPO_CONF), "MULTILIB=off\n").unwrap();
        std::fs::write(root.join("var/lib/pacman/db.lck"), "").unwrap();
        assert!(multilib_on(&m).is_err());
        assert_eq!(
            std::fs::read_to_string(root.join(LOCAL_REPO_CONF)).unwrap(),
            "MULTILIB=off\n"
        );
        // aarch64 never.
        let arm = Machine {
            root: root.to_path_buf(),
            exec: Script::new(&[]),
            arch: Arch::Aarch64,
        };
        assert!(multilib_on(&arm).unwrap_err().contains("x86_64"));
    }

    #[test]
    fn offline_and_a_held_lock_are_said() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        std::fs::create_dir_all(root.join("proc/net")).unwrap();
        let head =
            "Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\tMTU\tWindow\tIRTT\n";
        std::fs::write(
            root.join("proc/net/route"),
            format!("{head}lo\t00000000\t00000000\t0001\n"),
        )
        .unwrap();
        assert!(!online(root), "only loopback: offline");
        std::fs::write(
            root.join("proc/net/route"),
            format!("{head}wlan0\t0001A8C0\t00000000\t0001\nwlan0\t00000000\t0101A8C0\t0003\n"),
        )
        .unwrap();
        assert!(online(root));
        std::fs::write(root.join("proc/net/route"), head).unwrap();
        std::fs::write(
            root.join("proc/net/ipv6_route"),
            "00000000000000000000000000000000 00 00000000000000000000000000000000 00 fe800000000000000000000000000001 00000400 00000001 00000000 00000003    eth0\n",
        )
        .unwrap();
        assert!(online(root), "an IPv6 default route counts");
        assert!(busy(root).is_none());
        std::fs::create_dir_all(root.join("var/lib/pacman")).unwrap();
        std::fs::write(root.join("var/lib/pacman/db.lck"), "").unwrap();
        assert!(busy(root).unwrap().contains("holds its lock"));
    }

    fn pkg(root: &Path, name: &str, ver: &str, explicit: bool, depends: &[&str], desktop: bool) {
        let d = root.join(format!("var/lib/pacman/local/{name}-{ver}"));
        std::fs::create_dir_all(&d).unwrap();
        let mut desc = format!(
            "%NAME%\n{name}\n\n%VERSION%\n{ver}\n\n%DESC%\nabout {name}\n\n%SIZE%\n10485760\n\n"
        );
        if !explicit {
            desc.push_str("%REASON%\n1\n\n");
        }
        if !depends.is_empty() {
            let _ = write!(desc, "%DEPENDS%\n{}\n\n", depends.join("\n"));
        }
        std::fs::write(d.join("desc"), desc).unwrap();
        let files = if desktop {
            format!("%FILES%\nusr/\nusr/share/applications/{name}.desktop\n")
        } else {
            "%FILES%\nusr/\nusr/bin/x\n".to_owned()
        };
        std::fs::write(d.join("files"), files).unwrap();
    }

    #[test]
    fn simurvans_own_a_dependency_and_a_needed_package_are_never_removed() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        pkg(root, "neovim", "0.10-1", true, &[], true);
        pkg(root, "simurvan-greeter", "1.0-1", true, &[], false);
        pkg(root, "firefox", "134.0-1", true, &["gtk3"], true);
        pkg(root, "gtk3", "3.24-1", false, &[], false);
        pkg(root, "zenity", "4.0-1", true, &["gtk3"], true);
        pkg(root, "nvidia-utils", "560-1", true, &[], false);
        pkg(
            root,
            "firefox-i18n-fa",
            "134.0-1",
            true,
            &["firefox"],
            false,
        );
        pkg(root, "htop", "3.3-1", true, &[], false);
        std::fs::create_dir_all(root.join("var/lib/simurvan")).unwrap();
        std::fs::write(
            root.join("var/lib/simurvan/hardware-plan.json"),
            r#"{"packages":["nvidia-utils"],"simurvan":[],"nonfree":[]}"#,
        )
        .unwrap();
        let l = local(root);
        assert_eq!(installed_names(root), l.keys().cloned().collect());
        let ess = essentials(root, Arch::X86_64);
        assert!(
            refusal("neovim", &l, &ess)
                .unwrap()
                .contains("part of Simurvan"),
            "base set"
        );
        assert!(
            refusal("simurvan-greeter", &l, &ess)
                .unwrap()
                .contains("part of Simurvan")
        );
        assert!(
            refusal("nvidia-utils", &l, &ess)
                .unwrap()
                .contains("part of Simurvan"),
            "hardware"
        );
        assert!(
            refusal("gtk3", &l, &ess)
                .unwrap()
                .contains("came with another package")
        );
        assert_eq!(
            refusal("firefox", &l, &ess).unwrap(),
            "firefox-i18n-fa needs firefox; remove firefox-i18n-fa first"
        );
        assert!(refusal("nope", &l, &ess).unwrap().contains("not installed"));
        assert_eq!(refusal("zenity", &l, &ess), None);
        assert_eq!(refusal("htop", &l, &ess), None);

        // Installed by you: what the person put there, apps first.
        let c = Catalog::parse(crate::apps::CATALOG).unwrap();
        let rows = mine(&l, &ess, &c);
        let n: Vec<&str> = rows.iter().map(|r| r.name.as_str()).collect();
        assert!(
            n.contains(&"zenity") && n.contains(&"htop") && n.contains(&"firefox-i18n-fa"),
            "{n:?}"
        );
        assert!(
            !n.iter()
                .any(|x| ["neovim", "gtk3", "simurvan-greeter", "nvidia-utils"].contains(x)),
            "{n:?}"
        );
        let zen = n.iter().position(|x| *x == "zenity").unwrap();
        let htop = n.iter().position(|x| *x == "htop").unwrap();
        assert!(zen < htop, "apps first: {n:?}");
        let ff = rows.iter().find(|r| r.name == "firefox").unwrap();
        assert_eq!(
            (ff.curated.as_str(), ff.title.as_str()),
            ("firefox", "Firefox"),
            "an app of the list once, by its name"
        );
    }

    #[test]
    fn a_vendor_app_is_installed_by_you_with_its_made_package() {
        let pkg = |name: &str, version: &str, explicit: bool| {
            (
                name.to_owned(),
                Local {
                    name: name.to_owned(),
                    version: version.to_owned(),
                    about: String::new(),
                    size: 1024,
                    explicit,
                    depends: Vec::new(),
                    provides: Vec::new(),
                    app: false,
                },
            )
        };
        let c = Catalog::parse(crate::apps::CATALOG).unwrap();
        let l: BTreeMap<String, Local> = [
            pkg("simurvan-vendor-claude-code", "2.1.352-1", true),
            pkg("squashfs-tools", "4.7-1", true),
        ]
        .into_iter()
        .collect();
        let rows = mine(&l, &BTreeSet::new(), &c);
        let cc = rows
            .iter()
            .find(|r| r.curated == "claude-code")
            .expect("Claude Code in Installed by you");
        // Removable from the page: its made package named, its version.
        assert_eq!(
            (cc.name.as_str(), cc.version.as_str()),
            ("simurvan-vendor-claude-code", "2.1.352-1")
        );
        // LM Studio's unsquashfs alone is not LM Studio.
        assert!(!rows.iter().any(|r| r.curated == "lm-studio"), "{rows:?}");
        let mut l = l;
        l.extend([pkg("simurvan-vendor-lm-studio", "0.4.32.3-1", true)]);
        let rows = mine(&l, &BTreeSet::new(), &c);
        let lms = rows.iter().find(|r| r.curated == "lm-studio").unwrap();
        assert_eq!(lms.name, "simurvan-vendor-lm-studio");
        assert_eq!(lms.size, said(2048));
        assert!(
            !rows
                .iter()
                .any(|r| r.name == "squashfs-tools" && r.curated.is_empty()),
            "{rows:?}"
        );
        // Its unpacking tool removed since: LM Studio is still there.
        l.remove("squashfs-tools");
        let rows = mine(&l, &BTreeSet::new(), &c);
        let lms = rows
            .iter()
            .find(|r| r.curated == "lm-studio")
            .expect("still listed");
        assert_eq!(lms.size, said(1024));
    }

    /// Answers each program line from its table; records them.
    struct Script {
        answers: Vec<(String, Result<String, ()>)>,
        ran: RefCell<Vec<String>>,
    }
    impl Script {
        fn new(a: &[(&str, Result<String, ()>)]) -> Self {
            Self {
                answers: a
                    .iter()
                    .map(|(k, v)| ((*k).to_owned(), v.clone()))
                    .collect(),
                ran: RefCell::new(Vec::new()),
            }
        }
        fn ran(&self) -> Vec<String> {
            self.ran.borrow().clone()
        }
    }
    impl Exec for Script {
        fn output(&self, program: &str, args: &[&str]) -> Result<String, simurvan_system::Error> {
            let line = format!("{program} {}", args.join(" "));
            self.ran.borrow_mut().push(line.clone());
            match self.answers.iter().find(|(k, _)| *k == line) {
                Some((_, Ok(v))) => Ok(v.clone()),
                _ => Err(simurvan_system::Error::Failed {
                    program: program.to_owned(),
                    code: Some(1),
                    stderr: String::new(),
                }),
            }
        }
        fn live(&self, program: &str, args: &[&str]) -> Result<i32, simurvan_system::Error> {
            self.ran
                .borrow_mut()
                .push(format!("{program} {}", args.join(" ")));
            Ok(0)
        }
    }

    #[test]
    fn info_says_what_an_install_brings_and_what_a_removal_frees() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        pkg(root, "zenity", "4.0-1", true, &["gtk3"], true);
        pkg(root, "gtk3", "3.24-1", false, &[], false);
        let m = Machine {
            root: root.to_path_buf(),
            exec: Script::new(&[
                (
                    "pacman -Sp --print-format %n firefox",
                    Ok("firefox-i18n-fa\nfirefox\n".to_owned()),
                ),
                (
                    "pacman -Rsp --print-format %n zenity",
                    Ok("zenity\ngtk3\n".to_owned()),
                ),
            ]),
            arch: Arch::X86_64,
        };
        let p = parse_si(SI);
        let i = info(&m, &p, "firefox", &BTreeSet::new()).unwrap();
        assert!(!i.installed && i.app && !i.online);
        assert_eq!(i.brings, ["firefox-i18n-fa"]);
        assert_eq!((i.download.as_str(), i.disk.as_str()), ("70 MB", "261 MB"));
        let i = info(&m, &p, "zenity", &BTreeSet::new()).unwrap();
        assert!(i.installed && i.removable, "{i:?}");
        assert_eq!(i.takes, ["gtk3"]);
        assert_eq!(i.frees, "20 MB");
        // What would leave holds one of Simurvan's own: only it leaves.
        let i = info(&m, &p, "zenity", &set(&["gtk3"])).unwrap();
        assert_eq!((i.takes.len(), i.frees.as_str()), (0, "10 MB"), "{i:?}");
        assert!(info(&m, &p, "nowhere", &BTreeSet::new()).is_err());
    }

    #[test]
    fn an_install_is_refused_offline_while_pacman_runs_and_for_unknown_names() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        pkg(root, "gimp", "3.0.0-1", true, &["gtk3"], true);
        let m = Machine {
            root: root.to_path_buf(),
            exec: Script::new(&[]),
            arch: Arch::X86_64,
        };
        let p = parse_si(SI);
        let names = |v: &[&str]| v.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>();
        let r = install_refusal(&m, &p, &names(&["nowhere"])).unwrap();
        assert_eq!(r.0, crate::EXIT_USAGE);
        let r = install_refusal(&m, &p, &names(&["gimp"])).unwrap();
        assert!(r.1.contains("installed already"));
        let r = install_refusal(&m, &p, &names(&["firefox"])).unwrap();
        assert!(r.1.contains("offline"), "{r:?}");
        std::fs::create_dir_all(root.join("proc/net")).unwrap();
        std::fs::write(
            root.join("proc/net/route"),
            "Iface\tDestination\neth0\t00000000\t0101A8C0\n",
        )
        .unwrap();
        assert_eq!(install_refusal(&m, &p, &names(&["firefox"])), None);
        std::fs::write(root.join("var/lib/pacman/db.lck"), "").unwrap();
        let r = install_refusal(&m, &p, &names(&["firefox"])).unwrap();
        assert!(r.1.contains("holds its lock"));
        assert_eq!(m.exec.ran(), Vec::<String>::new(), "nothing was run");
    }

    #[test]
    fn a_removal_runs_under_the_lock_and_refuses_simurvans_own() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        pkg(root, "neovim", "0.10-1", true, &[], true);
        pkg(root, "zenity", "4.0-1", true, &["gtk3"], true);
        pkg(root, "gtk3", "3.24-1", false, &[], false);
        let m = Machine {
            root: root.to_path_buf(),
            exec: Script::new(&[(
                "pacman -Rsp --print-format %n zenity",
                Ok("zenity\ngtk3\n".to_owned()),
            )]),
            arch: Arch::X86_64,
        };
        let one = |n: &str| vec![n.to_owned()];
        assert_eq!(
            remove_on(&m, &one("neovim")),
            ExitCode::from(crate::EXIT_FAILED)
        );
        assert_eq!(
            remove_on(&m, &one("gtk3")),
            ExitCode::from(crate::EXIT_FAILED)
        );
        assert!(
            !m.exec.ran().iter().any(|l| l.starts_with("pacman -R")),
            "{:?}",
            m.exec.ran()
        );
        // pacman running: refused before anything is read or run.
        std::fs::write(root.join("var/lib/pacman/db.lck"), "").unwrap();
        assert_eq!(
            remove_on(&m, &one("zenity")),
            ExitCode::from(crate::EXIT_FAILED)
        );
        assert_eq!(m.exec.ran(), Vec::<String>::new());
        std::fs::remove_file(root.join("var/lib/pacman/db.lck")).unwrap();
        assert_eq!(remove_on(&m, &one("zenity")), ExitCode::SUCCESS);
        assert_eq!(
            m.exec.ran().last().unwrap(),
            "pacman -Rns --noconfirm zenity"
        );
        assert!(
            update::lock_for_change(&m).is_ok(),
            "the lock is free again"
        );
    }

    /// An installed package that provides `provides`.
    fn provider(root: &Path, name: &str, provides: &[&str]) {
        pkg(root, name, "1.0-1", true, &[], false);
        let d = root.join(format!("var/lib/pacman/local/{name}-1.0-1/desc"));
        let mut desc = std::fs::read_to_string(&d).unwrap();
        let _ = write!(desc, "%PROVIDES%\n{}\n\n", provides.join("\n"));
        std::fs::write(d, desc).unwrap();
    }

    #[test]
    fn a_removal_of_several_previews_them_together_and_keeps_simurvans_own() {
        // a and b share `shared` (Simurvan's own); alone, neither preview
        // holds it, since the other still needs it.
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        pkg(root, "a", "1-1", true, &["shared", "da"], false);
        pkg(root, "b", "1-1", true, &["shared", "db"], false);
        pkg(root, "shared", "1-1", false, &[], false);
        pkg(root, "da", "1-1", false, &[], false);
        pkg(root, "db", "1-1", false, &[], false);
        std::fs::create_dir_all(root.join("var/lib/simurvan")).unwrap();
        std::fs::write(
            root.join("var/lib/simurvan/hardware-plan.json"),
            r#"{"packages":["shared"],"simurvan":[],"nonfree":[]}"#,
        )
        .unwrap();
        let m = Machine {
            root: root.to_path_buf(),
            exec: Script::new(&[
                ("pacman -Rsp --print-format %n a", Ok("a\nda\n".to_owned())),
                ("pacman -Rsp --print-format %n b", Ok("b\ndb\n".to_owned())),
                (
                    "pacman -Rsp --print-format %n a b",
                    Ok("a\nb\nda\ndb\nshared\n".to_owned()),
                ),
            ]),
            arch: Arch::X86_64,
        };
        let both = vec!["a".to_owned(), "b".to_owned()];
        assert_eq!(remove_on(&m, &both), ExitCode::SUCCESS);
        assert_eq!(
            m.exec.ran().last().unwrap(),
            "pacman -Rn --noconfirm a b",
            "{:?}",
            m.exec.ran()
        );
    }

    #[test]
    fn the_index_is_made_again_when_the_repositories_change() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        let sync = root.join("var/lib/pacman/sync");
        std::fs::create_dir_all(&sync).unwrap();
        std::fs::write(sync.join("core.db"), "a").unwrap();
        std::fs::write(sync.join("extra.db"), "b").unwrap();
        std::fs::create_dir_all(root.join("etc/pacman.d")).unwrap();
        std::fs::write(
            root.join("etc/pacman.conf"),
            "[options]\n[core]\nInclude = /etc/pacman.d/mirrorlist\n[extra]\nInclude = /etc/pacman.d/repos\n",
        )
        .unwrap();
        std::fs::write(root.join("etc/pacman.d/mirrorlist"), "Server = x\n").unwrap();
        std::fs::write(root.join("etc/pacman.d/repos"), "Server = y\n").unwrap();
        let mut seen = vec![signature(root).unwrap()];
        let mut changed = |why: &str| {
            let s = signature(root).unwrap();
            assert!(!seen.contains(&s), "{why}: the index would be kept");
            seen.push(s);
        };
        // A repository turned off (its database stays): made again.
        std::fs::write(
            root.join("etc/pacman.conf"),
            "[options]\n[core]\nInclude = /etc/pacman.d/mirrorlist\n#[extra]\n#Include = /etc/pacman.d/repos\n",
        )
        .unwrap();
        changed("a repository turned off");
        // A file pacman.conf includes changes: made again.
        std::fs::write(
            root.join("etc/pacman.d/mirrorlist"),
            "[extra]\nServer = x\n",
        )
        .unwrap();
        changed("an included file changed");
        // The repositories moved (same files, same sizes): made again.
        let conf = "[options]\n[extra]\nInclude = /etc/pacman.d/repos\n[core]\nInclude = /etc/pacman.d/mirrorlist\n";
        std::fs::write(root.join("etc/pacman.conf"), conf).unwrap();
        changed("extra before core");
        let moved = conf.replace(
            "[extra]\nInclude = /etc/pacman.d/repos\n[core]\nInclude = /etc/pacman.d/mirrorlist\n",
            "[core]\nInclude = /etc/pacman.d/mirrorlist\n[extra]\nInclude = /etc/pacman.d/repos\n",
        );
        std::fs::write(root.join("etc/pacman.conf"), &moved).unwrap();
        changed("core before extra");
        assert!(
            signature(root).unwrap().contains(";conf=core+extra:"),
            "{:?}",
            signature(root)
        );
    }

    #[test]
    fn a_glob_part_matches_as_glob3_does() {
        for (pat, name, want) in [
            ("[[:digit:]].conf", "1.conf", true),
            ("[[:digit:]].conf", "a.conf", false),
            ("[![:digit:]]*", "a1", true),
            ("[![:digit:]]*", "1a", false),
            ("[[:alpha:]_-]x", "_x", true),
            ("[[:upper:][:digit:]]", "Q", true),
            ("[[:upper:][:digit:]]", "q", false),
            ("[[:alnum:]]?", "z9", true),
            ("[[:space:]]", " ", true),
            ("[[:xdigit:]][[:lower:]]", "Fz", true),
            ("[[:punct:]]", "!", true),
            ("[]a]", "]", true),
            ("[a-]", "-", true),
            ("\\*.conf", "*.conf", true),
            ("\\*.conf", "a.conf", false),
            ("a\\?", "a?", true),
            ("*.co?f", "x.conf", true),
            ("[ab", "[ab", true),
        ] {
            assert_eq!(glob_match(pat, name), want, "{pat} against {name}");
        }
    }

    #[test]
    fn the_index_signature_names_repositories_an_included_file_turns_on() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        let sync = root.join("var/lib/pacman/sync");
        std::fs::create_dir_all(&sync).unwrap();
        std::fs::write(sync.join("core.db"), "a").unwrap();
        std::fs::create_dir_all(root.join("etc/pacman.d")).unwrap();
        std::fs::write(
            root.join("etc/pacman.conf"),
            "[options]\n[core]\nInclude = /etc/pacman.d/repos\n",
        )
        .unwrap();
        std::fs::write(
            root.join("etc/pacman.d/repos"),
            "Server = x\n[extra]\nServer = y\n",
        )
        .unwrap();
        let s = signature(root).unwrap();
        assert!(s.contains(";conf=core+extra:"), "{s:?}");
    }

    #[test]
    fn a_search_shows_only_the_copy_pacman_takes() {
        let p = parse_si(SI);
        let none = BTreeSet::new();
        // Only the second repository's copy says "rebuilt"; pacman takes
        // the first one, so nothing answers.
        let (h, total) = search(&p, "gimp rebuilt", &none, &BTreeMap::new(), LIMIT);
        assert_eq!((names_of(&h), total), (Vec::<&str>::new(), 0), "{h:?}");
    }

    #[test]
    fn a_preview_pacman_refuses_is_an_error_with_its_words() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        let m = Machine {
            root: root.to_path_buf(),
            exec: Script::new(&[]),
            arch: Arch::X86_64,
        };
        let p = parse_si(SI);
        let (code, e) = info(&m, &p, "gimp", &BTreeSet::new()).unwrap_err();
        assert_eq!(code, crate::EXIT_FAILED);
        assert!(e.contains("pacman cannot install gimp"), "{e}");
    }

    #[test]
    fn one_of_two_providers_may_be_removed() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        provider(root, "dash", &["sh"]);
        provider(root, "mksh", &["sh"]);
        pkg(root, "script", "1-1", true, &["sh"], false);
        let l = local(root);
        let ess = BTreeSet::new();
        assert_eq!(refusal("dash", &l, &ess), None, "mksh still gives sh");
        let tmp2 = tempfile::tempdir().unwrap();
        let root2 = tmp2.path();
        provider(root2, "dash", &["sh"]);
        pkg(root2, "script", "1-1", true, &["sh"], false);
        assert_eq!(
            refusal("dash", &local(root2), &ess).unwrap(),
            "script needs dash; remove script first"
        );
    }

    #[test]
    fn a_removal_pacman_cannot_plan_is_refused_with_its_words() {
        // pacman knows what the names alone do not (a versioned need the
        // other provider does not meet): its plan failing stops it.
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        provider(root, "dash", &["sh"]);
        let m = Machine {
            root: root.to_path_buf(),
            exec: Script::new(&[]),
            arch: Arch::X86_64,
        };
        let i = info(&m, &[], "dash", &BTreeSet::new()).unwrap();
        assert!(!i.removable, "{i:?}");
        assert!(i.why.contains("pacman cannot remove dash"), "{i:?}");
        assert_eq!(
            remove_on(&m, &["dash".to_owned()]),
            ExitCode::from(crate::EXIT_FAILED)
        );
        assert!(
            !m.exec
                .ran()
                .iter()
                .any(|l| l.starts_with("pacman -R") && !l.starts_with("pacman -Rsp")),
            "{:?}",
            m.exec.ran()
        );
    }
}
